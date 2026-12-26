import Foundation

/// Which task actions the inspector offers for a task, from its lane and owner.
/// Pure so the rules are tested without a view; the host still filters by what
/// the installed Hermes supports.
enum KanbanInspectorPresentation {
    static func leadTime(created: Date?, completed: Date?) -> Duration? {
        guard let created, let completed, completed >= created else { return nil }
        return .seconds(completed.timeIntervalSince(created))
    }

    static func readableEventNote(_ note: String?, kind: String?) -> String? {
        if note == "initial_status", kind == "blocked" { return "This task was created in Blocked." }
        return note
    }

    static func usesTextPreview(_ text: String, limit: Int) -> Bool {
        !text.dropFirst(limit).isEmpty || text.split(separator: "\n", maxSplits: 4).count > 4
    }

    static func eventStatusTitle(_ status: String) -> String {
        switch status {
        case "running": "Running"
        case "todo": "Todo"
        default: status.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    static func eventContext(_ event: KanbanEventSummary) -> [String] {
        var context: [String] = []
        if let status = event.status {
            let destination = eventStatusTitle(status)
            let source = event.previousStatus.map(eventStatusTitle)
            context.append(source.map { "\($0) → \(destination)" } ?? "Status: \(destination)")
        } else if let source = event.previousStatus {
            context.append("Previous status: \(eventStatusTitle(source))")
        }
        if let requested = event.requestedStatus, requested != event.status {
            context.append("Requested: \(eventStatusTitle(requested))")
        }
        if let run = event.runID { context.append("Run \(run)") }
        return context
    }

    static let minimumWidth: CGFloat = 360
    static let preferredWidth: CGFloat = 420

    /// The one thing the person most likely wants to do next, shown as the panel's primary button.
    enum NextStep: Equatable {
        case assign
        case complete
    }

    static func nextStep(lane: KanbanLane, hasAssignee: Bool) -> NextStep? {
        switch lane {
        case .triage, .todo, .ready, .scheduled: hasAssignee ? nil : .assign
        case .running, .review: .complete
        case .blocked, .done: nil
        }
    }

    enum Recovery: Equatable {
        case retry
        case moveToReady
    }

    static func recovery(for lane: KanbanLane, isParked: Bool) -> Recovery? {
        guard !isParked else { return nil }
        switch lane {
        case .blocked: return .retry
        case .triage, .todo: return .moveToReady
        default: return nil
        }
    }

    /// Status changes, in menu order.
    static func statusActions(for lane: KanbanLane) -> [KanbanTaskAction] {
        switch lane {
        case .done: [.archive]
        case .blocked: [.unblock, .archive]
        default: [.complete, .block, .archive]
        }
    }

    /// Edits that make sense for the lane. A claimed task can be reclaimed; waiting work can be
    /// promoted or scheduled; an owner is assigned once and reassigned after.
    static func mutationKinds(lane: KanbanLane, hasAssignee: Bool) -> [KanbanMutationKind] {
        var kinds: [KanbanMutationKind] = [.comment]
        if lane != .done { kinds.append(hasAssignee ? .reassign : .assign) }
        switch lane {
        case .triage: kinds.append(.schedule)
        case .todo: kinds += [.promote, .schedule]
        case .ready: kinds.append(.schedule)
        case .running, .review: kinds.append(.reclaim)
        default: break
        }
        return kinds
    }

    /// Lanes a task can be moved to by hand from its current lane.
    static func moveTargets(from status: String) -> [KanbanLane] {
        [KanbanLane.triage, .todo, .ready].filter {
            KanbanBoardPresentation.dropOutcome(taskStatus: status, target: $0) == .move($0)
        }
    }

    /// "worktree · /path" or just the path; nil when Hermes reported neither.
    static func workspaceLabel(kind: String?, path: String?) -> String? {
        guard let path, !path.isEmpty else { return kind }
        return (kind?.isEmpty == false) ? "\(kind ?? "") · \(path)" : path
    }

    /// The last path component, for a row that must stay one line.
    static func shortPath(_ path: String) -> String {
        let last = (path as NSString).lastPathComponent
        return last.isEmpty ? path : last
    }
}
