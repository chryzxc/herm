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
    private var localActivity: ChatRailActivity
    private var peerActivityByOwner: [ObjectIdentifier: ChatRailActivity] = [:]
    private var localProjection: Task<Void, Never>?
    private var peerProjections: [ObjectIdentifier: Task<Void, Never>] = [:]

    private struct Inputs: Sendable {
        let snapshot: SessionNavSidebarSnapshot
        let bots: [BotSummary]
        let seenAt: [String: Date]
        let baselinedProfiles: Set<String>
        let activeProfile: String?
        let foregroundBot: String?
        let foregroundWorking: Bool
        let connected: Bool

        @MainActor init(snapshot: SessionNavSidebarSnapshot, seenStore: SidebarSessionSeenStore, model: DockModel) {
            self.snapshot = snapshot
            bots = model.botMode.bots
            seenAt = seenStore.seenAtByKey
            baselinedProfiles = seenStore.baselinedProfiles
            activeProfile = model.sessionProfileID ?? snapshot.inputs.profileScopeID
            foregroundBot = model.railForegroundBot
            foregroundWorking = model.status == .working || (model.isSending && model.status == .idle)
            connected = model.isHermesConnected
        }

        var scanned: [HermesSession] {
            switch snapshot.inputs.allBotSessionsState {
            case .ready(let rows), .stale(let rows, _): rows
            case .loading, .empty, .unavailable, .failed: []
            }
        }

        var inventoryCount: Int {
            scanned.count + snapshot.inputs.sessions.count + snapshot.conversations.count
                + snapshot.allProfilePinned.count
        }
    }

    init(
        model: DockModel, control: ControlCenterModel, store: WorkspaceStore,
        seenStore: SidebarSessionSeenStore = .shared, gateways: GatewayWorkspaces = .shared
    ) {
        self.model = model
        self.seenStore = seenStore
        let sidebar = SessionNavSidebarModel.shared(model: model, control: control, store: store)
        self.sidebar = sidebar
        let inputs = Inputs(snapshot: sidebar.snapshot, seenStore: seenStore, model: model)
        let initial =
            inputs.inventoryCount < 512
            ? Self.project(inputs)
            : ChatRailActivity(
                statuses: [], foregroundWorking: inputs.foregroundWorking && inputs.foregroundBot == nil,
                isConnected: inputs.connected)
        activity = initial
        localActivity = initial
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
        if inputs.inventoryCount >= 512 { refresh() }
    }

    deinit {
        localProjection?.cancel()
        for task in peerProjections.values { task.cancel() }
    }

    private func refresh() {
        projectionCount += 1
        let inputs = Inputs(snapshot: sidebar.snapshot, seenStore: seenStore, model: model)
        localProjection?.cancel()
        if inputs.inventoryCount < 512 {
            localActivity = Self.project(inputs)
            publishActivity()
        } else {
            localProjection = RailActivityProjection.prepare(
                { Self.project(inputs) },
                apply: { [weak self] activity in
                    guard let self else { return }
                    localActivity = activity
                    publishActivity()
                })
        }
    }

    private func refreshPeer(_ peer: SecondaryGatewayWorkspace) {
        let owner = ObjectIdentifier(peer)
        guard peerSubscriptions[owner] != nil else { return }
        let sessions = peer.railSessionInput
        let bots = peer.bots.bots
        let prompts = peer.sidebarPrompts
        let working =
            (peer.model.status == .working || (peer.model.isSending && peer.model.status == .idle))
            && peer.model.railForegroundBot == nil
        let connected = peer.reachability == .connected
        let project: @Sendable () -> ChatRailActivity = {
            Self.peerActivity(
                sessions: connected ? sessions.rows() : [], bots: bots, prompts: prompts, foregroundWorking: working,
                connected: connected)
        }
        peerProjections[owner]?.cancel()
        if sessions.count < 512 {
            peerActivityByOwner[owner] = project()
            publishActivity()
        } else {
            peerProjections[owner] = RailActivityProjection.prepare(project) { [weak self] activity in
                guard let self else { return }
                peerActivityByOwner[owner] = activity
                publishActivity()
            }
        }
    }

    private func publishActivity() {
        let next = ChatRailActivity(merging: [localActivity] + Array(peerActivityByOwner.values))
        if next != activity { activity = next }
    }

    private func updatePeers(_ workspaces: [SecondaryGatewayWorkspace]) {
        let peers = workspaces.filter { $0.model !== model }
        let ids = Set(peers.map { ObjectIdentifier($0) })
        for id in peerSubscriptions.keys.filter({ !ids.contains($0) }) {
            peerSubscriptions[id] = nil
            peerProjections.removeValue(forKey: id)?.cancel()
            peerActivityByOwner[id] = nil
        }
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
            .sink { [weak self, weak peer] _ in
                guard let self, let peer else { return }
                refreshPeer(peer)
            }
        }
        publishActivity()
    }

    nonisolated static func peerActivity(
        sessions: [HermesSession], bots: [BotSummary], prompts: [ProfileScopedID: SidebarSessionStatus] = [:],
        foregroundWorking: Bool, connected: Bool
    ) -> ChatRailActivity {
        guard connected else { return ChatRailActivity(statuses: [], foregroundWorking: false, isConnected: false) }
        let ownership = BotRailSessionOwnership(bots: bots)
        let mainChats = SessionSidebarBotChats(bots)
        var seen = Set<ProfileScopedID>()
        let statuses: [SidebarSessionStatus] = sessions.compactMap { session in
            guard !session.isHidden, session.appearsInSessionList, mainChats.includes(session),
                ownership.owner(session) == nil, seen.insert(session.scopedID).inserted
            else { return nil }
            if let prompt = prompts[session.scopedID] { return prompt }
            if session.isWorking { return .working }
            if session.hasUnreadUpdate && !session.isAutomationSession { return .unreadComplete }
            return SidebarSessionStatus.none
        }
        return ChatRailActivity(statuses: statuses, foregroundWorking: foregroundWorking, isConnected: connected)
    }

    nonisolated static func foregroundSessionID(
        profileID: String?, activeProfileID: String?, foregroundBot: String?, activeSessionID: String?
    ) -> String? {
        foregroundBot == nil && profileID == activeProfileID ? activeSessionID : nil
    }

    private nonisolated static func project(_ inputs: Inputs) -> ChatRailActivity {
        let snapshot = inputs.snapshot
        let ownership = BotRailSessionOwnership(bots: inputs.bots)
        let mainChats = SessionSidebarBotChats(inputs.bots)
        var seen = Set<ProfileScopedID>()
        let inventory = snapshot.conversations + snapshot.inputs.sessions + inputs.scanned + snapshot.allProfilePinned
        let sessions = inventory.filter {
            !$0.isHidden && $0.appearsInSessionList
                && mainChats.includes($0, fallbackProfileID: snapshot.inputs.profileScopeID)
                && ownership.owner($0, fallbackProfileID: snapshot.inputs.profileScopeID) == nil
                && seen.insert(
                    ProfileScopedID(profileID: $0.profileID ?? snapshot.inputs.profileScopeID, resourceID: $0.id)
                ).inserted
        }
        let activeProfile = inputs.activeProfile
        let foregroundBot = inputs.foregroundBot
        var profiles: [String: Set<String>] = [:]
        for session in inventory {
            profiles[session.id, default: []].insert(session.profileID ?? snapshot.inputs.profileScopeID ?? "default")
        }
        for bot in inputs.bots {
            if let chat = bot.chat { profiles[chat.sessionID, default: []].insert(chat.profileID) }
            if let recent = bot.recentSession { profiles[recent.sessionID, default: []].insert(recent.profileID) }
            if let worker = bot.worker { profiles[worker.sessionID, default: []].insert(bot.id) }
        }
        let summaries = Dictionary(
            snapshot.inputs.activeSessions.map {
                (ProfileScopedID(profileID: $0.profileID ?? activeProfile, resourceID: $0.id), $0)
            }, uniquingKeysWith: { first, _ in first })
        let promptedIDs = Set(snapshot.inputs.pendingPrompts.keys.map(\.resourceID))
        let statuses = sessions.map { session in
            let profile = session.profileID ?? snapshot.inputs.profileScopeID
            let key = ProfileScopedID(profileID: profile ?? "default", resourceID: session.id)
            if let prompt = snapshot.inputs.pendingPrompts[key] { return prompt }
            let foregroundID = foregroundSessionID(
                profileID: profile, activeProfileID: activeProfile, foregroundBot: foregroundBot,
                activeSessionID: snapshot.inputs.activeSessionID)
            let summary = summaries[.init(profileID: profile, resourceID: session.id)]
            let status = SidebarSessionStatusResolver.resolve(
                session: session, summary: summary,
                activeSessionID: foregroundID,
                activeStatus: foregroundID == nil ? nil : snapshot.inputs.activeStatus,
                attention: profiles[session.id]?.count == 1
                    && !promptedIDs.contains(session.id)
                    ? snapshot.attentionDots[session.id] : nil,
                seenAt: inputs.seenAt[SidebarSessionSeenStore.key(profileID: profile, sessionID: session.id)],
                isProfileBaselined: inputs.baselinedProfiles.contains(profile ?? ""))
            return status == .unreadComplete && session.isAutomationSession ? .none : status
        }
        return ChatRailActivity(
            statuses: statuses,
            foregroundWorking: inputs.foregroundWorking && foregroundBot == nil,
            isConnected: inputs.connected)
    }
}

@MainActor
enum RailActivityProjection {
    static func prepare<Value: Sendable>(
        _ project: @escaping @Sendable () -> Value, apply: @escaping @MainActor (Value) -> Void
    ) -> Task<Void, Never> {
        Task {
            let worker = Task.detached(priority: .userInitiated, operation: project)
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            if !Task.isCancelled { apply(result) }
        }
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
