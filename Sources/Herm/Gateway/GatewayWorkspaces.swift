import Combine
import Foundation
import Observation

struct GatewaySessionReference: Hashable, Sendable {
    let gatewayID: String
    let session: ProfileScopedID
}

struct GatewayProject: Identifiable, Equatable, Sendable {
    let summary: ProjectSummary
    let profileID: String

    var id: ProfileScopedID { ProfileScopedID(profileID: profileID, resourceID: summary.id) }
    var name: String { summary.name }
}

/// Preserve the first project in navigation order when memberships overlap.
struct GatewayProjectLookup {
    private var owners: [String: [String: Int]] = [:]
    private let projects: [GatewayProject]

    init(_ projects: [GatewayProject]) {
        self.projects = projects
        for (offset, project) in projects.enumerated().reversed() {
            for id in project.summary.sessionIDs {
                owners[project.profileID, default: [:]][id] = offset
            }
        }
    }

    func project(for session: HermesSession) -> GatewayProject? {
        guard let offset = owners[session.profileID ?? "default"]?[session.id] else { return nil }
        return projects[offset]
    }
}

enum GatewayReachability: Equatable {
    case connecting, connected, reconnecting, unavailable

    var title: String {
        switch self {
        case .connecting: "Connecting…"
        case .connected: "Connected"
        case .reconnecting: "Reconnecting…"
        case .unavailable: "Unavailable"
        }
    }
}

@MainActor
final class GatewayWorkspaces: ObservableObject {
    static let shared = GatewayWorkspaces()

    @Published private(set) var workspaces: [SecondaryGatewayWorkspace] = []
    private weak var primaryModel: DockModel?
    private var observation: AnyCancellable?
    private let makeWorkspace: (GatewayConnectionSettings) -> SecondaryGatewayWorkspace

    init(
        makeWorkspace: @escaping (GatewayConnectionSettings) -> SecondaryGatewayWorkspace = {
            SecondaryGatewayWorkspace(
                settings: $0,
                archiveDirectory: $0.scopedFile(SessionAgentStateStore().fileURL).deletingLastPathComponent())
        }
    ) {
        self.makeWorkspace = makeWorkspace
    }

    func start(store: GatewayConnectionStore = .shared, primaryModel: DockModel? = nil) {
        self.primaryModel = primaryModel
        guard observation == nil, !store.environmentOverride else { return }
        let primary = store.launchSettings
        observation = store.$connections.sink { [weak self] connections in
            self?.reconcile(Self.additionalConnections(connections, primary: primary))
        }
    }

    func stop() {
        primaryModel = nil
        observation = nil
        for workspace in workspaces { workspace.stop() }
        workspaces = []
    }

    func workspace(_ id: String) -> SecondaryGatewayWorkspace? {
        workspaces.first { $0.id == id }
    }

    func paneRuntime(_ id: String?) -> DockModel? {
        guard let id else { return primaryModel }
        return runtime(id)
    }

    func runtime(_ id: String) -> DockModel? {
        if let primaryModel, primaryModel.gatewaySettings.id == id { return primaryModel }
        return workspace(id)?.model
    }

    func notificationDecisionRuntime(gatewayID: String?, instanceID: UUID?) -> DockModel? {
        guard let gatewayID, let runtime = runtime(gatewayID), runtime.isHermesConnected else { return nil }
        if runtime.secondaryGatewaySettings != nil, runtime.notificationInstanceID != instanceID { return nil }
        return runtime
    }

    func peerBotSources(excluding gatewayID: String) -> [GatewayBotListSource] {
        var sources = workspaces.map { ($0.settings, $0.model) }
        if let primaryModel { sources.insert((primaryModel.gatewaySettings, primaryModel), at: 0) }
        return sources.compactMap { settings, model in
            guard settings.id != gatewayID, model.isHermesConnected, model.botMode.inventory.availability == .ready
            else { return nil }
            return GatewayBotListSource(
                gatewayID: settings.id, name: settings.name, isLocal: settings.mode == .local, bots: model.botMode)
        }
    }

    func botAvatar(gatewayID: String, botID: String) -> Data? {
        runtime(gatewayID)?.botMode.avatarImages[botID]
    }

    func sendBotMessage(
        to gateway: ComposerBotGateway, bot: BotSummary, text: String, beforeSubmit: () throws -> Void
    ) async throws -> QuickDestination {
        let unavailable = QuickDraftError.message("\(gateway.name) isn’t available for this Bot message.")
        guard let model = runtime(gateway.id), model.isHermesConnected,
            model.botMode.inventory.availability == .ready,
            let bot = model.botMode.bots.first(where: { $0.id == bot.id && !$0.isHidden })
        else { throw unavailable }
        let client = model.controlRPCClient
        try await client.connect()
        guard runtime(gateway.id) === model, model.isHermesConnected else { throw unavailable }
        try Task.checkCancellation()
        try beforeSubmit()
        let session = try await HermesControlRPC(client: client).submitBotMessage(
            profileID: bot.id, message: text, chatSessionID: bot.chat?.sessionID
        ) { _ in
            guard runtime(gateway.id) === model, model.isHermesConnected else { throw unavailable }
            try Task.checkCancellation()
            try beforeSubmit()
        }
        return QuickDestination(
            profileID: bot.id, sessionID: bot.chat?.sessionID ?? session, runtimeID: session,
            title: bot.name, gatewayID: model === primaryModel ? nil : gateway.id)
    }

    static func additionalConnections(
        _ connections: [GatewayConnectionSettings], primary: GatewayConnectionSettings
    ) -> [GatewayConnectionSettings] {
        var ids = Set([primary.id])
        var endpoints = Set([primary.endpoint])
        return connections.compactMap { settings in
            guard settings.connectsAlongside == true,
                let settings = try? settings.validated(), !ids.contains(settings.id),
                endpoints.insert(settings.endpoint).inserted
            else { return nil }
            ids.insert(settings.id)
            return settings
        }
    }

    private func reconcile(_ connections: [GatewayConnectionSettings]) {
        let next = connections.map { settings in
            if let current = workspace(settings.id), current.settings.usesSameTransport(as: settings) {
                if current.settings != settings { current.settings = settings }
                return current
            }
            let workspace = makeWorkspace(settings)
            workspace.model.interruptionCoordinator = primaryModel?.interruptionCoordinator
            workspace.panes.gatewayRuntime = { [weak self] in self?.paneRuntime($0) }
            workspace.start()
            return workspace
        }
        for workspace in workspaces where !next.contains(where: { $0 === workspace }) {
            if primaryModel != nil, SessionPaneStore.shared.runtime === primaryModel {
                SessionPaneStore.shared.gatewayWasRemoved(workspace.id)
            }
            for peer in next where peer.id != workspace.id {
                peer.panes.gatewayWasRemoved(workspace.id)
            }
            workspace.stop()
        }
        // Only membership and transport replacement affect workspace identity.
        guard next.map(ObjectIdentifier.init) != workspaces.map(ObjectIdentifier.init) else { return }
        workspaces = next
    }
}

/// One runtime and set of projections per remote gateway. All HTTP and RPC
/// calls, including requests initiated in the reused chat view, stay on it.
@MainActor @Observable
final class SecondaryGatewayWorkspace: Identifiable {
    let id: String
    var settings: GatewayConnectionSettings
    private(set) var index: HermesProjectionState<[HermesSession]> = .loading
    private var olderSidebarRows: [HermesSession] = []
    private var olderSidebarOffsets: [String: Int] = [:]
    private var exhaustedSidebarScopes: Set<String> = []
    private(set) var sidebarHistoryRevision = 0
    private var sidebarHistoryReads: [String: UUID] = [:]
    private var firstSidebarPageIsFull = false
    private(set) var projects: [GatewayProject] = [] {
        didSet { projectLookup = nil }
    }
    @ObservationIgnored private var projectLookup: GatewayProjectLookup?
    @ObservationIgnored private var hiddenSessionIDs: Set<ProfileScopedID> = []
    private(set) var projectSessions: [ProfileScopedID: HermesProjectionState<[HermesSession]>] = [:]
    private(set) var projectsIssue: String?
    private(set) var isRefreshing = false
    private(set) var issue: String?
    private var liveSessions: [ProfileScopedID: HermesSession] = [:]
    @ObservationIgnored private var indexedSessionsByID: [String: [HermesSession]] = [:]
    @ObservationIgnored let activityChanges = PassthroughSubject<Void, Never>()
    private var hasLoadedIndex = false
    private var isConnected = false
    private var verifyingConnection: GatewayReachability?

    let model: DockModel
    let control: ControlCenterModel
    @ObservationIgnored lazy var workspaceStore = WorkspaceStore(gateway: settings)
    @ObservationIgnored lazy var integrationsWorkspace = IntegrationsWorkspaceState(
        client: model.controlRPCClient, store: workspaceStore)
    var bots: BotModeModel { model.botMode }
    private(set) var sidebarBotChats = SessionSidebarBotChats() {
        didSet { cachedSidebar = nil }
    }
    let panes = SessionPaneStore()
    var activeConversation: DockModel { panes.focusedProjection ?? model }
    private let rpc: HermesControlRPC
    private let refreshDelay: Duration?
    @ObservationIgnored private var lastRecentsRead: ContinuousClock.Instant?
    private let projectBackstopDelay: Duration
    @ObservationIgnored private var connectionObservation: AnyCancellable?
    @ObservationIgnored private var paneObservations: Set<AnyCancellable> = []
    @ObservationIgnored private var eventSubscription: UUID?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var rosterTask: Task<Void, Never>?
    @ObservationIgnored private var delayedRefresh: Task<Void, Never>?
    @ObservationIgnored private var projectBackstop: Task<Void, Never>?
    @ObservationIgnored private var projectReads: [ProfileScopedID: ProjectRead] = [:]
    @ObservationIgnored private var pending: Refresh = []
    @ObservationIgnored private var connectionGeneration: UInt64 = 0
    @ObservationIgnored private var projectScopeGeneration: UInt64 = 0
    @ObservationIgnored private var authenticated = false
    @ObservationIgnored private var stopped = false
    /// Finished worker cards and bot handoffs are drawn from these records, not from Hermes history.
    @ObservationIgnored private var restoresArchives: Bool

    private struct Refresh: OptionSet {
        let rawValue: Int
        static let recents = Self(rawValue: 1)
        static let projects = Self(rawValue: 2)
        static let authenticate = Self(rawValue: 4)
        static let full: Self = [.recents, .projects, .authenticate]
    }

    private struct ProjectRead {
        let token: UUID
        let task: Task<Void, Never>
        let previous: HermesProjectionState<[HermesSession]>?
    }

    init(
        settings: GatewayConnectionSettings, client: HermesRPCClientProtocol? = nil,
        refreshDelay: Duration? = nil, projectBackstopDelay: Duration = .seconds(30),
        archiveDirectory: URL? = nil
    ) {
        self.refreshDelay = refreshDelay
        self.projectBackstopDelay = projectBackstopDelay
        id = settings.id
        self.settings = settings
        let defaults = UserDefaults(suiteName: "herm.gateway." + settings.id)!
        control = ControlCenterModel(presentationDefaults: defaults)
        restoresArchives = archiveDirectory != nil
        let archives =
            archiveDirectory
            ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("herm-gateway-" + UUID().uuidString, isDirectory: true)
        model = DockModel(
            sessionAgentStateFileURL: archives.appendingPathComponent(
                SessionAgentStateStore().fileURL.lastPathComponent),
            defaults: defaults,
            botActivityFileURL: archives.appendingPathComponent(BotActivityStore().fileURL.lastPathComponent),
            loadArchives: false, rpcClient: client,
            refreshesSessionIndexFromEvents: false, secondaryGatewaySettings: settings,
            messagePinStore: MessagePinStore(fileURL: settings.scopedFile(MessagePinStore().fileURL)),
            sendRecovery: .application)
        rpc = HermesControlRPC(client: model.controlRPCClient)
        control.bind(to: model)
        panes.runtime = model
        model.$sessionStorageID.combineLatest(model.$sessionID)
            .map { $0 ?? $1 }.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak panes] in panes?.syncPrimary($0) }
            .store(in: &paneObservations)
        panes.$focusedProjection
            .sink { [weak control] in
                control?.focusedConversation = $0.flatMap { $0.secondaryGatewaySettings?.id == settings.id ? $0 : nil }
            }
            .store(in: &paneObservations)
    }

    private(set) var sessions: [HermesSession] = [] {
        didSet { cachedSidebar = nil }
    }
    @ObservationIgnored private(set) var fullSessionProjectionCount = 0
    private(set) var sidebarPrompts: [ProfileScopedID: SidebarSessionStatus] = [:]
    /// Row state mirrored once per gateway, so each remote sidebar row reads it
    /// through Observation instead of mounting its own Combine subscriptions.
    private(set) var activeStatus: HermesStatus = .idle
    private(set) var pinningSessionID: String?
    private(set) var renamingSessionID: String?
    private(set) var detachedSessionIDs: Set<String> = []
    var activitySessions: [HermesSession] {
        sessions
            + liveSessions.values.filter { live in
                live.isWorking && live.appearsInSessionList
                    && !(indexedSessionsByID[live.id] ?? []).contains {
                        $0.scopedID == live.scopedID && (!$0.isHidden || !$0.appearsInSessionList)
                    }
            }
    }

    struct RailSessions: Sendable {
        let indexed: [HermesSession]
        let live: [ProfileScopedID: HermesSession]
        let seenAt: [String: Date]

        var count: Int { indexed.count + live.count }

        func rows() -> [HermesSession] {
            if live.isEmpty && seenAt.isEmpty { return indexed }
            var matched: Set<ProfileScopedID> = []
            var rows: [HermesSession] = []
            rows.reserveCapacity(indexed.count + live.count)
            for row in indexed {
                let activity = live.isEmpty ? nil : live[row.scopedID]
                if activity != nil { matched.insert(row.scopedID) }
                rows.append(Self.presented(row, live: activity, seenAt: seenAt))
            }
            for row in live.values where !matched.contains(row.scopedID) { rows.append(row) }
            return rows
        }

        static func presented(_ row: HermesSession, live: HermesSession?, seenAt: [String: Date]) -> HermesSession {
            let activity = live ?? row
            if live == nil && !row.hasUnreadUpdate { return row }
            let seen = seenAt[SidebarSessionSeenStore.key(profileID: row.profileID, sessionID: row.id)]
            let alreadyRead = seen.map { $0 >= (activity.lastUpdatedAt ?? .distantPast) } ?? false
            if activity == row, !alreadyRead || !row.hasUnreadUpdate { return row }
            return row.withActivity(from: activity, unread: activity.hasUnreadUpdate && !alreadyRead)
        }
    }

    var railSessionInput: RailSessions {
        RailSessions(indexed: indexedSessions, live: liveSessions, seenAt: model.sidebarSessionSeenStore.seenAtByKey)
    }

    var railLiveSessionKeys: Set<ProfileScopedID> { Set(liveSessions.keys) }

    private func updateSessionPresentation() {
        fullSessionProjectionCount &+= 1
        let rows = indexedSessions.lazy.filter { !$0.isHidden && $0.appearsInSessionList }.map(presentedSession)
        let next = liveSessions.isEmpty ? Array(rows) : SidebarAgentGrouping.sortedNewestFirst(rows, tieBreakByID: true)
        if sessions != next { sessions = next }
        activityChanges.send()
    }

    private func presentedSession(_ row: HermesSession) -> HermesSession {
        RailSessions.presented(row, live: liveSessions[row.scopedID], seenAt: model.sidebarSessionSeenStore.seenAtByKey)
    }

    private func updateTurnPresentation(_ indexed: HermesSession?) {
        defer { activityChanges.send() }
        guard let indexed, !indexed.isHidden, indexed.appearsInSessionList,
            let oldIndex = sessions.firstIndex(where: { $0.scopedID == indexed.scopedID })
        else { return }
        let row = presentedSession(indexed)
        guard sessions[oldIndex] != row else { return }
        var next = sessions
        next.remove(at: oldIndex)
        let position = next.firstIndex { SidebarAgentGrouping.newestFirst(row, $0) } ?? next.endIndex
        next.insert(row, at: position)
        sessions = next
    }

    private struct SidebarRows {
        let sessions: [HermesSession]
        let pins: [HermesSession]
        let recents: SessionRecentsPresentation
    }

    @ObservationIgnored private var cachedSidebar: SidebarRows?

    private var sidebarRows: SidebarRows {
        // Register both dependencies even when another view populated the cache.
        let rows = sessions
        let chats = sidebarBotChats
        if let cachedSidebar { return cachedSidebar }
        let visible = rows.filter { chats.includes($0) }
        let result = SidebarRows(
            sessions: visible, pins: visible.filter(\.isPinned), recents: SessionRecentsPresentation(visible))
        cachedSidebar = result
        return result
    }

    var sidebarSessions: [HermesSession] { reachability == .connected ? sidebarRows.sessions : [] }
    var sidebarPins: [HermesSession] { reachability == .connected ? sidebarRows.pins : [] }

    func sidebarRecents(_ type: SessionRecentsType, profileID: String?) -> [HermesSession] {
        guard reachability == .connected else { return [] }
        let recents = sidebarRows.recents
        let rows = type == .automation ? recents.automations : recents.conversations
        guard let profileID else { return rows }
        return rows.filter { ($0.profileID ?? "default") == profileID }
    }

    func hasOlderSidebarSessions(profileID: String?) -> Bool {
        reachability == .connected && !exhaustedSidebarScopes.contains("all")
            && !exhaustedSidebarScopes.contains(profileID ?? "all")
    }

    func loadingSidebarHistory(profileID: String?) -> Bool {
        sidebarHistoryReads[profileID ?? "all"] != nil
    }

    /// A sidebar preview can be capped below the requested limit. Only the history
    /// endpoint reports a total. Check a short preview once, and fill sparse bot
    /// selections from that profile instead of paging through every other bot.
    func prepareSidebarHistory(profileID: String?, type: SessionRecentsType) async {
        guard !isRefreshing, hasOlderSidebarSessions(profileID: profileID),
            olderSidebarOffsets[profileID ?? "all"] == nil,
            !firstSidebarPageIsFull
                || (profileID != nil && sidebarRecents(type, profileID: profileID).count < SidebarPage.size)
        else { return }
        await loadOlderSidebarSessions(profileID: profileID)
    }

    func loadOlderSidebarSessions(profileID: String?) async {
        let scope = profileID ?? "all"
        guard hasOlderSidebarSessions(profileID: profileID), sidebarHistoryReads[scope] == nil else { return }
        let generation = connectionGeneration
        let revision = sidebarHistoryRevision
        let token = UUID()
        sidebarHistoryReads[scope] = token
        defer {
            if sidebarHistoryReads[scope] == token { sidebarHistoryReads[scope] = nil }
        }
        do {
            let start = profileID == nil && firstSidebarPageIsFull ? DockModel.allBotSessionsLimit : 0
            let page = try await rpc.sidebarSessionHistory(
                profileID: profileID, offset: olderSidebarOffsets[scope] ?? start)
            guard acceptsRead(generation), revision == sidebarHistoryRevision else { return }
            olderSidebarOffsets[scope] = page.next
            if page.next == nil { exhaustedSidebarScopes.insert(scope) }
            olderSidebarRows = DockModel.mergingSidebarHistory(page.rows, with: olderSidebarRows)
            let merged = DockModel.mergingSidebarHistory(indexedSessions, with: olderSidebarRows)
            publishIndex(merged.isEmpty ? .empty : .ready(merged))
        } catch {
            guard acceptsRead(generation), revision == sidebarHistoryRevision else { return }
            model.actionErrors.report("Could not load more conversations", error: error)
        }
    }

    var sidebarProjects: [GatewayProject] {
        reachability == .connected && projectsIssue == nil ? projects : []
    }

    private var indexedSessions: [HermesSession] {
        switch index {
        case .ready(let rows), .stale(let rows, _): rows
        default: []
        }
    }

    var canStartChat: Bool { isConnected && reachability == .connected }

    var reachability: GatewayReachability {
        if let verifyingConnection { return verifyingConnection }
        if issue != nil { return .unavailable }
        return hasLoadedIndex ? .connected : .connecting
    }

    var connectionStatusTitle: String {
        reachability == .unavailable && !isConnected ? "Disconnected" : reachability.title
    }

    private func publishIndex(_ next: HermesProjectionState<[HermesSession]>) {
        let changed = index != next
        if changed { index = next }
        let nextIssue: String?
        switch next {
        case .stale(_, let message), .failed(let message), .unavailable(let message): nextIssue = message
        default: nextIssue = nil
        }
        if issue != nextIssue { issue = nextIssue }
        if hasLoadedIndex != (next != .loading) { hasLoadedIndex = next != .loading }
        if changed {
            indexedSessionsByID = Dictionary(grouping: indexedSessions, by: \.id)
            hiddenSessionIDs = Set(
                indexedSessions.lazy.filter { $0.isHidden || !$0.appearsInSessionList }.map(\.scopedID))
            if case .ready(let rows) = next {
                for row in rows {
                    if let activity = liveSessions[row.scopedID], !activity.isWorking,
                        let persistedAt = row.lastUpdatedAt, let observedAt = activity.lastUpdatedAt,
                        persistedAt > observedAt
                    {
                        liveSessions[row.scopedID] = nil
                    }
                }
            }
            updateSessionPresentation()
            if nextIssue == nil {
                model.interruptionCoordinator?.reconcile(
                    profileID: nil, sessions: sessions, kanban: nil, gatewayID: id)
            }
        }
    }

    func reconnect() {
        guard !stopped, issue != nil, !isRefreshing else { return }
        // Don't queue the authenticated read behind work from the failed connection.
        if !isConnected {
            cancelReads()
            model.prepareForManualReconnect()
        }
        refresh()
    }

    func reference(for session: HermesSession) -> GatewaySessionReference {
        GatewaySessionReference(gatewayID: id, session: session.scopedID)
    }

    /// Reads this gateway's saved records before connecting, as launch does for the main one.
    func start() {
        guard restoresArchives else { return beginObserving() }
        restoresArchives = false
        let agents = model.agentStateStore
        let bots = model.botActivityStore
        Task { [weak self] in
            async let agentArchive = Task.detached(priority: .userInitiated) { agents.load() }.value
            async let botArchive = Task.detached(priority: .userInitiated) { bots.load() }.value
            let archives = await (agentArchive, botArchive)
            guard let self, !stopped else { return }
            // Anything recorded while the files were read is newer.
            model.agentStateBySessionID = archives.0.merging(model.agentStateBySessionID) { $1 }
            model.restoreBotActivityArchive(archives.1.merging(model.botActivityBySessionID) { $1 })
            beginObserving()
        }
    }

    private func beginObserving() {
        guard connectionObservation == nil, !stopped else { return }
        bots.$inventory.map { SessionSidebarBotChats($0.bots) }.removeDuplicates()
            .sink { [weak self] in self?.sidebarBotChats = $0 }
            .store(in: &paneObservations)
        model.$sessionAttention
            .map { [weak model] in model?.sidebarPrompts($0) ?? [:] }
            .removeDuplicates().receive(on: RunLoop.main)
            .sink { [weak self] in self?.sidebarPrompts = $0 }.store(in: &paneObservations)
        model.$status.removeDuplicates()
            .sink { [weak self] in self?.activeStatus = $0 }.store(in: &paneObservations)
        model.$pinningSessionID.removeDuplicates()
            .sink { [weak self] in self?.pinningSessionID = $0 }.store(in: &paneObservations)
        model.$renamingSessionID.removeDuplicates()
            .sink { [weak self] in self?.renamingSessionID = $0 }.store(in: &paneObservations)
        panes.$detachedSessionIDs.removeDuplicates()
            .sink { [weak self] in self?.detachedSessionIDs = $0 }.store(in: &paneObservations)
        connectionObservation = model.$isHermesConnected.removeDuplicates().sink { [weak self] connected in
            guard let self, !stopped, connected != isConnected else { return }
            isConnected = connected
            if connected {
                if !isRefreshing { refresh() }
                refreshRoster()
            } else {
                cancelReads()
                liveSessions = liveSessions.filter { !$0.value.isWorking }
                publishIndex(DockModel.failedOrStale(index, safeMessage: "The connection was lost."))
            }
        }
        eventSubscription = model.eventRouter.subscribe { [weak self] type, params in
            guard let self, isConnected, !stopped else { return }
            switch type {
            case "message.start":
                projectTurn(type, params: params)
            case "message.complete", "message.error", "error", "sessions.changed":
                if type != "sessions.changed" { projectTurn(type, params: params) }
                scheduleRefresh(.recents)
                scheduleProjectBackstop()
            case "projects.changed":
                scheduleRefresh(.projects)
            default: break
            }
        }
        model.$sessionProfileID.map { $0 ?? "default" }.removeDuplicates().dropFirst()
            .sink { [weak self] _ in
                guard let self, isConnected else { return }
                projectScopeGeneration &+= 1
                cancelProjectReads()
                scheduleRefresh(.projects)
            }
            .store(in: &paneObservations)
        if !isRefreshing { refresh() }
    }

    private func projectTurn(_ type: String, params: [String: Any]) {
        let event = HermesEventRouter.Event(type: type, params: params)
        guard let owner = event.sessionID else { return }
        let id = model.rowSessionID(owner)
        let profile = model.attentionProfile(sessionID: owner, params: params)
        let matching = (indexedSessionsByID[id] ?? []).filter { profile == nil || $0.profileID == profile }
        guard matching.count <= 1, profile != nil || !matching.isEmpty else { return }
        let existing = matching.count == 1 ? matching.first : nil
        let key = ProfileScopedID(profileID: existing?.profileID ?? profile, resourceID: id)
        let previous = liveSessions[key] ?? existing
        let working = type == "message.start"
        guard working || previous?.isWorking == true else { return }
        if working, previous == nil { scheduleRefresh(.recents) }
        let unread = type == "message.complete" && DockModel.messageCompletionError(from: event.payload) == nil
        let row = HermesSession(
            id: id, profileID: key.profileID, title: previous?.title ?? id, preview: previous?.preview ?? "",
            startedAt: previous?.startedAt, updatedAt: Date(), messageCount: previous?.messageCount ?? 0,
            source: previous?.source ?? HermesFeatureIDs.sessionSource, isHidden: previous?.isHidden ?? false,
            isWorking: working, hasUnreadUpdate: unread, isPinned: previous?.isPinned ?? false,
            modelName: previous?.modelName, hasBotChatRoot: previous?.hasBotChatRoot ?? false)
        if working, previous?.isWorking == true, liveSessions[key] != nil { return }
        liveSessions[key] = row
        if liveSessions.count > 200,
            let oldest = liveSessions.min(by: {
                ($0.value.lastUpdatedAt ?? .distantPast) < ($1.value.lastUpdatedAt ?? .distantPast)
            })?.key
        {
            liveSessions.removeValue(forKey: oldest)
            updateSessionPresentation()
        } else {
            updateTurnPresentation(existing)
        }
    }

    func markRead(_ sessions: [HermesSession]) {
        model.markSessionsRead(sessions, seenStore: model.sidebarSessionSeenStore, at: .now)
        let keys = Set(sessions.map(\.scopedID))
        guard !keys.isEmpty else { return }
        liveSessions = liveSessions.filter { !keys.contains($0.key) || $0.value.isWorking }
        updateSessionPresentation()
    }

    func stop() {
        stopped = true
        cancelReads()
        isConnected = false
        connectionObservation = nil
        paneObservations.removeAll()
        panes.closeAll()
        let closingTerminals = TerminalWorkspaceStore.shared.closeGateway(id)
        ConversationWindowStore.shared.closeGatewayWindows(gatewayID: id)
        if let eventSubscription { model.eventRouter.unsubscribe(eventSubscription) }
        model.shutdown(closingTerminals: closingTerminals)
    }

    private func cancelReads() {
        connectionGeneration &+= 1
        authenticated = false
        lastRecentsRead = nil
        control.cancelEventRefreshes()
        pending = []
        refreshTask?.cancel()
        refreshTask = nil
        rosterTask?.cancel()
        rosterTask = nil
        delayedRefresh?.cancel()
        delayedRefresh = nil
        projectBackstop?.cancel()
        projectBackstop = nil
        cancelProjectReads()
        verifyingConnection = nil
        if isRefreshing { isRefreshing = false }
    }

    private func cancelProjectReads() {
        for (id, read) in projectReads {
            read.task.cancel()
            projectSessions[id] = read.previous
        }
        projectReads.removeAll()
    }

    private func refreshRoster() {
        guard rosterTask == nil, !stopped else { return }
        let generation = connectionGeneration
        rosterTask = Task { [weak self] in
            guard let self else { return }
            defer { if generation == connectionGeneration { rosterTask = nil } }
            await bots.refreshNow(probeCapability: true, minimumInterval: 10)
        }
    }

    func refresh() {
        guard !stopped else { return }
        sidebarHistoryRevision &+= 1
        sidebarHistoryReads.removeAll()
        olderSidebarRows = []
        olderSidebarOffsets = [:]
        exhaustedSidebarScopes = []
        pending.formUnion(.full)
        delayedRefresh?.cancel()
        delayedRefresh = nil
        beginRefresh()
    }

    private func scheduleRefresh(_ work: Refresh) {
        guard !stopped else { return }
        pending.formUnion(work)
        schedulePending()
    }

    private func schedulePending() {
        guard refreshTask == nil, delayedRefresh == nil, !pending.isEmpty else { return }
        // Fixed deadline so continuous changes cannot starve a trailing snapshot.
        let elapsed = pending.contains(.recents) ? lastRecentsRead?.duration(to: .now) : nil
        let delay = refreshDelay ?? model.syncPolicy.recentsDelay(sinceLastRead: elapsed)
        delayedRefresh = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, let self else { return }
            delayedRefresh = nil
            beginRefresh()
        }
    }

    // Session metadata can change the project tree even when projects.db does
    // not move, and older backends do not broadcast projects.changed.
    private func scheduleProjectBackstop() {
        guard projectBackstop == nil else { return }
        let delay = projectBackstopDelay
        projectBackstop = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, let self else { return }
            projectBackstop = nil
            scheduleRefresh(.projects)
        }
    }

    private func beginRefresh() {
        guard refreshTask == nil, !pending.isEmpty else { return }
        let work = pending
        pending = []
        let explicit = work.contains(.authenticate)
        if work.contains(.recents) { lastRecentsRead = explicit ? nil : .now }
        if explicit {
            // A successful recents read must not reveal a recovering gateway's old project tree.
            if reachability != .connected {
                verifyingConnection = issue == nil ? .connecting : .reconnecting
                projectSessions = [:]
            }
            isRefreshing = true
        }
        let generation = connectionGeneration
        refreshTask = Task(priority: explicit ? .userInitiated : .utility) { [weak self] in
            guard let self else { return }
            await performRefresh(work, generation: generation)
            guard generation == connectionGeneration else { return }
            refreshTask = nil
            if explicit {
                let wasVerifying = verifyingConnection != nil
                verifyingConnection = nil
                isRefreshing = false
                if wasVerifying { activityChanges.send() }
            }
            if pending.contains(.authenticate) { beginRefresh() } else { schedulePending() }
        }
    }

    private func acceptsRead(_ generation: UInt64) -> Bool {
        !Task.isCancelled && !stopped && generation == connectionGeneration
    }

    private func waitForConversationOpen(_ generation: UInt64) async -> Bool {
        // The transcript cache is shared by owning tabs and detached chats.
        while acceptsRead(generation),
            model.sessionResumeTask != nil || model.isRestoringSession
                || model.sessionTranscriptCache.foregroundReads > 0
        {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
        }
        return acceptsRead(generation)
    }

    private func performRefresh(_ work: Refresh, generation: UInt64) async {
        guard acceptsRead(generation) else { return }
        do {
            if work.contains(.authenticate) || !authenticated {
                // A public status response and socket pong alone do not verify
                // authenticated session reads on older or proxied gateways.
                let live = try await rpc.sessions(limit: 1)
                guard live["sessions"] is [[String: Any]] else { throw HermesGateway.GatewayError.malformedResponse }
                guard acceptsRead(generation) else { return }
                authenticated = true
            }
            if work.contains(.recents) || issue != nil {
                guard await waitForConversationOpen(generation) else { return }
                let response = UncheckedTranscriptValue(value: try await rpc.allProfileSidebarSessions(limit: 100))
                guard acceptsRead(generation) else { return }
                let rows = try await Task.detached(priority: .utility) {
                    let rows = try DockModel.parseAllBotSessions(response.value)
                    return SidebarAgentGrouping.sortedNewestFirst(rows, tieBreakByID: true)
                }.value
                guard acceptsRead(generation) else { return }
                firstSidebarPageIsFull = DockModel.sidebarResponseHasFullPage(response.value)
                let merged = DockModel.mergingSidebarHistory(rows, with: olderSidebarRows)
                publishIndex(merged.isEmpty ? .empty : .ready(merged))
                for row in rows { ConversationWindowStore.shared.retitle(row, gatewayID: id) }
            }
        } catch {
            guard acceptsRead(generation) else { return }
            authenticated = false
            let message = model.hermesConnectionIssue ?? DockModel.safeUserDiagnostic(error.localizedDescription)
            publishIndex(DockModel.failedOrStale(index, safeMessage: message))
            return
        }
        if work.contains(.projects), await waitForConversationOpen(generation) {
            projectBackstop?.cancel()
            projectBackstop = nil
            await refreshProjects(generation: generation)
        }
    }

    private func refreshProjects(generation: UInt64) async {
        let profileID = model.sessionProfileID ?? "default"
        let scope = projectScopeGeneration
        do {
            let payload = try await rpc.projectsTree(profileID: profileID)
            guard acceptsRead(generation), scope == projectScopeGeneration else { return }
            guard let rows = payload["projects"] as? [[String: Any]] else {
                throw HermesGateway.GatewayError.malformedResponse
            }
            let profiles = Dictionary(
                rows.compactMap { row -> (String, String)? in
                    let preview = (row["previewSessions"] as? [[String: Any]])?.first
                    guard let id = row["id"] as? String,
                        let owner = row["profile"] as? String ?? preview?["profile"] as? String
                    else { return nil }
                    return (id, owner)
                }, uniquingKeysWith: { first, _ in first })
            let parsed = await ControlCenterModel.parseProjectsOffMain(payload)
            guard acceptsRead(generation), scope == projectScopeGeneration else { return }
            let next = parsed.filter(\.isRenderableProject).map {
                GatewayProject(summary: $0, profileID: profiles[$0.id] ?? profileID)
            }
            let membership = Dictionary(
                next.map { ($0.id, $0.summary.sessionIDs) }, uniquingKeysWith: { first, _ in first })
            // A hydration started against old membership must not land in the new tree.
            for project in projects where membership[project.id] != project.summary.sessionIDs {
                projectReads.removeValue(forKey: project.id)?.task.cancel()
                projectSessions[project.id] = nil
            }
            if projects != next { projects = next }
            if projectsIssue != nil { projectsIssue = nil }
        } catch {
            guard acceptsRead(generation), scope == projectScopeGeneration else { return }
            let message = "Remote projects are unavailable. Refresh this gateway to retry."
            if projectsIssue != message { projectsIssue = message }
        }
    }

    func loadSessions(in project: GatewayProject) async {
        guard canStartChat, projects.contains(where: { $0.id == project.id }), projectReads[project.id] == nil
        else { return }
        let previous = projectSessions[project.id]
        let token = UUID()
        let generation = connectionGeneration
        projectSessions[project.id] = .loading
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                if generation == connectionGeneration, !Task.isCancelled {
                    projectReads[project.id] = nil
                }
            }
            do {
                let payload = try await rpc.projectSessions(projectID: project.summary.id, profileID: project.profileID)
                guard acceptsRead(generation) else { return }
                guard let confirmed = payload["project"] as? [String: Any],
                    confirmed["id"] as? String == project.summary.id
                else { throw HermesGateway.GatewayError.malformedResponse }
                let parsed = await ControlCenterModel.parseProjectSessionsOffMain(payload)
                guard acceptsRead(generation), projectReads[project.id]?.token == token else { return }
                let rows = parsed.map { session($0, in: project) }
                projectSessions[project.id] = rows.isEmpty ? .empty : .ready(rows)
            } catch {
                guard acceptsRead(generation) else { return }
                projectSessions[project.id] = DockModel.failedOrStale(
                    previous ?? .empty, safeMessage: "Could not load project chats.")
            }
        }
        projectReads[project.id] = ProjectRead(token: token, task: task, previous: previous)
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        // If this caller cancelled, don't overwrite a later hydration of this ID.
        if Task.isCancelled, generation == connectionGeneration, projectSessions[project.id] == .loading,
            projectReads[project.id]?.token == token
        {
            projectReads[project.id] = nil
            projectSessions[project.id] = previous
        }
    }

    /// Date sorting must not hydrate closed folders or sort their full history.
    func lastProjectActivity(_ project: GatewayProject) -> Date? {
        _ = index
        var newest: Date?
        func consider(_ row: HermesSession) {
            guard !row.isHidden, row.appearsInSessionList, !hiddenSessionIDs.contains(row.scopedID),
                sidebarBotChats.includes(row), let date = row.lastUpdatedAt
            else { return }
            newest = max(newest ?? date, date)
        }
        for id in project.summary.sessionIDs {
            for row in indexedSessionsByID[id] ?? [] where (row.profileID ?? "default") == project.profileID {
                consider(row)
            }
        }
        switch projectSessions[project.id] {
        case .ready(let rows), .stale(let rows, _): rows.forEach(consider)
        default: break
        }
        for preview in project.summary.previewSessions ?? [] { consider(session(preview, in: project)) }
        return newest
    }

    func sessions(in project: GatewayProject) -> [HermesSession] {
        let hydrated: [HermesSession]
        switch projectSessions[project.id] {
        case .ready(let rows), .stale(let rows, _): hydrated = rows
        default: hydrated = []
        }
        // Track index replacement even though the derived lookups are observation-ignored.
        _ = index
        let knownHidden = hiddenSessionIDs
        var recent: [HermesSession] = []
        for id in project.summary.sessionIDs {
            for row in indexedSessionsByID[id] ?? [] where (row.profileID ?? "default") == project.profileID {
                recent.append(row)
            }
        }
        let preview = (project.summary.previewSessions ?? []).map { session($0, in: project) }
        var seen = Set<ProfileScopedID>()
        return SidebarAgentGrouping.sortedNewestFirst(
            (recent + hydrated + preview).filter {
                seen.insert($0.scopedID).inserted && !$0.isHidden && $0.appearsInSessionList
                    && !knownHidden.contains($0.scopedID)
            }, tieBreakByID: true)
    }

    func project(for session: HermesSession) -> GatewayProject? {
        let current = projects
        if projectLookup == nil { projectLookup = GatewayProjectLookup(current) }
        return projectLookup?.project(for: session)
    }

    func projectName(for session: HermesSession) -> String? {
        project(for: session).map { SessionNavSidebarSnapshot.projectDisplayName($0.name) }
    }

    func searchInput(profileID: String?) -> GatewaySessionSearch? {
        guard reachability == .connected else { return nil }
        return GatewaySessionSearch(
            gatewayID: id, name: settings.name, profileID: profileID, botChats: sidebarBotChats,
            sessions: sessions, indexed: indexedSessions, projects: sidebarProjects, hydrated: projectSessions)
    }

    func matchingSessions(_ query: String) -> [HermesSession] {
        searchInput(profileID: nil)?.matches(query) ?? []
    }

    private func session(_ summary: SessionSummary, in project: GatewayProject) -> HermesSession {
        projectConversation(summary, profileID: project.profileID)
    }

    func projectConversation(_ summary: SessionSummary, profileID: String?) -> HermesSession {
        let fallback = profileID ?? model.profileScopeID ?? "default"
        let row = summary.projectConversation(profileID: fallback)
        return indexedSessionsByID[row.id]?.first { $0.scopedID == row.scopedID } ?? row
    }

    func open(_ session: HermesSession) {
        if panes.focusOpenSession(session.id, profileID: session.profileID) { return }
        panes.focusWorkspaceConversation()
        if model.navigationSessionID == session.id && model.sessionProfileID == session.profileID,
            model.sessionTranscriptLoadState.failureMessage == nil
        {
            return
        }
        model.resumeSession(session)
    }

    func retryChat() {
        if panes.focusedProjection != nil, let pane = panes.activePanel {
            panes.retry(pane.id)
            return
        }
        if canStartChat, let sessionID = model.navigationSessionID,
            model.sessionTranscriptLoadState.failureMessage != nil
        {
            model.resumeSession(
                HermesSession(
                    id: sessionID, profileID: model.sessionProfileID, title: model.currentSessionTitle ?? "",
                    preview: "", startedAt: nil, messageCount: 0, source: ""))
        } else {
            refresh()
        }
    }

    func newChat(in project: GatewayProject? = nil, profileID: String? = nil) {
        guard canStartChat else { return }
        let profileID = project?.profileID ?? profileID ?? activeConversation.sessionProfileID
        panes.focusWorkspaceConversation()
        model.newChat(projectPath: project?.name, profileID: profileID)
        model.requestComposerFocus()
    }

    func indexedChatSession(_ session: HermesSession) -> HermesSession? {
        let profile = session.profileID ?? model.profileScopeID ?? "default"
        let matches: (HermesSession) -> Bool = { $0.id == session.id && ($0.profileID ?? "default") == profile }
        if let row = indexedSessions.first(where: matches) { return row }
        for projection in projectSessions.values {
            switch projection {
            case .ready(let rows), .stale(let rows, _):
                if let row = rows.first(where: matches) { return row }
            default: break
            }
        }
        return nil
    }

    func togglePin(_ session: HermesSession) {
        guard canStartChat else { return }
        Task {
            if await model.toggleSessionPinned(session, isPinned: session.isPinned) { refresh() }
        }
    }

    func rename(_ session: HermesSession, title: String) async -> Bool {
        guard canStartChat else { return false }
        let changed = await model.renameSession(session, title: title)
        if changed {
            if let paneID = SessionPaneDrag(session: session, gatewayID: id).destination.paneID {
                panes.retitle(paneID, to: title)
            }
            refresh()
        }
        return changed
    }
}
