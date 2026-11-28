import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension DockPopover {
    func leaveIntegrations(_ action: @escaping () -> Void) {
        if let state = sessionNavNavigation.integrationsWorkspace {
            state.requestNavigation(action)
        } else {
            action()
        }
    }

    /// Fullscreen has a dedicated navigation rail. Unlike the compact session
    /// picker popover, it keeps the active queue visible while the user works
    /// through a conversation or task.
    var sessionNavQueue: SessionNavQueue {
        SessionNavQueue(
            model: workspaceModel,
            botMode: botMode,
            workspaceStore: workspaceStore,
            controlCenter: controlCenter,
            agentUpdateService: agentUpdateService,
            navigationState: sessionNavNavigation,
            dockThemeStore: dockThemeStore,
            sessionPendingDeletion: $sessionPendingDeletion,
            activeSessionID: model.navigationSessionID,
            activeGlobalTab: fullscreenSurface == .global ? fullscreenGlobalTab : nil,
            isArtifactsActive: fullscreenSurface == .artifacts,
            isBotsActive: fullscreenSurface == .bots,
            isPullRequestsActive: fullscreenSurface == .pullRequests,
            isIssuesActive: fullscreenSurface == .issues,
            onNewConversation: startNewConversation,
            onSelectSession: { session in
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
            onOpenBots: { leaveIntegrations { openBotsPage() } },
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
            onCreateBot: {
                leaveIntegrations {
                    openBotsPage()
                    openGroupRoomID = ""
                    isCreatingBot = true
                }
            },
            onShowBots: {
                // Land on a bot's main chat rather than carrying the open session across.
                let visible = botMode.bots.filter { !$0.isHidden }
                let lastID = UserDefaults.standard.string(forKey: BotChatsOrdering.lastBotKey)
                let bot = visible.first { $0.id == lastID } ?? visible.first(where: \.isDefault) ?? visible.first
                leaveIntegrations { openBotsPage(with: bot) }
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
    func openSessionInWorkspace(_ session: HermesSession, profileID: String? = nil) -> DockModel {
        let profile = profileID ?? session.profileID ?? workspaceModel.profileScopeID
        if sessionPanes.focusOpenSession(session.id, profileID: profile) {
            return sessionPanes.focusedProjection ?? workspaceModel
        }
        sessionPanes.focusWorkspaceConversation()
        workspaceModel.resumeSession(session, profileID: profileID)
        return workspaceModel
    }

    private func openOfficeTimeline(_ session: HermesSession) {
        if ConversationWindowStore.shared.focus(sessionID: session.id) { return }
        sessionNavNavigation.openSession(session.id)
        fullscreenSurface = .conversation
        let conversation = openSessionInWorkspace(session)
        showSessionRailInspector(.timeline, conversation: conversation)
    }

    var currentNavigationDestination: NavigationDestination {
        NavigationDestination(
            surface: fullscreenSurface,
            tab: fullscreenSurface == .global ? fullscreenGlobalTab : nil,
            sessionID: fullscreenSurface == .conversation ? model.navigationSessionID : nil,
            gitHubSection: isGitHubSurface ? sessionNavNavigation.selectedGitHubSection : nil,
            gitHubItemID: isGitHubSurface ? selectedGitHubItemID : nil)
    }

    private var isGitHubSurface: Bool { fullscreenSurface == .pullRequests || fullscreenSurface == .issues }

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

    func goBack() { if let destination = navHistory.back() { navigate(to: destination) } }
    func goForward() { if let destination = navHistory.forward() { navigate(to: destination) } }

    /// Reopens a visited destination through the same owners the sidebar uses.
    func navigate(to destination: NavigationDestination) {
        leaveIntegrations {
            switch destination.surface {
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
    func startNewConversation() {
        leaveIntegrations {
            pendingIssueChatInsets = false
            issueChatInsetSessionID = nil
            sessionNavNavigation.beginNewConversation()
            fullscreenSurface = .conversation
            inspectorScope = .session
            sessionPanes.focusWorkspaceConversation()
            workspaceModel.newChat()
            workspaceModel.requestComposerFocus()
        }
    }

    func runDockActionWithoutSidebar(_ action: DockAction) {
        switch action {
        case .tab(let tab):
            presentDeferredSidebarAction(action, on: tab)
        case .captureWindow:
            model.captureDesktopWindow()
            model.requestComposerFocus()
        case .newChat:
            startNewConversation()
        case .focusComposer:
            model.requestComposerFocus()
        case .stop:
            model.stop()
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
                // Do not restore the old session's model pin after relaunch.
                // The restart is explicitly a provider/account sync boundary.
                workspaceModel.newChat()
                agentUpdateService.restartDock()
            },
            onOpenArtifacts: {},
            onSessionOpened: { sessionID in
                sessionNavNavigation.openProjectSession(sessionID: sessionID)
                // Global surfaces (such as Projects) own discovery; after a
                // session is chosen, return the user to the shared chat
                // workspace where that session is visible.
                fullscreenSurface = .conversation
            },
            onOpenBotChat: { bot in openBotsPage(with: bot) },
            onOpenRecentBotSession: openRecentBotSession,
            onOpenOfficeTimeline: openOfficeTimeline,
            showsHeader: false,
            showsModePicker: false,
            initialMode: fullscreenGlobalTab,
            agentUpdateService: agentUpdateService,
            integrationsWorkspace: sessionNavNavigation.integrations(
                client: model.controlRPCClient, store: workspaceStore)
        )
    }

    /// What a Desktop plugin page reaches: Herm's own Hermes connection and its session navigation.
    var desktopPluginHost: DesktopPluginBridge.Host {
        DesktopPluginBridge.Host(client: workspaceModel.controlRPCClient, events: workspaceModel.eventRouter) { id in
            guard workspaceModel.sessions.contains(where: { $0.id == id }) else { return false }
            navigate(to: NavigationDestination(surface: .conversation, tab: nil, sessionID: id))
            return true
        }
    }

    var fullscreenGlobalSurface: some View {
        Group {
            if fullscreenSurface == .chatGrid {
                SessionDashboard(
                    model: workspaceModel, bots: botMode, control: controlCenter, store: workspaceStore,
                    onNewConversation: {
                        sessionNavNavigation.beginNewConversation()
                        inspectorScope = .session
                        sessionPanes.focusWorkspaceConversation()
                        workspaceModel.newChat()
                        workspaceModel.requestComposerFocus()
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
                        } else {
                            ExternalOpen.open(url)
                        }
                        return .handled
                    })
            } else if fullscreenSurface == .artifacts {
                ArtifactsInspectorView(model: workspaceModel, presentation: .page) { session in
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
        BotChatsPage(
            bots: botMode,
            groups: botMode.groupChats,
            activeBotID: model.activeBotProfileID,
            style: DockThemePalette(theme: dockThemeStore.selectedThemeID),
            usesWindowChrome: usesWindowChrome,
            openRoomID: $openGroupRoomID,
            isCreatingBot: $isCreatingBot,
            isCollapsed: chatListCollapsed,
            onShowSessions: startNewConversation,
            // Stays on Bots: the rail keeps Bots selected while the chat changes.
            onOpen: { bot in
                sessionPanes.focusWorkspaceConversation()
                workspaceModel.resumeBotChat(bot)
            }
        )
    }

    /// Left side of the conversation toolbar: the bot on the Bots page, else the session title.
    @ViewBuilder
    func toolbarIdentity(style: DockThemePalette) -> some View {
        if fullscreenSurface == .bots, let bot = botMode.botsByID[model.activeBotProfileID ?? ""] {
            HStack(spacing: 8) {
                // Like group headers, animate the expression without moving the toolbar avatar.
                BotAvatarView(bot: bot, imageData: botMode.avatarImages[bot.id], size: 30, statusMotion: false)
                Text(bot.name)
                    .dockFont(.navigation, weight: .semibold)
                    .foregroundStyle(style.primaryText)
                    .lineLimit(1)
            }
            .dockPadding(.horizontal, 8)
        } else {
            sessionIdentity(style: style)
        }
    }

    /// The Bots page: every bot's main chat beside the open conversation.
    func openBotsPage(with bot: BotSummary? = nil) {
        sessionNavNavigation.selectBots()
        // A forced refresh publishes its spinner twice and rebuilds the page mid-switch;
        // the page polls on its own, so only an empty roster waits on a forced load.
        Task { await botMode.refreshNow(force: botMode.bots.isEmpty, probeCapability: true, minimumInterval: 5) }
        fullscreenSurface = .bots
        inspectorScope = .session
        if let bot {
            UserDefaults.standard.set(bot.id, forKey: BotChatsOrdering.lastBotKey)
            openGroupRoomID = ""
            isCreatingBot = false
            sessionPanes.focusWorkspaceConversation()
            workspaceModel.resumeBotChat(bot)
        }
    }

    func openBotChat(_ bot: BotSummary) {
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
                            onOpenOfficeTimeline: openOfficeTimeline,
                            showsHeader: false,
                            initialMode: fullscreenGlobalTab,
                            agentUpdateService: agentUpdateService,
                            integrationsWorkspace: sessionNavNavigation.integrations(
                                client: model.controlRPCClient, store: workspaceStore)
                        )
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
            if let path = activeSessionRepositoryPath, sessionPullRequestCenter.scopedRepositoryPath == path {
                PullRequestDetailView(
                    center: sessionPullRequestCenter, onOpenChat: openPullRequestChat, isInspector: true)
            } else {
                SessionSurfacePreviewPlaceholder(
                    icon: .folder, title: "No pull request selected",
                    detail: "Select a pull request in the session tab.")
            }
        case .issues:
            if let path = activeSessionRepositoryPath, sessionIssueCenter.scopedRepositoryPath == path {
                IssueDetailView(center: sessionIssueCenter, onOpenChat: openIssueChat, isInspector: true)
            } else {
                SessionSurfacePreviewPlaceholder(
                    icon: .folder, title: "No issue selected", detail: "Select an issue in the session tab.")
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
        if let workspace = model.sessionWorkspace { return workspace.repositoryPath }
        return liveSessionRepositoryPath ?? cachedSessionRepositoryPath
    }

    var liveSessionRepositoryPath: String? {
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
            canCreateProject: controlCenter.projectMutationsAvailable,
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
        identity: AnyView?, groupActions: AnyView?, showsLeadingControls: Bool = true
    ) -> some View {
        let style = DockThemePalette(theme: dockThemeStore.selectedThemeID)
        let showsLeading = hidesChatList && showsLeadingControls
        return GeometryReader { geometry in
            let showsInspector = geometry.size.width >= 440
            HStack(spacing: 4) {
                // Leading like a native toolbar title; actions sit at the trailing edge.
                if showsLeading { toolbarLeadingControls }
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
                    if sessionWorkspaceMode == .chat, model.hasNavigatorMessages {
                        // Pinned messages open from the "…" menu; the popover anchors here.
                        Color.clear.frame(width: 0, height: 0)
                            .dockPopover(isPresented: $isShowingMessagePins, arrowEdge: .bottom) {
                                MessagePinsView(model: model) { pin in
                                    let sessionID = model.sessionID
                                    Task { @MainActor in
                                        guard let id = await model.messageID(forPin: pin), model.sessionID == sessionID
                                        else { return }
                                        isShowingMessagePins = false
                                        pinnedMessageJumpID = id
                                    }
                                }
                                .task { await model.refreshMessagePins() }
                            }
                        // Search lives in the "…" menu; this keeps ⌘F working.
                        Button("") { isShowingMessageSearch.toggle() }
                            .keyboardShortcut("f", modifiers: .command)
                            .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
                    }

                    if sessionWorkspaceMode == .chat,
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

                    sessionViewMenu(includesInspector: !showsInspector, style: style)
                        .fixedSize()

                }

                if showsInspector && !inspectorHasOwnToggle {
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
    func sessionInspector(talkPanel: Bool = false) -> some View {
        let onToggle: (() -> Void)? = talkPanel ? nil : { toggleInspectorPanel() }
        let onWorkspaceSection: (SessionInspector.Section?) -> Void =
            talkPanel ? { _ in } : { showInspectorWorkspaceSection($0) }
        let workspaceSections: [SessionInspector.Section] =
            talkPanel ? [] : [.talk] + (sessionGitHubTabsAvailable ? [.pullRequests, .issues] : [])
        return SessionInspector(
            model: model,
            botMode: botMode,
            control: controlCenter,
            workflow: developerWorkflow,
            gitHub: gitHubInspector,
            onOpenPullRequestChat: openPullRequestChat,
            onOpenIssueChat: openIssueChat,
            sessionRepositoryPath: activeSessionRepositoryScope?.repositoryPath
                ?? activeSessionRepositoryPath,
            sessionProjectIsBound: activeSessionRepositoryPath != nil,
            sessionTerminalPath: model.sessionWorkspace?.cwd,
            showsHeader: false,
            onToggle: onToggle,
            headerHeight: usesWindowChrome
                ? DockWindowChrome.titleRowHeight : conversationMetrics.headerHeight,
            usesWindowChrome: usesWindowChrome,
            tabRequest: $sessionInspectorTabRequest,
            workspaceSections: workspaceSections,
            workspaceContent: inspectorWorkspaceTab,
            onWorkspaceSection: onWorkspaceSection,
            keepsTalkOpen: !talkPanel && sessionWorkspaceMode == .voice
        )
    }
}
