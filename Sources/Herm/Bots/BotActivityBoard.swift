import Combine
import SwiftUI

/// What a Bot is doing right now, ranked so the strongest signal wins:
/// waiting on you beats working, working beats an unseen result.
enum BotActivityStatus: Int, Comparable, Sendable {
    case idle, finished, working, blocked

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// A live session or dispatch the notch can attribute to a Bot. The shared
/// activity board still supplies status when no session details are known.
struct BotLiveWork: Identifiable, Equatable, Sendable {
    let profileID: String
    var sessionID: String? = nil
    let status: BotActivityStatus
    var title: String? = nil
    var detail: String? = nil
    var dispatchID: String? = nil
    var originSessionID: String? = nil
    var id: String { sessionID.map { "session:\($0)" } ?? dispatchID ?? "bot:\(profileID)" }
}

/// A session's state in the gateway's live list (`session.active_list`).
enum BotLiveSessionStatus: Equatable, Sendable {
    case working, waiting, idle

    init(wire: String?) {
        switch wire {
        case "waiting": self = .waiting
        case "idle", nil: self = .idle
        default: self = .working
        }
    }
}

/// The only session fields the board reads. Previews, titles and timestamps
/// change on every streamed event; leaving them out means streaming never
/// re-resolves the board.
struct BotSessionSignal: Equatable, Sendable {
    let id: String
    let profileID: String?
    let isWorking: Bool
    let hasUnreadUpdate: Bool
    let isCanonical: Bool
    let isWorker: Bool
    let isHidden: Bool

    init(
        id: String, profileID: String?, isWorking: Bool = false, hasUnreadUpdate: Bool = false,
        isCanonical: Bool = false, isWorker: Bool = false, isHidden: Bool = false
    ) {
        self.id = id
        self.profileID = profileID
        self.isWorking = isWorking
        self.hasUnreadUpdate = hasUnreadUpdate
        self.isCanonical = isCanonical
        self.isWorker = isWorker
        self.isHidden = isHidden
    }

    init(_ session: HermesSession) {
        self.init(
            id: session.id, profileID: session.profileID, isWorking: session.isWorking,
            hasUnreadUpdate: session.hasUnreadUpdate,
            isCanonical: session.hasBotChatRoot || session.title == BotService.canonicalBotChatTitle,
            isWorker: session.isKanbanWorkerSession, isHidden: session.isHidden)
    }
}

/// Event-driven signals Herm already tracks per session. They change the
/// moment a turn starts, finishes or asks for approval, so the board does not
/// wait for the next roster poll.
struct BotActivitySignals: Equatable, Sendable {
    /// One signal per session, freshest first: the open Bot's rows win over
    /// the all-Bot scan's.
    var sessions: [BotSessionSignal] = []
    /// Durable session ID → owning profile, for sessions waiting on the user.
    var attention: [String: String?] = [:]
    /// The profile that owns rows Hermes returned without a profile ID.
    var scopeProfileID: String?
}

/// The one answer to "which Bots are working, blocked or done". The Bot
/// picker, the notch and every other Bot surface read this instead of
/// re-deriving it from roster flags.
struct BotActivityBoard: Equatable, Sendable {
    private(set) var statuses: [String: BotActivityStatus] = [:]
    /// Visible Bots in roster order, so every surface lists them the same way.
    private(set) var order: [String] = []

    func status(of id: String) -> BotActivityStatus { statuses[id] ?? .idle }
    func ids(_ status: BotActivityStatus) -> [String] { order.filter { statuses[$0] == status } }
    var working: [String] { ids(.working) }
    var blocked: [String] { ids(.blocked) }
    var finished: [String] { ids(.finished) }

    /// Resolves every visible Bot from the polled roster, the gateway's live
    /// session list, and the session events Herm has seen since.
    static func resolve(
        roster: [BotSummary], live: [String: BotLiveSessionStatus], signals: BotActivitySignals
    ) -> BotActivityBoard {
        var projection = Projection()
        projection.setRoster(roster, live: live)
        projection.replace(signals)
        return projection.board
    }

    /// Roster and wholesale inventory changes rebuild this index. A live
    /// session update replaces only that session's contribution to its owners.
    struct Projection {
        private(set) var sessions: [String: BotSessionSignal] = [:]
        private(set) var attention: [String: String?] = [:]
        private(set) var scope: String?
        private(set) var live: [String: BotLiveSessionStatus] = [:]
        private var rosterOwners: [String: String] = [:]
        private var visibleBots = Set<String>()
        private var workingBots = Set<String>()
        private var contributions: [String: [String: BotActivityStatus]] = [:]
        private var botSessions: [String: [String: BotActivityStatus]] = [:]
        private(set) var board = BotActivityBoard()

        mutating func setRoster(_ roster: [BotSummary], live: [String: BotLiveSessionStatus]) {
            self.live = live
            let visible = roster.filter { !$0.isHidden }
            board.order = visible.map(\.id)
            visibleBots = Set(board.order)
            workingBots = Set(visible.filter { $0.isSessionWorking || $0.isMainChatWorking }.map(\.id))
            rosterOwners = [:]
            for bot in visible {
                for id in [bot.chat?.sessionID, bot.recentSession?.sessionID, bot.worker?.sessionID].compactMap({ $0 })
                {
                    rosterOwners[id] = bot.id
                }
            }
            rebuild()
        }

        mutating func replace(_ signals: BotActivitySignals) {
            let next = Dictionary(signals.sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            guard next != sessions || signals.attention != attention || signals.scopeProfileID != scope else { return }
            sessions = next
            attention = signals.attention
            scope = signals.scopeProfileID
            rebuild()
        }

        mutating func update(_ signal: BotSessionSignal) {
            guard sessions[signal.id] != signal else { return }
            sessions[signal.id] = signal
            let previous = contributions.removeValue(forKey: signal.id) ?? [:]
            for bot in previous.keys {
                botSessions[bot]?[signal.id] = nil
                if botSessions[bot]?.isEmpty == true { botSessions[bot] = nil }
            }
            let next = addContribution(for: signal.id)
            for bot in Set(previous.keys).union(next.keys) { resolve(bot) }
        }

        private mutating func rebuild() {
            contributions = [:]
            botSessions = [:]
            board.statuses = [:]
            for session in Set(sessions.keys).union(live.keys).union(attention.keys) { addContribution(for: session) }
            for bot in board.order { resolve(bot) }
        }

        @discardableResult
        private mutating func addContribution(for id: String) -> [String: BotActivityStatus] {
            let signal = sessions[id]
            let owner = rosterOwners[id] ?? signal.flatMap { $0.profileID ?? scope }
            var statuses: [String: BotActivityStatus] = [:]
            if let owner, visibleBots.contains(owner) {
                if live[id] == .waiting {
                    statuses[owner] = .blocked
                } else if live[id] == .working || signal?.isWorking == true {
                    statuses[owner] = .working
                } else if signal?.hasUnreadUpdate == true {
                    statuses[owner] = .finished
                }
            }
            if let target = attention[id], let bot = target ?? owner ?? scope, visibleBots.contains(bot) {
                statuses[bot] = .blocked
            }
            if !statuses.isEmpty {
                contributions[id] = statuses
                for (bot, status) in statuses { botSessions[bot, default: [:]][id] = status }
            }
            return statuses
        }

        private mutating func resolve(_ bot: String) {
            let rosterStatus: BotActivityStatus = workingBots.contains(bot) ? .working : .idle
            let status = max(rosterStatus, botSessions[bot]?.values.max() ?? .idle)
            board.statuses[bot] = status == .idle ? nil : status
        }
    }
}

@MainActor @Observable
final class CanonicalBotChatActivity {
    enum State { case running, finished }
    private(set) var revision = 0
    private(set) var generation = 0
    private var chats = Set<ProfileScopedID>()
    private var states: [ProfileScopedID: State] = [:]
    private var changedAt: [ProfileScopedID: Int] = [:]

    func setChats(_ references: [BotChatReference]) {
        let next = Set(references.map { ProfileScopedID(profileID: $0.profileID, resourceID: $0.sessionID) })
        guard next != chats else { return }
        revision += 1
        for key in next.subtracting(chats) { changedAt[key] = revision }
        chats = next
        states = states.filter { next.contains($0.key) }
        changedAt = changedAt.filter { next.contains($0.key) }
    }

    func status(for chat: BotChatReference) -> State? {
        states[ProfileScopedID(profileID: chat.profileID, resourceID: chat.sessionID)]
    }

    func mood(for chat: BotChatReference, prompt: SidebarSessionStatus?) -> BotMood {
        if let state = prompt?.activityState { return state.botMood }
        switch status(for: chat) {
        case .running: return .tool
        case .finished: return .done
        case nil: return .idle
        }
    }

    func record(sessionID: String, profileID: String?, state: State?) {
        let matches = chats.filter { $0.resourceID == sessionID && (profileID == nil || $0.profileID == profileID) }
        guard matches.count == 1, let key = matches.first else { return }
        revision += 1
        changedAt[key] = revision
        states[key] = state
    }

    func applyPoll(_ statuses: [String: BotLiveSessionStatus], succeeded: Bool, startedAt: Int) {
        for key in chats where (changedAt[key] ?? 0) <= startedAt {
            guard succeeded else {
                states[key] = nil
                continue
            }
            guard chats.filter({ $0.resourceID == key.resourceID }).count == 1 else {
                states[key] = nil
                continue
            }
            if let status = statuses[key.resourceID], status != .idle {
                states[key] = .running
            } else if states[key] == .running {
                states[key] = nil
            }
        }
    }

    func reset() {
        revision += 1
        generation += 1
        chats = []
        states = [:]
        changedAt = [:]
    }
}

/// Bot status changes are independent of roster and workspace layout changes.
@MainActor @Observable
final class BotActivityPresentation {
    private(set) var board = BotActivityBoard()
    var banner: [BotActivityEvent] = []
    @ObservationIgnored private let updates = PassthroughSubject<BotActivityBoard, Never>()

    var changes: AnyPublisher<BotActivityBoard, Never> { updates.prepend(board).eraseToAnyPublisher() }

    func update(_ next: BotActivityBoard) {
        guard next != board else { return }
        board = next
        updates.send(next)
    }
}

extension EnvironmentValues {
    /// Workspaces pass a stable source so only views reading the board update.
    @Entry var botActivityPresentation: BotActivityPresentation?
    /// The notch already maintains its own snapshot for window transition state.
    @Entry var botActivity: BotActivityBoard?
}

extension BotActivityBoard {
    /// Working or waiting on you: the Bot is in a turn right now.
    func isBusy(_ id: String) -> Bool { status(of: id) >= .working }

    /// The face a Bot wears for its status when no caller overrides it.
    func mood(for id: String) -> BotMood {
        switch status(of: id) {
        case .working: .tool
        case .blocked: .approval
        case .finished, .idle: .idle
        }
    }
}
