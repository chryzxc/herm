import Foundation

struct OfficeSessionActivity {
    private let aliases: [ProfileScopedID: String]
    private(set) var steps: [ProfileScopedID: [LatestActivityItem]] = [:]

    init(_ activity: [LatestActivityItem], sessions: [SessionSummary]) {
        aliases = Dictionary(
            sessions.compactMap { session -> (ProfileScopedID, String)? in
                guard let profile = session.profileID, let storedID = session.storedSessionID else { return nil }
                return (ProfileScopedID(profileID: profile, resourceID: session.id), storedID)
            }, uniquingKeysWith: { first, _ in first })
        for item in activity {
            let key = ProfileScopedID(profileID: item.profileID, resourceID: item.sessionID)
            guard key.profileID != nil else { continue }
            steps[canonical(key), default: []].append(item)
        }
    }

    func canonical(_ key: ProfileScopedID) -> ProfileScopedID {
        ProfileScopedID(profileID: key.profileID, resourceID: aliases[key] ?? key.resourceID)
    }
}

struct OfficeDeskWorkGroups {
    var attention: [OfficePreviewAgentPresentation] = []
    var working: [OfficePreviewAgentPresentation] = []
    var board: [OfficePreviewAgentPresentation] = []
    var isEmpty: Bool { attention.isEmpty && working.isEmpty && board.isEmpty }

    init(agents: [OfficePreviewAgentPresentation], kanbanCurrent: Bool) {
        for agent in agents {
            switch OfficeAgentStatus(agent: agent, isDataCurrent: kanbanCurrent) {
            case .blocked: attention.append(agent)
            case .working: working.append(agent)
            case .reviewing, .queued: board.append(agent)
            case .idle, .stale: break
            }
        }
    }
}

struct OfficeDeskEvent: Identifiable, Equatable {
    enum Kind: String, CaseIterable {
        case step, handoff, kanban

        var filterTitle: String {
            switch self {
            case .step: "Session steps"
            case .handoff: "Handoffs"
            case .kanban: "Kanban changes"
            }
        }
    }

    let kind: Kind
    let sourceID: String
    let title: String
    let context: String
    let timestamp: Date
    /// The bot the event belongs to, when Hermes reported one; replay flies the camera there.
    var agentID: String? = nil
    var id: String { "\(kind.rawValue):\(sourceID)" }

    static func recent(
        activity: [LatestActivityItem], handoffs: [BotActivityRecord],
        tasks: [KanbanTaskSummary], originTitles: [String: String]
    ) -> [Self] {
        let steps = activity.map {
            Self(
                kind: .step, sourceID: $0.id, title: $0.activityName, context: $0.sessionTitle, timestamp: $0.timestamp,
                agentID: $0.profileID)
        }
        let transfers = handoffs.filter { !$0.isKanbanReference && $0.peerBotReceipt == nil }.map { record in
            let origin = originTitles[record.originSessionID].map { "\($0) → " } ?? ""
            return Self(
                kind: .handoff, sourceID: record.id, title: record.summary,
                context: "\(origin)\(record.botName) · \(record.state.label)", timestamp: record.updatedAt,
                agentID: record.botID)
        }
        let board = tasks.compactMap { task -> Self? in
            let labels = [task.latestEventNote, task.latestEventKind?.replacingOccurrences(of: "_", with: " ")]
            guard let timestamp = task.latestEventAt,
                let event = labels.compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) })
                    .first(where: { !$0.isEmpty })
            else { return nil }
            return Self(
                kind: .kanban, sourceID: "\(task.boardSlug ?? "")/\(task.id)", title: event,
                context: task.title, timestamp: timestamp, agentID: task.assignee)
        }
        var seen = Set<String>()
        var counts: [Kind: Int] = [:]
        return (steps + transfers + board).sorted {
            $0.timestamp == $1.timestamp ? $0.id < $1.id : $0.timestamp > $1.timestamp
        }.filter {
            guard counts[$0.kind, default: 0] < 12, seen.insert($0.id).inserted else { return false }
            counts[$0.kind, default: 0] += 1
            return true
        }
    }
}

/// One Kanban command the host already checked against Hermes capabilities for a task.
/// The Office renders it; the host owns confirmation and the CLI call.
struct OfficeTaskCommand: Identifiable {
    let title: String
    let icon: Ph
    var isDestructive = false
    var isDisabled = false
    let run: () -> Void
    var id: String { title }
}

/// Work the Office can start without leaving the page. A nil member is unavailable
/// through the connected Hermes, so its control is hidden rather than disabled.
struct OfficeWorkActions {
    /// Commands for a Kanban task, keyed by its Hermes task ID.
    var taskCommands: (String) -> [OfficeTaskCommand] = { _ in [] }
    var newTask: (() -> Void)?
    var openBotChat: ((BotSummary) -> Void)?
    /// Starts a new session for the bot with the message; completes with a safe error or nil.
    var sendToBot: ((String, BotSummary, @escaping (String?) -> Void) -> Void)?
}

/// A short, presentation-only gesture a bot plays when Hermes reports a status change
/// or when it arrives next to a colleague. It never implies work Hermes did not report.
enum OfficeBotReaction: Equatable {
    case celebrate, alert, nod, wave

    var duration: Double {
        switch self {
        case .celebrate: 1.8
        case .alert: 2.2
        case .nod: 0.9
        case .wave: 1.6
        }
    }

    /// Losing or regaining current data is not a bot event, so stale never reacts.
    static func forTransition(from old: OfficeAgentStatus?, to new: OfficeAgentStatus) -> OfficeBotReaction? {
        guard let old, old != new, old != .stale, new != .stale else { return nil }
        switch (old, new) {
        case (_, .blocked): return .alert
        case (.working, .idle), (.working, .reviewing), (.reviewing, .idle): return .celebrate
        case (.idle, .working), (.queued, .working), (.blocked, .working), (.reviewing, .working): return .nod
        default: return nil
        }
    }

    /// Bots whose reported status just turned blocked, for the Office alert.
    static func newlyBlocked(from old: [String: OfficeAgentStatus], to new: [String: OfficeAgentStatus]) -> [String] {
        new.filter { forTransition(from: old[$0.key], to: $0.value) == .alert }.keys.sorted()
    }
}

extension OfficeAgentStatus {
    /// Visor eye height: wide when blocked, relaxed when idle or queued, dim when not current.
    var eyeOpenness: Float {
        switch self {
        case .blocked: 1.15
        case .working: 1
        case .reviewing: 0.9
        case .queued: 0.75
        case .idle: 0.8
        case .stale: 0.35
        }
    }
}
