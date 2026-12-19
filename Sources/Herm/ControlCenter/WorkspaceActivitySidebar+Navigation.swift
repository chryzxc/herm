import AppKit
import Foundation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

extension WorkspaceActivitySidebar {
    var sidebarContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsHeader {
                sidebarHeader
            }

            if showsModePicker {
                modePicker
            }
            if selectedMode == .core {
                settingsWorkspaceContent
            } else if selectedMode == .kanban {
                kanbanContent
            } else if selectedMode == .tasks {
                tasksContent
            } else if selectedMode == .officePreview {
                officePreviewContent
            } else if selectedMode == .automations {
                AutomationWorkspaceView(
                    control: control, bots: botMode.visibleBots, avatarImages: botMode.avatarImages,
                    gatewayPicker: pageGatewayPicker, gatewayName: model.sharesMacWorkspace ? nil : gatewayName)
            } else if selectedMode == .usage {
                activityContent
            } else if selectedMode == .calendar {
                VStack(alignment: .leading, spacing: 0) {
                    pageHeader
                    CalendarWorkspaceView(
                        control: control,
                        onOpenTask: { task in
                            select(.kanban)
                            control.revealKanbanTask(task)
                        },
                        onOpenAutomations: { select(.automations) }
                    )
                    .equatable()
                    .id(ObjectIdentifier(control))
                    .dockPadding(.horizontal, 16)
                }
                .frame(maxHeight: .infinity, alignment: .top)
            } else if selectedMode == .integrations {
                let state = selectedIntegrationsWorkspace
                IntegrationsWorkspaceView(state: state, gatewayPicker: integrationsGatewayPicker)
                    .id(ObjectIdentifier(state))
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    pageHeader
                    ScrollView {
                        Group {
                            switch selectedMode {
                            case .changes: changesContent
                            case .automations: automationsContent
                            case .projects: projectsContent
                            case .search: searchContent
                            case .kanban: kanbanContent
                            case .tasks: tasksContent
                            case .officePreview: officePreviewContent
                            case .core: coreContent
                            case .quota: quotaContent
                            // Rendered outside this ScrollView so the work calendar can stay pinned.
                            case .usage, .calendar, .integrations: EmptyView()
                            }
                        }
                        .frame(maxWidth: selectedMode == .core ? 1280 : .infinity, alignment: .topLeading)
                        .frame(maxWidth: .infinity, alignment: .top)
                        .dockPadding(.horizontal, 16)
                        .dockPadding(.bottom, 16)
                    }
                    // Keeps content scrolled past the top from drawing through the title row.
                    .clipped()
                }
            }
        }
        .dockFont(.navigation)
        .disabled(taskReviewRoute != nil)
        .accessibilityHidden(taskReviewRoute != nil)
        .overlay {
            if let route = taskReviewRoute {
                TaskReviewWorkspace(
                    route: route, title: selectedKanbanTask?.title ?? "Task review", control: control, model: model,
                    onSessionOpened: onSessionOpened
                ) {
                    taskReviewRoute = nil
                    if selectedMode == .tasks, selectedKanbanTask == nil { taskScope = .inbox }
                }
            }
        }
        .onChange(of: control.projectProfileID) { _, _ in taskReviewRoute = nil }
        .onChange(of: control.clientBindingGeneration) { _, _ in taskReviewRoute = nil }
    }

    var pageHeader: some View {
        if selectedMode == .kanban {
            AnyView(
                DockPageHeader(
                    title: selectedMode.pageHeaderTitle,
                    subtitle: pageHeaderSubtitle,
                    onRefresh: { applyKanbanFilters() },
                    isRefreshing: !combinedKanban && control.isKanbanRefreshPending,
                    trailing: { if titleRow != nil { kanbanToolbarControls } }
                ))
        } else if selectedMode == .automations {
            AnyView(
                DockPageHeader(
                    title: selectedMode.pageHeaderTitle,
                    subtitle: pageHeaderSubtitle,
                    onRefresh: refreshAutomations,
                    isRefreshing: automationIsRefreshing,
                    trailing: {
                        Button(action: { isShowingAutomationComposer = true }) {
                            DockIconLabel("New automation", icon: .plus)
                        }
                        .buttonStyle(.dockSecondary)
                    }
                ))
        } else if selectedMode == .core {
            AnyView(
                DockPageHeader(
                    title: selectedMode.pageHeaderTitle,
                    subtitle: pageHeaderSubtitle,
                    onRefresh: {
                        control.refresh()
                        Task { await control.configEditor.load() }
                    },
                    isRefreshing: control.isRefreshing,
                    sidebarCollapsed: $isSettingsRailCollapsed,
                    trailing: { pageGatewayPicker }
                ))
        } else if selectedMode == .usage {
            AnyView(
                DockPageHeader(
                    title: selectedMode.pageHeaderTitle,
                    subtitle: pageHeaderSubtitle,
                    // Only the page switch; each tab's own controls sit in its first row.
                    trailing: {
                        HStack {
                            pageGatewayPicker
                            DockTabBar(options: ActivityTab.allCases, selection: $activityTab, title: \.rawValue)
                        }
                    }
                ))
        } else {
            AnyView(
                DockPageHeader(
                    title: selectedMode.pageHeaderTitle,
                    subtitle: pageHeaderSubtitle,
                    trailing: { if selectedMode.usesGatewayScope { pageGatewayPicker } }
                ))
        }
    }

    var settingsWorkspaceContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            pageHeader
            GeometryReader { geometry in
                let layout = SettingsLayoutMode.forWidth(geometry.size.width)
                let container =
                    layout == .rail
                    ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                container {
                    Group {
                        if layout == .rail, !isSettingsRailCollapsed {
                            settingsCategoryRail
                                .frame(width: 240)
                            Divider().overlay(Color.dockBorderLight)
                        } else if layout == .menu {
                            settingsCategoryMenu
                            Divider().overlay(Color.dockBorderLight)
                        }
                    }
                    settingsDetail
                }
            }
        }
        .task(id: "\(model.profileScopeID ?? ""):\(hostVisible)") {
            guard hostVisible else { return }
            await control.configEditor.load(forceSchema: false)
        }
    }

    var settingsCategoryRail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(SettingsCategoryGroup.allCases) { group in
                    DockSectionLabel(title: group.rawValue)
                        .dockPadding(.horizontal, 10)
                        .dockPadding(.top, group == .app ? 0 : 16)
                        .dockPadding(.bottom, 6)
                    ForEach(group.categories) { category in
                        settingsCategoryRow(category)
                    }
                }
            }
            .dockPadding(.horizontal, 10)
            .dockPadding(.vertical, 14)
        }
        .scrollIndicators(.hidden)
    }

    var settingsCategoryMenu: some View {
        DockMenuPicker(title: selectedSettingsCategory.title, selection: $selectedSettingsCategory) {
            ForEach(SettingsCategoryGroup.allCases) { group in
                DockMenuSection(group.rawValue) {
                    ForEach(group.categories) { category in
                        DockMenuOption(category.title, value: category)
                    }
                }
            }
        }
        .dockPadding(.horizontal, 16)
        .dockPadding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func settingsCategoryRow(_ category: SettingsCategory) -> some View {
        let badge = settingsCategoryBadge(for: category)
        return DockNavRow(
            title: category.title,
            icon: category.icon,
            isSelected: selectedSettingsCategory == category,
            showsUpdateBadge: badge?.kind == .dot,
            style: DockThemePalette(theme: dockThemeStore.selectedThemeID)
        ) {
            withAnimation(.dockEase(duration: 0.18)) {
                selectedSettingsCategory = category
            }
        }
        .overlay(alignment: .trailing) {
            if let badge, badge.kind != .dot {
                settingsCategoryBadgeView(badge)
                    .dockPadding(.trailing, 10)
                    .allowsHitTesting(false)
            }
        }
        .help(category.subtitle)
    }

    @ViewBuilder
    func settingsCategoryBadgeView(_ badge: SettingsCategoryBadge) -> some View {
        switch badge.kind {
        case .dot:
            Circle()
                .fill(badge.isWarning ? Color.dockWarningFill : Color.dockAccent)
                .frame(width: 7, height: 7)
        case .count(let count):
            Text("\(count)")
                .dockFont(.compactStatus, weight: .semibold, design: .monospaced)
                .foregroundStyle(badge.isWarning ? Color.dockWarning : Color.dockMetadataText)
        }
    }

    func settingsCategoryBadge(for category: SettingsCategory) -> SettingsCategoryBadge? {
        switch category {
        case .updates:
            if appUpdater.hasUpdate {
                return SettingsCategoryBadge(kind: .dot, isWarning: true)
            }
            return agentUpdateService.phase == .updateAvailable
                ? SettingsCategoryBadge(kind: .dot, isWarning: true)
                : nil
        case .integrations:
            let count = unavailableSetupCapabilities.count
            return count > 0 ? SettingsCategoryBadge(kind: .count(count), isWarning: true) : nil
        case .session:
            let count = control.attention.filter { $0.state == .open }.count
            return count > 0 ? SettingsCategoryBadge(kind: .count(count), isWarning: true) : nil
        case .general, .gateway, .appearance, .statusBar, .notifications, .runtime, .subagents, .providers, .chat,
            .workspace, .safety,
            .browser, .passwords, .memory, .voice, .advanced, .diagnostics:
            return nil
        }
    }

    var settingsDetail: some View {
        settingsDetailScroll
    }

    var settingsDetailScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(selectedSettingsCategory.title)
                        .dockFont(.pageTitle)
                        .foregroundStyle(Color.dockPrimaryText)
                    Text(selectedSettingsCategory.subtitle)
                        .dockFont(.body)
                        .foregroundStyle(Color.dockSecondaryText)
                }
                coreContent
            }
            .frame(maxWidth: selectedSettingsCategory == .updates ? 920 : .infinity, alignment: .leading)
            .dockPadding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dockPadding(.horizontal, 20)
        }
        .id(selectedSettingsCategory)
    }

    /// Work owns its own scrolling (the grid stays put while the day detail
    /// scrolls); Spend is a plain reading-width scroll page.
    var activityContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            pageHeader
            switch activityTab {
            case .work:
                WorkActivityView(
                    control: control,
                    repoPaths: control.usesMacSources ? calendarRepoPaths : [],
                    botsByID: Dictionary(botMode.bots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }),
                    avatarImages: botMode.avatarImages,
                    onOpenTask: { task in
                        select(.kanban)
                        control.revealKanbanTask(task)
                    }
                )
                .equatable()
                .id(ObjectIdentifier(control))
                .task {
                    control.refreshWorkCalendar(
                        month: Date(), repoPaths: control.usesMacSources ? calendarRepoPaths : [])
                    await botMode.refreshNow()
                }
                .dockPadding(.horizontal, 16)
            case .spend:
                GeometryReader { geometry in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            ForEach(visibleReportSources) { source in
                                GatewayReportSection(
                                    control: source.control, title: visibleReportSources.count > 1 ? source.name : nil
                                ) { owner in
                                    UsageWorkspaceView(
                                        control: owner, availableWidth: min(1280, geometry.size.width - 32)
                                    )
                                    .equatable()
                                }
                            }
                        }
                        .frame(maxWidth: 1280, alignment: .topLeading)
                        .frame(maxWidth: .infinity, alignment: .top)
                        .dockPadding(.horizontal, 16)
                        .dockPadding(.bottom, 16)
                    }
                    .clipped()
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    var officeKanbanIsCurrent: Bool {
        control.globalKanbanIsCurrent
    }

    var officePreviewContent: some View {
        let aliases = Dictionary(
            control.activeSessions.compactMap { row in row.storedSessionID.map { (row.id, $0) } },
            uniquingKeysWith: { first, _ in first })
        func canonicalID(_ id: String) -> String { aliases[id] ?? model.rowSessionID(id) }
        let activity = OfficeSessionActivity(control.latestActivities, sessions: control.activeSessions)
        let liveWork = officeLiveWork(activity: activity)
        let routes = officeTimelineRoutes(liveWork)
        let recentOrigins = Set(control.activeSessions.map { canonicalID($0.id) })
            .union(model.sessions.prefix(24).map(\.id))
            .union(model.currentSessionIDs)
            .union(liveWork.compactMap(\.originSessionID))
        let handoffs = recentOrigins.sorted().flatMap { model.botActivityBySessionID[$0, default: []].suffix(12) }
        let handoffTitles = officeHandoffTitles(
            Set(liveWork.compactMap(\.originSessionID) + handoffs.map(\.originSessionID)))
        return OfficePreviewView(
            kanbanTasks: control.globalKanbanTasks,
            bots: botMode.bots,
            mainSessions: officeMainSessions(liveWork: liveWork, activity: activity, canonicalID: canonicalID),
            liveWork: liveWork,
            botActivity: model.status == .offline || botMode.inventory.availability != .ready
                ? BotActivityBoard() : botMode.activity,
            activityBySession: activity.steps,
            handoffTitles: handoffTitles,
            recentEvents: OfficeDeskEvent.recent(
                activity: control.latestActivities, handoffs: handoffs, tasks: control.globalKanbanTasks,
                originTitles: handoffTitles),
            timelineSessions: Set(routes.keys),
            onOpenTimeline: { target in
                if let session = routes[target] { onOpenOfficeTimeline?(session) }
            },
            isOnline: model.status != .offline,
            onOpenSession: { id in
                if let gatewayID = model.secondaryGatewaySettings?.id,
                    let workspace = GatewayWorkspaces.shared.workspace(gatewayID),
                    let session = workspace.activitySessions.first(where: { $0.id == id })
                {
                    onOpenOfficeTimeline?(session)
                } else if let session = model.sessions.first(where: { $0.id == id }) {
                    model.resumeSession(session)
                } else if let session = control.activeSessions.first(where: { canonicalID($0.id) == id }) {
                    control.openLatestActivitySession(session)
                }
            },
            avatarImages: botMode.avatarImages,
            canAssignTasks: control.capabilityAvailable("kanban.assign"),
            isDataCurrent: officeKanbanIsCurrent,
            subtitle: projectionHeaderSubtitle(
                control.projectionState(for: "kanban.board"), fallback: selectedMode.pageHeaderSubtitle),
            onRefresh: {
                control.refreshGlobalKanban()
                control.refresh()
                botMode.refresh()
            },
            isRefreshing: control.isKanbanRefreshPending, gatewayPicker: pageGatewayPicker,
            workActions: officeWorkActions,
            chatPanel: officeChatBot.map { bot in
                AnyView(
                    OfficeBotChatPanel(bot: bot, runtime: model, control: control, bots: botMode) {
                        officeChatBot = nil
                    }.id(bot.id))
            }
        ) { task, botID in
            guard control.capabilityAvailable("kanban.assign") else { return }
            kanbanMutationRequest = KanbanMutationRequest(
                task: task, kind: .assign, value: botID, reclaimFirst: false, scope: kanbanConfirmationScope)
        }
        .task { await botMode.refreshNow(force: true) }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $isShowingTaskComposer) {
            GatewayTaskComposer(
                destination: TaskComposerDestination(control: control),
                projects: TaskWorkspacePresentation.make(
                    tasks: control.globalKanbanTasks, projects: control.projects, scope: .all
                ).projects,
                projectID: nil)
        }
    }

    /// Office work routes through the same confirmation, editor and composer as Kanban and
    /// Tasks, so a change made in the Office follows the same capability gates.
    private var officeWorkActions: OfficeWorkActions {
        let isOnline = model.status != .offline
        return OfficeWorkActions(
            taskCommands: { id in officeTaskCommands(id) },
            newTask: control.canCreateTasks(projectID: nil, assigned: false) ? { isShowingTaskComposer = true } : nil,
            openBotChat: { officeChatBot = $0 },
            sendToBot: isOnline
                ? { text, bot, done in
                    model.sendQuickMessage(text, profileID: bot.id) { error in
                        done(error.map(HermesDiagnosticsService.safeSummary))
                    }
                } : nil)
    }

    private func officeTaskCommands(_ id: String) -> [OfficeTaskCommand] {
        guard let task = control.globalKanbanTasks.first(where: { $0.id == id }) else { return [] }
        let lane = KanbanBoardPresentation.lane(for: task.status)
        let pending = control.isActionPending(control.kanbanWriteID(task))
        let hasAssignee = task.assignee?.isEmpty == false
        let edits = KanbanInspectorPresentation.mutationKinds(lane: lane, hasAssignee: hasAssignee)
            .filter { control.canRunKanbanMutation($0, task: task, scoped: false) }
            .map { kind in
                OfficeTaskCommand(
                    title: kanbanMutationTitle(kind, hasAssignee: hasAssignee), icon: kanbanMutationIcon(kind),
                    isDisabled: pending
                ) { requestKanbanMutation(task, kind) }
            }
        let changes = KanbanInspectorPresentation.statusActions(for: lane)
            .filter { $0 != .delete && control.canMutateKanbanTask($0, task: task) }
            .map { action in
                OfficeTaskCommand(
                    title: kanbanActionTitle(for: action), icon: kanbanActionIcon(for: action),
                    isDestructive: action == .archive, isDisabled: pending
                ) { requestKanbanAction(task, action: action) }
            }
        return changes + edits
    }

    private func officeHandoffTitles(_ origins: Set<String>) -> [String: String] {
        guard !origins.isEmpty else { return [:] }
        var titles: [String: String] = [:]
        for session in control.activeSessions {
            for id in [session.id, session.storedSessionID].compactMap({ $0 }) where origins.contains(id) {
                titles[id] = session.title
            }
        }
        for session in model.sessions where origins.contains(session.id) { titles[session.id] = session.displayTitle }
        if let title = model.currentSessionTitle {
            for id in model.currentSessionIDs where origins.contains(id) { titles[id] = title }
        }
        return titles
    }

    private func officeLiveWork(activity: OfficeSessionActivity) -> [BotLiveWork] {
        guard model.status != .offline else { return [] }
        let currentProfile =
            model.activeBotProfileID ?? model.sessionProfileID ?? model.profileScopeID
            ?? botMode.bots.first(where: \.isDefault)?.id
        let current = Set(
            model.currentSessionIDs.map {
                activity.canonical(ProfileScopedID(profileID: currentProfile, resourceID: $0))
            })
        var work = model.liveBotWork.map { item in
            var item = item
            if let id = item.sessionID {
                let key = activity.canonical(ProfileScopedID(profileID: item.profileID, resourceID: id))
                item.sessionID = key.resourceID
                if item.detail == nil, item.status == .working {
                    item.detail = activity.steps[key]?.first?.activityName
                }
            }
            return item
        }
        guard case .ready = control.projectionState(for: "sessions") else { return work }
        var known = Set(
            work.compactMap { item in
                item.sessionID.map { ProfileScopedID(profileID: item.profileID, resourceID: $0) }
            })
        for session in control.activeSessions {
            guard let profile = session.profileID, botMode.botsByID[profile] != nil else { continue }
            let key = activity.canonical(ProfileScopedID(profileID: profile, resourceID: session.id))
            let lane = OfficeMainSession.lane(for: session.state)
            guard !current.contains(key), lane == .running || lane == .blocked, known.insert(key).inserted
            else { continue }
            work.append(
                BotLiveWork(
                    profileID: profile, sessionID: key.resourceID, status: lane == .blocked ? .blocked : .working,
                    title: session.title, detail: lane == .running ? activity.steps[key]?.first?.activityName : nil))
        }
        return work
    }

    private func officeTimelineRoutes(_ work: [BotLiveWork]) -> [ProfileScopedID: HermesSession] {
        guard onOpenOfficeTimeline != nil else { return [:] }
        let detached = ConversationWindowStore.shared.detachedSessionIDs
        let targets = Set(
            work.compactMap { item in
                item.sessionID.map { ProfileScopedID(profileID: item.profileID, resourceID: $0) }
            })
        guard !targets.isEmpty else { return [:] }
        var routes: [ProfileScopedID: HermesSession] = [:]
        func add(_ sessions: [HermesSession], scope: String? = nil) {
            for session in sessions {
                let key = ProfileScopedID(profileID: session.profileID ?? scope, resourceID: session.id)
                guard targets.contains(key), routes[key] == nil, !detached.contains(session.id) else { continue }
                routes[key] = session
            }
        }
        add(model.sessions, scope: model.profileScopeID)
        add(model.pinnedSessions, scope: model.profileScopeID)
        switch model.allBotSessionsState {
        case .ready(let sessions), .stale(let sessions, _): add(sessions)
        default: break
        }
        add(
            control.activeSessions.compactMap { session in
                guard let id = session.storedSessionID, let profile = session.profileID else { return nil }
                return HermesSession(
                    id: id, profileID: profile, title: session.title, preview: "", startedAt: nil,
                    updatedAt: session.updatedAt, messageCount: 0, source: HermesFeatureIDs.sessionSource)
            })
        return routes
    }

    private func officeMainSessions(
        liveWork: [BotLiveWork], activity: OfficeSessionActivity, canonicalID: (String) -> String
    ) -> [OfficeMainSession] {
        let botIDs = Set(botMode.bots.filter { !$0.isDefault }.map(\.id))
        let namedBotSessionIDs = Set(liveWork.filter { botIDs.contains($0.profileID) }.compactMap(\.sessionID))
        let currentID = model.sessionID.map(canonicalID)
        let sessionsCurrent: Bool
        if case .ready = control.projectionState(for: "sessions") {
            sessionsCurrent = true
        } else {
            sessionsCurrent = false
        }
        var summaries = control.activeSessions.filter { session in
            !namedBotSessionIDs.contains(canonicalID(session.id))
                && (session.profileID.map { !botIDs.contains($0) } ?? true)
        }
        if let id = currentID, !summaries.contains(where: { canonicalID($0.id) == id }),
            !namedBotSessionIDs.contains(id),
            (model.activeBotProfileID ?? model.sessionProfileID).map({
                !botIDs.contains($0)
            }) ?? true
        {
            summaries.append(
                .init(
                    id: id, title: model.sessions.first(where: { $0.id == id })?.displayTitle ?? "Current conversation",
                    state: "unknown", preview: nil))
        }
        return summaries.map { session in
            let id = canonicalID(session.id)
            let current = id == currentID
            let state: String
            if current {
                switch model.status {
                case .working: state = "working"
                case .needsApproval: state = "needs_approval"
                case .needsClarification: state = "needs_clarification"
                case .idle: state = "idle"
                case .offline: state = "offline"
                }
            } else {
                state = sessionsCurrent ? session.state : "unknown"
            }
            let key = activity.canonical(ProfileScopedID(profileID: session.profileID, resourceID: session.id))
            let activities = activity.steps[key, default: []].prefix(12).map {
                OfficeMainSession.Activity(id: $0.id, name: $0.activityName, timestamp: $0.timestamp)
            }
            return OfficeMainSession(
                id: id, title: session.title, state: state, isCurrent: current, activities: activities)
        }
    }

    var pageHeaderSubtitle: String {
        if combinedKanban { return "Tasks across active gateways" }
        if showsGatewayReport {
            let subtitle = selectedMode.pageHeaderSubtitle
            if reportSources.count == 1, let source = reportSources.first, !source.control.usesMacSources {
                return "\(source.name) · \(subtitle)"
            }
            return subtitle
        }
        let subtitle =
            selectedMode == .usage && activityTab == .work && !control.usesMacSources
            ? "Sessions, usage, tasks, and automations" : unscopedPageHeaderSubtitle
        guard pageGatewayPicker == nil, let gatewayName, selectedMode.usesGatewayScope,
            !model.sharesMacWorkspace
        else { return subtitle }
        return "\(gatewayName) · \(subtitle)"
    }

    private var unscopedPageHeaderSubtitle: String {
        switch selectedMode {
        case .kanban:
            return projectionHeaderSubtitle(
                control.projectionState(for: "kanban.board"),
                fallback: kanbanHeaderSubtitle
            )
        case .core:
            return projectionHeaderSubtitle(
                model.runtimeConfigurationProjectionState,
                fallback: selectedMode.pageHeaderSubtitle
            )
        case .automations:
            return projectionHeaderSubtitle(
                control.projectionState(for: "cron.jobs"),
                fallback: selectedMode.pageHeaderSubtitle
            )
        default:
            return selectedMode.pageHeaderSubtitle
        }
    }

    var kanbanHeaderSubtitle: String {
        let boardName =
            control.kanbanBoards.first(where: { $0.slug == control.selectedKanbanBoardSlug })?.name
            ?? control.selectedKanbanBoardSlug
            ?? "Current board"
        let total =
            control.kanbanBoards.first(where: { $0.slug == control.selectedKanbanBoardSlug })?.total
            ?? control.kanbanTasks.count
        return "\(boardName) · \(control.kanbanTasks.count) of \(total) tasks"
    }

    /// A page header reserves one subtitle line, so projection transitions
    /// never insert a temporary row and shift the page underneath the user.
    func projectionHeaderSubtitle<Value: Equatable & Sendable>(
        _ state: HermesProjectionState<Value>?,
        fallback: String
    ) -> String {
        guard let state else { return fallback }
        switch state {
        case .loading:
            return "Refreshing workspace…"
        case .stale:
            return "Refreshing workspace…"
        case .empty:
            return fallback
        case .unavailable, .failed:
            return "Workspace status is unavailable"
        case .ready:
            return fallback
        }
    }

    var sidebarHeader: some View {
        HStack {
            Spacer()
            Button {
                commandPalettePresentation.present()
            } label: {
                DockIcon(.command)
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(Color.dockAccent)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.dockHover)
            .help("Command palette")
            Button(action: onClose) {
                DockIcon(.caretLeft)
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(Color.dockSecondaryText)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.dockSurface4))
            }
            .buttonStyle(.dockHover)
            .dockHitTarget()
            .help("Return to chat")
        }
        .dockPadding(.horizontal, 16)
        .frame(height: 50)
        .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }
    }

    // Keep the cross-file sheet host independent of this projection's concrete SwiftUI layout.
    var observedSidebar: AnyView {
        AnyView(
            sidebarContent
                .background(Color.dockCanvas)
                .fileImporter(
                    isPresented: $showingRepositoryPicker, allowedContentTypes: [.folder],
                    onCompletion: handleRepositoryImport
                )
                // Repository loading is owned by DockPopover's shared context-panel
                // task so switching Global/Session cannot let this view clear or race
                // the workflow projection. Manual Refresh actions still use the local
                // refreshRepository() path below.
                .task(id: hostVisible ? selectedMode : nil) {
                    control.visibleSidebarTabs[sidebarVisibilityID] = hostVisible ? selectedMode : nil
                    guard hostVisible else { return }
                    control.bind(to: model)
                    if selectedMode == .tasks { control.refreshTaskCreationCapabilities() }
                    if selectedMode == .kanban || selectedMode == .tasks {
                        control.refreshSidebarCapabilities()
                    }
                    // The initial tab does not produce an `onChange` event. Load
                    // projections only after binding the CLI client, so a directly
                    // opened Quota or Kanban tab never misses its first request.
                    switch selectedMode {
                    case .quota:
                        break  // Each mounted gateway report refreshes its owner.
                    case .kanban:
                        applyKanbanFilters()
                    case .officePreview, .tasks:
                        control.refreshGlobalKanban()
                        control.refreshLatestActivityProjection()
                    case .projects, .core:
                        control.refreshOnSidebarMount()
                    case .automations, .calendar:
                        await control.refreshRoutineInventory(profileID: model.profileScopeID, includeSessions: true)
                        guard !Task.isCancelled else { return }
                        if selectedMode == .automations {
                            control.refreshCronRuns()
                            reconcileSelectedCronJob()
                        }
                    default: break
                    }
                }
                .onDisappear { control.visibleSidebarTabs[sidebarVisibilityID] = nil }
                .onChange(of: initialMode) { _, mode in selectedMode = mode }
                .onChange(of: model.sessionID) { _, sessionID in
                    sessionSteerFeedback = nil
                    guard hostVisible, control.currentFocus?.sessionID != sessionID else { return }
                    control.focus(sessionID: sessionID)
                    if sessionID != nil {
                        control.refreshPromptBudget()
                    }
                }
                .onChange(of: control.projectSessions) { _, sessions in
                    guard let path = selectedProjectFolderPath, !sessions.isEmpty else { return }
                    store.attachProject(at: path, toSessions: sessions)
                }
                .onChange(of: control.cronJobs) { _, _ in
                    reconcileSelectedCronJob()
                }
                .onChange(of: control.capabilityAvailable("kanban")) { _, available in
                    guard hostVisible, selectedMode == .kanban, available else { return }
                    applyKanbanFilters()
                }
                .onChange(of: model.runtimeConfiguration) { _, _ in
                    guard hostVisible, selectedMode == .quota else { return }
                    for source in visibleReportSources { source.control.refreshProviderQuota() }
                }
                .onChange(of: model.observedKanbanTaskRevision) { _, _ in
                    guard hostVisible else { return }
                    // Keep the board in step with an exact `kanban show <id>` tool
                    // event. The task may not carry a durable session_id, so waiting
                    // for a session-filtered list would leave the board falsely empty.
                    if selectedMode == .officePreview || selectedMode == .tasks {
                        control.refreshGlobalKanban()
                    } else if selectedMode == .kanban {
                        applyKanbanFilters(trigger: .background)
                    }
                }
                .task(id: selectedMode == .quota && hostVisible ? visibleReportSources.map(\.id) : []) {
                    guard selectedMode == .quota, hostVisible else { return }
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 60_000_000_000)
                        guard !Task.isCancelled, selectedMode == .quota else { return }
                        for source in visibleReportSources { source.control.refreshProviderQuota() }
                    }
                }
        )
    }

    var modePicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(compactRailLeading) { compactModeButton($0) }

                compactTabButton(title: "Artifacts", icon: .files, isSelected: false) {
                    onOpenArtifacts()
                }

                ForEach(compactRailTrailing) { compactModeButton($0) }

                DockMenu {
                    DockMenuSection("More") {
                        ForEach(compactOverflowNavigation) { mode in
                            secondaryModeButton(mode)
                        }
                    }
                } label: {
                    compactTabLabel(
                        title: "More",
                        icon: .dotsThreeCircle,
                        detail: isToolsModeSelected ? selectedMode.tabLabel : nil,
                        badgeCount: toolsBadgeCount,
                        isUrgent: toolsBadgeIsUrgent,
                        isSelected: isToolsModeSelected
                    )
                }
                .buttonStyle(.dockHover)
                .help(isToolsModeSelected ? selectedMode.tabLabel : "More control views")
            }
        }
        .dockPadding(.horizontal, 12)
        .dockPadding(.vertical, 6)
        .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }
    }

    func compactTabButton(
        title: String,
        icon: Ph,
        count: Int = 0,
        isUrgent: Bool = false,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            compactTabLabel(
                title: title,
                icon: icon,
                detail: nil,
                badgeCount: count,
                isUrgent: isUrgent,
                isSelected: isSelected
            )
        }
        .buttonStyle(.dockHover)
    }

    func compactTabLabel(
        title: String,
        icon: Ph,
        detail: String?,
        badgeCount: Int,
        isUrgent: Bool,
        isSelected: Bool
    ) -> some View {
        HStack(spacing: 6) {
            DockIcon(icon)
                .dockFont(.metadata, weight: .semibold)
            Text(detail ?? title)
                .lineLimit(1)
            if badgeCount > 0 {
                badgeView(count: badgeCount, isUrgent: isUrgent)
            }
        }
        .dockFont(.metadata, weight: .semibold)
        .foregroundStyle(isSelected ? Color.dockPrimaryText : Color.dockSecondaryText)
        .dockPadding(.horizontal, 10)
        .frame(minHeight: 32)
        .dockSelectionBackground(
            DockThemeShape(cornerRadius: DockLayout.controlRadius), active: isSelected,
            fill: DockThemePalette(theme: DockThemeRuntime.current).selectedFill, allowsInvert: false
        )
        .clipShape(RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous))
        .contentShape(Rectangle())
    }

    struct CompactProjectGroup: Identifiable {
        let id: String
        let title: String
        let sessions: [HermesSession]
    }

    var compactSortedSessions: [HermesSession] {
        model.sessions.sorted { ($0.lastUpdatedAt ?? .distantPast) > ($1.lastUpdatedAt ?? .distantPast) }
    }

    var compactProjectGroups: [CompactProjectGroup] {
        control.projects
            .filter { $0.name != "__no_project__" }
            .map { project in
                let sessions = compactSortedSessions.filter {
                    project.sessionIDs.contains($0.id) || control.projectIDBySessionID[$0.id] == project.id
                }
                let name = URL(fileURLWithPath: project.name).lastPathComponent
                return CompactProjectGroup(
                    id: project.id, title: name.isEmpty ? project.name : name, sessions: sessions)
            }
            .filter { !$0.sessions.isEmpty }
            .sorted {
                ($0.sessions.first?.lastUpdatedAt ?? .distantPast) > ($1.sessions.first?.lastUpdatedAt ?? .distantPast)
            }
    }

    /// Compact mode mirrors the fullscreen rail's daily operator destinations.
    /// Repository and setup surfaces remain available from More.
    var compactRailLeading: [ControlTab] {
        [.kanban, .calendar, .automations, .integrations]
    }

    var compactRailTrailing: [ControlTab] {
        [.officePreview, .usage, .quota, .core]
    }

    func compactModeButton(_ mode: ControlTab) -> some View {
        compactTabButton(
            title: mode.globalRailLabel,
            icon: mode.icon,
            count: badgeCount(for: mode),
            isUrgent: badgeIsUrgent(for: mode),
            isSelected: selectedMode == mode
        ) {
            select(mode)
        }
    }

    /// Every repository Herm has attached to a session, for the Activity page's git log.
    var calendarRepoPaths: [String] {
        Array(Set(store.tasks.compactMap(\.projectPath) + [store.projectPath].compactMap { $0 }))
    }

    var compactOverflowNavigation: [ControlTab] {
        [.projects, .changes, .search]
    }

    var isToolsModeSelected: Bool {
        compactOverflowNavigation.contains(selectedMode)
    }

    var toolsBadgeCount: Int {
        compactOverflowNavigation.reduce(0) { $0 + badgeCount(for: $1) }
    }

    var toolsBadgeIsUrgent: Bool {
        compactOverflowNavigation.contains(where: badgeIsUrgent(for:))
    }

    func navigationMenuLabel(
        title: String,
        detail: String?,
        badgeCount: Int,
        isUrgent: Bool,
        isSelected: Bool
    ) -> some View {
        HStack(spacing: 8) {
            DockIcon(.dotsThreeCircle)
                .dockFont(.body, weight: .semibold)
                .frame(width: 22, alignment: .center)
            Text(detail ?? title)
                .lineLimit(1)
            if badgeCount > 0 {
                badgeView(count: badgeCount, isUrgent: isUrgent)
            }
        }
        .dockFont(.body, weight: .medium)
        .foregroundStyle(isSelected ? Color.dockPrimaryText : Color.dockSecondaryText)
        .dockPadding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
        .dockSelectionBackground(
            DockThemeShape(cornerRadius: DockLayout.controlRadius), active: isSelected,
            fill: DockThemePalette(theme: DockThemeRuntime.current).selectedFill, allowsInvert: false
        )
        .clipShape(RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous))
        .contentShape(Rectangle())
    }

    func secondaryModeButton(_ mode: ControlTab) -> some View {
        Button {
            select(mode)
        } label: {
            HStack {
                DockIconLabel(mode.tabLabel, icon: mode.icon)
                if badgeCount(for: mode) > 0 {
                    Text(badgeLabel(for: mode))
                }
                if selectedMode == mode {
                    DockIcon(.check)
                }
            }
        }
    }

    func modeButton(_ mode: ControlTab) -> some View {
        Button {
            select(mode)
        } label: {
            HStack(spacing: 8) {
                DockIcon(mode.icon)
                    .dockFont(.body, weight: .semibold)
                    .frame(width: 22, alignment: .center)
                Text(mode.globalRailLabel)
                    .lineLimit(1)
                if badgeCount(for: mode) > 0 {
                    badgeView(count: badgeCount(for: mode), isUrgent: badgeIsUrgent(for: mode))
                }
            }
            .dockFont(.body, weight: .semibold)
            .foregroundStyle(selectedMode == mode ? Color.dockPrimaryText : Color.dockSecondaryText)
            .dockPadding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .dockSelectionBackground(
                DockThemeShape(cornerRadius: DockLayout.controlRadius), active: selectedMode == mode,
                fill: DockThemePalette(theme: DockThemeRuntime.current).selectedFill, allowsInvert: false
            )
            .clipShape(RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
    }

    func badgeView(count: Int, isUrgent: Bool) -> some View {
        Text(count > 99 ? "99+" : "\(count)")
            .monospacedDigit()
            .foregroundStyle(isUrgent ? Color.dockOnAccentText : Color.dockPrimaryText)
            .dockPill(tint: isUrgent ? .dockWarningFill : Color.dockAccent.opacity(0.85), solid: true, compact: true)
    }

    func select(_ mode: ControlTab) {
        if selectedMode == .integrations, mode != .integrations {
            selectedIntegrationsWorkspace.requestNavigation { applySelection(mode) }
        } else {
            applySelection(mode)
        }
    }

    private func applySelection(_ mode: ControlTab) {
        if mode != selectedMode { openWorkspacePage?(mode) }
        withAnimation(.dockEase(duration: 0.2)) { selectedMode = mode }
        if mode == .core {
            model.refreshRuntimeConfiguration()
            control.refresh(forceCapabilities: true)
        }
        if mode == .automations {
            control.refresh()
            control.refreshCronRuns()
        }
        if mode == .projects {
            control.refresh()
            if control.usesMacSources { Task { await refreshRepository() } }
        }

        // Always derive the request from this surface's visible controls. A
        // direct refresh can retain the session filter set by Activity, then
        // make the global board look empty while active cards exist.
        if mode == .kanban { applyKanbanFilters() }
        if mode == .changes { Task { await refreshRepository() } }
    }

    func run(_ command: DockAction) {
        switch command {
        case .tab(let tab): select(tab)
        case .captureWindow:
            model.captureDesktopWindow()
            model.requestComposerFocus()
        case .newChat:
            model.newChat()
            model.requestComposerFocus()
        case .focusComposer: model.requestComposerFocus()
        case .stop: model.stop()
        case .voice: model.voiceCapture.onStartNotchVoice?()
        case .refresh:
            control.refresh(forceCapabilities: true)
            Task { await refreshRepository() }
        case .artifacts: onOpenArtifacts()
        case .restartDock: isShowingDockRestartConfirmation = true
        case .workspace: return  // Handled by the owning dock before sidebar routing.
        case .workflow(let recipe):
            guard !recipe.requiresRepository || activeRepositoryPath != nil else { return }
            let repositoryContext = activeRepositoryPath.map { " Repository: \($0)." } ?? ""
            Task { _ = await control.startBackgroundTask(recipe.prompt + repositoryContext) }
        }
    }
}
