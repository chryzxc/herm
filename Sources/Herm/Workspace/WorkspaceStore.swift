import Combine
import Foundation

enum WorkspaceTaskStatus: String, Codable, CaseIterable {
    case todo = "Todo"
    case inProgress = "In Progress"
    case awaitingApproval = "Awaiting Approval"
    case readyForReview = "Ready for Review"
    case done = "Done"
}

enum WorkspaceAgentRole: String, Codable, CaseIterable, Identifiable {
    case planner = "Planner"
    case implementer = "Implementer"
    case reviewer = "Reviewer"
    case verifier = "Verifier"
    var id: String { rawValue }
}

enum WorkspaceAgentStatus: String, Codable {
    case queued = "Queued"
    case running = "Running"
    case blocked = "Blocked"
    case complete = "Complete"
}

struct WorkspaceAgentRun: Identifiable, Codable, Equatable {
    let id: UUID
    var role: WorkspaceAgentRole
    var status: WorkspaceAgentStatus
    var taskID: UUID?
    var sessionID: String?
    var createdAt: Date
    var updatedAt: Date
    var summary: String
    var errorMessage: String?

    init(
        id: UUID, role: WorkspaceAgentRole, status: WorkspaceAgentStatus, taskID: UUID?, sessionID: String?,
        createdAt: Date, updatedAt: Date, summary: String = "", errorMessage: String? = nil
    ) {
        self.id = id
        self.role = role
        self.status = status
        self.taskID = taskID
        self.sessionID = sessionID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.summary = summary
        self.errorMessage = errorMessage
    }

    private enum CodingKeys: String, CodingKey {
        case id, role, status, taskID, sessionID, createdAt, updatedAt, summary, errorMessage
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        role = try values.decode(WorkspaceAgentRole.self, forKey: .role)
        status = try values.decode(WorkspaceAgentStatus.self, forKey: .status)
        taskID = try values.decodeIfPresent(UUID.self, forKey: .taskID)
        sessionID = try values.decodeIfPresent(String.self, forKey: .sessionID)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        updatedAt = try values.decode(Date.self, forKey: .updatedAt)
        summary = try values.decodeIfPresent(String.self, forKey: .summary) ?? ""
        errorMessage = try values.decodeIfPresent(String.self, forKey: .errorMessage)
    }
}

struct WorkspaceTask: Identifiable, Codable, Equatable {
    let id: UUID
    var title: String
    var status: WorkspaceTaskStatus
    var projectPath: String?
    /// The git worktree the session's inspector is viewing; nil means `projectPath` itself.
    var worktreePath: String?
    var sessionID: String?
    var createdAt: Date
    var updatedAt: Date
    var summary: String

    init(
        id: UUID = UUID(), title: String, status: WorkspaceTaskStatus = .todo, projectPath: String? = nil,
        sessionID: String? = nil, createdAt: Date = Date(), updatedAt: Date = Date(), summary: String = ""
    ) {
        self.id = id
        self.title = title
        self.status = status
        self.projectPath = projectPath
        self.sessionID = sessionID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.summary = summary
    }
}

@MainActor
final class WorkspaceStore: ObservableObject {
    @Published private(set) var tasks: [WorkspaceTask] = []
    private var taskIndexByID: [UUID: Int] = [:]
    private var taskIndexBySessionID: [String: Int] = [:]
    private(set) var projectPathsBySessionID: [String: String] = [:]
    private var attachedPaths = Set<String>()
    let projectPathsDidChange = PassthroughSubject<Void, Never>()
    private let worktreeDidChange = PassthroughSubject<Void, Never>()
    var repositoryPaths: [String] {
        var paths = attachedPaths
        if let projectPath { paths.insert(projectPath) }
        return paths.sorted()
    }

    var workspacePresentationChanges: AnyPublisher<Void, Never> {
        Publishers.Merge4(
            projectPathsDidChange, worktreeDidChange,
            $projectPath.removeDuplicates().dropFirst().map { _ in () },
            $hasUnsavedChanges.removeDuplicates().dropFirst().map { _ in () }
        ).eraseToAnyPublisher()
    }

    /// Only structural edits and folder changes affect the indexes. Title, status and summary edits
    /// replace a single row without comparing the entire inventory on the main actor.
    private func replaceTasks(_ rows: [WorkspaceTask]) {
        var byID: [UUID: Int] = [:]
        var bySession: [String: Int] = [:]
        var paths: [String: String] = [:]
        var folders = Set<String>()
        for (index, task) in rows.enumerated() {
            if byID[task.id] == nil { byID[task.id] = index }
            if let path = task.projectPath { folders.insert(path) }
            guard let id = task.sessionID else { continue }
            if bySession[id] == nil { bySession[id] = index }
            if let path = task.projectPath, !path.isEmpty { paths[id] = path }
        }
        tasks = rows
        taskIndexByID = byID
        taskIndexBySessionID = bySession
        guard paths != projectPathsBySessionID || folders != attachedPaths else { return }
        projectPathsBySessionID = paths
        attachedPaths = folders
        projectPathsDidChange.send()
    }

    @Published private(set) var agentRuns: [WorkspaceAgentRun] = []
    @Published private(set) var controlReferences: [ControlReference] = []
    private var referenceIDs = Set<String>()
    @Published var projectPath: String?

    @Published private(set) var lastIntegrationsCategory: IntegrationsCategory = .skills

    func selectIntegrationsCategory(_ category: IntegrationsCategory) {
        guard category != lastIntegrationsCategory else { return }
        lastIntegrationsCategory = category
        save()
    }

    let profilePickerOrder: DockProfilePickerOrder
    /// The rail's "All gateways" order; keys are `GatewayBotKey` values, so bots move across gateways.
    let allGatewaysBotOrder: DockProfilePickerOrder
    let pinnedSessionOrder: PinnedSessionOrder
    let chatProjectOrder: ChatProjectOrder
    let taskProjectOrder: TaskProjectOrder
    private let fileURL: URL
    @Published private(set) var hasUnsavedChanges = false
    private var saveRevision = UUID()
    private let allowsPersistence: Bool

    func retrySave() {
        if hasUnsavedChanges { save() }
    }
    private static var launchedStore: WorkspaceStore?
    static var shared: WorkspaceStore {
        if let launchedStore { return launchedStore }
        let store = WorkspaceStore()
        launchedStore = store
        return store
    }

    /// Start disk I/O synchronously with scheduling the archive reads so it
    /// can overlap AppKit launcher installation on the main actor.
    static func prepareForLaunch() -> Task<Void, Never>? {
        guard launchedStore == nil else { return nil }
        let url = defaultURL
        let read = Task.detached(priority: .userInitiated) { WorkspaceStatePersistence.load(url) }
        return Task {
            let state = await read.value
            guard launchedStore == nil, !Task.isCancelled else { return }
            launchedStore = WorkspaceStore(
                url: url, defaults: GatewayConnectionStore.backendSettings.presentationDefaults, state: state)
        }
    }

    convenience init(
        fileURL: URL? = nil,
        profilePickerDefaults: UserDefaults = GatewayConnectionStore.backendSettings.presentationDefaults
    ) {
        let url = fileURL ?? Self.defaultURL
        self.init(url: url, defaults: profilePickerDefaults, state: WorkspaceStatePersistence.load(url))
    }

    private init(url: URL, defaults: UserDefaults, state: WorkspaceStatePersistence.LoadResult) {
        self.profilePickerOrder = DockProfilePickerOrder(defaults: defaults)
        self.allGatewaysBotOrder = DockProfilePickerOrder(defaults: defaults, key: "herm.sidebar.allGatewaysBotOrder")
        self.pinnedSessionOrder = PinnedSessionOrder(defaults: defaults)
        self.chatProjectOrder = ChatProjectOrder(defaults: defaults)
        self.taskProjectOrder = TaskProjectOrder(defaults: defaults)
        self.fileURL = url
        if case .unavailable = state { self.allowsPersistence = false } else { self.allowsPersistence = true }
        if case .loaded(let snapshot) = state { apply(snapshot) }
    }

    convenience init(gateway: GatewayConnectionSettings) {
        self.init(fileURL: gateway.scopedFile(Self.legacyURL), profilePickerDefaults: gateway.presentationDefaults)
    }

    private static var defaultURL: URL { GatewayConnectionStore.backendSettings.scopedFile(legacyURL) }

    private static var legacyURL: URL {
        let supportRoot =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support", isDirectory: true)
        let support =
            supportRoot
            .appendingPathComponent("HermesWorkspace", isDirectory: true)
        return support.appendingPathComponent("workspace.json")
    }

    var activeTask: WorkspaceTask? { tasks.first(where: { $0.status != .done }) }

    func task(forSessionID sessionID: String) -> WorkspaceTask? {
        taskIndexBySessionID[sessionID].map { tasks[$0] }
    }

    /// A Hermes session is the canonical identity for a conversation-backed task.
    /// Repeated UI updates may enrich the title, but must never create duplicates.
    @discardableResult
    func ensureTask(title: String, sessionID: String) -> WorkspaceTask {
        let normalizedTitle = normalizedTaskTitle(title)
        if let index = taskIndexBySessionID[sessionID] {
            var task = tasks[index]
            addControlReference(for: task)
            if task.title != normalizedTitle {
                task.title = normalizedTitle
                task.updatedAt = Date()
                tasks[index] = task
                save()
            }
            return task
        }

        return createTask(title: normalizedTitle, sessionID: sessionID)
    }

    @discardableResult
    func createTask(title: String, sessionID: String? = nil) -> WorkspaceTask {
        // A global project selection is not an attachment to a newly created
        // Hermes session. Repository context must be assigned explicitly to
        // the session (or to the full set of sessions in its project).
        let task = WorkspaceTask(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Untitled task" : title,
            status: .inProgress, projectPath: nil, sessionID: sessionID)
        replaceTasks([task] + tasks)
        addControlReference(for: task)
        save()
        return task
    }

    func updateStatus(_ status: WorkspaceTaskStatus, for taskID: UUID) {
        guard let index = taskIndexByID[taskID] else { return }
        guard tasks[index].status != status else { return }
        var task = tasks[index]
        task.status = status
        task.updatedAt = Date()
        tasks[index] = task
        save()
    }

    func updateStatus(_ status: WorkspaceTaskStatus, forSessionID sessionID: String) {
        guard let taskID = task(forSessionID: sessionID)?.id else { return }
        updateStatus(status, for: taskID)
    }

    func updateTaskFromHermes(taskID: UUID, status: WorkspaceTaskStatus, summary: String? = nil) {
        guard let index = taskIndexByID[taskID] else { return }
        var task = tasks[index]
        task.status = status
        task.updatedAt = Date()
        if let summary, !summary.isEmpty { task.summary = summary }
        tasks[index] = task
        save()
    }

    func deleteTask(_ taskID: UUID) {
        guard let index = taskIndexByID[taskID] else { return }
        let task = tasks[index]
        if let sessionID = task.sessionID {
            replaceReferences(controlReferences.filter { $0.source != .hermesSession || $0.sourceID != sessionID })
        }
        replaceTasks(tasks.filter { $0.id != taskID })
        if task.worktreePath != nil { worktreeDidChange.send() }
        save()
    }

    func worktreePath(forSessionID sessionID: String?) -> String? {
        sessionID.flatMap { task(forSessionID: $0)?.worktreePath }
    }

    /// View-only: changes what Herm shows for the session, never the agent's cwd.
    func setWorktreePath(_ path: String?, forSessionID sessionID: String, title: String) {
        if task(forSessionID: sessionID) == nil { ensureTask(title: title, sessionID: sessionID) }
        guard let index = taskIndexBySessionID[sessionID],
            tasks[index].worktreePath != path
        else { return }
        tasks[index].worktreePath = path
        worktreeDidChange.send()
        save()
    }

    func attachProject(at path: String) {
        guard projectPath != path else { return retrySave() }
        projectPath = path
        save()
    }

    func attachProject(at path: String, toSessionID sessionID: String?) {
        guard let sessionID else { return attachProject(at: path) }
        if task(forSessionID: sessionID) == nil {
            ensureTask(title: "Untitled task", sessionID: sessionID)
        }
        guard let index = taskIndexBySessionID[sessionID], tasks[index].projectPath != path else {
            return attachProject(at: path)
        }
        if projectPath != path { projectPath = path }
        var rows = tasks
        rows[index].projectPath = path
        rows[index].updatedAt = Date()
        replaceTasks(rows)
        save()
    }

    /// Repository context is session-scoped. The global path is retained for
    /// project selection and for creating/attaching work, but it must not leak
    /// into an unrelated session's inspector.
    func projectPath(forSessionID sessionID: String?) -> String? {
        if let sessionID,
            let sessionPath = task(forSessionID: sessionID)?.projectPath,
            !sessionPath.isEmpty
        {
            return sessionPath
        }
        return nil
    }

    /// Resolves the repository for a session without allowing the global
    /// selection to leak into unrelated conversations. Hermes project paths
    /// are accepted only when they are absolute; names such as "__no_project__"
    /// remain non-repository context.
    func resolvedProjectPath(
        forSessionID sessionID: String?, hermesProjectPath: String?, createdSessionProjectPath: String? = nil
    ) -> String? {
        if let sessionPath = projectPath(forSessionID: sessionID) {
            return sessionPath
        }
        guard sessionID != nil else { return nil }
        return [hermesProjectPath, createdSessionProjectPath]
            .compactMap { $0 }
            .first { $0.hasPrefix("/") }
    }

    /// A Hermes project groups multiple sessions around one checkout. Persist
    /// the selected local folder against each known session so change review
    /// follows the current session instead of relying on a global path.
    func attachProject(at path: String, toSessions sessions: [SessionSummary]) {
        let attachment = WorkspaceProjectAttachment(
            path: path, sessions: sessions, tasks: tasks, indexBySessionID: taskIndexBySessionID,
            references: controlReferences, now: .now)
        guard projectPath != path || attachment.tasks != nil || attachment.references != nil else { return }
        if projectPath != path { projectPath = path }
        if let tasks = attachment.tasks { replaceTasks(tasks) }
        if let references = attachment.references { replaceReferences(references) }
        save()
    }

    private func apply(_ state: WorkspaceState) {
        lastIntegrationsCategory =
            state.lastIntegrationsCategory.flatMap(IntegrationsCategory.init(rawValue:)) ?? .skills
        replaceTasks(state.tasks)
        agentRuns = state.agentRuns
        projectPath = state.projectPath

        let migratedReferences =
            state.controlReferences.isEmpty
            ? tasks.compactMap { task -> ControlReference? in
                guard let sessionID = task.sessionID else { return nil }
                return ControlReference(source: .hermesSession, sourceID: sessionID, sessionID: sessionID)
            }
            : state.controlReferences
        replaceReferences(migratedReferences)

        if state.schemaVersion < WorkspaceState.currentSchemaVersion {
            backupLegacyWorkspaceIfNeeded()
            save()
        }
    }

    private func addControlReference(for task: WorkspaceTask) {
        guard let sessionID = task.sessionID else { return }
        let reference = ControlReference(
            source: .hermesSession, sourceID: sessionID, sessionID: sessionID, projectID: task.projectPath)
        if referenceIDs.insert(reference.id).inserted {
            controlReferences.append(reference)
        }
    }

    private func replaceReferences(_ references: [ControlReference]) {
        referenceIDs.removeAll(keepingCapacity: true)
        controlReferences = references.filter { referenceIDs.insert($0.id).inserted }
    }

    private func backupLegacyWorkspaceIfNeeded() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        let backupURL = fileURL.deletingPathExtension().appendingPathExtension("v1.backup.json")
        guard !FileManager.default.fileExists(atPath: backupURL.path) else { return }
        do {
            try FileManager.default.copyItem(at: fileURL, to: backupURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)
        } catch {
            DebugLog.write("workspace: migration backup failed: \(error.localizedDescription)")
        }
    }

    private func normalizedTaskTitle(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled task" : String(trimmed.prefix(100))
    }

    private func save() {
        guard allowsPersistence else { return }
        let state = WorkspaceState(
            tasks: tasks, agentRuns: agentRuns, projectPath: projectPath, controlReferences: controlReferences,
            lastIntegrationsCategory: lastIntegrationsCategory.rawValue)
        let revision = UUID()
        saveRevision = revision
        WorkspaceStatePersistence.enqueue(state, to: fileURL) { [weak self] saved in
            guard let self, self.saveRevision == revision, self.hasUnsavedChanges == saved else { return }
            self.hasUnsavedChanges = !saved
        }
    }
}

struct WorkspaceState: Codable {
    static let currentSchemaVersion = 2
    var schemaVersion: Int
    var lastIntegrationsCategory: String?
    var tasks: [WorkspaceTask]
    var agentRuns: [WorkspaceAgentRun]
    var projectPath: String?
    var controlReferences: [ControlReference]

    init(
        tasks: [WorkspaceTask], agentRuns: [WorkspaceAgentRun] = [], projectPath: String?,
        controlReferences: [ControlReference] = [], lastIntegrationsCategory: String? = nil
    ) {
        self.lastIntegrationsCategory = lastIntegrationsCategory
        self.schemaVersion = Self.currentSchemaVersion
        self.tasks = tasks
        self.agentRuns = agentRuns
        self.projectPath = projectPath
        self.controlReferences = controlReferences
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        lastIntegrationsCategory = try container.decodeIfPresent(String.self, forKey: .lastIntegrationsCategory)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        tasks = try container.decodeIfPresent([WorkspaceTask].self, forKey: .tasks) ?? []
        agentRuns = try container.decodeIfPresent([WorkspaceAgentRun].self, forKey: .agentRuns) ?? []
        projectPath = try container.decodeIfPresent(String.self, forKey: .projectPath)
        controlReferences = try container.decodeIfPresent([ControlReference].self, forKey: .controlReferences) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, tasks, agentRuns, projectPath, controlReferences, lastIntegrationsCategory
    }
}

extension JSONEncoder {
    static var workspace: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
}

extension JSONDecoder {
    static var workspace: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
