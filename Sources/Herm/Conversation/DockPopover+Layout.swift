import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension DockPopover {
    func observerLayerOne<V: View>(_ view: V) -> some View {
        observeWorkspaceNotifications(observeWorkspaceLifecycle(view))
    }

    private func observeWorkspaceLifecycle<V: View>(_ view: V) -> some View {
        let kanbanSession =
            hostPresentation.isVisible && controlCenter.capabilityAvailable("kanban")
            ? model.kanbanSessionID : nil
        return
            view
            .onReceive(model.objectWillChange) { _ in
                conversationPerformance.recordModelPublication()
            }
            .onChange(of: controlCenter.capabilities) { _, capabilities in
                handleCapabilitiesChange(capabilities)
            }
            .task(id: kanbanSession) {
                guard kanbanSession != nil else { return }
                // Keeps chat kanban handoff notices current while the Activity
                // panel (which polls on its own) is closed.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(15))
                    guard !Task.isCancelled, let sessionID = model.kanbanSessionID,
                        controlCenter.capabilityAvailable("kanban")
                    else { return }
                    controlCenter.refreshSessionKanban(for: sessionID, quiet: true)
                }
            }
            .onAppear {
                configureWorkspaceOnAppear()
                model.richGenerationContextProvider = richHostRouter.contextProvider()
                chatContextRouter.model = model
                ConversationWindowStore.shared.chatRouter = chatContextRouter
                chatContextRouter.workspaceModel = workspaceModel
                chatContextRouter.bots = botMode
                chatContextRouter.control = controlCenter
                chatContextRouter.onOpened = { sessionID in
                    gatewayPageSelection = nil
                    sessionNavNavigation.openPullRequestChat(sessionID: sessionID)
                    fullscreenSurface = .conversation
                    inspectorScope = .session
                    if isNarrowLayout { isNarrowControlVisible = false }
                }
                chatContextRouter.startPrimaryChat = { startNewConversation(profileID: $0, prepare: $1) }
                chatContextRouter.onGatewayOpened = { gateway, conversation in
                    showGatewayChatSurface(gateway, conversation: conversation)
                }
            }
            .onChange(of: isWorkspaceVisible) { _, visible in
                handleWorkspaceVisibilityChange(visible)
            }
            // Keep each session's tabs and connect Hermes to its profile's browser.
            .onChange(of: workspaceModel.isHermesConnected, initial: true) { _, connected in
                guard connected else { return }
                SessionBrowserStore.shared.activate(model: model, reconnect: true)
                if presentsStartup && workspaceModel.workspaceStartup.resumeAfterGatewayStart() {
                    Task { await refreshWorkspaceProfile() }
                } else {
                    Task { await botMode.refreshNow(force: true) }
                }
            }
            .onChange(of: WorkspaceIdentity.session(model)) { _, _ in
                model.richGenerationContextProvider = richHostRouter.contextProvider()
            }
            .onChange(of: model.browserSessionKey) { _, _ in
                guard model.isHermesConnected else { return }
                SessionBrowserStore.shared.activate(model: model)
            }
            .onChange(of: model.profileScopeID) { _, _ in
                guard model.isHermesConnected, model.browserSessionKey == nil else { return }
                SessionBrowserStore.shared.activate(model: model)
            }
            .onChange(of: model.activeBrowserCall != nil) { _, browsing in
                // The agent started browsing: show its Browser tab (beside the orb in Talk).
                if browsing, AgentBrowser.opensInHerm() { model.revealInspector(.browser) }
            }
    }

    private func observeWorkspaceNotifications<V: View>(_ view: V) -> some View {
        view
            .onReceive(NotificationCenter.default.publisher(for: .hermOpenInBrowser)) { notification in
                let browserTabID: UUID?
                if let url = notification.object as? URL {
                    guard !InAppBrowser.handled else { return }
                    InAppBrowser.handled = true
                    browserTabID = SessionBrowserStore.shared.present(url, model: model)
                } else {
                    SessionBrowserStore.shared.present(nil, model: model)
                    browserTabID = nil
                }
                showSessionRailInspector(.browser, browserTabID: browserTabID)
            }
            .onReceive(NotificationCenter.default.publisher(for: .hermOpenAgentPreview)) { notification in
                guard let request = notification.object as? AgentPreviewReveal else { return }
                handleAgentPreviewReveal(request)
            }
            .onReceive(NotificationCenter.default.publisher(for: .hermOpenGroupRoom)) { notification in
                guard let roomID = notification.userInfo?[GroupReplyNotifier.roomKey] as? String else { return }
                let id = notification.userInfo?[HermNotificationAction.gatewayIDKey] as? String
                let gateway = id.flatMap(gatewayWorkspaces.workspace)
                guard id == nil || id == workspaceModel.gatewaySettings.id || gateway != nil else { return }
                if let eventID = notification.userInfo?[GroupReplyNotifier.eventKey] as? String, !eventID.isEmpty {
                    (gateway?.bots ?? botMode).groupChats.requestFocus(eventID, in: roomID)
                }
                openBotsPage()
                gatewayPageSelection = gateway?.id
                openGroupRoomID = roomID
            }
            .onReceive(NotificationCenter.default.publisher(for: .hermRevealInspector)) { notification in
                guard let section = notification.object as? SessionInspector.Section,
                    let conversation = section.revealTarget(
                        for: notification, primary: model, gatewayChat: gatewayChatWorkspace?.activeConversation)
                else { return }
                if section == .browser {
                    SessionBrowserStore.shared.present(nil, model: conversation)
                }
                showSessionRailInspector(section, conversation: conversation)
            }
            .onReceive(SessionMessageTabs.shared.workspace(WorkspaceIdentity.session(model)).openRequests) { _ in
                inspectorScope = .session
                ensureInspectorPanelVisible()
            }
            .onReceive(SessionSimulatorLaunchStore.shared.$latest) { request in
                guard let request, request.session == WorkspaceIdentity.session(model) else { return }
                showSessionRailInspector(request.receipt.target == .ios ? .iosSimulator : .androidEmulator)
            }
            .onChange(of: botMode.selectedProfileID) { _, profileID in
                handleProfileScopeChange(profileID)
            }
            .onChange(of: speechInput.completedTranscript) { _, transcript in
                handleCompletedTranscript(transcript)
            }
            .onChange(of: speechInput.isRecording) { _, isRecording in
                handleRecordingChange(isRecording)
            }
    }

    private func handleAgentPreviewReveal(_ request: AgentPreviewReveal) {
        let canPresent =
            (hostPresentation.isVisible || request.allowsHiddenHost) && !isGlobalSurfaceActive && openGroupRoom == nil
            && expandedReviewRouter.layers.isEmpty
            && (sessionWorkspaceMode == .chat || sessionWorkspaceMode == .explorer)
        request.present(in: model, canPresent: canPresent) { key in
            guard let selection = SessionBrowserStore.shared.presentAgentPreview(request.url, owner: key)
            else { return nil }
            if isNarrowLayout && sessionWorkspaceMode == .explorer { selectSessionMode(.chat) }
            showSessionRailInspector(.browser, browserTabID: selection.extraID, conversation: model)
            return selection
        }
    }

    func observerLayerTwo<V: View>(_ view: V) -> some View {
        view
            .onReceive(filePreview.$attachmentDiff) { changes in
                guard changes != nil else { return }
                inspectorScope = .session
                sessionWorkspaceMode = .chat
                ensureInspectorPanelVisible()
            }
            .onChange(of: sessionWorkspaceMode) { previousMode, mode in
                handleSessionModeChange(previousMode: previousMode, mode: mode)
            }
            .onChange(of: model.status) { _, status in
                handleModelStatusChange(status)
            }
            .onChange(of: voiceOutput.isSpeaking) { _, isSpeaking in
                handleVoicePlaybackChange(isSpeaking)
            }
            .onChange(of: model.voiceState) { _, state in
                handleVoiceStateChange(state)
            }
            .onChange(of: model.voicePromptSpeech) { _, speech in
                handleVoicePromptChange(speech)
            }
            .onDisappear {
                // Leaving the session view while voice is live must still release the mic.
                if sessionWorkspaceMode == .voice { releaseVoiceCapture() }
            }
    }

    func observerLayerThree<V: View>(_ view: V) -> some View {
        view
            .onReceive(gitHubNavigationSelectionChanges) { _ in gitHubSelectionRevision &+= 1 }
            // Global pages are complete in one update. Don't lose a quick visit to the session debounce.
            .task(id: currentNavigationDestination) {
                if fullscreenSurface != .global { try? await Task.sleep(for: .milliseconds(150)) }
                guard !Task.isCancelled else { return }
                navHistory.record(currentNavigationDestination)
            }
            .onChange(of: model.sessionID) { oldValue, newValue in
                filePreview.attachmentDiff = nil
                handleSessionIDChange(oldValue: oldValue, newValue: newValue)
            }
            // Sessions and Bots each keep their own split layout; other surfaces leave it alone.
            .onChange(of: fullscreenSurface) { _, surface in
                if surface == .bots || surface == .conversation { sessionPanes.showLayout(bots: surface == .bots) }
            }
            .onChange(of: workspaceModel.navigationSessionID) { _, id in sessionPanes.syncPrimary(id) }
            .onChange(of: model.sessionID) { _, _ in
                isShowingMessagePins = false
                pinnedMessageJumpID = nil
                handleSessionMetadataChange()
            }
            .modifier(MessagePinFeedbackPresentation(model: model, isPresented: $isShowingMessagePins))
            .onChange(of: model.currentSessionTitle) { _, _ in handleWorkspaceChange() }
            .onReceive(controlCenter.workspaceSessionMetadataChanges(for: model.sessionID)) { _ in
                handleProjectMembershipChange()
            }
            .onChange(of: activeSessionRepositoryIdentity) { _, _ in
                clearSessionSurfaceSelections()
            }
            .onChange(of: sessionGitHubTabsAvailable) { _, available in
                if !available, sessionWorkspaceMode == .pullRequests || sessionWorkspaceMode == .issues {
                    selectSessionMode(.chat)
                }
            }
    }

    func observerLayerFour<V: View>(_ view: V) -> some View {
        view
            .onChange(of: model.messages.last?.id) { _, latestMessageID in
                if latestMessageID != nil { synchronizeWorkspace() }
            }
            .onChange(of: botMode.bots.first(where: \.isDefault)?.name, initial: true) { _, name in
                workspaceModel.defaultBotName = name
            }
    }

    private var showsStartupScreen: Bool {
        presentsStartup && workspaceModel.workspaceStartup.phase != .finished
            && (fullscreenSurface == .conversation || fullscreenSurface == .chatGrid)
    }

    var rootPopoverContent: some View {
        ZStack {
            if showsStartupScreen {
                // Fades away over the workspace that mounts beneath it.
                DockStartupScreen(
                    usesWindowChrome: usesWindowChrome,
                    message: workspaceModel.workspaceStartup.message(connected: workspaceModel.isHermesConnected)
                )
                .task { await workspaceModel.workspaceStartup.finishAfterTimeout() }
                .transition(.opacity)
                .zIndex(1)
            } else if isVoiceImmersive && sessionWorkspaceMode == .voice {
                // AppKit split panes draw above SwiftUI overlays. Replace the
                // shell and fade only the voice stage's entrance.
                immersiveVoiceStage.padding(.top, titlebarInset)
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
            } else {
                layoutContent.transition(.identity)
            }
        }
        .background {
            GeometryReader { geometry in
                // Chrome can follow the native frame without switching pane topology mid-drag.
                let settledWidth: CGFloat? = hostPresentation.isResizing ? nil : geometry.size.width
                Color.clear.onChange(of: settledWidth, initial: true) { _, width in
                    guard let width else { return }
                    if workspaceGeometry.updateWidth(width, hidesChatList: { hidesChatList }) {
                        workspaceLayoutRevision &+= 1
                    }
                }
            }
        }
        .animation(.dockEase(duration: 0.2), value: isVoiceImmersive)
        .animation(DockMotion.animation(reduceMotion: reduceMotion), value: showsStartupScreen)
        .frame(
            width: isFullscreen ? nil : min(popupWidth, panelPresentation.compactWidth),
            height: isFullscreen ? nil : panelPresentation.compactHeight
        )
        .padding(
            panelPresentation.isEdgeAttached && !usesWindowChrome && !isFullscreen
                ? panelPresentation.edgeInsets
                : EdgeInsets()
        )
        .background {
            // Continue the sidebar surface through the corner clearance instead of exposing a decorative frame.
            if panelPresentation.isEdgeAttached, !usesWindowChrome, !isFullscreen {
                Color.dockSidebar
            }
            // The camera-housing band is always black, whatever skin the window wears.
            if panelPresentation.isEdgeAttached, panelPresentation.edgeSide == .top,
                !usesWindowChrome, !isFullscreen
            {
                Color.black.frame(height: panelPresentation.edgeInsets.top).frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .overlay(alignment: .top) {
            if let status = panelPresentation.islandStatus, panelPresentation.edgeSide == .top,
                panelPresentation.isEdgeAttached, !usesWindowChrome, !isFullscreen
            {
                EdgeIslandStatusStrip(
                    state: status, control: controlCenter,
                    height: panelPresentation.edgeInsets.top,
                    openTask: panelPresentation.openIslandTask,
                    openQuota: { panelPresentation.quotaRequest &+= 1 }
                )
                .dockPadding(.horizontal, EdgeDockLayout.islandSideInset + 12)
                .disabled(showsStartupScreen)
                .environment(\.colorScheme, .dark)
            }
        }
        .onChange(of: panelPresentation.availableWidth) { _, _ in synchronizePanelLayout() }
        .onChange(of: panelPresentation.deepLinkRequest, initial: true) { _, request in
            guard let request else { return }
            panelPresentation.deepLinkRequest = nil
            handleDeepLink(request)
        }
        .onChange(of: fullscreenSurface) { _, surface in
            if surface != .chatGrid { panelPresentation.deepLinkAttentionVisit = nil }
        }
        .onChange(of: isGlobalSurfaceActive) { _, _ in synchronizePanelLayout() }
        .onChange(of: panelPresentation.isFullscreen, initial: true) { _, fullscreen in
            applyFullscreen(fullscreen)
        }
        .onChange(of: panelPresentation.kanbanRequest, initial: true) { _, request in
            guard request > 0 else { return }
            panelPresentation.kanbanRequest = 0
            leaveIntegrations {
                sessionNavNavigation.selectGlobal(.kanban)
                fullscreenGlobalTab = .kanban
                fullscreenSurface = .global
                inspectorScope = .global
                ensureInspectorPanelVisible()
            }
        }
        .onChange(of: panelPresentation.gatewayPageRequest, initial: true) { _, request in
            guard let request else { return }
            panelPresentation.gatewayPageRequest = nil
            guard gatewayWorkspaces.workspace(request.gatewayID) != nil else { return }
            gatewayPageSelection = request.gatewayID
            if request.tab == .kanban { groupedGatewayID = request.gatewayID }
            openWorkspaceGlobal(request.tab)
        }
        .onChange(of: panelPresentation.quotaRequest, initial: true) { _, request in
            guard request > 0 else { return }
            panelPresentation.quotaRequest = 0
            openWorkspaceGlobal(.quota)
        }
        .onChange(of: panelPresentation.needsYouVisit, initial: true) { _, visit in
            guard visit != nil else { return }
            taskGatewayID = nil
            taskGatewayInitialScope = .inbox
            sessionNavNavigation.selectGlobal(.tasks)
            fullscreenGlobalTab = .tasks
            fullscreenSurface = .global
            inspectorScope = .global
            ensureInspectorPanelVisible()
        }
        .onChange(of: fullscreenGlobalTab) { _, tab in
            if tab != .tasks { panelPresentation.needsYouVisit = nil }
        }
        .onChange(of: panelPresentation.settingsRequest, initial: true) { _, request in
            guard request > 0 else { return }
            panelPresentation.settingsRequest = 0
            openWorkspaceGlobal(.core)
        }
        .background {
            DockWindowBackground(
                shape: AnyShape(
                    DockPanelSurfaceShape(
                        isEdgeAttached: !usesWindowChrome && panelPresentation.isEdgeAttached,
                        cornerRadius: usesWindowChrome ? 0 : DockLayout.windowRadius,
                        edgeSide: panelPresentation.edgeSide
                    )))
        }
        .clipShape(
            DockPanelSurfaceShape(
                isEdgeAttached: !usesWindowChrome && panelPresentation.isEdgeAttached,
                cornerRadius: usesWindowChrome ? 0 : DockLayout.windowRadius,
                edgeSide: panelPresentation.edgeSide
            )
        )
        .overlay {
            DockPanelSurfaceShape(
                isEdgeAttached: !usesWindowChrome && panelPresentation.isEdgeAttached,
                cornerRadius: usesWindowChrome ? 0 : DockLayout.windowRadius,
                edgeSide: panelPresentation.edgeSide
            )
            .stroke(
                DockThemeStyle.current.emphasizesOutlines ? Color.dockBorderStrong : Color.dockBorder,
                lineWidth: panelPresentation.isEdgeAttached && !usesWindowChrome
                    ? 1 : (DockThemeStyle.current.material == .glass ? 0 : DockLayout.hairline)
            )
            .allowsHitTesting(false)
        }
        .modifier(
            EdgeSurfaceReveal(
                isActive: panelPresentation.isEdgeAttached && !usesWindowChrome && !isFullscreen,
                side: panelPresentation.edgeSide, revealed: panelPresentation.isRevealed,
                collapsed: panelPresentation.collapsedSize, collapsedOffsetY: panelPresentation.collapsedOffsetY)
        )
        .ignoresSafeArea(edges: usesWindowChrome ? .top : [])
        .dockThemedRoot()
        .environment(\.dockNavigationHistory, navigationHistoryControls)
        .modifier(
            ExpandedReviewHost(
                model: model, router: expandedReviewRouter,
                titleRow: usesWindowChrome
                    ? DockTitleRow(
                        height: DockWindowChrome.titleRowHeight,
                        leadingClearance: DockWindowChrome.fullWidthTrafficLightClearance) : nil)
        )
        .overlay(alignment: .topLeading) {
            if usesWindowChrome, HermBuildInfo.current.badge() != nil {
                DockWindowBuildBadge(coversNavigationRail: !expandedReviewRouter.layers.isEmpty)
            }
        }
        .dockSheet(item: $selectedChatImage) { preview in
            ChatImagePreviewModal(image: preview.image)
        }
        .dockSheet(
            item: Binding(
                get: { controlCenter.integrationDestination },
                set: { controlCenter.integrationDestination = $0 })
        ) { destination in
            WorkflowIntegrationView(destination: destination, client: model.controlRPCClient)
        }
        .modifier(
            WorkflowWorkspaceNavigation(
                repositoryRequest: controlCenter.requestedRepositoryReview,
                isRestoringSession: model.isRestoringSession,
                automationJobID: controlCenter.requestedAutomationJobID,
                automationError: controlCenter.automationNavigationError,
                openRepository: openRequestedRepositoryReview, openAutomation: openRequestedAutomation,
                clearAutomationError: { controlCenter.automationNavigationError = nil })
        )
        .dockConfirmation(
            "Delete Session?",
            isPresented: Binding<Bool>(
                get: { sessionPendingDeletion != nil },
                set: { (presented: Bool) in if !presented { sessionPendingDeletion = nil } }
            ),
            presenting: sessionPendingDeletion
        ) { session in
            Button("Delete \(session.displayTitle)", role: .destructive) {
                sessionPendingDeletion = nil
                Task { @MainActor in
                    if await workspaceModel.deleteSession(session) {
                        // Its detached window would otherwise keep projecting a deleted session.
                        ConversationWindowStore.shared.close(sessionID: session.id)
                        sessionPanes.closeSession(session.id)
                        controlCenter.refreshProjectNavigation()
                    }
                }
            }
            Button("Cancel", role: .cancel) { sessionPendingDeletion = nil }
        } message: { _ in
            Text("The saved conversation and transcript will be deleted permanently. Its local terminals will close.")
        }
        .task {
            loadInitialModelConfiguration()
        }
    }

    /// Keep the same pane identities across narrow, desktop, and fullscreen layouts.
    var layoutContent: some View {
        desktopWorkspaceShell
    }

    /// Pages put their DockPageHeader in the title row; group chats keep the plain inset.
    @ViewBuilder
    var globalSurfaceInTitleRow: some View {
        if usesWindowChrome, !showsChatsPanel {
            fullscreenGlobalSurface.environment(
                \.dockTitleRow,
                DockTitleRow(
                    height: DockWindowChrome.titleRowHeight,
                    leadingClearance: DockWindowChrome.trafficLightClearance
                ))
        } else {
            fullscreenGlobalSurface.underTitlebar(titlebarInset)
        }
    }

    /// Keep the navigation list mounted across desktop destinations. Only the
    /// trailing workspace changes, so switching pages retains the list state.
    /// Applies to both the fullscreen and the windowed/minimized popover
    /// presentations, since both route through this shell.
    var desktopWorkspaceShell: some View {
        DockWorkspaceShell(
            toolbarHeight: titlebarInset, rail: { sessionNavRail.background(WorkspaceRegion(kind: .rail)) },
            content: {
                VStack(spacing: 0) {
                    DockWorkspaceSplit(
                        leading: desktopLeadingPanel.equatable().background(
                            WorkspaceRegion(kind: .list, visible: !isNarrowLayout && showsChatsPanel && !hidesChatList)),
                        trailing: desktopTrailingWorkspace.background(
                            WorkspaceRegion(
                                kind: .content,
                                visible: !isInspectorVisibleForDesktopWorkspace
                                    || (!isNarrowLayout && !isInspectorMaximizedForLayout))),
                        leadingFraction: DesktopWorkspaceFractions.queue,
                        minimumLeadingWidth: 300,
                        minimumTrailingWidth: desktopTrailingMinimumWidth,
                        liveMinimumTrailingWidth: adaptiveConversationMinimum.map { minimum in
                            { minimum() + DockLayout.paneDivider + 360 }
                        },
                        leadingResizePace: .sidebar,
                        isLeadingCollapsed: isNarrowLayout || !showsChatsPanel || hidesChatList
                    )
                    workspaceStatusFooter
                }
            })
    }

    /// Sessions in Chats; every bot and group room on the Bots page.
    var desktopLeadingPanel: DesktopNavigationPane {
        DesktopNavigationPane(
            content: sessionNavQueue,
            history: navigationHistoryControls,
            visible: hostPresentation.isVisible && showsChatsPanel && !isNarrowLayout && !hidesChatList)
    }

    var openGroupRoom: GroupRoom? { scopedBotMode.groupChats.rooms.first { $0.id == openGroupRoomID } }

    private var isRemoteBotAuxiliary: Bool {
        fullscreenSurface == .bots && selectedGatewayWorkspace != nil && (isCreatingBot || openGroupRoom != nil)
    }

    var hidesChatList: Bool {
        guard showsChatsPanel, !isNarrowLayout else { return false }
        return isChatListCollapsed
            || DesktopWorkspaceFractions.listCannotFit(width: workspaceLayoutWidth, isFullscreen: isFullscreen)
            || (isInspectorVisibleForDesktopWorkspace
                && DesktopWorkspaceFractions.shouldCollapseQueue(
                    width: workspaceLayoutWidth, isFullscreen: isFullscreen))
    }

    var chatListCollapsed: Binding<Bool> {
        Binding(
            get: { hidesChatList },
            set: { collapsed in
                isChatListCollapsed = collapsed
                if !collapsed, isInspectorVisibleForDesktopWorkspace,
                    DesktopWorkspaceFractions.shouldCollapseQueue(
                        width: workspaceLayoutWidth, isFullscreen: isFullscreen)
                {
                    toggleInspectorPanel()
                }
            })
    }

    /// The leading list is available in both Chats and Bots.
    var showsChatsPanel: Bool {
        switch fullscreenSurface {
        case .conversation, .bots, .gatewayChat: true
        default: false
        }
    }

    func revealNavigatorPreview(_ id: UUID) {
        guard let conversation = commandPanes.commandConversation else { return }
        let key = WorkspaceIdentity.session(conversation)
        let tabs = SessionMessageTabs.shared
        guard tabs.workspace(key).tabs.contains(where: { $0.id == id && $0.content.navigatorTitle != nil }) else {
            return
        }
        inspectorScope = .session
        tabs.select(id, in: key)
        ensureInspectorPanelVisible()
    }

    private func navigator(close: @escaping () -> Void) -> AnyView {
        AnyView(
            WorkspaceNavigator(
                panes: commandPanes, primary: workspaceModel, gateways: gatewayWorkspaces, projects: workspaceStore,
                canSplit: !isNarrowLayout, hideInspector: { if inspectorPanelIsVisible { toggleInspectorPanel() } },
                revealTool: { showSessionRailInspector($0, conversation: commandPanes.commandConversation) },
                reveal: revealNavigatorPreview, close: close))
    }

    var sessionNavRail: some View {
        let isBotsActive = fullscreenSurface == .bots
        let canShowOverview =
            gatewayChatWorkspace != nil
            || (fullscreenSurface == .conversation && sessionWorkspaceMode == .chat)
        let overview: ((@escaping () -> Void) -> AnyView)?
        if canShowOverview {
            overview = { close in navigator(close: close) }
        } else {
            overview = nil
        }
        let rail = SessionNavRail(
            model: workspaceModel,
            controlCenter: controlCenter,
            pullRequestCenter: pullRequestCenter,
            workspaceStore: workspaceStore,
            agentUpdateService: agentUpdateService,
            navigationState: sessionNavNavigation,
            dockThemeStore: dockThemeStore,
            isChatsActive: isBotsActive || showsChatsPanel || fullscreenSurface == .chatGrid,
            isBotsActive: isBotsActive,
            isGitHubActive: fullscreenSurface == .pullRequests || fullscreenSurface == .issues,
            onOpenChats: {
                leaveIntegrations {
                    sessionNavNavigation.clearSelection()
                    if sessionWorkspaceMode == .voice { selectSessionMode(.chat) }
                    fullscreenSurface = prefersChatGrid ? .chatGrid : .conversation
                    inspectorScope = .session
                    // Narrow layout shows the inspector instead of the chat; Chats brings the chat back.
                    if isNarrowLayout { isNarrowControlVisible = false }
                }
            },
            onOpenBots: openBotsFromRail,
            onOpenGlobal: openWorkspaceGlobal,
            onOpenArtifacts: {
                leaveIntegrations {
                    sessionNavNavigation.selectArtifacts()
                    fullscreenSurface = .artifacts
                }
            },
            onOpenGitHub: { section in leaveIntegrations { selectGitHubSection(section) } },
            onOpenPlugin: { id in
                leaveIntegrations {
                    sessionNavNavigation.selectPlugin(id)
                    fullscreenSurface = .plugin(id)
                }
            },
            isFullscreen: isFullscreen,
            isHermesConnected: workspaceModel.isHermesConnected,
            hermesConnectionIssue: workspaceModel.hermesConnectionIssue,
            openConnectedSession: { gateway, session in openKanbanChat(session, gateway: gateway) },
            // A failure lands in `hermesConnectionIssue` through the gateway.
            onReconnect: {
                workspaceModel.prepareForManualReconnect()
                try await workspaceModel.controlRPCClient.connect()
            },
            isDockedWindow: usesWindowChrome,
            onFullscreenToggle: toggleFullscreen,
            onOpenWindow: onOpenWindow,
            overview: overview
        )
        return rail.underTitlebar(titlebarInset, separator: false)
            .task(id: isWorkspaceVisible && hostPresentation.isVisible) {
                guard isWorkspaceVisible, hostPresentation.isVisible else { return }
                // Keep Chats status current even when its session list is unmounted.
                while !Task.isCancelled {
                    let interval = workspaceModel.syncPolicy.inventoryInterval
                    try? await Task.sleep(for: .seconds(interval), tolerance: .seconds(1))
                    guard !Task.isCancelled else { return }
                    // Activity events already re-read the index; skip a redundant read.
                    guard workspaceModel.isHermesConnected, !workspaceModel.sessionIndexReadRecently(within: interval)
                    else {
                        continue
                    }
                    await workspaceModel.loadSessions(quiet: true)?.value
                }
            }
            // The title strip above the rail is part of the sidebar, not the window canvas.
            .background(DockThemePalette(theme: dockThemeStore.selectedThemeID).sidebarBackground)
    }

    /// The outer split must leave room for the conversation's minimum plus
    /// the inspector's, or the inner split squeezes the conversation.
    var desktopTrailingMinimumWidth: CGFloat {
        guard !isGlobalSurfaceActive, gatewayChatWorkspace != nil || sessionWorkspaceMode != .explorer else {
            return 360
        }
        let conversation = DesktopWorkspaceFractions.minimumConversationWidth(isFullscreen: isFullscreen)
        return isInspectorVisibleForDesktopWorkspace ? conversation + DockLayout.paneDivider + 360 : conversation
    }

    // Read the live minimum in each split, not while constructing the workspace root.
    var adaptiveConversationMinimum: (@MainActor () -> CGFloat)? {
        guard isFullscreen, hidesChatList, isInspectorVisibleForDesktopWorkspace,
            !isGlobalSurfaceActive, gatewayChatWorkspace != nil || sessionWorkspaceMode != .explorer
        else { return nil }
        let geometry = workspaceGeometry
        return { geometry.expandedConversationMinimum }
    }

    var desktopTrailingWorkspace: AnyView {
        if isGlobalSurfaceActive { return AnyView(globalSurfaceInTitleRow) }

        let gateway = isRemoteBotAuxiliary ? nil : gatewayChatWorkspace
        let isVisible = isInspectorVisibleForDesktopWorkspace
        let usesExplorerLayout = gateway == nil && sessionWorkspaceMode == .explorer
        // A split chat shows the inspector beside its active column.
        let canSplit =
            !isNarrowLayout
            && (gateway != nil
                || (sessionWorkspaceMode.isColumnMode && !(sessionWorkspaceMode == .voice && isVoiceImmersive)
                    && !(fullscreenSurface == .bots && openGroupRoom != nil)))
        return AnyView(
            SessionPaneSplitReader(store: gateway?.panes ?? sessionPanes) { isSplit in
                let panes = gateway?.panes ?? sessionPanes
                let besideColumn = isSplit && canSplit
                let inspector = AnyView(
                    DockObservedPane(model: panes) { selectedPanes in
                        workspaceInspector(for: gateway, panes: selectedPanes, isVisible: isVisible)
                            .modifier(SessionPaneInspectorDrop(store: selectedPanes))
                    })
                let columnInspector = besideColumn && isVisible ? inspector : nil
                DockWorkspaceSplit(
                    leading: AnyView(conversationColumn(gateway: gateway, inspector: columnInspector)),
                    trailing: besideColumn ? AnyView(EmptyView()) : inspector,
                    leadingFraction: DesktopWorkspaceFractions.conversationOfRemainder,
                    minimumLeadingWidth: usesExplorerLayout
                        ? ExplorerWorkspaceMetrics.minimumNavigatorWidth
                        : DesktopWorkspaceFractions.minimumConversationWidth(isFullscreen: isFullscreen),
                    maximumLeadingWidth: usesExplorerLayout ? ExplorerWorkspaceMetrics.maximumNavigatorWidth : nil,
                    minimumTrailingWidth: usesExplorerLayout ? ExplorerWorkspaceMetrics.minimumEditorWidth : 360,
                    liveMinimumLeadingWidth: adaptiveConversationMinimum,
                    leadingWidth: usesExplorerLayout ? $explorerNavigatorWidth : nil,
                    isLeadingCollapsed: (isNarrowLayout && isVisible)
                        || (isInspectorMaximizedForLayout && !besideColumn),
                    isTrailingCollapsed: !isVisible || besideColumn,
                    onCollapseLeading: !usesExplorerLayout && isVisible && !besideColumn && !isNarrowLayout
                        ? { isInspectorMaximized = true } : nil
                )
                .overlay(alignment: .bottomTrailing) {
                    if isInspectorMaximizedForLayout && !besideColumn {
                        DockObservedPane(model: panes) { selectedPanes in
                            let chat =
                                selectedPanes.focusedProjection ?? selectedPanes.runtime ?? gateway?.model
                                ?? workspaceModel
                            FloatingConversationChat(
                                model: chat,
                                controlCenter: gateway?.control ?? controlCenter, botMode: gateway?.bots ?? botMode,
                                onRestore: toggleInspectorMaximized
                            )
                            // The transcript's source belongs to one conversation.
                            .id(ObjectIdentifier(chat))
                        }
                        .dockPadding(16)
                        .transition(.opacity)
                    }
                }
            }
            .id(gateway?.id)
        )
    }

    private func workspaceInspector(
        for gateway: SecondaryGatewayWorkspace?, panes: SessionPaneStore, isVisible: Bool
    ) -> AnyView {
        let conversation = panes.focusedProjection ?? panes.runtime ?? gateway?.model ?? workspaceModel
        let isProjected =
            panes.activePanel.map {
                $0.selected?.groupRoomID != nil || panes.workspaceConversation(for: $0) == nil
            } ?? false
        // A loading or disabled foreign tab never borrows the host's inspector.
        if isProjected, panes.focusedProjection == nil { return AnyView(EmptyView()) }
        if gateway == nil, conversation.secondaryGatewaySettings == nil {
            return AnyView(
                contextPanel
                    .environment(\.dockHostVisible, hostPresentation.isVisible && isVisible)
                    .environment(\.localPreviewDiscoveryVisible, isVisible && expandedReviewRouter.layers.isEmpty))
        }
        guard isVisible else { return AnyView(EmptyView()) }
        let owner = conversation.secondaryGatewaySettings.flatMap { gatewayWorkspaces.workspace($0.id) }
        guard conversation.secondaryGatewaySettings == nil || owner != nil else { return AnyView(EmptyView()) }
        if let owner, owner.reachability != .connected {
            // The narrow layout shows either chat or inspector.
            return isNarrowLayout ? AnyView(GatewayChatUnavailable(workspace: owner)) : AnyView(EmptyView())
        }
        return AnyView(
            sessionInspector(conversation: conversation, gateway: owner, panes: panes, usesWorkspaceFeatures: false)
                .id(ObjectIdentifier(conversation))
                .environment(\.dockHostVisible, hostPresentation.isVisible && isVisible)
                .environment(\.localPreviewDiscoveryVisible, false)
                .environment(\.chatContextRouter, scopedChatRouter(for: conversation))
                .environment(\.richHostActionRouter, nil)
                .environment(\.botActivityPresentation, (owner?.bots ?? botMode).activityPresentation))
    }

    private func scopedChatRouter(for conversation: DockModel) -> ChatContextRouter {
        if let id = conversation.secondaryGatewaySettings?.id, let gateway = gatewayWorkspaces.workspace(id) {
            return chatContextRouter.scope(to: gateway, model: conversation)
        }
        return chatContextRouter.scopeToPrimary(model: conversation)
    }

    var isGlobalSurfaceActive: Bool {
        switch fullscreenSurface {
        case .global, .artifacts, .plugin, .pullRequests, .issues, .chatGrid: true
        case .conversation, .bots, .gatewayChat: false
        }
    }

    var isInspectorVisibleForDesktopWorkspace: Bool {
        !isRemoteBotAuxiliary && inspectorPanelIsVisible
    }

    var isWorkspaceVisible: Bool {
        // Inspector visibility is user-owned presentation state. Letting a
        // subagent event force it open replaces the split-view host and
        // reflows every transcript row during an active response, which can
        // invalidate the conversation's scroll extent.
        isWorkspaceManuallyExpanded
    }

    var isWorkspaceVisibleForLayout: Bool {
        if gatewayChatWorkspace == nil, sessionWorkspaceMode == .explorer, isNarrowLayout {
            return isNarrowControlVisible && explorerSelection != nil
        }
        return isNarrowLayout ? isNarrowControlVisible : isWorkspaceVisible
    }

    /// Both fullscreen and the desktop dock use the queue → workspace →
    /// inspector shell. Keep the inspector chrome identical in those two
    /// presentations; only the genuinely narrow two-pane dock needs its own
    /// visible inspector scope picker.
    var usesSessionNavLayout: Bool {
        isFullscreen || (!isNarrowLayout && isWorkspaceVisibleForLayout)
    }

    var popupWidth: CGFloat {
        // Collapsing the inspector widens the conversation instead of shrinking the window.
        if !isNarrowLayout { return 1_200 }
        return 500
    }

    /// The status-bar item can live on a different display from `NSScreen.main`.
    /// Ask the native panel for the width it can actually occupy before choosing
    /// the desktop layout, then render only a layout that fits that screen.
    func synchronizePanelLayout() {
        let shouldUseNarrowLayout = availableWorkspaceWidth() < desktopRequiredWidth
        if isNarrowLayout != shouldUseNarrowLayout {
            isNarrowLayout = shouldUseNarrowLayout
            if shouldUseNarrowLayout { isNarrowControlVisible = false }
        }
        // Resize once, after the final presentation decision is known.
        _ = onWorkspaceWidthChange(popupWidth)
    }

    var conversationMetrics: ConversationWorkspaceMetrics {
        .resolve(
            isFullscreen: isFullscreen,
            usesContextChatInsets: (pendingIssueChatInsets && model.sessionID == nil)
                || (issueChatInsetSessionID != nil && issueChatInsetSessionID == model.sessionID))
    }

    private func conversationColumn(gateway: SecondaryGatewayWorkspace?, inspector: AnyView?) -> some View {
        VStack(spacing: 0) {
            if isShowingAgentGrid {
                let page = botsListPanel
                conversationToolbar(
                    identity: AnyView(
                        Text("All agents")
                            .dockFont(.navigation, weight: .semibold)
                            .dockPadding(.horizontal, 8)),
                    groupActions: AnyView(
                        DockIconButton(
                            icon: .x, label: "Close all agents", hasBackground: false, size: 28,
                            style: DockThemePalette(theme: dockThemeStore.selectedThemeID)
                        ) { isShowingAgentGrid = false }))
                AgentGridPage(
                    sources: [page.activeGateway].compactMap { $0 } + page.peerGateways,
                    style: DockThemePalette(theme: dockThemeStore.selectedThemeID), onOpen: openFromAgentGrid
                )
                // ponytail: only the primary chat's selection closes the grid; a gateway chat picked
                // from the sidebar needs the close button.
                .onReceive(model.$sessionID.dropFirst().removeDuplicates()) { _ in isShowingAgentGrid = false }
            } else if gateway == nil, fullscreenSurface == .bots, isCreatingBot {
                conversationToolbar(
                    identity: AnyView(
                        Text("New Agent")
                            .dockFont(.navigation, weight: .semibold)
                            .dockPadding(.horizontal, 8)),
                    groupActions: nil)
                BotCreationPage(model: scopedBotMode) { bot in
                    openBotsPage(with: bot)
                } onCancel: {
                    isCreatingBot = false
                }
            } else if gateway == nil, fullscreenSurface == .bots, let room = openGroupRoom {
                let remote = selectedGatewayWorkspace
                GroupChatView(
                    store: scopedBotMode.groupChats, botMode: scopedBotMode, roomID: room.id,
                    metrics: conversationMetrics,
                    quotaControl: remote?.control ?? controlCenter,
                    gatewayModel: remote?.model ?? workspaceModel,
                    toolbar: { identity, actions in
                        AnyView(conversationToolbar(identity: identity, groupActions: actions))
                    },
                    onDisbanded: { openGroupRoomID = "" },
                    onOpenBot: { openBotsPage(with: $0) },
                    onPopOut: remote == nil
                        ? {
                            ConversationWindowStore.shared.open(SessionPaneDrag(room: room).destination)
                        } : nil
                )
                .id(room.id)
                .sessionPaneRoomDrop(
                    store: scopedBotPanes, room: room, allowsSplit: !isNarrowLayout,
                    headerHeight: usesWindowChrome ? DockWindowChrome.titleRowHeight : conversationMetrics.headerHeight,
                    isEnabled: remote == nil
                ) {
                    selectSessionMode(.chat)
                    openGroupRoomID = ""
                }
            } else {
                // Chat, Talk, PRs and Issues render per column; explorer and source control
                // (and immersive Talk) still take the whole workspace.
                if gateway != nil
                    || (sessionWorkspaceMode.isColumnMode && !(sessionWorkspaceMode == .voice && isVoiceImmersive))
                {
                    workspaceChatColumns(gateway: gateway, inspector: inspector)
                } else {
                    if sessionWorkspaceMode != .voice { header }
                    switch sessionWorkspaceMode {
                    case .chat, .pullRequests, .issues:
                        EmptyView()
                    case .voice:
                        // Full voice mode renders the stage over the whole shell.
                        Color.clear
                    case .explorer:
                        SessionExplorerSurface(
                            scope: activeSessionRepositoryScope,
                            isCompact: isNarrowLayout,
                            onRefresh: { await refreshSessionWorkflow() },
                            onOpenFile: { scope, document in
                                guard scope == activeSessionRepositoryScope else { return }
                                explorerSelection = ScopedRepositoryDocument(scope: scope, document: document)
                                if isNarrowLayout { isNarrowControlVisible = true }
                            }
                        )
                    case .sourceControl:
                        SessionSourceControlSurface(
                            model: model,
                            sessionIdentity: WorkspaceIdentity.session(model),
                            workflow: developerWorkflow,
                            scope: activeSessionRepositoryScope,
                            onRefresh: { await refreshSessionWorkflow() },
                            onSelectFile: selectChangeFile,
                            selectedFilePath: selectedChange?.scope == activeSessionRepositoryScope
                                ? selectedChange?.file.path : nil
                        )
                        .task(id: activeSessionRepositoryScope?.repositoryPath) {
                            guard let path = activeSessionRepositoryScope?.repositoryPath else { return }
                            await developerWorkflow.setActiveRepository(
                                path: path, preferences: repositoryPreferences, control: controlCenter)
                        }
                    }
                }
            }
        }
    }

    /// Both launch and additional gateways mount the same columns, tab strip and header.
    private func workspaceChatColumns(gateway: SecondaryGatewayWorkspace?, inspector: AnyView?) -> some View {
        let panes = gateway?.panes ?? sessionPanes
        return SessionPaneRow(
            store: panes, control: controlCenter, bots: botMode, isEnabled: !isNarrowLayout,
            headerHeight: usesWindowChrome ? DockWindowChrome.titleRowHeight : conversationMetrics.headerHeight,
            usesWindowChrome: usesWindowChrome,
            leadingControls: hidesChatList
                ? AnyView(
                    HStack(spacing: 4) { toolbarLeadingControls }
                        .environment(\.dockNavigationHistory, navigationHistoryControls)) : nil,
            inspector: inspector,
            onOpenInspector: { if !inspectorPanelIsVisible { toggleInspectorPanel() } },
            columnControls: { destination, panel, activate in
                let conversation = panes.workspaceConversation(for: panel) ?? panel.chat.conversation
                if destination.gatewayID == nil, gateway == nil {
                    return splitColumnControls(
                        destination: destination, conversation: conversation, panes: panes, activate: activate)
                }
                return AnyView(
                    DockMenu {
                        Button("Pop Out Conversation", icon: .arrowSquareOut) { popOut(destination, from: panes) }
                        conversationRefreshMenuAction(conversation, panes: panes)
                    } label: {
                        DockIcon(.dotsThree, size: DockLayout.toolbarIconSize, color: .dockSecondaryText)
                    }
                    .help("Conversation actions"))
            },
            metrics: conversationMetrics,
            activeHeader: { workspaceActiveChatHeader(in: panes, host: gateway, leading: $0) },
            conversation: { panel, conversation, active in
                workspaceColumnChat(
                    panel, conversation: conversation, active: active, in: panes, host: gateway)
            }
        )
    }

    func popOut(_ destination: QuickDestination, from panes: SessionPaneStore) {
        if let id = destination.paneID, panes.runtime?.secondaryGatewaySettings?.id != destination.gatewayID {
            panes.closeSession(id)
        }
        ConversationWindowStore.shared.open(destination)
    }

    private func workspaceActiveChatHeader(
        in panes: SessionPaneStore, host: SecondaryGatewayWorkspace?, leading: Bool
    ) -> some View {
        let panel = panes.activePanel
        let destination = panel?.selected
        let ownerID = destination.map(\.gatewayID) ?? host?.id
        let owner = ownerID.flatMap(gatewayWorkspaces.workspace)
        let projectsChat = panel.map { panes.workspaceConversation(for: $0) == nil } ?? false
        let usesLaunchFeatures = host == nil && ownerID == nil
        let conversation = projectsChat ? panes.focusedProjection : panes.runtime ?? host?.model ?? workspaceModel
        let style = DockThemePalette(theme: dockThemeStore.selectedThemeID)

        return ScopedToolbarRefresh(conversation: usesLaunchFeatures ? nil : conversation, gateway: owner) {
            conversationToolbar(
                identity: AnyView(
                    HStack(spacing: DockSpacing.tight) {
                        SessionPaneActiveTabs(store: panes, liveTitle: conversation?.currentSessionTitle) {
                            if usesLaunchFeatures {
                                toolbarIdentity(style: style)
                            } else {
                                WorkspaceChatTitle(
                                    conversation: ownerID == nil || owner != nil ? conversation : nil,
                                    fallback: destination?.title,
                                    bots: owner?.bots ?? botMode, style: style)
                            }
                        }
                        if let owner {
                            GatewaySessionPill(name: owner.settings.name, isLocal: owner.settings.mode == .local)
                                .fixedSize()
                            if let conversation {
                                WorkspaceGatewayChatRecovery(conversation: conversation, workspace: owner) {
                                    if projectsChat, let panel {
                                        panes.retry(panel.id)
                                    } else {
                                        owner.retryChat()
                                    }
                                }
                            }
                        }
                        if ownerID == nil,
                            host != nil || panel?.tabs.contains(where: { $0.gatewayID != nil }) == true
                        {
                            GatewaySessionPill(
                                name: workspaceModel.gatewaySettings.name,
                                isLocal: workspaceModel.sharesMacWorkspace
                            )
                            .fixedSize()
                        }
                    }),
                groupActions: nil, showsLeadingControls: leading,
                scopedChat: usesLaunchFeatures && (!projectsChat || conversation != nil)
                    ? nil
                    : ScopedChatToolbar(
                        conversation: conversation, destination: destination, gateway: owner, panes: panes))
        }
    }

    private func workspaceColumnChat(
        _ panel: SessionPaneStore.Panel?, conversation: DockModel?, active: Bool,
        in panes: SessionPaneStore, host: SecondaryGatewayWorkspace?
    ) -> some View {
        let destination = panel?.selected
        let ownerID = destination.map(\.gatewayID) ?? host?.id
        let owner = ownerID.flatMap(gatewayWorkspaces.workspace)
        let projectsChat = panel.map { panes.workspaceConversation(for: $0) == nil } ?? false
        let usesLaunchFeatures = host == nil && ownerID == nil
        let centersWelcome = isNarrowLayout || panes.panels.count < 2
        let conversation = conversation ?? (panel == nil ? host?.model ?? workspaceModel : nil)
        let showsBotMainChatEmptyState =
            (fullscreenSurface == .bots && !projectsChat && (panel?.usesWorkspaceConversation ?? true))
            || conversation?.workspaceChatBot(in: (owner?.bots ?? botMode).botsByID) != nil
        let accessories = SessionPaneChatAccessories(
            supportsKeyboardSearch: active, centersWelcome: centersWelcome,
            messageSearch: active ? $isShowingMessageSearch : nil,
            pinnedJump: active ? $pinnedMessageJumpID : nil,
            latestJumpRequest: sessionRailReplyRequest,
            handlesLatestJumpRequest: active)
        return workspaceChatCanvas(
            conversation: conversation, owner: owner, usesLaunchFeatures: usesLaunchFeatures, active: active
        ) { railWidth in
            if usesLaunchFeatures, let conversation,
                !projectsChat
                    || panel.map({
                        SessionPaneChatContent.canShowConversation($0.chat, conversation: conversation)
                    }) == true
            {
                WorkspaceLaunchChat { idleSpeech in
                    VStack(spacing: 0) {
                        chatConversationContent(
                            railWidth: railWidth, centersWelcome: centersWelcome, active: active,
                            conversation: conversation, composerSpeech: active ? speechInput : idleSpeech,
                            onOpenMarkdown: { url in
                                if !active, let panel, let id = panel.selectedID { panes.activate(id, in: panel.id) }
                                return openMarkdownURL(url, in: conversation)
                            })
                        if projectsChat, let panel,
                            panel.chat.paneLoadFailed || conversation.isShowingReadOnlyStoredTranscript
                        {
                            SessionPaneChatContent.retryButton(isLoading: panel.chat.isLoading) {
                                panes.retry(panel.id)
                            }
                        }
                    }
                }
                .id(ObjectIdentifier(conversation))
                .environment(\.chatContextRouter, scopedChatRouter(for: conversation))
            } else {
                Group {
                    if projectsChat, let panel {
                        SessionPaneChatContent(
                            chat: panel.chat, control: owner?.control ?? controlCenter,
                            bots: owner?.bots ?? botMode,
                            metrics: conversationMetrics, contentID: panel.selectedID, accessories: accessories,
                            trailingContentInset: railWidth
                        ) { panes.retry(panel.id) }
                    } else if let conversation {
                        SessionPaneChat(
                            model: conversation, control: owner?.control ?? controlCenter,
                            bots: owner?.bots ?? botMode, metrics: conversationMetrics, accessories: accessories,
                            trailingContentInset: railWidth)
                    }
                }
                .environment(\.chatContextRouter, conversation.map(scopedChatRouter(for:)))
                .environment(\.richHostActionRouter, nil)
                .environment(\.botActivityPresentation, (owner?.bots ?? botMode).activityPresentation)
                .environment(\.sessionPreviewWorkspace, conversation.map(WorkspaceIdentity.session))
                .environment(
                    \.markdownOpenURL,
                    OpenURLAction { url in
                        guard let conversation else { return .systemAction }
                        if !active, let panel, let id = panel.selectedID { panes.activate(id, in: panel.id) }
                        return openMarkdownURL(url, in: conversation)
                    }
                )
                .modifier(
                    WorkspaceChatLifecycle(
                        conversation: conversation, gateway: owner, host: host, active: active,
                        revealInspector: { if !inspectorPanelIsVisible { toggleInspectorPanel() } },
                        selectSession: { reference in
                            if fullscreenSurface == .gatewayChat(reference.gatewayID),
                                gatewaySessionSelection != reference
                            {
                                gatewaySessionSelection = reference
                            }
                        })
                )
            }
        }
        .environment(
            \.sidebarPickerProfileID,
            sessionNavNavigation.pickerAgent?.profile(
                on: ownerID ?? workspaceModel.gatewaySettings.id,
                sidebarVisible: showsChatsPanel && !isNarrowLayout && !hidesChatList)
        )
        .environment(\.showsBotMainChatEmptyState, showsBotMainChatEmptyState)
    }

    private func workspaceChatCanvas<Content: View>(
        conversation: DockModel?, owner: SecondaryGatewayWorkspace?, usesLaunchFeatures: Bool, active: Bool,
        @ViewBuilder content: @escaping (CGFloat) -> Content
    ) -> some View {
        let usesMacTools = active && usesLaunchFeatures && conversation?.sharesMacWorkspace == true
        let repositoryPath = usesMacTools ? activeSessionRepositoryScope?.repositoryPath : nil
        return GeometryReader { geometry in
            let gatewayReady = owner.map { $0.reachability == .connected } ?? true
            let railWidth =
                gatewayReady && active && isSessionRailVisible && conversation != nil
                ? ConversationWorkspaceMetrics.sessionRailWidth(
                    availableWidth: geometry.size.width)
                : 0
            content(railWidth)
                // Keep the transcript mounted so reconnecting doesn't reset its reading position or draft.
                .opacity(gatewayReady ? 1 : 0)
                .disabled(!gatewayReady)
                .allowsHitTesting(gatewayReady)
                .accessibilityHidden(!gatewayReady)
                .environment(\.dockHostVisible, hostPresentation.isVisible && gatewayReady)
                .overlay {
                    if let owner, !gatewayReady {
                        GatewayChatUnavailable(workspace: owner)
                    }
                }
                .overlay(alignment: .trailing) {
                    ZStack(alignment: .trailing) {
                        if railWidth > 0, let conversation {
                            SessionPullRequestRail(
                                model: conversation, workflow: developerWorkflow,
                                control: owner?.control ?? controlCenter,
                                repositoryPath: repositoryPath, usesMacTools: usesMacTools,
                                onViewAllChanges: { showSessionRailInspector(.changes) },
                                onViewPullRequest: { usesMacTools ? await viewSessionRailPullRequest($0) : false },
                                onRefreshChanges: { if usesMacTools { await refreshSessionRailChanges() } },
                                onViewAllOutputs: { showSessionRailInspector(.artifacts, conversation: conversation) },
                                onOpenSubagents: { workerID in
                                    inspectorScope = .session
                                    SessionMessageTabs.shared.open(
                                        .subagents(.init(workerID: workerID)),
                                        in: WorkspaceIdentity.session(conversation))
                                    ensureInspectorPanelVisible()
                                },
                                onRespondInChat: {
                                    sessionRailReplyRequest &+= 1
                                    conversation.requestComposerFocus()
                                },
                                onViewPin: { pin in
                                    let identity = WorkspaceIdentity.session(conversation)
                                    guard let id = await conversation.messageID(forPin: pin),
                                        identity == WorkspaceIdentity.session(conversation)
                                    else { return false }
                                    pinnedMessageJumpID = id
                                    return true
                                }
                            )
                            .id(WorkspaceIdentity.session(conversation))
                            .task(id: repositoryPath) {
                                guard usesMacTools else { return }
                                await developerWorkflow.setActiveRepository(
                                    path: repositoryPath,
                                    preferences: repositoryPreferences, control: controlCenter)
                            }
                            .frame(width: railWidth - DockSpacing.section)
                            .padding(.trailing, DockSpacing.section)
                            .transition(DockMotion.reveal(from: .trailing, reduceMotion: reduceMotion))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .clipped()
                    .allowsHitTesting(railWidth > 0)
                    .animation(
                        DockMotion.disclosure(reduceMotion: reduceMotion),
                        value: isSessionRailVisible)
                }
        }
    }

    func chatConversationContent(
        railWidth: CGFloat, centersWelcome: Bool = true, active: Bool = true, conversation: DockModel? = nil,
        composerSpeech: SpeechInput? = nil, onOpenMarkdown: ((URL) -> OpenURLAction.Result)? = nil
    ) -> some View {
        let chat = conversation ?? model
        let face = botMode.orbHermFaceID(profileID: chat.activeBotProfileID ?? chat.sessionProfileID)
        let recording = active && speechInput.isRecording
        return ConversationComposerLayout(
            showsWelcome: centersWelcome && chat.displayedTranscriptMessages.isEmpty
                && chat.currentConversationApproval?.resolved != false
                && (chat.sessionTranscriptPreview != nil || chat.status != .working) && !recording,
            hermFaceID: face,
            trailingContentInset: railWidth
        ) {
            if recording {
                voiceMode.padding(.trailing, railWidth)
            } else {
                chatScroll(
                    chat, trailingContentInset: railWidth, centersWelcome: centersWelcome, active: active,
                    onOpenMarkdown: onOpenMarkdown)
            }
        } composer: { visibleApprovalID in
            ChatComposerView(
                model: chat,
                composer: chat.composer,
                speechInput: composerSpeech ?? speechInput,
                botMode: botMode,
                onStop: { if active, model === chat { stopCurrentRequest() } else { chat.stop() } },
                isFullscreen: isFullscreen,
                metrics: conversationMetrics,
                controlCenter: controlCenter,
                openWorkflows: active && chat.secondaryGatewaySettings == nil
                    ? {
                        showSessionRailInspector(.workflows, conversation: chat)
                    } : nil,
                openQuota: { panelPresentation.quotaRequest += 1 },
                projectPicker: active ? newChatProjectPicker : nil,
                worktreeBar: (active ? activeSessionRepositoryScope : nil).flatMap { scope in
                    guard let registeredPath = developerWorkflow.registeredGitPath,
                        URL(fileURLWithPath: scope.repositoryPath).standardizedFileURL.path != "/",
                        URL(fileURLWithPath: registeredPath).standardizedFileURL
                            == URL(fileURLWithPath: scope.repositoryPath).standardizedFileURL
                    else { return nil }
                    return WorktreePicker(
                        worktrees: developerWorkflow.worktrees,
                        selection: scope.repositoryPath,
                        worktreesUnavailable: developerWorkflow.worktreesUnavailable,
                        onOpenWorktree: { await openWorktreeInNewChat($0) },
                        // A chat with no session yet simply starts in the chosen worktree.
                        onMoveChat: chat.sessionID == nil ? nil : { await moveChatToWorktree($0) },
                        canMoveChat: chat.canMoveSessionWorkspace,
                        newTask: { await startWorktreeTask(from: scope.repositoryPath) },
                        worktreeBadgeRefresh: developerWorkflow.worktreeBadgeRefresh
                    )
                },
                returnApprovalID: recording ? nil : visibleApprovalID
            )
            .padding(.trailing, railWidth)
        }
        .overlay(alignment: .top) {
            if active {
                VStack(spacing: 4) {
                    SessionSimulatorBanner(
                        sessionKey: WorkspaceIdentity.session(chat), metrics: conversationMetrics
                    ) { platform in
                        showSessionRailInspector(platform == .ios ? .iosSimulator : .androidEmulator)
                    }
                    ChatQuotaBanner(control: controlCenter, metrics: conversationMetrics)
                }
                .padding(.trailing, railWidth)
            }
        }
    }
}

private struct WorkspaceLaunchChat<Content: View>: View {
    @StateObject private var idleSpeech = SpeechInput()
    @ViewBuilder let content: (SpeechInput) -> Content

    var body: some View { content(idleSpeech) }
}

private struct ScopedToolbarRefresh<Content: View>: View {
    let conversation: DockModel?
    let gateway: SecondaryGatewayWorkspace?
    @ViewBuilder let content: () -> Content
    @State private var revision = 0

    private var changes: AnyPublisher<Void, Never> {
        var changes = [AnyPublisher<Void, Never>]()
        if let conversation {
            changes += [
                DockModel.change(conversation.$sessionID), DockModel.change(conversation.$sessionStorageID),
                DockModel.change(conversation.$sessionProfileID),
                DockModel.change(conversation.$sessionTranscriptLoadState), DockModel.change(conversation.$status),
                DockModel.change(conversation.$renamingSessionID), DockModel.change(conversation.$sessionWorkspace),
                conversation.$messages.map { !$0.isEmpty }.removeDuplicates().dropFirst()
                    .map { _ in () }.eraseToAnyPublisher(),
            ]
        }
        if let gateway {
            changes += [
                DockModel.change(gateway.model.$pinningSessionID),
                DockModel.change(gateway.model.$updatingSessionVisibilityID),
            ]
        }
        return Publishers.MergeMany(changes)
            .receive(on: DispatchQueue.main).eraseToAnyPublisher()
    }

    var body: some View {
        let _ = revision
        content().onReceive(changes) { _ in revision &+= 1 }
    }
}

struct BotChatToolbarIdentity: View {
    let bot: BotSummary
    let imageData: Data?
    let style: DockThemePalette

    var body: some View {
        HStack(spacing: 8) {
            // Animate the expression without moving the toolbar avatar.
            BotAvatarView(bot: bot, imageData: imageData, size: 30, statusMotion: false)
                .accessibilityHidden(true)
            Text(bot.name)
                .dockFont(.navigation, weight: .semibold)
                .foregroundStyle(style.primaryText)
                .lineLimit(1)
        }
    }
}

private struct WorkspaceChatTitle: View {
    let conversation: DockModel?
    let fallback: String?
    @ObservedObject var bots: BotModeModel
    let style: DockThemePalette
    @State private var title: String?

    var body: some View {
        Group {
            if let bot = conversation?.workspaceChatBot(in: bots.botsByID) {
                BotChatToolbarIdentity(bot: bot, imageData: bots.avatarImages[bot.id], style: style)
                    .environment(\.botActivityPresentation, bots.activityPresentation)
            } else {
                let name = title ?? fallback ?? "New chat"
                Text(name == BotService.canonicalBotChatTitle ? "Conversation" : name)
                    .dockFont(.navigation, weight: .semibold).lineLimit(1)
            }
        }
        .onReceive(
            conversation?.$currentSessionTitle.removeDuplicates().eraseToAnyPublisher()
                ?? Empty().eraseToAnyPublisher()
        ) { title = $0 }
    }
}

private struct WorkspaceGatewayChatRecovery: View {
    let conversation: DockModel
    let workspace: SecondaryGatewayWorkspace
    let retry: () -> Void
    @DockChromeTheme private var theme
    @State private var connected = false
    @State private var failure: String?

    var body: some View {
        let issue =
            workspace.reachability == .connected
            ? failure ?? (connected ? nil : "Connecting to \(workspace.settings.name)…") : nil
        return Group {
            if let issue {
                DockIconButton(
                    icon: .arrowsClockwise, label: "Retry \(workspace.settings.name)", size: 24,
                    style: DockThemePalette(theme: theme), action: retry
                )
                .disabled(workspace.isRefreshing)
                .help(issue)
            }
        }
        .onReceive(conversation.$isHermesConnected.removeDuplicates()) { connected = $0 }
        .onReceive(conversation.$sessionTranscriptLoadState.map(\.failureMessage).removeDuplicates()) { failure = $0 }
    }
}

private struct WorkspaceChatLifecycle: ViewModifier {
    let conversation: DockModel?
    let gateway: SecondaryGatewayWorkspace?
    let host: SecondaryGatewayWorkspace?
    let active: Bool
    let revealInspector: () -> Void
    let selectSession: (GatewaySessionReference) -> Void
    @Environment(\.dockHostVisible) private var isVisible

    func body(content: Content) -> some View {
        Group {
            if let conversation {
                content
                    .generativeUISession(model: conversation)
                    .onReceive(
                        SessionMessageTabs.shared.workspace(WorkspaceIdentity.session(conversation)).openRequests
                    ) { _ in if active { revealInspector() } }
                    .onReceive(conversation.$sessionStorageID.removeDuplicates()) { id in
                        guard active, let id, let gateway, gateway === host else { return }
                        selectSession(
                            GatewaySessionReference(
                                gatewayID: gateway.id,
                                session: ProfileScopedID(profileID: conversation.sessionProfileID, resourceID: id)))
                    }
                    .onChange(of: isVisible && active, initial: true) { _, visible in
                        if visible { conversation.markPopoverVisible() } else { conversation.markPopoverHidden() }
                    }
                    .onDisappear { conversation.markPopoverHidden() }
            } else {
                content
            }
        }
        .id(conversation.map(ObjectIdentifier.init))
    }
}
