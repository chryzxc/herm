import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct DockPanelSurfaceShape: Shape {
    let isEdgeAttached: Bool
    let cornerRadius: CGFloat
    var edgeSide: EdgeDockSide = .right

    func path(in rect: CGRect) -> Path {
        if isEdgeAttached { return EdgeNotchShape(side: edgeSide).path(in: rect) }
        return RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).path(in: rect)
    }
}

/// Canonical owner for session workspace presentation state. A document or
/// diff is valid only while both the session and its resolved repository path
/// still match this scope.
struct SessionRepositoryScope: Equatable {
    let sessionID: String
    let repositoryPath: String

    var identity: String { "\(sessionID):\(repositoryPath)" }

    func containsGitRepository(_ snapshot: RepositorySnapshot) -> Bool {
        snapshot.isGitRepository && snapshot.path == RepositorySnapshot.stableID(path: repositoryPath)
    }
}

struct SessionRepositoryPathCache: Equatable {
    let workspace: String
    let path: String

    func path(for workspace: String) -> String? { self.workspace == workspace ? path : nil }
}

struct ScopedRepositoryDocument: Equatable {
    let scope: SessionRepositoryScope
    let document: RepositoryFileDocument
}

struct ScopedRepositoryChange: Equatable {
    let scope: SessionRepositoryScope
    let file: RepositoryFileChange
}

struct ConversationScrollAnchor: Equatable {
    let messageID: UUID
    var offset: CGFloat

    mutating func recordUserScroll(delta: CGFloat) { offset -= delta }

    func correction(rowMinY: CGFloat, visibleTop: CGFloat) -> CGFloat {
        rowMinY - visibleTop - offset
    }
}

struct DockPopover: View {
    @AppStorage(DockWorkspaceScale.preferenceKey) private var textSize = DockWorkspaceScale.defaultTextSize
    @StateObject var expandedReviewRouter = ExpandedReviewRouter()
    @StateObject var hostPresentation = DockHostPresentation()
    @State private var recordingHost = DockMotionRecordingHost("workspace.tick")
    @StateObject var commandPalettePresentation = DockActionPalettePresentation()
    @State var paletteOrigin = WorkspaceFocusReturn()
    @AppStorage("workspace.actions.v1") var actionData = Data()
    @State var editingAction: WorkspaceAction?
    @State var pendingRun: (WorkspaceAction, RichHostActionRouter.TerminalAction)?
    @State var lastActionResult: (id: UUID, status: String)?
    let actionPrompts = QuickDraftStore.shared
    @State private var isShowingShortcutList = false
    @State private var presentationHostID = UUID()
    let workspaceModel: DockModel
    @State private var focusedPaneModel: DockModel? = nil
    var model: DockModel { focusedPaneModel ?? workspaceModel }
    @State var modelPresentationRevision = 0
    /// Background changes redraw every pane, so they wait out a scroll. One hold per
    /// revision: a hold keeps only its first pending update.
    @State private var modelRedrawHold = DockScrollRedrawHold()
    @State private var controlRedrawHold = DockScrollRedrawHold()
    @State private var workflowRedrawHold = DockScrollRedrawHold()
    @ObservedObject var panelPresentation: DockPanelPresentation
    let controlCenter: ControlCenterModel
    @ObservedObject var botMode: BotModeModel
    @State var controlPresentationRevision = 0
    /// Read-only screen capacity. Layout decisions must never resize the live
    /// panel while they are merely determining whether desktop content fits.
    var availableWorkspaceWidth: () -> CGFloat = { .greatestFiniteMagnitude }
    var onWorkspaceWidthChange: (CGFloat) -> CGFloat = { $0 }
    var onClose: () -> Void = {}
    var onOpenSettings: () -> Void = {}
    var onFullscreenToggle: () -> Void = {}
    /// Floating panel: open the docked window. Docked window: return to floating.
    var onOpenWindow: (() -> Void)?
    /// The native window supplies its own frame, so drop the rounded surface.
    var usesWindowChrome = false
    var presentsStartup = false
    @State var isShowingMessageSearch = false
    @State var isShowingMessagePins = false
    @State var pinnedMessageJumpID: UUID?
    @State var sessionRailReplyRequest = 0
    @State var isSessionIdentityHovering = false
    @State var sessionPickerQuery = ""
    let sidebarSessionSeenStore = SidebarSessionSeenStore.shared
    /// Read-only handle; `SessionPaneRow` observes the panes so this view does not re-render for them.
    var sessionPanes: SessionPaneStore { .shared }
    @State var isSessionMenuHovering = false
    @State var showsSessionRailInChats = true
    @State var showsSessionRailInBots = false
    /// Chats shows the session rail by default; Bots keeps it hidden until toggled.
    var isSessionRailVisible: Bool {
        get { fullscreenSurface == .bots ? showsSessionRailInBots : showsSessionRailInChats }
        nonmutating set {
            if fullscreenSurface == .bots {
                showsSessionRailInBots = newValue
            } else {
                showsSessionRailInChats = newValue
            }
        }
    }
    @State var isRenamingSession = false
    @State var renameDraft = ""
    @State var renameSessionScope: String?
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State var conversationPerformance = ConversationPerformanceMonitor()
    @State var isWorkspaceManuallyExpanded = false
    /// The inspector fills the workspace; the chat floats at the bottom right.
    @State var isInspectorMaximized = false
    @State var isNarrowLayout = false
    @State var isNarrowControlVisible = true
    @State var selectedChatImage: ChatImagePreview?
    let filePreview = FilePreviewCenter.shared
    @StateObject var speechInput = SpeechInput()
    @StateObject var voiceOutput = VoiceOutput()
    var micLevelMeter: MicLevelMeter { model.voiceMic }
    /// Not observed here: the transcript source subscribes to its pending
    /// actions, so a copy or reaction click no longer rebuilds every pane.
    @State var messageActionState = ConversationMessageActionState()
    let workspaceStore = WorkspaceStore.shared
    let agentUpdateService = HermesUpdateService.shared
    /// Not observed here: panes that show workflow state observe it themselves,
    /// and the root redraws only on `rootPresentationChanges`.
    var developerWorkflow: DeveloperWorkflowModel { .shared }
    @State var workflowPresentationRevision = 0
    // The shell routes commands. Pages and previews observe their own models.
    @State var pullRequestCenter = PullRequestCenterModel(details: .shared)
    /// The footer observes its own updates. The workspace only routes commands to it.
    @State var statusModel = WorkspaceStatusModel()
    @State var issueCenter = IssueCenterModel()
    @State var githubRepositories = GitHubRepositoriesModel()
    @State var gitHubInspector = GitHubInspectorStore()
    @State var pullRequestChatLinks = PullRequestChatLinkStore()
    @State var gitHubSelectionRevision = 0
    @State var chatContextRouter = ChatContextRouter()
    /// Not observed here: the root only passes it to refreshes, and pin or
    /// collapse changes otherwise redrew every pane.
    var repositoryPreferences: CommandCenterPreferencesStore { .shared }
    @ObservedObject var dockThemeStore = DockThemeStore.shared
    @StateObject var sessionNavNavigation = SessionNavigationState()
    /// Registers this workspace's way of leaving a conversation that detaches into a window.
    @State var conversationWindowHandlerID = UUID()
    @State var issueChatInsetSessionID: String?
    @State var pendingIssueChatInsets = false
    @State var sessionWorkspaceMode: SessionWorkspaceMode = .chat
    @State var suppressNextVoiceResponse = false
    /// Full voice mode: the voice stage covers the navigation and inspector.
    @State var isVoiceImmersive = false
    @State var sessionPendingDeletion: HermesSession?
    // These selections are owned by the active session/repository scope. The
    // request IDs invalidate completions from an older scope or selection.
    @State var explorerSelection: ScopedRepositoryDocument?
    @State var explorerNavigatorWidth: CGFloat = ExplorerWorkspaceMetrics.initialNavigatorWidth
    @State var selectedChange: ScopedRepositoryChange?
    @State var selectedChangeDiff: RepositoryDiff?
    @State var isLoadingChangeDiff = false
    @State var sourceControlRequestID = UUID()
    @State var sessionPullRequestCenter = PullRequestCenterModel(details: .shared)
    @State var sessionIssueCenter = IssueCenterModel()
    // A restored/active conversation is the primary workspace at launch, so
    // the right pane should open on its session context rather than Today.
    @State var inspectorScope: InspectorScope = .session
    @State var sessionInspectorTabRequest: SessionInspector.TabRequest?
    /// Cached project/repo folder name for the active session.
    /// Only updated when a non-nil value is resolved — never cleared on transient
    /// refresh-cycle gaps where projectIDBySessionID is momentarily empty.
    @State var cachedProjectName: String? = nil
    @State var cachedSessionRepository: SessionRepositoryPathCache? = nil
    @State var lastSessionTitleAtIdentityChange: String?
    @State var isFullscreen = false
    @State var isMissionInspectorVisible = false
    @ObservedObject var gatewayWorkspaces = GatewayWorkspaces.shared
    @State var gatewaySessionSelection: GatewaySessionReference?
    @State var groupedGatewayID: String?
    @State var taskGatewayID: String?
    @State var taskGatewayInitialScope: TaskScope = .all
    @State var gatewayPageSelection: String?

    enum FullscreenSurface: Equatable {
        case conversation, pullRequests, issues, chatGrid
        case gatewayChat(String)
        case global
        case artifacts
        /// A Desktop plugin page, by plugin id.
        case plugin(String)
        case bots
    }
    @AppStorage(ChatViewSettings.gridViewKey) var prefersChatGrid = false
    @State var fullscreenSurface: FullscreenSurface =
        UserDefaults.standard.bool(forKey: ChatViewSettings.gridViewKey) ? .chatGrid : .conversation
    @State var fullscreenGlobalTab: ControlTab = .kanban
    @State var navHistory = NavigationHistory()

    enum SessionWorkspaceMode: CaseIterable, Identifiable {
        case chat
        case voice
        case explorer
        case sourceControl
        case pullRequests
        case issues

        /// Modes that render inside a split column; the rest take the whole workspace.
        var isColumnMode: Bool { self == .chat || self == .voice || self == .pullRequests || self == .issues }

        var id: Self { self }

        var label: String {
            switch self {
            case .chat: "Chat"
            case .voice: "Talk"
            case .explorer: "Explorer"
            case .sourceControl: "Source Control"
            case .pullRequests: "Pull Requests"
            case .issues: "Issues"
            }
        }

        var icon: Ph {
            switch self {
            case .chat: .chatText
            case .voice: .waveform
            case .explorer: .folder
            case .sourceControl: .gitBranch
            case .pullRequests: .gitPullRequest
            case .issues: .circleDashed
            }
        }

        var help: String {
            switch self {
            case .chat: "Text conversation"
            case .voice: "Voice conversation"
            case .explorer: "Browse this session's project files"
            case .sourceControl: "Review this session's repository changes"
            case .pullRequests: "Pull requests for this session's repository"
            case .issues: "Issues for this session's repository"
            }
        }

        /// Whether the inspector renders the selected center content's preview.
        var usesContextPreview: Bool {
            switch self {
            case .explorer, .sourceControl, .pullRequests, .issues: true
            case .chat, .voice: false
            }
        }
    }

    enum InspectorScope: String, CaseIterable, Identifiable {
        case global = "Global"
        case session = "Session"
        case artifacts = "Artifacts"

        var id: Self { self }

        var icon: Ph {
            switch self {
            case .global: .squaresFour
            case .session: .chats
            case .artifacts: .files
            }
        }
    }

    enum QuickPrompt: CaseIterable, Identifiable {
        case reminder, notes, research, summarize, automation, review, email, message, search, kanban

        var id: Self { self }
        var label: String {
            switch self {
            case .reminder: "Reminder"
            case .notes: "Save to Notes"
            case .research: "Research"
            case .summarize: "Summarize work"
            case .automation: "Recurring automation"
            case .review: "Review work"
            case .email: "Email"
            case .message: "Message"
            case .search: "Search sources"
            case .kanban: "Kanban task"
            }
        }
        var prompt: String {
            switch self {
            case .reminder: "Create an Apple Reminder for: "
            case .notes: "Save the following to Apple Notes: "
            case .research: "Start research on: "
            case .summarize: "Summarize my active work and list the next actions."
            case .automation: "Help me create a recurring automation for: "
            case .review: "Review my completed work and identify anything that needs follow-up."
            case .email: "Using the Himalaya skill, help me draft or send this email: "
            case .message: "Using the configured messaging skill, help me draft or send this message: "
            case .search: "Search all connected Hermes sources for: "
            case .kanban: "Create or update a Hermes Kanban task for: "
            }
        }

        var requiredCapability: String? {
            switch self {
            case .reminder: "reminders"
            case .notes: "notes"
            case .automation: "rpc-scheduling"
            case .email: "email"
            case .message: "messaging"
            case .kanban: "kanban.create"
            case .research, .summarize, .review, .search: nil
            }
        }
    }

    var body: some View {
        let _ = HermPerformanceRecorder.countBody("DockPopover")
        let _ = modelPresentationRevision
        let _ = controlPresentationRevision
        let _ = workflowPresentationRevision
        let _ = workspaceLayoutRevision
        let _ = gitHubSelectionRevision
        // Bound the root's generic layout before observer modifiers copy its sheet state.
        return observerLayerFour(observerLayerThree(observerLayerTwo(observerLayerOne(AnyView(rootPopoverContent)))))
            .onReceive(workspaceModel.workspacePresentationChanges) { _ in
                modelRedrawHold.run(in: hostPresentation.window) { modelPresentationRevision &+= 1 }
            }
            .onReceive(workspaceStore.workspacePresentationChanges) { modelPresentationRevision &+= 1 }
            .onReceive(
                actionData.isEmpty
                    ? Empty().eraseToAnyPublisher() : actionPrompts.savedPromptIDChanges(for: model.profileScopeID)
            ) { modelPresentationRevision &+= 1 }
            .onReceive(
                workspaceModel.selectedSessionPresentationChanges(
                    id: model.navigationSessionID, profileID: model.sessionProfileID ?? model.profileScopeID
                )
                .receive(on: DispatchQueue.main)
            ) { _ in modelRedrawHold.run(in: hostPresentation.window) { modelPresentationRevision &+= 1 } }
            .onReceive(focusedPaneModel?.workspacePresentationChanges ?? Empty().eraseToAnyPublisher()) { _ in
                modelRedrawHold.run(in: hostPresentation.window) { modelPresentationRevision &+= 1 }
            }
            .onReceive(sessionPanes.$focusedProjection) { focused in
                // Local-only toolbar, modes and repo callbacks must not follow a foreign tab.
                let projection = focused.flatMap { $0.secondaryGatewaySettings == nil ? $0 : nil }
                guard focusedPaneModel !== projection else { return }
                if model.voiceSessionID != nil { releaseVoiceCapture() }
                focusedPaneModel?.presentationDemand.update(presentationHostID, visible: false)
                focusedPaneModel = projection
                chatContextRouter.model = projection ?? workspaceModel
                projection?.presentationDemand.update(presentationHostID, visible: hostPresentation.isVisible)
            }
            .onReceive(model.activityPresentation.$revision.dropFirst().receive(on: RunLoop.main)) { _ in
                if sessionWorkspaceMode == .voice { modelPresentationRevision &+= 1 }
            }
            .onReceive(controlCenter.workspacePresentationChanges) { _ in
                controlRedrawHold.run(in: hostPresentation.window) { controlPresentationRevision &+= 1 }
            }
            .onReceive(controlCenter.$cronJobs.dropFirst().receive(on: RunLoop.main)) { _ in
                if sessionWorkspaceMode == .voice { controlPresentationRevision &+= 1 }
            }
            .onReceive(gatewayWorkspaces.$workspaces) { workspaces in
                let remoteIDs = Set(workspaces.map(\.id))
                let enabledIDs = remoteIDs.union([workspaceModel.gatewaySettings.id])
                if case .gatewayChat(let id) = fullscreenSurface, !remoteIDs.contains(id) {
                    fullscreenSurface = .conversation
                }
                if let gatewaySessionSelection, !enabledIDs.contains(gatewaySessionSelection.gatewayID) {
                    self.gatewaySessionSelection = nil
                }
                if let gatewayPageSelection, !enabledIDs.contains(gatewayPageSelection) {
                    self.gatewayPageSelection = nil
                }
                if let groupedGatewayID, !enabledIDs.contains(groupedGatewayID) { self.groupedGatewayID = nil }
                if let taskGatewayID, !enabledIDs.contains(taskGatewayID) { self.taskGatewayID = nil }
                if let sidebarID = sessionNavNavigation.sidebarGatewayID, !enabledIDs.contains(sidebarID) {
                    sessionNavNavigation.sidebarGatewayID = nil
                }
            }
            .onReceive(ConversationWindowStore.shared.$detachedSessionIDs) { detached in
                // A room lives in one place: popping out the shown room leaves the Bots page on its list.
                if !openGroupRoomID.isEmpty, detached.contains(QuickDestination.groupRoomTabID(openGroupRoomID)) {
                    openGroupRoomID = ""
                }
            }
            .onReceive(developerWorkflow.rootPresentationChanges) { _ in
                workflowRedrawHold.run(in: hostPresentation.window) { workflowPresentationRevision &+= 1 }
            }
            .environment(\.dockWorkspaceScale, CGFloat(DockWorkspaceScale.supportedTextSize(textSize)))
            .environment(\.botActivityPresentation, botMode.activityPresentation)
            .background(
                HermCommandRegistration(
                    handlers: HermCommandHandlers(
                        openSettings: onOpenSettings,
                        openCommandPalette: { commandPalettePresentation.present() },
                        goBack: goBack,
                        goForward: goForward,
                        newChat: startNewChatInCurrentGateway,
                        stopGeneration: { commandPanes.commandConversation?.stop() },
                        closeWorkspace: { leaveIntegrations { onClose() } },
                        toggleSidebar: { isChatListCollapsed.toggle() },
                        toggleInspector: toggleInspectorPanel,
                        toggleActivity: toggleStatusActivity,
                        showShortcutList: {
                            paletteOrigin.capture()
                            isShowingShortcutList = true
                        }
                    ))
            )
            .onChange(of: commandPalettePresentation.isPresented) { _, presented in
                if presented { paletteOrigin.capture() }
            }
            .dockSheet(
                isPresented: Binding(
                    get: { commandPalettePresentation.isPresented },
                    set: { if !$0 { commandPalettePresentation.dismiss() } }
                ), onDismiss: { paletteOrigin.restore() }
            ) {
                DockActionPalette(
                    panes: commandPanes, repositoryAvailable: activeSessionRepositoryPath != nil,
                    custom: visibleActions, terminalAvailable: localActionsAllowed && richHostRouter.terminal != nil,
                    openWork: { navigatorCommands(in: $0) }
                ) {
                    command in
                    runDockAction(command)
                    commandPalettePresentation.dismiss()
                }
            }
            .dockSheet(isPresented: Binding(get: { editingAction != nil }, set: { if !$0 { editingAction = nil } })) {
                if let action = editingAction {
                    ActionEditor(
                        action: action, project: activeSessionRepositoryPath, profile: model.profileScopeID,
                        actions: allActions
                    ) { updated in
                        actionData = (try? JSONEncoder().encode(updated)) ?? actionData
                        editingAction = nil
                    }
                }
            }
            .dockSheet(isPresented: Binding(get: { pendingRun != nil }, set: { if !$0 { pendingRun = nil } })) {
                if let (action, terminal) = pendingRun {
                    DockModal(
                        title: "Run in local terminal?", subtitle: terminal.directory, width: 460, contentPadding: 16
                    ) {
                        ScrollView { Text(verbatim: action.value).dockFont(.body).textSelection(.enabled) }.frame(
                            maxHeight: 160)
                        HStack {
                            Button("Cancel") { pendingRun = nil }
                            Button("Run command") {
                                pendingRun = nil
                                guard localActionsAllowed, visibleActions.contains(action),
                                    richHostRouter.terminal?.directory == terminal.directory
                                else { return recordAction(action, "Unavailable") }
                                do {
                                    try terminal.run(action.value)
                                    recordAction(action, "Launched")
                                } catch {
                                    recordAction(action, error.localizedDescription)
                                }
                            }
                        }.buttonStyle(.dockHover)
                    }
                }
            }
            .dockSheet(isPresented: $isShowingShortcutList, onDismiss: { paletteOrigin.restore() }) {
                HermShortcutList()
            }
            .environment(\.motionRecordingHost, recordingHost)
            .environment(\.dockHostVisible, hostPresentation.isVisible)
            .environment(\.dockHostResizing, hostPresentation.isResizing)
            .background { DockHostPresentationObserver(presentation: hostPresentation).frame(width: 0, height: 0) }
            .onChange(of: hostPresentation.isVisible, initial: true) { _, visible in
                workspaceModel.presentationDemand.update(presentationHostID, visible: visible)
                focusedPaneModel?.presentationDemand.update(presentationHostID, visible: visible)
                if visible, model.sessionID != nil {
                    model.refreshDelegationStatus()
                    model.startDelegationMonitoring()
                }
            }
            .onDisappear {
                workspaceModel.presentationDemand.update(presentationHostID, visible: false)
                focusedPaneModel?.presentationDemand.update(presentationHostID, visible: false)
                ConversationWindowStore.shared.removeLeaveMainHandler(conversationWindowHandlerID)
            }
            .onAppear {
                // Detaching the open conversation leaves this workspace on a new chat, as
                // tearing a tab out of a browser leaves the window on another page.
                // The store clears the shared model; each workspace only drops its selection
                // and stays on whatever page it shows.
                ConversationWindowStore.shared.addLeaveMainHandler(conversationWindowHandlerID) {
                    sessionNavNavigation.beginNewConversation()
                }
                registerPerformanceSources()
                sessionPanes.runtime = workspaceModel
                workspaceModel.onPickedProjectSessionCreated = { groupPickedProjectSession(storageID: $0, path: $1) }
                sessionPanes.tabStatus.bind(
                    model: workspaceModel, control: controlCenter, store: workspaceStore, panes: sessionPanes)
            }
            .environment(\.chatContextRouter, chatContextRouter)
            .environment(\.richHostActionRouter, richHostRouter)
            .environment(
                \.sessionUnreadReplies,
                SessionUnreadReplyContext(
                    replies: workspaceModel.sessionUnreadReplies, profileID: model.sessionProfileID)
            )
            .generativeUISession(model: model)
            .safeAreaInset(edge: .bottom) {
                if workspaceStore.hasUnsavedChanges {
                    HStack {
                        Text("Workspace changes aren’t saved.").dockFont(.metadata)
                        Button("Retry Save") { workspaceStore.retrySave() }
                            .buttonStyle(.dockSecondary)
                            .accessibilityLabel("Retry saving workspace changes")
                    }.dockPadding(.vertical, 6)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                GitHubInspectorOpeningNotice(store: gitHubInspector, session: WorkspaceIdentity.session(model))
            }
            // SwiftUI Text links would otherwise open in the default browser.
            .environment(
                \.openURL,
                OpenURLAction {
                    InAppBrowser.open($0)
                    return .handled
                }
            )
    }

    /// The window's content runs under its transparent titlebar. Columns
    /// below the traffic lights inset by this; the chat and inspector fill it.
    var titlebarInset: CGFloat { usesWindowChrome ? DockWindowChrome.titleRowHeight : 0 }

    /// Narrow panes give up the rail's 52pt so the whole panel keeps its 500pt width.
    var narrowPaneWidth: CGFloat { min(500, panelPresentation.compactWidth) - 52 }

    @AppStorage("herm.chatListCollapsed") var isChatListCollapsed = false
    /// The group room open on the Bots page; empty means the selected bot's chat.
    @AppStorage(BotChatsOrdering.lastRoomKey) var openGroupRoomID = ""
    @State var isCreatingBot = false
    /// Every agent as a card grid in the conversation area, toggled from the agents menu.
    @State var isShowingAgentGrid = false
    @State var workspaceGeometry = WorkspaceGeometry()
    @State var workspaceLayoutRevision = 0
    var workspaceLayoutWidth: CGFloat { workspaceGeometry.width }
    var desktopRequiredWidth: CGFloat { 1_110 }
    var conversationMessageMaxWidth: CGFloat { conversationMetrics.readingWidth }
    var navigatorMinimumConversationWidth: CGFloat { 820 }

    var voiceMode: some View { voiceStage(immersive: false) }

}
