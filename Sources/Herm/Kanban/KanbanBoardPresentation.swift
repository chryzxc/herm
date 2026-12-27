import Foundation

enum KanbanLane: String, CaseIterable, Identifiable, Hashable {
    case triage = "Triage"
    case todo = "Todo"
    case ready = "Ready"
    case running = "Running"
    case review = "Review"
    case scheduled = "Scheduled"
    case blocked = "Blocked"
    case done = "Done"

    var id: String { rawValue }

    /// The Hermes status a card takes when dropped into this lane.
    var status: String { rawValue.lowercased() }

    /// System-owned lanes: a card can be dragged out, never in (parity with
    /// the Hermes desktop board). The dispatcher sets Running and Review;
    /// Scheduled needs a wake-up time only an agent or the CLI can attach.
    var lockedDropReason: String? {
        switch self {
        case .running: "Running is set by the dispatcher when a worker claims the card."
        case .review: "Review is entered by the dispatcher when a review agent takes the card."
        case .scheduled: "Scheduled needs a wake-up time, so agents set it. Cards can’t be dragged into it."
        default: nil
        }
    }
}

/// What dropping a card on a lane does.
enum KanbanDropOutcome: Equatable {
    /// Same lane; nothing to do.
    case none
    /// A plain workflow move (Triage, Todo, Ready).
    case move(KanbanLane)
    /// A move that releases a worker claim; it is confirmed first, like the
    /// card menu's Done and Block.
    case confirm(KanbanTaskAction)
    case refused(String)
}

struct KanbanBoardPresentation {
    struct Snapshot {
        let tasksByLane: [KanbanLane: [KanbanTaskSummary]]
        let botByAssignee: [String: BotSummary]
        let visibleBotByAssignee: [String: BotSummary]

        var totalCount: Int { tasksByLane.values.reduce(0) { $0 + $1.count } }

        func tasks(in lane: KanbanLane) -> [KanbanTaskSummary] {
            tasksByLane[lane] ?? []
        }

        /// Shows a dropped card at its drop slot while Hermes applies the move.
        func placing(_ taskID: String, in lane: KanbanLane, at index: Int) -> Snapshot {
            guard let source = tasksByLane.first(where: { $0.value.contains { $0.id == taskID } })?.key,
                source != lane, let task = tasksByLane[source]?.first(where: { $0.id == taskID })
            else { return self }
            var lanes = tasksByLane
            lanes[source]?.removeAll { $0.id == taskID }
            var target = lanes[lane] ?? []
            target.insert(task, at: min(max(index, 0), target.count))
            lanes[lane] = target
            return Snapshot(
                tasksByLane: lanes, botByAssignee: botByAssignee, visibleBotByAssignee: visibleBotByAssignee)
        }

        func bot(for assignee: String?) -> BotSummary? {
            guard let assignee else { return nil }
            return botByAssignee[KanbanBoardPresentation.normalized(assignee)]
        }

        func visibleBot(for assignee: String?) -> BotSummary? {
            guard let assignee else { return nil }
            return visibleBotByAssignee[KanbanBoardPresentation.normalized(assignee)]
        }
    }

    static func makeSnapshot(
        tasks: [KanbanTaskSummary],
        bots: [BotSummary],
        visibleBots: [BotSummary]? = nil
    ) -> Snapshot {
        var tasksByLane = Dictionary(uniqueKeysWithValues: KanbanLane.allCases.map { ($0, [KanbanTaskSummary]()) })
        for task in tasks {
            tasksByLane[lane(for: task.status), default: []].append(task)
        }

        var botByAssignee: [String: BotSummary] = [:]
        for bot in bots {
            botByAssignee[normalized(bot.id)] = bot
        }
        var visibleBotByAssignee: [String: BotSummary] = [:]
        for bot in visibleBots ?? bots {
            visibleBotByAssignee[normalized(bot.id)] = bot
        }

        return Snapshot(
            tasksByLane: tasksByLane,
            botByAssignee: botByAssignee,
            visibleBotByAssignee: visibleBotByAssignee
        )
    }

    /// The rail marker: the most urgent lane with live work (blocked, then review, then running) and its count.
    static func railAttention(statuses: [String]) -> (lane: KanbanLane, count: Int)? {
        let lanes = statuses.map(lane(for:))
        for lane in [KanbanLane.blocked, .review, .running] {
            let count = lanes.count { $0 == lane }
            if count > 0 { return (lane, count) }
        }
        return nil
    }

    static func lane(for rawStatus: String) -> KanbanLane {
        knownLane(for: rawStatus) ?? .todo
    }

    /// A linked card can report a newer status than the lanes on this board.
    static func knownLane(for rawStatus: String) -> KanbanLane? {
        let status = normalized(rawStatus).replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
        if ["done", "completed", "complete", "archived"].contains(status) { return .done }
        if ["blocked", "failed", "error"].contains(status) { return .blocked }
        return switch status {
        case "triage": KanbanLane.triage
        case "todo": KanbanLane.todo
        case "ready": KanbanLane.ready
        case "running", "active", "in_progress", "inprogress", "working": KanbanLane.running
        case "review": KanbanLane.review
        case "scheduled": KanbanLane.scheduled
        default: nil
        }
    }

    static func dropOutcome(taskStatus: String, target: KanbanLane) -> KanbanDropOutcome {
        guard lane(for: taskStatus) != target else { return .none }
        if let reason = target.lockedDropReason { return .refused(reason) }
        return switch target {
        case .done: .confirm(.complete)
        case .blocked: .confirm(.block)
        default: .move(target)
        }
    }

    static func cardDetail(_ detail: String?) -> String? {
        guard let detail else { return nil }
        let lines =
            detail
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().hasPrefix("TASK_ID:") }
            .map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "OBJECTIVE:", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }
        let normalized = lines.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? nil : normalized
    }

    /// Minute-resolution age for card footers, e.g. "now", "5m", "8h", "2d".
    static func compactAge(since date: Date, now: Date) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        if minutes < 1 { return "now" }
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h" }
        let days = hours / 24
        if days < 7 { return "\(days)d" }
        if days < 365 { return "\(days / 7)w" }
        return "\(days / 365)y"
    }

    private static func normalized(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
