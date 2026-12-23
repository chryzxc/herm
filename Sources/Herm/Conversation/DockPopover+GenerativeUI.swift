import SwiftUI

extension DockPopover {
    var richGenerationContext: RichGenerationContext {
        guard !model.isRestoringSession else {
            return RichGenerationContext(profileID: model.sessionProfileID, sessionID: model.navigationSessionID)
        }
        return richHostRouter.generationContext()
    }

    private var richCalendarItems: [CalendarItem] {
        CalendarAgenda.automationItems(controlCenter.cronJobs)
            + CalendarAgenda.taskItems(controlCenter.globalKanbanTasks)
    }

    var richHostRouter: RichHostActionRouter {
        let destination = RichReplyContext.destination(for: model)
        let prs = sessionPullRequestCenter
        let issues = sessionIssueCenter
        let control = controlCenter
        let dock = model
        let scope = destination.sessionID.map { ProfileScopedID(profileID: destination.profileID, resourceID: $0) }
        func isCurrent() -> Bool {
            let current = RichReplyContext.destination(for: model)
            return current.sessionID == destination.sessionID && current.profileID == destination.profileID
        }
        let projectPath = activeSessionRepositoryScope?.repositoryPath ?? activeSessionRepositoryPath
        func isCurrentRepository(_ centerPath: String?) -> Bool {
            guard isCurrent(), let projectPath else { return false }
            return (activeSessionRepositoryScope?.repositoryPath ?? activeSessionRepositoryPath) == projectPath
                && centerPath == projectPath
        }
        let directory =
            model.sessionWorkspace?.cwd ?? projectPath ?? FileManager.default.homeDirectoryForCurrentUser.path
        let identity = WorkspaceIdentity.session(model)
        let terminalIdentity = WorkspaceIdentity.terminalSession(model)
        return RichHostActionRouter(
            scope: scope, openSource: openRichSource,
            terminal: scope == nil || (model.sessionWorkspace != nil && projectPath == nil)
                ? nil
                : .init(directory: directory) { command in
                    guard isCurrent(), !model.isRestoringSession,
                        (activeSessionRepositoryScope?.repositoryPath ?? activeSessionRepositoryPath) == projectPath,
                        (model.sessionWorkspace?.cwd ?? projectPath
                            ?? FileManager.default.homeDirectoryForCurrentUser.path)
                            == directory
                    else {
                        throw QuickDraftError.message(
                            "The session or working directory changed. Review the command again.")
                    }
                    let id = UUID()
                    let key =
                        terminalIdentity + ":extra:" + id.uuidString + ":" + (projectPath == nil ? "home" : directory)
                    do {
                        try TerminalWorkspaceStore.shared.workspace(key: key, owner: terminalIdentity)
                            .runInNewShell(command, directory: directory)
                    } catch {
                        TerminalWorkspaceStore.shared.closeWorkspace(key: key)
                        throw error
                    }
                    inspectorScope = .session
                    sessionInspectorTabRequest = .init(session: identity, section: .terminal, terminalTabID: id)
                    ensureInspectorPanelVisible()
                },
            features: [
                .init(
                    kind: .pullRequest,
                    ids: { [weak prs] in
                        guard let prs, isCurrentRepository(prs.scopedRepositoryPath) else { return [] }
                        return prs.records.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
                            .map(\.id)
                    }
                ) { id in
                    guard isCurrentRepository(sessionPullRequestCenter.scopedRepositoryPath),
                        let record = sessionPullRequestCenter.records.first(where: { $0.id == id })
                    else { return nil }
                    return .init(pullRequest: record) {
                        guard isCurrentRepository(sessionPullRequestCenter.scopedRepositoryPath),
                            sessionPullRequestCenter.records.contains(where: { $0.id == record.id })
                        else { return }
                        sessionPullRequestCenter.selectedID = record.id
                        showSessionRailInspector(.pullRequests)
                    }
                },
                .init(
                    kind: .issue,
                    ids: { [weak issues] in
                        guard let issues, isCurrentRepository(issues.scopedRepositoryPath) else { return [] }
                        return issues.records.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
                            .map(\.id)
                    }
                ) { id in
                    guard isCurrentRepository(sessionIssueCenter.scopedRepositoryPath),
                        let record = sessionIssueCenter.records.first(where: { $0.id == id })
                    else {
                        return nil
                    }
                    return .init(issue: record) {
                        guard isCurrentRepository(sessionIssueCenter.scopedRepositoryPath),
                            sessionIssueCenter.records.contains(where: { $0.id == record.id })
                        else { return }
                        sessionIssueCenter.selectedIssueID = record.id
                        showSessionRailInspector(.issues)
                    }
                },
                .init(
                    kind: .kanban,
                    ids: { [weak control] in
                        guard let control, control.capabilityAvailable("kanban") else { return [] }
                        func latest(_ task: KanbanTaskSummary) -> Date {
                            [task.latestEventAt, task.completedAt, task.startedAt, task.createdAt].compactMap { $0 }
                                .max()
                                ?? .distantPast
                        }
                        return control.kanbanTasks.sorted { latest($0) > latest($1) }.map(\.id)
                    }
                ) { id in
                    guard isCurrent(), controlCenter.capabilityAvailable("kanban"),
                        let record = controlCenter.kanbanTasks.first(where: { $0.id == id })
                    else { return nil }
                    return .init(task: record) {
                        guard isCurrent(), controlCenter.capabilityAvailable("kanban") else { return }
                        controlCenter.revealKanbanTask(record)
                        openRichGlobal(.kanban)
                    }
                },
                .init(
                    kind: .calendar,
                    ids: { [weak control] in
                        guard let control else { return [] }
                        return
                            (CalendarAgenda.automationItems(control.cronJobs)
                            + CalendarAgenda.taskItems(control.globalKanbanTasks)).map(\.id)
                    }
                ) { id in
                    guard isCurrent(), let item = richCalendarItems.first(where: { $0.id == id }) else { return nil }
                    return .init(title: item.title, detail: CalendarItem.when(item)) {
                        guard isCurrent() else { return }
                        openRichGlobal(.calendar)
                    }
                },
                .init(kind: .usage, ids: { [weak control] in control?.tokenUsage == nil ? [] : ["usage"] }) { id in
                    guard isCurrent(), id == "usage", let usage = controlCenter.tokenUsage else { return nil }
                    return .init(
                        title: "Usage · past \(usage.days) days",
                        detail: "\(usage.apiCalls) API calls · \(usage.sessions) sessions · last loaded report"
                    ) {
                        guard isCurrent() else { return }
                        openRichGlobal(.usage)
                    }
                },
                .init(kind: .trace, ids: { [weak dock] in dock?.navigationSessionID.map { [$0] } ?? [] }) { id in
                    guard isCurrent(), id == model.navigationSessionID else { return nil }
                    return .init(
                        title: model.currentSessionTitle ?? "Session execution",
                        detail: "Open the existing Timeline projection"
                    ) {
                        guard isCurrent() else { return }
                        NotificationCenter.default.post(name: .hermOpenRichTrace, object: scope)
                        ensureInspectorPanelVisible()
                    }
                },
                .init(kind: .subagent, ids: { [weak dock] in dock?.displayedSubagents.map(\.id) ?? [] }) { id in
                    guard isCurrent(), let agent = model.displayedSubagents.first(where: { $0.id == id }) else {
                        return nil
                    }
                    return .init(subagent: agent) {
                        guard isCurrent() else { return }
                        inspectorScope = .session
                        SessionMessageTabs.shared.open(.subagents(.init(workerID: id)), in: identity)
                        ensureInspectorPanelVisible()
                    }
                },
                .init(kind: .plan, ids: { [weak dock] in dock?.currentTodoPlan == nil ? [] : ["plan"] }) { id in
                    guard isCurrent(), id == "plan", let plan = model.currentTodoPlan else { return nil }
                    return .init(plan: plan)
                },
                .init(
                    kind: .backgroundTask,
                    ids: { [weak dock] in
                        dock?.currentSessionBackgroundTasks.sorted { $0.startedAt > $1.startedAt }.map(\.id) ?? []
                    }
                ) { id in
                    guard isCurrent(), let task = model.currentSessionBackgroundTasks.first(where: { $0.id == id })
                    else { return nil }
                    return .init(backgroundTask: task)
                },
                .init(kind: .automation, ids: { [weak control] in control?.cronJobs.map(\.id) ?? [] }) { id in
                    // Two profiles can own the same job ID; an ambiguous one is not shown.
                    let jobs = controlCenter.cronJobs.filter { $0.id == id }
                    guard isCurrent(), jobs.count == 1, let job = jobs.first else { return nil }
                    return .init(automation: job) {
                        guard isCurrent() else { return }
                        openRichGlobal(.automations)
                    }
                },
                .init(kind: .goal, ids: { [weak dock] in dock?.currentSessionControl?.goal == nil ? [] : ["goal"] }) {
                    id in
                    guard isCurrent(), id == "goal", let goal = model.currentSessionControl?.goal else { return nil }
                    return .init(goal: goal)
                },
                .init(kind: .loop, ids: { [weak dock] in dock?.currentSessionControl?.loop == nil ? [] : ["loop"] }) {
                    id in
                    guard isCurrent(), id == "loop", let loop = model.currentSessionControl?.loop else { return nil }
                    return .init(loop: loop)
                },
                .init(kind: .bot, ids: { [weak dock] in dock?.currentBotActivity.map(\.id) ?? [] }) { id in
                    guard isCurrent(), let record = model.currentBotActivity.first(where: { $0.id == id }) else {
                        return nil
                    }
                    return .init(bot: record)
                },
            ],
            changes: dock.activityPresentation.objectWillChange.map { _ in () }
                .merge(
                    with: dock.$todoPlan.map { _ in () }, dock.$backgroundTasks.map { _ in () },
                    dock.$sessionControl.map { _ in () }, dock.$sessionControlStale.map { _ in () },
                    dock.$botActivityRevision.map { _ in () }
                )
                .receive(on: RunLoop.main).eraseToAnyPublisher())
    }

    private func openRichGlobal(_ tab: ControlTab) {
        sessionNavNavigation.selectGlobal(tab)
        fullscreenGlobalTab = tab
        fullscreenSurface = .global
        inspectorScope = .global
        ensureInspectorPanelVisible()
    }

    private func openRichSource(_ reference: RichArtifactReference) async throws {
        let current = RichReplyContext.destination(for: model)
        let target: DockModel
        if current.sessionID != reference.sessionID || current.profileID != reference.profileID {
            guard
                let session = workspaceModel.sessions.first(where: {
                    $0.id == reference.sessionID && $0.profileID == reference.profileID
                })
            else {
                throw QuickDraftError.message(
                    "The source session is unavailable. Refresh the session inventory and retry.")
            }
            target = openSessionInWorkspace(session)
        } else {
            target = model
        }
        let generation = target.sessionResumeGeneration
        for _ in 0..<120 where target.isRestoringSession {
            try await Task.sleep(for: .milliseconds(50))
            guard generation == target.sessionResumeGeneration else { throw CancellationError() }
        }
        guard target === model, generation == target.sessionResumeGeneration,
            target.navigationSessionID == reference.sessionID,
            (target.sessionProfileID ?? target.profileScopeID) == reference.profileID,
            let rowID = reference.rowID, rowID > 0
        else { throw QuickDraftError.message("The source reply is unavailable in this session.") }
        _ = await target.loadTranscriptHistory(through: rowID)
        guard target === model, generation == target.sessionResumeGeneration,
            let id = target.storedMessageReferences.first(where: {
                reference.messageUID == nil ? $0.value.rowID == rowID : $0.value.uid == reference.messageUID
            })?.key
        else { throw QuickDraftError.message("The source reply could not be loaded.") }
        fullscreenSurface = .conversation
        sessionWorkspaceMode = .chat
        pinnedMessageJumpID = id
    }
}

extension Notification.Name {
    static let hermOpenRichTrace = Notification.Name("herm.open-rich-trace")
}
