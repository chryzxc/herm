import Foundation

/// One line of the plan outline. In Hermes a child task waits on its parent,
/// so a line sits under the task it waits on.
struct TaskPlanLine: Identifiable, Equatable {
    let task: KanbanTaskSummary
    let lane: KanbanLane
    /// 0 starts a chain; each level waits on the line it is drawn under.
    let depth: Int
    /// Unfinished parents other than the one this line is drawn under.
    let otherOpenParents: Int

    var id: KanbanTaskIdentity { task.taskIdentity }
    var isDone: Bool { lane == .done }
}

/// A task and everything that waits on it, in outline order.
struct TaskPlanChain: Identifiable, Equatable {
    /// The first line is the task the rest wait on.
    let lines: [TaskPlanLine]

    var id: KanbanTaskIdentity { lines[0].id }
    var head: TaskPlanLine { lines[0] }
    var doneCount: Int { lines.filter(\.isDone).count }
    var isFinished: Bool { doneCount == lines.count }
}

/// Chains for one project, or for the whole scope when it is not grouped.
struct TaskPlanSection: Identifiable, Equatable {
    let id: String
    /// Nil when the page header already names the section.
    let title: String?
    let projectID: String?
    /// Chains with open work, oldest first so new work lands at the bottom.
    let chains: [TaskPlanChain]
    /// Chains where everything is done, most recently finished first.
    let finished: [TaskPlanChain]

    var isEmpty: Bool { chains.isEmpty && finished.isEmpty }
}

enum TaskPlanOutline {
    struct RevealTarget: Hashable {
        let row: KanbanTaskIdentity
        let chain: KanbanTaskIdentity
        let finishedSection: String?
    }

    static func revealTarget(_ identity: KanbanTaskIdentity?, in sections: [TaskPlanSection]) -> RevealTarget? {
        guard let identity else { return nil }
        for section in sections {
            for chain in section.chains where chain.lines.contains(where: { $0.id == identity }) {
                return RevealTarget(row: identity, chain: chain.id, finishedSection: nil)
            }
            for chain in section.finished where chain.lines.contains(where: { $0.id == identity }) {
                return RevealTarget(row: identity, chain: chain.id, finishedSection: section.id)
            }
        }
        return nil
    }

    /// Builds the outline. `tasks` is the scoped list; `allTasks` resolves
    /// parents outside it; `parents` maps task IDs to the IDs they wait on.
    static func sections(
        tasks: [KanbanTaskSummary], allTasks: [KanbanTaskSummary], parents: [KanbanTaskIdentity: [String]],
        groupByProject: Bool, projects: [TaskProjectEntry], projectOrder: [TaskProjectOrder.Row]? = nil
    ) -> [TaskPlanSection] {
        let everywhere = taskIndex(allTasks)
        guard groupByProject else {
            let (open, finished) = chains(tasks: tasks, everywhere: everywhere, parents: parents)
            return [TaskPlanSection(id: "scope", title: nil, projectID: nil, chains: open, finished: finished)]
        }
        let byProject = Dictionary(grouping: tasks) { $0.projectID ?? "" }
        let known = Set(projects.map(\.id))
        // Busiest projects first, matching the section panel; tasks from
        // another profile's project and unlinked tasks come last.
        let defaultOrder =
            projects.sorted {
                ($0.openCount, $1.name.lowercased()) > ($1.openCount, $0.name.lowercased())
            }.map { ($0.id, Optional($0.name)) }
            + byProject.keys.filter { !$0.isEmpty && !known.contains($0) }.sorted().map {
                ($0, Optional("Other project"))
            }
            + [("", Optional("No project"))]
        let names = Dictionary(defaultOrder, uniquingKeysWith: { first, _ in first })
        let preferred = (projectOrder ?? []).map { row in
            switch row {
            case .project(let id): id
            case .noProject: ""
            }
        }
        let preferredSet = Set(preferred)
        let order =
            preferred.compactMap { id in names[id].map { (id, $0) } }
            + defaultOrder.filter { !preferredSet.contains($0.0) }
        return order.compactMap { id, title in
            guard let group = byProject[id], !group.isEmpty else { return nil }
            let (open, finished) = chains(tasks: group, everywhere: everywhere, parents: parents)
            return TaskPlanSection(
                id: id.isEmpty ? "none" : id, title: title, projectID: id.isEmpty ? nil : id, chains: open,
                finished: finished)
        }
    }

    static func chains(
        tasks: [KanbanTaskSummary], allTasks: [KanbanTaskSummary], parents: [KanbanTaskIdentity: [String]]
    ) -> (open: [TaskPlanChain], finished: [TaskPlanChain]) {
        chains(tasks: tasks, everywhere: taskIndex(allTasks), parents: parents)
    }

    private static func taskIndex(_ tasks: [KanbanTaskSummary]) -> [KanbanTaskIdentity: KanbanTaskSummary] {
        Dictionary(tasks.lazy.map { ($0.taskIdentity, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private static func chains(
        tasks: [KanbanTaskSummary], everywhere: [KanbanTaskIdentity: KanbanTaskSummary],
        parents: [KanbanTaskIdentity: [String]]
    ) -> (open: [TaskPlanChain], finished: [TaskPlanChain]) {
        let inSet = taskIndex(tasks)
        let ordered = inSet.values.sorted(by: createdFirst)
        func parentKeys(_ task: KanbanTaskSummary) -> [KanbanTaskIdentity] {
            (parents[task.taskIdentity] ?? []).map { KanbanTaskIdentity(boardSlug: task.boardSlug, taskID: $0) }
        }

        // A task with several parents in view is drawn under the oldest one.
        var drawnUnder: [KanbanTaskIdentity: KanbanTaskIdentity] = [:]
        var children: [KanbanTaskIdentity: [KanbanTaskSummary]] = [:]
        for task in ordered {
            let visibleParents = parentKeys(task).compactMap { inSet[$0] }.sorted(by: createdFirst)
            guard let parent = visibleParents.first, parent.taskIdentity != task.taskIdentity else { continue }
            drawnUnder[task.taskIdentity] = parent.taskIdentity
            children[parent.taskIdentity, default: []].append(task)
        }

        var visited: Set<KanbanTaskIdentity> = []
        func lines(from task: KanbanTaskSummary, depth: Int) -> [TaskPlanLine] {
            guard visited.insert(task.taskIdentity).inserted else { return [] }
            let otherOpen = parentKeys(task).filter { id in
                id != drawnUnder[task.taskIdentity] && everywhere[id].map { lane(of: $0) != .done } == true
            }.count
            let line = TaskPlanLine(task: task, lane: lane(of: task), depth: depth, otherOpenParents: otherOpen)
            return [line] + (children[task.taskIdentity] ?? []).flatMap { lines(from: $0, depth: depth + 1) }
        }

        var built: [TaskPlanChain] = []
        for task in ordered where drawnUnder[task.taskIdentity] == nil {
            built.append(TaskPlanChain(lines: lines(from: task, depth: 0)))
        }
        // Hermes rejects cycles; if one slipped in, its tasks still appear.
        for task in ordered where !visited.contains(task.taskIdentity) {
            built.append(TaskPlanChain(lines: lines(from: task, depth: 0)))
        }
        let finished = built.filter(\.isFinished).sorted {
            (latestCompletion($0) ?? .distantPast) > (latestCompletion($1) ?? .distantPast)
        }
        return (built.filter { !$0.isFinished }, finished)
    }

    /// Where a new line typed at `depth` after `lines` attaches: the nearest
    /// line above it one level up, or nil for a new chain.
    static func parentForNewLine(after lines: [TaskPlanLine], depth: Int) -> TaskPlanLine? {
        guard depth > 0 else { return nil }
        return lines.last { $0.depth == depth - 1 }
    }

    /// The deepest a new line may go after `lines`: one level under the last line.
    static func maxDepthForNewLine(after lines: [TaskPlanLine]) -> Int {
        lines.last.map { $0.depth + 1 } ?? 0
    }

    /// Splits "@forge Fix login" into the bot to assign and the title. Only a
    /// known bot name counts; any other "@word" stays in the title.
    static func draftMention(in text: String) -> Range<String.Index>? {
        guard let last = text.last, !last.isWhitespace else { return nil }
        let start = text.lastIndex(where: \.isWhitespace).map { text.index(after: $0) } ?? text.startIndex
        guard text[start] == "@" else { return nil }
        return start..<text.endIndex
    }

    static func parseDraft(_ text: String, botIDs: [String]) -> (title: String, assignee: String?) {
        var assignee: String?
        var words: [Substring] = []
        for word in text.split(separator: " ", omittingEmptySubsequences: true) {
            if assignee == nil, word.hasPrefix("@"),
                let bot = botIDs.first(where: { $0.caseInsensitiveCompare(word.dropFirst()) == .orderedSame })
            {
                assignee = bot
            } else {
                words.append(word)
            }
        }
        return (words.joined(separator: " "), assignee)
    }

    private static func lane(of task: KanbanTaskSummary) -> KanbanLane {
        KanbanBoardPresentation.lane(for: task.status)
    }

    private static func createdFirst(_ lhs: KanbanTaskSummary, _ rhs: KanbanTaskSummary) -> Bool {
        switch (lhs.createdAt, rhs.createdAt) {
        case (let left?, let right?) where left != right: left < right
        case (.some, nil): true
        case (nil, .some): false
        default: lhs.id < rhs.id
        }
    }

    private static func latestCompletion(_ chain: TaskPlanChain) -> Date? {
        chain.lines.compactMap { $0.task.completedAt ?? $0.task.createdAt }.max()
    }
}
