import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension DockPopover {
    func observerLayerOne<V: View>(_ view: V) -> some View {
        view
            .onReceive(model.objectWillChange) { _ in
                conversationPerformance.recordModelPublication()
            }
            .onChange(of: controlCenter.capabilities) { _, capabilities in
                handleCapabilitiesChange(capabilities)
            }
            .task(id: "\(model.kanbanSessionID ?? ""):\(hostPresentation.isVisible)") {
                guard hostPresentation.isVisible else { return }
                // Keeps chat kanban handoff notices current while the Activity
                // panel (which polls on its own) is closed.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(15))
                    guard !Task.isCancelled, let sessionID = model.kanbanSessionID,
                        controlCenter.capabilityAvailable("kanban")
                    else { continue }
                    controlCenter.refreshSessionKanban(for: sessionID, quiet: true)
                }
            }
            .onAppear {
                configureWorkspaceOnAppear()
                model.richGenerationContextProvider = richHostRouter.contextProvider()
                chatContextRouter.model = model
                chatContextRouter.workspaceModel = workspaceModel
                chatContextRouter.bots = botMode
                chatContextRouter.onOpened = { sessionID in
                    sessionNavNavigation.openPullRequestChat(sessionID: sessionID)
                    fullscreenSurface = .conversation
                    inspectorScope = .session
                }
            }
            .onChange(of: isWorkspaceVisible) { _, visible in
                handleWorkspaceVisibilityChange(visible)
            }
            // Keep each session's tabs and connect Hermes to its profile's browser.
            .onChange(of: workspaceModel.isHermesConnected, initial: true) { _, connected in
                guard connected else { return }
                SessionBrowserStore.shared.activate(model: model, reconnect: true)
                Task { await botMode.refreshNow(force: true) }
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
                if let eventID = notification.userInfo?[GroupReplyNotifier.eventKey] as? String, !eventID.isEmpty {
                    botMode.groupChats.requestFocus(eventID, in: roomID)
                }
                openBotsPage()
                openGroupRoomID = roomID
            }
            .onReceive(NotificationCenter.default.publisher(for: .hermRevealInspector)) { notification in
                guard let section = notification.object as? SessionInspector.Section else { return }
                if section == .browser {
                    SessionBrowserStore.shared.present(nil, model: model)
                }
                showSessionRailInspector(section)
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
            hostPresentation.isVisible && !isGlobalSurfaceActive && openGroupRoom == nil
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
            // Settled destinations only: opening a session changes the surface before the session id.
            .task(id: currentNavigationDestination) {
                try? await Task.sleep(for: .milliseconds(150))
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
        Group {
            if showsStartupScreen {
                DockStartupScreen(usesWindowChrome: usesWindowChrome)
                    .transition(.identity)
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
                Color.clear.onChange(of: geometry.size.width, initial: true) { _, width in
                    if workspaceGeometry.updateWidth(width, hidesChatList: { hidesChatList }) {
                        workspaceLayoutRevision &+= 1
                    }
                }
            }
        }
        .animation(.dockEase(duration: 0.2), value: isVoiceImmersive)
        .frame(
            width: isFullscreen ? nil : min(popupWidth, panelPresentation.compactWidth),
            height: isFullscreen ? nil : panelPresentation.compactHeight
        )
        .dockPadding(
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
            if !showsStartupScreen, let status = panelPresentation.islandStatus, panelPresentation.edgeSide == .top,
                panelPresentation.isEdgeAttached, !usesWindowChrome, !isFullscreen
            {
                EdgeIslandStatusStrip(
                    state: status, control: controlCenter,
                    height: panelPresentation.edgeInsets.top - 8,
                    openTask: panelPresentation.openIslandTask,
                    openQuota: { panelPresentation.quotaRequest &+= 1 }
                )
                .dockPadding(.horizontal, EdgeDockLayout.islandSideInset + 12)
                .environment(\.colorScheme, .dark)
            }
        }
        .onChange(of: panelPresentation.availableWidth) { _, _ in synchronizePanelLayout() }
        .onChange(of: isGlobalSurfaceActive) { _, _ in synchronizePanelLayout() }
        .onChange(of: panelPresentation.isFullscreen, initial: true) { _, fullscreen in
            applyFullscreen(fullscreen)
        }
        .onChange(of: panelPresentation.kanbanRequest, initial: true) { _, request in
            guard request > 0 else { return }
            panelPresentation.kanbanRequest = 0
            sessionNavNavigation.selectGlobal(.kanban)
            fullscreenGlobalTab = .kanban
            fullscreenSurface = .global
            inspectorScope = .global
            ensureInspectorPanelVisible()
        }
        .onChange(of: panelPresentation.quotaRequest, initial: true) { _, request in
            guard request > 0 else { return }
            panelPresentation.quotaRequest = 0
            sessionNavNavigation.selectGlobal(.quota)
            fullscreenGlobalTab = .quota
            fullscreenSurface = .global
        }
        .onChange(of: panelPresentation.settingsRequest, initial: true) { _, request in
            guard request > 0 else { return }
            panelPresentation.settingsRequest = 0
            sessionNavNavigation.selectGlobal(.core)
            fullscreenGlobalTab = .core
            fullscreenSurface = .global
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
                Color.dockBorderStrong,
                lineWidth: panelPresentation.isEdgeAttached && !usesWindowChrome
                    ? 1 : (DockThemeStyle.current.material == .glass ? 0 : DockLayout.hairline))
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
        .modifier(OptionalBuildBadge(enabled: usesWindowChrome))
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
        .confirmationDialog(
            "Delete Session?",
            isPresented: Binding(
                get: { sessionPendingDeletion != nil },
                set: { if !$0 { sessionPendingDeletion = nil } }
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
            Text("This permanently deletes the saved conversation and its transcript.")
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
            toolbarHeight: titlebarInset, rail: { sessionNavRail },
            content: {
                VStack(spacing: 0) {
                    DockWorkspaceSplit(
                        leading: desktopLeadingPanel.equatable(),
                        trailing: desktopTrailingWorkspace,
                        leadingFraction: DesktopWorkspaceFractions.queue,
                        minimumLeadingWidth: 300,
                        minimumTrailingWidth: desktopTrailingMinimumWidth,
                        liveMinimumTrailingWidth: adaptiveConversationMinimum.map { minimum in
                            { minimum() + 1 + 360 }
                        },
                        isLeadingCollapsed: isNarrowLayout || !showsChatsPanel || hidesChatList
                    )
                    workspaceStatusFooter
                }
            })
    }

    /// Sessions in Chats; every bot and group room on the Bots page.
    var desktopLeadingPanel: DesktopNavigationPane {
        DesktopNavigationPane(
            content: fullscreenSurface == .bots ? .bots(botsListPanel) : .sessions(sessionNavQueue),
            history: navigationHistoryControls,
            visible: hostPresentation.isVisible && showsChatsPanel && !isNarrowLayout && !hidesChatList)
    }

    var openGroupRoom: GroupRoom? { botMode.groupChats.rooms.first { $0.id == openGroupRoomID } }

    var hidesChatList: Bool {
        guard fullscreenSurface == .conversation || fullscreenSurface == .bots, !isNarrowLayout else { return false }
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

    /// The session lists belong to Chats: a conversation is open.
    var showsChatsPanel: Bool {
        switch fullscreenSurface {
        case .conversation, .bots: true
        default: false
        }
    }

    var sessionNavRail: some View {
        SessionNavRail(
            model: workspaceModel,
            controlCenter: controlCenter,
            workspaceStore: workspaceStore,
            agentUpdateService: agentUpdateService,
            navigationState: sessionNavNavigation,
            dockThemeStore: dockThemeStore,
            isChatsActive: showsChatsPanel || fullscreenSurface == .chatGrid,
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
            // A failure lands in `hermesConnectionIssue` through the gateway.
            onReconnect: { try? await workspaceModel.controlRPCClient.connect() },
            isDockedWindow: usesWindowChrome,
            onFullscreenToggle: toggleFullscreen,
            onOpenWindow: onOpenWindow
        )
        .underTitlebar(titlebarInset, separator: false)
        .task(id: isWorkspaceVisible && hostPresentation.isVisible) {
            guard isWorkspaceVisible, hostPresentation.isVisible else { return }
            // Keep Chats status current even when its session list is unmounted.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                // Activity events already re-read the index; skip a redundant read.
                guard workspaceModel.isHermesConnected, !workspaceModel.sessionIndexReadRecently(within: 10) else {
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
        guard !isGlobalSurfaceActive, sessionWorkspaceMode != .explorer else { return 360 }
        let conversation = DesktopWorkspaceFractions.minimumConversationWidth(isFullscreen: isFullscreen)
        return isInspectorVisibleForDesktopWorkspace ? conversation + 1 + 360 : conversation
    }

    // Read the live minimum in each split, not while constructing the workspace root.
    var adaptiveConversationMinimum: (@MainActor () -> CGFloat)? {
        guard isFullscreen, hidesChatList, isInspectorVisibleForDesktopWorkspace,
            !isGlobalSurfaceActive, sessionWorkspaceMode != .explorer
        else { return nil }
        let geometry = workspaceGeometry
        return { geometry.expandedConversationMinimum }
    }

    var desktopTrailingWorkspace: AnyView {
        if isGlobalSurfaceActive {
            return AnyView(globalSurfaceInTitleRow)
        } else {
            // The split stays mounted while the inspector is collapsed (the
            // trailing pane is only hidden) so tabs, open files and terminals
            // keep their state across collapse/expand.
            let isVisible = isInspectorVisibleForDesktopWorkspace
            let inspector = AnyView(
                contextPanel
                    .environment(\.dockHostVisible, hostPresentation.isVisible && isVisible)
                    .environment(\.localPreviewDiscoveryVisible, isVisible && expandedReviewRouter.layers.isEmpty))
            // While chat is split, the inspector moves beside the active column instead of the window edge.
            let canSplit =
                sessionWorkspaceMode.isColumnMode && !(sessionWorkspaceMode == .voice && isVoiceImmersive)
                && !isNarrowLayout
                && !(fullscreenSurface == .bots && openGroupRoom != nil)
            return AnyView(
                SessionPaneSplitReader(store: sessionPanes) { isSplit in
                    let besideColumn = isSplit && canSplit
                    DockWorkspaceSplit(
                        leading: conversationColumn(inspector: besideColumn && isVisible ? inspector : nil),
                        trailing: besideColumn ? AnyView(EmptyView()) : inspector,
                        // Fraction of the *remaining* space after the outer
                        // queue split, chosen so the three visible columns land
                        // at the DesktopWorkspaceFractions targets (queue /
                        // conversation / inspector) rather than an even split.
                        leadingFraction: DesktopWorkspaceFractions.conversationOfRemainder,
                        minimumLeadingWidth: sessionWorkspaceMode == .explorer
                            ? ExplorerWorkspaceMetrics.minimumNavigatorWidth
                            : DesktopWorkspaceFractions.minimumConversationWidth(isFullscreen: isFullscreen),
                        maximumLeadingWidth: sessionWorkspaceMode == .explorer
                            ? ExplorerWorkspaceMetrics.maximumNavigatorWidth : nil,
                        minimumTrailingWidth: sessionWorkspaceMode == .explorer
                            ? ExplorerWorkspaceMetrics.minimumEditorWidth : 360,
                        liveMinimumLeadingWidth: adaptiveConversationMinimum,
                        leadingWidth: sessionWorkspaceMode == .explorer ? $explorerNavigatorWidth : nil,
                        isLeadingCollapsed: isNarrowLayout && isVisible,
                        isTrailingCollapsed: !isVisible || besideColumn
                    )
                }
            )
        }
    }

    var isGlobalSurfaceActive: Bool {
        switch fullscreenSurface {
        case .global, .artifacts, .plugin, .pullRequests, .issues, .chatGrid: true
        case .conversation, .bots: false
        }
    }

    var isInspectorVisibleForDesktopWorkspace: Bool {
        isFullscreen ? isMissionInspectorVisible : isWorkspaceVisibleForLayout
    }

    var isWorkspaceVisible: Bool {
        // Inspector visibility is user-owned presentation state. Letting a
        // subagent event force it open replaces the split-view host and
        // reflows every transcript row during an active response, which can
        // invalidate the conversation's scroll extent.
        isWorkspaceManuallyExpanded
    }

    var isWorkspaceVisibleForLayout: Bool {
        if sessionWorkspaceMode == .explorer, isNarrowLayout {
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

    func conversationColumn(inspector: AnyView?) -> some View {
        VStack(spacing: 0) {
            if fullscreenSurface == .bots, isCreatingBot {
                conversationToolbar(
                    identity: AnyView(
                        Text("New Bot")
                            .dockFont(.navigation, weight: .semibold)
                            .dockPadding(.horizontal, 8)),
                    groupActions: nil)
                BotCreationPage(model: botMode) { bot in
                    openBotsPage(with: bot)
                } onCancel: {
                    isCreatingBot = false
                }
            } else if fullscreenSurface == .bots, let room = openGroupRoom {
                GroupChatView(
                    store: botMode.groupChats, botMode: botMode, roomID: room.id, metrics: conversationMetrics,
                    quotaControl: controlCenter,
                    toolbar: { identity, actions in
                        AnyView(conversationToolbar(identity: identity, groupActions: actions))
                    }
                ) {
                    openGroupRoomID = ""
                } onOpenRoom: {
                    openGroupRoomID = $0
                } onOpenBot: { bot in
                    openBotsPage(with: bot)
                } onPopOut: {
                    ConversationWindowStore.shared.open(SessionPaneDrag(room: room).destination)
                }
                .id(room.id)
                .sessionPaneRoomDrop(
                    store: sessionPanes, room: room,
                    headerHeight: usesWindowChrome ? DockWindowChrome.titleRowHeight : conversationMetrics.headerHeight
                ) { openGroupRoomID = "" }
            } else {
                // Chat, Talk, PRs and Issues render per column; explorer and source control
                // (and immersive Talk) still take the whole workspace.
                if sessionWorkspaceMode.isColumnMode, !(sessionWorkspaceMode == .voice && isVoiceImmersive) {
                    // Each column owns its title row, so the primary header spans only its column.
                    SessionPaneRow(
                        store: sessionPanes, control: controlCenter, bots: botMode, isEnabled: !isNarrowLayout,
                        headerHeight: usesWindowChrome
                            ? DockWindowChrome.titleRowHeight : conversationMetrics.headerHeight,
                        usesWindowChrome: usesWindowChrome,
                        leadingControls: hidesChatList
                            ? AnyView(
                                HStack(spacing: 4) { toolbarLeadingControls }
                                    .environment(\.dockNavigationHistory, navigationHistoryControls)) : nil,
                        inspector: inspector,
                        onOpenInspector: { if !inspectorPanelIsVisible { toggleInspectorPanel() } },
                        onOpenMarkdown: openMarkdownURL,
                        columnControls: splitColumnControls,
                        metrics: conversationMetrics
                    ) { isLeading in
                        VStack(spacing: 0) {
                            conversationToolbar(
                                identity: AnyView(
                                    SessionPaneActiveTabs(store: sessionPanes, liveTitle: model.currentSessionTitle) {
                                        toolbarIdentity(style: DockThemePalette(theme: dockThemeStore.selectedThemeID))
                                    }),
                                groupActions: nil, showsLeadingControls: isLeading)
                            GeometryReader { geometry in
                                let railWidth =
                                    isSessionRailVisible
                                    ? ConversationWorkspaceMetrics.sessionRailWidth(
                                        availableWidth: geometry.size.width)
                                    : 0
                                chatConversationContent(railWidth: railWidth)
                                    .id(ObjectIdentifier(model))
                                    .overlay(alignment: .trailing) {
                                        ZStack(alignment: .trailing) {
                                            if railWidth > 0 {
                                                SessionPullRequestRail(
                                                    model: model, workflow: developerWorkflow, control: controlCenter,
                                                    repositoryPath: activeSessionRepositoryScope?.repositoryPath,
                                                    onViewAllChanges: { showSessionRailInspector(.changes) },
                                                    onViewPullRequest: viewSessionRailPullRequest,
                                                    onRefreshChanges: refreshSessionRailChanges,
                                                    onViewAllOutputs: { showSessionRailInspector(.artifacts) },
                                                    onViewTimeline: { showSessionRailInspector(.timeline) },
                                                    onRespondInChat: {
                                                        sessionRailReplyRequest &+= 1
                                                        model.requestComposerFocus()
                                                    },
                                                    onViewPin: { pin in
                                                        let identity = WorkspaceIdentity.session(model)
                                                        guard let id = await model.messageID(forPin: pin),
                                                            identity == WorkspaceIdentity.session(model)
                                                        else { return false }
                                                        pinnedMessageJumpID = id
                                                        return true
                                                    }
                                                )
                                                .id(sessionWorkspaceIdentity)
                                                .task(id: activeSessionRepositoryScope?.repositoryPath) {
                                                    await developerWorkflow.setActiveRepository(
                                                        path: activeSessionRepositoryScope?.repositoryPath,
                                                        preferences: repositoryPreferences, control: controlCenter)
                                                }
                                                .frame(width: railWidth - DockSpacing.section)
                                                .padding(.trailing, DockSpacing.section)
                                                .transition(.move(edge: .trailing).combined(with: .opacity))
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
                    }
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

    func chatConversationContent(railWidth: CGFloat) -> some View {
        ConversationComposerLayout(
            showsWelcome: model.displayedTranscriptMessages.isEmpty
                && model.currentConversationApproval?.resolved != false
                && (model.sessionTranscriptPreview != nil || model.status != .working) && !speechInput.isRecording,
            hermFaceID: conversationHermFaceID,
            trailingContentInset: railWidth
        ) {
            conversation(trailingContentInset: railWidth)
        } composer: { visibleApprovalID in
            ChatComposerView(
                model: model,
                composer: model.composer,
                speechInput: speechInput,
                botMode: botMode,
                onStop: stopCurrentRequest,
                isFullscreen: isFullscreen,
                metrics: conversationMetrics,
                controlCenter: controlCenter,
                openQuota: { panelPresentation.quotaRequest += 1 },
                projectPicker: newChatProjectPicker,
                worktreeBar: activeSessionRepositoryScope.flatMap { scope in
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
                        onMoveChat: model.sessionID == nil ? nil : { await moveChatToWorktree($0) },
                        canMoveChat: model.canMoveSessionWorkspace,
                        newTask: { await startWorktreeTask(from: scope.repositoryPath) },
                        worktreeRevision: developerWorkflow.worktreeRevision
                    )
                },
                returnApprovalID: speechInput.isRecording ? nil : visibleApprovalID
            )
            .padding(.trailing, railWidth)
        }
        .overlay(alignment: .top) {
            VStack(spacing: 4) {
                SessionSimulatorBanner(
                    sessionKey: WorkspaceIdentity.session(model), metrics: conversationMetrics
                ) { platform in
                    showSessionRailInspector(platform == .ios ? .iosSimulator : .androidEmulator)
                }
                ChatQuotaBanner(control: controlCenter, metrics: conversationMetrics)
            }
            .padding(.trailing, railWidth)
        }
    }
}

private struct OptionalBuildBadge: ViewModifier {
    let enabled: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.dockBuildBadgeOverlay() } else { content }
    }
}
