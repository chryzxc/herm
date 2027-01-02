import Foundation

/// Card facts come only from loaded records; anything not loaded is left out or named as such.
@MainActor
extension RichHostActionRouter.ResolvedRecord {
    init(pullRequest pr: PullRequestRecord, open: @escaping @MainActor () -> Void) {
        var facts = [String]()
        var meter = [DockSegmentMeter.Segment]()
        if let additions = pr.additions, let deletions = pr.deletions {
            facts.append("+\(additions) −\(deletions)")
        }
        if let files = pr.changedFiles { facts.append(Self.count(files, "file")) }
        if pr.checksAvailable {
            let failed = pr.checks.filter { $0.statusIconState == .failed }.count
            let waiting = pr.checks.filter { [.running, .pending].contains($0.statusIconState) }.count
            let passed = pr.checks.filter { $0.statusIconState == .complete }.count
            meter = [
                .init(count: passed, state: .complete), .init(count: failed, state: .failed),
                .init(count: waiting, state: .pending),
                .init(count: pr.checks.count - passed - failed - waiting, state: .unknown),
            ].filter { $0.count > 0 }
            if failed > 0 {
                facts.append(Self.count(failed, "check") + " failing")
            } else if waiting > 0 {
                facts.append(Self.count(waiting, "check") + " pending")
            } else if !pr.checks.isEmpty, pr.checks.allSatisfy({ $0.statusIconState == .complete }) {
                facts.append(Self.count(pr.checks.count, "check") + " passed")
            }
        }
        switch pr.reviewDecision?.uppercased() {
        case "APPROVED": facts.append("Approved")
        case "CHANGES_REQUESTED": facts.append("Changes requested")
        case "REVIEW_REQUIRED": facts.append("Review required")
        default: break
        }
        self.init(
            title: pr.title,
            detail: "\(pr.repository.id) #\(pr.displayNumber) · \(pr.headBranch) → \(pr.baseBranch)",
            status: pr.statusIconState, statusLabel: pr.statusIconState.rawValue.capitalized, facts: facts,
            meter: meter,
            open: open)
    }

    init(issue: GitHubIssueRecord, open: @escaping @MainActor () -> Void) {
        let closed = issue.state.lowercased() == "closed"
        self.init(
            title: issue.title, detail: "\(issue.repository.id) #\(issue.displayNumber)",
            status: closed ? .complete : .pending, statusLabel: closed ? "Closed" : "Open",
            facts: Array(issue.labels.prefix(6)) + issue.assignees.prefix(3).map { "@" + $0 }, open: open)
    }

    init(task: KanbanTaskSummary, open: @escaping @MainActor () -> Void) {
        let lane = KanbanBoardPresentation.lane(for: task.status)
        self.init(
            title: task.title, detail: task.latestEventNote ?? task.id, status: lane.statusIconState,
            statusLabel: lane.rawValue, facts: [task.assignee, task.boardSlug].compactMap { $0 },
            kanbanTenant: task.tenant, open: open)
    }

    init(subagent agent: HermesSubagent, open: @escaping @MainActor () -> Void) {
        let status = DockModel.canonicalAgentStatus(agent.status) ?? "unknown"
        let state: DockStatusIconState =
            switch status {
            case "failed", "error": .failed
            case "cancelled", "interrupted": .closed
            case "completed", "complete", "done": .complete
            case "queued", "pending", "requested": .pending
            case "stale", "unknown", "not_current": .unknown
            default: agent.isRunning ? .running : .unknown
            }
        var facts = [String]()
        if let model = agent.model { facts.append(model) }
        if agent.toolCount > 0 { facts.append(Self.count(agent.toolCount, "tool call")) }
        let tokens = (agent.inputTokens ?? 0) + (agent.outputTokens ?? 0)
        if tokens > 0 { facts.append("\(UsageWorkspaceView.tokens(tokens)) tokens") }
        if !agent.filesWritten.isEmpty { facts.append(Self.count(agent.filesWritten.count, "file") + " written") }
        self.init(
            title: agent.name ?? agent.goal,
            detail: (agent.isRunning ? agent.latestActivity : agent.summary) ?? agent.goal,
            status: state, statusLabel: state == .closed ? "Stopped" : state.rawValue.capitalized, facts: facts,
            open: open)
    }

    init(plan: TodoPlan, open: (@MainActor () -> Void)? = nil) {
        let finished = !plan.items.isEmpty && plan.done == plan.items.count
        self.init(
            title: "Plan", detail: finished ? "Every step is settled" : plan.current?.content ?? "No steps yet",
            status: finished ? .complete : plan.inProgress == nil ? .pending : .running,
            statusLabel: "\(plan.done) of \(plan.items.count) done",
            steps: plan.orderedItemIndices.prefix(12).map { index in
                let item = plan.items[index]
                let state: DockStatusIconState =
                    switch item.status {
                    case "completed": .complete
                    case "cancelled": .closed
                    case "in_progress": .running
                    default: .pending
                    }
                return .init(id: index, title: item.content, status: state)
            },
            meter: [
                .init(count: plan.done, state: .complete),
                .init(count: plan.items.filter { $0.status == "in_progress" }.count, state: .running),
                .init(
                    count: plan.items.filter { !["completed", "cancelled", "in_progress"].contains($0.status) }.count,
                    state: .pending),
            ].filter { $0.count > 0 },
            hiddenSteps: max(0, plan.items.count - 12), open: open)
    }

    init(backgroundTask task: HermesBackgroundTask) {
        let running = task.status == .running
        self.init(
            title: task.prompt, detail: running ? "Working in the background" : task.output ?? "No output was returned",
            status: running ? .running : .complete, statusLabel: running ? "Running" : "Finished",
            facts: task.kind == .general ? [] : [task.kind.rawValue.capitalized], open: nil)
    }

    init(automation job: CronSummary, open: @escaping @MainActor () -> Void) {
        let failed = job.lastError?.isEmpty == false || ["error", "failed"].contains(job.lastStatus?.lowercased())
        self.init(
            title: job.name, detail: job.schedule,
            status: failed ? .failed : job.enabled ? .scheduled : .closed,
            statusLabel: failed ? "Last run failed" : job.enabled ? "Scheduled" : "Paused",
            facts: failed && !job.enabled ? ["Paused"] : [], open: open)
    }

    init(goal: HermesSessionControl.Goal) {
        self.init(
            title: goal.title,
            detail: goal.pausedReason ?? goal.waitBarrier?.reason ?? goal.lastReason ?? "No result reported yet",
            status: Self.controlState(goal.status), statusLabel: SystemEvent.humanized(goal.status),
            facts: ["\(goal.turnsUsed) of \(goal.maxTurns) turns"]
                + (goal.subgoals.isEmpty ? [] : [Self.count(goal.subgoals.count, "subgoal")]),
            meter: Self.usage(goal.turnsUsed, of: goal.maxTurns), open: nil)
    }

    init(loop: HermesSessionControl.Loop) {
        self.init(
            title: loop.prompt,
            detail: loop.pausedReason ?? (loop.deferredByGoal ? "Waiting for the goal" : "Repeats in this session"),
            status: Self.controlState(loop.status), statusLabel: SystemEvent.humanized(loop.status),
            facts: ["\(loop.ticksFired) of \(loop.maxTicks) runs"],
            meter: Self.usage(loop.ticksFired, of: loop.maxTicks), open: nil)
    }

    init(bot record: BotActivityRecord) {
        let state: DockStatusIconState =
            switch record.state {
            case .queued, .waiting: .pending
            case .working: .running
            case .completed: .complete
            case .failed: .failed
            case .canceled: .closed
            }
        self.init(
            title: record.botName, detail: record.result ?? record.summary, status: state,
            statusLabel: record.state.label, open: nil)
    }

    private static func usage(_ used: Int, of total: Int) -> [DockSegmentMeter.Segment] {
        guard total > 0 else { return [] }
        let used = min(total, max(0, used))
        return [.init(count: used, state: .running), .init(count: total - used, state: .pending)]
            .filter { $0.count > 0 }
    }

    private static func controlState(_ status: String) -> DockStatusIconState {
        switch status.lowercased() {
        case "active", "running": .running
        case "paused", "waiting": .pending
        case "done", "complete", "completed": .complete
        case "failed", "error": .failed
        case "stopped", "cleared", "cancelled": .closed
        default: .unknown
        }
    }

    private static func count(_ value: Int, _ noun: String) -> String { "\(value) \(noun)\(value == 1 ? "" : "s")" }
}
