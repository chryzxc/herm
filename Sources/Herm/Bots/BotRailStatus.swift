import Combine
import SwiftUI

struct BotRailActivity: Equatable, Sendable {
    var working = false
    var needsAttention = false
    var unreadCount = 0

    var state: DockActivityState? { needsAttention ? .approval : working ? .running : nil }

    var summary: String {
        [
            needsAttention ? "Agents need your attention" : nil,
            working ? "Agents working" : nil,
            unreadCount > 0 ? "\(unreadCount) unread" : nil,
        ].compactMap { $0 }.joined(separator: ", ")
    }

    init() {}

    init(
        signals: BotActivitySignals = BotActivitySignals(), live: [String: BotLiveSessionStatus] = [:],
        sessions: [HermesSession] = [], liveKeys: Set<ProfileScopedID> = [], bots: [BotSummary] = [],
        foregroundBot: String? = nil,
        hasWorkingRooms: Bool, hasBlockedRooms: Bool, unreadRooms: Int, connected: Bool
    ) {
        needsAttention = connected && hasBlockedRooms
        working = connected && hasWorkingRooms
        var unreadBots = Set<String>()
        let ownership = BotRailSessionOwnership(bots: bots)
        let peerKeys = Set(sessions.map(\.scopedID))
        let rows =
            signals.sessions.filter {
                let key = ProfileScopedID(profileID: $0.profileID ?? signals.scopeProfileID, resourceID: $0.id)
                return !peerKeys.contains(key)
            } + sessions.map(BotSessionSignal.init)
        var profiles = Dictionary(grouping: rows, by: \.id).mapValues {
            Set($0.map { $0.profileID ?? signals.scopeProfileID ?? "default" })
        }
        for bot in bots where !bot.isHidden {
            if let chat = bot.chat { profiles[chat.sessionID, default: []].insert(chat.profileID) }
            if let recent = bot.recentSession { profiles[recent.sessionID, default: []].insert(recent.profileID) }
            if let worker = bot.worker { profiles[worker.sessionID, default: []].insert(bot.id) }
        }
        for row in rows where !row.isHidden {
            guard
                let bot = ownership.owner(
                    id: row.id, profileID: row.profileID ?? signals.scopeProfileID,
                    canonical: row.isCanonical, worker: row.isWorker)
            else { continue }
            let key = ProfileScopedID(profileID: row.profileID ?? signals.scopeProfileID, resourceID: row.id)
            let status = profiles[row.id]?.count == 1 && !liveKeys.contains(key) ? live[row.id] : nil
            let attentionMatches =
                signals.attention[row.id].map { target in
                    target.map { $0 == key.profileID } ?? (profiles[row.id]?.count == 1)
                } ?? false
            if connected && (status == .waiting || attentionMatches) {
                needsAttention = true
            } else if connected && (status == .working || row.isWorking) {
                working = true
            }
            if row.hasUnreadUpdate { unreadBots.insert(bot) }
        }
        let knownIDs = Set(rows.map(\.id))
        if connected {
            for (id, target) in signals.attention {
                if let target, ownership.owner(id: id, profileID: target) != nil {
                    needsAttention = true
                }
            }
        }
        for (id, status) in live where !knownIDs.contains(id) {
            guard profiles[id]?.count == 1, ownership.owner(id: id, profileID: nil) != nil else { continue }
            if connected && status == .waiting { needsAttention = true }
            if connected && status == .working { working = true }
        }
        for bot in bots where !bot.isHidden {
            if connected && bot.isMainChatWorking,
                bot.chat.map({
                    (profiles[$0.sessionID]?.count ?? 0) <= 1
                        && !liveKeys.contains(ProfileScopedID(profileID: $0.profileID, resourceID: $0.sessionID))
                }) != false
            {
                working = true
            }
            if connected, let worker = bot.worker,
                live[worker.sessionID] == nil || (profiles[worker.sessionID]?.count ?? 0) > 1, worker.isLive,
                !liveKeys.contains(ProfileScopedID(profileID: bot.id, resourceID: worker.sessionID))
            {
                working = true
            }
        }
        if connected && foregroundBot != nil { working = true }
        unreadCount = unreadBots.count + unreadRooms
    }

    mutating func merge(_ other: Self) {
        working = working || other.working
        needsAttention = needsAttention || other.needsAttention
        unreadCount += other.unreadCount
    }
}

/// Maintains one small aggregate per gateway from already-loaded Bot, room, and
/// session projections. No polling, transcript observations, or whole-model subscribers.
@MainActor
private final class BotRailActivitySource: ObservableObject {
    @Published private(set) var activity = BotRailActivity()
    private var membership: AnyCancellable?
    private var subscriptions: [ObjectIdentifier: AnyCancellable] = [:]
    private var activityByModel: [ObjectIdentifier: BotRailActivity] = [:]
    private var projections: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(model: DockModel, gateways: GatewayWorkspaces = .shared) {
        membership = gateways.$workspaces.sink { [weak self, weak model] peers in
            guard let self, let model else { return }
            let owners = Set([ObjectIdentifier(model)] + peers.map { ObjectIdentifier($0.model) })
            for id in subscriptions.keys.filter({ !owners.contains($0) }) {
                subscriptions[id] = nil
                activityByModel[id] = nil
                projections.removeValue(forKey: id)?.cancel()
            }
            observe(model, peer: peers.first { $0.model === model })
            for peer in peers { observe(peer.model, peer: peer) }
            publish()
        }
    }

    deinit {
        for task in projections.values { task.cancel() }
    }

    private func observe(_ model: DockModel, peer: SecondaryGatewayWorkspace?) {
        let id = ObjectIdentifier(model)
        guard subscriptions[id] == nil else { return }
        let bots = model.botMode
        let groups = bots.groupChats
        var changes = [
            bots.railActivityChanges.eraseToAnyPublisher(),
            model.sidebarPresentationChanges.eraseToAnyPublisher(),
            model.$isHermesConnected.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            groups.$workingRooms.map(\.isEmpty).removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            groups.$sendingRooms.map(\.isEmpty).removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            groups.$blockedRooms.map(\.isEmpty).removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            groups.$rooms.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            groups.$seenSeq.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
        ]
        if let peer { changes.append(peer.activityChanges.eraseToAnyPublisher()) }
        subscriptions[id] = Publishers.MergeMany(changes)
            .debounce(for: .milliseconds(25), scheduler: RunLoop.main)
            .sink { [weak self, weak model, weak peer] in
                guard let self, let model else { return }
                let bots = model.botMode
                let groups = bots.groupChats
                let signals = bots.railActivitySignals
                let live = bots.railLiveSessions
                let sessions = peer?.railSessionInput
                let liveKeys = peer?.railLiveSessionKeys ?? []
                let roster = bots.bots
                let foregroundBot = (model.isSending || model.status == .working) ? model.railForegroundBot : nil
                let workingRooms = !groups.workingRooms.isEmpty || !groups.sendingRooms.isEmpty
                let blockedRooms = !groups.blockedRooms.isEmpty
                let unreadRooms = groups.rooms.count(where: groups.isUnread)
                let connected = model.isHermesConnected
                let project: @Sendable () -> BotRailActivity = {
                    BotRailActivity(
                        signals: signals, live: live, sessions: sessions?.rows() ?? [], liveKeys: liveKeys,
                        bots: roster, foregroundBot: foregroundBot, hasWorkingRooms: workingRooms,
                        hasBlockedRooms: blockedRooms, unreadRooms: unreadRooms, connected: connected)
                }
                projections[id]?.cancel()
                if signals.sessions.count + (sessions?.count ?? 0) < 512 {
                    apply(project(), for: id)
                } else {
                    projections[id] = RailActivityProjection.prepare(project) { [weak self] activity in
                        self?.apply(activity, for: id)
                    }
                }
            }
    }

    private func apply(_ activity: BotRailActivity, for id: ObjectIdentifier) {
        guard subscriptions[id] != nil, activityByModel[id] != activity else { return }
        activityByModel[id] = activity
        publish()
    }

    private func publish() {
        let next = activityByModel.values.reduce(into: BotRailActivity()) { $0.merge($1) }
        if activity != next { activity = next }
    }
}

struct BotRailStatus<Content: View>: View {
    @StateObject private var source: BotRailActivitySource
    let style: DockThemePalette
    @ViewBuilder let content: () -> Content

    init(model: DockModel, style: DockThemePalette, @ViewBuilder content: @escaping () -> Content) {
        _source = StateObject(wrappedValue: BotRailActivitySource(model: model))
        self.style = style
        self.content = content
    }

    var body: some View {
        content().modifier(
            RailStatusBadge(
                title: "Agents", summary: source.activity.summary, state: source.activity.state,
                unreadCount: source.activity.unreadCount, style: style))
    }
}
