import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// The selected tab, not the gateway currently hosting the window.
struct ScopedChatToolbar {
    let conversation: DockModel?
    let destination: QuickDestination?
    let gateway: SecondaryGatewayWorkspace?
    let panes: SessionPaneStore
}

extension DockPopover {
    func sessionIdentity(style: DockThemePalette) -> some View {
        let status = model.sessionTranscriptLoadState.statusText ?? model.status.title
        let detail = model.sessionTranscriptLoadState.failureMessage ?? OnDeviceAssist.sessionTitleHelp
        // A Bot's main chat carries Hermes' canonical "Bot Chat" title; the Bot's avatar and name identify it.
        let bot = model.workspaceChatBot(in: botMode.botsByID)
        let title = bot?.name ?? model.currentSessionTitle ?? "Untitled chat"
        return Button(action: { model.toggleSessions() }) {
            HStack(spacing: 8) {
                if let bot {
                    BotAvatarView(bot: bot, imageData: botMode.avatarImages[bot.id], size: 24, statusMotion: false)
                        .accessibilityHidden(true)
                }
                Text(title)
                    .dockFont(.navigation, weight: .semibold)
                    .foregroundStyle(style.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let state = model.sessionTranscriptLoadState.statusText {
                    Text(state).dockFont(.metadata).foregroundStyle(style.metadataText)
                }
                DockIcon(.caretUpDown, size: 12, color: style.metadataText)
            }
            .dockPadding(.horizontal, 8)
            .frame(minHeight: 40)
            .background(
                RoundedRectangle(cornerRadius: DockControlMetrics.cornerRadius, style: .continuous)
                    .fill(
                        model.isShowingSessions
                            ? style.selectedFill : isSessionIdentityHovering ? style.surface4.opacity(0.6) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .onHover { isSessionIdentityHovering = $0 }
        .animation(reduceMotion ? nil : .dockEase(duration: 0.16), value: isSessionIdentityHovering)
        .help(
            "\(title) — \(status)\n\(detail)"
        )
        .accessibilityLabel(
            "Choose session: \(title), \(status)"
        )
        .dockPopover(
            isPresented: Binding(get: { model.isShowingSessions }, set: { model.isShowingSessions = $0 }),
            attachmentAnchor: .rect(.bounds), arrowEdge: .top
        ) {
            sessionPicker
                .frame(width: 400, height: 440)
                .dockPadding(.vertical, 4)
                .background(Color.dockCanvas)
        }
    }

    /// Talk, PRs and Issues as inspector tabs, opened from its new-tab grid.
    func inspectorWorkspaceTab(_ section: SessionInspector.Section) -> AnyView {
        switch section {
        case .talk:
            return AnyView(voiceMode)
        case .pullRequests:
            let path = activeSessionRepositoryPath
            return AnyView(
                DockObservedPane(model: sessionPullRequestCenter) { center in
                    SessionListDetailTab(
                        backLabel: "All pull requests", repositoryPath: path,
                        canShowDetail: path != nil && center.scopedRepositoryPath == path && center.selected != nil
                    ) { open in
                        SessionPullRequestsSurface(
                            center: center, repositoryPath: path, onOpenChat: openPullRequestChat, onSelect: open)
                    } detail: {
                        PullRequestDetailView(center: center, onOpenChat: openPullRequestChat, isInspector: true)
                    }
                })
        case .issues:
            let path = activeSessionRepositoryPath
            return AnyView(
                DockObservedPane(model: sessionIssueCenter) { center in
                    SessionListDetailTab(
                        backLabel: "All issues", repositoryPath: path,
                        canShowDetail: path != nil && center.scopedRepositoryPath == path && center.selected != nil
                    ) { open in
                        SessionIssuesSurface(center: center, repositoryPath: path, onSelect: open)
                    } detail: {
                        IssueDetailView(center: center, onOpenChat: openIssueChat, isInspector: true)
                    }
                })
        default:
            return AnyView(EmptyView())
        }
    }

    /// Voice runs while the Talk tab shows; leaving the tab ends it.
    func showInspectorWorkspaceSection(_ section: SessionInspector.Section?) {
        if section == .talk {
            if model.sessionActionsReady { selectSessionMode(.voice) }
        } else if sessionWorkspaceMode == .voice {
            selectSessionMode(.chat)
        }
    }

    /// An inactive split column's header actions target its saved session.
    func splitColumnControls(
        destination: QuickDestination, conversation: DockModel?, panes: SessionPaneStore,
        activate: @escaping () -> Void
    ) -> AnyView {
        let style = DockThemePalette(theme: dockThemeStore.selectedThemeID)
        // Bots shows each Bot's main chat, which can't be pinned, renamed or hidden.
        let session = fullscreenSurface == .bots ? nil : destination.session.map { indexedSession($0) ?? $0 }
        return AnyView(
            HStack(spacing: 4) {
                DockMenu {
                    if let session {
                        Button("Pop out conversation", icon: .arrowSquareOut) {
                            ConversationWindowStore.shared.open(SessionPaneDrag(session: session).destination)
                        }
                        let pinned = isWorkspaceSessionPinned(session)
                        Button(
                            pinned ? "Unpin conversation" : "Pin conversation", icon: pinned ? .pushPinSlash : .pushPin
                        ) {
                            Task { await workspaceModel.toggleSessionPinned(session, isPinned: pinned) }
                        }
                        .disabled(!workspaceModel.isHermesConnected)
                        Button("Rename…", icon: .pencilSimple) {
                            activate()
                            renameDraft = session.displayTitle
                            isRenamingSession = true
                        }
                        .disabled(!workspaceModel.isHermesConnected)
                        Button(
                            session.isHidden ? "Show in list" : "Hide from list",
                            icon: session.isHidden ? .eye : .eyeSlash
                        ) {
                            Task { @MainActor in
                                if await workspaceModel.setSessionHidden(session, hidden: !session.isHidden) {
                                    controlCenter.refreshProjectNavigation()
                                }
                            }
                        }
                        .disabled(!workspaceModel.isHermesConnected)
                        moveToProjectMenu(session, activate: activate)
                        Divider()
                    }
                    conversationRefreshMenuAction(conversation, panes: panes)
                    Button("Find in conversation", icon: .magnifyingGlass) {
                        activate()
                        isShowingMessageSearch = true
                    }
                } label: {
                    DockIcon(.dotsThree, size: DockLayout.toolbarIconSize, color: style.secondaryText)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .fixedSize()
                .help("Conversation actions")
                .accessibilityLabel("Conversation actions")
            }
            .fixedSize())
    }

    /// "Add/Move to project" for a conversation's header menu, listing every other project.
    @ViewBuilder
    func moveToProjectMenu(_ session: HermesSession, activate: @escaping () -> Void = {}) -> some View {
        let targets = SessionProjectMove.targets(
            projects: controlCenter.projects, excluding: session.id, control: controlCenter, store: workspaceStore)
        if !targets.isEmpty {
            let isBlocked =
                !model.sessionActionsReady || session.isWorking || model.movingSessionToProjectID != nil
                || (session.id == model.navigationSessionID && !model.canMoveSessionWorkspace)
            DockMenu(
                SessionProjectMove.currentProjectID(session.id, control: controlCenter, store: workspaceStore) == nil
                    ? "Add to project" : "Move to project",
                icon: .folderPlus
            ) {
                ForEach(targets) { target in
                    Button(target.title, icon: .folder) {
                        activate()
                        Task { @MainActor in
                            _ = await SessionProjectMove.perform(
                                session, to: target, model: model, control: controlCenter,
                                store: workspaceStore)
                        }
                    }
                }
            }
            .disabled(isBlocked)
        }
    }

    func sessionViewMenu(includesInspector: Bool, style: DockThemePalette) -> some View {
        conversationActionsMenu(style: style, isPending: sessionActionPending) {
            // A bot's main chat edits the bot too: its profile editor opens as a workspace tab.
            if openGroupRoom == nil,
                let bot = fullscreenSurface == .bots
                    ? botMode.botsByID[model.activeBotProfileID ?? ""] : model.workspaceChatBot(in: botMode.botsByID)
            {
                Button("Agent settings", icon: .gear) {
                    SessionMessageTabs.shared.open(.botSettings(bot), in: WorkspaceIdentity.session(model))
                    if !inspectorPanelIsVisible { toggleInspectorPanel() }
                }
                if fullscreenSurface == .bots, let drag = SessionPaneDrag(bot: bot) {
                    Button("Pop out conversation", icon: .arrowSquareOut) {
                        ConversationWindowStore.shared.open(drag.destination)
                    }
                }
                Divider()
            }
            // Bots shows each Bot's main chat, which can't be pinned, renamed or hidden.
            if fullscreenSurface != .bots, let session = currentSession {
                let pinned = isWorkspaceSessionPinned(session)
                sessionManagementRows(
                    pinned: pinned, hidden: session.isHidden, isReady: model.sessionActionsReady,
                    popOut: { ConversationWindowStore.shared.open(SessionPaneDrag(session: session).destination) },
                    pin: { Task { await workspaceModel.toggleSessionPinned(session, isPinned: pinned) } },
                    rename: {
                        renameDraft = session.displayTitle
                        isRenamingSession = true
                    },
                    toggleVisibility: {
                        Task { @MainActor in
                            if await workspaceModel.setSessionHidden(session, hidden: !session.isHidden) {
                                controlCenter.refreshProjectNavigation()
                            }
                        }
                    })
                moveToProjectMenu(session)
                Divider()
            }
            conversationRefreshMenuAction(model, panes: sessionPanes)
            if sessionWorkspaceMode == .chat {
                transcriptMenuActions(model)
            }
            if canShowWorkspaceActions {
                workspaceActionsMenu.help("Run or manage saved prompts, web links and terminal commands.")
            }
            workspaceMenuAction(included: includesInspector)
        }
        .alert("Rename conversation", isPresented: $isRenamingSession) {
            TextField("Title", text: $renameDraft)
            Button("Rename") {
                let title = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty, let session = currentSession, title != session.title else { return }
                Task { @MainActor in
                    guard await model.renameSession(session, title: title) else { return }
                    sessionPanes.retitle(session.id, to: title)
                    if model !== workspaceModel {
                        workspaceModel.invalidateRetainedHistory(profileID: session.profileID)
                        workspaceModel.loadSessions(quiet: true, reconcileHistory: true)
                    }
                    controlCenter.refreshProjectNavigation()
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    func scopedSessionViewMenu(_ scope: ScopedChatToolbar, includesInspector: Bool, style: DockThemePalette)
        -> some View
    {
        let conversation = scope.conversation
        let destination =
            scope.destination
            ?? conversation.flatMap { chat in
                chat.navigationSessionID.map {
                    QuickDestination(
                        profileID: chat.sessionProfileID ?? chat.profileScopeID, sessionID: $0,
                        title: chat.currentSessionTitle ?? "Session", gatewayID: chat.secondaryGatewaySettings?.id)
                }
            }
        func indexedRow() -> HermesSession? {
            destination?.session.flatMap { session in
                if let gateway = scope.gateway { return gateway.indexedChatSession(session) }
                return destination?.gatewayID == nil ? indexedSession(session) : nil
            }
        }
        let isReady = conversation?.sessionActionsReady == true
        let isEditable = fullscreenSurface != .bots && isReady
        return conversationActionsMenu(
            style: style,
            isPending: conversation?.renamingSessionID != nil
                || scope.gateway?.model.pinningSessionID != nil
                || scope.gateway?.model.updatingSessionVisibilityID != nil
        ) {
            ScopedSessionMenuContent {
                if let destination, let owner = scope.panes.owner(of: destination) {
                    let row = indexedRow()
                    let editsSession = fullscreenSurface != .bots
                    sessionManagementRows(
                        pinned: editsSession ? row?.isPinned : nil,
                        hidden: editsSession ? row?.isHidden : nil, isReady: isEditable,
                        popOut: { popOut(destination, from: scope.panes) },
                        pin: {
                            guard let row else { return }
                            Task {
                                if await owner.toggleSessionPinned(row, isPinned: row.isPinned) {
                                    scope.gateway?.refresh()
                                }
                            }
                        },
                        rename: editsSession
                            ? {
                                guard let conversation, let session = row ?? destination.session else { return }
                                renameSessionScope = WorkspaceIdentity.session(conversation)
                                renameDraft = conversation.currentSessionTitle ?? session.displayTitle
                                isRenamingSession = true
                            } : nil,
                        toggleVisibility: {
                            guard let row else { return }
                            Task {
                                guard await owner.setSessionHidden(row, hidden: !row.isHidden) else { return }
                                if let gateway = scope.gateway {
                                    gateway.refresh()
                                } else {
                                    controlCenter.refreshProjectNavigation()
                                }
                            }
                        })
                    if editsSession, let conversation, let gateway = scope.gateway,
                        let session = row ?? destination.session
                    {
                        gatewayProjectMenu(session, conversation: conversation, gateway: gateway)
                    }
                    Divider()
                }
            }
            conversationRefreshMenuAction(conversation, panes: scope.panes)
            if let conversation { transcriptMenuActions(conversation) }
            workspaceMenuAction(included: includesInspector)
        }
        .alert("Rename conversation", isPresented: $isRenamingSession) {
            TextField("Title", text: $renameDraft)
            Button("Rename") {
                let title = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let conversation, let destination, let session = indexedRow() ?? destination.session,
                    renameSessionScope == WorkspaceIdentity.session(conversation),
                    session.id == conversation.navigationSessionID, !title.isEmpty, title != session.title
                else { return }
                Task { @MainActor in
                    guard await conversation.renameSession(session, title: title) else { return }
                    if let id = destination.paneID {
                        scope.panes.retitle(id, to: title)
                        scope.gateway?.panes.retitle(id, to: title)
                    }
                    if let gateway = scope.gateway {
                        gateway.refresh()
                    } else {
                        controlCenter.refreshProjectNavigation()
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder
    private func gatewayProjectMenu(
        _ session: HermesSession, conversation: DockModel, gateway: SecondaryGatewayWorkspace
    ) -> some View {
        let currentPath = conversation.sessionWorkspace?.cwd
        let currentProject = gateway.project(for: session)
        let profile = session.profileID ?? conversation.sessionProfileID ?? "default"
        let projects = gateway.projects.filter {
            $0.profileID == profile && $0.name.hasPrefix("/") && $0.name != currentPath
                && $0.id != currentProject?.id
        }
        if !projects.isEmpty {
            DockMenu(currentProject == nil ? "Add to project" : "Move to project", icon: .folderPlus) {
                ForEach(projects) { project in
                    Button(SessionNavSidebarSnapshot.projectDisplayName(project.name), icon: .folder) {
                        Task {
                            if await conversation.moveSessionToProject(session, path: project.name) {
                                gateway.refresh()
                            }
                        }
                    }
                }
            }
            .disabled(!conversation.sessionActionsReady || !conversation.canMoveSessionWorkspace || session.isWorking)
        }
    }

    @ViewBuilder
    private func sessionManagementRows(
        pinned: Bool?, hidden: Bool?, isReady: Bool, popOut: @escaping () -> Void,
        pin: @escaping () -> Void, rename: (() -> Void)?, toggleVisibility: @escaping () -> Void
    ) -> some View {
        Button("Pop out conversation", icon: .arrowSquareOut, action: popOut)
        if let pinned {
            Button(
                pinned ? "Unpin conversation" : "Pin conversation", icon: pinned ? .pushPinSlash : .pushPin,
                action: pin
            )
            .disabled(!isReady)
        }
        if let rename { Button("Rename…", icon: .pencilSimple, action: rename).disabled(!isReady) }
        if let hidden {
            Button(
                hidden ? "Show in list" : "Hide from list", icon: hidden ? .eye : .eyeSlash,
                action: toggleVisibility
            )
            .disabled(!isReady)
        }
    }

    func conversationRefreshMenuAction(_ conversation: DockModel?, panes: SessionPaneStore) -> some View {
        let owner = conversation?.composerDraftKey
        let generation = conversation?.sessionResumeGeneration
        func canRefresh(_ chat: DockModel) -> Bool {
            chat.sessionID != nil && !chat.isRestoringSession && chat.interruptState != .requesting
                && !chat.isResolvingLostTurn
        }
        return Button("Refresh conversation", icon: .arrowClockwise) {
            Task {
                guard let conversation, conversation.composerDraftKey == owner,
                    conversation.sessionResumeGeneration == generation, canRefresh(conversation)
                else { return }
                if conversation.sessionTranscriptLoadState.failureMessage != nil,
                    let panel = panes.panels.first(where: {
                        !$0.usesWorkspaceConversation && $0.chat.conversation === conversation
                    })
                {
                    panes.retry(panel.id)
                } else {
                    await conversation.refreshCurrentSession()
                }
            }
        }
        .disabled(conversation.map(canRefresh) != true)
    }

    private func jumpToDecision() {
        let snapshot = SessionNavSidebarModel.shared(
            model: workspaceModel, control: controlCenter, store: workspaceStore
        ).snapshot
        let sessions = snapshot.inputs.sessions.filter(\.appearsInSessionList)
        let statuses = SidebarSessionStatusResolver.statuses(
            for: sessions, snapshot: snapshot, seenStore: sidebarSessionSeenStore,
            fallbackProfileID: workspaceModel.profileScopeID)
        let ids = sessions.filter { statuses[$0.id]?.requiresInput == true }.map(\.id)
        if let id = reviewStep(ids, current: model.sessionID, forward: true), id != model.sessionID,
            let target = sessions.first(where: { $0.id == id })
        {
            openSessionInWorkspace(target)
        }
    }

    @ViewBuilder
    private func transcriptMenuActions(_ conversation: DockModel) -> some View {
        Button("Copy concise transcript", icon: .copy) {
            let text = conversation.messages.compactMap { message -> String? in
                guard message.systemEvent == nil, message.kanbanNotice == nil, message.hasBodyText,
                    message.role == .user || message.role == .hermes
                else { return nil }
                let user = message.role == .user
                let body = user ? GenerativeUIIntegration.displayUserText(message.text) : message.text
                return (user ? "You: " : "Herm: ") + body
            }.joined(separator: "\n\n")
            if !text.isEmpty {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        }
        .help("Copy messages from you and Herm without tool output or system events.")
        Button("Attach latest screenshot", icon: .camera) {
            let session = WorkspaceIdentity.terminalSession(conversation)
            Task {
                let file = await Task.detached(priority: .userInitiated) { latestScreenshot() }.value
                guard session == WorkspaceIdentity.terminalSession(conversation) else { return }
                if let file {
                    conversation.stageImageFile(at: file)
                } else {
                    conversation.reportAttachmentError("No screenshot found in the macOS screenshot folder.")
                }
            }
        }
        .help("Attach the latest macOS screenshot to your draft without sending it.")
        Button("Previous pane", icon: .arrowUUpLeft) { commandPanes.togglePreviousPanel() }
            .help("Switch back to the pane you last used.")
        if conversation === model, commandPanes.commandGatewayID == nil {
            Button("Next pending decision", icon: .arrowRight) { jumpToDecision() }
                .help("Open the next conversation waiting for your input.")
            Button("Send and next decision", icon: .paperPlaneTilt) {
                guard !conversation.isSending, conversation.composer.peerBotMention == nil,
                    conversation.approvalDetails == nil, conversation.activeClarification == nil,
                    let id = conversation.sessionID
                else { return }
                conversation.send(onSubmission: { error in
                    guard error == nil, conversation.sessionID == id, commandPanes.commandConversation === conversation
                    else { return }
                    jumpToDecision()
                })
            }
            .help("Send your draft, then switch to the next conversation waiting for input.")
            .disabled(
                conversation.isSending || conversation.draft.isEmpty || conversation.approvalDetails != nil
                    || conversation.activeClarification != nil || conversation.composer.peerBotMention != nil)
        }
        Button(isShowingMessageSearch ? "Close message search" : "Find in conversation", icon: .magnifyingGlass) {
            isShowingMessageSearch.toggle()
        }
        if conversation.hasNavigatorMessages {
            Button("Pinned messages", icon: .pushPin) { isShowingMessagePins.toggle() }
        }
    }

    @ViewBuilder
    private func workspaceMenuAction(included: Bool) -> some View {
        if included {
            Button(
                inspectorPanelIsVisible ? "Hide workspace" : "Show workspace", icon: .sidebarSimple,
                action: toggleInspectorPanel)
        }
    }

    private func conversationActionsMenu<Content: View>(
        style: DockThemePalette, isPending: Bool, @ViewBuilder content: () -> Content
    ) -> some View {
        DockMenu(content: content) {
            DockIcon(
                .dotsThree, size: DockLayout.toolbarIconSize,
                color: isSessionMenuHovering ? style.primaryText : style.secondaryText
            )
            .opacity(isPending ? 0 : 1)
            .overlay { if isPending { DockLoadingIndicator().controlSize(.mini) } }
            .frame(width: 28, height: 28)
            .background(
                RoundedRectangle(cornerRadius: DockLayout.controlRadius - 1, style: .continuous)
                    .fill(isSessionMenuHovering ? style.surface4.opacity(0.7) : .clear)
            )
            .contentShape(Rectangle())
        }
        .onHover { isSessionMenuHovering = $0 }
        .help("Conversation actions")
        .accessibilityLabel("Conversation actions")
    }

    private var sessionActionPending: Bool {
        guard let id = model.navigationSessionID else { return false }
        return workspaceModel.pinningSessionID == id || model.renamingSessionID == id
            || workspaceModel.updatingSessionVisibilityID == id || workspaceModel.deletingSessionID == id
    }

    /// The open conversation as a session row, so list actions can target it.
    var currentSession: HermesSession? {
        guard let id = model.navigationSessionID else { return nil }
        let session = HermesSession(
            id: id, profileID: model.sessionProfileID, title: model.currentSessionTitle ?? "",
            preview: "", startedAt: nil, messageCount: 0, source: HermesFeatureIDs.sessionSource)
        return indexedSession(session) ?? session
    }

    private func indexedSession(_ session: HermesSession) -> HermesSession? {
        let scope = workspaceModel.profileScopeID
        let key = ProfileScopedID(profileID: session.profileID ?? scope, resourceID: session.id)
        if let row = workspaceModel.sessions.first(where: {
            $0.id == session.id && ProfileScopedID(profileID: $0.profileID ?? scope, resourceID: $0.id) == key
        }) {
            return row
        }
        switch workspaceModel.allBotSessionsState {
        case .ready(let rows), .stale(let rows, _): return rows.first { $0.scopedID == key }
        case .loading, .empty, .unavailable, .failed: return nil
        }
    }

    private func isWorkspaceSessionPinned(_ session: HermesSession) -> Bool {
        workspaceModel.isAllProfileSessionPinned(session)
    }

    func selectSessionMode(_ mode: SessionWorkspaceMode) {
        guard (mode != .pullRequests && mode != .issues) || sessionGitHubTabsAvailable else { return }
        guard mode != sessionWorkspaceMode else { return }
        withAnimation(.dockEase(duration: 0.2)) {
            sessionWorkspaceMode = mode
        }
        if mode.usesContextPreview {
            ensureInspectorPanelVisible()
        }
    }

    func ensureInspectorPanelVisible() {
        if isFullscreen {
            isMissionInspectorVisible = true
        } else if isNarrowLayout {
            if gatewayChatWorkspace == nil, sessionWorkspaceMode == .explorer { return }
            isNarrowControlVisible = true
        } else {
            isWorkspaceManuallyExpanded = true
        }
    }

    func refreshSessionWorkflow() async {
        await developerWorkflow.refresh(preferences: repositoryPreferences, control: controlCenter)
    }

    func refreshSessionRailChanges() async {
        guard let path = activeSessionRepositoryScope?.repositoryPath else { return }
        if developerWorkflow.repository.path == path {
            await refreshSessionWorkflow()
        } else {
            await developerWorkflow.setActiveRepository(
                path: path, preferences: repositoryPreferences, control: controlCenter)
        }
    }

    func showSessionRailInspector(
        _ section: SessionInspector.Section, browserTabID: UUID? = nil, conversation: DockModel? = nil
    ) {
        inspectorScope = .session
        sessionInspectorTabRequest = .init(
            session: WorkspaceIdentity.session(conversation ?? model), section: section, browserTabID: browserTabID)
        ensureInspectorPanelVisible()
    }

    func selectChangeFile(_ file: RepositoryFileChange) {
        guard let scope = activeSessionRepositoryScope else { return }
        let requestID = UUID()
        sourceControlRequestID = requestID
        selectedChange = ScopedRepositoryChange(scope: scope, file: file)
        selectedChangeDiff = nil
        isLoadingChangeDiff = true
        Task {
            let diff = await RepositoryService.diff(path: scope.repositoryPath, file: file)
            guard sourceControlRequestID == requestID,
                activeSessionRepositoryScope == scope,
                selectedChange?.file.id == file.id
            else { return }
            selectedChangeDiff = diff
            isLoadingChangeDiff = false
        }
    }

    /// The session inspector's tab strip carries its own collapse toggle.
    var inspectorHasOwnToggle: Bool {
        inspectorPanelIsVisible && !isNarrowLayout
            && (gatewayChatWorkspace != nil || (!sessionWorkspaceMode.usesContextPreview && inspectorScope == .session))
    }

    var inspectorPanelIsVisible: Bool {
        isFullscreen ? isMissionInspectorVisible : isWorkspaceVisibleForLayout
    }

    /// Maximizing fills the workspace with the whole inspector panel, whatever it shows.
    /// Split columns host the inspector inside a column, so they keep the side-by-side layout.
    var isInspectorMaximizedForLayout: Bool {
        isInspectorMaximized && !isNarrowLayout && isInspectorVisibleForDesktopWorkspace && !isGlobalSurfaceActive
            && (gatewayChatWorkspace?.panes ?? sessionPanes).panels.count <= 1
    }

    func toggleInspectorMaximized() {
        withAnimation(reduceMotion ? nil : .dockEase(duration: 0.2)) { isInspectorMaximized.toggle() }
    }

    func toggleInspectorPanel() {
        isInspectorMaximized = false
        if isFullscreen {
            isMissionInspectorVisible.toggle()
        } else if isNarrowLayout {
            isNarrowControlVisible.toggle()
        } else {
            isWorkspaceManuallyExpanded.toggle()
        }
    }

    func toggleFullscreen() {
        onFullscreenToggle()
    }

    func applyFullscreen(_ fullscreen: Bool) {
        guard fullscreen != isFullscreen else { return }
        // Fullscreen changes only the host window and available layout space.
        // It must not select a different workspace, inspector scope, or
        // session surface: those are user-owned presentation state.
        let preservedInspectorVisibility = inspectorPanelIsVisible
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            isFullscreen = fullscreen
            if isFullscreen {
                isNarrowLayout = false
                isMissionInspectorVisible = preservedInspectorVisibility
            } else {
                synchronizePanelLayout()
                if isNarrowLayout {
                    isNarrowControlVisible = preservedInspectorVisibility
                } else {
                    isWorkspaceManuallyExpanded = preservedInspectorVisibility
                }
            }
        }
    }

    var sessionModelDisplayName: String {
        if let id = model.sessionModelOptionID,
            let option = model.runtimeModelOptions.first(where: { $0.id == id })
        {
            return option.displayName
        }
        if let value = model.sessionModelValue, !value.isEmpty {
            return value
        }
        let runtime = model.runtimeConfiguration
        if let provider = runtime?.provider, let modelName = runtime?.model {
            return "\(provider)  /  \(modelName)"
        }
        return "LOADING…"
    }

    private var sessionModelDisplayProvider: String? {
        if let id = model.sessionModelOptionID, let separator = id.firstIndex(of: "|") {
            let provider = String(id[..<separator])
            let name = String(id[id.index(after: separator)...])
            if HermesModelOption(provider: provider, model: name).displayName == sessionModelDisplayName {
                return provider
            }
        }
        if model.sessionModelValue?.isEmpty != false { return model.runtimeConfiguration?.provider }
        return nil
    }

    var sessionReasoningDisplayName: String {
        let reasoning =
            model.sessionID == nil
            ? (model.draftReasoningVariant ?? model.defaultReasoningVariant)
            : model.sessionReasoningVariant
        return reasoning?.displayName ?? "LOADING…"
    }

    var selectedModelOptionID: String? {
        if let id = model.sessionModelOptionID { return id }
        if model.sessionID == nil, let id = model.defaultModelOptionID { return id }
        guard model.sessionID == nil, let provider = model.runtimeConfiguration?.provider,
            let modelName = model.runtimeConfiguration?.model
        else { return nil }
        return HermesModelOption(provider: provider, model: modelName).id
    }

    var configurationScopeLabel: String {
        model.sessionID == nil ? "new chats" : "this session"
    }

    /// A single, divider-led rail keeps the two session settings scannable as
    /// one piece of context instead of presenting competing controls.
    @ViewBuilder
    var sessionConfigurationRow: some View {
        HStack(spacing: 0) {
            DockMenu {
                if model.runtimeModelOptions.isEmpty {
                    Text("Loading model catalog…")
                } else {
                    ForEach(model.runtimeModelOptions) { option in
                        Button {
                            model.updateSessionModel(option)
                        } label: {
                            HStack {
                                ProviderLabel(option)
                                if option.id == selectedModelOptionID {
                                    Ph.check.image()
                                }
                            }
                        }
                    }
                }
            } label: {
                sessionConfigurationLabel(
                    icon: .cpu,
                    title: "MODEL",
                    value: sessionModelDisplayName,
                    provider: sessionModelDisplayProvider,
                    truncatesValue: true
                )
            }
            .buttonStyle(.dockHover)
            .disabled(model.isUpdatingSessionModel || model.isUpdatingSessionReasoning)
            .help("Change the model for \(configurationScopeLabel)")
            .accessibilityLabel("Model for \(configurationScopeLabel): \(sessionModelDisplayName)")

            Color.dockBorderLight
                .frame(width: 0.5, height: 24)

            ComposerEffortPicker(
                model: model, modelID: selectedModelOptionID, selection: model.reasoningVariantSelection
            ) {
                status in
                sessionConfigurationLabel(
                    icon: .brain,
                    title: "EFFORT",
                    value: status
                )
            }
        }
        .foregroundStyle(Color.dockPrimaryText)
        .background(
            RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous).dockSurfaceFill(
                Color.dockSurface4)
        )
        .clipShape(RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous)
                .stroke(Color.dockBorder, lineWidth: 0.5)
        }
    }

    func sessionConfigurationLabel(
        icon: Ph,
        title: String,
        value: String,
        provider: String? = nil,
        truncatesValue: Bool = false
    ) -> some View {
        HStack(spacing: 7) {
            DockIcon(icon)
                .dockFont(.body, weight: .semibold)
                .foregroundStyle(Color.dockAccent)

            Text(title)
                .dockFont(.body, weight: .semibold)
                .tracking(0.6)
                .foregroundStyle(Color.dockSecondaryText)

            ProviderLabel(provider, title: value)
                .dockFont(.body, weight: .medium)
                .lineLimit(1)
                .truncationMode(truncatesValue ? .middle : .tail)
                .layoutPriority(1)

            DockIcon(.caretDown)
                .dockFont(.compactStatus, weight: .bold)
                .foregroundStyle(Color.dockSecondaryText)
        }
        .dockPadding(.horizontal, 10)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    var sessionPicker: some View {
        VStack(alignment: .leading, spacing: 0) {
            sessionList
            if UserDefaults.standard.object(forKey: OnDeviceAssist.nameSessionsKey) as? Bool ?? true {
                OnDeviceAssistNotice(
                    text: "Automatic titles use Apple Intelligence",
                    help: OnDeviceAssist.sessionTitleHelp
                )
                .dockPadding(8)
            }
        }
        .background(Color.dockCanvas)
        .clipShape(RoundedRectangle(cornerRadius: DockLayout.paneRadius + 2, style: .continuous))
    }

    var sessionList: some View {
        SessionPickerSnapshotReader(
            sidebar: .shared(model: workspaceModel, control: controlCenter, store: workspaceStore)
        ) { snapshot in
            sessionList(snapshot: snapshot)
        }
    }

    private func sessionList(snapshot: SessionNavSidebarSnapshot) -> some View {
        let style = DockThemePalette(theme: dockThemeStore.selectedThemeID)
        let recent = snapshot.inputs.sessions.filter(\.appearsInSessionList)
        let sessions = filteredPickerSessions(recent)
        // Same resolver and seen state as the rail, so both show the same marks.
        let statuses = SidebarSessionStatusResolver.statuses(
            for: sessions,
            snapshot: snapshot,
            seenStore: sidebarSessionSeenStore,
            fallbackProfileID: workspaceModel.profileScopeID
        )
        return VStack(alignment: .leading, spacing: 4) {
            DockSectionHeader(
                title: "Recents",
                count: recent.isEmpty ? nil : recent.count,
                style: style, titleRole: .navigation
            ) {
                DockIconButton(
                    icon: .arrowsClockwise,
                    label: "Refresh conversations",
                    isBusy: workspaceModel.isLoadingSessions,
                    size: 24,
                    style: style
                ) { workspaceModel.loadSessions(reconcileHistory: true) }
            }
            .dockPadding(.horizontal, 6)
            .dockPadding(.top, 8)

            if !recent.isEmpty {
                DockSearchField(placeholder: "Search conversations", text: $sessionPickerQuery)
                    .dockPadding(.horizontal, 12)
                    .dockPadding(.bottom, 4)
            }

            if recent.isEmpty && snapshot.inputs.isLoadingSessions {
                DockLoadingState(title: "Loading conversations…", minHeight: 80)
            } else if sessions.isEmpty {
                Text(
                    recent.isEmpty
                        ? "No saved conversations" : "No conversations match “\(sessionPickerQuery)”"
                )
                .dockFont(.body)
                .foregroundStyle(style.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .dockPadding(.horizontal, 16)
                .dockPadding(.vertical, 8)
                Spacer(minLength: 0)
            } else {
                List {
                    ForEach(sessions) { session in
                        SessionNavSidebarSessionRow(
                            session: session,
                            selectedSessionID: model.navigationSessionID,
                            sessionStatus: statuses[session.id] ?? .none,
                            style: style,
                            repositoryName: conversationProjectName(for: session),
                            repositoryPath: conversationProjectPath(for: session),
                            isPinned: isWorkspaceSessionPinned(session),
                            isActive: session.id == model.sessionID,
                            isDeleting: workspaceModel.deletingSessionID == session.id,
                            isUpdatingVisibility: workspaceModel.updatingSessionVisibilityID == session.id,
                            isRenaming: workspaceModel.renamingSessionID == session.id,
                            onSelect: { selected in
                                openSessionInWorkspace(selected)
                            },
                            onTogglePin: { selected in
                                Task {
                                    await workspaceModel.toggleSessionPinned(
                                        selected, isPinned: isWorkspaceSessionPinned(selected))
                                }
                            },
                            onRename: { selected, title in
                                let succeeded = await workspaceModel.renameSession(selected, title: title)
                                if succeeded {
                                    sessionPanes.retitle(selected.id, to: title)
                                    controlCenter.refreshProjectNavigation()
                                }
                                return succeeded
                            },
                            onToggleHidden: { selected, hidden in
                                let succeeded = await workspaceModel.setSessionHidden(selected, hidden: hidden)
                                if succeeded { controlCenter.refreshProjectNavigation() }
                                return succeeded
                            },
                            onRequestDelete: { selected in
                                guard workspaceModel.deletingSessionID == nil else { return }
                                sessionPendingDeletion = selected
                            },
                            isPinning: workspaceModel.pinningSessionID == session.id,
                            projectTargets: SessionProjectMove.targets(
                                projects: controlCenter.projects, excluding: session.id, control: controlCenter,
                                store: workspaceStore),
                            isInProject: SessionProjectMove.currentProjectID(
                                session.id, control: controlCenter, store: workspaceStore) != nil,
                            isMovingSession: model.movingSessionToProjectID != nil,
                            onAddToProject: { selected, target in
                                Task { @MainActor in
                                    _ = await SessionProjectMove.perform(
                                        selected, to: target, model: model, control: controlCenter,
                                        store: workspaceStore)
                                }
                            },
                            isShownInPane: SessionPaneStore.shared.shownSessionIDs.contains(session.id)
                        )
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .listRowInsets(
                            EdgeInsets(
                                top: DockSidebarListMetrics.listRowInset, leading: DockSidebarListMetrics.listInset,
                                bottom: DockSidebarListMetrics.listRowInset,
                                trailing: DockSidebarListMetrics.listInset))
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .dockPadding(.bottom, 6)
            }
        }
    }

    private func filteredPickerSessions(_ recent: [HermesSession]) -> [HermesSession] {
        let query = sessionPickerQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return recent }
        return recent.filter { session in
            [session.displayTitle, session.displayPreview, conversationProjectName(for: session)]
                .contains { $0?.localizedCaseInsensitiveContains(query) == true }
        }
    }

    func conversationProjectName(for session: HermesSession) -> String? {
        guard let path = conversationProjectPath(for: session) else { return nil }
        let name = URL(fileURLWithPath: path).lastPathComponent
        return name.isEmpty ? path : name
    }

    private func conversationProjectPath(for session: HermesSession) -> String? {
        guard let project = controlCenter.project(forSessionID: session.id),
            !project.name.isEmpty,
            project.name != "__no_project__"
        else {
            return nil
        }

        return project.name
    }

}

private struct SessionPickerSnapshotReader<Content: View>: View {
    @ObservedObject var sidebar: SessionNavSidebarModel
    @ViewBuilder let content: (SessionNavSidebarSnapshot) -> Content

    var body: some View { content(sidebar.snapshot) }
}

/// The gateway inventory is only read when the conversation menu is mounted.
private struct ScopedSessionMenuContent<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}
