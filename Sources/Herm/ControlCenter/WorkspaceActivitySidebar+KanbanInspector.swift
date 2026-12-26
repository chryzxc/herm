import AppKit
import SwiftUI

private struct OpenKanbanChatKey: EnvironmentKey {
    static let defaultValue: (@MainActor (HermesSession) -> Void)? = nil
}

extension EnvironmentValues {
    var openKanbanChat: (@MainActor (HermesSession) -> Void)? {
        get { self[OpenKanbanChatKey.self] }
        set { self[OpenKanbanChatKey.self] = newValue }
    }
}

private struct KanbanChatButton: View {
    let title: String
    let session: HermesSession
    var icon: Ph?
    @Environment(\.openKanbanChat) private var openChat

    var body: some View {
        if let openChat {
            if let icon {
                Button(title, icon: icon) { openChat(session) }
            } else {
                Button(title) { openChat(session) }
            }
        }
    }
}

/// The task inspector shared by Tasks and Kanban: the facts Hermes reports about a task, what it
/// waits on, how it ended, and the actions the installed Hermes supports.
extension WorkspaceActivitySidebar {
    // MARK: Overview

    @ViewBuilder
    func kanbanOverviewContent(
        _ task: KanbanTaskSummary, detail: KanbanTaskDetail, lane: KanbanLane,
        presentation: KanbanBoardPresentation.Snapshot, handoff: KanbanHandoff?, isRefreshingHandoff: Bool
    ) -> some View {
        let assignee = detail.assignee ?? task.assignee
        let showsHandoff = lane == .review || lane == .done
        let recovery = kanbanRecovery(for: task, lane: lane)
        let blocker = detail.blockExplanation
        let failure = detail.lastFailureError
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    if let assignee {
                        kanbanAssigneePill(assignee, presentation: presentation)
                    } else {
                        Text("Unassigned").dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                    }
                    Spacer(minLength: 0)
                    if !showsHandoff, recovery == nil {
                        kanbanNextStepBar(task, lane: lane, hasAssignee: assignee != nil)
                    }
                }
                if selectedMode == .tasks, lane == .running, let session = detail.sessionID ?? task.sessionID,
                    let conversation = kanbanSession(session)
                {
                    KanbanChatButton(title: "Open session", session: conversation)
                        .buttonStyle(.dockLink)
                }
            }

            kanbanCardDiagnostics(task, detail: detail)
            if let blocker {
                let title = kanbanBlockTitle(detail, lane: lane)
                if let recovery {
                    VStack(alignment: .leading, spacing: 12) {
                        kanbanBlockContent(blocker, title: title)
                        kanbanRecoverySection(
                            task, recovery: recovery, repeatedBlock: blocker.kind == "block_loop_detected",
                            needsInput: detail.needsHumanInput, groupedWithBlocker: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .dockPadding(12)
                    .dockWell()
                } else {
                    kanbanBlockExplanation(blocker, title: title)
                }
            } else {
                if let failure {
                    kanbanInspectorSection("Last failure") {
                        Text(failure)
                            .dockFont(.metadata)
                            .foregroundStyle(Color.dockWarning)
                            .textSelection(.enabled)
                            .lineLimit(6)
                    }
                }
                if let recovery {
                    kanbanRecoverySection(task, recovery: recovery, repeatedBlock: false, needsInput: false)
                }
            }
            if recovery != nil { kanbanDependencies(detail) }
            if showsHandoff {
                KanbanHandoffView(handoff: handoff, isRefreshing: isRefreshingHandoff) {
                    kanbanInspectorTab = .activity
                } reviewAction: {
                    if lane == .review, hostVisible, let handoff, let range = handoff.reviewRange,
                        let projectID = handoff.reviewProjectID, let board = detail.boardSlug,
                        model.gateway?.isLocal == true, !control.projectProfileScopeUnavailable
                    {
                        let scope = control.taskReviewReadScope
                        if scope.profileID != nil, scope.projectPathsByID[projectID] != nil {
                            let mode = selectedMode
                            TaskReviewEntry(
                                identity: KanbanTaskIdentity(boardSlug: board, taskID: task.id),
                                runID: handoff.runID, range: range, control: control, scope: scope
                            ) { route in
                                guard selectedMode == mode, selectedKanbanTask?.taskIdentity == task.taskIdentity
                                else { return }
                                taskReviewRoute = route
                            }
                        }
                    }
                }
                kanbanNextStepBar(task, lane: lane, hasAssignee: assignee != nil)
                if lane == .done, handoff?.summary == nil, let result = detail.result {
                    kanbanInspectorSection("Task result (not linked to a run)") {
                        Text(verbatim: HermesDiagnosticsService.safeSummary(result))
                            .dockFont(.body)
                            .foregroundStyle(Color.dockPrimaryText)
                            .textSelection(.enabled)
                    }
                }
            } else if let outcome = kanbanOutcomeText(detail) {
                kanbanInspectorSection("Latest result") {
                    Text(outcome)
                        .dockFont(.body)
                        .foregroundStyle(Color.dockPrimaryText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Description")
                        .dockFont(.navigation, weight: .semibold)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if let body = detail.body, !body.isEmpty {
                        kanbanCopyButton(body, help: "Copy full description")
                    }
                }
                if let body = detail.body, !body.isEmpty {
                    KanbanInspectorText(
                        text: body, role: .body, limit: 420, disclosureTitle: "Full description",
                        rendersMarkdown: TaskSourceLink.find(in: body) == nil
                    )
                    .id(task.taskIdentity)
                } else {
                    Text("This task has no description.")
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockMetadataText)
                }
            }
            if recovery == nil { kanbanDependencies(detail) }
            let attachments = detail.attachments ?? control.kanbanAttachments
            if !attachments.isEmpty { kanbanAttachmentSection(attachments) }
        }
    }

    /// Active tasks can show a task-level result outside the run-bound handoff.
    func kanbanOutcomeText(_ detail: KanbanTaskDetail) -> String? {
        let text = detail.result ?? detail.latestSummary
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text != detail.body else {
            return nil
        }
        return text
    }

    // MARK: Next step

    @ViewBuilder
    func kanbanCardDiagnostics(_ task: KanbanTaskSummary, detail: KanbanTaskDetail) -> some View {
        if !detail.diagnostics.isEmpty {
            kanbanInspectorSection("Needs attention") {
                ForEach(detail.diagnostics) { diagnostic in
                    VStack(alignment: .leading, spacing: 5) {
                        DockIconLabel(diagnostic.title, icon: .warning)
                            .dockFont(.metadata, weight: .semibold)
                            .foregroundStyle(Color.dockWarning)
                        if !diagnostic.detail.isEmpty {
                            Text(verbatim: diagnostic.detail)
                                .dockFont(.metadata)
                                .textSelection(.enabled)
                        }
                        Text(
                            [diagnostic.severity.capitalized, diagnostic.runID.map { "Run \($0)" }]
                                .compactMap { $0 }.joined(separator: " · ")
                        )
                        .dockFont(.compactStatus)
                        .foregroundStyle(Color.dockMetadataText)
                    }
                }
                if kanbanInspectorTab == .overview, detail.diagnostics.contains(where: \.suggestsComment),
                    control.canRunKanbanMutation(.comment, task: task, scoped: selectedMode == .tasks)
                {
                    Button("Reply on card", icon: .chatCircle) { kanbanInspectorTab = .activity }
                        .buttonStyle(.dockLink)
                }
            }
        }
    }

    func kanbanRecovery(for task: KanbanTaskSummary, lane: KanbanLane) -> KanbanInspectorPresentation.Recovery? {
        KanbanInspectorPresentation.recovery(for: lane, isParked: control.isTasksPark(task))
    }

    func kanbanRecoverySection(
        _ task: KanbanTaskSummary, recovery: KanbanInspectorPresentation.Recovery, repeatedBlock: Bool,
        needsInput: Bool,
        groupedWithBlocker: Bool = false
    ) -> some View {
        let scoped = selectedMode == .tasks
        let assignment: KanbanMutationKind = task.assignee == nil ? .assign : .reassign
        let pending = control.isActionPending(control.kanbanWriteID(task))
        return VStack(alignment: .leading, spacing: 8) {
            if !groupedWithBlocker {
                Text(recovery == .retry ? "Recovery" : "Prepare to run")
                    .dockFont(.navigation, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
            }
            if needsInput {
                Text("Record your answer on the task before trying again.")
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText)
            } else if !groupedWithBlocker || repeatedBlock {
                Text(kanbanRecoveryHint(recovery, repeatedBlock: repeatedBlock))
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText)
            }
            DockChipFlow(spacing: 6) {
                if needsInput { kanbanRecoveryComment(task, scoped: scoped) }
                if kanbanEditIdentity(task) != nil {
                    Button("Edit task", icon: .pencilSimple) { requestKanbanEdit(task) }
                        .buttonStyle(.dockSecondary)
                        .disabled(!control.canMoveKanbanTasks)
                }
                if control.canRunKanbanMutation(assignment, task: task, scoped: scoped) {
                    Button(task.assignee == nil ? "Assign a Bot" : "Change Bot", icon: kanbanMutationIcon(assignment)) {
                        requestKanbanMutation(task, assignment)
                    }
                    .buttonStyle(.dockSecondary)
                }
                if recovery == .retry, control.canMutateKanbanTask(.unblock, task: task, scoped: scoped) {
                    Button("Retry task", icon: .arrowUUpLeft) { requestKanbanAction(task, action: .unblock) }
                        .buttonStyle(.dockSecondary)
                } else if recovery == .moveToReady, kanbanInspectorMoveTargets(task).contains(.ready) {
                    Button("Move to Ready", icon: .arrowRight) { moveFromTaskInspector(task, to: .ready) }
                        .buttonStyle(.dockSecondary)
                        .help("The dispatcher can pick up this task when its prerequisites are complete.")
                }
                if !needsInput { kanbanRecoveryComment(task, scoped: scoped) }
            }
            .disabled(pending)
        }
    }

    @ViewBuilder
    private func kanbanRecoveryComment(_ task: KanbanTaskSummary, scoped: Bool) -> some View {
        if control.canRunKanbanMutation(.comment, task: task, scoped: scoped) {
            Button("Comment", icon: .chatCircle) { kanbanInspectorTab = .activity }
                .buttonStyle(.dockSecondary)
        }
    }

    private func kanbanRecoveryHint(_ recovery: KanbanInspectorPresentation.Recovery, repeatedBlock: Bool) -> String {
        if recovery == .retry { return "Address the blocker before retrying." }
        if repeatedBlock {
            return
                "Resolve the repeated blocker before moving this task to Ready."
        }
        return "Check the instructions, Bot, and prerequisites before moving this task to Ready."
    }

    @ViewBuilder
    func kanbanNextStepBar(_ task: KanbanTaskSummary, lane: KanbanLane, hasAssignee: Bool) -> some View {
        let step = KanbanInspectorPresentation.nextStep(lane: lane, hasAssignee: hasAssignee)
        let scoped = selectedMode == .tasks
        let pending = control.isActionPending(control.kanbanWriteID(task))
        let canComment = control.canRunKanbanMutation(.comment, task: task, scoped: scoped)
        if step != nil || canComment || control.isTasksPark(task) {
            HStack(spacing: 8) {
                switch step {
                case .assign
                where !control.isTasksPark(task)
                    && control.canRunKanbanMutation(.assign, task: task, scoped: scoped):
                    Button("Assign a Bot") { requestKanbanMutation(task, .assign) }
                        .buttonStyle(.dockPrimary)
                case .complete where control.canMutateKanbanTask(.complete, task: task, scoped: scoped):
                    Button("Mark done") { requestKanbanAction(task, action: .complete) }
                        .buttonStyle(.dockPrimary)
                default:
                    EmptyView()
                }
                if control.canStartTasksPark(task),
                    botMode.visibleBots.contains(where: { task.assignee == nil || $0.id == task.assignee })
                {
                    DockMenu(outlined: true) {
                        ForEach(botMode.visibleBots.filter { task.assignee == nil || $0.id == task.assignee }) { bot in
                            Button {
                                control.startTasksPark(task, with: bot.id)
                            } label: {
                                HStack(spacing: 8) {
                                    BotMenuAvatar(bot: bot)
                                    Text(bot.name)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(task.assignee == nil ? "Assign and start" : "Start")
                            DockIcon(.caretDown, size: 9, color: .dockMetadataText)
                        }
                    }
                }
                if canComment {
                    Button("Comment") { kanbanInspectorTab = .activity }
                        .buttonStyle(.dockLink)
                        .dockFont(.metadata)
                }
            }
            .disabled(pending)
        }
    }

    func requestKanbanMutation(_ task: KanbanTaskSummary, _ kind: KanbanMutationKind) {
        kanbanMutationRequest = KanbanMutationRequest(
            task: task, kind: kind, value: "", reclaimFirst: false, scope: kanbanConfirmationScope)
    }

    // MARK: Facts

    @ViewBuilder
    func kanbanFacts(
        _ task: KanbanTaskSummary, detail: KanbanTaskDetail, presentation: KanbanBoardPresentation.Snapshot
    ) -> some View {
        let assignee = detail.assignee ?? task.assignee
        let projectName = task.projectID.flatMap { id in control.projects.first { $0.id == id }?.name }
        let workspace = KanbanInspectorPresentation.workspaceLabel(
            kind: detail.workspaceKind, path: detail.workspacePath ?? task.workspacePath)
        let session = detail.sessionID ?? task.sessionID
        let rows = kanbanFactRows(task, detail: detail, projectName: projectName)
        let source = TaskSourceLink.find(in: detail.body ?? task.detail)
        let savedStatus = TaskSourceStatus.find(in: detail.body ?? task.detail)
        let tracking = TaskSourceTracking.Link(body: detail.body)
        VStack(alignment: .leading, spacing: 16) {
            kanbanInspectorSection("Execution") {
                kanbanModelMetadataRow(
                    KanbanModelMetadataPresentation.make(
                        taskModel: detail.modelOverride ?? task.modelOverride,
                        taskProvider: detail.providerOverride ?? task.providerOverride,
                        bot: presentation.bot(for: assignee)
                    ))
                if let assignee { kanbanAssigneePill(assignee, presentation: presentation) }
            }
            kanbanInspectorSection("Task details") {
                VStack(alignment: .leading, spacing: 0) {
                    if let board = detail.boardSlug ?? task.boardSlug {
                        kanbanFactRow("Board") { Text(verbatim: board) }
                    }
                    if let branch = detail.branchName {
                        kanbanFactRow("Branch") {
                            Text(verbatim: branch)
                        } trailing: {
                            kanbanCopyButton(branch, help: "Copy branch name")
                        }
                    }
                    if let source { kanbanSourceRow(source, tracking: tracking) }
                    if let savedStatus {
                        kanbanFactRow("Saved source status") {
                            Text(savedStatus.title).help("Saved in the task body; not a live source status.")
                        }
                    }
                    if let tracking { kanbanSourceSyncRow(tracking, comments: detail.comments) }
                    ForEach(rows, id: \.label) { row in kanbanFactRow(row.label) { Text(row.value) } }
                    if let workspace {
                        kanbanFactRow("Workspace") {
                            Text(workspace)
                                .dockFont(.compactStatus, weight: .regular, design: .monospaced)
                                .lineLimit(2)
                                .truncationMode(.middle)
                        } trailing: {
                            if let path = detail.workspacePath ?? task.workspacePath {
                                kanbanCopyButton(path, help: "Copy workspace path")
                            }
                        }
                    }
                    if let session {
                        kanbanFactRow("Session") {
                            Text(session)
                                .dockFont(.compactStatus, weight: .regular, design: .monospaced)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } trailing: {
                            if let conversation = kanbanSession(session) {
                                KanbanChatButton(title: "Open chat", session: conversation)
                                    .buttonStyle(.dockLink)
                            }
                        }
                    }
                    if !detail.skills.isEmpty {
                        kanbanFactRow("Skills") {
                            Text(detail.skills.joined(separator: ", ")).lineLimit(3)
                        }
                    }
                }
            }
        }
    }

    func kanbanSourceRow(_ source: TaskSourceLink, tracking: TaskSourceTracking.Link?) -> some View {
        let canCheck = source.githubPath != nil && hasCurrentTaskSourceScope
        let state = canCheck ? taskSources.checkedState(of: source, tracking: tracking) : nil
        return kanbanFactRow("Source") {
            HStack(spacing: 6) {
                Link(destination: source.url) {
                    HStack(spacing: 4) {
                        Text([source.kind?.title, source.label].compactMap { $0 }.joined(separator: " "))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        DockIcon(.arrowSquareOut, size: 10)
                    }
                }
                .buttonStyle(.dockLink)
                .help("Open in \(source.kind?.title ?? "the browser")")
                if let state {
                    Text("\(state.capitalized) · checked")
                        .dockPill(tint: state == "open" ? nil : .dockSecondaryText, compact: true)
                        .help("Last checked in this session; this is not a live GitHub status.")
                }
                if canCheck {
                    let failed = taskSources.statusCheckFailed(for: source, tracking: tracking)
                    Button(failed ? "Retry GitHub status" : "Check GitHub status") {
                        taskSources.loadState(of: source, tracking: tracking)
                    }
                    .buttonStyle(.dockLink)
                    if failed { Text("Check failed").foregroundStyle(Color.dockWarning) }
                }
            }
        }
    }

    private func kanbanSourceSyncRow(_ link: TaskSourceTracking.Link, comments: [KanbanCommentSummary]) -> some View {
        let latest = comments.reversed().lazy.compactMap { comment -> String? in
            guard comment.author == TaskSourceTracking.author, let date = comment.createdAt,
                let observed = link.observation(from: comment.body)
            else { return nil }
            return "\(observed.state.title) · \(date.formatted(.relative(presentation: .named)))"
        }.first
        return kanbanFactRow("Source note") {
            Text(latest.map { "\($0) · unverified" } ?? "No source note recorded")
                .help("A Kanban comment, not a verified GitHub status or a change to the task’s lane.")
        }
    }

    struct KanbanFactRow {
        let label: String
        let value: String
    }

    func kanbanFactRows(_ task: KanbanTaskSummary, detail: KanbanTaskDetail, projectName: String?)
        -> [KanbanFactRow]
    {
        var rows: [KanbanFactRow] = []
        if let projectName { rows.append(KanbanFactRow(label: "Project", value: projectName)) }
        if detail.hasRuns { rows.append(KanbanFactRow(label: "Runs", value: String(detail.runs.count))) }
        if let date = task.latestEventAt {
            rows.append(
                KanbanFactRow(label: "Board event", value: date.formatted(date: .abbreviated, time: .shortened)))
        }
        if let duration = KanbanInspectorPresentation.leadTime(
            created: detail.createdAt ?? task.createdAt, completed: detail.completedAt ?? task.completedAt)
        {
            rows.append(
                KanbanFactRow(
                    label: "Lead time",
                    value: duration.formatted(
                        .units(allowed: [.days, .hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)))
            )
        }
        if let step = detail.currentStepKey ?? task.currentStepKey {
            rows.append(KanbanFactRow(label: "Step", value: step))
        }
        if let workflow = detail.workflowTemplateID ?? task.workflowTemplateID {
            rows.append(KanbanFactRow(label: "Workflow", value: workflow))
        }
        if let created = detail.createdAt ?? task.createdAt {
            let who = detail.createdBy.map { " by \($0)" } ?? ""
            rows.append(
                KanbanFactRow(label: "Created", value: created.formatted(.relative(presentation: .named)) + who))
        } else if let who = detail.createdBy {
            rows.append(KanbanFactRow(label: "Created by", value: who))
        }
        if let started = detail.startedAt ?? task.startedAt {
            rows.append(KanbanFactRow(label: "Started", value: started.formatted(.relative(presentation: .named))))
        }
        if let started = detail.currentRunStartedAt, started != (detail.startedAt ?? task.startedAt) {
            rows.append(KanbanFactRow(label: "Current run", value: started.formatted(.relative(presentation: .named))))
        }
        if task.status == "running", let heartbeat = detail.lastHeartbeatAt {
            rows.append(
                KanbanFactRow(label: "Last heartbeat", value: heartbeat.formatted(.relative(presentation: .named))))
        }
        if let failures = detail.consecutiveFailures, failures > 0 {
            rows.append(KanbanFactRow(label: "Consecutive failures", value: String(failures)))
        }
        if let maxRetries = detail.maxRetries {
            rows.append(KanbanFactRow(label: "Task retry limit", value: String(maxRetries)))
        }
        if let done = detail.completedAt ?? task.completedAt {
            rows.append(KanbanFactRow(label: "Finished", value: done.formatted(.relative(presentation: .named))))
        }
        return rows
    }

    func kanbanFactRow<Value: View>(_ label: String, @ViewBuilder value: () -> Value) -> some View {
        kanbanFactRow(label, value: value) { EmptyView() }
    }

    func kanbanFactRow<Value: View, Trailing: View>(
        _ label: String, @ViewBuilder value: () -> Value, @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .dockFont(.metadata)
                .foregroundStyle(Color.dockMetadataText)
                .frame(width: 78, alignment: .leading)
            value()
                .dockFont(.metadata)
                .foregroundStyle(Color.dockPrimaryText)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .dockPadding(.vertical, 6)
        .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }
    }

    func kanbanCopyButton(_ text: String, help: String) -> some View {
        DockCopyButton(text, accessibilityLabel: help, presentation: .icon, iconSize: 12)
            .buttonStyle(.dockHover)
            .help(help)
    }

    // MARK: Dependencies

    @ViewBuilder
    func kanbanDependencies(_ detail: KanbanTaskDetail) -> some View {
        if !detail.parents.isEmpty || !detail.children.isEmpty {
            kanbanInspectorSection("Dependencies") {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(detail.parents, id: \.self) {
                        kanbanDependencyRow($0, detail: detail, relation: "Waits on")
                    }
                    ForEach(detail.children, id: \.self) {
                        kanbanDependencyRow($0, detail: detail, relation: "Unblocks")
                    }
                }
            }
        }
    }

    func kanbanDependencyRow(_ id: String, detail: KanbanTaskDetail, relation: String) -> some View {
        let related = detail.linkedTasks[id]
        let inBoard = control.kanbanTasks.first { $0.id == id && $0.boardSlug == detail.boardSlug }
        let inAll = control.globalKanbanTasks.first { $0.id == id && $0.boardSlug == detail.boardSlug }
        let linked = inspectedGatewayTask != nil ? inAll : inBoard ?? inAll
        let title = related?.title ?? linked?.title ?? id
        let status = related?.status ?? linked?.status
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(relation)
                .dockFont(.metadata)
                .foregroundStyle(Color.dockMetadataText)
                .frame(width: 64, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let linked {
                        Button(title, icon: .arrowRight) {
                            if selectedMode == .kanban, inBoard == nil {
                                control.requestedKanbanTask = linked
                            } else {
                                selectKanbanTask(linked)
                            }
                        }
                        .buttonStyle(.dockLink)
                        .multilineTextAlignment(.leading)
                    } else {
                        Text(verbatim: title)
                        kanbanCopyButton(id, help: "Copy linked task ID")
                    }
                }
                if let result = related?.result, !result.isEmpty {
                    DisclosureGroup("Latest result") {
                        Text(verbatim: result).textSelection(.enabled)
                    }
                }
            }
            .dockFont(.metadata)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let status {
                kanbanMetadataPill(
                    KanbanInspectorPresentation.eventStatusTitle(status),
                    tint: KanbanBoardPresentation.lane(for: status).color
                )
                .fixedSize()
            }
        }
        .dockPadding(.vertical, 6)
        .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }
    }

    // MARK: Sessions

    func kanbanSession(_ id: String) -> HermesSession? { model.sessions.first { $0.id == id } }

    // MARK: Menu

    func kanbanInspectorMoveTargets(_ task: KanbanTaskSummary) -> [KanbanLane] {
        control.kanbanTaskMoveTargets(task, scope: selectedMode == .tasks ? .aggregate : .visible)
    }

    func moveFromTaskInspector(_ task: KanbanTaskSummary, to lane: KanbanLane) {
        control.moveKanbanTask(task, to: lane, scope: selectedMode == .tasks ? .aggregate : .visible)
    }

    @ViewBuilder
    func kanbanInspectorStatus(_ task: KanbanTaskSummary, lane: KanbanLane) -> some View {
        let title = TaskWorkspacePresentation.title(for: lane)
        let moves = kanbanInspectorMoveTargets(task)
        if moves.isEmpty {
            kanbanMetadataPill(title, tint: lane.color)
        } else {
            DockMenu {
                TaskMoveOptions(targets: moves) { moveFromTaskInspector(task, to: $0) }
            } label: {
                HStack(spacing: 4) {
                    Text(title)
                    DockIcon(.caretDown, size: 10)
                }
                .dockPill(tint: lane.color)
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .help("Move task to another lane")
            .accessibilityLabel("Status: \(title). Move task to another lane")
        }
    }

    /// Additional actions for this task, grouped by status, edits, then
    /// utilities that never need Hermes. Copy always works, so the menu is never empty.
    @ViewBuilder
    func kanbanDetailActions(_ task: KanbanTaskSummary, detail: KanbanTaskDetail, lane: KanbanLane) -> some View {
        let hasAssignee = task.assignee != nil
        let scoped = selectedMode == .tasks
        let pending = control.isActionPending(control.kanbanWriteID(task))
        let status = KanbanInspectorPresentation.statusActions(for: lane)
            .filter { control.canMutateKanbanTask($0, task: task, scoped: scoped) }
        let edits = KanbanInspectorPresentation.mutationKinds(lane: lane, hasAssignee: hasAssignee)
            .filter { control.canRunKanbanMutation($0, task: task, scoped: scoped) }
        let session = detail.sessionID ?? task.sessionID

        ForEach(status, id: \.self) { action in
            Button(kanbanActionTitle(for: action), icon: kanbanActionIcon(for: action)) {
                requestKanbanAction(task, action: action)
            }
            .disabled(control.isActionPending(control.kanbanActionID(action, task: task)))
        }
        if !status.isEmpty, !edits.isEmpty { Divider() }
        ForEach(edits) { kind in
            Button(kanbanMutationTitle(kind, hasAssignee: hasAssignee), icon: kanbanMutationIcon(kind)) {
                if kind == .comment {
                    kanbanInspectorTab = .activity
                } else {
                    requestKanbanMutation(task, kind)
                }
            }
            .disabled(pending)
        }
        Divider()
        if let session, let conversation = kanbanSession(session) {
            KanbanChatButton(title: "Open chat session", session: conversation, icon: .chatCircle)
        }
        if let path = detail.workspacePath ?? task.workspacePath {
            // A remote, SSH or cloud gateway's workspace is on another machine; copying still works.
            if GatewayConnectionStore.isLocalBackend {
                Button("Reveal workspace in Finder", icon: .folderOpen) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
            }
            Button("Copy workspace path", icon: .copy) { copyToPasteboard(path) }
        }
        if let branch = detail.branchName {
            Button("Copy branch name", icon: .gitBranch) { copyToPasteboard(branch) }
        }
        Button("Copy task ID", icon: .copy) { copyToPasteboard(task.id) }
        Button("Copy task title", icon: .copy) { copyToPasteboard(detail.title) }
        if control.canMutateKanbanTask(.delete, task: task, scoped: scoped) {
            Divider()
            Button("Delete task…", icon: .trash, role: .destructive) { requestKanbanAction(task, action: .delete) }
                .disabled(pending)
        }
    }

    func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func kanbanMutationTitle(_ kind: KanbanMutationKind, hasAssignee: Bool) -> String {
        switch kind {
        case .comment: "Add comment"
        case .schedule: "Schedule"
        case .assign: "Assign a Bot"
        case .reassign: "Reassign"
        case .promote: "Promote"
        case .reclaim: "Reclaim from worker"
        }
    }

    func kanbanMutationIcon(_ kind: KanbanMutationKind) -> Ph {
        switch kind {
        case .comment: .chatCircle
        case .schedule: .calendarCheck
        case .assign: .userPlus
        case .reassign: .userSwitch
        case .promote: .rocketLaunch
        case .reclaim: .arrowUUpLeft
        }
    }
}

/// Keeps a long brief or comment from pushing the inspector's other sections out of reach.
struct KanbanInspectorText: View {
    let text: String
    let role: DockTypography.Role
    let limit: Int
    let disclosureTitle: String
    var rendersMarkdown = false
    @State private var isExpanded = false

    var body: some View {
        Group {
            if KanbanInspectorPresentation.usesTextPreview(text, limit: limit) {
                VStack(alignment: .leading, spacing: 5) {
                    if !isExpanded {
                        Text(verbatim: preview)
                            .dockFont(role)
                            .lineLimit(4)
                    }
                    if isExpanded { fullText }
                    Button(isExpanded ? "Show less" : disclosureTitle, icon: isExpanded ? .caretUp : .caretDown) {
                        isExpanded.toggle()
                    }
                    .buttonStyle(.dockLink)
                }
            } else {
                fullText
            }
        }
        .foregroundStyle(Color.dockPrimaryText)
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    private var preview: String {
        let prefix = String(text.prefix(limit))
        let value =
            rendersMarkdown
            ? prefix.replacingOccurrences(of: #"(?m)^#{1,6}[ \t]+"#, with: "", options: .regularExpression)
            : prefix
        return text.count > limit ? value.trimmingCharacters(in: .whitespacesAndNewlines) + "…" : value
    }

    @ViewBuilder
    private var fullText: some View {
        if rendersMarkdown {
            MarkdownMessageView(markdown: text, bodySize: DockTypography.size(role))
        } else {
            Text(verbatim: text).dockFont(role)
        }
    }
}

/// Adds a comment to a task from the Activity tab. Hermes records it on the task thread and the
/// worker reads it, which is how a person steers a Bot mid-task.
struct KanbanCommentComposer: View {
    @Binding var text: String
    let isAvailable: Bool
    let isRefreshing: Bool
    let isPending: Bool
    let submit: (String, @escaping () -> Void) -> Void

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                TextField("Add a task comment…", text: $text, axis: .vertical)
                    .lineLimit(1...5)
                    .textFieldStyle(.dockGlass)
                    .disabled(!isAvailable || isPending)
                Button(isPending ? "Posting…" : "Post", icon: .paperPlaneRight) {
                    let draft = text
                    submit(trimmed) {
                        if text == draft { text = "" }
                    }
                }
                .buttonStyle(.dockPrimary)
                .disabled(!isAvailable || trimmed.isEmpty || isPending)
                .accessibilityLabel(isPending ? "Posting comment" : "Post comment")
            }
            .dockButtonSize(.compact)
            if !isAvailable {
                Text(isRefreshing ? "Checking comment access…" : "Comments are unavailable on this gateway.")
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText)
            }
        }
    }
}
