import Combine
import SwiftUI

struct BotRailActivity: Equatable {
    var working = false
    var needsAttention = false
    var unreadCount = 0

    var state: DockActivityState? { needsAttention ? .approval : working ? .running : nil }

    var summary: String {
        [
            needsAttention ? "Bots need your attention" : nil,
            working ? "Bots working" : nil,
            unreadCount > 0 ? "\(unreadCount) unread" : nil,
        ].compactMap { $0 }.joined(separator: ", ")
    }

    init() {}

    init(
        board: BotActivityBoard, sessions: [HermesSession] = [], bots: [BotSummary] = [],
        hasWorkingRooms: Bool, hasBlockedRooms: Bool, unreadRooms: Int, connected: Bool
    ) {
        needsAttention = connected && hasBlockedRooms
        working = connected && hasWorkingRooms
        var unreadBots = Set<String>()
        for (bot, status) in board.statuses {
            switch status {
            case .working: working = working || connected
            case .blocked: needsAttention = needsAttention || connected
            case .finished: unreadBots.insert(bot)
            case .idle: break
            }
        }
        if !sessions.isEmpty {
            let visible = Set(bots.lazy.filter { !$0.isHidden }.map(\.id))
            let defaultBot = bots.first(where: { $0.isDefault && !$0.isHidden })?.id
            for session in sessions where session.isWorking || session.hasUnreadUpdate {
                guard let bot = session.profileID ?? defaultBot, visible.contains(bot) else { continue }
                if connected && session.isWorking && board.status(of: bot) != .blocked { working = true }
                if session.hasUnreadUpdate { unreadBots.insert(bot) }
            }
        }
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

    init(model: DockModel, gateways: GatewayWorkspaces = .shared) {
        membership = gateways.$workspaces.sink { [weak self, weak model] peers in
            guard let self, let model else { return }
            let owners = Set([ObjectIdentifier(model)] + peers.map { ObjectIdentifier($0.model) })
            for id in subscriptions.keys.filter({ !owners.contains($0) }) {
                subscriptions[id] = nil
                activityByModel[id] = nil
            }
            observe(model, peer: nil)
            for peer in peers { observe(peer.model, peer: peer) }
            publish()
        }
    }

    private func observe(_ model: DockModel, peer: SecondaryGatewayWorkspace?) {
        let id = ObjectIdentifier(model)
        guard subscriptions[id] == nil else { return }
        let bots = model.botMode
        let groups = bots.groupChats
        var changes = [
            bots.activityPresentation.changes.map { _ in () }.eraseToAnyPublisher(),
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
                let next = BotRailActivity(
                    board: bots.activity, sessions: peer?.activitySessions ?? [], bots: bots.bots,
                    hasWorkingRooms: !groups.workingRooms.isEmpty || !groups.sendingRooms.isEmpty,
                    hasBlockedRooms: !groups.blockedRooms.isEmpty,
                    unreadRooms: groups.rooms.count(where: groups.isUnread), connected: model.isHermesConnected)
                if activityByModel[id] != next {
                    activityByModel[id] = next
                    publish()
                }
            }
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
                title: "Bots", summary: source.activity.summary, state: source.activity.state,
                unreadCount: source.activity.unreadCount, style: style))
    }
}
