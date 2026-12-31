import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct SessionNavQueue: View, Equatable {
    let chatSections: BotChatsPage?
    /// Command-only references. Render state for the rail comes from the
    /// deduplicated sidebar snapshot so streaming publications cannot rebuild
    /// the navigation hierarchy.
    let model: DockModel
    @ObservedObject var botMode: BotModeModel
    let workspaceStore: WorkspaceStore
    @ObservedObject private var pinnedOrder: PinnedSessionOrder
    let controlCenter: ControlCenterModel
    @ObservedObject var agentUpdateService: HermesUpdateService
    @ObservedObject var navigationState: SessionNavigationState
    @ObservedObject private var disclosure: SessionSidebarDisclosureState
    @ObservedObject var dockThemeStore: DockThemeStore
    @ObservedObject private var sessionPanes = SessionPaneStore.shared
    @ObservedObject private var gatewayWorkspaces: GatewayWorkspaces
    @StateObject private var sidebar: SessionNavSidebarModel
    @Binding var sessionPendingDeletion: HermesSession?
    let activeSessionID: String?
    let activeGlobalTab: ControlTab?
    let isArtifactsActive: Bool
    let isPullRequestsActive: Bool
    let isIssuesActive: Bool
    let onNewConversation: (String?) -> Void
    let onSelectSession: (HermesSession) -> Void
    let gatewaySession: GatewaySessionReference?
    let onSelectGatewaySession: (SecondaryGatewayWorkspace, HermesSession) -> Void
    let onNewGatewayChat: (SecondaryGatewayWorkspace, GatewayProject?, String?) -> Void
    let onOpenMessageBookmark: (QuickDestination, MessagePinRecord) -> Void
    let onSelectTask: (WorkspaceTask) -> Void
    let onOpenGlobal: (ControlTab) -> Void
    let onOpenArtifacts: () -> Void
    let onOpenBotChat: (BotSummary, BotChatReference?) -> Void
    let onOpenPullRequests: () -> Void
    let onOpenIssues: () -> Void
    let onOpenTiles: (() -> Void)?
    let onCreateBot: ((String?) -> Void)?
    let showsFullscreenToggle: Bool
    let isFullscreen: Bool
    let onFullscreenToggle: () -> Void
    let onSelectProfile: (String) -> Void
    let onOpenWindow: (() -> Void)?
    let isDockedWindow: Bool
    let showsWindowTitleRow: Bool
    @Binding var isSidebarCollapsed: Bool
    private enum AgentLayout: String {
        case horizontal, picker, rail
    }
    @AppStorage("herm.chats.inlineAgentLayout") private var inlineAgentLayout = AgentLayout.horizontal
    /// Agents & Groups mixes every gateway into one list unless the user separates them.
    @AppStorage("herm.chats.agentsByGateway") private var agentsByGateway = false
    @AppStorage("herm.chats.usesBotRail") private var usesBotRail = false
    @AppStorage("herm.sessions.hiddenSidebarOptions") private var hiddenSidebarOptions =
        SessionRailSection.defaultHiddenOptions
    @State private var sidebarArchive: (request: ArchiveRequest, result: SessionSidebarArchive?)?
    @State private var remoteArchive: [String: SessionSidebarArchive] = [:]
    @State private var remoteArchiveUnavailable = Set<String>()
    @State private var archiveMutationRevision: UInt64 = 0
    @State private var sidebarLiveResults: [String: SidebarLiveResult] = [:]
    @AppStorage("herm.chatSort.projects") private var projectSort = ChatListSort.manual
    @AppStorage("herm.chatSort.directory") private var directorySort = ChatListSort.manual
    @AppStorage("herm.chatSort.pins") private var pinSort = ChatListSort.manual
    @AppStorage("herm.chatSort.switcher") private var switcherSort = ChatListSort.manual

    enum ChatLayout: String, CaseIterable {
        static func resolved(_ saved: String?) -> Self {
            if saved == "Groups" { return .agents }
            return saved.flatMap(Self.init(rawValue:)) ?? .overview
        }

        case overview = "Overview"
        case all = "All"
        case done = "Done"
        case agents = "Agents only"
        case sessions = "Sessions only"
        case projects = "By project"
        case automations = "Runs"

        // Display names can change independently of the saved layout keys.
        var title: String {
            switch self {
            case .overview: "All"
            case .all: "Inbox"
            case .agents: "Agents & Groups"
            case .projects: "Projects only"
            case .sessions, .automations, .done: rawValue
            }
        }

        var icon: Ph {
            switch self {
            case .overview: .chatsCircle
            case .all: .tray
            case .done: .checks
            case .agents: .usersThree
            case .sessions: .chatCircleText
            case .projects: .folder
            case .automations: .clock
            }
        }
    }
    @AppStorage("herm.chatLayout") private var savedChatLayout: String?
    @AppStorage("herm.chats.projectAccents") private var projectAccents = true
    @AppStorage("herm.chats.hidePreviews") private var hidePreviews = false
    private var chatLayout: ChatLayout {
        get { ChatLayout.resolved(savedChatLayout) }
        nonmutating set { savedChatLayout = newValue.rawValue }
    }
    @State private var pinnedOnly = false
    @State private var collapsedAgentGateways = Set<String>()
    @State private var collapsedAgents = Set<String>()
    @State private var agentLimits: [String: Int] = [:]
    @State private var mixedAgentGroupings = MixedAgentGroupings()
    @State private var mixedRoomStatus: [String: GatewayRoomStatus] = [:]
    @State private var folderRenames: [String: String] = [:]
    @State private var sessionSearchQuery = ""
    @State private var loadingOlderRecents: SessionRecentsType?
    @State private var pointerOrder: [SessionRecentsType: [GatewaySidebarSession.ID]] = [:]
    private struct Search: Equatable, Sendable {
        let query: String
        let primary: SessionSidebarSearch.Request?
        let peers: [GatewaySessionSearch]
        let localIDs: Set<ProfileScopedID>?
        let remoteIDs: [String: Set<ProfileScopedID>]

        func resolve() -> SearchResult {
            func filtered(_ rows: [HermesSession], _ ids: Set<ProfileScopedID>?) -> [HermesSession] {
                guard let ids else { return rows }
                return rows.filter {
                    ids.contains(ProfileScopedID(profileID: $0.profileID ?? "default", resourceID: $0.id))
                }
            }
            let local = filtered(primary?.matches() ?? [], localIDs)
            let remote = peers.map { peer in
                let rows = filtered(peer.matches(query), remoteIDs[peer.gatewayID])
                return (peer.gatewayID, SidebarAgentGrouping.sortedNewestFirst(rows, tieBreakByID: true))
            }
            return SearchResult(request: self, local: local, remote: remote)
        }
    }

    private struct SearchResult: Sendable {
        let request: Search
        let local: [HermesSession]
        let remote: [(gatewayID: String, sessions: [HermesSession])]
    }

    @State private var sessionSearchResults: SearchResult?
    @State private var isProfileSelectorPresented = false
    @State private var botRailViewport: CGRect = .zero
    @State private var creatingProjectPath: String?
    @State private var isShowingProjectSheet = false
    private let sidebarSessionSeenStore = SidebarSessionSeenStore.shared
    @State private var botUnreadCounts: [String: Int] = [:]
    @State private var projectRows = SidebarProjectRows()
    @State private var scopedRecents = SidebarScopedRecents()
    private let reminders = SidebarReminders.shared
    private var reminderScope: SidebarReminderScope {
        SidebarReminderScope(
            store: reminders, gateway: primaryGatewayID, profile: sidebarSnapshot.inputs.profileScopeID
        ) { change, until in
            let profile = model.profileScopeID
            sidebarUndo = (
                UUID(), "Until \(SidebarReminderSchedule.label(until)) · Undo",
                { [weak model] in
                    guard model?.gatewaySettings.id == change.key.gateway, model?.profileScopeID == profile else {
                        return false
                    }
                    SidebarReminders.shared.undo(change)
                    return false  // Local preference only; no history refresh.
                }
            )
        }
    }
    @State private var sidebarUndo: (id: UUID, title: String, perform: () async -> Bool)?
    @State private var unreadSidebarSessions: Set<ProfileScopedID> = []
    @State private var botUnreadIncomplete = true
    @State private var sidebarBookmarks: [String: [ProfileScopedID: [MessagePinRecord]]] = [:]

    private var primaryGatewayID: String { model.gatewaySettings.id }
    private func availableGatewayID(_ id: String?) -> String? {
        guard let id, id == primaryGatewayID || gatewayWorkspaces.workspace(id) != nil else { return nil }
        return id
    }

    private var railGatewayID: String? { availableGatewayID(navigationState.sidebarGatewayID) }
    private var selectedSidebarGatewayID: String? {
        availableGatewayID(navigationState.sidebarConversationGatewayID)
    }
    private var showsRailGatewayBadges: Bool {
        !gatewayWorkspaces.workspaces.isEmpty && railGatewayID == nil
    }
    private var includesPrimaryGateway: Bool {
        selectedSidebarGatewayID == nil || selectedSidebarGatewayID == primaryGatewayID
    }
    private var selectedRemoteGateway: SecondaryGatewayWorkspace? {
        selectedSidebarGatewayID.flatMap(gatewayWorkspaces.workspace)
    }
    private var selectedGatewayIsReady: Bool {
        (selectedRemoteGateway?.reachability ?? .connected) == .connected
    }
    private var scopedGateways: [SecondaryGatewayWorkspace] {
        guard let id = selectedSidebarGatewayID else { return gatewayWorkspaces.workspaces }
        return gatewayWorkspaces.workspaces.filter { $0.id == id }
    }
    private var readySidebarGateways: [SecondaryGatewayWorkspace] {
        scopedGateways.filter { $0.reachability == .connected }
    }
    private var showsGatewayBadges: Bool {
        !gatewayWorkspaces.workspaces.isEmpty && selectedSidebarGatewayID == nil
    }
    private var showsBotRail: Bool {
        usesBotRail && (!gatewayWorkspaces.workspaces.isEmpty || !visibleBots.isEmpty || canCreateBot)
    }

    private func profileScope(for gateway: SecondaryGatewayWorkspace) -> GatewaySidebarProfileScope {
        GatewaySidebarProfileScope(profileID: navigationState.sidebarProfile(on: gateway.id))
    }

    private struct BotUnreadRequest: Equatable {
        let sessions: Set<SidebarUnreadSession>
        let scopeProfileID: String?
        let baselinedProfiles: Set<String>
        let seen: [String: Date]
        let incomplete: Bool
    }

    private var botUnreadRequest: BotUnreadRequest {
        let incomplete: Bool
        switch sidebarSnapshot.inputs.allBotSessionsState {
        case .ready(let rows): incomplete = rows.count >= DockModel.allBotSessionsLimit
        case .empty: incomplete = false
        case .loading, .stale, .unavailable, .failed: incomplete = true
        }
        return BotUnreadRequest(
            sessions: sidebar.unreadSessions.rows,
            scopeProfileID: sidebarSnapshot.inputs.profileScopeID,
            baselinedProfiles: sidebarSnapshot.inputs.baselinedProfiles,
            seen: sidebarSnapshot.inputs.seenAtByKey,
            incomplete: incomplete)
    }

    private func refreshBotUnreadCounts(_ request: BotUnreadRequest) async {
        let sessions = sidebar.unreadSessions.sessions
        let result = try? await model.sessionUnreadReplies.botCounts(
            sessions: sessions, scopeProfileID: request.scopeProfileID,
            seenStore: sidebarSessionSeenStore, incomplete: request.incomplete)
        guard !Task.isCancelled, request == botUnreadRequest else { return }
        let counts = result?.counts ?? [:]
        let incomplete = result?.incomplete ?? true
        if botUnreadCounts != counts { botUnreadCounts = counts }
        unreadSidebarSessions = result?.unreadSessions ?? []
        if botUnreadIncomplete != incomplete { botUnreadIncomplete = incomplete }
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dockWorkspaceScale) private var workspaceScale
    @Environment(\.dockHostVisible) private var hostVisible

    init(
        chatSections: BotChatsPage? = nil,
        model: DockModel,
        botMode: BotModeModel,
        workspaceStore: WorkspaceStore,
        controlCenter: ControlCenterModel,
        agentUpdateService: HermesUpdateService,
        navigationState: SessionNavigationState,
        dockThemeStore: DockThemeStore,
        sessionPendingDeletion: Binding<HermesSession?>,
        activeSessionID: String?,
        activeGlobalTab: ControlTab?,
        isArtifactsActive: Bool,
        isPullRequestsActive: Bool,
        isIssuesActive: Bool,
        onNewConversation: @escaping (String?) -> Void,
        onSelectSession: @escaping (HermesSession) -> Void,
        gatewaySession: GatewaySessionReference? = nil,
        onSelectGatewaySession: @escaping (SecondaryGatewayWorkspace, HermesSession) -> Void = { _, _ in },
        onNewGatewayChat: @escaping (SecondaryGatewayWorkspace, GatewayProject?, String?) -> Void = { _, _, _ in },
        onOpenMessageBookmark: @escaping (QuickDestination, MessagePinRecord) -> Void = { _, _ in },
        gatewayWorkspaces: GatewayWorkspaces = .shared,
        onSelectTask: @escaping (WorkspaceTask) -> Void,
        onOpenGlobal: @escaping (ControlTab) -> Void,
        onOpenArtifacts: @escaping () -> Void,
        onOpenBotChat: @escaping (BotSummary, BotChatReference?) -> Void,
        onOpenPullRequests: @escaping () -> Void,
        onOpenIssues: @escaping () -> Void,
        onOpenTiles: (() -> Void)? = nil,
        onCreateBot: ((String?) -> Void)? = nil,
        showsFullscreenToggle: Bool,
        isFullscreen: Bool,
        onFullscreenToggle: @escaping () -> Void,
        onSelectProfile: @escaping (String) -> Void,
        onOpenWindow: (() -> Void)? = nil,
        isDockedWindow: Bool = false,
        showsWindowTitleRow: Bool = true,
        isSidebarCollapsed: Binding<Bool> = .constant(false)
    ) {
        self.model = model
        self.botMode = botMode
        self.workspaceStore = workspaceStore
        self.pinnedOrder = workspaceStore.pinnedSessionOrder
        self.controlCenter = controlCenter
        self.agentUpdateService = agentUpdateService
        self.navigationState = navigationState
        self.disclosure = navigationState.sidebarDisclosure
        self.dockThemeStore = dockThemeStore
        _sidebar = StateObject(
            wrappedValue: SessionNavSidebarModel.shared(model: model, control: controlCenter, store: workspaceStore))
        self._sessionPendingDeletion = sessionPendingDeletion
        self.activeSessionID = activeSessionID
        self.activeGlobalTab = activeGlobalTab
        self.isArtifactsActive = isArtifactsActive
        self.isPullRequestsActive = isPullRequestsActive
        self.isIssuesActive = isIssuesActive
        self.onNewConversation = onNewConversation
        self.onSelectSession = onSelectSession
        self.gatewaySession = gatewaySession
        self.onSelectGatewaySession = onSelectGatewaySession
        self.onNewGatewayChat = onNewGatewayChat
        self.onOpenMessageBookmark = onOpenMessageBookmark
        self.gatewayWorkspaces = gatewayWorkspaces
        self.onSelectTask = onSelectTask
        self.onOpenGlobal = onOpenGlobal
        self.onOpenArtifacts = onOpenArtifacts
        self.chatSections = chatSections
        self.onOpenBotChat = onOpenBotChat
        self.onOpenPullRequests = onOpenPullRequests
        self.onOpenIssues = onOpenIssues
        self.onOpenTiles = onOpenTiles
        self.onCreateBot = onCreateBot
        self.showsFullscreenToggle = showsFullscreenToggle
        self.isFullscreen = isFullscreen
        self.onFullscreenToggle = onFullscreenToggle
        self.onSelectProfile = onSelectProfile
        self.onOpenWindow = onOpenWindow
        self.isDockedWindow = isDockedWindow
        self.showsWindowTitleRow = showsWindowTitleRow
        self._isSidebarCollapsed = isSidebarCollapsed
    }

    /// The host re-renders on every DockModel publication, and closures are
    /// never equal, so compare only rendered values. The rail's own observed
    /// objects and sidebar snapshot still drive its updates.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        MainActor.assumeIsolated {
            lhs.chatSections == rhs.chatSections
                && lhs.activeSessionID == rhs.activeSessionID
                && lhs.gatewaySession == rhs.gatewaySession
                && lhs.activeGlobalTab == rhs.activeGlobalTab
                && lhs.isArtifactsActive == rhs.isArtifactsActive
                && lhs.isPullRequestsActive == rhs.isPullRequestsActive
                && lhs.isIssuesActive == rhs.isIssuesActive
                && lhs.showsFullscreenToggle == rhs.showsFullscreenToggle
                && lhs.isFullscreen == rhs.isFullscreen
                && lhs.isDockedWindow == rhs.isDockedWindow
                && lhs.showsWindowTitleRow == rhs.showsWindowTitleRow
                && lhs.isSidebarCollapsed == rhs.isSidebarCollapsed
                && (lhs.onOpenTiles == nil) == (rhs.onOpenTiles == nil)
                && (lhs.onCreateBot == nil) == (rhs.onCreateBot == nil)
                && (lhs.onOpenWindow == nil) == (rhs.onOpenWindow == nil)
        }
    }

    private var sidebarSnapshot: SessionNavSidebarSnapshot {
        sidebar.snapshot
    }

    private var primaryGatewayName: String? {
        model.gatewaySettings.name
    }

    private var isPrimaryGatewayLocal: Bool { GatewayConnectionStore.isLocalBackend }

    /// "All profiles" needs another bot to list; with one bot it is the same list.
    private var showsAllProfiles: Bool {
        (showsGatewayBadges || navigationState.showsAllProfiles)
            && botMode.bots.lazy.filter { !$0.isHidden }.prefix(2).count == 2
    }

    private var pinnedSessionPresentation: PinnedSessionPresentation {
        let presentation =
            showsAllProfiles ? sidebarSnapshot.allProfilePinPresentation : sidebarSnapshot.scopedPinPresentation
        let scope = SessionSidebarBotChats(botMode.bots)
        let filtered = presentation.filtering {
            scope.includes($0, fallbackProfileID: sidebarSnapshot.inputs.profileScopeID)
        }
        return navigationState.hasRequestedSessionIndex ? filtered : filtered.withInitialRequestPending()
    }

    private var pinnedOrderScope: PinnedSessionOrderScope {
        showsAllProfiles ? .all : .profile(sidebarSnapshot.inputs.profileScopeID)
    }

    private func isPinned(_ session: HermesSession) -> Bool {
        sidebarSnapshot.isPinned(session, allProfiles: showsAllProfiles)
    }

    private func togglePin(_ session: HermesSession) {
        let pinned = isPinned(session)
        let gateway = primaryGatewayID
        let profile = model.profileScopeID
        Task {
            guard primaryGatewayID == gateway, model.profileScopeID == profile else { return }
            if await model.toggleSessionPinned(session, isPinned: pinned), pinned,
                primaryGatewayID == gateway, model.profileScopeID == profile
            {
                let owner = model
                sidebarUndo = (
                    UUID(), "Undo unpin",
                    { [weak owner] in
                        guard let owner, owner.gatewaySettings.id == gateway, owner.profileScopeID == profile else {
                            return false
                        }
                        return await owner.toggleSessionPinned(session, isPinned: false)
                    }
                )
            }
        }
    }

    /// The owning bot's pill, only when the rail mixes profiles.
    private func ownerBot(_ session: HermesSession) -> BotSummary? {
        guard let owner = SidebarAgentGrouping.owner(session, scopeProfileID: sidebarSnapshot.inputs.profileScopeID),
            let bot = botMode.botsByID[owner], !bot.isHidden
        else { return nil }
        return bot
    }

    private func changeArchive(_ session: HermesSession, hidden: Bool) async -> Bool {
        let gateway = primaryGatewayID
        let profile = model.profileScopeID
        let success = await model.setSessionHidden(session, hidden: hidden)
        if success, hidden, primaryGatewayID == gateway, model.profileScopeID == profile {
            sidebarUndo = (
                UUID(), "Undo archive",
                { [weak model] in
                    guard let model, model.gatewaySettings.id == gateway, model.profileScopeID == profile else {
                        return false
                    }
                    return await model.setSessionHidden(session, hidden: false)
                }
            )
        }
        return success
    }

    private func openSession(_ session: HermesSession) {
        onSelectSession(session)
    }

    /// Other bots' history is baselined from the all-bot scan, once per
    /// profile, so first use does not mark every old chat unread. The
    /// selected profile keeps its own baseline from its complete list.
    private func baselineOtherBotSessions() {
        guard case .ready = sidebarSnapshot.inputs.allBotSessionsState else { return }
        let scope = sidebarSnapshot.inputs.profileScopeID
        let byProfile = Dictionary(grouping: sidebarSnapshot.allBotConversations) { $0.profileID }
        for (profileID, sessions) in byProfile where profileID != nil && profileID != scope {
            sidebarSessionSeenStore.baseline(profileID: profileID, sessions: sessions)
        }
    }

    private func baselineSidebarSessionsIfAuthoritative() {
        switch sidebarSnapshot.inputs.sessionProjectionState {
        case .ready, .empty:
            sidebarSessionSeenStore.baseline(
                profileID: sidebarSnapshot.inputs.profileScopeID ?? model.profileScopeID,
                sessions: sidebarSnapshot.conversations
            )
        case .loading, .stale, .unavailable, .failed:
            break
        }
    }

    var body: some View {
        let _ = HermPerformanceRecorder.countBody("SessionNavQueue")
        let style = DockThemePalette(theme: dockThemeStore.selectedThemeID)
        let unreadRequest = hostVisible && !isSidebarCollapsed ? botUnreadRequest : nil
        let searchRequest = hostVisible && !isSidebarCollapsed ? sessionSearchRequest : nil
        let archiveRequest = archiveRequest
        let liveRequest = sidebarLiveRequest
        let peerArchives = remoteArchiveRequests
        let pickerAgent = visiblePickerAgent
        listPanel(style: style, liveRequest: liveRequest)
            .environment(\.sidebarPickerProfileID, pickerAgent?.profileID)
            .onChange(of: pickerAgent, initial: true) { _, agent in
                if navigationState.pickerAgent != agent { navigationState.pickerAgent = agent }
            }
            .environment(\.reminderScope, reminderScope)
            .environment(\.hidesChatPreviews, hidePreviews)
            .environment(
                \.sidebarPreview,
                { id, session, status in
                    if let id {
                        guard let gateway = gatewayWorkspaces.workspace(id), gateway.reachability == .connected else {
                            return SidebarResultPreview()
                        }
                        return gateway.model.sidebarPreview(session, status: status)
                    }
                    return model.sidebarPreview(session, status: status)
                }
            )
            .onChange(of: primaryGatewayID) { _, _ in sidebarUndo = nil }
            .onChange(of: model.profileScopeID) { _, _ in sidebarUndo = nil }
            .overlay(alignment: .bottomLeading) {
                if let undo = sidebarUndo {
                    Button(undo.title) {
                        sidebarUndo = nil
                        Task {
                            if await undo.perform() {
                                controlCenter.refreshProjectNavigation()
                                model.loadAllBotSessions(force: true)
                            }
                        }
                    }.buttonStyle(.dockSecondary).dockPadding(8).background(style.background)
                        .task(id: undo.id) {
                            do { try await Task.sleep(for: .seconds(8)) } catch { return }
                            if sidebarUndo?.id == undo.id { sidebarUndo = nil }
                        }
                }
            }
            .dockShellPane()
            .task(id: searchRequest) {
                guard let searchRequest else {
                    sessionSearchResults = nil
                    return
                }
                // Avoid launching a full history search for each intermediate keystroke.
                do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
                let worker = Task.detached(priority: .userInitiated) { searchRequest.resolve() }
                let matches = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard !Task.isCancelled else { return }
                sessionSearchResults = matches
            }
            .task(id: unreadRequest) {
                guard let unreadRequest else { return }
                await refreshBotUnreadCounts(unreadRequest)
            }
            .task(id: archiveRequest) { await loadSidebarArchive(archiveRequest) }
            .task(id: peerArchives) { await loadRemoteArchives(peerArchives) }
            .onReceive(model.archivedSidebarMutationUpdates) { archiveMutationRevision = $0 }
            .task(id: liveRequest) { await pollSidebarLiveStatus(liveRequest) }
            // This queue can move between AppKit split-view hosts as the center
            // destination changes. Loading the index is an initial-popover task,
            // not a navigation side effect; otherwise selecting a project or
            // conversation remounts the rail and reissues a full list refresh.
            .task {
                if ScrollPerformanceFixture.isRequested {
                    let fixture = ScrollPerformanceFixture.standard
                    if let fixtureSession = fixture.sessions.first {
                        model.prepareScrollPerformanceFixtureSession(fixtureSession)
                    }
                    model.sessions = fixture.sessions
                    let scenario = ScrollPerformanceFixture.requestedScenario ?? .idleLongMarkdown
                    model.messages =
                        (scenario == .shortControl || scenario == .streamingLongMarkdown)
                        ? Array(fixture.messages.prefix(6))
                        : fixture.messages
                    controlCenter.installScrollPerformanceFixture(fixture)
                    navigationState.hasRequestedSessionIndex = true
                    DebugLog.writePerformance(
                        "scroll_fixture scenario=\(scenario.rawValue) streaming_bytes=\(fixture.streamingBytes) streaming_cadence_ms=\(fixture.streamingCadenceMilliseconds) activity_visible=0"
                    )
                    if scenario == .streamingLongMarkdown {
                        await fixture.runStreaming(on: model)
                    }
                    return
                }
                guard !navigationState.hasRequestedSessionIndex else { return }
                navigationState.hasRequestedSessionIndex = true
                model.loadSessions()
            }
            .onReceive(sidebar.$snapshot.receive(on: RunLoop.main)) { _ in
                baselineSidebarSessionsIfAuthoritative()
            }
            .onReceive(
                sidebar.$snapshot.map(\.inputs.allBotSessionsState).removeDuplicates().receive(on: RunLoop.main)
            ) { _ in
                baselineOtherBotSessions()
            }
            .onChange(of: selectedSidebarGatewayID) { _, _ in isProfileSelectorPresented = false }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Herm control queue")
    }

    @ViewBuilder
    private func chatTilesButton(style: DockThemePalette) -> some View {
        if let onOpenTiles {
            Button(action: onOpenTiles) {
                DockIcon(.squaresFour, size: DockLayout.toolbarIconSize, color: style.secondaryText)
                    .frame(width: DockLayout.iconControlSize, height: DockLayout.iconControlSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .help("Show all chats as tiles")
            .accessibilityLabel("Chat tiles")
        }
    }

    /// Secondary panel: identity, new conversation, and the session lists.
    private func listPanel(style: DockThemePalette, liveRequest: SidebarLiveRequest?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // The session list owns its title strip beside the conversation and inspector.
            if isDockedWindow && showsWindowTitleRow {
                HStack(spacing: 0) {
                    DockTitleLeadingControls { DockSidebarToggle(isCollapsed: $isSidebarCollapsed) }
                    Spacer(minLength: 0)
                        .frame(maxHeight: .infinity)
                        .background { TitlebarDoubleClickArea() }
                    chatTilesButton(style: style)
                }
                .dockPadding(.leading, DockWindowChrome.sidebarToggleLeading)
                .dockPadding(.trailing, 8)
                .frame(height: DockWindowChrome.titleRowHeight)
                .dockShellChrome()
            }

            HStack(alignment: .top, spacing: 0) {
                if showsBotRail {
                    botRail(style: style)
                }
                sessionList(style: style, liveRequest: liveRequest)
            }
            .dockPadding(.top, 8)
        }
        .dockShellPane()
        .frame(maxWidth: .infinity)
    }

    private func selectChatLayout(_ layout: ChatLayout) {
        chatLayout = layout
        pinnedOnly = false
        sessionSearchQuery = ""
    }

    private var chatViewMenu: some View {
        let selection = Binding(get: { chatLayout }, set: { layout in selectChatLayout(layout) })
        return DockMenu {
            DockMenuSection("Chat view") {
                DockMenuChoices(selection: selection) {
                    ForEach(ChatLayout.allCases, id: \.self) { layout in
                        DockMenuOption(layout.title, value: layout, leading: AnyView(DockIcon(layout.icon, size: 14)))
                    }
                }
            }
            DockMenuSection("Appearance") {
                Button(hidePreviews ? "Show session previews" : "Hide session previews", icon: .eyeSlash) {
                    hidePreviews.toggle()
                }
                Button(projectAccents ? "Use neutral folders" : "Show project colors", icon: .folder) {
                    projectAccents.toggle()
                }
            }
            DockMenu("Chat completions on this Mac", icon: .bellRinging) {
                SidebarCompletionAction(model.gatewaySettings)
                ForEach(gatewayWorkspaces.workspaces) { gateway in SidebarCompletionAction(gateway.settings) }
            }
        } label: {
            HStack(spacing: 6) {
                DockIcon(.slidersHorizontal, size: 14, color: .dockSecondaryText)
                Text(chatLayout.title).dockFont(.body, weight: .medium).lineLimit(1)
                DockIcon(.caretDown, size: 10, color: .dockSecondaryText)
            }
            .foregroundStyle(Color.dockPrimaryText)
            .dockPadding(.horizontal, 10)
            .frame(minHeight: DockLayout.iconControlSize)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("sidebar.view")
        .accessibilityLabel("Chat view")
        .accessibilityValue(chatLayout.title)
        .help("Change chat view")
    }

    private var showsPinnedFilter: Bool { chatLayout == .all || chatLayout == .sessions || chatLayout == .projects }

    private var showsAgentLayoutOptions: Bool {
        (chatLayout == .all || chatLayout == .sessions || chatLayout == .projects) && !pinnedOnly
            && !isSearchingSessions
    }

    private func sortChoices(_ selection: Binding<ChatListSort>) -> some View {
        DockMenuChoices(selection: selection) {
            DockMenuOption("Newest first", value: ChatListSort.date, leading: AnyView(DockIcon(.clock, size: 14)))
            DockMenuOption(
                "Manual order", value: ChatListSort.manual, leading: AnyView(DockIcon(.dotsSixVertical, size: 14)))
        }
    }

    private func sortMenu(_ selection: Binding<ChatListSort>, name: String) -> some View {
        DockMenu {
            sortChoices(selection)
        } label: {
            DockIconButtonLabel(icon: .arrowsDownUp, hasBackground: false, size: DockLayout.iconControlSize)
        }
        .help("Sort \(name) · \(selection.wrappedValue.rawValue)")
        .accessibilityLabel("Sort \(name)")
        .accessibilityValue(selection.wrappedValue.rawValue)
    }

    @ViewBuilder private var agentLayoutChoices: some View {
        let selection = Binding<AgentLayout>(
            get: { usesBotRail ? .rail : inlineAgentLayout },
            set: { layout in
                isProfileSelectorPresented = false
                if layout != .rail { inlineAgentLayout = layout }
                usesBotRail = layout == .rail
            })
        DockMenuSection("Agent layout") {
            DockMenuChoices(selection: selection) {
                DockMenuOption(
                    "Horizontal list", value: AgentLayout.horizontal, leading: AnyView(DockIcon(.usersThree, size: 14)))
                DockMenuOption(
                    "Agent picker", value: AgentLayout.picker, leading: AnyView(DockIcon(.caretUpDown, size: 14)))
                DockMenuOption(
                    "Agent rail", value: AgentLayout.rail, leading: AnyView(DockIcon(.sidebarSimple, size: 14)))
            }
        }
        DockMenuSection("Agent order") { sortChoices($switcherSort) }
    }

    @ViewBuilder private func newAgentAction(_ style: DockThemePalette) -> some View {
        if let onCreateBot {
            if gatewayWorkspaces.workspaces.isEmpty {
                DockIconButton(icon: .plus, label: "New Agent", hasBackground: false, style: style) { onCreateBot(nil) }
                    .disabled(!botMode.canCreateBots)
            } else {
                DockMenu {
                    DockMenuSection("Choose a gateway") {
                        Button(model.gatewaySettings.name, icon: isPrimaryGatewayLocal ? .desktop : .globe) {
                            onCreateBot(nil)
                        }
                        .disabled(!botMode.canCreateBots)
                        ForEach(gatewayWorkspaces.workspaces) { gateway in
                            Button(gateway.settings.name, icon: gateway.settings.mode == .local ? .desktop : .globe) {
                                onCreateBot(gateway.id)
                            }
                            .disabled(gateway.reachability != .connected || !gateway.bots.canCreateBots)
                        }
                    }
                } label: {
                    DockIconButtonLabel(icon: .plus, hasBackground: false, size: 28, style: style)
                }
                .fixedSize()
                .help("New Agent")
                .accessibilityLabel("New Agent")
            }
        }
    }

    private var showsProjectActions: Bool {
        chatLayout == .projects && !pinnedOnly && !isSearchingSessions && selectedGatewayIsReady
    }

    private func projectToolbarActions(_ style: DockThemePalette) -> some View {
        let refreshing =
            (includesPrimaryGateway && sidebarSnapshot.inputs.isRefreshingProjectNavigation)
            || scopedGateways.contains(where: \.isRefreshing)
        return DockToolGroup {
            if includesPrimaryGateway && showsProjectsForSelectedBot {
                DockIconButton(
                    icon: .plus, label: "New project or add folder", hasBackground: false,
                    size: DockLayout.iconControlSize, style: style
                ) {
                    isShowingProjectSheet = true
                }
            }
            DockIconButton(
                icon: .arrowsClockwise, label: refreshing ? "Refreshing projects…" : "Refresh projects",
                isBusy: refreshing, hasBackground: false, size: DockLayout.iconControlSize, style: style
            ) {
                if includesPrimaryGateway { controlCenter.refreshProjectNavigation() }
                for gateway in scopedGateways { gateway.refresh() }
            }
        }
    }

    private func directoryActions(_ page: BotChatsPage, style: DockThemePalette) -> some View {
        AgentDirectoryActions(
            page: page, style: style, createAgent: onCreateBot,
            createFolder: { source in
                sessionSearchQuery = ""
                let id = source.gatewayID ?? primaryGatewayID
                collapsedAgentGateways.remove(id)
                folderRenames[id] = source.bots.folders.create()
            },
            byGateway: showsGatewayBadges ? $agentsByGateway : nil)
    }

    private func chatToolbar(_ style: DockThemePalette, inbox: ConversationList?, runs: ConversationList?) -> some View
    {
        HStack(spacing: 2) {
            chatViewMenu
            Spacer(minLength: 0)
            if chatLayout == .agents {
                sortMenu($directorySort, name: "agents and groups")
            } else if showsProjectActions {
                sortMenu($projectSort, name: "projects")
            } else if pinnedOnly, includesPrimaryGateway, pinnedSessionPresentation.sessions.count > 1 {
                sortMenu($pinSort, name: "pinned chats")
            }
            if chatLayout == .agents, let page = chatSections {
                directoryActions(page, style: style)
            } else if let inbox {
                conversationActions(inbox, type: .conversations, style: style)
            } else if let runs {
                conversationActions(runs, type: .automation, style: style)
            }
            if showsPinnedFilter {
                Button {
                    sessionSearchQuery = ""
                    pinnedOnly.toggle()
                } label: {
                    DockIconButtonLabel(
                        icon: .pushPin, weight: pinnedOnly ? .fill : .regular, isProminent: pinnedOnly,
                        hasBackground: false, size: DockLayout.iconControlSize, style: style)
                }
                .buttonStyle(.dockHover)
                .accessibilityAddTraits(pinnedOnly ? .isSelected : [])
                .accessibilityLabel("Pinned")
                .help(pinnedOnly ? "Clear pinned filter" : "Show pinned only")
            }
            if showsProjectActions { projectToolbarActions(style) }
            if showsAgentLayoutOptions {
                DockMenu {
                    agentLayoutChoices
                } label: {
                    DockIconButtonLabel(
                        icon: .dotsThree, hasBackground: false, size: DockLayout.iconControlSize, style: style)
                }
                .accessibilityLabel("Agent switcher layout")
                .help("Agent switcher layout")
            }
        }.dockPadding(.horizontal, 12).frame(minHeight: 34)
            .onChange(of: chatLayout) { _, _ in
                pinnedOnly = false
            }
    }

    private func sessionList(style: DockThemePalette, liveRequest: SidebarLiveRequest?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !isDockedWindow {
                HStack(spacing: 2) {
                    DockSidebarToggle(isCollapsed: $isSidebarCollapsed)
                    Spacer(minLength: 0)
                    chatTilesButton(style: style)
                }
                .dockPadding(.leading, 6)
                .dockPadding(.trailing, 12)
            }

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    sessionSearchField.disabled(!selectedGatewayIsReady)
                    DockToolGroup {
                        sidebarNewChat(style: style)
                            .disabled(!selectedGatewayIsReady)
                            .accessibilityIdentifier("sidebar.newChat")
                        if !showsBotRail && !gatewayWorkspaces.workspaces.isEmpty {
                            sidebarGatewayPicker.compactScope(style: style)
                                .accessibilityIdentifier("sidebar.gateway")
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
                .dockPadding(.horizontal, 12)
                .dockPadding(.top, 4)
                .dockPadding(.bottom, DockSpacing.tight)

                attentionSection(style: style, request: liveRequest)
                globalRailBar(style: style)
                    .dockButtonSize(.standard)
            }
            .sessionActivityBanners {
                if includesPrimaryGateway, selectedGatewayIsReady { BotActivityBanner(roster: botMode) }
                ForEach(readySidebarGateways) { gateway in
                    BotActivityBanner(roster: gateway.bots)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func groupedChats(
        _ conversations: [HermesSession], statuses: [String: SidebarSessionStatus], style: DockThemePalette
    ) -> some View {
        let list = conversationList(conversations, type: .conversations, statuses: statuses)
        let rows = GatewaySidebarSession.merge(
            primary: list.primary, additional: list.additional,
            limit: navigationState.recentSessionLimits[.conversations] ?? SidebarPage.size)
        let calendar = Calendar.current
        let groups = Dictionary(grouping: rows) { calendar.startOfDay(for: $0.session.lastUpdatedAt ?? .distantPast) }
        if rows.isEmpty {
            emptyConversations(list, type: .conversations, style: style)
        }
        ForEach(groups.keys.sorted(by: >), id: \.self) { day in
            let title =
                calendar.isDateInToday(day)
                ? "Today"
                : calendar.isDateInYesterday(day)
                    ? "Yesterday"
                    : day == calendar.startOfDay(for: .distantPast)
                        ? "Earlier" : day.formatted(date: .abbreviated, time: .omitted)
            Text(title).dockFont(.body, weight: .semibold).foregroundStyle(style.secondaryText)
                .accessibilityAddTraits(.isHeader)
                .dockPadding(.leading, DockSidebarListMetrics.sessionInset).dockPadding(.top, 8)
            combinedRows(groups[day] ?? [], statuses: statuses, style: style)
        }
        if hasConversationOverflow(list.count) {
            conversationExpansionButton(
                type: .conversations, count: list.count, primaryCount: list.primary.count
            )
            .dockPadding(.leading, 12)
        }
    }

    @ViewBuilder private func horizontalAgents(style: DockThemePalette) -> some View {
        if showsRailGatewayBadges {
            allGatewaysRailRows(style: style, axis: .horizontal)
        } else if let gateway = selectedRemoteGateway {
            GatewaySidebarBotRoster(bots: gateway.bots) { roster in
                botRailRows(roster: roster, gateway: gateway, style: style, axis: .horizontal)
            }
        } else if !visibleBots.isEmpty {
            botRailRows(roster: botMode, gateway: nil, style: style, axis: .horizontal)
        }
    }

    @ViewBuilder private func agentDirectory(
        _ conversations: [HermesSession], statuses: [String: SidebarSessionStatus], style: DockThemePalette
    ) -> some View {
        if !separatesAgentGateways && (includesPrimaryGateway ? 1 : 0) + scopedGateways.count > 1 {
            GatewayRostersObserver(rosters: scopedGateways.map(\.bots)) {
                mixedAgentDirectory(conversations, statuses: statuses, style: style)
            }
        } else if includesPrimaryGateway {
            agentRows(
                botMode, gateway: nil, sessions: conversations, statuses: statuses, style: style)
        }
        ForEach(scopedGateways) { gateway in
            GatewaySidebarBotRoster(bots: gateway.bots) { roster in
                agentRows(
                    roster, gateway: gateway,
                    sessions: gateway.sidebarRecents(.conversations, profileID: profileScope(for: gateway).profileID),
                    statuses: statuses, style: style)
            }
        }
    }

    /// Mixed is one list: every gateway's top-level agents, group chats and folders share one order
    /// (saved locally, or by date), drawn as stretches of consecutive entries from the same gateway.
    /// Folders and their contents stay within their gateway.
    @ViewBuilder private func mixedAgentDirectory(
        _ conversations: [HermesSession], statuses: [String: SidebarSessionStatus], style: DockThemePalette
    ) -> some View {
        let gateways: [SecondaryGatewayWorkspace?] = (includesPrimaryGateway ? [nil] : []) + scopedGateways.map { $0 }
        let parts = gateways.map { gateway in
            let roster = gateway?.bots ?? botMode
            let runtime = gateway?.model ?? model
            let prefix = (gateway?.id ?? primaryGatewayID) + ":"
            let bots = roster.bots.filter { !$0.isHidden }
            let sessions = gateway.map { $0.sidebarRecents(.conversations, profileID: profileScope(for: $0).profileID) }
            let groups =
                directorySort == .date
                ? mixedAgentGroupings.groups(
                    prefix, sessions ?? conversations, scopeProfileID: runtime.profileScopeID, bots: bots) : [:]
            let content = AgentDirectoryContent.make(
                order: (gateway?.workspaceStore ?? workspaceStore).profilePickerOrder, bots: bots, roster: roster,
                folders: roster.folders, scope: chatProfile, query: sessionSearchQuery, sort: directorySort,
                groups: groups, prefix: prefix)
            return (gateway: gateway, roster: roster, prefix: prefix, directory: content.directory)
        }
        let byPrefix = Dictionary(parts.map { ($0.prefix, $0) }, uniquingKeysWith: { first, _ in first })
        let keyed = parts.flatMap { part in part.directory.root.map { (prefix: part.prefix, id: $0.id) } }
        let combined = keyed.map { $0.0 + $0.1 }
        let local = Dictionary(zip(combined, keyed), uniquingKeysWith: { first, _ in first })
        let mixedOrder = workspaceStore.profilePickerOrder
        let ordered: [String] =
            directorySort == .date
            ? combined.enumerated().sorted { a, b in
                let lhs = local[a.element].flatMap { byPrefix[$0.0]?.directory.activity[$0.1] } ?? .distantPast
                let rhs = local[b.element].flatMap { byPrefix[$0.0]?.directory.activity[$0.1] } ?? .distantPast
                return lhs != rhs ? lhs > rhs : a.offset < b.offset
            }.map(\.element)
            : mixedOrder.directoryOrder(combined, parent: Self.mixedAgentScope)
        let runs = MixedAgentRuns.split(ordered.compactMap { local[$0] }, prefixes: parts.map(\.prefix))
        ForEach(runs, id: \.id) { run in
            if let part = byPrefix[run.prefix] {
                let status = Binding(
                    get: { mixedRoomStatus[run.prefix] ?? .loading }, set: { mixedRoomStatus[run.prefix] = $0 })
                let directoryRun = AgentDirectoryRun(
                    ids: run.ids, isLead: run.isLead, roomStatus: status,
                    place: { payload, target, after in
                        guard directorySort == .manual,
                            let source = payload.source(primaryGatewayID: primaryGatewayID),
                            let origin = byPrefix[source.prefix]
                        else { return }
                        let anchor = target ?? run.ids.last
                        // A row leaves its folder for the top level; folders never cross gateways.
                        if !source.key.hasPrefix("folder:"),
                            origin.roster.folders.folderID(containing: source.key) != nil
                        {
                            origin.roster.folders.move(source.key, to: nil)
                        }
                        mixedOrder.place(
                            source.prefix + source.key, beside: anchor.map { run.prefix + $0 },
                            after: target == nil || after, siblings: ordered, parent: Self.mixedAgentScope, bots: [])
                    },
                    step: { key, direction in
                        guard directorySort == .manual, let index = ordered.firstIndex(of: run.prefix + key) else {
                            return
                        }
                        let next = index + (direction == .increment ? 1 : -1)
                        guard ordered.indices.contains(next) else { return }
                        mixedOrder.place(
                            run.prefix + key, beside: ordered[next], after: next > index, siblings: ordered,
                            parent: Self.mixedAgentScope, bots: [])
                    })
                if let gateway = part.gateway {
                    GatewaySidebarBotRoster(bots: gateway.bots) { roster in
                        agentRows(
                            roster, gateway: gateway,
                            sessions: gateway.sidebarRecents(
                                .conversations, profileID: profileScope(for: gateway).profileID),
                            statuses: statuses, style: style, run: directoryRun)
                    }
                } else {
                    agentRows(
                        botMode, gateway: nil, sessions: conversations, statuses: statuses, style: style,
                        run: directoryRun)
                }
            }
        }
    }

    /// The saved order of a Mixed list, beside each gateway's own top-level order.
    private static let mixedAgentScope = "@mixed"

    @ViewBuilder private func agentRows(
        _ roster: BotModeModel, gateway: SecondaryGatewayWorkspace?, sessions: [HermesSession],
        statuses: [String: SidebarSessionStatus], style: DockThemePalette, run: AgentDirectoryRun? = nil
    ) -> some View {
        let order = (gateway?.workspaceStore ?? workspaceStore).profilePickerOrder
        let runtime = gateway?.model ?? model
        let gatewayID = gateway?.id ?? primaryGatewayID
        let bots = roster.bots.filter { !$0.isHidden }
        let source = GatewayBotListSource(
            gatewayID: gateway?.id, name: runtime.gatewaySettings.name,
            isLocal: runtime.gatewaySettings.mode == .local, bots: roster, runtime: runtime)
        let page = chatSections
        let active = page?.activeGateway?.gatewayID == source.gatewayID
        SessionAgentDirectory(
            order: order, sort: directorySort, gateway: gateway, runtime: runtime, roster: roster, bots: bots,
            sessions: sessions,
            scope: chatProfile, showsGatewayHeader: separatesAgentGateways,
            gatewayBadge: !separatesAgentGateways && showsGatewayBadges
                ? AgentGatewayBadge(isLocal: source.isLocal) : nil,
            prefix: gatewayID + ":",
            source: source, folders: roster.folders, query: sessionSearchQuery,
            renameRequest: Binding(get: { folderRenames[gatewayID] }, set: { folderRenames[gatewayID] = $0 }),
            selectedRoomID: active ? page?.openRoomID : nil,
            panes: gateway?.panes ?? sessionPanes,
            openRoom: { id in
                if active { page?.openRoom(id) } else { page?.onOpenPeerRoom(source, id) }
            },
            run: run,
            selectedID: chatSections?.activeGateway?.gatewayID == gateway?.id ? chatSections?.activeBotID : nil,
            style: style, isExpanded: $collapsedAgentGateways.agentGatewayExpanded(gatewayID),
            collapsed: $collapsedAgents, limits: $agentLimits,
            open: { openAgentChat($0, gateway: gateway) },
            create: { bot in
                if let gateway { onNewGatewayChat(gateway, nil, bot.id) } else { onNewConversation(bot.id) }
            },
            row: { session in
                combinedRows(
                    [GatewaySidebarSession(gatewayID: gateway?.id, session: session)],
                    statuses: statuses, style: style)
            }
        )
        .id(run.map { gatewayID + "#" + ($0.ids.first ?? "") } ?? gatewayID)
    }

    private var canCreateBot: Bool { botMode.canCreateBots && onCreateBot != nil }

    private func botRail(style: DockThemePalette) -> some View {
        VStack(spacing: 0) {
            if !gatewayWorkspaces.workspaces.isEmpty {
                GatewayPagePicker(
                    options: sidebarGatewayPicker.options,
                    selection: Binding(
                        get: { railGatewayID },
                        set: { id in
                            navigationState.selectGatewayScope(id, primaryGatewayID: primaryGatewayID)
                            if includesPrimaryGateway { model.loadAllBotSessions(force: true) }
                        })
                )
                .railTrigger(
                    style: style,
                    isSelected: selectedRemoteGateway.map { profileScope(for: $0).profileID == nil }
                        ?? (showsGatewayBadges || navigationState.showsAllProfiles)
                )
            } else {
                botRailButton(
                    "All agents", isSelected: navigationState.showsAllProfiles, style: style, action: selectAllProfiles
                ) {
                    Text("All").dockFont(.compactStatus, weight: .semibold).foregroundStyle(style.primaryText)
                }
                .dockHoverTip("All agents", edge: .trailing)
                .accessibilityLabel("Show conversations from all profiles")
            }

            ScrollView(.vertical, showsIndicators: false) {
                LazyVStack(spacing: 6) {
                    if showsRailGatewayBadges {
                        allGatewaysRailRows(style: style)
                    } else {
                        if railGatewayID == nil || railGatewayID == primaryGatewayID {
                            botRailRows(roster: botMode, gateway: nil, style: style)
                        }
                        ForEach(gatewayWorkspaces.workspaces.filter { $0.id == railGatewayID }) { gateway in
                            GatewaySidebarBotRoster(bots: gateway.bots) { roster in
                                botRailRows(roster: roster, gateway: gateway, style: style)
                            }
                        }
                    }
                }
            }
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .global)
            } action: {
                botRailViewport = $0
            }

            if chatLayout != .agents {
                newAgentAction(style)
                    .dockPadding(.bottom, 6)
            }
        }
        .frame(width: DockBotRailMetrics.width)
        .dockShellChrome()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agent rail")
    }

    private func botRailRows(
        roster: BotModeModel, gateway: SecondaryGatewayWorkspace?, style: DockThemePalette, axis: Axis = .vertical
    ) -> some View {
        DockProfilePickerList(
            bots: roster.bots.filter { !$0.isHidden },
            order: (gateway?.workspaceStore ?? workspaceStore).profilePickerOrder,
            style: style, sort: switcherSort, isRail: true, axis: axis, showsHeader: axis == .horizontal,
            containingViewport: axis == .vertical ? botRailViewport : nil,
            header: { horizontalAllAgents(rosters: [roster], style: style) },
            row: { bot in
                agentTile(bot, roster: roster, gateway: gateway, style: style, axis: axis)
            })
    }

    /// "All gateways" is one list, so a bot can be dragged above or below bots of any gateway.
    private func allGatewaysRailRows(style: DockThemePalette, axis: Axis = .vertical) -> some View {
        let gateways = gatewayWorkspaces.workspaces.filter { axis == .vertical || $0.reachability == .connected }
        return GatewayRostersObserver(rosters: gateways.map(\.bots)) {
            let entries = GatewayBotKey.entries(
                primaryID: primaryGatewayID,
                primary: (botMode, workspaceStore.profilePickerOrder.ordered(botMode.bots)),
                gateways: gateways.map {
                    ($0.id, $0, $0.bots, $0.workspaceStore.profilePickerOrder.ordered($0.bots.bots))
                })
            let byKey = Dictionary(entries.map { ($0.key.id, $0) }, uniquingKeysWith: { first, _ in first })
            DockProfilePickerList(
                bots: entries.map(\.key), order: workspaceStore.allGatewaysBotOrder,
                style: style, sort: switcherSort, isRail: true, axis: axis, showsHeader: axis == .horizontal,
                containingViewport: axis == .vertical ? botRailViewport : nil,
                header: { horizontalAllAgents(rosters: [botMode] + gateways.map(\.bots), style: style) },
                row: { key in
                    if let entry = byKey[key.id] {
                        agentTile(entry.bot, roster: entry.roster, gateway: entry.gateway, style: style, axis: axis)
                            .environment(\.botActivityPresentation, entry.roster.activityPresentation)
                    }
                })
        }
        // Remote rosters refresh themselves while their roster view is on screen.
        .background {
            ForEach(gateways) { gateway in
                GatewaySidebarBotRoster(bots: gateway.bots) { _ in Color.clear.frame(width: 0, height: 0) }
            }
        }
    }

    private func openAgentChat(_ bot: BotSummary, gateway: SecondaryGatewayWorkspace?) {
        guard let gateway else {
            onOpenBotChat(bot, nil)
            return
        }
        if let page = chatSections,
            let source = (page.peerGateways + page.groupPeerGateways).first(where: { $0.gatewayID == gateway.id })
        {
            page.onOpenPeer(source, bot)
        } else if chatSections?.activeGateway?.gatewayID == gateway.id {
            chatSections?.onOpen(bot)
        }
    }

    private func agentGatewayBadge(_ gateway: SecondaryGatewayWorkspace?) -> some View {
        AgentGatewayBadge(isLocal: gateway?.settings.mode == .local || (gateway == nil && isPrimaryGatewayLocal))
    }

    /// Gateway sections only when the user chose them and the list spans gateways; Chats overview never splits.
    private var separatesAgentGateways: Bool {
        chatLayout != .overview && agentsByGateway && showsGatewayBadges
    }

    private func horizontalAgentTile<Avatar: View>(
        _ title: String, selected: Bool, style: DockThemePalette, action: @escaping () -> Void,
        @ViewBuilder avatar: () -> Avatar
    ) -> some View {
        Button(action: action) {
            VStack {
                avatar()
                Text(title).lineLimit(1).dockFont(.metadata, weight: selected ? .semibold : .regular)
            }
            .dockPadding(.vertical, 4)
            .frame(width: DockBotRailMetrics.horizontalItemWidth)
            .dockSelectionBackground(
                DockThemeShape(cornerRadius: DockControlMetrics.cornerRadius), active: selected,
                fill: style.selectedFill, allowsInvert: false, theme: style.theme
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var selectedAgentID: String? {
        if let gateway = selectedRemoteGateway { return profileScope(for: gateway).profileID }
        guard !showsGatewayBadges, !navigationState.showsAllProfiles else { return nil }
        return selectedBot?.id
    }

    private var visiblePickerAgent: SidebarPickerAgent? {
        guard let id = selectedAgentID else { return nil }
        let remote = selectedRemoteGateway
        let canFilter = showsRailGatewayBadges || remote != nil || visibleBots.count > 1
        let horizontal = showsAgentLayoutOptions && inlineAgentLayout == .horizontal && selectedGatewayIsReady
        guard showsBotRail || horizontal || canFilter else { return nil }
        return SidebarPickerAgent(gatewayID: remote?.id ?? primaryGatewayID, profileID: id)
    }

    private func horizontalAllAgents(rosters: [BotModeModel], style: DockThemePalette) -> some View {
        horizontalAgentTile("All", selected: selectedAgentID == nil, style: style, action: clearAgentFilter) {
            SidebarBotAvatarStack(rosters: rosters, size: 32, style: style)
        }
        .accessibilityLabel("All agents")
        .help("Show all agents")
    }

    @ViewBuilder private func selectedMainChat(style: DockThemePalette) -> some View {
        if let id = selectedAgentID {
            if let gateway = selectedRemoteGateway {
                GatewaySidebarBotRoster(bots: gateway.bots) { roster in
                    mainChat(id, roster: roster, gateway: gateway, style: style)
                }
            } else {
                mainChat(id, roster: botMode, gateway: nil, style: style)
            }
        }
    }

    @ViewBuilder private func mainChat(
        _ id: String, roster: BotModeModel, gateway: SecondaryGatewayWorkspace?, style: DockThemePalette
    ) -> some View {
        if let bot = roster.bots.first(where: { $0.id == id && !$0.isHidden }) {
            let source = GatewayBotListSource(
                gatewayID: gateway?.id, name: gateway?.settings.name ?? model.gatewaySettings.name,
                isLocal: gateway.map { $0.settings.mode == .local } ?? isPrimaryGatewayLocal,
                bots: roster, runtime: gateway?.model ?? model)
            let active =
                chatSections?.activeGateway?.gatewayID == gateway?.id && chatSections?.activeBotID == id
                && chatSections?.openRoomID.isEmpty == true && chatSections?.isCreatingBot == false
            Button {
                openAgentChat(bot, gateway: gateway)
            } label: {
                BotChatSidebarRowLabel(
                    bot: bot, avatar: roster.avatarImages[id], style: style, showsUnread: !active,
                    source: source, isScoped: true
                )
                .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                .dockPadding(.horizontal, DockSidebarListMetrics.sessionInset)
                .dockPadding(.vertical, DockSidebarListMetrics.rowVertical)
                .overlay(alignment: .leading) {
                    if active {
                        style.accent
                            .frame(width: 3, height: 32)
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .dockPadding(.vertical, 6)
            .overlay(alignment: .bottom) {
                style.divider.frame(height: DockLayout.hairline)
                    .dockPadding(.horizontal, DockSidebarListMetrics.sessionInset)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .accessibilityAddTraits(active ? .isSelected : [])
            .help("Open main chat with \(bot.name)")
            .id((gateway?.id ?? primaryGatewayID) + ":" + id)
        }
    }

    @ViewBuilder private func agentTile(
        _ bot: BotSummary, roster: BotModeModel, gateway: SecondaryGatewayWorkspace?, style: DockThemePalette,
        axis: Axis
    ) -> some View {
        if axis == .horizontal {
            let multiple = !gatewayWorkspaces.workspaces.isEmpty
            let name = multiple ? "\(bot.name) · \(gateway?.settings.name ?? model.gatewaySettings.name)" : bot.name
            let selected = isAgentSelected(bot, gateway: gateway)
            horizontalAgentTile(
                bot.name, selected: selected, style: style,
                action: { toggleAgentFilter(bot, gateway: gateway) }
            ) {
                BotAvatarView(bot: bot, imageData: roster.avatarImages[bot.id], size: 32)
                    .overlay(alignment: .bottomTrailing) {
                        if multiple { agentGatewayBadge(gateway).offset(x: 2, y: 2) }
                    }
            }
            .accessibilityLabel(name)
            .help(
                selected
                    ? "Clear filter for \(name)"
                    : switcherSort == .manual ? "Filter by \(name) or drag to reorder" : "Filter by \(name)"
            )
            .dockContextMenu {
                Button("Open main chat", icon: .chatCircle) { openAgentChat(bot, gateway: gateway) }
            }
        } else {
            botRailRow(bot, roster: roster, gateway: gateway, style: style)
        }
    }

    @ViewBuilder
    private func botRailRow(
        _ bot: BotSummary, roster: BotModeModel, gateway: SecondaryGatewayWorkspace?, style: DockThemePalette
    ) -> some View {
        let selected = isAgentSelected(bot, gateway: gateway)
        let imageData = roster.avatarImages[bot.id]
        let title = gateway.map { "\(bot.name) · \($0.settings.name)" } ?? bot.name
        let gatewayName =
            gatewayWorkspaces.workspaces.isEmpty ? nil : (gateway?.settings.name ?? model.gatewaySettings.name)
        botRailButton(
            title, isSelected: selected, style: style,
            action: { toggleAgentFilter(bot, gateway: gateway) }
        ) {
            if roster.isAvatarPending(bot) {
                DockLoadingIndicator().controlSize(.small)
            } else {
                BotAvatarView(
                    bot: bot, imageData: imageData, size: DockBotRailMetrics.avatarSize,
                    animated: false, animatesToolRing: true)
            }
        }
        .overlay(alignment: .leading) {
            if showsRailGatewayBadges {
                agentGatewayBadge(gateway).offset(x: -4)
            }
        }
        .overlay(alignment: .trailing) {
            if gateway == nil {
                botActivityBadge(for: [bot], style: style, inRail: true)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .dockHoverTip(
            gateway == nil ? BotRosterPresentation.railTooltip(for: bot) : title, edge: .trailing, gap: 8,
            preview: DockHoverTipPreview(
                contentID: AnyHashable([AnyHashable(imageData), AnyHashable(gatewayName)]),
                content: AnyView(BotRailProfileTip(bot: bot, imageData: imageData, gatewayName: gatewayName)))
        )
        .accessibilityLabel(gateway == nil ? botPickerAccessibilityLabel(bot, selected: selected) : title)
    }

    private func botRailButton<Avatar: View>(
        _ title: String, isSelected: Bool, style: DockThemePalette,
        action: @escaping () -> Void,
        @ViewBuilder avatar: () -> Avatar
    ) -> some View {
        Button(action: action) {
            avatar()
                .frame(width: DockBotRailMetrics.rowSize, height: DockBotRailMetrics.rowSize)
                .dockSelectionBackground(
                    DockThemeShape(cornerRadius: DockControlMetrics.cornerRadius), active: isSelected,
                    fill: style.selectedFill, allowsInvert: false, theme: style.theme
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func projectDisplayName(_ rawName: String) -> String {
        let name = URL(fileURLWithPath: rawName).lastPathComponent
        return name.isEmpty ? rawName : name
    }

    private var selectedBot: BotSummary? {
        if let id = botMode.selectedProfileID, let selected = botMode.botsByID[id], !selected.isHidden {
            return selected
        }
        let visible = botMode.bots.lazy.filter { !$0.isHidden }
        return visible.first(where: \.isDefault) ?? visible.first
    }

    private var visibleBots: [BotSummary] { botMode.bots.filter { !$0.isHidden } }

    /// Avoid showing the previous profile's folders while the project snapshot catches up.
    private var showsProjectsForSelectedBot: Bool {
        guard let selectedAgentID, visibleBots.count > 1 else { return true }
        return GatewaySidebarProfileScope(profileID: selectedAgentID).includes(sidebarSnapshot.inputs.projectProfileID)
    }

    @ViewBuilder
    private func sidebarBotPicker(style: DockThemePalette) -> some View {
        if let gateway = selectedRemoteGateway {
            GatewaySidebarBotRoster(bots: gateway.bots) { roster in
                profileHeader(roster: roster, gateway: gateway, style: style)
                    .onChange(of: roster.inventory, initial: true) { _, inventory in
                        if inventory.availability == .ready,
                            let profile = navigationState.sidebarProfile(on: gateway.id),
                            !inventory.bots.contains(where: { $0.id == profile && !$0.isHidden })
                        {
                            navigationState.sidebarGatewayProfiles[gateway.id] = nil
                        }
                    }
            }
        } else {
            profileHeader(roster: botMode, gateway: nil, style: style)
        }
    }

    private func profileHeader(
        roster: BotModeModel, gateway: SecondaryGatewayWorkspace?, style: DockThemePalette
    ) -> some View {
        let bots = roster.bots.filter { !$0.isHidden }
        let bot =
            if let gateway {
                bots.first { $0.id == navigationState.sidebarProfile(on: gateway.id) }
            } else {
                showsAllProfiles || showsGatewayBadges ? nil : selectedBot
            }
        let canFilter = showsRailGatewayBadges || gateway != nil || bots.count > 1
        let showPicker =
            inlineAgentLayout == .picker && showsAgentLayoutOptions
        return Group {
            if canFilter && (showPicker || (bot != nil && !showsAgentLayoutOptions)) {
                HStack(spacing: 4) {
                    Button {
                        isProfileSelectorPresented.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            if let bot {
                                if roster.isAvatarPending(bot) {
                                    DockLoadingIndicator().controlSize(.small).frame(width: 22, height: 22)
                                } else {
                                    BotAvatarView(bot: bot, imageData: roster.avatarImages[bot.id], size: 22)
                                }
                            } else {
                                allProfilesMark(roster: roster, size: 22, style: style)
                            }
                            Text(bot?.name ?? "All agents").dockFont(.body, weight: .medium).lineLimit(1)
                            DockIcon(.caretDown, size: 10, color: style.secondaryText)
                            Spacer(minLength: 0)
                            if gateway == nil, let bot {
                                botActivityBadge(for: bots.filter { $0.id != bot.id }, style: style)
                            }
                        }
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.dockHover)
                    .dockPopover(isPresented: $isProfileSelectorPresented, arrowEdge: .top) {
                        profileSelectorPopover(roster: roster, gateway: gateway, selectedBot: bot, style: style)
                    }
                    .help("Filter by agent")
                    .accessibilityLabel("Filter by agent")
                    .accessibilityValue(bot?.name ?? "All agents")
                    if bot != nil {
                        DockIconButton(
                            icon: .x, label: "Clear agent filter", hasBackground: false, size: 24, style: style
                        ) {
                            clearAgentFilter()
                        }
                    }
                }
                .dockPadding(.horizontal, 12)
            }
        }
    }

    /// Running activity and unread sessions are independent signals.
    @ViewBuilder
    private func botActivityBadge(for bots: [BotSummary], style: DockThemePalette, inRail: Bool = false) -> some View {
        // One board decides status for the picker and the notch alike; it
        // re-resolves on every session event and roster poll.
        let board = botMode.activity
        let blockedBots = bots.filter { board.status(of: $0.id) == .blocked }
        let workingBots = bots.filter { board.status(of: $0.id) == .working }
        let working = workingBots.count
        let unread = bots.reduce(0) { $0 + botUnreadCounts[$1.id, default: 0] }
        let unreadLabel = unread > 99 ? "99+" : "\(unread)\(botUnreadIncomplete ? "+" : "")"
        let unreadDescription =
            botUnreadIncomplete
            ? (unread > 0 ? "At least \(unread) unread sessions" : "Unread session count unavailable")
            : "\(unread) unread \(unread == 1 ? "session" : "sessions")"
        let summary =
            (blockedBots.map { "\($0.name) is waiting on you" }
            + workingBots.map { "\($0.name) is running" } + [unreadDescription]).joined(separator: "\n")
        let layout =
            inRail ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 0)) : AnyLayout(HStackLayout(spacing: 6))
        layout {
            if !blockedBots.isEmpty {
                HStack(spacing: 4) {
                    DockActivityIndicator(state: .approval, role: inRail ? .compact : .inline)
                    if bots.count > 1 { Text("\(blockedBots.count)").dockFont(.compactStatus, weight: .bold) }
                }
                .foregroundStyle(DockActivityState.approval.color)
            }
            if working > 0 {
                HStack(spacing: 4) {
                    DockActivityIndicator(state: .running, role: inRail ? .compact : .inline)
                    if bots.count > 1 { Text("\(working)").dockFont(.compactStatus, weight: .bold) }
                }
                .foregroundStyle(DockActivityState.running.color)
            }
            if inRail { Spacer(minLength: 0) }
            if unread > 0 {
                Text(unreadLabel)
                    .dockFont(.compactStatus, weight: .semibold)
                    .monospacedDigit()
                    .foregroundStyle(DockAccentColor.unreadBadgeText)
                    .dockPill(tint: DockAccentColor.unreadBadgeFill, solid: true, compact: true)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .help(inRail ? "" : summary)
        .accessibilityLabel(summary.replacingOccurrences(of: "\n", with: ", "))
    }

    private func allProfilesMark(roster: BotModeModel, size: CGFloat, style: DockThemePalette) -> some View {
        let rosters = showsGatewayBadges ? [botMode] + scopedGateways.map(\.bots) : [roster]
        return SidebarBotAvatarStack(rosters: rosters, size: size, style: style)
    }

    private func selectProfile(_ profileID: String) {
        navigationState.showsAllProfiles = false
        onSelectProfile(profileID)
    }

    private func selectAllProfiles() {
        navigationState.showsAllProfiles = true
        model.loadAllBotSessions(force: true)
        isProfileSelectorPresented = false
    }

    @ViewBuilder
    private func profileSelectorPopover(
        roster: BotModeModel, gateway: SecondaryGatewayWorkspace?, selectedBot: BotSummary?, style: DockThemePalette
    ) -> some View {
        if showsRailGatewayBadges {
            DockGroupedProfilePicker(style: style) { viewport in
                allProfilesPickerRow(isSelected: selectedBot == nil, roster: roster, gateway: nil, style: style)
                profilePickerGroup(roster: botMode, gateway: nil, style: style, viewport: viewport)
                ForEach(gatewayWorkspaces.workspaces) { gateway in
                    GatewaySidebarBotRoster(bots: gateway.bots) { roster in
                        profilePickerGroup(roster: roster, gateway: gateway, style: style, viewport: viewport)
                    }
                }
            }
        } else if let gateway, !roster.bots.contains(where: { !$0.isHidden }) {
            Group {
                if roster.isRefreshing {
                    ChatSidebarNotice(text: "Loading agents…", loading: true)
                } else {
                    DockEmptyState(
                        title: "No agents to show",
                        detail: gateway.issue != nil ? "Reconnect to load the agent list." : roster.inventory.diagnostic
                    )
                }
            }
            .dockPadding(12)
            .frame(width: 300, alignment: .leading)
        } else {
            profilePickerList(roster: roster, gateway: gateway, selectedBot: selectedBot, style: style)
        }
    }

    private func profilePickerGroup(
        roster: BotModeModel, gateway: SecondaryGatewayWorkspace?, style: DockThemePalette, viewport: CGRect
    ) -> some View {
        let bots = roster.bots.filter { !$0.isHidden }
        let order = (gateway?.workspaceStore ?? workspaceStore).profilePickerOrder
        return Section {
            if bots.isEmpty {
                queueEmpty(
                    roster.isRefreshing
                        ? "Loading agents…"
                        : (roster.inventory.diagnostic.isEmpty ? "No agents" : roster.inventory.diagnostic),
                    style: style, loading: roster.isRefreshing)
            } else {
                DockProfilePickerList(
                    bots: bots, order: order, style: style, sort: switcherSort, containingViewport: viewport
                ) { bot in
                    profilePickerRow(
                        bot, roster: roster, gateway: gateway, isSelected: isAgentSelected(bot, gateway: gateway),
                        style: style)
                }
            }
        } header: {
            DockSectionLabel(title: gateway?.settings.name ?? model.gatewaySettings.name)
                .dockPadding(.horizontal, 10)
                .dockPadding(.top, DockSpacing.control)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private func profilePickerList(
        roster: BotModeModel, gateway: SecondaryGatewayWorkspace?, selectedBot: BotSummary?, style: DockThemePalette
    ) -> some View {
        let allProfiles = gateway == nil ? showsAllProfiles : selectedBot == nil
        return DockProfilePickerList(
            bots: roster.bots.filter { !$0.isHidden },
            order: (gateway?.workspaceStore ?? workspaceStore).profilePickerOrder,
            style: style, sort: switcherSort, showsHeader: true,
            header: { allProfilesPickerRow(isSelected: allProfiles, roster: roster, gateway: gateway, style: style) },
            row: { option in
                profilePickerRow(
                    option, roster: roster, gateway: gateway, isSelected: !allProfiles && option.id == selectedBot?.id,
                    style: style)
            })
    }

    private func isAgentSelected(_ bot: BotSummary, gateway: SecondaryGatewayWorkspace?) -> Bool {
        selectedRemoteGateway?.id == gateway?.id && selectedAgentID == bot.id
    }

    private func clearAgentFilter() {
        navigationState.selectGatewayScope(railGatewayID, primaryGatewayID: primaryGatewayID)
        if includesPrimaryGateway { model.loadAllBotSessions(force: true) }
        isProfileSelectorPresented = false
    }

    private func toggleAgentFilter(_ bot: BotSummary, gateway: SecondaryGatewayWorkspace?) {
        if isAgentSelected(bot, gateway: gateway) {
            clearAgentFilter()
        } else {
            selectPickerBot(bot, gateway: gateway)
        }
    }

    private func selectPickerBot(_ bot: BotSummary, gateway: SecondaryGatewayWorkspace?) {
        if showsRailGatewayBadges { navigationState.selectSidebarBotGateway(gateway?.id ?? primaryGatewayID) }
        if let gateway {
            navigationState.sidebarGatewayProfiles[gateway.id] = bot.id
        } else {
            selectProfile(bot.id)
        }
        isProfileSelectorPresented = false
    }

    private func profilePickerRow(
        _ option: BotSummary, roster: BotModeModel, gateway: SecondaryGatewayWorkspace?, isSelected: Bool,
        style: DockThemePalette
    ) -> some View {
        Button {
            selectPickerBot(option, gateway: gateway)
        } label: {
            HStack(spacing: 9) {
                BotAvatarView(
                    bot: option,
                    imageData: roster.avatarImages[option.id],
                    size: 22
                )
                Text(option.title.map { "\(option.name) — \($0)" } ?? option.name)
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(style.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if gateway == nil {
                    botActivityBadge(for: [option], style: style)
                        .contentShape(Rectangle())
                        .dockTapAction {
                            // The spinner doubles as "view the running session".
                            guard botMode.activity.status(of: option.id) == .working,
                                let worker = option.liveWorkerChat
                            else {
                                selectPickerBot(option, gateway: nil)
                                return
                            }
                            selectPickerBot(option, gateway: nil)
                            onOpenBotChat(option, worker)
                        }
                }
                if isSelected {
                    DockIcon(.check)
                        .dockFont(.metadata, weight: .semibold)
                        .foregroundStyle(style.accent)
                }
            }
            .dockPadding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .accessibilityLabel(
            gateway == nil ? botPickerAccessibilityLabel(option, selected: isSelected) : option.name
        )
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func allProfilesPickerRow(
        isSelected: Bool, roster: BotModeModel, gateway: SecondaryGatewayWorkspace?, style: DockThemePalette
    ) -> some View {
        Button {
            clearAgentFilter()
        } label: {
            HStack(spacing: 9) {
                allProfilesMark(roster: roster, size: 22, style: style)
                Text("All agents")
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(style.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if gateway == nil, !showsGatewayBadges { botActivityBadge(for: visibleBots, style: style) }
                if isSelected {
                    DockIcon(.check)
                        .dockFont(.metadata, weight: .semibold)
                        .foregroundStyle(style.accent)
                }
            }
            .dockPadding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .accessibilityLabel("Show conversations from all agents")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func sidebarNewChat(style: DockThemePalette) -> some View {
        if let gateway = selectedRemoteGateway {
            DockMenu {
                GatewaySidebarBotRoster(bots: gateway.bots) { roster in
                    newChatDestinations.agents(roster: roster, gateway: gateway) { onNewConversation($0) }
                }
            } label: {
                DockIconButtonLabel(icon: .notePencil, hasBackground: false, size: 32, style: style)
            }
            .disabled(!gateway.canStartChat)
            .help("New chat").accessibilityLabel("New chat")
        } else if showsAllProfiles && (gatewayWorkspaces.workspaces.isEmpty || selectedSidebarGatewayID != nil) {
            DockMenu {
                newChatDestinations.agents(roster: botMode, gateway: nil) { onNewConversation($0) }
            } label: {
                DockIconButtonLabel(icon: .notePencil, hasBackground: false, size: 32, style: style)
            }
            .help("New chat").accessibilityLabel("New chat")
        } else if gatewayWorkspaces.workspaces.isEmpty || selectedSidebarGatewayID != nil {
            DockIconButton(icon: .notePencil, label: "New chat", size: 32, style: style) {
                onNewConversation(chatProfile)
            }
        } else {
            DockMenu {
                newChatDestinations.menu { onNewConversation($0) }
            } label: {
                DockIconButtonLabel(icon: .notePencil, hasBackground: false, size: 32, style: style)
            }
            .help("New chat")
            .accessibilityLabel("New chat on a gateway")
        }
    }

    private var newChatDestinations: SessionNewChatDestinations {
        SessionNewChatDestinations(primary: model, bots: botMode, store: workspaceStore, gateways: gatewayWorkspaces) {
            onNewGatewayChat($0, nil, $1)
        }
    }

    private var sidebarGatewayPicker: GatewayPagePicker {
        let options: [GatewayPagePicker.Option] =
            [
                .all,
                .init(id: primaryGatewayID, name: model.gatewaySettings.name, isLocal: isPrimaryGatewayLocal),
            ]
            + gatewayWorkspaces.workspaces.map {
                .init(id: $0.id, name: $0.settings.name, isLocal: $0.settings.mode == .local)
            }
        return GatewayPagePicker(
            options: options,
            selection: Binding(
                get: { railGatewayID },
                set: { id in
                    navigationState.selectGatewayScope(id, primaryGatewayID: primaryGatewayID)
                    if includesPrimaryGateway { model.loadAllBotSessions(force: true) }
                })
        )
    }

    private func botPickerAccessibilityLabel(_ bot: BotSummary, selected: Bool) -> String {
        let count = botUnreadCounts[bot.id, default: 0]
        let prefix = selected ? "\(bot.name), selected" : "Select \(bot.name)"
        if botUnreadIncomplete {
            return count > 0
                ? "\(prefix), at least \(count) unread sessions" : "\(prefix), unread session count unavailable"
        }
        return "\(prefix), \(count) unread \(count == 1 ? "session" : "sessions")"
    }

    private func snoozed(_ conversations: [HermesSession], _ automations: [HermesSession]) -> [HermesSession] {
        let scope = reminderScope
        let markers = reminders.markers
        return [conversations, automations].joined().filter { markers[scope.key($0)]?.until != nil }
            .sorted {
                (markers[scope.key($0)]?.until ?? .distantFuture) < (markers[scope.key($1)]?.until ?? .distantFuture)
            }
    }

    private struct HistoryScope: Equatable {
        let workspace: ObjectIdentifier
        let revision: Int
        let profile: String?
        let type: SessionRecentsType
    }

    private func overviewSection(
        _ section: SessionRailSection, expanded: Binding<Bool>, followsOpenSection: Bool,
        conversations: [HermesSession], automations: [HermesSession],
        statuses: [String: SidebarSessionStatus], style: DockThemePalette
    ) -> some View {
        let open = expanded.wrappedValue
        let type: SessionRecentsType = section == .automations ? .automation : .conversations
        let list =
            open && (section == .recents || section == .automations)
            ? conversationList(type == .automation ? automations : conversations, type: type, statuses: statuses) : nil
        let order = navigationState.sectionOrder.filter(\.isOverviewSection)
        return SessionSidebarOverviewSection(
            expanded: open, divider: open || followsOpenSection ? style.divider : nil,
            resizedHeight: disclosure.heightBinding(for: section)
        ) {
            if let list {
                conversationListRows(list, type: type, statuses: statuses, style: style)
            } else if section == .pinned {
                pinnedContent(pinnedSessionPresentation, statuses: statuses, style: style)
            } else if section == .agents {
                agentDirectory(conversations, statuses: statuses, style: style)
            } else if section == .projects {
                projectsOutline(sidebarSnapshot.linkedProjectGroups, statuses: statuses, style: style)
            }
        } header: {
            DockSectionHeader(
                title: section.title, count: list?.count, isExpanded: expanded, style: style,
                icon: section.icon, isQuiet: true
            ) {
                if let list {
                    conversationActions(list, type: type, style: style)
                } else if open && section == .projects {
                    sortMenu($projectSort, name: "projects")
                    projectToolbarActions(style)
                } else if open && section == .agents {
                    sortMenu($directorySort, name: "agents and groups")
                    if let page = chatSections { directoryActions(page, style: style) }
                } else if open && section == .pinned && includesPrimaryGateway
                    && pinnedSessionPresentation.sessions.count > 1
                {
                    sortMenu($pinSort, name: "pinned chats")
                }
            }
            .frame(maxWidth: .infinity)
            // The header's 30pt minimum height already spaces stacked titles; extra top padding doubled the gap.
            .dockPadding(.bottom, open ? 2 : 0)
            .sessionRailReorder(section, state: navigationState, order: order)
            .accessibilityAddTraits(.isHeader)
        }
    }

    private func globalRailBar(style: DockThemePalette) -> some View {
        let projects = sidebarSnapshot.linkedProjectGroups
        let statuses = sidebarSnapshot.sessionStatuses
        // A lazy section can reuse a closure that captures only the observable reference.
        // Capture the rendered values so both its rows and header follow each toggle.
        let expandedSections = disclosure.expandedSections

        let connectionStatuses = ForEach(scopedGateways.filter { $0.reachability != .connected }) { gateway in
            GatewaySidebarConnectionStatus(workspace: gateway, showsName: showsGatewayBadges)
                .dockPadding(.horizontal, 12)
        }

        let listing = !pinnedOnly && !isSearchingSessions
        let overview = listing && chatLayout == .overview
        let showsHistory = listing && [.all, .sessions, .overview, .done].contains(chatLayout)
        let showsRuns = listing && chatLayout == .automations
        let checkSnoozed =
            showsHistory && !overview && chatLayout != .done && includesPrimaryGateway && !reminders.markers.isEmpty
        let needsConversations =
            chatLayout == .agents || (showsHistory && !overview)
            || (overview && !expandedSections.isDisjoint(with: [.recents, .agents]))
        let needsAutomations = showsRuns || checkSnoozed || (overview && expandedSections.contains(.automations))
        let needsRows = includesPrimaryGateway && (needsConversations || needsAutomations)
        let scope = needsRows ? sessionSearchScope : nil
        let recents = showsAllProfiles ? sidebarSnapshot.allBotRecents : sidebarSnapshot.scopedRecents
        let conversations =
            scope.flatMap { scope in
                !needsConversations ? nil : scopedRecents.rows(.conversations, in: recents, scope: scope)
            } ?? []
        let automations =
            scope.flatMap { scope in
                needsAutomations
                    ? scopedRecents.rows(.automation, in: recents, scope: scope) : nil
            } ?? []
        let sections = navigationState.sectionOrder.filter {
            [.unread, .running, .archived].contains($0) && $0.isVisible(in: hiddenSidebarOptions)
        }
        let sleeping = checkSnoozed ? snoozed(conversations, automations) : []
        let inbox =
            listing && (chatLayout == .all || chatLayout == .done) && selectedGatewayIsReady
            ? conversationList(conversations, type: .conversations, statuses: statuses) : nil
        let runs = showsRuns ? conversationList(automations, type: .automation, statuses: statuses) : nil
        return VStack(spacing: 0) {
            chatToolbar(style, inbox: inbox, runs: runs)
            if !showsBotRail {
                sidebarBotPicker(style: style)
            }
            if overview {
                connectionStatuses
                if selectedGatewayIsReady {
                    let sections = navigationState.sectionOrder.filter(\.isOverviewSection)
                    // Dividers frame only open sections: above each one and above the section after it.
                    let expanded = { (section: SessionRailSection) in
                        disclosure.binding(for: section, rendered: expandedSections.contains(section))
                    }
                    SessionSidebarSectionStack {
                        ForEach(Array(sections.enumerated()), id: \.element) { index, section in
                            overviewSection(
                                section,
                                expanded: expanded(section),
                                followsOpenSection: index > 0 && expanded(sections[index - 1]).wrappedValue,
                                conversations: conversations, automations: automations, statuses: statuses,
                                style: style
                            )
                            .layoutValue(
                                key: SessionSidebarSectionStack.PreferredHeight.self,
                                value: expandedSections.contains(section) ? disclosure.sectionHeights[section] : nil)
                        }
                    }
                }
            } else {
                // The agent strip stays above the list instead of scrolling away with it.
                if (selectedGatewayIsReady || chatLayout == .agents) && showsAgentLayoutOptions && !showsBotRail
                    && inlineAgentLayout == .horizontal
                {
                    horizontalAgents(style: style)
                        .dockPadding(.horizontal, 6)
                }
                SessionSidebarSectionScroll {
                    connectionStatuses
                    if selectedGatewayIsReady || chatLayout == .agents {
                        if chatLayout == .agents && !pinnedOnly {
                            agentDirectory(conversations, statuses: statuses, style: style)
                                .dockPauseHitTestingWhileScrolling()
                        } else if isSearchingSessions {
                            chatSections?.scoped(to: chatProfile, search: sessionSearchQuery, style: style)
                            searchResultRows(pinned: pinnedSessionPresentation, statuses: statuses, style: style)
                                .dockPauseHitTestingWhileScrolling()
                            if SessionRailSection.archived.isVisible(in: hiddenSidebarOptions) {
                                let expanded = disclosure.binding(
                                    for: .archived, rendered: expandedSections.contains(.archived))
                                filterOutline(.archived, expanded: expanded, style: style)
                            }
                        } else if pinnedOnly {
                            pinnedContent(pinnedSessionPresentation, statuses: statuses, style: style)
                                .dockPauseHitTestingWhileScrolling()
                        } else if let runs {
                            conversationListRows(runs, type: .automation, statuses: statuses, style: style)
                                .dockPauseHitTestingWhileScrolling()
                        } else if chatLayout == .projects {
                            projectsOutline(projects, statuses: statuses, style: style)
                        } else {
                            if !sleeping.isEmpty {
                                DisclosureGroup("Snoozed · \(sleeping.count)") {
                                    ForEach(sleeping, id: \.[sidebarSection: "sleeping"]) { session in
                                        let key = reminderScope.key(session)
                                        if let until = reminders.markers[key]?.until {
                                            let owner = "\(key.scope.profileID ?? "default") · \(session.id)"
                                            HStack {
                                                SidebarWakeLabel(
                                                    title: session.displayTitle, owner: owner, until: until
                                                )
                                                .dockContextMenu {
                                                    Button("Snooze for one more hour", icon: .alarm) {
                                                        guard reminders.markers[key]?.until == until else { return }
                                                        reminderScope.schedule(
                                                            key, until: until.addingTimeInterval(3600))
                                                    }
                                                }
                                                Spacer(minLength: 2)
                                                Button("Wake now") { reminders.snooze(key, until: nil) }
                                                    .buttonStyle(.dockSecondary)
                                                    .accessibilityLabel("Wake now: \(session.displayTitle), \(owner)")
                                            }.dockPadding(.vertical, 4)
                                        }
                                    }
                                }.dockFont(.metadata).dockPadding(.horizontal, 8)
                            }
                            if let inbox, chatLayout == .done {
                                if inbox.count == 0 && !inbox.refreshing {
                                    DockEmptyState(
                                        title: "No finished chats", detail: "Read chats appear here when work ends.",
                                        icon: .checks
                                    ) {
                                        Button("Show Inbox") { selectChatLayout(.all) }.buttonStyle(.dockLink)
                                    }
                                    .dockPadding(10)
                                } else if inbox.count == 0 {
                                    queueEmpty("Loading sessions…", style: style, loading: true)
                                } else {
                                    conversationListRows(inbox, type: .conversations, statuses: statuses, style: style)
                                }
                            } else if let inbox {
                                if selectedAgentID != nil {
                                    selectedMainChat(style: style)
                                        .dockContextMenu {
                                            Button(
                                                "Refresh conversations", icon: .arrowsClockwise, action: inbox.refresh
                                            )
                                            .disabled(inbox.refreshing)
                                            Button("Mark all as read", icon: .checks, action: inbox.markRead)
                                                .disabled(!inbox.canMarkRead)
                                        }
                                }
                                conversationListRows(inbox, type: .conversations, statuses: statuses, style: style)
                                    .dockPauseHitTestingWhileScrolling()
                                ForEach(sections, id: \.self) { section in
                                    let expanded = disclosure.binding(
                                        for: section, rendered: expandedSections.contains(section))
                                    filterOutline(section, expanded: expanded, style: style, order: sections)
                                }
                            } else {
                                selectedMainChat(style: style)
                                groupedChats(conversations, statuses: statuses, style: style)
                                    .dockPauseHitTestingWhileScrolling()
                            }
                        }
                    }
                }.id(pinnedOnly ? "Pinned" : chatLayout.rawValue)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background {
            if hostVisible && !isSidebarCollapsed && (needsConversations || needsAutomations) {
                ForEach(readySidebarGateways) { gateway in
                    if !gateway.isRefreshing {
                        let scope = HistoryScope(
                            workspace: ObjectIdentifier(gateway), revision: gateway.sidebarHistoryRevision,
                            profile: profileScope(for: gateway).profileID,
                            type: needsConversations ? .conversations : .automation)
                        Color.clear.task(id: scope) {
                            await gateway.prepareSidebarHistory(profileID: scope.profile, type: scope.type)
                        }
                    }
                }
                .allowsHitTesting(false)
            }
        }
        .onChange(of: gatewayWorkspaces.workspaces.map(\.id)) { _, _ in
            if selectedSidebarGatewayID == nil, navigationState.sidebarConversationGatewayID != nil {
                navigationState.selectGatewayScope(nil, primaryGatewayID: primaryGatewayID)
            }
        }
        .task(id: gatewayWorkspaces.workspaces.map(\.id)) { refreshSidebarBookmarks() }
        .onReceive(NotificationCenter.default.publisher(for: MessagePinStore.didChange)) { event in
            guard let url = event.object as? URL,
                url == model.messagePinStore.fileURL
                    || gatewayWorkspaces.workspaces.contains(where: { $0.model.messagePinStore.fileURL == url })
            else { return }
            refreshSidebarBookmarks()
        }
        .task(id: hostVisible && !isSidebarCollapsed) {
            guard hostVisible, !isSidebarCollapsed else { return }
            // Hermes has no roster push event. Share the read budget with the Bots page.
            while !Task.isCancelled {
                let interval = model.syncPolicy.inventoryInterval
                try? await Task.sleep(for: .seconds(interval), tolerance: .seconds(1))
                guard !Task.isCancelled else { return }
                await botMode.refreshNow(minimumInterval: interval)
                if visibleBots.count > 1, !model.isLoadingSessions, !model.isPollingSessions,
                    !Task.isCancelled, !model.sessionIndexReadRecently(within: interval)
                {
                    model.loadAllBotSessions()
                }
            }
        }
        .dockSheet(isPresented: $isShowingProjectSheet) {
            ProjectFolderSheet(
                // Folder-backed projects open directly into their first chat.
                onCreate: { name, folder in
                    // Hermes rejects a second project for the same folder; open a chat in the existing one instead.
                    var created = folder.map { path in controlCenter.projects.contains { $0.name == path } } ?? false
                    if !created {
                        created = await controlCenter.createProject(name: name, folder: folder)
                        if !created, controlCenter.lastError?.contains("already belongs to project") == true {
                            created = true
                        }
                    }
                    if created, let folder { startNewChat(inProject: folder) }
                    return created
                },
                failureReason: { controlCenter.lastError }
            )
        }
    }

    private func secondaryGatewayRows(_ contents: GatewaySidebarRows.Contents, style: DockThemePalette) -> some View {
        ForEach(readySidebarGateways) { workspace in
            gatewayRows(workspace, contents: contents, style: style)
        }
    }

    private func gatewayRows(
        _ workspace: SecondaryGatewayWorkspace, contents: GatewaySidebarRows.Contents, style: DockThemePalette
    ) -> some View {
        GatewaySidebarRows(
            gateway: workspace, bots: workspace.bots, contents: contents, selection: gatewaySession, style: style,
            onOpen: onSelectGatewaySession, onNew: { onNewGatewayChat($0, $1, nil) },
            showsGatewayBadge: showsGatewayBadges, profileScope: profileScope(for: workspace)
        )
        .environment(\.botActivityPresentation, workspace.bots.activityPresentation)
    }

    private func combinedRows(
        _ rows: [GatewaySidebarSession], statuses: [String: SidebarSessionStatus], style: DockThemePalette,
        remoteAttention: [String: [ProfileScopedID: SidebarSessionStatus]] = [:]
    ) -> some View {
        ForEach(rows) { row in
            if let id = row.gatewayID {
                if let gateway = gatewayWorkspaces.workspace(id), gateway.reachability == .connected {
                    gatewayRows(
                        gateway, contents: .session(row.session, remoteAttention[id]?[sidebarOwner(of: row.session)]),
                        style: style)
                }
            } else {
                conversationSessionRow(row.session, statuses: statuses, style: style)
            }
        }
    }

    @ViewBuilder
    private func projectsOutline(
        _ projects: [SessionNavConversationGroup], statuses: [String: SidebarSessionStatus], style: DockThemePalette
    ) -> some View {
        if (includesPrimaryGateway && showsProjectsForSelectedBot) || !readySidebarGateways.isEmpty {
            let groups =
                includesPrimaryGateway && showsProjectsForSelectedBot
                ? projectRows.groups(
                    projects, botChats: SessionSidebarBotChats(botMode.bots),
                    profile: sidebarSnapshot.inputs.projectProfileID) : []
            SessionNavProjectList(
                groups: groups, order: workspaceStore.chatProjectOrder, sort: $projectSort,
                gatewayID: primaryGatewayID,
                profileID: sidebarSnapshot.inputs.projectProfileID ?? sidebarSnapshot.inputs.profileScopeID,
                selectedSessionID: navigationState.selectedProjectSessionID,
                shownSessionIDs: sessionPanes.shownSessionIDs,
                activeSessionID: sidebarSnapshot.inputs.activeSessionID,
                attentionDots: sidebarSnapshot.attentionDots,
                sessionStatuses: statuses,
                isLoadingProjects: includesPrimaryGateway && sidebarSnapshot.inputs.isLoadingProjects,
                isCreatingChat: sidebarSnapshot.inputs.isCreatingSession,
                style: style,
                isPinned: isPinned,
                onTogglePin: togglePin,
                onRename: { session, title in
                    let succeeded = await model.renameSession(session, title: title)
                    if succeeded { controlCenter.refreshProjectNavigation() }
                    return succeeded
                },
                onToggleHidden: { session, hidden in
                    let succeeded = await changeArchive(session, hidden: hidden)
                    if succeeded {
                        controlCenter.refreshProjectNavigation()
                    }
                    return succeeded
                },
                onRequestDelete: { session in sessionPendingDeletion = session },
                deletingSessionID: sidebarSnapshot.inputs.deletingSessionID,
                updatingSessionVisibilityID: sidebarSnapshot.inputs.updatingSessionVisibilityID,
                renamingSessionID: sidebarSnapshot.inputs.renamingSessionID,
                creatingProjectPath: creatingProjectPath,
                onSelectSession: openSession,
                onArchiveProject: { id in
                    guard let project = controlCenter.projects.first(where: { $0.id == id }) else { return }
                    Task { _ = await controlCenter.archiveProject(project) }
                },
                onAddSourceFolder: { id, folder in
                    guard let project = controlCenter.projects.first(where: { $0.id == id }) else { return }
                    Task { _ = await controlCenter.addProjectFolder(project, folder: folder) }
                },
                onNewChatInProject: startNewChat(inProject:),
                pinningSessionID: sidebarSnapshot.inputs.pinningSessionID,
                projectTargets: { sidebarSnapshot.projectTargets(forSessionID: $0) },
                isMovingSession: model.movingSessionToProjectID != nil,
                onAddToProject: moveToProject,
                loadSessions: { controlCenter.loadProjectNavigationSessions($0) },
                failedProjectSessionIDs: sidebarSnapshot.inputs.failedProjectSessionIDs,
                sessionOwner: ownerBot, avatar: { botMode.avatarImages[$0.id] },
                gatewayName: primaryGatewayName,
                isLocalGateway: isPrimaryGatewayLocal,
                // Gateways with nothing to list draw no rows, so the list's own empty state takes over.
                additionalProjects: readySidebarGateways.contains(where: { gateway in
                    !showsGatewayBadges || gateway.projectsIssue != nil
                        || gateway.sidebarProjects.contains { profileScope(for: gateway).includes($0.profileID) }
                })
                    ? AnyView(secondaryGatewayRows(.projects($projectSort), style: style)) : nil
            )
        } else if includesPrimaryGateway {
            queueEmpty("Projects unavailable for this agent", style: style).dockPadding(.leading, 12)
        }
    }

    private struct ArchiveRequest: Equatable {
        let scope: SessionSidebarArchive.Scope
        let revision: UInt64
    }

    private var showsArchiveSection: Bool {
        chatLayout != .agents && (isSearchingSessions || (chatLayout == .all && !pinnedOnly))
    }

    private var archiveRequest: ArchiveRequest? {
        guard showsArchiveSection, includesPrimaryGateway, hostVisible, !isSidebarCollapsed,
            SessionRailSection.archived.isVisible(in: hiddenSidebarOptions),
            disclosure.expandedSections.contains(.archived)
        else { return nil }
        let scope: SessionSidebarArchive.Scope =
            showsAllProfiles
            ? .allProfiles : .profile(selectedBot?.id ?? sidebarSnapshot.inputs.profileScopeID ?? "default")
        return ArchiveRequest(scope: scope, revision: archiveMutationRevision)
    }

    private func loadSidebarArchive(_ request: ArchiveRequest?) async {
        guard !Task.isCancelled, let request else { return }
        do {
            let result = try await model.interruptRPC.archivedSidebarSessions(scope: request.scope)
            guard !Task.isCancelled, model.archivedSidebarMutationRevision == request.revision else { return }
            sidebarArchive = (request, result)
        } catch {
            guard !Task.isCancelled, model.archivedSidebarMutationRevision == request.revision else { return }
            sidebarArchive = (request, nil)
        }
    }

    private struct RemoteArchiveRequest: Equatable {
        let id: String
        let transport: ObjectIdentifier
        let scope: SessionSidebarArchive.Scope
    }

    private var remoteArchiveRequests: [RemoteArchiveRequest] {
        guard showsArchiveSection, hostVisible, !isSidebarCollapsed, disclosure.expandedSections.contains(.archived),
            SessionRailSection.archived.isVisible(in: hiddenSidebarOptions)
        else { return [] }
        return readySidebarGateways.map { gateway in
            RemoteArchiveRequest(
                id: gateway.id, transport: ObjectIdentifier(gateway),
                scope: profileScope(for: gateway).profileID.map(SessionSidebarArchive.Scope.profile) ?? .allProfiles)
        }
    }

    private func loadRemoteArchives(_ requests: [RemoteArchiveRequest]) async {
        remoteArchive = [:]
        remoteArchiveUnavailable = []
        for request in requests {
            guard !Task.isCancelled else { return }
            guard let gateway = gatewayWorkspaces.workspace(request.id),
                ObjectIdentifier(gateway) == request.transport
            else { continue }
            do {
                let rows = try await gateway.model.interruptRPC.archivedSidebarSessions(scope: request.scope)
                guard !Task.isCancelled else { return }
                remoteArchive[request.id] = rows
            } catch {
                guard !Task.isCancelled else { return }
                remoteArchiveUnavailable.insert(request.id)
            }
        }
    }

    private func remoteFilterRows(
        _ section: SessionRailSection, gateway: SecondaryGatewayWorkspace,
        attention: [ProfileScopedID: SidebarSessionStatus]
    )
        -> [HermesSession]
    {
        if section == .needsYou {
            guard gateway.reachability == .connected, attention.values.contains(where: \.requiresInput) else {
                return []
            }
            return gateway.activitySessions.filter {
                !$0.isHidden && attention[sidebarOwner(of: $0)]?.requiresInput == true && $0.appearsInSessionList
            }
        }
        let scope = profileScope(for: gateway)
        let query = sessionSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows =
            section == .archived
            ? remoteArchive[gateway.id]?.sessions ?? []
            : gateway.sidebarSessions
        return rows.filter { session in
            guard scope.includes(session.profileID),
                query.isEmpty || session.displayTitle.localizedCaseInsensitiveContains(query)
                    || session.preview.localizedCaseInsensitiveContains(query)
            else { return false }
            switch section {
            case .unread: return session.hasUnreadUpdate
            case .running:
                return gateway.reachability == .connected && session.isWorking
                    && attention[sidebarOwner(of: session)]?.requiresInput != true
            case .archived: return true
            default: return false
            }
        }
    }

    private func sidebarOwner(of session: HermesSession) -> ProfileScopedID {
        ProfileScopedID(profileID: session.profileID ?? "default", resourceID: session.id)
    }

    private struct SidebarLiveRequest: Equatable {
        let sections: Set<SessionRailSection>
        let sources: [String: SidebarLiveSource]
    }

    private struct SidebarLiveSource: Equatable, Sendable {
        let transport: ObjectIdentifier
        let profiles: [String]
        let connectionEpoch: Int
        let profileRevisions: [String: UInt64]

        func matches(_ other: Self, section: SessionRailSection) -> Bool {
            transport == other.transport && profiles == other.profiles && connectionEpoch == other.connectionEpoch
                && (section != .needsYou || profileRevisions == other.profileRevisions)
        }
    }

    private struct SidebarLiveResult: Equatable, Sendable {
        let source: SidebarLiveSource
        let statuses: [SessionRailSection: SessionSidebarLiveStatus]
    }

    @State private var attentionExpanded = true
    @State private var decisionConfirmation: Decision?

    private struct Decision: Identifiable {
        let id: GatewaySessionReference
        let session: HermesSession
        let status: SidebarSessionStatus
        let settings: GatewayConnectionSettings
        let epoch: Int

        var reason: String {
            switch status {
            case .needsApproval: "Approval"
            case .needsClarification: "Question"
            case .needsInput: "Input needed"
            default: status.label
            }
        }

        var host: String? {
            switch settings.mode {
            case .local: "This Mac"
            case .ssh: settings.sshDestination.host
            case .remote, .cloud: URL(string: settings.remoteURL)?.host
            }
        }
    }

    private var chatProfile: String? {
        if let gateway = selectedRemoteGateway { return profileScope(for: gateway).profileID }
        if showsGatewayBadges || showsAllProfiles { return nil }
        return selectedBot?.id ?? sidebarSnapshot.inputs.profileScopeID ?? "default"
    }

    private func decisions(_ request: SidebarLiveRequest?) -> [Decision] {
        let snapshot = sidebarSnapshot
        let active = liveSidebarStatus(.needsYou, gatewayID: primaryGatewayID, request: request)
        let inventory = SessionSidebarFilterInventory(
            inputs: snapshot.inputs, unreadSessions: [],
            confirmedAttention: active?.attention ?? [:], confirmedRunning: [], activeProfileID: model.sessionProfileID
        )
        var rows = inventory.attentionRows(snapshot.unreadInventory.sessions).map { session in
            let owner = ProfileScopedID(
                profileID: session.profileID ?? snapshot.inputs.profileScopeID ?? "default",
                resourceID: session.id)
            return Decision(
                id: .init(gatewayID: primaryGatewayID, session: owner), session: session,
                status: inventory.status(for: session), settings: model.gatewaySettings,
                epoch: model.botSelectionConnectionEpoch)
        }
        for gateway in connectedAttentionGateways {
            let live = liveSidebarStatus(.needsYou, gatewayID: gateway.id, request: request)
            let prompts = (live?.attention ?? [:]).merging(gateway.sidebarPrompts) { _, new in new }
            for session in remoteFilterRows(.needsYou, gateway: gateway, attention: prompts) {
                guard let status = prompts[sidebarOwner(of: session)] else { continue }
                rows.append(
                    Decision(
                        id: gateway.reference(for: session), session: session, status: status,
                        settings: gateway.settings, epoch: gateway.model.botSelectionConnectionEpoch))
            }
        }
        var unique = Set<GatewaySessionReference>()
        return rows.filter {
            $0.status.requiresInput && $0.host?.isEmpty == false && unique.insert($0.id).inserted
        }.sorted {
            SessionAttentionPolicy.priority($0.status) > SessionAttentionPolicy.priority($1.status)
        }
    }

    private func openDecision(_ target: Decision) {
        guard let current = decisions(sidebarLiveRequest).first(where: { $0.id == target.id }),
            current.epoch == target.epoch, current.settings == target.settings, current.status == target.status
        else { return }
        if current.id.gatewayID == primaryGatewayID {
            onSelectSession(current.session)
        } else if let peer = gatewayWorkspaces.workspace(current.id.gatewayID), peer.reachability == .connected {
            onSelectGatewaySession(peer, current.session)
        }
    }

    private func requestDecision(_ target: Decision) {
        if target.settings.mode == .local { openDecision(target) } else { decisionConfirmation = target }
    }

    @ViewBuilder private func attentionSection(style: DockThemePalette, request: SidebarLiveRequest?) -> some View {
        let rows = decisions(request)
        let current =
            gatewaySession
            ?? activeSessionID.map {
                GatewaySessionReference(
                    gatewayID: primaryGatewayID,
                    session: .init(
                        profileID: model.sessionProfileID ?? model.profileScopeID ?? "default", resourceID: $0))
            }
        let next = SidebarDecisionOrder.next(in: rows.map(\.id), after: current)
        if let first = rows.first {
            SessionAttentionSection(
                count: rows.count, expanded: $attentionExpanded, style: style,
                priorityReason: first.reason,
                nextDecision: rows.first(where: { $0.id == next }).map { target in
                    DockIconButton(
                        icon: .arrowRight, label: "Next decision",
                        help: "Next decision: \(target.session.displayTitle) · \(target.settings.name)",
                        size: 24, style: style
                    ) { requestDecision(target) }
                }
            ) {
                ForEach(rows) { item in
                    attentionRow(item, style: style)
                }
            }
            .onDisappear { decisionConfirmation = nil }
            .confirmationDialog(
                "Open chat on \(decisionConfirmation?.host ?? "unknown host")?",
                isPresented: Binding(
                    get: { decisionConfirmation != nil }, set: { if !$0 { decisionConfirmation = nil } }),
                titleVisibility: .visible, presenting: decisionConfirmation
            ) { target in
                Button("Open \(target.session.displayTitle)") { openDecision(target) }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private var connectedAttentionGateways: [SecondaryGatewayWorkspace] {
        gatewayWorkspaces.workspaces.filter { $0.reachability == .connected }
    }

    private func attentionRow(_ target: Decision, style: DockThemePalette) -> some View {
        let session = target.session
        let gateway = gatewayWorkspaces.workspace(target.id.gatewayID)
        let roster = gateway?.bots ?? botMode
        let owner = target.id.session.profileID ?? "default"
        let bot = roster.botsByID[owner]
        return SessionAttentionRow(
            title: session.displayTitle, reason: target.reason,
            owner: "\(bot?.name ?? owner) · \(target.settings.name)",
            bot: bot, avatar: bot.flatMap { roster.avatarImages[$0.id] }, style: style
        ) {
            requestDecision(target)
        }
    }

    private var sidebarLiveRequest: SidebarLiveRequest? {
        guard hostVisible, !isSidebarCollapsed else { return nil }
        var sections: Set<SessionRailSection> = [.needsYou]
        if chatLayout == .all, !pinnedOnly, !isSearchingSessions, disclosure.expandedSections.contains(.running),
            SessionRailSection.running.isVisible(in: hiddenSidebarOptions)
        {
            sections.insert(.running)
        }
        var sources: [String: SidebarLiveSource] = [:]
        do {
            let current = selectedBot?.id ?? sidebarSnapshot.inputs.profileScopeID ?? "default"
            let profiles = !visibleBots.isEmpty ? visibleBots.map(\.id).sorted() : [current]
            sources[primaryGatewayID] = SidebarLiveSource(
                transport: ObjectIdentifier(model), profiles: profiles,
                connectionEpoch: model.botSelectionConnectionEpoch,
                profileRevisions: model.sidebarRevisions(for: profiles))
        }
        if sections.contains(.needsYou) {
            for gateway in connectedAttentionGateways {
                let roster = gateway.bots.bots.filter { !$0.isHidden }.map(\.id)
                let profiles =
                    (roster.isEmpty
                        ? Set(gateway.sessions.compactMap(\.profileID)).union(["default"]).sorted() : roster.sorted())
                sources[gateway.id] = SidebarLiveSource(
                    transport: ObjectIdentifier(gateway.model), profiles: profiles,
                    connectionEpoch: gateway.model.botSelectionConnectionEpoch,
                    profileRevisions: gateway.model.sidebarRevisions(for: profiles))
            }
        }
        return SidebarLiveRequest(sections: sections, sources: sources)
    }

    private func pollSidebarLiveStatus(_ request: SidebarLiveRequest?) async {
        guard !Task.isCancelled, let request else { return }
        // Each gateway publishes independently so a slow peer cannot hold back other rows.
        while !Task.isCancelled {
            var nextCheck = ContinuousClock.now + .seconds(10)
            await withTaskGroup(of: (String, SidebarLiveResult, ContinuousClock.Instant).self) { group in
                for (id, source) in request.sources {
                    guard
                        let rpc = id == primaryGatewayID
                            ? model.interruptRPC : gatewayWorkspaces.workspace(id)?.model.interruptRPC
                    else { continue }
                    let sections = id == primaryGatewayID ? request.sections : [.needsYou]
                    group.addTask {
                        let statuses = await rpc.sharedSidebarLiveStatus(
                            for: sections, profiles: source.profiles, connectionEpoch: source.connectionEpoch,
                            profileRevisions: source.profileRevisions)
                        return (id, SidebarLiveResult(source: source, statuses: statuses), await rpc.sidebarRecheck)
                    }
                }
                for await (id, result, deadline) in group {
                    nextCheck = min(nextCheck, deadline)
                    if !Task.isCancelled, sidebarLiveResults[id] != result {
                        sidebarLiveResults[id] = result
                    }
                }
            }
            // Give a slow gateway a rest even if a whole interval elapsed during the read.
            let delay = ContinuousClock.now.duration(to: nextCheck)
            try? await Task.sleep(for: delay > .zero ? delay : .seconds(10), tolerance: .milliseconds(250))
        }
    }

    private func liveSidebarStatus(
        _ section: SessionRailSection, gatewayID: String, request: SidebarLiveRequest?
    ) -> SessionSidebarLiveStatus? {
        guard let result = sidebarLiveResults[gatewayID], let source = request?.sources[gatewayID],
            result.source.matches(source, section: section)
        else { return nil }
        return result.statuses[section]
    }

    @ViewBuilder
    private func filterOutline(
        _ section: SessionRailSection, expanded: Binding<Bool>, style: DockThemePalette,
        order: [SessionRailSection] = []
    ) -> some View {
        let snapshot = sidebarSnapshot
        let request = expanded.wrappedValue ? sidebarLiveRequest : nil
        let live = liveSidebarStatus(section, gatewayID: primaryGatewayID, request: request)
        let primaryAttention = liveSidebarStatus(.needsYou, gatewayID: primaryGatewayID, request: request)
        let inventory =
            expanded.wrappedValue && includesPrimaryGateway
            ? SessionSidebarFilterInventory(
                inputs: snapshot.inputs,
                unreadSessions: unreadSidebarSessions.union(reminders.unread(in: primaryGatewayID)),
                confirmedAttention: section == .needsYou
                    ? primaryAttention?.attention ?? [:] : primaryAttention?.attention,
                confirmedRunning: section == .running ? live?.ids ?? [] : nil,
                activeProfileID: model.sessionProfileID)
            : nil
        let archive = archiveRequest == sidebarArchive?.request ? sidebarArchive : nil
        let scopedProfile = snapshot.inputs.profileScopeID ?? "default"
        let projectProfile = snapshot.inputs.projectProfileID ?? scopedProfile
        let matches =
            inventory?.results(
                section == .archived
                    ? archive?.result?.sessions ?? []
                    : section == .needsYou
                        ? snapshot.unreadInventory.sessions
                        : (showsAllProfiles ? snapshot.allBotConversations : snapshot.conversations)
                            + pinnedSessionPresentation.sessions,
                section: section, query: sessionSearchQuery, scope: sessionSearchScope,
                projectNames: snapshot.projectNameBySessionID) ?? []
        let remoteAttention = Dictionary(
            uniqueKeysWithValues: (expanded.wrappedValue && (section == .needsYou || section == .running)
                ? readySidebarGateways : []).map { gateway in
                    let remote = liveSidebarStatus(.needsYou, gatewayID: gateway.id, request: request)
                    return (
                        gateway.id, (remote?.attention ?? [:]).merging(gateway.sidebarPrompts) { _, prompt in prompt }
                    )
                })
        let peers =
            expanded.wrappedValue
            ? readySidebarGateways.map {
                ($0.id, remoteFilterRows(section, gateway: $0, attention: remoteAttention[$0.id] ?? [:]))
            } : []
        let count = matches.count + peers.reduce(0) { $0 + $1.1.count }
        let message = includesPrimaryGateway ? sidebarFilterStatus(section, archive: archive, live: live) : nil
        let unavailablePeers = readySidebarGateways.filter { gateway in
            (section == .archived
                && (remoteArchiveUnavailable.contains(gateway.id)
                    || remoteArchive[gateway.id]?.isIncomplete == true))
                || (section == .needsYou
                    && liveSidebarStatus(section, gatewayID: gateway.id, request: request)?.isIncomplete == true)
        }
        let attentionLoading =
            section == .needsYou
            && scopedGateways.contains {
                $0.reachability == .connected && liveSidebarStatus(section, gatewayID: $0.id, request: request) == nil
            }
        let archiveLoading =
            section == .archived
            && scopedGateways.contains {
                $0.reachability == .connected && remoteArchive[$0.id] == nil
                    && !remoteArchiveUnavailable.contains($0.id)
            }
        Section {
            Group {
                if expanded.wrappedValue {
                    ForEach(matches, id: \.[sidebarSection: section.rawValue]) { session in
                        plainConversationSessionRow(
                            session, statuses: [session.id: inventory?.status(for: session) ?? .none], style: style,
                            showProjectMetadata: (session.profileID ?? scopedProfile) == projectProfile)
                    }
                    combinedRows(
                        GatewaySidebarSession.merge(primary: [], additional: peers, limit: nil),
                        statuses: [:], style: style, remoteAttention: section == .needsYou ? remoteAttention : [:])
                    if let message {
                        queueEmpty(
                            message, style: style,
                            loading: section == .archived ? archive == nil : section != .unread && live == nil
                        ).dockPadding(.leading, 12)
                    }
                    if archiveLoading {
                        queueEmpty("Loading archived sessions…", style: style, loading: true).dockPadding(.leading, 12)
                    }
                    if attentionLoading && message == nil {
                        queueEmpty("Loading session status…", style: style, loading: true).dockPadding(.leading, 12)
                    }
                    ForEach(unavailablePeers) { gateway in
                        queueEmpty("Some sessions on \(gateway.settings.name) are unavailable", style: style)
                            .dockPadding(.leading, 12)
                    }
                    if count == 0, message == nil, unavailablePeers.isEmpty, !archiveLoading, !attentionLoading {
                        queueEmpty(emptyFilterMessage(section), style: style).dockPadding(.leading, 12)
                    }
                }
            }
            .sessionSidebarRowsUnderStickyHeader()
        } header: {
            DockSectionHeader(
                title: section.title,
                count: expanded.wrappedValue
                    && (count > 0
                        || (message == nil && unavailablePeers.isEmpty && !archiveLoading && !attentionLoading))
                    ? count : nil,
                isExpanded: expanded, style: style, icon: section.icon,
                isQuiet: true
            )
            .frame(maxWidth: .infinity)
            .dockPadding(.top, style.sectionSpacing)
            .dockPadding(.bottom, expanded.wrappedValue ? 2 : 0)
            .sessionRailReorder(section, state: navigationState, order: order)
            .sessionSidebarStickyBackground()
            .accessibilityAddTraits(.isHeader)
        }
    }

    private func emptyFilterMessage(_ section: SessionRailSection) -> String {
        switch section {
        case .unread: "No unread sessions in loaded history"
        case .needsYou: "No sessions need your input"
        case .running: "No running sessions in loaded history"
        case .archived: isSearchingSessions ? "No matching archived sessions" : "No archived sessions"
        default: "No sessions"
        }
    }

    private func sidebarFilterStatus(
        _ section: SessionRailSection, archive: (request: ArchiveRequest, result: SessionSidebarArchive?)?,
        live: SessionSidebarLiveStatus?
    ) -> String? {
        if section == .archived {
            if let result = archive?.result {
                return result.isIncomplete ? "Some archived sessions are unavailable" : nil
            }
            return archive == nil ? "Loading archived sessions…" : "Archived sessions are unavailable"
        }
        guard section == .needsYou || section == .running else { return nil }
        guard let live else { return "Loading session status…" }
        return live.isIncomplete ? "Some session statuses are unavailable" : nil
    }

    private var isSearchingSessions: Bool {
        !sessionSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var sessionSearchScope: SessionSidebarSearch.Scope {
        SessionSidebarSearch.Scope(
            mainChatIDs: [], showsAllProfiles: showsAllProfiles,
            selectedBotID: selectedBot?.id, visibleBots: visibleBots,
            profileScopeID: sidebarSnapshot.inputs.profileScopeID, botChats: SessionSidebarBotChats(botMode.bots))
    }

    private var sessionSearchRequest: Search? {
        guard chatLayout != .agents, isSearchingSessions else { return nil }
        let filter = ChatDraftSearch(rawValue: sessionSearchQuery)
        var remote: [String: Set<ProfileScopedID>] = [:]
        if let filter {
            for gateway in readySidebarGateways {
                remote[gateway.id] = filter.matches(in: gateway.model, panes: gateway.panes)
            }
        }
        return Search(
            query: filter == nil ? sessionSearchQuery : "", primary: primarySearchRequest,
            peers: readySidebarGateways.compactMap { $0.searchInput(profileID: profileScope(for: $0).profileID) },
            localIDs: filter?.matches(in: model, panes: .shared), remoteIDs: remote)
    }

    private var primarySearchRequest: SessionSidebarSearch.Request? {
        guard isSearchingSessions, includesPrimaryGateway else { return nil }
        return SessionSidebarSearch.Request(
            query: ChatDraftSearch(rawValue: sessionSearchQuery) == nil ? sessionSearchQuery : "",
            conversations: showsAllProfiles ? sidebarSnapshot.allBotConversations : sidebarSnapshot.conversations,
            pinned: pinnedSessionPresentation.sessions, projects: sidebarSnapshot.projectNameBySessionID,
            scope: sessionSearchScope)
    }

    private var sessionSearchField: some View {
        DockSearchField(
            placeholder: chatLayout == .agents && !pinnedOnly ? "Search agents and groups" : "Search chats",
            text: $sessionSearchQuery,
            accessibilityDescription: "Search sidebar sessions", accessibilityID: "sidebar-session-search"
        )
        .contextMenu {
            if chatLayout != .agents {
                Button("Has draft") { sessionSearchQuery = ChatDraftSearch.draft.rawValue }
                Button("Queue paused") { sessionSearchQuery = ChatDraftSearch.paused.rawValue }
            }
        }
    }

    @ViewBuilder
    private func searchResultRows(
        pinned: PinnedSessionPresentation, statuses: [String: SidebarSessionStatus], style: DockThemePalette
    ) -> some View {
        let result = sessionSearchResults?.request == sessionSearchRequest ? sessionSearchResults : nil
        let matches = result?.local ?? []
        let additional = result?.remote ?? []
        let count = matches.count + additional.reduce(0) { $0 + $1.sessions.count }
        HStack(spacing: 6) {
            Text(
                result == nil
                    ? "Searching loaded sessions…" : "Loaded sessions · \(count)"
            )
            .dockFont(.body, weight: .semibold)
            .foregroundStyle(style.secondaryText)
            // Fixed-size slot so a routine refresh never shifts the list below
            // or reads as activity inside a conversation row.
            DockLoadingIndicator()
                .controlSize(.mini)
                .frame(width: 12, height: 12)
                .opacity(result == nil || sidebarSnapshot.inputs.isLoadingSessions ? 1 : 0)
                .accessibilityLabel("Refreshing sessions")
                .accessibilityHidden(result != nil && !sidebarSnapshot.inputs.isLoadingSessions)
        }
        .dockPadding(8)
        if result != nil, count == 0 {
            DockEmptyState(title: "No matching loaded sessions", icon: .magnifyingGlass) {
                Button("Clear search") { sessionSearchQuery = "" }.buttonStyle(.dockLink)
            }
            .dockPadding(10)
        }
        if includesPrimaryGateway, case .stale(let message) = pinned.status {
            queueEmpty(message, style: style)
        } else if includesPrimaryGateway, case .unavailable(let message) = pinned.status {
            queueEmpty(message, style: style)
        } else if includesPrimaryGateway, case .failed(let message) = pinned.status {
            queueEmpty(message, style: style)
        }
        if additional.isEmpty {
            ForEach(matches, id: \.[sidebarSection: "search"]) { session in
                conversationSessionRow(session, statuses: statuses, style: style)
            }
        } else {
            combinedRows(
                GatewaySidebarSession.merge(primary: matches, additional: additional), statuses: statuses, style: style)
        }
    }

    /// Hermes renders Bots beside Sessions in the left sidebar and opens the
    /// roster as its own page; the Dock keeps the same sibling placement.
    private func startNewChat(inProject projectPath: String) {
        creatingProjectPath = projectPath
        navigationState.beginProjectChat()
        Task {
            await model.startNewChat(in: projectPath)
            creatingProjectPath = nil
            if let createdID = model.sessionID {
                navigationState.beginProjectChat(sessionID: createdID)
                // Group the chat under its project now; the session index and
                // project tree only report it after a round-trip.
                if let stableID = model.navigationSessionID {
                    workspaceStore.attachProject(at: projectPath, toSessionID: stableID)
                    model.touchSession(sessionID: stableID, at: Date())
                }
            }
            model.loadSessions()
            controlCenter.refreshProjectNavigation()
            model.requestComposerFocus()
        }
    }

    private func queueEmpty(_ text: String, style: DockThemePalette, loading: Bool = false) -> some View {
        ChatSidebarNotice(text: text, loading: loading)
            .foregroundStyle(style.metadataText)
            .dockPadding(.horizontal, 8)
            .dockPadding(.vertical, 7)
    }

    private func hasConversationOverflow(_ count: Int) -> Bool {
        count > SidebarPage.size
            || (includesPrimaryGateway
                && (showsAllProfiles
                    ? sidebarSnapshot.inputs.hasOlderAllBotSessions : sidebarSnapshot.inputs.hasOlderSessions))
            || readySidebarGateways.contains {
                $0.hasOlderSidebarSessions(profileID: profileScope(for: $0).profileID)
            }
    }

    private func conversationExpansionButton(
        type: SessionRecentsType, count: Int, primaryCount: Int
    ) -> some View {
        let limit = navigationState.recentSessionLimits[type] ?? 10
        let hasPrimaryHistory =
            includesPrimaryGateway
            && (showsAllProfiles
                ? sidebarSnapshot.inputs.hasOlderAllBotSessions : sidebarSnapshot.inputs.hasOlderSessions)
        let peers = readySidebarGateways.filter {
            $0.hasOlderSidebarSessions(profileID: profileScope(for: $0).profileID)
        }
        let loading =
            loadingOlderRecents == type
            || peers.contains {
                $0.loadingSidebarHistory(profileID: profileScope(for: $0).profileID)
            }
        let showsMore = count > limit || hasPrimaryHistory || !peers.isEmpty
        return Button {
            guard showsMore else {
                navigationState.recentSessionLimits[type] = 10
                return
            }
            let next = min(limit, count) + SidebarPage.size
            navigationState.recentSessionLimits[type] = next
            guard count < next else { return }
            let olderPeers = peers.filter {
                $0.sidebarRecents(type, profileID: profileScope(for: $0).profileID).count < next
            }
            .map { ($0, profileScope(for: $0).profileID) }
            let readsPrimary = hasPrimaryHistory && primaryCount < next
            guard readsPrimary || !olderPeers.isEmpty else { return }
            loadingOlderRecents = type
            Task {
                defer { loadingOlderRecents = nil }
                if readsPrimary {
                    if showsAllProfiles {
                        await model.loadOlderAllBotSessions()
                    } else {
                        await model.loadSessions(olderPage: true)?.value
                    }
                    sidebar.refresh()
                }
                for (gateway, profile) in olderPeers {
                    await gateway.loadOlderSidebarSessions(profileID: profile)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(
                    loading
                        ? "Loading more \(type.rowName)…"
                        : showsMore ? "Show more \(type.rowName)" : "Show recent \(type.rowName)")
                if loading {
                    DockLoadingIndicator(size: 12).accessibilityHidden(true)
                } else {
                    DockIcon(showsMore ? .caretDown : .caretUp, size: 10)
                }
            }
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockPaginationLink)
        .disabled(loading || loadingOlderRecents != nil)
        .opacity(showsMore || limit > 10 ? 1 : 0)
        .accessibilityHidden(!showsMore && limit <= 10)
    }

    /// Recents follow the selected Bot: another Bot's chat (kept in the model
    /// while it is open) must not leak into this Bot's list. Main chats live
    /// on the Bots page, never here.
    /// The header badge counts every bot's sessions, so "mark all" must too.
    private func markAllSessionsRead(_ conversations: [HermesSession], type: SessionRecentsType) {
        let all = SessionDashboardProjection.sessions(in: sidebarSnapshot)
        // Stamp "now": reply timestamps can run ahead of a stale index `updatedAt`.
        let sessions = type.matching(all + conversations)
        reminders.setUnread(false, for: sessions.map(reminderScope.key))
        model.markSessionsRead(sessions, seenStore: sidebarSessionSeenStore, at: .now)
        if type == .conversations {
            botUnreadCounts = [:]
            unreadSidebarSessions = []
        }
    }

    private func hasUnread(
        _ conversations: [HermesSession], _ statuses: [String: SidebarSessionStatus], type: SessionRecentsType
    ) -> Bool {
        if type == .conversations && botUnreadCounts.values.contains(where: { $0 > 0 }) { return true }
        let markers = reminders.markers
        let scope = reminderScope
        return conversations.contains {
            statuses[$0.id] == .unreadComplete || (!markers.isEmpty && markers[scope.key($0)]?.unread == true)
        }
    }

    private func botForSession(_ session: HermesSession) -> BotSummary? {
        guard session.source == "hermes-bot" else { return nil }
        if let id = session.profileID, let bot = botMode.botsByID[id], !bot.isHidden { return bot }
        return botMode.bots.first { !$0.isHidden && $0.name == session.title }
    }

    @ViewBuilder
    private func conversationSessionRow(
        _ session: HermesSession, statuses: [String: SidebarSessionStatus], style: DockThemePalette
    ) -> some View {
        if let bot = botForSession(session) {
            SessionNavBotSessionRow(
                session: session,
                bot: bot,
                imageData: botMode.avatarImages[bot.id],
                isSelected: isSessionSelected(session),
                sessionStatus: statuses[session.id] ?? .none,
                mood: BotMood(ask: statuses[session.id]?.activityState),
                style: style, gatewayName: primaryGatewayName, isLocalGateway: isPrimaryGatewayLocal
            ) {
                onOpenBotChat(bot, bot.chat?.sessionID == session.id ? nil : bot.recentSession)
            }
            .equatable()
        } else {
            plainConversationSessionRow(session, statuses: statuses, style: style)
        }
    }

    private func plainConversationSessionRow(
        _ session: HermesSession, statuses: [String: SidebarSessionStatus], style: DockThemePalette,
        showProjectMetadata: Bool = true
    ) -> some View {
        let owner = ownerBot(session)
        return SessionNavSidebarSessionRow(
            session: session,
            selectedSessionID: isSessionSelected(session) ? session.id : nil,
            sessionStatus: statuses[session.id] ?? .none,
            style: style,
            repositoryName: showProjectMetadata ? sidebarSnapshot.projectNameBySessionID[session.id] : nil,
            repositoryPath: showProjectMetadata ? sidebarSnapshot.projectPathBySessionID[session.id] : nil,
            isPinned: isPinned(session),
            isActive: session.id == activeSessionID,
            isDeleting: sidebarSnapshot.inputs.deletingSessionID == session.id,
            isUpdatingVisibility: sidebarSnapshot.inputs.updatingSessionVisibilityID == session.id,
            isRenaming: sidebarSnapshot.inputs.renamingSessionID == session.id,
            onSelect: openSession,
            onTogglePin: togglePin,
            onRename: { selected, title in
                let succeeded = await model.renameSession(selected, title: title)
                if succeeded {
                    controlCenter.refreshProjectNavigation()
                    model.loadAllBotSessions(force: true)
                }
                return succeeded
            },
            onToggleHidden: { selected, hidden in
                let succeeded = await changeArchive(selected, hidden: hidden)
                if succeeded {
                    controlCenter.refreshProjectNavigation()
                    model.loadAllBotSessions(force: true)
                }
                return succeeded
            },
            onRequestDelete: { selected in
                sessionPendingDeletion = selected
            },
            isPinning: sidebarSnapshot.inputs.pinningSessionID == session.id,
            projectTargets: showProjectMetadata ? sidebarSnapshot.projectTargets(forSessionID: session.id) : [],
            isInProject: showProjectMetadata && sidebarSnapshot.projectNameBySessionID[session.id] != nil,
            isMovingSession: model.movingSessionToProjectID != nil,
            onAddToProject: moveToProject,
            ownerBot: owner,
            ownerAvatar: owner.flatMap { botMode.avatarImages[$0.id] },
            isShownInPane: sessionPanes.isShowingSession(session.id),
            gatewayName: primaryGatewayName,
            isLocalGateway: isPrimaryGatewayLocal
        )
        .equatable()
    }

    private struct SidebarBookmarkGroup: Identifiable {
        let destination: QuickDestination
        let gatewayName: String?
        let isLocal: Bool
        let records: [MessagePinRecord]
        let previews: [Int: String]
        var id: String { destination.sessionKey }
    }

    private func refreshSidebarBookmarks() {
        var updated = [primaryGatewayID: model.messagePinStore.bookmarkedSessions()]
        for gateway in gatewayWorkspaces.workspaces {
            updated[gateway.id] = gateway.model.messagePinStore.bookmarkedSessions()
        }
        if sidebarBookmarks != updated { sidebarBookmarks = updated }
    }

    private func visibleBookmarks() -> [SidebarBookmarkGroup] {
        let gateways: [(id: String, workspace: SecondaryGatewayWorkspace?)] =
            (includesPrimaryGateway ? [(primaryGatewayID, nil)] : []) + readySidebarGateways.map { ($0.id, $0) }
        guard gateways.contains(where: { sidebarBookmarks[$0.id]?.isEmpty == false }) else { return [] }
        let localRows = Dictionary(
            (sidebarSnapshot.allBotConversations + sidebarSnapshot.inputs.pinnedSessions).map { session in
                let profileID = session.profileID ?? sidebarSnapshot.inputs.profileScopeID ?? "default"
                return (ProfileScopedID(profileID: profileID, resourceID: session.id), session)
            },
            uniquingKeysWith: { first, _ in first })
        let localBotChats = SessionSidebarBotChats(botMode.bots)
        return gateways.flatMap { entry -> [SidebarBookmarkGroup] in
            let scope = GatewaySidebarProfileScope(profileID: navigationState.sidebarProfile(on: entry.id))
            let botChats = entry.workspace?.sidebarBotChats ?? localBotChats
            return (sidebarBookmarks[entry.id] ?? [:]).compactMap { owner, records in
                guard scope.includes(owner.profileID),
                    !botChats.excludes(id: owner.resourceID, profileID: owner.profileID)
                else { return nil }
                let candidate = QuickDestination(profileID: owner.profileID, sessionID: owner.resourceID)
                let row =
                    entry.workspace.flatMap { gateway in candidate.session.flatMap(gateway.indexedChatSession) }
                    ?? (entry.workspace == nil ? localRows[owner] : nil)
                guard row.map({ botChats.includes($0, fallbackProfileID: owner.profileID) }) != false else {
                    return nil
                }
                let title = row?.displayTitle ?? "Saved conversation"
                let active = entry.workspace?.activeConversation ?? model
                let previews: [Int: String] =
                    active.navigationSessionID == owner.resourceID
                        && (active.sessionProfileID ?? active.profileScopeID ?? "default") == owner.profileID
                    ? Dictionary(
                        active.pinnedMessages.map { ($0.rowID, $0.preview) },
                        uniquingKeysWith: { first, _ in first }) : [:]
                return SidebarBookmarkGroup(
                    destination: QuickDestination(
                        profileID: owner.profileID, sessionID: owner.resourceID, title: title,
                        gatewayID: entry.workspace?.id),
                    gatewayName: showsGatewayBadges ? entry.workspace?.settings.name ?? primaryGatewayName : nil,
                    isLocal: entry.workspace.map { $0.settings.mode == .local } ?? isPrimaryGatewayLocal,
                    records: records.reversed(), previews: previews)
            }
        }.sorted {
            if $0.destination.title != $1.destination.title { return $0.destination.title < $1.destination.title }
            return $0.id < $1.id
        }
    }

    private func sidebarBookmarkRows(_ groups: [SidebarBookmarkGroup], style: DockThemePalette) -> some View {
        ForEach(groups) { group in
            ForEach(group.records, id: \.rowID) { record in
                let author = record.role == "user" ? "Your message" : "Herm reply"
                let preview = group.previews[record.rowID] ?? ""
                let title = preview.isEmpty ? "\(author) · #\(record.rowID)" : preview
                Button {
                    onOpenMessageBookmark(group.destination, record)
                } label: {
                    HStack(alignment: .top, spacing: 2) {
                        DockIcon(.bookmarkSimple, size: 13, color: style.secondaryText)
                            .frame(width: DockSidebarListMetrics.statusSlotWidth, height: 18)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title).dockFont(.body, weight: .medium).lineLimit(1)
                            HStack(spacing: DockSpacing.tight) {
                                Text(group.destination.title)
                                    .dockFont(.metadata)
                                    .foregroundStyle(style.secondaryText)
                                    .lineLimit(1)
                                if let name = group.gatewayName {
                                    GatewaySessionPill(name: name, isLocal: group.isLocal)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .dockPadding(.leading, DockSidebarListMetrics.rowLeading)
                    .dockPadding(.trailing, DockSidebarListMetrics.rowTrailing)
                    .dockPadding(.vertical, DockSidebarListMetrics.rowVertical)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.dockHover)
                .help("\(title) · \(group.destination.title)")
                .accessibilityLabel(
                    "\(title) in \(group.destination.title)" + (group.gatewayName.map { " on \($0)" } ?? ""))
            }
        }
    }

    @ViewBuilder
    private func pinnedContent(
        _ pinned: PinnedSessionPresentation, statuses: [String: SidebarSessionStatus], style: DockThemePalette
    ) -> some View {
        let bookmarks = visibleBookmarks()
        let hasRemotePins = readySidebarGateways.contains { gateway in
            let scope = profileScope(for: gateway)
            return gateway.sidebarPins.contains { scope.includes($0.profileID) }
        }
        let hasLocalPins = includesPrimaryGateway && !pinned.sessions.isEmpty
        let notice = includesPrimaryGateway ? pinnedStatusText(pinned.status) : nil
        if let notice {
            queueEmpty(notice, style: style, loading: pinned.status == .loading).dockPadding(.leading, 12)
        }
        if hasLocalPins {
            let scope = pinnedOrderScope
            let manual = pinSort == .manual
            let sessions =
                manual
                ? pinnedOrder.ordered(pinned.sessions, in: scope)
                : SidebarAgentGrouping.sortedNewestFirst(pinned.sessions, tieBreakByID: false)
            let reminders = reminderScope
            let order =
                manual
                ? sessions.filter { session in
                    reminders.store.markers[reminders.key(session)]?.until == nil || session.isHidden
                        || statuses[session.id]?.requiresInput == true
                }.map(\.scopedID) : []
            let move = { (source: PinnedSessionDrag, target: ProfileScopedID, after: Bool) in
                guard source.scope == scope, scope == pinnedOrderScope, pinSort == .manual else { return }
                pinnedOrder.move(
                    source.id, relativeTo: target, after: after,
                    sessions: pinnedSessionPresentation.sessions, in: scope)
            }
            PinnedSessionReorderList(sessions: sessions, enabled: order.count > 1, move: move) { session in
                let drag = PinnedSessionDrag(session: SessionPaneDrag(session: session), scope: scope)
                pinnedSessionRow(session, statuses: statuses, style: style, drag: manual ? drag : nil)
                    .modifier(SidebarMoveCommands(id: session.scopedID, order: order) { move(drag, $0, $1) })
            }
        }
        if hasRemotePins { secondaryGatewayRows(.pinned, style: style) }
        if !bookmarks.isEmpty { sidebarBookmarkRows(bookmarks, style: style) }
        if !hasLocalPins && !hasRemotePins && bookmarks.isEmpty && notice == nil {
            DockEmptyState(title: "No pins", detail: "Pin a chat or message to keep it here.", icon: .pushPin) {
                Button("Show Inbox") { selectChatLayout(.all) }.buttonStyle(.dockLink)
            }
            .dockPadding(10)
        }
    }

    private func pinnedStatusText(_ status: PinnedSessionPresentationStatus) -> String? {
        switch status {
        case .loading: "Loading pinned conversations…"
        case .stale(let message), .unavailable(let message), .failed(let message): message
        case .ready, .empty: nil
        }
    }

    private func pinnedSessionRow(
        _ session: HermesSession, statuses: [String: SidebarSessionStatus], style: DockThemePalette,
        drag: PinnedSessionDrag?
    ) -> some View {
        let owner = ownerBot(session)
        let shown = isPinnedSessionShown(session)
        return SessionNavSidebarSessionRow(
            session: session,
            selectedSessionID: isPinnedSessionSelected(session, shown: shown) ? session.id : nil,
            sessionStatus: statuses[session.id] ?? .none,
            style: style,
            repositoryName: sidebarSnapshot.projectNameBySessionID[session.id],
            repositoryPath: sidebarSnapshot.projectPathBySessionID[session.id],
            isPinned: true,
            isActive: session.id == activeSessionID,
            isDeleting: sidebarSnapshot.inputs.deletingSessionID == session.id,
            isUpdatingVisibility: sidebarSnapshot.inputs.updatingSessionVisibilityID == session.id,
            isRenaming: sidebarSnapshot.inputs.renamingSessionID == session.id,
            onSelect: openSession,
            onTogglePin: togglePin,
            onRename: { selected, title in
                let succeeded = await model.renameSession(selected, title: title)
                if succeeded { controlCenter.refreshProjectNavigation() }
                return succeeded
            },
            onToggleHidden: { selected, hidden in
                let succeeded = await changeArchive(selected, hidden: hidden)
                if succeeded { controlCenter.refreshProjectNavigation() }
                return succeeded
            },
            onRequestDelete: { sessionPendingDeletion = $0 },
            isPinning: sidebarSnapshot.inputs.pinningSessionID == session.id,
            projectTargets: sidebarSnapshot.projectTargets(forSessionID: session.id),
            isInProject: sidebarSnapshot.projectNameBySessionID[session.id] != nil,
            onAddToProject: moveToProject,
            ownerBot: owner,
            ownerAvatar: owner.flatMap { botMode.avatarImages[$0.id] },
            isShownInPane: shown,
            pinnedDrag: drag,
            gatewayName: primaryGatewayName,
            isLocalGateway: isPrimaryGatewayLocal
        )
        .equatable()
    }

    private func isPinnedSessionShown(_ session: HermesSession) -> Bool {
        guard showsAllProfiles else { return sessionPanes.isShowingSession(session.id) }
        return sessionPanes.panels.contains { panel in
            guard let tab = panel.selected, let id = tab.sessionID else { return false }
            return ProfileScopedID(profileID: tab.profileID, resourceID: id) == session.scopedID
        }
            || (sessionPanes.detachedSessionIDs.contains(session.id)
                && sidebarSnapshot.allProfilePinned.lazy.filter { $0.id == session.id }.prefix(2).count == 1)
    }

    private func isPinnedSessionSelected(_ session: HermesSession, shown: Bool) -> Bool {
        guard showsAllProfiles else { return isSessionSelected(session) }
        guard activeGlobalTab == nil, !isArtifactsActive else { return false }
        if shown { return true }
        guard navigationState.selection.isSessionSelected(session.id) else { return false }
        let owner = model.sessionProfileID ?? model.profileScopeID
        let key = ProfileScopedID(profileID: owner, resourceID: session.id)
        return sidebarSnapshot.allProfilePinPresentation.selectedRow(key)?.scopedID == session.scopedID
    }

    private func moveToProject(_ session: HermesSession, _ target: SidebarProjectTarget) {
        Task { @MainActor in
            _ = await SessionProjectMove.perform(
                session, to: target, model: model, control: controlCenter, store: workspaceStore)
        }
    }

    private struct ConversationList {
        let primary: [HermesSession]
        let additional: [(gatewayID: String, sessions: [HermesSession])]
        let count: Int
        let canMarkRead: Bool
        let markRead: () -> Void
        let refresh: () -> Void
        let refreshing: Bool
    }

    private func doneRows(
        _ rows: [HermesSession], gateway: SecondaryGatewayWorkspace?, statuses: [String: SidebarSessionStatus]
    ) -> [HermesSession] {
        guard chatLayout == .done else { return rows }
        let runtime = gateway?.model ?? model
        let seen = gateway?.model.sidebarSessionSeenStore.seenAtByKey ?? sidebarSnapshot.inputs.seenAtByKey
        let prompts = gateway?.sidebarPrompts ?? sidebarSnapshot.inputs.pendingPrompts
        let live = liveSidebarStatus(.needsYou, gatewayID: runtime.gatewaySettings.id, request: sidebarLiveRequest)
        let markers = reminders.markers
        let failures = Set(
            (runtime.interruptionCoordinator?.failures ?? []).filter {
                $0.gatewayID == gateway?.id
            }.map { ProfileScopedID(profileID: $0.profileID, resourceID: $0.sourceID) })
        return rows.filter { session in
            let profile = session.profileID ?? runtime.profileScopeID
            let owner = ProfileScopedID(profileID: profile ?? "default", resourceID: session.id)
            let marker = markers[.init(gateway: runtime.gatewaySettings.id, scope: owner)]
            let idle =
                !session.isWorking && !session.isHidden && prompts[owner] == nil
                && live?.attention[owner] == nil && !failures.contains(owner)
                && (gateway != nil || (statuses[session.id] ?? .none) == .none)
            return SidebarDoneFilter.includes(
                messages: session.messageCount, updated: session.lastUpdatedAt,
                seen: seen[SidebarSessionSeenStore.key(profileID: profile, sessionID: session.id)], idle: idle,
                unread: session.hasUnreadUpdate || marker?.unread == true
                    || (gateway == nil && unreadSidebarSessions.contains(owner)), snoozed: marker?.until != nil)
        }
    }

    private func conversationList(
        _ conversations: [HermesSession], type: SessionRecentsType, statuses: [String: SidebarSessionStatus]
    ) -> ConversationList {
        let primary = includesPrimaryGateway ? doneRows(conversations, gateway: nil, statuses: statuses) : []
        let additional = readySidebarGateways.map { gateway in
            let scope = profileScope(for: gateway)
            return (
                gatewayID: gateway.id,
                sessions: doneRows(
                    gateway.sidebarRecents(type, profileID: scope.profileID), gateway: gateway, statuses: statuses)
            )
        }
        let count = primary.count + additional.reduce(0) { $0 + $1.sessions.count }
        let canMarkRead =
            chatLayout != .sessions && chatLayout != .done
            && ((includesPrimaryGateway && hasUnread(conversations, statuses, type: type))
                || additional.contains { $0.sessions.contains(where: \.hasUnreadUpdate) })
        let markRead = {
            if includesPrimaryGateway { markAllSessionsRead(conversations, type: type) }
            for source in additional {
                gatewayWorkspaces.workspace(source.gatewayID)?.markRead(source.sessions.filter(\.hasUnreadUpdate))
            }
        }
        let refresh = {
            if includesPrimaryGateway {
                if showsAllProfiles { model.loadAllBotSessions(force: true) }
                model.loadSessions(reconcileHistory: true)
                controlCenter.refreshProjectNavigation()
            }
            for gateway in scopedGateways { gateway.refresh() }
        }
        let refreshing =
            (includesPrimaryGateway && sidebarSnapshot.inputs.isLoadingSessions)
            || scopedGateways.contains(where: \.isRefreshing)
        return ConversationList(
            primary: primary, additional: additional, count: count, canMarkRead: canMarkRead,
            markRead: markRead, refresh: refresh, refreshing: refreshing)
    }

    private func conversationActions(_ list: ConversationList, type: SessionRecentsType, style: DockThemePalette)
        -> some View
    {
        DockToolGroup {
            if list.canMarkRead {
                DockIconButton(
                    icon: .checks, label: "Mark all as read",
                    hasBackground: false, size: DockLayout.iconControlSize, style: style
                ) {
                    list.markRead()
                }
            }
            DockIconButton(
                icon: .arrowsClockwise,
                label: sidebarSnapshot.inputs.isLoadingSessions
                    ? "Refreshing \(type.rowName)…" : "Refresh \(type.rowName)",
                isBusy: list.refreshing,
                hasBackground: false, size: DockLayout.iconControlSize,
                style: style
            ) {
                list.refresh()
            }
        }
    }

    private func conversationListRows(
        _ list: ConversationList, type: SessionRecentsType,
        statuses: [String: SidebarSessionStatus], style: DockThemePalette
    ) -> some View {
        let primary = list.primary
        let additional = list.additional
        let count = list.count
        let limit = navigationState.recentSessionLimits[type] ?? 10
        return Group {
            if count == 0 {
                emptyConversations(list, type: type, style: style)
            } else {
                let held = pointerOrder[type]
                let rows = GatewaySidebarSession.merge(
                    primary: primary, additional: additional, limit: held == nil ? limit : nil)
                let visible = GatewaySidebarSession.preservingOrder(held, in: rows, limit: limit)
                VStack(spacing: 0) {
                    if additional.isEmpty {
                        ForEach(visible.map(\.session), id: \.[sidebarSection: "conversations"]) { session in
                            conversationSessionRow(session, statuses: statuses, style: style)
                        }
                    } else {
                        combinedRows(visible, statuses: statuses, style: style)
                    }
                }
                .onHover { inside in
                    if inside {
                        guard hostVisible else { return }
                        pointerOrder[type] = visible.map(\.id)
                    } else {
                        withAnimation(DockMotion.animation(reduceMotion: reduceMotion)) { pointerOrder[type] = nil }
                    }
                }
                // A panel hidden under the pointer may never report the exit.
                .onChange(of: hostVisible) { _, _ in pointerOrder[type] = nil }
                .onDisappear { pointerOrder[type] = nil }
            }
            if hasConversationOverflow(count) {
                conversationExpansionButton(type: type, count: count, primaryCount: primary.count)
                    .dockPadding(.leading, 12)
            }
        }
    }

    @ViewBuilder
    private func emptyConversations(
        _ list: ConversationList, type: SessionRecentsType, style: DockThemePalette
    ) -> some View {
        if list.refreshing {
            queueEmpty("Loading \(type.rowName)…", style: style, loading: true).dockPadding(.leading, 12)
        } else {
            DockEmptyState(
                title: type == .automation ? "No loaded runs" : "No loaded chats",
                icon: type == .automation ? .timer : .chatsCircle
            ) {
                Button("Refresh", action: list.refresh).buttonStyle(.dockLink)
            }
            .dockPadding(10)
        }
    }

    private func taskRow(_ task: WorkspaceTask, duplicateCount: Int = 1) -> some View {
        Button {
            navigationState.selectTask(task.id)
            onSelectTask(task)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(taskColor(task.status))
                        .frame(width: 6, height: 6)
                    Text(taskDisplayTitle(task))
                        .dockFont(.body, weight: .medium)
                        .foregroundStyle(Color.dockPrimaryText)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if duplicateCount > 1 {
                        Text("×\(duplicateCount)")
                            .dockFont(.metadata, weight: .semibold)
                            .foregroundStyle(Color.dockMetadataText)
                    }
                }
                if let detail = taskDisplayDetail(task) {
                    Text(detail)
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockSecondaryText)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .dockPadding(.horizontal, 12)
            .dockPadding(.vertical, 7)
            .background(isTaskSelected(task) ? Color.dockAccent.opacity(0.14) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: DockLayout.controlRadius - 1, style: .continuous))
        }
        .buttonStyle(.dockHover)
        .help(task.sessionID == nil ? "Open this task in Kanban" : "Open task conversation")
    }

    private func sessionRow(_ session: HermesSession, style: DockThemePalette) -> some View {
        let controls = SessionNavConversationSessionRow.controls(
            togglePin: { togglePin(session) },
            onSelect: { onSelectSession(session) }
        )

        return SessionNavConversationSessionRow(
            session: session,
            isSelected: isSessionSelected(session),
            isProjectLinked: sidebarSnapshot.linkedSessionIDs.contains(session.id),
            projectName: sidebarSnapshot.projectNameBySessionID[session.id],
            attentionDot: sidebarSnapshot.attentionDots[session.id],
            isPinned: isPinned(session),
            style: style,
            onSelect: controls.select,
            onTogglePin: controls.togglePin
        )
        .equatable()
    }

    private func taskColor(_ status: WorkspaceTaskStatus) -> Color {
        switch status {
        case .todo: .dockSecondaryText
        case .inProgress: .dockAccent
        case .awaitingApproval: .dockWarning
        case .readyForReview: .dockSuccess
        case .done: .dockMetadataText
        }
    }

    private func isTaskSelected(_ task: WorkspaceTask) -> Bool {
        guard activeGlobalTab == nil, !isArtifactsActive else { return false }
        return navigationState.selection.isTaskSelected(task.id)
    }

    private func isSessionSelected(_ session: HermesSession) -> Bool {
        guard activeGlobalTab == nil, !isArtifactsActive else { return false }
        return navigationState.selection.isSessionSelected(session.id)
            || sessionPanes.isShowingSession(session.id)
    }

    private func taskDisplayTitle(_ task: WorkspaceTask) -> String {
        guard task.title == "Untitled chat",
            let sessionID = task.sessionID,
            let session = model.sessions.first(where: { $0.id == sessionID })
        else { return task.title }
        return session.displayTitle
    }

    private func taskDisplayDetail(_ task: WorkspaceTask) -> String? {
        if !task.summary.isEmpty { return task.summary }
        guard let sessionID = task.sessionID,
            let session = model.sessions.first(where: { $0.id == sessionID })
        else { return nil }
        return session.displayPreview
    }

    private func compactCount(_ count: Int) -> String {
        count > 99 ? "99+" : "\(count)"
    }
}

private struct SidebarBotAvatarStack: View {
    let rosters: [BotModeModel]
    let size: CGFloat
    let style: DockThemePalette
    @Environment(\.dockWorkspaceScale) private var scale
    @State private var revision = 0

    var body: some View {
        let _ = revision
        let groups = rosters.map { roster in
            Array(roster.bots.lazy.filter { !$0.isHidden && !roster.isAvatarPending($0) }.prefix(3))
                .map { (bot: $0, image: roster.avatarImages[$0.id]) }
        }
        // Give each gateway a slot before filling the remaining space with more bots.
        let avatars = (0..<3).flatMap { index in
            groups.compactMap { $0.indices.contains(index) ? $0[index] : nil }
        }.prefix(3)
        let points = DockWorkspaceScale.points(size, scale: scale)
        let step = points * 0.2
        let faceSize = avatars.count == 1 ? size : size * 0.6
        let cutout = DockWorkspaceScale.points(faceSize, scale: scale)
        ZStack {
            if avatars.isEmpty {
                DockIcon(.usersThree, size: 15, color: style.secondaryText)
            }
            ForEach(Array(avatars.indices.reversed()), id: \.self) { index in
                let x = (CGFloat(index) - CGFloat(avatars.count - 1) / 2) * step
                if index < avatars.count - 1 {
                    // Clear the rear layers without painting a disc over the picker background.
                    Circle()
                        .fill(.foreground)
                        .frame(width: cutout, height: cutout)
                        .offset(x: x)
                        .blendMode(.destinationOut)
                }
                BotAvatarView(
                    bot: avatars[index].bot, imageData: avatars[index].image,
                    size: faceSize, animated: false, mood: .idle
                )
                .offset(x: x)
            }
        }
        .compositingGroup()
        .frame(width: points, height: points)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onReceive(Publishers.MergeMany(rosters.map(\.objectWillChange))) { _ in revision &+= 1 }
    }
}

struct BotRailProfileTip: View {
    let bot: BotSummary
    let imageData: Data?
    var gatewayName: String? = nil

    var body: some View {
        let role = bot.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let description = bot.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                BotAvatarView(bot: bot, imageData: imageData, size: 36, animated: false, mood: .idle)
                VStack(alignment: .leading, spacing: 2) {
                    Text(bot.name)
                        .dockFont(.navigation, weight: .semibold)
                        .foregroundStyle(Color.dockPrimaryText)
                        .lineLimit(2)
                    if !role.isEmpty {
                        Text(role)
                            .dockFont(.metadata)
                            .foregroundStyle(Color.dockSecondaryText)
                            .lineLimit(2)
                    }
                    if let gatewayName {
                        GatewaySessionPill(name: gatewayName)
                    }
                }
            }
            if !description.isEmpty {
                Color.dockBorderLight.frame(height: DockLayout.hairline)
                Text(description)
                    .dockFont(.body)
                    .foregroundStyle(Color.dockPrimaryText)
                    .lineSpacing(2)
                    .lineLimit(12)
            }
        }
    }
}
