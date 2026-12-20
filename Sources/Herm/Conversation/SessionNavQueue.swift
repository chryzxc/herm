import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct SessionNavQueue: View, Equatable {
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
    let onCreateBot: (() -> Void)?
    let showsFullscreenToggle: Bool
    let isFullscreen: Bool
    let onFullscreenToggle: () -> Void
    let onSelectProfile: (String) -> Void
    let onOpenWindow: (() -> Void)?
    let isDockedWindow: Bool
    let showsWindowTitleRow: Bool
    @Binding var isSidebarCollapsed: Bool
    @AppStorage("herm.chats.usesBotRail") private var usesBotRail = false
    @AppStorage("herm.sessions.hiddenSidebarOptions") private var hiddenSidebarOptions =
        SessionRailSection.defaultHiddenOptions
    @State private var sidebarArchive: (request: ArchiveRequest, result: SessionSidebarArchive?)?
    @State private var remoteArchive: [String: SessionSidebarArchive] = [:]
    @State private var remoteArchiveUnavailable = Set<String>()
    @State private var archiveMutationRevision: UInt64 = 0
    @State private var sidebarLiveResults: [String: SidebarLiveResult] = [:]
    @State private var sessionSearchQuery = ""
    @State private var loadingOlderRecents: SessionRecentsType?
    private struct Search: Equatable, Sendable {
        let query: String
        let primary: SessionSidebarSearch.Request?
        let peers: [GatewaySessionSearch]

        func resolve() -> SearchResult {
            let local = primary?.matches() ?? []
            let remote = peers.map { peer in
                (peer.gatewayID, SidebarAgentGrouping.sortedNewestFirst(peer.matches(query), tieBreakByID: true))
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
    @State private var isProfileHovering = false
    @State private var botRailViewport: CGRect = .zero
    @State private var creatingProjectPath: String?
    @State private var isShowingProjectSheet = false
    private let sidebarSessionSeenStore = SidebarSessionSeenStore.shared
    @State private var botUnreadCounts: [String: Int] = [:]
    private let reminders = SidebarReminders.shared
    private var reminderScope: SidebarReminderScope {
        SidebarReminderScope(
            store: reminders, gateway: primaryGatewayID, profile: sidebarSnapshot.inputs.profileScopeID)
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
        onCreateBot: (() -> Void)? = nil,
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
            lhs.activeSessionID == rhs.activeSessionID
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
        showsGatewayBadges ? model.gatewaySettings.name : nil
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
        guard showsAllProfiles,
            let owner = SidebarAgentGrouping.owner(session, scopeProfileID: sidebarSnapshot.inputs.profileScopeID),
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
        listPanel(style: style)
            .environment(\.reminderScope, reminderScope)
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
                    }.buttonStyle(.dockHover).dockPadding(8).background(style.background)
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
    private func titleActions(style: DockThemePalette) -> some View {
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

        DockMenu {
            DockMenu {
                DockMenuChoices(selection: $usesBotRail) {
                    DockMenuOption("Bot rail", value: true, leading: AnyView(DockIcon(.sidebarSimple, size: 14)))
                    DockMenuOption("Bot menu", value: false, leading: AnyView(DockIcon(.caretUpDown, size: 14)))
                }
            } label: {
                Text("Bot switcher layout")
            }
            DockMenu {
                ForEach(SessionRailSection.filterOptions, id: \.self) { option in
                    Toggle(
                        option.title,
                        isOn: Binding(
                            get: { option.isVisible(in: hiddenSidebarOptions) },
                            set: { visible in
                                guard visible != option.isVisible(in: hiddenSidebarOptions) else { return }
                                hiddenSidebarOptions = option.toggled(in: hiddenSidebarOptions)
                            })
                    )
                    .dockMenuKeepOpen()
                }
            } label: {
                Text("Show sidebar sections")
            }
        } label: {
            DockIcon(.dotsThreeVertical, size: DockLayout.toolbarIconSize, color: style.secondaryText)
                .frame(width: DockLayout.iconControlSize, height: DockLayout.iconControlSize)
        }
        .help("Sidebar options")
        .accessibilityLabel("Sidebar options")
    }

    /// Secondary panel: identity, new conversation, and the session lists.
    private func listPanel(style: DockThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // The session list owns its title strip beside the conversation and inspector.
            if isDockedWindow && showsWindowTitleRow {
                HStack(spacing: 0) {
                    DockTitleLeadingControls { DockSidebarToggle(isCollapsed: $isSidebarCollapsed) }
                    Spacer(minLength: 0)
                        .frame(maxHeight: .infinity)
                        .background { TitlebarDoubleClickArea() }
                    titleActions(style: style)
                }
                .dockPadding(.leading, DockWindowChrome.sidebarToggleLeading)
                .dockPadding(.trailing, 8)
                .frame(height: DockWindowChrome.titleRowHeight)
                .dockShellChrome()
            }
            if !gatewayWorkspaces.workspaces.isEmpty && !showsBotRail {
                GatewaySidebarScopeBar(picker: sidebarGatewayPicker, style: style)
                    .dockPadding(.top, 8)
            }
            HStack(alignment: .top, spacing: 0) {
                if showsBotRail {
                    botRail(style: style)
                }
                sessionList(style: style)
            }
            .dockPadding(.top, 8)
        }
        .dockShellPane()
        .frame(maxWidth: .infinity)
    }

    private func sessionList(style: DockThemePalette) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !isDockedWindow || !showsBotRail {
                HStack(spacing: 2) {
                    if !isDockedWindow {
                        DockSidebarToggle(isCollapsed: $isSidebarCollapsed)
                        titleActions(style: style)
                    }
                    if !showsBotRail { sidebarBotPicker(style: style) }
                }
                .dockPadding(.leading, isDockedWindow ? 12 : 6)
                .dockPadding(.trailing, 12)
            }

            HStack(spacing: 6) {
                sessionSearchField
                sidebarNewChat(style: style)
            }
            .disabled(!selectedGatewayIsReady)
            .dockPadding(.horizontal, 12)
            .dockPadding(.top, 12)
            .dockPadding(.bottom, 2)
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 4) {
                    if includesPrimaryGateway, selectedGatewayIsReady { BotActivityBanner(roster: botMode) }
                    ForEach(readySidebarGateways) { gateway in
                        BotActivityBanner(roster: gateway.bots)
                    }
                }
                .dockPadding(.horizontal, 8)
                .allowsHitTesting(false)
            }
            .zIndex(1)

            globalRailBar(style: style)
                .dockButtonSize(.standard)
        }
        .frame(maxWidth: .infinity)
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
                    "All bots", isSelected: navigationState.showsAllProfiles, style: style, action: selectAllProfiles
                ) {
                    Text("All").dockFont(.compactStatus, weight: .semibold).foregroundStyle(style.primaryText)
                }
                .dockHoverTip("All bots", edge: .trailing)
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

            if railGatewayID == nil || railGatewayID == primaryGatewayID, canCreateBot, let onCreateBot {
                DockIconButton(icon: .plus, label: "New Bot", style: style, action: onCreateBot)
                    .dockPadding(.bottom, 6)
            }
        }
        .frame(width: DockBotRailMetrics.width)
        .dockShellChrome()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Bot rail")
    }

    private func botRailRows(
        roster: BotModeModel, gateway: SecondaryGatewayWorkspace?, style: DockThemePalette
    ) -> some View {
        DockProfilePickerList(
            bots: roster.bots.filter { !$0.isHidden },
            order: (gateway?.workspaceStore ?? workspaceStore).profilePickerOrder,
            style: style, isRail: true, containingViewport: botRailViewport
        ) { bot in
            botRailRow(bot, roster: roster, gateway: gateway, style: style)
        }
    }

    /// "All gateways" is one list, so a bot can be dragged above or below bots of any gateway.
    private func allGatewaysRailRows(style: DockThemePalette) -> some View {
        let gateways = gatewayWorkspaces.workspaces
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
                style: style, isRail: true, containingViewport: botRailViewport
            ) { key in
                if let entry = byKey[key.id] {
                    botRailRow(entry.bot, roster: entry.roster, gateway: entry.gateway, style: style)
                        .environment(\.botActivityPresentation, entry.roster.activityPresentation)
                }
            }
        }
        // Remote rosters refresh themselves while their roster view is on screen.
        .background {
            ForEach(gateways) { gateway in
                GatewaySidebarBotRoster(bots: gateway.bots) { _ in Color.clear.frame(width: 0, height: 0) }
            }
        }
    }

    @ViewBuilder
    private func botRailRow(
        _ bot: BotSummary, roster: BotModeModel, gateway: SecondaryGatewayWorkspace?, style: DockThemePalette
    ) -> some View {
        let selected =
            if let gateway { profileScope(for: gateway).profileID == bot.id } else {
                includesPrimaryGateway && !showsGatewayBadges && !navigationState.showsAllProfiles
                    && bot.id == selectedBot?.id
            }
        let imageData = roster.avatarImages[bot.id]
        let title = gateway.map { "\(bot.name) · \($0.settings.name)" } ?? bot.name
        let gatewayName =
            gatewayWorkspaces.workspaces.isEmpty ? nil : (gateway?.settings.name ?? model.gatewaySettings.name)
        botRailButton(
            title, isSelected: selected, style: style,
            action: { selectPickerBot(bot, gateway: gateway, keepsGatewayFilter: true) }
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
                DockIcon(
                    gateway?.settings.mode == .local || (gateway == nil && isPrimaryGatewayLocal)
                        ? .desktop : .globe,
                    size: 10, color: .dockSecondaryText
                )
                .dockPadding(2)
                .background(Circle().fill(Color.dockSurface))
                .offset(x: -4)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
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
        let visible = botMode.bots.filter { !$0.isHidden }
        if let id = botMode.selectedProfileID,
            let selected = visible.first(where: { $0.id == id })
        {
            return selected
        }
        return visible.first(where: \.isDefault) ?? visible.first
    }

    private var visibleBots: [BotSummary] { botMode.bots.filter { !$0.isHidden } }

    /// Projects belong to the primary Hermes profile. Keep the legacy
    /// single-profile/unsupported behavior intact, but do not expose project
    /// navigation while another visible Bot is selected.
    private var showsProjectsForSelectedBot: Bool {
        visibleBots.count <= 1 || selectedBot?.isDefault == true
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
        let allProfiles = gateway == nil ? showsGatewayBadges || showsAllProfiles : bot == nil
        let name = bot?.name ?? (allProfiles ? "All bots" : "Herm")
        let subtitle = bot?.title
        let isSwitchable = showsGatewayBadges || gateway != nil || bots.count > 1
        let label = subtitle.map { "\(name) — \($0)" } ?? name
        let identity = HStack(spacing: 9) {
            if allProfiles {
                allProfilesMark(roster: roster, size: 28, style: style)
            } else if let bot, roster.isAvatarPending(bot) {
                // Startup: the avatar is still loading, so hold its slot instead of a stand-in face.
                DockLoadingIndicator().controlSize(.small).frame(width: 28, height: 28)
                    .accessibilityLabel("Loading \(bot.name)'s avatar")
            } else if let bot {
                BotAvatarView(bot: bot, imageData: roster.avatarImages[bot.id], size: 28)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: DockLayout.controlRadius - 1, style: .continuous).fill(
                        style.selectedFill)
                    DockIcon(.robot, size: 15, color: style.secondaryText)
                }
                .frame(width: 28, height: 28)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .dockFont(.navigation, weight: .semibold)
                    .foregroundStyle(style.theme == .hermesClassic ? style.accent : style.primaryText)
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .dockFont(.metadata)
                        .foregroundStyle(style.metadataText)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if isSwitchable {
                // Other Bots' activity, so it is visible without opening the switcher.
                if gateway == nil, !allProfiles {
                    botActivityBadge(for: bots.filter { $0.id != bot?.id }, style: style)
                }
                DockIcon(.caretUpDown, size: 12, color: style.metadataText)
            }
        }
        .dockPadding(.horizontal, 6)
        .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DockControlMetrics.cornerRadius, style: .continuous)
                .fill(
                    isSwitchable && (isProfileHovering || isProfileSelectorPresented)
                        ? style.surface4.opacity(0.6) : .clear)
        )
        .contentShape(Rectangle())

        return Group {
            if isSwitchable {
                Button {
                    isProfileSelectorPresented.toggle()
                } label: {
                    identity
                }
                .buttonStyle(.dockHover)
                .onHover { isProfileHovering = $0 }
                .dockPopover(isPresented: $isProfileSelectorPresented, arrowEdge: .top) {
                    profileSelectorPopover(roster: roster, gateway: gateway, selectedBot: bot, style: style)
                }
                .help("Switch Bot")
                .accessibilityLabel("Select Bot, currently \(label)")
            } else {
                identity.accessibilityLabel("Current Bot: \(label)")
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
        if showsGatewayBadges {
            DockGroupedProfilePicker(style: style) { viewport in
                allProfilesPickerRow(isSelected: true, roster: roster, gateway: nil, style: style)
                profilePickerGroup(roster: botMode, gateway: nil, style: style, viewport: viewport)
                ForEach(scopedGateways) { gateway in
                    GatewaySidebarBotRoster(bots: gateway.bots) { roster in
                        profilePickerGroup(roster: roster, gateway: gateway, style: style, viewport: viewport)
                    }
                }
            }
        } else if let gateway, !roster.bots.contains(where: { !$0.isHidden }) {
            DockEmptyState(
                title: roster.isRefreshing ? "Loading bots…" : "No bots to show",
                detail: gateway.issue != nil ? "Reconnect to load the bot list." : roster.inventory.diagnostic
            )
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
                        ? "Loading bots…"
                        : (roster.inventory.diagnostic.isEmpty ? "No bots" : roster.inventory.diagnostic),
                    style: style)
            } else {
                DockProfilePickerList(
                    bots: bots, order: order, style: style, containingViewport: viewport
                ) { bot in
                    profilePickerRow(bot, roster: roster, gateway: gateway, isSelected: false, style: style)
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
            style: style, showsHeader: true,
            header: { allProfilesPickerRow(isSelected: allProfiles, roster: roster, gateway: gateway, style: style) },
            row: { option in
                profilePickerRow(
                    option, roster: roster, gateway: gateway, isSelected: !allProfiles && option.id == selectedBot?.id,
                    style: style)
            })
    }

    private func selectPickerBot(
        _ bot: BotSummary, gateway: SecondaryGatewayWorkspace?, keepsGatewayFilter: Bool = false
    ) {
        let gatewayID = gateway?.id ?? primaryGatewayID
        if keepsGatewayFilter {
            if showsRailGatewayBadges { navigationState.selectSidebarBotGateway(gatewayID) }
        } else if showsGatewayBadges {
            navigationState.sidebarGatewayID = gatewayID
        }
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
            if showsGatewayBadges {
                isProfileSelectorPresented = false
            } else if let gateway {
                navigationState.sidebarGatewayProfiles[gateway.id] = nil
                isProfileSelectorPresented = false
            } else {
                selectAllProfiles()
            }
        } label: {
            HStack(spacing: 9) {
                allProfilesMark(roster: roster, size: 22, style: style)
                Text("All bots")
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
        .accessibilityLabel("Show conversations from all bots")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func sidebarNewChat(style: DockThemePalette) -> some View {
        if let gateway = selectedRemoteGateway {
            DockIconButton(icon: .notePencil, label: "New chat on \(gateway.settings.name)", size: 24, style: style) {
                onNewGatewayChat(gateway, nil, navigationState.sidebarProfile(on: gateway.id))
            }
            .disabled(!gateway.canStartChat)
        } else if gatewayWorkspaces.workspaces.isEmpty || selectedSidebarGatewayID != nil {
            DockIconButton(icon: .notePencil, label: "New chat", size: 24, style: style) {
                onNewConversation(nil)
            }
        } else {
            DockMenu {
                DockMenu(model.gatewaySettings.name, icon: isPrimaryGatewayLocal ? .desktop : .globe) {
                    newChatBotPicker(roster: botMode, gateway: nil)
                }
                ForEach(gatewayWorkspaces.workspaces) { gateway in
                    DockMenu(gateway.settings.name, icon: gateway.settings.mode == .local ? .desktop : .globe) {
                        GatewaySidebarBotRoster(bots: gateway.bots) { roster in
                            newChatBotPicker(roster: roster, gateway: gateway)
                        }
                    }
                    .disabled(!gateway.canStartChat)
                }
            } label: {
                DockIconButtonLabel(icon: .notePencil, size: 24, style: style)
            }
            .help("New chat")
            .accessibilityLabel("New chat on a gateway")
        }
    }

    @ViewBuilder
    private func newChatBotPicker(roster: BotModeModel, gateway: SecondaryGatewayWorkspace?) -> some View {
        let order = (gateway?.workspaceStore ?? workspaceStore).profilePickerOrder
        let choices = BotChatChoice.newChatChoices(
            bots: order.ordered(roster.bots), avatars: roster.avatarImages, gatewayID: gateway?.id)
        if choices.isEmpty {
            DockEmptyState(
                title: roster.isRefreshing ? "Loading bots…" : "No bots to show",
                detail: roster.inventory.diagnostic
            )
            .dockPadding(12)
            .frame(width: 240)
        } else {
            BotChatPickerRows(choices: choices) { choice in
                guard roster.bots.contains(where: { $0.id == choice.bot.id && !$0.isHidden }) else { return }
                if let gateway {
                    onNewGatewayChat(gateway, nil, choice.bot.id)
                } else {
                    onNewConversation(choice.bot.id)
                }
            }
            .frame(width: 190)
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
            selection: Binding(get: { selectedSidebarGatewayID }, set: { navigationState.sidebarGatewayID = $0 })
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

    /// A one-line horizontal rail keeps global navigation compact and makes
    /// selection independent from every neighbouring destination.
    private func globalRailBar(style: DockThemePalette) -> some View {
        let projects = sidebarSnapshot.linkedProjectGroups
        let pinned = pinnedSessionPresentation
        let pinnedCount = scopedGateways.reduce(includesPrimaryGateway ? pinned.count : 0) { count, gateway in
            let scope = profileScope(for: gateway)
            return count + gateway.sidebarPins.count { scope.includes($0.profileID) }
        }
        let statuses = sidebarSnapshot.sessionStatuses
        let bookmarks = visibleBookmarks()
        let bookmarkCount = bookmarks.reduce(0) { $0 + $1.records.count }
        // A lazy section can reuse a closure that captures only the observable reference.
        // Capture the rendered values so both its rows and header follow each toggle.
        let expandedSections = disclosure.expandedSections

        let connectionStatuses = ForEach(scopedGateways.filter { $0.reachability != .connected }) { gateway in
            GatewaySidebarConnectionStatus(workspace: gateway, showsName: showsGatewayBadges)
                .dockPadding(.horizontal, 12)
        }

        return Group {
            if !selectedGatewayIsReady || isSearchingSessions {
                // Search results read as one list, so they keep a single scroll.
                SessionSidebarSectionScroll {
                    connectionStatuses.dockPadding(.horizontal, 6)
                    // Without a ready gateway keep the status visible, without mounting stale sections.
                    if selectedGatewayIsReady {
                        searchResultRows(pinned: pinned, statuses: statuses, style: style)
                            .dockPauseHitTestingWhileScrolling()
                        if SessionRailSection.archived.isVisible(in: hiddenSidebarOptions) {
                            let expanded = disclosure.binding(
                                for: .archived, rendered: expandedSections.contains(.archived))
                            filterOutline(.archived, expanded: expanded, style: style)
                        }
                    }
                }
            } else {
                let recents = showsAllProfiles ? sidebarSnapshot.allBotRecents : sidebarSnapshot.scopedRecents
                let scope = sessionSearchScope
                let conversations = includesPrimaryGateway ? recents.conversations.filter(scope.includes) : []
                let automations =
                    includesPrimaryGateway && SessionRailSection.automations.isVisible(in: hiddenSidebarOptions)
                    ? recents.automations.filter(scope.includes) : []
                let sections = navigationState.sectionOrder.filter { $0.isVisible(in: hiddenSidebarOptions) }
                let sleeping = (conversations + automations).filter {
                    reminders.markers[reminderScope.key($0)]?.until != nil
                }
                SessionSidebarSectionStack {
                    if !sleeping.isEmpty {
                        DockMenu {
                            ForEach(sleeping) { session in
                                Button("Wake " + session.displayTitle, icon: .bellRinging) {
                                    reminders.snooze(reminderScope.key(session), until: nil)
                                }
                            }
                        } label: {
                            Text("Snoozed · \(sleeping.count)").dockFont(.metadata).foregroundStyle(style.secondaryText)
                        }
                    }
                    connectionStatuses.dockPadding(.horizontal, 6)
                    ForEach(sections, id: \.self) { section in
                        let expanded = disclosure.binding(for: section, rendered: expandedSections.contains(section))
                        SessionSidebarSectionScroll(holdsOneSection: true) {
                            switch section {
                            case .pinned:
                                if pinnedCount + bookmarkCount > 0
                                    || (includesPrimaryGateway && pinned.status != .empty)
                                {
                                    pinnedOutline(
                                        pinned, count: pinnedCount + bookmarkCount, expanded: expanded,
                                        statuses: statuses,
                                        bookmarks: bookmarks, style: style)
                                }
                            case .recents:
                                conversationOutline(
                                    conversations, type: .conversations, expanded: expanded, statuses: statuses,
                                    style: style)
                            case .projects:
                                projectsOutline(projects, statuses: statuses, style: style)
                            case .automations:
                                conversationOutline(
                                    automations, type: .automation, expanded: expanded, statuses: statuses, style: style
                                )
                            case .unread, .needsYou, .running, .archived:
                                filterOutline(section, expanded: expanded, style: style)
                            }
                        }
                    }
                    SessionRailEndDropZone(state: navigationState).dockPadding(.horizontal, 6)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: usesBotRail) { _, enabled in
            if !enabled, navigationState.sidebarBotGatewayID != nil {
                navigationState.selectGatewayScope(nil, primaryGatewayID: primaryGatewayID)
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
            // ponytail: 10s roster poll while the rail is on screen (cancelled
            // on disappear); Hermes has no roster push event.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                await botMode.refreshNow(minimumInterval: 10)
                if visibleBots.count > 1, !model.isLoadingSessions, !model.isPollingSessions,
                    !model.sessionIndexReadRecently(within: 10)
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
            let botChats = SessionSidebarBotChats(botMode.bots)
            let groups = projects.map { group in
                let sessions = group.sessions.filter {
                    botChats.includes($0, fallbackProfileID: sidebarSnapshot.inputs.projectProfileID)
                }
                return SessionNavConversationGroup(
                    id: group.id, title: group.title, sessions: sessions,
                    declaredSessionCount: max(0, group.declaredSessionCount - (group.sessions.count - sessions.count)),
                    projectID: group.projectID, projectPath: group.projectPath, isLinked: group.isLinked)
            }
            SessionNavProjectList(
                groups: includesPrimaryGateway && showsProjectsForSelectedBot ? groups : [],
                selectedSessionID: navigationState.selectedProjectSessionID,
                shownSessionIDs: sessionPanes.shownSessionIDs,
                activeSessionID: sidebarSnapshot.inputs.activeSessionID,
                attentionDots: sidebarSnapshot.attentionDots,
                sessionStatuses: statuses,
                isLoadingProjects: includesPrimaryGateway && sidebarSnapshot.inputs.isLoadingProjects,
                isRefreshing: (includesPrimaryGateway && sidebarSnapshot.inputs.isRefreshingProjectNavigation)
                    || scopedGateways.contains(where: \.isRefreshing),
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
                onRefresh: {
                    if includesPrimaryGateway { controlCenter.refreshProjectNavigation() }
                    for gateway in scopedGateways { gateway.refresh() }
                },
                navigationState: navigationState,
                onAddProject: { isShowingProjectSheet = true },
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
                gatewayName: primaryGatewayName,
                isLocalGateway: isPrimaryGatewayLocal,
                // Gateways with nothing to list draw no rows, so the list's own empty state takes over.
                additionalProjects: readySidebarGateways.contains(where: { gateway in
                    !showsGatewayBadges || gateway.projectsIssue != nil
                        || gateway.sidebarProjects.contains { profileScope(for: gateway).includes($0.profileID) }
                })
                    ? AnyView(secondaryGatewayRows(.projects, style: style)) : nil,
                allowsAddingProject: includesPrimaryGateway && showsProjectsForSelectedBot
            )
        }
    }

    private struct ArchiveRequest: Equatable {
        let scope: SessionSidebarArchive.Scope
        let revision: UInt64
    }

    private var archiveRequest: ArchiveRequest? {
        guard includesPrimaryGateway, hostVisible, !isSidebarCollapsed,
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
        guard hostVisible, !isSidebarCollapsed, disclosure.expandedSections.contains(.archived),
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
        let scope = profileScope(for: gateway)
        let query = sessionSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows =
            section == .archived
            ? remoteArchive[gateway.id]?.sessions ?? []
            : section == .needsYou
                ? gateway.activitySessions.filter { !$0.isHidden && $0.appearsInSessionList }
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
                    && attention[sidebarOwner(of: session)] == nil
            case .needsYou:
                return gateway.reachability == .connected && attention[sidebarOwner(of: session)] != nil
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
        let promptRevision: UInt64

        func matches(_ other: Self, section: SessionRailSection) -> Bool {
            transport == other.transport && profiles == other.profiles && connectionEpoch == other.connectionEpoch
                && (section != .needsYou || promptRevision == other.promptRevision)
        }
    }

    private struct SidebarLiveResult: Equatable, Sendable {
        let source: SidebarLiveSource
        let statuses: [SessionRailSection: SessionSidebarLiveStatus]
    }

    private var sidebarLiveRequest: SidebarLiveRequest? {
        guard hostVisible, !isSidebarCollapsed, !isSearchingSessions else { return nil }
        let sections = disclosure.expandedSections.intersection([.needsYou, .running])
            .filter { $0.isVisible(in: hiddenSidebarOptions) }
        guard !sections.isEmpty else { return nil }
        var sources: [String: SidebarLiveSource] = [:]
        if includesPrimaryGateway {
            let current = selectedBot?.id ?? sidebarSnapshot.inputs.profileScopeID ?? "default"
            let profiles = showsAllProfiles && !visibleBots.isEmpty ? visibleBots.map(\.id).sorted() : [current]
            sources[primaryGatewayID] = SidebarLiveSource(
                transport: ObjectIdentifier(model), profiles: profiles,
                connectionEpoch: model.botSelectionConnectionEpoch,
                promptRevision: model.sidebarPromptRevision)
        }
        if sections.contains(.needsYou) {
            for gateway in readySidebarGateways {
                let roster = gateway.bots.bots.filter { !$0.isHidden }.map(\.id)
                let profiles =
                    profileScope(for: gateway).profileID.map { [$0] }
                    ?? (roster.isEmpty
                        ? Set(gateway.sessions.compactMap(\.profileID)).union(["default"]).sorted() : roster.sorted())
                sources[gateway.id] = SidebarLiveSource(
                    transport: ObjectIdentifier(gateway.model), profiles: profiles,
                    connectionEpoch: gateway.model.botSelectionConnectionEpoch,
                    promptRevision: gateway.model.sidebarPromptRevision)
            }
        }
        return SidebarLiveRequest(sections: sections, sources: sources)
    }

    private func pollSidebarLiveStatus(_ request: SidebarLiveRequest?) async {
        guard !Task.isCancelled, let request else { return }
        // Each gateway publishes independently so a slow peer cannot hold back other rows.
        while !Task.isCancelled {
            await withTaskGroup(of: (String, SidebarLiveResult).self) { group in
                for (id, source) in request.sources {
                    guard
                        let rpc = id == primaryGatewayID
                            ? model.interruptRPC : gatewayWorkspaces.workspace(id)?.model.interruptRPC
                    else { continue }
                    let sections = id == primaryGatewayID ? request.sections : [.needsYou]
                    group.addTask {
                        let statuses = await rpc.sharedSidebarLiveStatus(
                            for: sections, profiles: source.profiles, connectionEpoch: source.connectionEpoch,
                            promptRevision: source.promptRevision)
                        return (id, SidebarLiveResult(source: source, statuses: statuses))
                    }
                }
                for await (id, result) in group {
                    if !Task.isCancelled, sidebarLiveResults[id] != result {
                        sidebarLiveResults[id] = result
                    }
                }
            }
            try? await Task.sleep(for: .seconds(10))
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
        _ section: SessionRailSection, expanded: Binding<Bool>, style: DockThemePalette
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
                        queueEmpty(message, style: style).dockPadding(.leading, 12)
                    }
                    if archiveLoading {
                        queueEmpty("Loading archived sessions…", style: style).dockPadding(.leading, 12)
                    }
                    if attentionLoading && message == nil {
                        queueEmpty("Loading session status…", style: style).dockPadding(.leading, 12)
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
                isExpanded: expanded, style: style, isSidebarHeader: true
            )
            .sessionRailReorder(section, state: navigationState)
            .frame(maxWidth: .infinity)
            .dockPadding(.top, style.sectionSpacing)
            .dockPadding(.bottom, expanded.wrappedValue ? 2 : 0)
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
        guard isSearchingSessions else { return nil }
        return Search(
            query: sessionSearchQuery, primary: primarySearchRequest,
            peers: readySidebarGateways.compactMap { $0.searchInput(profileID: profileScope(for: $0).profileID) })
    }

    private var primarySearchRequest: SessionSidebarSearch.Request? {
        guard isSearchingSessions, includesPrimaryGateway else { return nil }
        return SessionSidebarSearch.Request(
            query: sessionSearchQuery,
            conversations: showsAllProfiles ? sidebarSnapshot.allBotConversations : sidebarSnapshot.conversations,
            pinned: pinnedSessionPresentation.sessions, projects: sidebarSnapshot.projectNameBySessionID,
            scope: sessionSearchScope)
    }

    private var sessionSearchField: some View {
        DockSearchField(
            placeholder: "Search sessions", text: $sessionSearchQuery,
            accessibilityDescription: "Search sidebar sessions", accessibilityID: "sidebar-session-search")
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
                .opacity(sidebarSnapshot.inputs.isLoadingSessions ? 1 : 0)
                .accessibilityLabel("Refreshing sessions")
                .accessibilityHidden(!sidebarSnapshot.inputs.isLoadingSessions)
        }
        .dockPadding(8)
        if result != nil, count == 0 {
            queueEmpty("No matching loaded sessions", style: style)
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

    private func queueEmpty(_ text: String, style: DockThemePalette) -> some View {
        Text(text)
            .dockFont(.body)
            .foregroundStyle(style.metadataText)
            .dockPadding(.horizontal, 8)
            .dockPadding(.vertical, 7)
    }

    @ViewBuilder
    private func queueOverflowButton(total: Int, visible: Int, title: String, action: @escaping () -> Void) -> some View
    {
        if total > visible {
            Button(action: action) {
                HStack(spacing: 6) {
                    Text("Showing \(visible) of \(compactCount(total))")
                    Text(title)
                }
                .dockFont(.control)
                .foregroundStyle(Color.dockAccent)
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.dockLink)
        }
    }

    private func conversationExpansionButton(
        type: SessionRecentsType, count: Int, primaryCount: Int, style: DockThemePalette
    ) -> some View {
        let limit = navigationState.recentSessionLimits[type] ?? 10
        let hasPrimaryHistory =
            includesPrimaryGateway
            && (showsAllProfiles
                ? sidebarSnapshot.inputs.hasOlderAllBotSessions : sidebarSnapshot.inputs.hasOlderSessions)
        let peers = readySidebarGateways.filter {
            $0.hasOlderSidebarSessions(profileID: profileScope(for: $0).profileID)
        }
        let showsMore = count > limit || hasPrimaryHistory || !peers.isEmpty
        return Button {
            guard showsMore else {
                navigationState.recentSessionLimits[type] = 10
                return
            }
            let next = max(10, min(limit, count)) + 10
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
                    loadingOlderRecents == type
                        ? "Loading more \(type.rowName)…"
                        : showsMore ? "Show more \(type.rowName)" : "Show recent \(type.rowName)")
                DockIcon(showsMore ? .caretDown : .caretUp)
                    .dockFont(.metadata, weight: .bold)
            }
            .dockFont(.control)
            .foregroundStyle(style.secondaryText)
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockLink)
        .disabled(loadingOlderRecents != nil)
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
        conversations.contains {
            statuses[$0.id] == .unreadComplete || reminders.markers[reminderScope.key($0)]?.unread == true
        }
            || (type == .conversations && botUnreadCounts.values.contains { $0 > 0 })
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

    /// Section rows remain lazy; only the header is pinned by the rail.
    @ViewBuilder
    private func pinnedOutline(
        _ pinned: PinnedSessionPresentation, count: Int, expanded: Binding<Bool>,
        statuses: [String: SidebarSessionStatus], bookmarks: [SidebarBookmarkGroup], style: DockThemePalette
    ) -> some View {
        Section {
            Group {
                if expanded.wrappedValue {
                    if includesPrimaryGateway, bookmarks.isEmpty || pinned.status != .empty {
                        pinnedRows(pinned, statuses: statuses, style: style)
                    }
                    secondaryGatewayRows(.pinned, style: style)
                    if !bookmarks.isEmpty { sidebarBookmarkRows(bookmarks, style: style) }
                }
            }
            .sessionSidebarRowsUnderStickyHeader()
        } header: {
            DockSectionHeader(
                title: "Pinned",
                count: count,
                isExpanded: expanded,
                style: style, isSidebarHeader: true
            )
            .sessionRailReorder(.pinned, state: navigationState)
            .frame(maxWidth: .infinity)
            .dockPadding(.top, style.sectionSpacing)
            .dockPadding(.bottom, expanded.wrappedValue ? 2 : 0)
            .sessionSidebarStickyBackground()
            .accessibilityAddTraits(.isHeader)
        }
    }

    @ViewBuilder
    private func pinnedRows(
        _ pinned: PinnedSessionPresentation, statuses: [String: SidebarSessionStatus], style: DockThemePalette
    ) -> some View {
        if pinned.sessions.isEmpty {
            if primaryGatewayName == nil || pinned.status != .empty {
                queueEmpty(pinnedStatusText(pinned.status), style: style)
                    .dockPadding(.leading, 12)
                    .dockPadding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            let scope = pinnedOrderScope
            let sessions = pinnedOrder.ordered(pinned.sessions, in: scope)
            ForEach(sessions, id: \.[sidebarSection: "pinned"]) { session in
                pinnedSessionRow(
                    session, statuses: statuses, style: style,
                    drag: PinnedSessionDrag(session: SessionPaneDrag(session: session), scope: scope)
                )
                .modifier(
                    PinnedSessionReorderTarget(enabled: sessions.count > 1) { source, after in
                        guard source.scope == scope, scope == pinnedOrderScope else { return }
                        pinnedOrder.move(
                            source.id, relativeTo: session.scopedID, after: after,
                            sessions: pinnedSessionPresentation.sessions, in: scope)
                    })
            }
        }
    }

    private func pinnedStatusText(_ status: PinnedSessionPresentationStatus) -> String {
        switch status {
        case .loading: "Loading pinned conversations…"
        case .stale(let message), .unavailable(let message), .failed(let message): message
        case .ready, .empty: "No pinned conversations"
        }
    }

    private func pinnedSessionRow(
        _ session: HermesSession, statuses: [String: SidebarSessionStatus], style: DockThemePalette,
        drag: PinnedSessionDrag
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

    /// Section rows remain lazy; only the header is pinned by the rail.
    private func conversationOutline(
        _ conversations: [HermesSession], type: SessionRecentsType, expanded: Binding<Bool>,
        statuses: [String: SidebarSessionStatus], style: DockThemePalette
    ) -> some View {
        let primary = includesPrimaryGateway ? conversations : []
        let additional = readySidebarGateways.map { gateway in
            let scope = profileScope(for: gateway)
            return (
                gatewayID: gateway.id,
                sessions: gateway.sidebarRecents(type, profileID: scope.profileID)
            )
        }
        let count = primary.count + additional.reduce(0) { $0 + $1.sessions.count }
        let limit = navigationState.recentSessionLimits[type] ?? 10
        let canMarkRead =
            (includesPrimaryGateway && hasUnread(conversations, statuses, type: type))
            || additional.contains { $0.sessions.contains(where: \.hasUnreadUpdate) }
        let markRead = {
            if includesPrimaryGateway { markAllSessionsRead(conversations, type: type) }
            for source in additional {
                gatewayWorkspaces.workspace(source.gatewayID)?.markRead(source.sessions.filter(\.hasUnreadUpdate))
            }
        }
        return Section {
            Group {
                if !includesPrimaryGateway, expanded.wrappedValue, count == 0 {
                    queueEmpty(
                        scopedGateways.contains(where: \.isRefreshing)
                            ? "Loading \(type.rowName)…" : "No loaded \(type.rowName)",
                        style: style
                    )
                    .dockPadding(.leading, 12)
                } else if additional.isEmpty || count == 0 {
                    conversationRows(
                        primary, type: type, isExpanded: expanded.wrappedValue, statuses: statuses, style: style)
                } else if expanded.wrappedValue {
                    combinedRows(
                        GatewaySidebarSession.merge(
                            primary: primary, additional: additional, limit: limit),
                        statuses: statuses, style: style)
                }
                if expanded.wrappedValue,
                    count > 10
                        || (includesPrimaryGateway
                            && (showsAllProfiles
                                ? sidebarSnapshot.inputs.hasOlderAllBotSessions
                                : sidebarSnapshot.inputs.hasOlderSessions))
                        || readySidebarGateways.contains(where: {
                            $0.hasOlderSidebarSessions(profileID: profileScope(for: $0).profileID)
                        })
                {
                    conversationExpansionButton(type: type, count: count, primaryCount: primary.count, style: style)
                        .dockPadding(.leading, 12)
                }
            }
            .sessionSidebarRowsUnderStickyHeader()
        } header: {
            DockSectionHeader(
                title: type == .automation ? "Automations" : "Recents",
                count: count,
                isExpanded: expanded,
                style: style, isSidebarHeader: true
            ) {
                HStack(spacing: DockSpacing.tight) {
                    if canMarkRead {
                        DockIconButton(
                            icon: .checks, label: "Mark all as read",
                            size: 24, style: style
                        ) {
                            markRead()
                        }
                    }
                    DockIconButton(
                        icon: .arrowsClockwise,
                        label: sidebarSnapshot.inputs.isLoadingSessions
                            ? "Refreshing \(type.rowName)…" : "Refresh \(type.rowName)",
                        isBusy: (includesPrimaryGateway && sidebarSnapshot.inputs.isLoadingSessions)
                            || scopedGateways.contains(where: \.isRefreshing),
                        size: 24,
                        style: style
                    ) {
                        if includesPrimaryGateway {
                            if showsAllProfiles { model.loadAllBotSessions(force: true) }
                            model.loadSessions(reconcileHistory: true)
                            controlCenter.refreshProjectNavigation()
                        }
                        for gateway in scopedGateways { gateway.refresh() }
                    }
                }
            }
            .sessionRailReorder(type == .automation ? .automations : .recents, state: navigationState)
            .frame(maxWidth: .infinity)
            .dockPadding(.top, style.sectionSpacing)
            .dockPadding(.bottom, expanded.wrappedValue ? 2 : 0)
            .contextMenu {
                Button("Mark all as read", icon: .checks, action: markRead).disabled(!canMarkRead)
            }
            .sessionSidebarStickyBackground()
            .accessibilityAddTraits(.isHeader)
        }
    }

    @ViewBuilder
    private func conversationRows(
        _ conversations: [HermesSession], type: SessionRecentsType, isExpanded: Bool,
        statuses: [String: SidebarSessionStatus], style: DockThemePalette
    ) -> some View {
        if isExpanded {
            if conversations.isEmpty {
                queueEmpty(
                    sidebarSnapshot.inputs.isLoadingSessions
                        ? "Loading \(type.rowName)…"
                        : (type == .automation
                            ? "No automation sessions" : "No saved conversations"),
                    style: style
                )
                .dockPadding(.leading, 20)
            } else {
                let visibleSessions = Array(conversations.prefix(navigationState.recentSessionLimits[type] ?? 10))
                ForEach(visibleSessions, id: \.[sidebarSection: "conversations"]) { session in
                    conversationSessionRow(session, statuses: statuses, style: style)
                }
            }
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
