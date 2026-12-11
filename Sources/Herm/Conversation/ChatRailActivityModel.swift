import Combine
import SwiftUI

/// Reuse the sidebar's filtered, coalesced projection; transcript changes never
/// enter this observer. Only a changed aggregate invalidates the badge view.
@MainActor
final class ChatRailActivityModel: ObservableObject {
    @Published private(set) var activity: ChatRailActivity
    private(set) var projectionCount = 1
    private let sidebar: SessionNavSidebarModel
    private let model: DockModel
    private let seenStore: SidebarSessionSeenStore
    private var cancellable: AnyCancellable?
    private var membership: AnyCancellable?
    private var peerSubscriptions: [ObjectIdentifier: AnyCancellable] = [:]
    private var peers: [SecondaryGatewayWorkspace] = []

    init(
        model: DockModel, control: ControlCenterModel, store: WorkspaceStore,
        seenStore: SidebarSessionSeenStore = .shared, gateways: GatewayWorkspaces = .shared
    ) {
        self.model = model
        self.seenStore = seenStore
        let sidebar = SessionNavSidebarModel.shared(model: model, control: control, store: store)
        self.sidebar = sidebar
        activity = Self.project(sidebar.snapshot, seenStore: seenStore, model: model)
        cancellable = Publishers.MergeMany(
            sidebar.$snapshot.dropFirst().map { _ in () }.eraseToAnyPublisher(),
            seenStore.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            model.$isHermesConnected.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher(),
            model.botMode.railActivityChanges.eraseToAnyPublisher(),
            model.$sessionProfileID.map { _ in () }.eraseToAnyPublisher(),
            model.$sessionStorageID.map { _ in () }.eraseToAnyPublisher(),
            model.$activeBotProfileID.map { _ in () }.eraseToAnyPublisher(),
            model.$status.map { _ in () }.eraseToAnyPublisher(),
            model.$isSending.map { _ in () }.eraseToAnyPublisher(),
            model.kanbanAttributionChanges.eraseToAnyPublisher()
        )
        .receive(on: DispatchQueue.main)
        .debounce(for: .milliseconds(1), scheduler: DispatchQueue.main)
        .sink { [weak self] _ in self?.refresh() }
        membership = gateways.$workspaces.sink { [weak self] peers in
            self?.updatePeers(peers)
        }
    }

    private func refresh() {
        projectionCount += 1
        let local = Self.project(sidebar.snapshot, seenStore: seenStore, model: model)
        let remote = peers.map { peer in
            Self.peerActivity(
                sessions: peer.railActivitySessions, bots: peer.bots.bots, prompts: peer.sidebarPrompts,
                foregroundWorking: (peer.model.status == .working
                    || (peer.model.isSending && peer.model.status == .idle))
                    && peer.model.railForegroundBot == nil,
                connected: peer.model.isHermesConnected)
        }
        let next = ChatRailActivity(merging: [local] + remote)
        if next != activity { activity = next }
    }

    private func updatePeers(_ workspaces: [SecondaryGatewayWorkspace]) {
        peers = workspaces.filter { $0.model !== model }
        let ids = Set(peers.map { ObjectIdentifier($0) })
        for id in peerSubscriptions.keys.filter({ !ids.contains($0) }) { peerSubscriptions[id] = nil }
        for peer in peers {
            let id = ObjectIdentifier(peer)
            guard peerSubscriptions[id] == nil else { continue }
            peerSubscriptions[id] = Publishers.Merge4(
                peer.activityChanges.eraseToAnyPublisher(),
                peer.bots.railActivityChanges.eraseToAnyPublisher(),
                peer.model.$isHermesConnected.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
                peer.model.sidebarPresentationChanges.eraseToAnyPublisher()
            )
            .receive(on: DispatchQueue.main)
            .debounce(for: .milliseconds(1), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
        }
        refresh()
    }

    static func peerActivity(
        sessions: [HermesSession], bots: [BotSummary], prompts: [ProfileScopedID: SidebarSessionStatus] = [:],
        foregroundWorking: Bool, connected: Bool
    ) -> ChatRailActivity {
        let ownership = BotRailSessionOwnership(bots: bots)
        let mainChats = SessionSidebarBotChats(bots)
        var seen = Set<ProfileScopedID>()
        let statuses: [SidebarSessionStatus] = sessions.compactMap { session in
            guard !session.isHidden, !session.isKanbanWorkerSession, mainChats.includes(session),
                ownership.owner(session) == nil, seen.insert(session.scopedID).inserted
            else { return nil }
            if let prompt = prompts[session.scopedID] { return prompt }
            if session.isWorking { return .working }
            if session.hasUnreadUpdate && !session.isAutomationSession { return .unreadComplete }
            return SidebarSessionStatus.none
        }
        return ChatRailActivity(statuses: statuses, foregroundWorking: foregroundWorking, isConnected: connected)
    }

    static func foregroundSessionID(
        profileID: String?, activeProfileID: String?, foregroundBot: String?, activeSessionID: String?
    ) -> String? {
        foregroundBot == nil && profileID == activeProfileID ? activeSessionID : nil
    }

    private static func project(
        _ snapshot: SessionNavSidebarSnapshot,
        seenStore: SidebarSessionSeenStore, model: DockModel
    ) -> ChatRailActivity {
        let ownership = BotRailSessionOwnership(bots: model.botMode.bots)
        let mainChats = SessionSidebarBotChats(model.botMode.bots)
        var seen = Set<ProfileScopedID>()
        let scanned: [HermesSession]
        switch snapshot.inputs.allBotSessionsState {
        case .ready(let rows), .stale(let rows, _): scanned = rows
        case .loading, .empty, .unavailable, .failed: scanned = []
        }
        let sessions =
            (snapshot.conversations + snapshot.inputs.sessions + scanned + snapshot.allProfilePinned).filter {
                !$0.isHidden && !$0.isKanbanWorkerSession
                    && mainChats.includes($0, fallbackProfileID: snapshot.inputs.profileScopeID)
                    && ownership.owner($0, fallbackProfileID: snapshot.inputs.profileScopeID) == nil
                    && seen.insert(
                        ProfileScopedID(profileID: $0.profileID ?? snapshot.inputs.profileScopeID, resourceID: $0.id)
                    ).inserted
            }
        let activeProfile = model.sessionProfileID ?? snapshot.inputs.profileScopeID
        let foregroundBot = model.railForegroundBot
        var profiles = Dictionary(
            grouping: snapshot.conversations + snapshot.inputs.sessions + scanned
                + snapshot.allProfilePinned, by: \.id
        ).mapValues {
            Set($0.map { $0.profileID ?? snapshot.inputs.profileScopeID ?? "default" })
        }
        for bot in model.botMode.bots {
            if let chat = bot.chat { profiles[chat.sessionID, default: []].insert(chat.profileID) }
            if let recent = bot.recentSession { profiles[recent.sessionID, default: []].insert(recent.profileID) }
            if let worker = bot.worker { profiles[worker.sessionID, default: []].insert(bot.id) }
        }
        let statuses = sessions.map { session in
            let profile = session.profileID ?? snapshot.inputs.profileScopeID
            let key = ProfileScopedID(profileID: profile, resourceID: session.id)
            if let prompt = snapshot.inputs.pendingPrompts[key] { return prompt }
            let foregroundID = foregroundSessionID(
                profileID: profile, activeProfileID: activeProfile, foregroundBot: foregroundBot,
                activeSessionID: snapshot.inputs.activeSessionID)
            let summary = snapshot.inputs.activeSessions.first {
                $0.id == session.id && ($0.profileID ?? activeProfile) == profile
            }
            let status = SidebarSessionStatusResolver.resolve(
                session: session, summary: summary,
                activeSessionID: foregroundID,
                activeStatus: foregroundID == nil ? nil : snapshot.inputs.activeStatus,
                attention: profiles[session.id]?.count == 1
                    && !snapshot.inputs.pendingPrompts.keys.contains(where: { $0.resourceID == session.id })
                    ? snapshot.attentionDots[session.id] : nil,
                seenAt: seenStore.seenAtByKey[SidebarSessionSeenStore.key(profileID: profile, sessionID: session.id)],
                isProfileBaselined: seenStore.baselinedProfiles.contains(profile ?? ""))
            return status == .unreadComplete && session.isAutomationSession ? .none : status
        }
        return ChatRailActivity(
            statuses: statuses,
            foregroundWorking: (model.status == .working || (model.isSending && model.status == .idle))
                && foregroundBot == nil,
            isConnected: model.isHermesConnected)
    }
}

extension DockModel {
    var railForegroundBot: String? {
        if let bot = workspaceChatBot(in: botMode.botsByID), !bot.isHidden { return bot.id }
        let ownership = BotRailSessionOwnership(bots: botMode.bots)
        return ownership.foregroundOwner(
            ids: Array(currentSessionIDs), profileID: sessionProfileID, signals: botMode.railActivitySignals.sessions)
    }
}

struct ChatRailButton: View {
    @StateObject private var source: ChatRailActivityModel
    let isSelected: Bool
    let style: DockThemePalette
    let action: () -> Void

    init(
        model: DockModel, control: ControlCenterModel, store: WorkspaceStore,
        isSelected: Bool, style: DockThemePalette, action: @escaping () -> Void
    ) {
        _source = StateObject(wrappedValue: ChatRailActivityModel(model: model, control: control, store: store))
        self.isSelected = isSelected
        self.style = style
        self.action = action
    }

    private var chatActivity: ChatRailActivity { source.activity }

    var body: some View {
        DockRailButton(title: "Chats", icon: .chatsCircle, isSelected: isSelected, style: style, action: action)
            .modifier(
                RailStatusBadge(
                    title: "Chats", summary: chatActivity.summary,
                    state: chatActivity.isWorking ? .running : nil, unreadCount: chatActivity.unreadCount, style: style)
            )
    }
}

/// Keeps the badge out of the navigation button's layout and hit target.
struct RailStatusBadge: ViewModifier {
    let title: String
    let summary: String
    let state: DockActivityState?
    let unreadCount: Int
    let style: DockThemePalette

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topTrailing) {
                if state != nil || unreadCount > 0 { badge }
            }
            .help(summary.isEmpty ? title : "\(title), \(summary)")
            .accessibilityValue(summary)
    }

    private var badge: some View {
        HStack(spacing: 2) {
            if let state {
                DockActivityIndicator(state: state, role: .compact)
                    .dockPadding(.horizontal, 3)
                    .frame(minWidth: 14, minHeight: 14)
                    .background(Capsule().fill(style.sidebarBackground))
                    .overlay(Capsule().strokeBorder(style.secondaryText.opacity(0.3), lineWidth: 0.5))
            }
            if unreadCount > 0 { UnreadCountPill(label: unreadCount > 99 ? "99+" : "\(unreadCount)") }
        }
        .fixedSize(horizontal: true, vertical: false)
        .dockPadding(1)
        .offset(x: 0, y: -6)  // sits above the icon; the rail reserves this room
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
