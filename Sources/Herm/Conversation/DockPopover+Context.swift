import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension DockPopover {
    func leaveIntegrations(_ action: @escaping () -> Void) {
        sessionNavNavigation.requestLeavingIntegrations(
            resolveGateway: { gatewayWorkspaces.workspace($0)?.integrationsWorkspace }, action)
    }

    private func spotlightSidebarTab(_ session: HermesSession, gatewayID: String? = nil) -> Bool {
        guard !isNarrowLayout else { return false }
        switch fullscreenSurface {
        case .conversation where sessionWorkspaceMode == .chat, .gatewayChat:
            return commandPanes.spotlightOpenSession(
                session.id, profileID: session.profileID ?? (gatewayID == nil ? workspaceModel.profileScopeID : nil),
                gatewayID: gatewayID)
        default:
            return false
        }
    }

    /// Fullscreen has a dedicated navigation rail. Unlike the compact session
    /// picker popover, it keeps the active queue visible while the user works
    /// through a conversation or task.
    var sessionNavQueue: SessionNavQueue {
        SessionNavQueue(
            chatSections: botsListPanel,
            model: workspaceModel,
            botMode: botMode,
            workspaceStore: workspaceStore,
            controlCenter: controlCenter,
            agentUpdateService: agentUpdateService,
            navigationState: sessionNavNavigation,
            dockThemeStore: dockThemeStore,
            sessionPendingDeletion: $sessionPendingDeletion,
            activeSessionID: gatewayChatWorkspace == nil ? model.navigationSessionID : nil,
            activeGlobalTab: fullscreenSurface == .global ? fullscreenGlobalTab : nil,
            isArtifactsActive: fullscreenSurface == .artifacts,
            isPullRequestsActive: fullscreenSurface == .pullRequests,
            isIssuesActive: fullscreenSurface == .issues,
            onNewConversation: { profile in
                // All gateways with no bot filter: stay on the open chat's gateway.
                if profile == nil, sessionNavNavigation.sidebarConversationGatewayID == nil,
                    let gateway = gatewayChatWorkspace, gateway.canStartChat
                {
                    openGatewayChat(gateway)
                } else {
                    startNewConversation(profileID: profile)
                }
            },
            onSelectSession: { session in
                if spotlightSidebarTab(session) { return }
                openSidebarConversation(
                    focusDetached: { ConversationWindowStore.shared.focus(sessionID: session.id) },
                    leave: leaveIntegrations,
                    focusSplit: {
                        sessionPanes.focusOpenSession(
                            session.id, profileID: session.profileID ?? workspaceModel.profileScopeID)
                    },
                    switchProfile: {
                        if let profile = session.profileID, profile != workspaceModel.profileScopeID,
                            botMode.bots.contains(where: { $0.id == profile && !$0.isHidden })
                        {
                            botMode.selectProfile(profile)
                            return changeProfileScope(botMode.selectedProfileID, clearNavigation: false)
                        }
                        return nil
                    },
                    openTarget: { focused in
                        sessionNavNavigation.selectSession(session.id)
                        fullscreenSurface = .conversation
                        inspectorScope = .session
                        if !focused { openSessionInWorkspace(session) }
                    }
                )
            },
            gatewaySession: gatewayChatWorkspace == nil ? nil : gatewaySessionSelection,
            onSelectGatewaySession: { workspace, session in
                if spotlightSidebarTab(session, gatewayID: workspace.id) { return }
                openGatewayChat(workspace, session: session)
            },
            onNewGatewayChat: { workspace, project, profileID in
                openGatewayChat(workspace, project: project, profileID: profileID)
            },
            onOpenMessageBookmark: openSidebarMessageBookmark,
            gatewayWorkspaces: gatewayWorkspaces,
            onSelectTask: { task in
                leaveIntegrations {
                    sessionNavNavigation.selectTask(task.id)
                    if let sessionID = task.sessionID,
                        let session = workspaceModel.sessions.first(where: { $0.id == sessionID })
                    {
                        fullscreenSurface = .conversation
                        inspectorScope = .session
                        openSessionInWorkspace(session)
                    } else {
                        // Workspace tasks without a conversation still have a
                        // useful destination: the global Kanban surface.
                        fullscreenGlobalTab = .kanban
                        fullscreenSurface = .global
                    }
                }
            },
            onOpenGlobal: openWorkspaceGlobal,
            onOpenArtifacts: {
                leaveIntegrations {
                    sessionNavNavigation.selectArtifacts()
                    fullscreenSurface = .artifacts
                }
            },
            onOpenBotChat: { bot, recent in
                leaveIntegrations {
                    if let recent { openRecentBotSession(bot, recent: recent) } else { openBotChat(bot) }
                }
            },
            onOpenPullRequests: {
                leaveIntegrations {
                    sessionNavNavigation.selectPullRequests()
                    fullscreenSurface = .pullRequests
                }
            },
            onOpenIssues: {
                leaveIntegrations {
                    sessionNavNavigation.selectIssues()
                    fullscreenSurface = .issues
                }
            },
            onOpenTiles: {
                leaveIntegrations {
                    sessionNavNavigation.clearSelection()
                    fullscreenSurface = .chatGrid
                }
            },
            onCreateBot: { gatewayID in
                leaveIntegrations {
                    if let gatewayID {
                        guard let gateway = gatewayWorkspaces.workspace(gatewayID),
                            gateway.reachability == .connected, gateway.bots.canCreateBots
                        else { return }
                    } else if !botMode.canCreateBots {
                        return
                    }
                    gatewayPageSelection = gatewayID
                    openBotsPage()
                    openGroupRoomID = ""
                    isCreatingBot = true
                }
            },
            showsFullscreenToggle: true,
            isFullscreen: isFullscreen,
            onFullscreenToggle: toggleFullscreen,
            onSelectProfile: { profile in
                leaveIntegrations {
                    botMode.selectProfile(profile)
                    // Apply the scope now: a sidebar chat from another bot
                    // resumes right after, and a deferred scope change would
                    // start a new chat over it.
                    handleProfileScopeChange(botMode.selectedProfileID)
                }
            },
            onOpenWindow: onOpenWindow,
            isDockedWindow: usesWindowChrome,
            isSidebarCollapsed: chatListCollapsed
        )
    }

    @discardableResult
    func openSessionInWorkspace(
        _ session: HermesSession, profileID: String? = nil, fromExternalLink: Bool = false
    ) -> DockModel {
        gatewayPageSelection = nil
        let profile = profileID ?? session.profileID ?? workspaceModel.profileScopeID
        let holdQueue: ((DockModel) -> Void)? =
            fromExternalLink
            ? { model in
                model.holdQueuedPromptsForExternalNavigation(sessionID: session.id, profileID: profile)
            } : nil
        holdQueue?(workspaceModel)
        if sessionPanes.focusOpenSession(session.id, profileID: profile, beforeActivation: holdQueue) {
            return sessionPanes.focusedProjection ?? workspaceModel
        }
        sessionPanes.focusWorkspaceConversation()
        workspaceModel.resumeSession(session, profileID: profileID)
        return workspaceModel
    }

    private func openSidebarMessageBookmark(_ destination: QuickDestination, record: MessagePinRecord) {
        guard let session = destination.session else { return }
        leaveIntegrations {
            if let window = ConversationWindowStore.shared.window(for: destination) {
                window.focus()
                if let conversation = window.attachmentModel {
                    revealSidebarBookmark(record, in: conversation, destination: destination)
                } else {
                    DockActionErrorCenter.shared.report(
                        "Conversation is loading", message: "Try the bookmark again once the chat opens.")
                }
                return
            }
            if let id = destination.gatewayID {
                guard let gateway = gatewayWorkspaces.workspace(id) else { return }
                showGatewayChat(gateway, session: session, project: nil)
                revealSidebarBookmark(record, in: gateway.activeConversation, destination: destination)
            } else {
                fullscreenSurface = .conversation
                sessionNavNavigation.selectSession(session.id)
                let conversation = openSessionInWorkspace(session, profileID: session.profileID)
                revealSidebarBookmark(record, in: conversation, destination: destination)
            }
        }
    }

    private func revealSidebarBookmark(
        _ record: MessagePinRecord, in conversation: DockModel, destination: QuickDestination
    ) {
        Task { @MainActor in
            await conversation.sessionResumeTask?.value
            guard conversation.navigationSessionID == destination.sessionID,
                conversation.secondaryGatewaySettings?.id == destination.gatewayID,
                (conversation.sessionProfileID ?? conversation.profileScopeID ?? "default")
                    == (destination.profileID ?? "default")
            else {
                DockActionErrorCenter.shared.report(
                    "Couldn’t open bookmarked conversation", message: "Try again after the gateway reconnects.")
                return
            }
            let pin = PinnedMessage(record: record, preview: "")
            if let id = await conversation.messageID(forPin: pin) {
                conversation.sidebarMessageJump.send(id)
            } else {
                DockActionErrorCenter.shared.report(
                    "Couldn’t find bookmarked message", message: "The message is unavailable in this conversation.")
            }
        }
    }

    private func openOfficeTimeline(_ session: HermesSession) {
        if ConversationWindowStore.shared.focus(sessionID: session.id) { return }
        sessionNavNavigation.openSession(session.id)
        fullscreenSurface = .conversation
        let conversation = openSessionInWorkspace(session)
        showSessionRailInspector(.timeline, conversation: conversation)
    }

    func openKanbanChat(_ session: HermesSession, gateway: SecondaryGatewayWorkspace? = nil) {
        leaveIntegrations {
            if let gateway, gatewayWorkspaces.workspace(gateway.id) !== gateway { return }
            let target = SessionPaneDrag(session: session, gatewayID: gateway?.id).destination
            if ConversationWindowStore.shared.focus(target) { return }
            if let gateway {
                showGatewayChat(gateway, session: session, project: nil)
            } else {
                sessionNavNavigation.openSession(session.id)
                fullscreenSurface = .conversation
                openSessionInWorkspace(session)
            }
            inspectorScope = .session
            if isNarrowLayout { isNarrowControlVisible = false }
        }
    }

    var currentNavigationDestination: NavigationDestination {
        NavigationDestination(
            surface: fullscreenSurface,
            tab: fullscreenSurface == .global ? fullscreenGlobalTab : nil,
            sessionID: fullscreenSurface == .conversation ? model.navigationSessionID : nil,
            gitHubSection: isGitHubSurface ? sessionNavNavigation.selectedGitHubSection : nil,
            gitHubItemID: isGitHubSurface ? selectedGitHubItemID : nil,
            gatewaySession: gatewayChatWorkspace == nil ? nil : gatewaySessionSelection,
            gatewayPageID: fullscreenSurface == .global && fullscreenGlobalTab.usesGatewayScope
                ? gatewayPageSelection : nil,
            automationWorkflow: fullscreenSurface == .global && fullscreenGlobalTab == .automations
                ? navHistory.workflow(for: gatewayPageSelection) : nil)
    }

    private var isGitHubSurface: Bool { fullscreenSurface == .pullRequests || fullscreenSurface == .issues }

    /// Only the visible GitHub selection is navigation state. A page refresh,
    /// or a selection change on an inactive page, is not a shell update.
    var gitHubNavigationSelectionChanges: AnyPublisher<String?, Never> {
        guard isGitHubSurface else { return Empty().eraseToAnyPublisher() }
        let selection: Published<String?>.Publisher =
            switch sessionNavNavigation.selectedGitHubSection {
            case .pullRequests: pullRequestCenter.$selectedID
            case .issues: issueCenter.$selectedIssueID
            case .repositories: githubRepositories.$selectedID
            }
        return selection.removeDuplicates().dropFirst().receive(on: DispatchQueue.main).eraseToAnyPublisher()
    }

    private var selectedGitHubItemID: String? {
        switch sessionNavNavigation.selectedGitHubSection {
        case .pullRequests: pullRequestCenter.selectedID
        case .issues: issueCenter.selectedIssueID
        case .repositories: githubRepositories.selectedID
        }
    }

    var navigationHistoryControls: DockNavigationHistory {
        DockNavigationHistory(
            canGoBack: navHistory.canGoBack, canGoForward: navHistory.canGoForward, back: goBack, forward: goForward)
    }

    func goBack() {
        leaveIntegrations { if let destination = navHistory.back() { navigate(to: destination) } }
    }

    func goForward() {
        leaveIntegrations { if let destination = navHistory.forward() { navigate(to: destination) } }
    }

    /// Reopens a visited destination through the same owners the sidebar uses.
    func navigate(to destination: NavigationDestination) {
        leaveIntegrations {
            switch destination.surface {
            case .gatewayChat(let id):
                guard let workspace = gatewayWorkspaces.workspace(id) else { return }
                if let reference = destination.gatewaySession {
                    let session =
                        workspace.sessions.first { $0.scopedID == reference.session }
                        ?? HermesSession(
                            id: reference.session.resourceID, profileID: reference.session.profileID, title: "",
                            preview: "", startedAt: nil, messageCount: 0, source: "")
                    showGatewayChat(workspace, session: session, project: nil)
                } else {
                    showGatewayChat(workspace, session: nil, project: nil)
                }
            case .conversation:
                // History still holds a detached session; bring its window forward instead.
                if let id = destination.sessionID, ConversationWindowStore.shared.focus(sessionID: id) { return }
                if let id = destination.sessionID, let session = workspaceModel.sessions.first(where: { $0.id == id }) {
                    sessionNavNavigation.selectSession(id)
                    inspectorScope = .session
                    openSessionInWorkspace(session)
                }
                fullscreenSurface = .conversation
            case .global:
                let tab = destination.tab ?? .kanban
                if tab.usesGatewayScope { gatewayPageSelection = destination.gatewayPageID }
                sessionNavNavigation.selectGlobal(tab)
                fullscreenGlobalTab = tab
                fullscreenSurface = .global
            case .artifacts:
                sessionNavNavigation.selectArtifacts()
                fullscreenSurface = .artifacts
            case .plugin(let id):
                sessionNavNavigation.selectPlugin(id)
                fullscreenSurface = .plugin(id)
            case .bots: openBotsPage()
            case .pullRequests, .issues:
                let section = destination.gitHubSection ?? (destination.surface == .issues ? .issues : .pullRequests)
                selectGitHubSection(section)
                // A visit recorded before anything was selected keeps whatever the page selects now.
                if let id = destination.gitHubItemID {
                    switch section {
                    case .pullRequests: pullRequestCenter.selectedID = id
                    case .issues: issueCenter.selectedIssueID = id
                    case .repositories: githubRepositories.selectedID = id
                    }
                }
            case .chatGrid:
                sessionNavNavigation.clearSelection()
                fullscreenSurface = .chatGrid
            }
        }
    }

    /// Starts a chat with the selected bot from the sidebar or title picker.
    func startNewConversation() { startNewConversation(prepare: { _ in }) }

    func startNewConversation(profileID: String? = nil, prepare: @escaping (DockModel) -> Void = { _ in }) {
        leaveIntegrations {
            if let profileID {
                botMode.selectProfile(profileID)
                guard botMode.selectedProfileID == profileID else { return }
            }
            prepareWorkspaceNewConversation()
            if let profileID, workspaceModel.profileScopeID != profileID || workspaceModel.profileScopeUnavailable {
                // Switching scope already opens a fresh chat and saves the outgoing draft.
                changeProfileScope(profileID, clearNavigation: false)
            } else {
                workspaceModel.newChat()
            }
            prepare(workspaceModel)
            workspaceModel.requestComposerFocus()
        }
    }

    func prepareWorkspaceNewConversation() {
        gatewayPageSelection = nil
        pendingIssueChatInsets = false
        issueChatInsetSessionID = nil
        sessionNavNavigation.beginNewConversation()
        fullscreenSurface = .conversation
        inspectorScope = .session
        sessionPanes.focusWorkspaceConversation()
    }

    var gatewayChatWorkspace: SecondaryGatewayWorkspace? {
        if fullscreenSurface == .bots { return selectedGatewayWorkspace }
        guard case .gatewayChat(let id) = fullscreenSurface else { return nil }
        return gatewayWorkspaces.workspace(id)
    }

    var selectedGatewayWorkspace: SecondaryGatewayWorkspace? {
        gatewayPageSelection.flatMap(gatewayWorkspaces.workspace)
    }

    var gatewayReportSources: [GatewayReportSource] {
        [
            GatewayReportSource(
                id: workspaceModel.gatewaySettings.id, name: workspaceModel.gatewaySettings.name, control: controlCenter
            )
        ]
            + gatewayWorkspaces.workspaces.map {
                GatewayReportSource(id: $0.id, name: $0.settings.name, control: $0.control)
            }
    }

    var gatewayPagePicker: GatewayPagePicker? {
        guard !gatewayWorkspaces.workspaces.isEmpty else { return nil }
        let options =
            [
                GatewayPagePicker.Option(
                    id: nil, name: workspaceModel.gatewaySettings.name, isLocal: workspaceModel.sharesMacWorkspace)
            ]
            + gatewayWorkspaces.workspaces.map {
                GatewayPagePicker.Option(id: $0.id, name: $0.settings.name, isLocal: $0.model.sharesMacWorkspace)
            }
        return GatewayPagePicker(
            options: options,
            selection: Binding(
                get: { selectedGatewayWorkspace?.id },
                set: { id in
                    gatewayPageSelection = id
                    openGroupRoomID = ""
                    isCreatingBot = false
                    if fullscreenSurface == .bots { refreshScopedBots() }
                }))
    }

    var scopedBotMode: BotModeModel { selectedGatewayWorkspace?.bots ?? botMode }
    var scopedBotPanes: SessionPaneStore { selectedGatewayWorkspace?.panes ?? sessionPanes }

    func startNewChatInCurrentGateway() {
        if fullscreenSurface == .chatGrid, let gateway = tilesGateway {
            openGatewayChat(gateway)
        } else if case .gatewayChat = fullscreenSurface {
            if let workspace = gatewayChatWorkspace { openGatewayChat(workspace) }
        } else {
            startNewConversation()
        }
    }

    func openGatewayChat(
        _ workspace: SecondaryGatewayWorkspace, session: HermesSession? = nil, project: GatewayProject? = nil,
        profileID: String? = nil
    ) {
        leaveIntegrations { showGatewayChat(workspace, session: session, project: project, profileID: profileID) }
    }

    private func showGatewayChat(
        _ workspace: SecondaryGatewayWorkspace, session: HermesSession?, project: GatewayProject?,
        profileID: String? = nil
    ) {
        guard gatewayWorkspaces.workspace(workspace.id) === workspace else { return }
        if let session {
            if ConversationWindowStore.shared.focus(
                SessionPaneDrag(session: session, gatewayID: workspace.id).destination)
            {
                return
            }
            workspace.open(session)
            gatewaySessionSelection = workspace.reference(for: session)
        } else {
            guard workspace.canStartChat else { return }
            workspace.newChat(in: project, profileID: profileID)
            gatewaySessionSelection = nil
        }
        sessionNavNavigation.clearSelection()
        gatewayPageSelection = workspace.id
        fullscreenSurface = .gatewayChat(workspace.id)
    }

    func showGatewayChatSurface(_ gateway: SecondaryGatewayWorkspace, conversation: DockModel) {
        guard gatewayWorkspaces.workspace(gateway.id) === gateway else { return }
        gatewaySessionSelection = conversation.navigationSessionID.map {
            GatewaySessionReference(
                gatewayID: gateway.id,
                session: ProfileScopedID(
                    profileID: conversation.sessionProfileID, resourceID: $0))
        }
        sessionNavNavigation.clearSelection()
        gatewayPageSelection = gateway.id
        fullscreenSurface = .gatewayChat(gateway.id)
        inspectorScope = .session
        if isNarrowLayout { isNarrowControlVisible = false }
    }

    var commandPanes: SessionPaneStore {
        if fullscreenSurface == .chatGrid, let gateway = tilesGateway { return gateway.panes }
        return gatewayChatWorkspace?.panes ?? sessionPanes
    }

    func runDockAction(_ action: DockAction) {
        if fullscreenSurface == .chatGrid, let gateway = tilesGateway {
            if action == .newChat { return openGatewayChat(gateway) }
            if action == .refresh { return gateway.refresh() }
        }
        let panes = commandPanes
        if action == .stop {
            panes.commandConversation?.stop()
            return
        }
        if action == .focusComposer {
            panes.commandConversation?.requestComposerFocus()
            return
        }
        if let gatewayID = panes.commandGatewayID {
            switch action {
            case .newChat:
                if let gateway = gatewayWorkspaces.workspace(gatewayID) { openGatewayChat(gateway) }
                return
            case .refresh:
                gatewayWorkspaces.workspace(gatewayID)?.refresh()
                return
            case .voice, .workflow, .captureWindow: return
            default: break
            }
        } else if case .workspace(let id) = action {
            guard let item = visibleActions.first(where: { $0.id == id }) else { return }
            DispatchQueue.main.async { runWorkspaceAction(item) }
            return
        } else if let actionHandler = commandPalettePresentation.actionHandler {
            actionHandler(action)
            return
        }
        switch action {
        case .tab(let tab):
            presentDeferredSidebarAction(action, on: tab)
        case .captureWindow:
            model.captureDesktopWindow()
            model.requestComposerFocus()
        case .newChat:
            startNewConversation()
        case .focusComposer, .stop, .workspace:
            break
        case .voice:
            workspaceModel.voiceCapture.onStartNotchVoice?()
        case .refresh:
            controlCenter.refresh(forceCapabilities: true)
            let path = activeSessionRepositoryPath
            Task {
                await developerWorkflow.setActiveRepository(
                    path: path,
                    preferences: repositoryPreferences,
                    control: controlCenter, force: true
                )
            }
        case .artifacts:
            navigate(
                to: NavigationDestination(
                    surface: .artifacts, tab: nil, sessionID: nil, gitHubSection: nil, gitHubItemID: nil))
        case .restartDock:
            presentDeferredSidebarAction(action, on: fullscreenGlobalTab)
        case .workflow(let recipe):
            guard !recipe.requiresRepository || activeSessionRepositoryPath != nil else { return }
            let repositoryContext = activeSessionRepositoryPath.map { " Repository: \($0)." } ?? ""
            Task { _ = await controlCenter.startBackgroundTask(recipe.prompt + repositoryContext) }
        }
    }

    private func presentDeferredSidebarAction(_ action: DockAction, on tab: ControlTab) {
        commandPalettePresentation.pendingAction = action
        navigate(
            to: NavigationDestination(
                surface: .global, tab: tab, sessionID: nil, gitHubSection: nil, gitHubItemID: nil))
    }

    func handleProfileScopeChange(_ profileID: String?) {
        switchProfileOnly(
            { changeProfileScope(profileID) },
            open: { returningSession in
                if fullscreenSurface == .conversation { sessionNavNavigation.selectSession(returningSession.id) }
                openSessionInWorkspace(returningSession)
            })
    }

    @discardableResult
    func changeProfileScope(_ profileID: String?, clearNavigation: Bool = true) -> HermesSession? {
        let normalized = profileID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected = normalized?.isEmpty == false ? normalized : nil
        if workspaceModel.profileScopeID == selected, !workspaceModel.profileScopeUnavailable {
            controlCenter.setProjectProfile(selected)
            return nil
        }
        sessionPanes.focusWorkspaceConversation()
        let returningSession = workspaceModel.setProfileScope(selected)
        controlCenter.setProjectProfile(selected)
        if clearNavigation { sessionNavNavigation.clearSelection() }
        clearSessionSurfaceSelections()
        cachedProjectName = nil
        cachedSessionRepositoryPath = nil
        return returningSession
    }

    var fullscreenGlobalControlSurface: some View {
        let sources = gatewayReportSources
        let hasKanbanFilter = fullscreenGlobalTab == .kanban && sources.count > 1
        let hasTasksFilter = fullscreenGlobalTab == .tasks && sources.count > 1
        let groupedSelection = hasTasksFilter ? $taskGatewayID : $groupedGatewayID
        let selectedID = sources.first { $0.id == groupedSelection.wrappedValue }?.id
        let gateway =
            hasKanbanFilter || hasTasksFilter
            ? selectedID.flatMap(gatewayWorkspaces.workspace)
            : (fullscreenGlobalTab.usesGatewayScope ? selectedGatewayWorkspace : nil)
        let picker =
            hasKanbanFilter || hasTasksFilter
            ? GatewayPagePicker(
                options: [.all] + sources.map(\.option),
                selection: Binding(
                    get: { selectedID },
                    set: { id in
                        if hasTasksFilter {
                            taskGatewayInitialScope = .all
                            panelPresentation.needsYouVisit = nil
                        }
                        groupedSelection.wrappedValue = id
                    }))
            : gatewayPagePicker
        return gatewayControlSurface(
            gateway, picker: picker, combinedKanban: hasKanbanFilter && selectedID == nil,
            combinedTasks: hasTasksFilter && selectedID == nil)
    }

    private var botRosterSources: [BotRosterSource] {
        let primary = workspaceModel.gatewaySettings
        return [
            BotRosterSource(
                option: .init(id: primary.id, name: primary.name, isLocal: workspaceModel.sharesMacWorkspace),
                runtime: workspaceModel)
        ]
            + gatewayWorkspaces.workspaces.map { gateway in
                BotRosterSource(
                    option: .init(
                        id: gateway.id, name: gateway.settings.name, isLocal: gateway.model.sharesMacWorkspace),
                    runtime: gateway.model)
            }
    }

    private var integrationGateways: [WorkspaceActivitySidebar.IntegrationGatewaySource] {
        gatewayWorkspaces.workspaces.map { gateway in
            .init(
                option: .init(id: gateway.id, name: gateway.settings.name, isLocal: gateway.model.sharesMacWorkspace),
                workspace: { gateway.integrationsWorkspace })
        }
    }

    private func gatewayControlSurface(
        _ gateway: SecondaryGatewayWorkspace?, picker: GatewayPagePicker?, combinedKanban: Bool, combinedTasks: Bool
    ) -> some View {
        WorkspaceActivitySidebar(
            model: gateway?.model ?? workspaceModel,
            commandPalettePresentation: commandPalettePresentation,
            botMode: gateway?.bots ?? botMode,
            store: gateway?.workspaceStore ?? workspaceStore,
            control: gateway?.control ?? controlCenter,
            workflow: developerWorkflow,
            dockThemeStore: dockThemeStore,
            onClose: onClose,
            onRestartDock: {
                // Do not restore the old session's model pin after relaunch.
                // The restart is explicitly a provider/account sync boundary.
                workspaceModel.newChat()
                agentUpdateService.restartDock()
            },
            onOpenArtifacts: {},
            onOpenProjectConversation: { session in
                if let gateway {
                    let conversation = gateway.projectConversation(session, profileID: gateway.control.projectProfileID)
                    showGatewayChat(gateway, session: conversation, project: nil)
                    return
                }
                controlCenter.openProjectSession(session)
                sessionNavNavigation.openProjectSession(sessionID: session.storedSessionID ?? session.id)
                fullscreenSurface = .conversation
            },
            onSessionOpened: { sessionID in
                sessionPanes.focusWorkspaceConversation()
                sessionNavNavigation.openProjectSession(sessionID: sessionID)
                // Global surfaces (such as Projects) own discovery; after a
                // session is chosen, return the user to the shared chat
                // workspace where that session is visible.
                fullscreenSurface = .conversation
            },
            onOpenOfficeTimeline: { session in
                if let gateway {
                    showGatewayChat(gateway, session: session, project: nil)
                    showSessionRailInspector(.timeline, conversation: gateway.activeConversation)
                } else {
                    openOfficeTimeline(session)
                }
            },
            showsHeader: false,
            showsModePicker: false,
            initialMode: fullscreenGlobalTab,
            initialTaskScope: fullscreenGlobalTab == .tasks ? taskGatewayInitialScope : .all,
            needsYouVisit: panelPresentation.needsYouVisit,
            agentUpdateService: agentUpdateService,
            integrationsWorkspace: sessionNavNavigation.integrations(
                client: workspaceModel.controlRPCClient, store: workspaceStore),
            integrationGateways: integrationGateways,
            integrationGatewayID: $sessionNavNavigation.integrationGatewayID,
            rosterSources: botRosterSources,
            gatewayName: fullscreenGlobalTab.usesGatewayScope
                ? gateway?.settings.name ?? workspaceModel.gatewaySettings.name : nil,
            gatewayPicker: fullscreenGlobalTab.usesGatewayScope ? picker : nil,
            reportSources: gatewayReportSources,
            combinedKanban: combinedKanban,
            combinedTasks: combinedTasks,
            onOpenGatewayTask: { source, task in
                groupedGatewayID = source.id
                source.control.revealKanbanTask(task)
            },
            onOpenGatewayTaskScope: { source, scope in
                guard !scope.isToPlan || source.control.usesMacSources,
                    gatewayReportSources.contains(where: { $0.id == source.id && $0.control === source.control })
                else { return }
                panelPresentation.needsYouVisit = nil
                taskGatewayInitialScope = scope
                taskGatewayID = source.id
            },
            gatewayTaskInspector: { row, task, close in
                gatewayTaskDetails(row, task: task, close: close)
            }
        )
        .id(KanbanSurfaceIdentity(model: ObjectIdentifier(gateway?.control ?? controlCenter), combined: combinedKanban))
        .id(combinedTasks)
        .environment(\.openWorkspacePage, openWorkspaceGlobal)
        .environment(\.automationWorkflowKey, navHistory.workflow(for: gateway?.id))
        .environment(\.visitAutomation, { navHistory.visitAutomation($0, gatewayID: gateway?.id) })
        .environment(\.openGitHubItem, openGitHubReference)
        .environment(\.openKanbanChat, { openKanbanChat($0, gateway: gateway) })
        .transformEnvironment(\.chatContextRouter) {
            if let gateway { $0 = chatContextRouter.scope(to: gateway, model: gateway.activeConversation) }
        }
    }

    private func gatewayTaskDetails(
        _ row: GatewayTaskOverview.Row, task: KanbanTaskSummary, close: @escaping () -> Void
    ) -> AnyView {
        let gateway = gatewayWorkspaces.workspace(row.source.id)
        let control = gateway?.control ?? controlCenter
        guard control === row.source.control, row.binding == control.clientBindingGeneration else {
            return AnyView(
                DockEmptyState(
                    title: "Task unavailable", detail: "Its gateway changed. Reopen the task to try again.",
                    icon: .listChecks
                ).frame(width: 440, height: 140))
        }
        return AnyView(
            WorkspaceActivitySidebar(
                model: gateway?.model ?? workspaceModel, botMode: gateway?.bots ?? botMode,
                store: gateway?.workspaceStore ?? workspaceStore, control: control, workflow: developerWorkflow,
                dockThemeStore: dockThemeStore, onClose: close, showsHeader: false, showsModePicker: false,
                initialMode: .tasks, agentUpdateService: agentUpdateService, inspectedGatewayTask: task,
                inspectedGatewayBinding: row.binding
            )
            .environment(\.openGitHubItem, openGitHubReference)
            .environment(
                \.openKanbanChat,
                { session in
                    close()
                    openKanbanChat(session, gateway: gateway)
                }
            )
            .transformEnvironment(\.chatContextRouter) {
                if let gateway { $0 = chatContextRouter.scope(to: gateway, model: gateway.activeConversation) }
            }
            .frame(idealWidth: 540, minHeight: 360, idealHeight: 600)
        )
    }

    var desktopPluginHost: DesktopPluginBridge.Host { desktopPluginHost(for: workspaceModel) }

    /// Bind the bridge to the model that owns the rendered surface.
    private func desktopPluginHost(for conversation: DockModel, inPane: Bool = false) -> DesktopPluginBridge.Host {
        let windows = ConversationWindowStore.shared
        let client = conversation.controlRPCClient
        var openedChat: QuickDestination?
        return DesktopPluginBridge.Host(
            client: client, events: conversation.eventRouter,
            openSession: { id, profile in
                let currentProfile = inPane ? conversation.sessionProfileID : conversation.profileScopeID
                let owner = DockModel.normalizedProfileID(profile) ?? currentProfile ?? "default"
                if inPane, conversation.navigationSessionID == id,
                    (conversation.sessionProfileID ?? "default") == owner
                {
                    openedChat = nil
                    return true
                }
                let session: HermesSession?
                if let listed = workspaceModel.sessions.first(where: {
                    $0.id == id && ($0.profileID ?? "default") == owner
                }) {
                    session = listed
                } else {
                    session = try await HermesControlRPC(client: client).storedSessionDetail(id: id, profileID: owner)
                }
                guard let session else { return false }
                let target = QuickDestination(profileID: owner, sessionID: id, title: session.displayTitle)
                // Navigating the main workspace would tear down the plugin before it can stage its draft.
                windows.open(target)
                guard let window = windows.window(for: target) else { return false }
                openedChat = target
                _ = await window.attachmentModel?.sessionResumeTask?.value
                return true
            },
            composer: { id, action in
                let window = openedChat.flatMap { windows.window(for: $0) }
                let openedModel = window?.attachmentModel
                let target: DockModel
                if let openedChat, let openedModel, openedModel.navigationSessionID == openedChat.sessionID,
                    (openedModel.sessionProfileID ?? "default") == openedChat.profileID,
                    id == nil || id == openedChat.sessionID || id == openedModel.sessionID
                {
                    target = openedModel
                } else if inPane, conversation.navigationSessionID != nil,
                    (id == nil && openedChat == nil) || id == conversation.navigationSessionID
                        || id == conversation.sessionID
                {
                    target = conversation
                } else {
                    return false
                }
                guard target.sessionActionsReady, !target.isRestoringSession else { return false }
                if case .insertBlock(let text) = action {
                    target.draft += (target.draft.isEmpty ? "" : "\n\n") + text
                }
                target.requestComposerFocus()
                return true
            },
            stageNewChatDraft: { text in
                guard !inPane, case .plugin = fullscreenSurface, workspaceModel.sharesMacWorkspace,
                    ComposerSlashCommand(text) == nil
                else {
                    return false
                }
                startNewConversation { $0.stageDraft(text) }
                return true
            })
    }

    private var tilesGateway: SecondaryGatewayWorkspace? {
        sessionNavNavigation.sidebarConversationGatewayID.flatMap(gatewayWorkspaces.workspace)
    }

    private var tilesPicker: GatewayPagePicker? {
        guard let options = gatewayPagePicker?.options else { return nil }
        return GatewayPagePicker(
            options: options,
            selection: Binding(
                get: { tilesGateway?.id },
                set: { id in
                    let primary = workspaceModel.gatewaySettings.id
                    sessionNavNavigation.selectGatewayScope(id ?? primary, primaryGatewayID: primary)
                }))
    }

    private var tilesChatDestinations: SessionNewChatDestinations {
        SessionNewChatDestinations(
            primary: workspaceModel, bots: botMode, store: workspaceStore, gateways: gatewayWorkspaces
        ) {
            openGatewayChat($0, profileID: $1)
        }
    }

    var fullscreenGlobalSurface: some View {
        Group {
            if fullscreenSurface == .chatGrid, let gateway = tilesGateway {
                SessionDashboardGateway(
                    gateway: gateway, bots: gateway.bots, picker: tilesPicker,
                    attentionVisit: panelPresentation.deepLinkAttentionVisit,
                    onShowList: { showGatewayChatSurface(gateway, conversation: gateway.activeConversation) },
                    destinations: tilesChatDestinations, onNew: { startNewConversation(profileID: $0) },
                    onSelect: { openGatewayChat(gateway, session: $0) }
                ).id(ObjectIdentifier(gateway))
            } else if fullscreenSurface == .chatGrid {
                SessionDashboard(
                    model: workspaceModel, bots: botMode, control: controlCenter, store: workspaceStore,
                    picker: tilesPicker, attentionVisit: panelPresentation.deepLinkAttentionVisit,
                    destinations: tilesChatDestinations,
                    onNewConversation: { profile in
                        botMode.selectProfile(profile)
                        guard botMode.selectedProfileID == profile else { return false }
                        sessionNavNavigation.beginNewConversation()
                        inspectorScope = .session
                        sessionPanes.focusWorkspaceConversation()
                        if workspaceModel.profileScopeID != profile || workspaceModel.profileScopeUnavailable {
                            changeProfileScope(profile, clearNavigation: false)
                        } else {
                            workspaceModel.newChat()
                        }
                        workspaceModel.requestComposerFocus()
                        return true
                    },
                    onOpenWorkspace: {
                        sessionNavNavigation.synchronizeActiveSession(model.navigationSessionID)
                        fullscreenSurface = .conversation
                        inspectorScope = .session
                    },
                    onShowList: {
                        sessionNavNavigation.synchronizeActiveSession(model.navigationSessionID)
                        fullscreenSurface = .conversation
                    },
                    onSelectSession: { session in
                        sessionPanes.focusWorkspaceConversation()
                        if let profile = session.profileID, profile != workspaceModel.profileScopeID {
                            botMode.selectProfile(profile)
                            changeProfileScope(botMode.selectedProfileID)
                        }
                    }
                ) {
                    chatConversationContent(railWidth: 0)
                }
            } else if fullscreenSurface == .pullRequests || fullscreenSurface == .issues {
                GitHubWorkspace(
                    repositories: githubRepositories,
                    selection: Binding(
                        get: { () -> GitHubWorkspaceSection in
                            return sessionNavNavigation.selectedGitHubSection
                        },
                        set: { selectGitHubSection($0) })
                ) {
                    if fullscreenSurface == .pullRequests {
                        PullRequestWorkspace(
                            center: pullRequestCenter, projects: controlCenter.projects, onOpenChat: openPullRequestChat
                        )
                        .id("fullscreen-pull-requests")
                    } else {
                        IssueWorkspacePage(
                            center: issueCenter, projects: controlCenter.projects, onOpenChat: openIssueChat
                        )
                        .id("fullscreen-issues")
                    }
                }
                .environment(\.openGitHubItem, openGitHubReference)
                .environment(\.openGitHubRepository, openGitHubRepository)
                // The in-app browser lives in a chat's inspector; GitHub pages have none, so links leave Herm.
                .environment(
                    \.openURL,
                    OpenURLAction {
                        ExternalOpen.open($0)
                        return .handled
                    }
                )
                .environment(
                    \.markdownOpenURL,
                    OpenURLAction { url in
                        if let reference = GitHubMarkdownLink.reference(for: url) {
                            openGitHubReference(reference)
                        } else if url.isFileURL {
                            ExternalOpen.reveal([url])
                        } else {
                            ExternalOpen.open(url)
                        }
                        return .handled
                    })
            } else if fullscreenSurface == .artifacts {
                ArtifactsInspectorView(
                    model: workspaceModel, presentation: .page,
                    atlasProject: { session in
                        guard session.profileID == controlCenter.projectProfileID else { return nil }
                        return controlCenter.project(forSessionID: session.id)?.name
                            ?? workspaceStore.projectPath(forSessionID: session.id)
                    }
                ) { session in
                    sessionNavNavigation.openSession(session.id)
                    fullscreenSurface = .conversation
                    inspectorScope = .session
                    openSessionInWorkspace(session)
                }
                .id("fullscreen-artifacts")
            } else if case .plugin(let id) = fullscreenSurface {
                DesktopPluginPage(pluginID: id, store: .shared, host: desktopPluginHost)
                    .id("fullscreen-plugin-\(id)")
            } else {
                fullscreenGlobalControlSurface
            }
        }
    }

    func openMarkdownURL(_ url: URL, in conversation: DockModel) -> OpenURLAction.Result {
        if url.isFileURL {
            SessionMessageTabs.shared.open(.file(url), in: WorkspaceIdentity.session(conversation))
            ensureInspectorPanelVisible()
            return .handled
        }
        guard !isGlobalSurfaceActive else {
            ExternalOpen.open(url)
            return .handled
        }
        if url.scheme == "herm-bot-preview" {
            if let id = BotMentions.previewBotID(url), let bot = botMode.botsByID[id] {
                SessionMessageTabs.shared.open(.bot(bot), in: WorkspaceIdentity.session(conversation))
            }
            return .handled
        }
        guard let reference = GitHubMarkdownLink.reference(for: url) else {
            openChatWebsite(url, in: conversation)
            return .handled
        }
        let session = WorkspaceIdentity.session(conversation)
        guard gitHubInspector.opening[session] == nil else { return .handled }
        Task {
            guard gitHubInspector.opening[session] == nil else { return }
            let opened = await gitHubInspector.open(reference, session: session)
            guard !isGlobalSurfaceActive, session == WorkspaceIdentity.session(model) else {
                if !opened { ExternalOpen.open(url) }
                return
            }
            guard opened else {
                openChatWebsite(url, in: conversation)
                return
            }
            inspectorScope = .session
            ensureInspectorPanelVisible()
        }
        return .handled
    }

    private func openChatWebsite(_ url: URL, in conversation: DockModel) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), conversation.browserSessionKey != nil else {
            ExternalOpen.open(url)
            return
        }
        let tabID = SessionBrowserStore.shared.present(url, model: conversation)
        showSessionRailInspector(.browser, browserTabID: tabID, conversation: conversation)
    }

    func openWorkspaceGlobal(_ tab: ControlTab) {
        leaveIntegrations {
            if tab == .automations { navHistory.visitAutomation(nil, gatewayID: gatewayPageSelection) }
            sessionNavNavigation.selectGlobal(tab)
            fullscreenGlobalTab = tab
            fullscreenSurface = .global
        }
    }

    func selectGitHubSection(_ section: GitHubWorkspaceSection) {
        if section == .repositories {
            sessionNavNavigation.selectGitHubRepositories()
            fullscreenSurface = .pullRequests
        } else if section == .pullRequests {
            sessionNavNavigation.selectPullRequests()
            fullscreenSurface = .pullRequests
        } else {
            sessionNavNavigation.selectIssues()
            fullscreenSurface = .issues
        }
    }

    func openGitHubRepository(_ repository: GitHubRepositoryReference, kind: GitHubItemKind) {
        if kind == .issue {
            issueCenter.browse(repository: repository)
            selectGitHubSection(.issues)
        } else {
            pullRequestCenter.browse(repository: repository)
            selectGitHubSection(.pullRequests)
        }
    }

    func openGitHubReference(_ reference: GitHubItemReference) {
        if reference.kind == .pullRequest {
            selectGitHubSection(.pullRequests)
            Task { await pullRequestCenter.open(reference) }
        } else {
            selectGitHubSection(.issues)
            Task { await issueCenter.open(reference) }
        }
    }

    var botsListPanel: BotChatsPage {
        let local = workspaceModel.gatewaySettings
        let reports = gatewayReportSources
        let selectedFilter = reports.first(where: { $0.id == sessionNavNavigation.sidebarConversationGatewayID })?.id
        let listGateway =
            selectedFilter == nil ? selectedGatewayWorkspace : selectedFilter.flatMap(gatewayWorkspaces.workspace)
        let listGatewayID = listGateway?.id
        let showsActiveGateway = listGatewayID == selectedGatewayWorkspace?.id
        let bots = listGateway?.bots ?? botMode
        let conversation = listGateway?.activeConversation ?? model
        let sources =
            [
                GatewayBotListSource(
                    gatewayID: nil, name: local.name, isLocal: local.mode == .local, bots: botMode,
                    runtime: workspaceModel)
            ]
            + gatewayWorkspaces.workspaces.map { gateway in
                GatewayBotListSource(
                    gatewayID: gateway.id, name: gateway.settings.name, isLocal: gateway.settings.mode == .local,
                    bots: gateway.bots, runtime: gateway.model)
            }
        let picker =
            reports.count > 1
            ? GatewayPagePicker(
                options: [.all] + reports.map(\.option),
                selection: Binding(
                    get: { selectedFilter },
                    set: { sessionNavNavigation.sidebarGatewayID = $0 }))
            : nil
        return BotChatsPage(
            bots: bots,
            groups: bots.groupChats,
            activeBotID: fullscreenSurface == .bots && showsActiveGateway ? conversation.activeBotProfileID : nil,
            style: DockThemePalette(theme: dockThemeStore.selectedThemeID),
            usesWindowChrome: usesWindowChrome,
            openRoomID: Binding(
                get: { fullscreenSurface == .bots && gatewayPageSelection == listGatewayID ? openGroupRoomID : "" },
                set: { id in
                    if !id.isEmpty {
                        gatewayPageSelection = listGatewayID
                        openBotsPage()
                        isCreatingBot = false
                    }
                    if gatewayPageSelection == listGatewayID { openGroupRoomID = id }
                }),
            isCreatingBot: Binding(
                get: { gatewayPageSelection == listGatewayID && isCreatingBot },
                set: { creating in
                    if creating, gatewayPageSelection != listGatewayID {
                        gatewayPageSelection = listGatewayID
                        openGroupRoomID = ""
                    }
                    if creating { openBotsPage() }
                    if gatewayPageSelection == listGatewayID { isCreatingBot = creating }
                }),
            isCollapsed: chatListCollapsed,
            onOpen: { bot in
                gatewayPageSelection = listGatewayID
                openBotsPage(with: bot)
            },
            sessionPanes: listGateway?.panes ?? sessionPanes,
            folders: bots.folders,
            gatewayPicker: picker,
            activeGateway: sources.first { $0.gatewayID == listGatewayID },
            peerGateways: selectedFilter == nil
                ? GatewayBotListSource.peers(sources, excluding: listGatewayID) : [],
            groupPeerGateways: GatewayBotListSource.peers(sources, excluding: listGatewayID),
            showsActiveGateway: showsActiveGateway,
            onOpenPeer: { gateway, bot in
                gatewayPageSelection = gateway.gatewayID
                openBotsPage(with: bot)
            },
            onOpenPeerRoom: { gateway, roomID in
                gatewayPageSelection = gateway.gatewayID
                isCreatingBot = false
                openGroupRoomID = roomID
                openBotsPage()
            },
            order: (listGateway?.workspaceStore ?? workspaceStore).profilePickerOrder,
            newSession: { profile in
                if let listGateway {
                    openGatewayChat(listGateway, project: nil, profileID: profile)
                } else {
                    startNewConversation(profileID: profile)
                }
            },
            peerOrder: { source in
                (source.gatewayID.flatMap(gatewayWorkspaces.workspace)?.workspaceStore ?? workspaceStore)
                    .profilePickerOrder
            },
            peerSession: { source, profile in
                if let id = source.gatewayID {
                    guard let gateway = gatewayWorkspaces.workspace(id) else { return }
                    openGatewayChat(gateway, project: nil, profileID: profile)
                } else {
                    startNewConversation(profileID: profile)
                }
            },
            showsAgentGrid: $isShowingAgentGrid
        )
    }

    /// Opens a card from the agent grid the way the sidebar opens that agent.
    func openFromAgentGrid(_ source: GatewayBotListSource, _ bot: BotSummary) {
        isShowingAgentGrid = false
        guard source.gatewayID != nil else {
            leaveIntegrations { openBotChat(bot) }
            return
        }
        let page = botsListPanel
        if page.activeGateway == source { page.onOpen(bot) } else { page.onOpenPeer(source, bot) }
    }

    /// Left side of the conversation toolbar: the bot on the Bots page, else the session title.
    @ViewBuilder
    func toolbarIdentity(style: DockThemePalette) -> some View {
        if fullscreenSurface == .bots, let bot = botMode.botsByID[model.activeBotProfileID ?? ""] {
            BotChatToolbarIdentity(bot: bot, imageData: botMode.avatarImages[bot.id], style: style)
                .dockPadding(.horizontal, 8)
        } else {
            sessionIdentity(style: style)
        }
    }

    func openBotsFromRail() {
        guard fullscreenSurface != .bots else { return }
        leaveIntegrations {
            gatewayPageSelection = sessionNavNavigation.sidebarGatewayID.flatMap(gatewayWorkspaces.workspace)?.id
            let bots = scopedBotMode
            let lastID = bots.defaults.string(forKey: BotChatsOrdering.lastBotKey)
            let visible = bots.bots.filter { !$0.isHidden }
            openBotsPage(with: BotChatsOrdering.initialBot(visible, activeID: nil, lastID: lastID))
        }
    }

    /// The Bots page: every bot's main chat beside the open conversation.
    func openBotsPage(with bot: BotSummary? = nil) {
        sessionNavNavigation.selectBots()
        // A forced refresh publishes its spinner twice and rebuilds the page mid-switch;
        // the page polls on its own, so only an empty roster waits on a forced load.
        refreshScopedBots()
        fullscreenSurface = .bots
        inspectorScope = .session
        if let bot {
            scopedBotMode.defaults.set(bot.id, forKey: BotChatsOrdering.lastBotKey)
            openGroupRoomID = ""
            isCreatingBot = false
            openScopedBotChat(bot)
        }
    }

    private func refreshScopedBots() {
        let bots = scopedBotMode
        Task {
            await bots.refreshNow(force: bots.bots.isEmpty, probeCapability: true, minimumInterval: 5, routine: false)
        }
    }

    private func openScopedBotChat(_ bot: BotSummary) {
        scopedBotPanes.focusWorkspaceConversation()
        let runtime = selectedGatewayWorkspace?.model ?? workspaceModel
        runtime.resumeBotChat(bot)
    }

    func openBotChat(_ bot: BotSummary) {
        gatewayPageSelection = nil
        let chat = bot.chat ?? BotChatReference(sessionID: BotService.canonicalBotChatTitle, profileID: bot.id)
        sessionNavNavigation.openBotChat(sessionID: chat.sessionID)
        fullscreenSurface = .conversation
        inspectorScope = .session
        sessionPanes.focusWorkspaceConversation()
        workspaceModel.resumeBotChat(bot)
    }

    func openRecentBotSession(_ bot: BotSummary, recent: BotChatReference) {
        sessionNavNavigation.openSession(recent.sessionID)
        fullscreenSurface = .conversation
        inspectorScope = .session
        openSessionInWorkspace(
            HermesSession(
                id: recent.sessionID,
                profileID: bot.id,
                title: recent.title ?? "",
                preview: recent.preview ?? "",
                startedAt: recent.lastActive,
                updatedAt: recent.lastActive,
                messageCount: 0,
                source: "hermes-bot",
                isHidden: false
            ))
    }

    func openPullRequestChat(_ pullRequest: PullRequestRecord) {
        let prompt = """
            Review pull request #\(pullRequest.number), \"\(pullRequest.title)\", in \(pullRequest.repository.id).
            PR: \(pullRequest.webURL?.absoluteString ?? "Unavailable")
            Branch: \(pullRequest.headBranch) → \(pullRequest.baseBranch)

            Review risks, test coverage, and findings. Do not modify files unless I ask.
            """
        Task {
            let target: DockModel
            if let linkedID = pullRequestChatLinks.sessionID(for: pullRequest.id),
                let linkedSession = workspaceModel.sessions.first(where: { $0.id == linkedID })
            {
                sessionNavNavigation.openPullRequestChat(sessionID: linkedSession.id)
                target = openSessionInWorkspace(linkedSession)
            } else {
                sessionPanes.focusWorkspaceConversation()
                target = workspaceModel
                pullRequestChatLinks.remove(pullRequestID: pullRequest.id)
                if pullRequest.localPath.isEmpty {
                    target.newChat()
                } else {
                    await target.startNewChat(in: pullRequest.localPath)
                }
                if let createdID = target.sessionID {
                    pullRequestChatLinks.save(sessionID: createdID, for: pullRequest.id)
                }
                sessionNavNavigation.openPullRequestChat(sessionID: target.sessionID)
            }
            target.draft = prompt
            fullscreenSurface = .conversation
            inspectorScope = .session
            target.requestComposerFocus()
        }
    }

    func openIssueChat(_ issue: GitHubIssueRecord) {
        let context = IssueContext(issue: issue)
        Task {
            let target: DockModel
            var sessionID: String?
            if let linkedID = pullRequestChatLinks.sessionID(for: context.id),
                let linkedSession = workspaceModel.sessions.first(where: { $0.id == linkedID })
            {
                sessionID = linkedSession.id
                target = openSessionInWorkspace(linkedSession)
            } else {
                sessionPanes.focusWorkspaceConversation()
                target = workspaceModel
                pullRequestChatLinks.remove(pullRequestID: context.id)
                if issue.localPath.isEmpty { target.newChat() } else { await target.startNewChat(in: issue.localPath) }
                sessionID = target.sessionID
                if let sessionID { pullRequestChatLinks.save(sessionID: sessionID, for: context.id) }
            }
            sessionNavNavigation.openIssueChat(sessionID: sessionID)
            issueChatInsetSessionID = sessionID
            pendingIssueChatInsets = sessionID == nil
            target.draft = context.prompt
            fullscreenSurface = .conversation
            inspectorScope = .session
            target.requestComposerFocus()
        }
    }

    var contextPanel: some View {
        VStack(spacing: 0) {
            if sessionWorkspaceMode.usesContextPreview {
                sessionSurfacePreview
                    .transition(.opacity)
                    .animation(.dockEase(duration: 0.2), value: sessionWorkspaceMode)
            } else {
                if !usesSessionNavLayout && !isNarrowLayout {
                    contextPanelHeader
                }

                // Narrow layout swaps the chat out for the inspector, so offer the way back.
                if isNarrowLayout {
                    HStack {
                        Button {
                            withAnimation(.dockEase(duration: 0.2)) { isNarrowControlVisible = false }
                        } label: {
                            Label("Back to chat", systemImage: "chevron.left")
                                .dockFont(.body, weight: .semibold)
                                .foregroundStyle(Color.dockSecondaryText)
                                .dockPadding(.horizontal, 8)
                                .frame(height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.dockHover)
                        .accessibilityLabel("Back to chat")
                        Spacer(minLength: 0)
                    }
                    .dockPadding(.horizontal, 8)
                    .dockPadding(.top, 8)
                }

                Group {
                    switch inspectorScope {
                    case .global:
                        WorkspaceActivitySidebar(
                            model: workspaceModel,
                            commandPalettePresentation: commandPalettePresentation,
                            botMode: botMode,
                            store: workspaceStore,
                            control: controlCenter,
                            workflow: developerWorkflow,
                            dockThemeStore: dockThemeStore,
                            onClose: onClose,
                            onRestartDock: {
                                workspaceModel.newChat()
                                agentUpdateService.restartDock()
                            },
                            onOpenArtifacts: { inspectorScope = .artifacts },
                            onSessionOpened: { sessionID in
                                sessionPanes.focusWorkspaceConversation()
                                sessionNavNavigation.openProjectSession(sessionID: sessionID)
                                fullscreenSurface = .conversation
                                inspectorScope = .session
                            },
                            onOpenOfficeTimeline: openOfficeTimeline,
                            showsHeader: false,
                            initialMode: fullscreenGlobalTab,
                            needsYouVisit: panelPresentation.needsYouVisit,
                            agentUpdateService: agentUpdateService,
                            integrationsWorkspace: sessionNavNavigation.integrations(
                                client: workspaceModel.controlRPCClient, store: workspaceStore),
                            integrationGateways: integrationGateways,
                            integrationGatewayID: $sessionNavNavigation.integrationGatewayID,
                            rosterSources: botRosterSources,
                            reportSources: gatewayReportSources
                        )
                        .environment(\.openGitHubItem, openGitHubReference)
                        .environment(\.visitAutomation) { key in
                            gatewayPageSelection = nil
                            openWorkspaceGlobal(.automations)
                            navHistory.visitAutomation(key, gatewayID: nil)
                        }
                        .environment(\.openKanbanChat, { openKanbanChat($0) })
                    case .session:
                        sessionInspector()
                    case .artifacts:
                        ArtifactsInspectorView(model: model, presentation: .inspector)
                    }
                }
                .transition(.opacity)
                .animation(.dockEase(duration: 0.2), value: inspectorScope)
            }
        }
        .background(Color.clear)
        // This task belongs to the shared context panel, not the Global
        // sidebar. The sidebar is removed in Session scope, but the session
        // inspector still needs the same repository projection loaded.
        .task(id: "\(activeSessionRepositoryIdentity):\(inspectorPanelIsVisible)") {
            // Capture the resolved path at the start of the task. Project
            // membership can transiently disappear during a refresh after
            // this task has been scheduled; that must not turn a valid
            // session repository into nil.
            let repositoryPath = activeSessionRepositoryPath
            guard let repositoryPath else { return }
            if let liveSessionRepositoryPath { cachedSessionRepositoryPath = liveSessionRepositoryPath }
            await developerWorkflow.setActiveRepository(
                path: repositoryPath,
                preferences: repositoryPreferences,
                control: controlCenter,
                metadataOnly: !inspectorPanelIsVisible
            )
        }
        .onAppear {
            refreshCachedProjectName()
            cacheSessionRepositoryPath()
            synchronizeSessionMetadataFromControlCenter()
        }
    }

    @ViewBuilder
    var sessionSurfacePreview: some View {
        switch sessionWorkspaceMode {
        case .explorer:
            if let explorerSelection,
                let activeScope = activeSessionRepositoryScope,
                explorerSelection.scope == activeScope
            {
                RepositoryCodeWorkspaceView(
                    repositoryPath: explorerSelection.scope.repositoryPath,
                    document: explorerSelection.document,
                    onClose: { self.explorerSelection = nil },
                    onSave: { draft, expected in
                        guard self.activeSessionRepositoryScope == explorerSelection.scope else { return false }
                        guard
                            await RepositoryService.saveDocument(
                                path: explorerSelection.scope.repositoryPath, filePath: explorerSelection.document.path,
                                contents: draft, expectedContents: expected)
                        else { return false }
                        guard self.activeSessionRepositoryScope == explorerSelection.scope else { return true }
                        await developerWorkflow.refreshIfActive(
                            path: explorerSelection.scope.repositoryPath,
                            preferences: repositoryPreferences, control: controlCenter)
                        guard self.activeSessionRepositoryScope == explorerSelection.scope else { return true }
                        self.explorerSelection = ScopedRepositoryDocument(
                            scope: explorerSelection.scope,
                            document: RepositoryFileDocument(
                                path: explorerSelection.document.path, contents: draft,
                                byteCount: draft.lengthOfBytes(using: .utf8))
                        )
                        return true
                    },
                    isStandalonePane: !isNarrowLayout
                )
            } else {
                SessionSurfacePreviewPlaceholder(
                    icon: .folder,
                    title: "No file open",
                    detail: "Select a file in the explorer to open it here."
                )
            }
        case .sourceControl:
            SessionChangeDiffPreview(
                file: selectedChange?.file,
                diff: selectedChangeDiff,
                isLoading: isLoadingChangeDiff
            )
        case .pullRequests:
            let path = activeSessionRepositoryPath
            DockObservedPane(model: sessionPullRequestCenter) { center in
                if let path, center.scopedRepositoryPath == path {
                    PullRequestDetailView(center: center, onOpenChat: openPullRequestChat, isInspector: true)
                } else {
                    SessionSurfacePreviewPlaceholder(
                        icon: .folder, title: "No pull request selected",
                        detail: "Select a pull request in the session tab.")
                }
            }
        case .issues:
            let path = activeSessionRepositoryPath
            DockObservedPane(model: sessionIssueCenter) { center in
                if let path, center.scopedRepositoryPath == path {
                    IssueDetailView(center: center, onOpenChat: openIssueChat, isInspector: true)
                } else {
                    SessionSurfacePreviewPlaceholder(
                        icon: .folder, title: "No issue selected", detail: "Select an issue in the session tab.")
                }
            }
        case .chat, .voice:
            EmptyView()
        }
    }

    var contextPanelHeader: some View {
        HStack(spacing: 12) {
            Text("WORKSPACE")
                .dockFont(.metadata, weight: .bold)
                .tracking(1.05)
                .foregroundStyle(Color.dockMetadataText)

            Spacer(minLength: 8)

            scopePicker
        }
        .dockPadding(.horizontal, 16)
        .frame(height: 64)
        .dockPaneTint(Color.dockSurface2)
        .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }
    }

    var contextProjectPath: String? {
        guard let sessionID = model.sessionID,
            let project = controlCenter.project(forSessionID: sessionID),
            project.name != "__no_project__",
            !project.name.isEmpty
        else { return nil }
        return project.name
    }

    var contextProjectName: String? {
        let path = contextProjectPath
        guard let path, !path.isEmpty else { return nil }
        let name = URL(fileURLWithPath: path).lastPathComponent
        return name.isEmpty ? nil : name
    }

    var sessionWorkspaceIdentity: String {
        WorkspaceIdentity.session(
            profileID: model.sessionProfileID ?? model.profileScopeID, sessionID: model.navigationSessionID)
    }

    var cachedSessionRepositoryPath: String? {
        get {
            cachedSessionRepository?.path(for: sessionWorkspaceIdentity)
        }
        nonmutating set {
            cachedSessionRepository = newValue.map { .init(workspace: sessionWorkspaceIdentity, path: $0) }
        }
    }

    var activeSessionRepositoryPath: String? {
        guard model.sharesMacWorkspace else { return nil }
        if let workspace = model.sessionWorkspace { return workspace.repositoryPath }
        return liveSessionRepositoryPath ?? cachedSessionRepositoryPath
    }

    var liveSessionRepositoryPath: String? {
        guard model.sharesMacWorkspace else { return nil }
        if model.sessionID == nil, model.newSessionCreationAuthorized { return model.newSessionProjectPath }
        // The sidebar attaches projects under the stored session id, while a
        // resumed chat may stream under a runtime alias; check both.
        return workspaceStore.projectPath(forSessionID: model.navigationSessionID)
            ?? workspaceStore.resolvedProjectPath(
                forSessionID: model.sessionID,
                hermesProjectPath: model.sessionID.flatMap { controlCenter.project(forSessionID: $0)?.name },
                createdSessionProjectPath: model.sessionID.flatMap { model.createdSessionProjectPaths[$0] }
            )
    }

    var activeSessionRepositoryIdentity: String? {
        activeSessionRepositoryScope?.identity
    }

    var activeSessionRepositoryScope: SessionRepositoryScope? {
        guard let path = activeSessionRepositoryPath else { return nil }
        let sessionID = model.navigationSessionID ?? model.sessionID ?? sessionWorkspaceIdentity
        return SessionRepositoryScope(sessionID: sessionID, repositoryPath: path)
    }

    var sessionGitHubTabsAvailable: Bool {
        activeSessionRepositoryScope?.containsGitRepository(developerWorkflow.repository) == true
    }

    /// The project chooser on an expanded, empty new chat; nil once a session exists.
    var newChatProjectPicker: NewChatProjectPicker? {
        guard isFullscreen, model.sessionID == nil, model.newSessionCreationAuthorized, !model.isCreatingSession,
            model.messages.isEmpty
        else { return nil }
        return NewChatProjectPicker(
            projects: controlCenter.projects,
            selectedPath: model.newSessionProjectPath,
            canCreateProject: model.sharesMacWorkspace && controlCenter.projectMutationsAvailable,
            onSelect: { model.chooseNewChatProject($0) },
            onCreate: {
                await controlCenter.createProject(name: URL(fileURLWithPath: $0).lastPathComponent, folder: $0)
            }
        )
    }

    /// Groups a chat created from the project picker under its project right away.
    func groupPickedProjectSession(storageID: String, path: String) {
        workspaceStore.attachProject(at: path, toSessionID: storageID)
        model.touchSession(sessionID: storageID, at: Date())
        controlCenter.selectProject(forPath: path)
        workspaceModel.loadSessions()
    }

    /// Opens the worktree in a new chat carrying the draft; this chat keeps its folder.
    func openWorktreeInNewChat(_ path: String) async {
        guard await isSelectableWorktree(path) else { return }
        model.newChatMovingDraft(projectPath: path)
    }

    /// Moves this chat to the worktree through Hermes, keeping its conversation.
    func moveChatToWorktree(_ path: String) async {
        guard await isSelectableWorktree(path) else { return }
        await model.moveSessionWorkspace(to: path)
    }

    /// Re-reads the registered worktrees so a stale picker row cannot act.
    private func isSelectableWorktree(_ path: String) async -> Bool {
        guard let scope = activeSessionRepositoryScope else { return false }
        let owner = sessionWorkspaceIdentity
        guard let trees = await RepositoryService.worktrees(path: scope.repositoryPath, fresh: true),
            owner == sessionWorkspaceIdentity, activeSessionRepositoryScope == scope,
            trees.contains(where: { $0.path == path && !$0.isPrunable }),
            FileManager.default.fileExists(atPath: path)
        else {
            if owner == sessionWorkspaceIdentity, activeSessionRepositoryScope == scope {
                model.reportAttachmentError("The worktree is unavailable. Refresh and try again.")
            }
            return false
        }
        return path != scope.repositoryPath
    }

    /// Branches the shown worktree into a fresh one and moves the draft to a
    /// new chat there, so its agent works beside this one without sharing edits.
    func startWorktreeTask(from path: String) async {
        let owner = sessionWorkspaceIdentity
        let scope = activeSessionRepositoryScope
        do {
            let worktree = try await RepositoryService.createTaskWorktree(path: path, id: UUID())
            guard owner == sessionWorkspaceIdentity, scope == activeSessionRepositoryScope else { return }
            model.newChatMovingDraft(projectPath: worktree)
        } catch {
            model.reportAttachmentError(HermesDiagnosticsService.safeSummary(error.localizedDescription))
        }
    }

    /// Updates the cached project name from the live computed value.
    /// Called whenever the session or project membership changes.
    func refreshCachedProjectName() {
        if let contextProjectName {
            cachedProjectName = contextProjectName
        }
    }

    func cacheSessionRepositoryPath() {
        if let liveSessionRepositoryPath {
            cachedSessionRepositoryPath = liveSessionRepositoryPath
        }
    }

    func synchronizeSessionMetadataFromControlCenter() {
        guard let sessionID = model.sessionID,
            let summary = controlCenter.sessionSummary(for: sessionID)
        else { return }
        model.updateCurrentSessionTitle(summary.title)
    }

    var scopePicker: some View {
        HStack(spacing: 0) {
            // The fullscreen right region is an inspector for the active
            // center surface, never a competing global workspace.
            let scopes: [InspectorScope] =
                usesSessionNavLayout || isNarrowLayout
                ? [.session, .artifacts]
                : InspectorScope.allCases
            ForEach(scopes) { scope in
                Button {
                    withAnimation(.dockEase(duration: 0.18)) {
                        inspectorScope = scope
                    }
                } label: {
                    Text(scope.rawValue)
                        .dockFont(.navigation, weight: inspectorScope == scope ? .semibold : .regular)
                        .foregroundStyle(inspectorScope == scope ? Color.dockPrimaryText : Color.dockSecondaryText)
                        .frame(width: 82, height: 34)
                        .background {
                            RoundedRectangle(cornerRadius: DockLayout.controlRadius - 2, style: .continuous)
                                .fill(inspectorScope == scope ? Color.dockAccent.opacity(0.10) : Color.clear)
                        }
                        .overlay(alignment: .bottom) {
                            if inspectorScope == scope {
                                Color.dockAccent.frame(height: 2)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.dockHover)
                .accessibilityLabel("Show \(scope.rawValue) workspace")
            }
        }
        .dockPadding(.horizontal, 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Workspace scope")
    }

    func synchronizeWorkspace(status: HermesStatus? = nil) {
        guard let sessionID = model.sessionID else { return }
        let title =
            model.currentSessionTitle
            ?? model.messages.first(where: { $0.role == .user })?.text
            ?? "Current Herm task"
        let task = workspaceStore.ensureTask(title: title, sessionID: sessionID)

        switch status ?? model.status {
        case .working:
            workspaceStore.updateStatus(.inProgress, for: task.id)
        case .needsApproval:
            workspaceStore.updateStatus(.awaitingApproval, for: task.id)
        case .needsClarification:
            workspaceStore.updateStatus(.awaitingApproval, for: task.id)
        case .idle where task.status == .inProgress || task.status == .awaitingApproval:
            workspaceStore.updateStatus(.readyForReview, for: task.id)
        case .idle, .offline:
            break
        }
    }

    var header: some View { conversationToolbar(identity: nil, groupActions: nil) }

    /// The conversation toolbar; a group room swaps the name and the session controls for its own.
    /// Sidebar toggle and history shown by the leftmost title row while the chat list is hidden.
    @ViewBuilder var toolbarLeadingControls: some View {
        DockTitleLeadingControls(showsBadge: usesWindowChrome) {
            DockSidebarToggle(isCollapsed: chatListCollapsed)
        }
    }

    /// `showsLeadingControls` is false when split columns put this header right of another column.
    func conversationToolbar(
        identity: AnyView?, groupActions: AnyView?, showsLeadingControls: Bool = true,
        scopedChat: ScopedChatToolbar? = nil
    ) -> some View {
        let chat = scopedChat == nil ? model : scopedChat?.conversation
        let isChat = scopedChat != nil || sessionWorkspaceMode == .chat
        let style = DockThemePalette(theme: dockThemeStore.selectedThemeID)
        let showsLeading = hidesChatList && showsLeadingControls
        return GeometryReader { geometry in
            let showsInspector = geometry.size.width >= 440
            HStack(spacing: 4) {
                // Leading like a native toolbar title; actions sit at the trailing edge.
                if showsLeading { toolbarLeadingControls }
                if hidesChatList || isNarrowLayout, !gatewayWorkspaces.workspaces.isEmpty {
                    DockMenu {
                        ForEach(gatewayWorkspaces.workspaces) { gateway in
                            GatewayChatMenu(gateway: gateway, onNew: { openGatewayChat($0) }) {
                                openGatewayChat($0, session: $1)
                            }
                        }
                    } label: {
                        DockIcon(.globe, size: DockLayout.toolbarIconSize, color: .dockSecondaryText)
                    }
                    .help("Gateway chats").accessibilityLabel("Gateway chats")
                }
                Group {
                    if let identity { identity } else { toolbarIdentity(style: style) }
                }
                .layoutPriority(1)
                Spacer(minLength: 12)
                    .frame(maxHeight: .infinity)
                    .background { if usesWindowChrome { TitlebarDoubleClickArea() } }

                if let groupActions {
                    groupActions
                } else {
                    if isChat, let chat, scopedChat != nil || chat.hasNavigatorMessages {
                        // Pinned messages anchor here while the search shortcut uses the same transcript binding.
                        Color.clear.frame(width: 0, height: 0)
                            .dockPopover(isPresented: $isShowingMessagePins, arrowEdge: .bottom) {
                                MessagePinsView(model: chat) { pin in
                                    let identity = WorkspaceIdentity.session(chat)
                                    Task { @MainActor in
                                        guard let id = await chat.messageID(forPin: pin),
                                            WorkspaceIdentity.session(chat) == identity
                                        else { return }
                                        isShowingMessagePins = false
                                        pinnedMessageJumpID = id
                                    }
                                }
                                .task { await chat.refreshMessagePins() }
                            }
                        Button("") { isShowingMessageSearch.toggle() }
                            .keyboardShortcut("f", modifiers: .command)
                            .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
                    }

                    if isChat, chat != nil,
                        ConversationWorkspaceMetrics.sessionRailWidth(availableWidth: geometry.size.width) > 0
                    {
                        Button {
                            isSessionRailVisible.toggle()
                        } label: {
                            DockIcon(
                                .cardsThree, size: DockLayout.toolbarIconSize,
                                weight: isSessionRailVisible ? .fill : .regular,
                                color: isSessionRailVisible ? style.primaryText : style.secondaryText
                            )
                            .frame(width: DockLayout.iconControlSize, height: DockLayout.iconControlSize)
                            .accessibilityAddTraits(isSessionRailVisible ? .isSelected : [])
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.dockHover)
                        .help(isSessionRailVisible ? "Hide session rail" : "Show session rail")
                        .accessibilityLabel(isSessionRailVisible ? "Hide session rail" : "Show session rail")
                        .accessibilityValue(isSessionRailVisible ? "Shown" : "Hidden")
                    }

                    if let scopedChat {
                        scopedSessionViewMenu(scopedChat, includesInspector: !showsInspector, style: style)
                            .fixedSize()
                    } else {
                        if canShowWorkspaceActions {
                            primaryWorkspaceAction
                        }
                        sessionViewMenu(includesInspector: !showsInspector, style: style)
                            .fixedSize()
                    }
                }

                if showsInspector && !inspectorHasOwnToggle && (scopedChat != nil || gatewayChatWorkspace == nil) {
                    if inspectorPanelIsVisible && !isNarrowLayout {
                        DockIconButton(
                            icon: .arrowsOut, label: "Maximize workspace", help: "Cover the chat with the workspace",
                            hasBackground: false, style: style, action: toggleInspectorMaximized)
                    }
                    DockSidebarToggle(
                        isCollapsed: !inspectorPanelIsVisible, edge: .trailing, action: toggleInspectorPanel)
                }
            }
            .dockPadding(.leading, showsLeading && usesWindowChrome ? DockWindowChrome.sidebarToggleLeading : 12)
            .dockPadding(.trailing, 12)
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .frame(height: usesWindowChrome ? DockWindowChrome.titleRowHeight : conversationMetrics.headerHeight)
        .background(usesWindowChrome ? Color.dockSidebar : Color.dockCanvas)
        .overlay(alignment: .bottom) { if usesWindowChrome { DockWindowChrome.titleRowSeparator } }
        .environment(\.dockNavigationHistory, navigationHistoryControls)
    }
}

extension DockPopover {
    /// The session inspector; `talkPanel` is its copy beside full voice mode, which keeps voice
    /// running (no Talk tab, no sidebar toggle) and is closed by the voice preview's own ✕.
    @ViewBuilder
    func sessionInspector(
        talkPanel: Bool = false, conversation: DockModel? = nil, gateway: SecondaryGatewayWorkspace? = nil,
        panes: SessionPaneStore? = nil, usesWorkspaceFeatures: Bool = true
    ) -> some View {
        let conversation = conversation ?? model
        let conversationPanes = panes ?? sessionPanes
        let owner = WorkspaceIdentity.terminalSession(conversation)
        let canBrowse = {
            WorkspaceIdentity.terminalSession(conversation) == owner && conversation.sharesMacWorkspace
                && conversation.secondaryGatewaySettings == nil && conversation.gatewaySettings.mode == .local
                && conversation.browserSessionKey != nil
        }
        let openLink: ((URL) -> Void)? =
            canBrowse()
            ? { url in
                guard canBrowse() else { return }
                openChatWebsite(url, in: conversation)
            } : nil
        let onToggle: (() -> Void)? = talkPanel ? nil : { toggleInspectorPanel() }
        let sections: [SessionInspector.Section] =
            talkPanel || !usesWorkspaceFeatures
            ? [] : [.talk] + (sessionGitHubTabsAvailable ? [.pullRequests, .issues] : [])
        SessionInspector(
            model: conversation,
            botMode: gateway?.bots ?? botMode,
            control: gateway?.control ?? controlCenter,
            workflow: developerWorkflow,
            gitHub: gitHubInspector,
            onOpenPullRequestChat: { if usesWorkspaceFeatures { openPullRequestChat($0) } },
            onOpenIssueChat: { if usesWorkspaceFeatures { openIssueChat($0) } },
            sessionRepositoryPath: usesWorkspaceFeatures
                ? activeSessionRepositoryScope?.repositoryPath ?? activeSessionRepositoryPath : nil,
            sessionProjectIsBound: usesWorkspaceFeatures && activeSessionRepositoryPath != nil,
            sessionTerminalPath: conversation.sessionWorkspace?.cwd,
            terminalMenuActions: TerminalMenuActions(
                openLink: openLink,
                commands: {
                    guard usesWorkspaceFeatures, conversation === model, localActionsAllowed,
                        WorkspaceIdentity.terminalSession(conversation) == owner
                    else { return [] }
                    return visibleActions.filter(\.canCopyCommand)
                }),
            showsHeader: false,
            onToggle: onToggle,
            isMaximized: isInspectorMaximizedForLayout,
            onMaximize: talkPanel ? nil : { toggleInspectorMaximized() },
            titleRowLeading: !talkPanel && hidesChatList && isInspectorMaximizedForLayout
                ? AnyView(toolbarLeadingControls) : nil,
            headerHeight: usesWindowChrome ? DockWindowChrome.titleRowHeight : conversationMetrics.headerHeight,
            usesWindowChrome: usesWindowChrome,
            tabRequest: $sessionInspectorTabRequest,
            conversationPanes: conversationPanes,
            onOpenConversation: { drag in
                if fullscreenSurface == .bots, selectedGatewayWorkspace == nil, let room = openGroupRoom {
                    if conversationPanes.open(drag, beside: room, inSplitView: !isNarrowLayout) {
                        selectSessionMode(.chat)
                        openGroupRoomID = ""
                    }
                } else {
                    conversationPanes.open(drag)
                }
            },
            desktopPluginHost: gateway == nil && conversation.sharesMacWorkspace
                ? desktopPluginHost(for: conversation, inPane: true) : nil,
            workspaceSections: sections,
            workspaceContent: inspectorWorkspaceTab,
            openWorkflowBoard: { task in
                sessionNavNavigation.selectGlobal(.kanban)
                if let task { controlCenter.revealKanbanTask(task) }
            },
            onWorkspaceSection: { if !talkPanel && usesWorkspaceFeatures { showInspectorWorkspaceSection($0) } },
            keepsTalkOpen: conversation.sharesMacWorkspace && usesWorkspaceFeatures && !talkPanel
                && sessionWorkspaceMode == .voice
        )
    }
}
