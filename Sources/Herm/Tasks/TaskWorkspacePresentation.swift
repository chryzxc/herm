import Foundation

/// Which slice of Hermes Kanban the Tasks page shows. Projects are Hermes
/// projects (`p_<hex>`), the same ones that group chats in the sidebar.
enum TaskScope: Hashable {
    /// "Needs you": blocked tasks and tasks in review, regardless of reviewer.
    case inbox
    /// Items from GitHub, GitLab and Jira that aren't tasks yet; nil for every project.
    case toPlan(projectID: String?)
    case all
    case project(String)
    case noProject

    var isToPlan: Bool {
        if case .toPlan = self { return true }
        return false
    }
}

struct TaskStatusSection: Identifiable, Equatable {
    let lane: KanbanLane
    let tasks: [KanbanTaskSummary]
    var id: KanbanLane { lane }
    var title: String { TaskWorkspacePresentation.title(for: lane) }
}

struct TaskProjectEntry: Identifiable, Equatable {
    let id: String
    let name: String
    /// The repository path Hermes reports, for the tooltip.
    let path: String
    let count: Int
    /// Tasks not yet done.
    let openCount: Int
    /// GitHub suggestions waiting to be planned here; a project with some is active, not quiet.
    var toPlan = 0
}

struct TaskWorkspaceSnapshot: Equatable {
    let sections: [TaskStatusSection]
    let inboxCount: Int
    let allCount: Int
    let noProjectCount: Int
    /// Not-done counts for the section panel, which tracks outstanding work.
    let allOpenCount: Int
    let noProjectOpenCount: Int
    /// Hermes order; see `activeProjects` and `idleProjects` for display.
    let projects: [TaskProjectEntry]

    var visibleCount: Int { sections.reduce(0) { $0 + $1.tasks.count } }
    var openCount: Int { sections.filter { $0.lane != .done }.reduce(0) { $0 + $1.tasks.count } }

    func attentionTasks(excluding parked: Set<KanbanTaskIdentity>) -> [KanbanTaskSummary] {
        sections.filter { $0.lane == .blocked || $0.lane == .review }
            .flatMap(\.tasks).filter { !parked.contains($0.taskIdentity) }
    }

    /// Projects with open work or something to plan, busiest first.
    var activeProjects: [TaskProjectEntry] {
        projects.filter { $0.openCount > 0 || $0.toPlan > 0 }.sorted {
            ($0.openCount, $1.name.lowercased()) > ($1.openCount, $0.name.lowercased())
        }
    }

    /// Projects with nothing open or to plan, alphabetically.
    var idleProjects: [TaskProjectEntry] {
        projects.filter { $0.openCount == 0 && $0.toPlan == 0 }.sorted { $0.name.lowercased() < $1.name.lowercased() }
    }
}

/// Pure projection from the global Kanban list to the Tasks page. Hermes owns
/// every task and project; this only filters, groups, and orders them.
enum TaskWorkspacePresentation {
    static func isWorkSectionFolded(
        _ lane: KanbanLane, override: Bool?, hasOpenMatches: Bool, isFiltered: Bool
    ) -> Bool {
        override ?? (lane == .done && hasOpenMatches && !isFiltered)
    }

    static func listSubtitle(
        _ snapshot: TaskWorkspaceSnapshot, scope: TaskScope, loadState: TaskListLoadState,
        parked: Set<KanbanTaskIdentity>
    ) -> String {
        switch loadState {
        case .loading: return "Loading tasks…"
        case .failed(_, let stale): return stale ? "Showing last loaded tasks" : "Tasks unavailable"
        case .loaded: break
        }
        if scope == .inbox {
            let tasks = snapshot.attentionTasks(excluding: parked)
            let blocked = tasks.filter { KanbanBoardPresentation.lane(for: $0.status) == .blocked }.count
            let review = tasks.count - blocked
            let parts = [blocked > 0 ? "\(blocked) blocked" : nil, review > 0 ? "\(review) in review" : nil]
            return tasks.isEmpty ? "Nothing blocked or in review" : parts.compactMap { $0 }.joined(separator: ", ")
        }
        guard snapshot.visibleCount > 0 else { return "No tasks" }
        let open = snapshot.openCount
        let done = snapshot.visibleCount - open
        return done == 0 ? "\(open) open" : "\(open) open, \(done) done"
    }

    /// Tracker reading order: incoming work first, finished work last.
    static let sectionOrder: [KanbanLane] = [.triage, .todo, .ready, .running, .blocked, .review, .scheduled, .done]

    static func title(for lane: KanbanLane) -> String {
        switch lane {
        case .running: "In progress"
        case .review: "In review"
        default: lane.rawValue
        }
    }

    static func make(
        tasks: [KanbanTaskSummary], projects: [ProjectSummary], scope: TaskScope, toPlan: [String: Int] = [:]
    ) -> TaskWorkspaceSnapshot {
        let live = tasks.filter { !isArchived($0) }
        let renderable = projects.filter(\.isRenderableProject)
        let visible = live.filter { includes($0, in: scope) }

        var byLane: [KanbanLane: [KanbanTaskSummary]] = [:]
        for task in visible {
            byLane[KanbanBoardPresentation.lane(for: task.status), default: []].append(task)
        }
        let sections = sectionOrder.map { lane in
            TaskStatusSection(lane: lane, tasks: ordered(byLane[lane] ?? [], lane: lane))
        }

        var countByProject: [String: Int] = [:]
        var openByProject: [String: Int] = [:]
        for task in live {
            guard let projectID = task.projectID else { continue }
            countByProject[projectID, default: 0] += 1
            if KanbanBoardPresentation.lane(for: task.status) != .done { openByProject[projectID, default: 0] += 1 }
        }
        let names = displayNames(for: renderable)
        return TaskWorkspaceSnapshot(
            sections: sections,
            inboxCount: live.filter { includes($0, in: .inbox) }.count,
            allCount: live.count,
            noProjectCount: live.filter { $0.projectID == nil }.count,
            allOpenCount: live.filter(isOpen).count,
            noProjectOpenCount: live.filter { $0.projectID == nil && isOpen($0) }.count,
            projects: renderable.map {
                TaskProjectEntry(
                    id: $0.id, name: names[$0.id] ?? $0.name, path: $0.name, count: countByProject[$0.id] ?? 0,
                    openCount: openByProject[$0.id] ?? 0, toPlan: toPlan[$0.id] ?? 0)
            }
        )
    }

    static func includes(_ task: KanbanTaskSummary, in scope: TaskScope) -> Bool {
        switch scope {
        case .all: true
        case .inbox: [.blocked, .review].contains(KanbanBoardPresentation.lane(for: task.status))
        case .project(let id): task.projectID == id
        case .noProject: task.projectID == nil
        // To plan lists items that aren't tasks yet, never tasks.
        case .toPlan: false
        }
    }

    static func title(for scope: TaskScope, projects: [ProjectSummary]) -> String {
        switch scope {
        case .inbox: "Needs you"
        case .toPlan(nil): "To plan"
        case .toPlan(let id?):
            "To plan: " + (displayNames(for: projects.filter(\.isRenderableProject))[id] ?? "Project")
        case .all: "All tasks"
        case .noProject: "No project"
        case .project(let id): displayNames(for: projects.filter(\.isRenderableProject))[id] ?? "Project"
        }
    }

    /// The sidebar stores a repository path as a project's name; show its
    /// folder, adding the parent folder when two projects share a folder name.
    static func displayNames(for projects: [ProjectSummary]) -> [String: String] {
        let components = projects.map { project -> (id: String, parts: [String]) in
            let name = project.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard name.hasPrefix("/") else { return (project.id, [name]) }
            let parts = URL(fileURLWithPath: name).pathComponents.filter { $0 != "/" }
            return (project.id, parts.isEmpty ? [name] : parts)
        }
        let shortCounts = Dictionary(grouping: components, by: { $0.parts.last ?? "" }).mapValues(\.count)
        var names: [String: String] = [:]
        for entry in components {
            let short = entry.parts.last ?? entry.id
            names[entry.id] =
                (shortCounts[short] ?? 0) > 1 && entry.parts.count > 1
                ? entry.parts.suffix(2).joined(separator: "/") : short
        }
        return names
    }

    /// Short project name for a task's project tag, or nil when it has none.
    static func projectName(for projectID: String?, projects: [TaskProjectEntry]) -> String? {
        guard let projectID else { return nil }
        return projects.first { $0.id == projectID }?.name
    }

    /// Hermes priorities are integers (higher runs sooner); show them as 0–3 bars.
    static func priorityLevel(_ priority: String?) -> Int {
        guard let priority, let value = Int(priority.trimmingCharacters(in: .whitespaces)), value > 0 else {
            return 0
        }
        if value >= 80 { return 3 }
        if value >= 40 { return 2 }
        return 1
    }

    private static func isOpen(_ task: KanbanTaskSummary) -> Bool {
        KanbanBoardPresentation.lane(for: task.status) != .done
    }

    private static func isArchived(_ task: KanbanTaskSummary) -> Bool {
        task.status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "archived"
    }

    /// Done is history, newest first; queues follow dispatch priority, then the newest.
    private static func ordered(_ tasks: [KanbanTaskSummary], lane: KanbanLane) -> [KanbanTaskSummary] {
        if lane == .done {
            return tasks.sorted {
                ($0.completedAt ?? .distantPast, $0.id) > ($1.completedAt ?? .distantPast, $1.id)
            }
        }
        return tasks.sorted {
            let lhs = Int($0.priority ?? "") ?? 0
            let rhs = Int($1.priority ?? "") ?? 0
            if lhs != rhs { return lhs > rhs }
            return ($0.createdAt ?? .distantPast) > ($1.createdAt ?? .distantPast)
        }
    }
}
