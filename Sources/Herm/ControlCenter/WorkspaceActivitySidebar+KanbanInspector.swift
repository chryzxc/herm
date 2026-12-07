import AppKit
import SwiftUI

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
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 7) {
                    kanbanMetadataPill(TaskWorkspacePresentation.title(for: lane), tint: lane.color)
                    if let priority = detail.priority {
                        kanbanMetadataPill("P\(priority)", tint: .dockSecondaryText)
                    }
                    if let assignee {
                        kanbanAssigneePill(assignee, presentation: presentation)
                    }
                }
                kanbanModelMetadataRow(
                    KanbanModelMetadataPresentation.make(
                        taskModel: detail.modelOverride ?? task.modelOverride,
                        taskProvider: detail.providerOverride ?? task.providerOverride,
                        bot: presentation.bot(for: assignee)
                    ))
                if selectedMode == .tasks, lane == .running, let session = detail.sessionID ?? task.sessionID,
                    kanbanSession(session) != nil
                {
                    Button("Open session") { openKanbanSession(session) }
                        .buttonStyle(.dockLink)
                }
                if !showsHandoff { kanbanNextStepBar(task, lane: lane, hasAssignee: assignee != nil) }
            }

            if let why = detail.blockExplanation { kanbanBlockExplanation(why) }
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
                kanbanInspectorSection("LATEST RESULT") {
                    Text(outcome)
                        .dockFont(.body)
                        .foregroundStyle(Color.dockPrimaryText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let failure = detail.lastFailureError, detail.blockExplanation == nil {
                kanbanInspectorSection("LAST FAILURE") {
                    Text(failure)
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockWarning)
                        .textSelection(.enabled)
                        .lineLimit(6)
                }
            }

            kanbanInspectorSection("Description") {
                if let body = detail.body, !body.isEmpty {
                    Group {
                        if TaskSourceLink.find(in: body) != nil {
                            Text(verbatim: body)
                                .dockFont(.body)
                                .foregroundStyle(Color.dockPrimaryText)
                        } else {
                            MarkdownMessageView(markdown: body)
                        }
                    }
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text("This task has no description.")
                        .dockFont(.body)
                        .foregroundStyle(Color.dockMetadataText)
                }
            }
            kanbanFacts(task, detail: detail)
            kanbanDependencies(detail)
            if !control.kanbanAttachments.isEmpty { kanbanAttachmentSection }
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
    func kanbanNextStepBar(_ task: KanbanTaskSummary, lane: KanbanLane, hasAssignee: Bool) -> some View {
        let step = KanbanInspectorPresentation.nextStep(lane: lane, hasAssignee: hasAssignee)
        let scoped = selectedMode == .tasks
        let pending = control.isActionPending(control.kanbanWriteID(task))
        let canComment = control.canRunKanbanMutation(.comment, task: task, scoped: scoped)
        if step != nil || canComment || control.isTasksPark(task) {
            HStack(spacing: 8) {
                switch step {
                case .unblock where control.canMutateKanbanTask(.unblock, task: task, scoped: scoped):
                    Button("Unblock") { requestKanbanAction(task, action: .unblock) }
                        .buttonStyle(.dockPrimary)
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
                        .buttonStyle(.dockSecondary)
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
    func kanbanFacts(_ task: KanbanTaskSummary, detail: KanbanTaskDetail) -> some View {
        let projectName = task.projectID.flatMap { id in control.projects.first { $0.id == id }?.name }
        let workspace = KanbanInspectorPresentation.workspaceLabel(
            kind: detail.workspaceKind, path: detail.workspacePath ?? task.workspacePath)
        let session = detail.sessionID ?? task.sessionID
        let rows = kanbanFactRows(task, detail: detail, projectName: projectName)
        let source = TaskSourceLink.find(in: detail.body ?? task.detail)
        let savedStatus = TaskSourceStatus.find(in: detail.body ?? task.detail)
        let tracking = TaskSourceTracking.Link(body: detail.body)
        if !rows.isEmpty || workspace != nil || session != nil || !detail.skills.isEmpty || source != nil {
            kanbanInspectorSection("DETAILS") {
                VStack(alignment: .leading, spacing: 0) {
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
                            if kanbanSession(session) != nil {
                                Button("Open chat") { openKanbanSession(session) }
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
        if let branch = detail.branchName { rows.append(KanbanFactRow(label: "Branch", value: branch)) }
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
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        } label: {
            DockIcon(.copy).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
        }
        .buttonStyle(.dockHover)
        .help(help)
        .accessibilityLabel(help)
    }

    // MARK: Dependencies

    @ViewBuilder
    func kanbanDependencies(_ detail: KanbanTaskDetail) -> some View {
        if !detail.parents.isEmpty || !detail.children.isEmpty {
            kanbanInspectorSection("DEPENDENCIES") {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(detail.parents, id: \.self) {
                        kanbanDependencyRow($0, board: detail.boardSlug, relation: "Waits on")
                    }
                    ForEach(detail.children, id: \.self) {
                        kanbanDependencyRow($0, board: detail.boardSlug, relation: "Unblocks")
                    }
                }
            }
        }
    }

    func kanbanDependencyRow(_ id: String, board: String?, relation: String) -> some View {
        let linked = control.globalKanbanTasks.first { $0.id == id && $0.boardSlug == board }
        return HStack(spacing: 10) {
            Text(relation)
                .dockFont(.metadata)
                .foregroundStyle(Color.dockMetadataText)
                .frame(width: 78, alignment: .leading)
            if let linked {
                Button {
                    selectKanbanTask(linked)
                } label: {
                    HStack(spacing: 6) {
                        Text(linked.title).lineLimit(1)
                        Text(TaskWorkspacePresentation.title(for: KanbanBoardPresentation.lane(for: linked.status)))
                            .foregroundStyle(Color.dockMetadataText)
                    }
                    .dockFont(.metadata)
                }
                .buttonStyle(.dockLink)
            } else {
                Text(id)
                    .dockFont(.compactStatus, weight: .regular, design: .monospaced)
                    .foregroundStyle(Color.dockSecondaryText)
            }
            Spacer(minLength: 0)
        }
        .dockPadding(.vertical, 6)
        .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }
    }

    // MARK: Sessions

    func kanbanSession(_ id: String) -> HermesSession? { model.sessions.first { $0.id == id } }

    func openKanbanSession(_ id: String) {
        if let session = kanbanSession(id) { model.resumeSession(session) }
    }

    // MARK: Menu

    func kanbanInspectorMoveTargets(_ task: KanbanTaskSummary) -> [KanbanLane] {
        control.kanbanTaskMoveTargets(task, scope: selectedMode == .tasks ? .aggregate : .visible)
    }

    func moveFromTaskInspector(_ task: KanbanTaskSummary, to lane: KanbanLane) {
        control.moveKanbanTask(task, to: lane, scope: selectedMode == .tasks ? .aggregate : .visible)
    }

    @ViewBuilder
    func kanbanInspectorMoveMenu(_ task: KanbanTaskSummary) -> some View {
        let moves = kanbanInspectorMoveTargets(task)
        if !moves.isEmpty {
            DockMenu(outlined: true) {
                TaskMoveOptions(targets: moves) { moveFromTaskInspector(task, to: $0) }
            } label: {
                HStack(spacing: 5) {
                    DockIcon(.arrowRight, size: 12, color: .dockSecondaryText)
                    Text("Move to")
                    DockIcon(.caretDown, size: 10, color: .dockMetadataText)
                }
            }
            .fixedSize()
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
        if let session, kanbanSession(session) != nil {
            Button("Open chat session", icon: .chatCircle) { openKanbanSession(session) }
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
        Button("Refresh details", icon: .arrowsClockwise) { loadSelectedKanbanDetail(task) }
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

/// Adds a comment to a task from the Activity tab. Hermes records it on the task thread and the
/// worker reads it, which is how a person steers a Bot mid-task.
struct KanbanCommentComposer: View {
    let isPending: Bool
    let submit: (String) -> Void
    @State private var text = ""

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Add a comment for the Bot…", text: $text, axis: .vertical)
                .lineLimit(2...6)
                .textFieldStyle(.dockGlass)
            HStack {
                Spacer()
                Button(isPending ? "Sending…" : "Comment") {
                    submit(trimmed)
                    text = ""
                }
                .buttonStyle(.dockPrimary)
                .disabled(trimmed.isEmpty || isPending)
            }
        }
    }
}
