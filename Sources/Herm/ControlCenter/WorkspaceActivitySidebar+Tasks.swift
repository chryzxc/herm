import SwiftUI

extension WorkspaceActivitySidebar {
    /// Tasks: Hermes Kanban tasks as a project tracker. It reads the same global
    /// projection as the notch and Office, and reuses the Kanban inspector.
    var tasksContent: some View {
        let planned = TaskSourcePresentation.plannedTasks(control.globalKanbanTasks)
        let hidden = TaskSuggestionMemory.hidden(from: hiddenTaskSuggestionsRaw)
        let sourceItems = hasCurrentTaskSourceScope ? taskSources.items : []
        let byRepository = taskProjectByRepository
        let snapshot = TaskWorkspacePresentation.make(
            tasks: control.globalKanbanTasks, projects: control.projects, scope: taskScope,
            toPlan: TaskSourcePresentation.toPlanByProject(
                sourceItems, projectByRepository: byRepository, planned: planned, hidden: hidden))
        let scopeTitle = TaskWorkspacePresentation.title(for: taskScope, projects: control.projects)
        let toPlanIDs = TaskSourcePresentation.suggestions(
            sourceItems, in: .everything, projectByRepository: byRepository, planned: planned, hidden: hidden
        ).visible.map(\.id)
        let seen = TaskSuggestionMemory.seen(from: seenTaskSuggestionsRaw)
        let toPlanHasNew = !taskScope.isToPlan && toPlanIDs.contains { !seen.contains($0) }
        let place = suggestionPlace
        // Worked out once per render and shared by the subtitle and the section.
        let split = place.map {
            TaskSourcePresentation.suggestions(
                sourceItems, in: $0, projectByRepository: byRepository, planned: planned, hidden: hidden)
        }
        return VStack(spacing: 0) {
            TaskLinksReader(store: control.taskLinks) { links in
                tasksHeader(
                    scopeTitle, snapshot: snapshot, toPlan: split?.visible.count ?? 0,
                    parked: Set(links.parks.keys).subtracting(links.failures))
            }
            AdaptiveSplit(
                breakpoint: 981, primaryMinWidth: 620, secondaryMinWidth: KanbanInspectorPresentation.minimumWidth,
                secondaryIdealWidth: KanbanInspectorPresentation.preferredWidth,
                showsSecondary: selectedKanbanTask != nil, onBack: nil
            ) {
                TaskLinksReader(store: control.taskLinks) { links in
                    TaskWorkspaceView(
                        snapshot: snapshot,
                        scope: $taskScope,
                        scopeTitle: scopeTitle,
                        loadState: tasksLoadState,
                        allTasks: control.globalKanbanTasks,
                        parentLinks: links.parentLinks,
                        parkedTasks: Set(links.parks.keys).subtracting(links.failures),
                        bots: botMode.bots,
                        visibleBots: botMode.visibleBots,
                        avatarImages: botMode.avatarImages,
                        selectedTaskID: selectedKanbanTask?.taskIdentity,
                        canCreate: { control.canCreateTasks(projectID: $0, parent: $1, assigned: $2) },
                        canAssign: { control.canAssignKanbanTask($0, scoped: true) },
                        canStart: { control.canStartTasksPark($0) },
                        canComplete: { control.canMutateKanbanTask(.complete, task: $0, scoped: true) },
                        isPending: { control.isActionPending(control.kanbanWriteID($0)) },
                        onSelect: { task in
                            receiptSelectedTask = nil
                            if selectedKanbanTask?.taskIdentity == task.taskIdentity {
                                selectedKanbanTask = nil
                            } else {
                                selectKanbanTask(task)
                            }
                        },
                        onAssign: { task, bot in
                            if let bot, links.parks[task.taskIdentity] != nil {
                                control.startTasksPark(task, with: bot)
                            } else {
                                control.assignKanbanTask(task, to: bot, scoped: true)
                            }
                        },
                        onComplete: { control.updateKanbanTask($0, action: .complete, scoped: true) },
                        onCreate: { title, projectID, parent, assignee, key in
                            await control.createProjectTask(
                                title: title, body: "", projectID: projectID, parent: parent, assignee: assignee,
                                idempotencyKey: key
                            ).isConfirmed
                        },
                        onDemand: { control.demandTasksDetail($0, mounted: $1) },
                        toPlanCount: toPlanIDs.count,
                        toPlanHasNew: toPlanHasNew,
                        suggestions: place.map { place in
                            AnyView(
                                suggestionsSection(
                                    place, snapshot: snapshot,
                                    split: split ?? (visible: [], hidden: [])
                                )
                                .id(taskScope))
                        }
                    )
                    .id(control.clientBindingGeneration)
                }
            } secondary: {
                if let task = selectedKanbanTask {
                    kanbanDetailPanel(
                        task,
                        presentation: KanbanBoardPresentation.makeSnapshot(
                            tasks: [], bots: botMode.bots, visibleBots: botMode.visibleBots)
                    )
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: control.refreshState(for: "kanban.global")?.lastSuccess) { _, _ in
            if selectedMode == .tasks { control.refreshTasksDetailDemand() }
        }
        .onChange(of: control.clientBindingGeneration) { _, _ in
            selectedKanbanTask = nil
            receiptSelectedTask = nil
            isShowingTaskComposer = false
        }
        .onChange(of: control.globalKanbanTasks) { _, tasks in
            // Follow live changes in the open task; drop it once it leaves the list.
            guard let selected = selectedKanbanTask else { return }
            if let fresh = tasks.first(where: { $0.id == selected.id && $0.boardSlug == selected.boardSlug }) {
                receiptSelectedTask = nil
                if fresh != selected { selectedKanbanTask = fresh }
            } else if receiptSelectedTask != selected.taskIdentity,
                control.refreshState(for: "kanban.global")?.lastSuccess != nil
            {
                selectedKanbanTask = nil
            }
        }
        .onChange(
            of: taskScope == .toPlan(projectID: nil) && selectedMode == .tasks && hostVisible ? toPlanIDs : [],
            initial: true
        ) {
            _, ids in
            // Looking at To plan marks what's there as seen, which clears the sidebar dot.
            guard !ids.isEmpty else { return }
            let raw = TaskSuggestionMemory.raw(seen: ids)
            if raw != seenTaskSuggestionsRaw { seenTaskSuggestionsRaw = raw }
        }
        .task(id: selectedMode == .tasks && hostVisible) {
            // Read GitHub once per visit (and at most every five minutes), so the row count is real.
            guard selectedMode == .tasks && hostVisible else { return }
            refreshTaskSources()
        }
        .onChange(of: taskScope) { _, _ in
            if suggestionPlace != nil { refreshTaskSources() }
        }
        .onChange(of: control.projects.map(\.id)) { _, ids in
            if case .project(let id) = taskScope, !ids.isEmpty, !ids.contains(id) { taskScope = .all }
            if case .toPlan(let id?) = taskScope, !ids.isEmpty, !ids.contains(id) {
                taskScope = .toPlan(projectID: nil)
            }
        }
        .task(id: selectedMode == .tasks && hostVisible) {
            guard selectedMode == .tasks && hostVisible else { return }
            control.refreshGlobalKanban(trigger: .background)
            while !Task.isCancelled {
                let hasLiveTasks = control.globalKanbanTasks.contains {
                    [.running, .blocked, .review].contains(KanbanBoardPresentation.lane(for: $0.status))
                }
                try? await Task.sleep(for: hasLiveTasks ? .seconds(5) : .seconds(15))
                guard !Task.isCancelled, selectedMode == .tasks else { return }
                control.refreshGlobalKanban(trigger: .background)
            }
        }
        .sheet(isPresented: $isShowingTaskComposer) {
            TaskComposerSheet(
                projects: snapshot.projects,
                initialProjectID: {
                    if case .project(let id) = taskScope { return id }
                    return nil
                }(),
                canCreate: { control.canCreateTasks(body: $0, projectID: $1, assigned: false) },
                onCreate: { title, body, projectID, key in
                    await control.createProjectTask(title: title, body: body, projectID: projectID, idempotencyKey: key)
                        .isConfirmed
                },
                failureReason: { control.lastError }
            )
        }
    }

    /// Only To plan lists suggestions; every other view is tasks.
    private var suggestionPlace: TaskSuggestionPlace? {
        switch taskScope {
        case .toPlan(nil): .everything
        case .toPlan(let id?): .project(id)
        case .inbox, .project, .all, .noProject: nil
        }
    }

    var hasCurrentTaskSourceScope: Bool {
        githubEnabled && taskSources.scope == taskSourceScope
    }

    private var taskProjectByRepository: [String: String] {
        hasCurrentTaskSourceScope ? taskSources.projectByRepository : [:]
    }

    private var taskSourceLoadState: TaskSourceModel.LoadState {
        hasCurrentTaskSourceScope ? taskSources.state : .idle
    }

    private func suggestionsSection(
        _ place: TaskSuggestionPlace, snapshot: TaskWorkspaceSnapshot,
        split: (visible: [TaskSourceItem], hidden: [TaskSourceItem])
    ) -> some View {
        let names = Dictionary(snapshot.projects.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let byRepository = taskProjectByRepository
        let renderedScope = taskSourceScope
        return TaskSuggestionsSection(
            title: "From your tools",
            place: place,
            groups: TaskSourcePresentation.groups(
                split.visible, projectByRepository: byRepository, projectNames: names),
            hidden: split.hidden,
            loadState: taskSourceLoadState,
            githubEnabled: githubEnabled,
            planning: taskSources.planning,
            isRetry: { item in
                guard let renderedScope else { return false }
                return pendingSourcePlans[
                    .init(
                        binding: renderedScope.binding, profile: renderedScope.profile,
                        itemID: item.id, githubItemID: item.githubItemID)] != nil
            },
            retryReason: { item in
                guard let renderedScope,
                    let prior = pendingSourcePlans[
                        .init(
                            binding: renderedScope.binding, profile: renderedScope.profile,
                            itemID: item.id, githubItemID: item.githubItemID)]
                else { return nil }
                return sourcePlanUnavailableReason(prior, scope: renderedScope)
            },
            onCheckTasks: { taskScope = .all },
            canPlan: { item, project, assigned in
                guard let renderedScope, renderedScope == taskSourceScope, hasCurrentTaskSourceScope else {
                    return false
                }
                let prior = pendingSourcePlans[
                    .init(
                        binding: renderedScope.binding, profile: renderedScope.profile,
                        itemID: item.id, githubItemID: item.githubItemID)]
                if let prior {
                    return canSubmitSourcePlan(prior, item: item, scope: renderedScope)
                }
                return control.canCreateTasks(
                    body: TaskSourcePresentation.taskBody(for: item), projectID: project, assigned: assigned)
            },
            bots: botMode.visibleBots,
            projectOf: { TaskSourcePresentation.project(of: $0, byRepository) },
            onPlan: { item, projectID, assignee in
                planTaskSource(item, projectID: projectID, assignee: assignee, renderedScope: renderedScope)
            },
            onHide: { hiddenTaskSuggestionsRaw = TaskSuggestionMemory.hiding(hiddenTaskSuggestionsRaw, $0) },
            onShow: { hiddenTaskSuggestionsRaw = TaskSuggestionMemory.showing(hiddenTaskSuggestionsRaw, $0) },
            onChooseSources: { isShowingTaskSources = true },
            onShowEveryProject: {
                withAnimation(.dockEase(duration: 0.18)) { taskScope = .toPlan(projectID: nil) }
            }
        )
    }

    var taskSourceScope: TaskSourceModel.Scope? {
        guard githubEnabled else { return nil }
        return TaskSourceModel.Scope(
            binding: control.clientBindingGeneration, profile: control.projectProfileID,
            projects: control.projects.filter(\.isRenderableProject).map { .init(id: $0.id, path: $0.name) })
    }

    private var taskSourcesButton: some View {
        TaskSourcesButton(
            githubEnabled: githubEnabled,
            viewer: hasCurrentTaskSourceScope ? taskSources.viewer : nil,
            githubState: taskSourceLoadState,
            isPresented: $isShowingTaskSources,
            onToggle: { enabled in
                disabledTaskSourcesRaw = TaskSourcePreferences.toggled(
                    disabledTaskSourcesRaw, .github, enabled: enabled)
                refreshTaskSources()
            }, onRefresh: { refreshTaskSources(force: true) })
    }

    private var resolveProjectRemote: TaskSourceModel.RemoteResolver {
        { [control] path in await control.projectGitHubRemote(path: path) }
    }

    private var githubEnabled: Bool {
        !TaskSourcePreferences.disabled(from: disabledTaskSourcesRaw).contains(.github)
    }

    func refreshTaskSources(force: Bool = false) {
        taskSources.updateScope(taskSourceScope)
        if force {
            taskSources.refresh(resolve: resolveProjectRemote)
        } else {
            taskSources.refreshIfStale(resolve: resolveProjectRemote)
        }
    }

    private func planTaskSource(
        _ item: TaskSourceItem, projectID: String?, assignee: String?, renderedScope: TaskSourceModel.Scope?
    ) {
        guard let renderedScope, hasCurrentTaskSourceScope, renderedScope == taskSourceScope,
            taskSources.items.contains(item), taskSources.planning.insert(item.id).inserted
        else { return }
        let key = SourcePlanKey(
            binding: renderedScope.binding, profile: renderedScope.profile,
            itemID: item.id, githubItemID: item.githubItemID)
        let prior = pendingSourcePlans[key]
        let intent = prior ?? SourcePlanIntent(item: item, projectID: projectID, assignee: assignee)
        let generation = taskSources.generation
        Task {
            defer { if generation == taskSources.generation { taskSources.planning.remove(item.id) } }
            guard renderedScope == taskSourceScope, hasCurrentTaskSourceScope,
                generation == taskSources.generation, taskSources.items.contains(item),
                intent.item.githubItemID == item.githubItemID,
                sourcePlanDestinationAvailable(intent, scope: renderedScope)
            else { return }
            // Keep the intent while the call is suspended. A scope refresh may
            // rebuild this row before Hermes acknowledges the original write.
            pendingSourcePlans[key] = intent
            let result = await control.createProjectTask(
                title: intent.item.title, body: TaskSourcePresentation.taskBody(for: intent.item),
                projectID: intent.projectID, assignee: intent.assignee,
                idempotencyKey: intent.item.url.absoluteString, expectedBinding: renderedScope.binding,
                expectedProfile: renderedScope.profile)
            guard renderedScope == taskSourceScope, hasCurrentTaskSourceScope,
                generation == taskSources.generation, selectedMode == .tasks
            else { return }
            if result.isConfirmed || (result == .rejected && prior == nil) {
                pendingSourcePlans[key] = nil
            }
            guard case .confirmed(let receipt) = result else { return }
            let task = KanbanTaskSummary(
                id: receipt.id, boardSlug: receipt.board, title: intent.item.title, status: receipt.status,
                detail: nil, priority: nil, assignee: nil)
            receiptSelectedTask = task.taskIdentity
            selectKanbanTask(task)
        }
    }

    private func canSubmitSourcePlan(
        _ intent: SourcePlanIntent, item: TaskSourceItem, scope: TaskSourceModel.Scope
    ) -> Bool {
        intent.item.githubItemID == item.githubItemID && sourcePlanDestinationAvailable(intent, scope: scope)
            && control.canCreateTasks(
                body: TaskSourcePresentation.taskBody(for: intent.item), projectID: intent.projectID,
                assigned: intent.assignee != nil)
    }

    private func sourcePlanDestinationAvailable(_ intent: SourcePlanIntent, scope: TaskSourceModel.Scope) -> Bool {
        sourcePlanUnavailableReason(intent, scope: scope) == nil
    }

    private func sourcePlanUnavailableReason(_ intent: SourcePlanIntent, scope: TaskSourceModel.Scope) -> String? {
        intent.unavailableReason(projects: Set(scope.projects.map(\.id)), bots: Set(botMode.visibleBots.map(\.id)))
    }

    private var tasksLoadState: TaskListLoadState {
        let state = control.refreshState(for: "kanban.global")
        if let error = state?.error {
            return .failed(message: error, stale: state?.lastSuccess != nil)
        }
        if state?.lastSuccess == nil { return .loading }
        return .loaded
    }

    private func tasksHeader(
        _ title: String, snapshot: TaskWorkspaceSnapshot, toPlan: Int, parked: Set<KanbanTaskIdentity>
    ) -> some View {
        let canCreate = control.canCreateTasks(projectID: nil, assigned: false)
        return DockPageHeader(
            title: title, subtitle: tasksHeaderSubtitle(snapshot, toPlan: toPlan, parked: parked),
            onRefresh: {
                control.refreshGlobalKanban()
                if taskScope.isToPlan { refreshTaskSources(force: true) }
            },
            isRefreshing: taskScope.isToPlan
                ? taskSourceLoadState == .loading
                : control.refreshState(for: "kanban.global")?.isRefreshing == true,
            trailing: {
                HStack(spacing: DockSpacing.control) {
                    if taskScope.isToPlan { taskSourcesButton }
                    Button {
                        isShowingTaskComposer = true
                    } label: {
                        DockIconLabel("New task", icon: .plus)
                    }
                    .buttonStyle(.dockPrimary)
                    .disabled(!canCreate)
                    .help(
                        canCreate ? "Create a task in Hermes Kanban" : "This Hermes version cannot create Kanban tasks."
                    )
                }
                .dockButtonSize(.compact)
            })
    }

    private func tasksHeaderSubtitle(
        _ snapshot: TaskWorkspaceSnapshot, toPlan: Int, parked: Set<KanbanTaskIdentity>
    ) -> String {
        if taskScope.isToPlan {
            guard githubEnabled else { return "Choose sources" }
            return switch taskSourceLoadState {
            case .idle, .loading: "Checking GitHub…"
            case .loaded: toPlan == 0 ? "Nothing to plan" : "\(toPlan) \(toPlan == 1 ? "suggestion" : "suggestions")"
            case .failed(_, let stale): stale ? "Showing last loaded suggestions" : "GitHub suggestions unavailable"
            }
        }
        return TaskWorkspacePresentation.listSubtitle(
            snapshot, scope: taskScope, loadState: tasksLoadState, parked: parked)
    }
}
