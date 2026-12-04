import Foundation

/// Which task actions the inspector offers for a task, from its lane and owner.
/// Pure so the rules are tested without a view; the host still filters by what
/// the installed Hermes supports.
enum KanbanInspectorPresentation {
    static let minimumWidth: CGFloat = 360
    static let preferredWidth: CGFloat = 420

    /// The one thing the person most likely wants to do next, shown as the panel's primary button.
    enum NextStep: Equatable {
        case unblock
        case assign
        case complete
    }

    static func nextStep(lane: KanbanLane, hasAssignee: Bool) -> NextStep? {
        switch lane {
        case .blocked: .unblock
        case .triage, .todo, .ready, .scheduled: hasAssignee ? nil : .assign
        case .running, .review: .complete
        case .done: nil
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
        case .triage, .todo: kinds += [.promote, .schedule]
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
