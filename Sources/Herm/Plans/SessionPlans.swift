import Combine
import Foundation

/// A plan this session owns: a Hermes `/plan` file it named, or a Markdown file someone
/// linked to it. Herm only reads the file. Agents rarely tick a plan's checkboxes, so
/// progress falls back to the session's task list where its items name plan steps.
struct SessionPlan: Equatable, Identifiable, Sendable {
    enum Progress: Equatable, Sendable {
        /// The file's own checkboxes.
        case file
        /// The session's Hermes task list, matched to steps by title.
        case taskList
    }

    let path: String
    let title: String
    let modifiedAt: Date?
    /// Nil until the file or the task list marks progress.
    let done: Int?
    let total: Int?
    let blocked: Int
    let nextUp: String?
    var source: Progress? = nil
    var isLinked = false
    /// A linked file that is gone or unreadable; its numbers are never kept.
    var isMissing = false

    var id: String { path }
    var fileName: String { (path as NSString).lastPathComponent }
}

enum SessionPlans {
    /// Plans whose file name the session's chat mentions, newest first. A plan in the
    /// folder that this session never named belongs to another session and is left out.
    static func mentioned(_ plans: [PlanArtifactSummary], in texts: [String]) -> [PlanArtifactSummary] {
        let normalized = texts.map { $0.precomposedStringWithCanonicalMapping as NSString }
        return plans.filter { mentions(($0.relativePath as NSString).lastPathComponent, in: normalized) }
    }

    private static func mentions(_ filename: String, in normalized: [NSString]) -> Bool {
        let name = filename.precomposedStringWithCanonicalMapping
        return normalized.contains { matches(name, in: $0) }
    }

    private static func matches(_ name: String, in text: NSString) -> Bool {
        !Task.isCancelled && text.range(of: name, options: .literal).location != NSNotFound
    }

    static func plan(
        path: String, title: String, modifiedAt: Date?, text: String, tasks: [TodoPlan.Item] = []
    ) -> SessionPlan {
        plan(
            path: path, title: title, modifiedAt: modifiedAt, map: SpecMapParser.parse(text, fallbackTitle: title),
            tasks: tasks)
    }

    private static func plan(
        path: String, title: String, modifiedAt: Date?, map: SpecMap, tasks: [TodoPlan.Item]
    ) -> SessionPlan {
        let title = map.title.isEmpty ? title : map.title
        if let progress = map.progress {
            return SessionPlan(
                path: path, title: title, modifiedAt: modifiedAt, done: progress.done, total: progress.total,
                blocked: progress.blocked, nextUp: map.nextUp?.title, source: .file)
        }
        if let progress = map.taskListProgress(tasks.map { ($0.content, $0.status) }) {
            return SessionPlan(
                path: path, title: title, modifiedAt: modifiedAt, done: progress.done, total: progress.total,
                blocked: 0, nextUp: progress.current, source: .taskList)
        }
        return SessionPlan(
            path: path, title: title, modifiedAt: modifiedAt, done: nil, total: nil, blocked: 0, nextUp: nil)
    }

    /// Reads the workspace's plans folder and the linked files; run off the main actor.
    static func load(
        workspace: String?, texts: [String], linked: [String], tasks: [TodoPlan.Item]
    ) -> [SessionPlan] {
        var loader = Loader()
        return loader.load(workspace: workspace, newTexts: texts, linked: linked, tasks: tasks)
    }

    struct Mentions: Sendable {
        private enum Match: Sendable {
            case absent
            case found(in: String)
        }

        private var texts: Set<String> = []
        private var matches: [String: Match] = [:]

        mutating func update(filenames: Set<String>, newTexts: [String]?) -> Set<String> {
            let updated = newTexts.map(Set.init) ?? texts
            let added = newTexts.map { _ in updated.subtracting(texts) } ?? []
            func normalize(_ texts: Set<String>) -> [(String, NSString)] {
                texts.map { ($0, $0.precomposedStringWithCanonicalMapping as NSString) }
            }
            let additions = normalize(added)
            var allTexts: [(String, NSString)]?
            var next: [String: Match] = [:]
            var mentioned = Set<String>()
            for filename in filenames {
                guard !Task.isCancelled else { return [] }
                let candidates: [(String, NSString)]
                switch matches[filename] {
                case .found(let text) where updated.contains(text):
                    next[filename] = .found(in: text)
                    mentioned.insert(filename)
                    continue
                case .absent:
                    candidates = additions
                case .found, nil:
                    if allTexts == nil { allTexts = normalize(updated) }
                    candidates = allTexts ?? []
                }
                let name = filename.precomposedStringWithCanonicalMapping
                if let match = candidates.first(where: { SessionPlans.matches(name, in: $0.1) }) {
                    next[filename] = .found(in: match.0)
                    mentioned.insert(filename)
                } else {
                    next[filename] = .absent
                }
            }
            guard !Task.isCancelled else { return [] }
            texts = updated
            matches = next
            return mentioned
        }
    }

    /// One transcript mention index per visible rail. Files are shared across rails.
    struct Loader: Sendable {
        private var mentions = Mentions()

        mutating func load(
            workspace: String?, newTexts: [String]?, linked: [String], tasks: [TodoPlan.Item],
            discoveryMaxAge: TimeInterval = 0
        ) -> [SessionPlan] {
            var plans: [SessionPlan] = []
            if let workspace {
                let service = PlanArtifactService(projectRoot: URL(fileURLWithPath: workspace))
                let files = PlanFileCache.shared.candidates(in: service, maxAge: discoveryMaxAge)
                let names = mentions.update(filenames: Set(files.map(\.lastPathComponent)), newTexts: newTexts)
                for file in files where names.contains(file.lastPathComponent) {
                    guard !Task.isCancelled else { return [] }
                    guard let validated = try? service.sourceURL(relativePath: service.relativePath(for: file))
                    else { continue }
                    guard
                        let entry = PlanFileCache.shared.plan(
                            at: validated, maxBytes: service.maxArtifactBytes, linked: false,
                            title: { service.railTitle(at: validated, contents: $0) })
                    else { continue }
                    plans.append(
                        plan(
                            path: file.path, title: entry.1.title, modifiedAt: entry.0.modifiedAt,
                            map: entry.1, tasks: tasks))
                }
                plans.sort {
                    if $0.modifiedAt != $1.modifiedAt {
                        return ($0.modifiedAt ?? .distantPast) > ($1.modifiedAt ?? .distantPast)
                    }
                    return $0.path.localizedStandardCompare($1.path) == .orderedAscending
                }
            } else {
                _ = mentions.update(filenames: [], newTexts: newTexts)
            }
            var paths = Set(plans.map(\.path))
            for path in linked where paths.insert(path).inserted {
                guard !Task.isCancelled else { return [] }
                let file = URL(fileURLWithPath: path)
                let title = file.deletingPathExtension().lastPathComponent
                if let (revision, map) = PlanFileCache.shared.plan(
                    at: file, maxBytes: PlanFileCache.maximumPlanBytes, linked: true, title: { _ in title })
                {
                    var value = plan(path: path, title: title, modifiedAt: revision.modifiedAt, map: map, tasks: tasks)
                    value.isLinked = true
                    plans.append(value)
                } else {
                    plans.append(
                        SessionPlan(
                            path: path, title: title, modifiedAt: nil, done: nil, total: nil, blocked: 0,
                            nextUp: nil, isLinked: true, isMissing: true))
                }
            }
            return plans
        }
    }

    /// Asks Hermes to name its task list after the plan's steps, which agents keep up to
    /// date anyway; the plan file is left alone. The chip is never sent automatically.
    static func trackProgressContext(path: String, title: String) -> ChatContext {
        ChatContext(
            id: "plan-track:\(path)", title: "Track progress · \(title)",
            body: """
                Follow the plan at \(path). Keep your task list with one task per step of the \
                plan, named exactly as the step is in the plan, and update each task as you work. \
                You don't need to edit the plan file.
                """)
    }
}

/// Markdown files linked to a session's rail as plans, a local preference keyed by session.
enum LinkedPlans {
    private static let key = "herm.linkedPlans.v1"
    @MainActor private static let updates = PassthroughSubject<(sessionID: String, path: String, linked: Bool), Never>()

    /// The rail and detached previews can change the same link independently.
    @MainActor
    static func changes(sessionID: String?, path: String?) -> AnyPublisher<Bool, Never> {
        updates.filter { $0.sessionID == sessionID && $0.path == path }.map(\.linked).eraseToAnyPublisher()
    }

    static func paths(sessionID: String, defaults: UserDefaults = .standard) -> [String] {
        (defaults.dictionary(forKey: key) as? [String: [String]])?[sessionID] ?? []
    }

    @MainActor
    static func set(_ path: String, linked: Bool, sessionID: String, defaults: UserDefaults = .standard) {
        var all = defaults.dictionary(forKey: key) as? [String: [String]] ?? [:]
        var paths = all[sessionID] ?? []
        guard paths.contains(path) != linked else { return }
        paths.removeAll { $0 == path }
        if linked { paths.append(path) }
        all[sessionID] = paths.isEmpty ? nil : paths
        defaults.set(all, forKey: key)
        updates.send((sessionID, path, linked))
    }
}

extension DockModel {
    /// The session's latest task list, even from an earlier turn: a step it closed then
    /// still counts as done in the plan.
    var planTasks: [TodoPlan.Item] {
        guard let plan = todoPlan, currentSessionIDs.contains(plan.sessionID) else { return [] }
        return plan.items
    }
}

extension DockModel {
    func isPlanLinked(_ path: String) -> Bool {
        navigationSessionID.map { LinkedPlans.paths(sessionID: $0).contains(path) } ?? false
    }

    /// Links or unlinks a file as one of this session's plans; returns whether it is linked.
    func setPlan(_ path: String, linked: Bool) -> Bool {
        guard let id = navigationSessionID else { return false }
        LinkedPlans.set(path, linked: linked, sessionID: id)
        return linked
    }
}
