import Foundation

struct OfficeSessionActivity {
    private var titles: [ProfileScopedID: String] = [:]
    private let aliases: [ProfileScopedID: String]
    private(set) var steps: [ProfileScopedID: [LatestActivityItem]] = [:]

    init(_ activity: [LatestActivityItem], sessions: [SessionSummary]) {
        aliases = Dictionary(
            sessions.compactMap { session -> (ProfileScopedID, String)? in
                guard let profile = session.profileID, let storedID = session.storedSessionID else { return nil }
                return (ProfileScopedID(profileID: profile, resourceID: session.id), storedID)
            }, uniquingKeysWith: { first, _ in first })
        for session in sessions where session.profileID != nil {
            let key = canonical(ProfileScopedID(profileID: session.profileID, resourceID: session.id))
            titles[key] = session.title
        }
        for item in activity {
            let key = ProfileScopedID(profileID: item.profileID, resourceID: item.sessionID)
            guard key.profileID != nil else { continue }
            steps[canonical(key), default: []].append(item)
        }
    }

    func enriched(_ item: BotLiveWork) -> BotLiveWork {
        guard let id = item.sessionID else { return item }
        let key = canonical(ProfileScopedID(profileID: item.profileID, resourceID: id))
        var work = item
        work.sessionID = key.resourceID
        if work.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            work.title = titles[key] ?? steps[key]?.first?.sessionTitle
        }
        if work.detail == nil && work.status == .working { work.detail = steps[key]?.first?.activityName }
        return work
    }

    func canonical(_ key: ProfileScopedID) -> ProfileScopedID {
        ProfileScopedID(profileID: key.profileID, resourceID: aliases[key] ?? key.resourceID)
    }
}

/// Only these values affect the wall's generated text meshes and lane hit targets.
struct OfficeBoardCount: Equatable {
    let lane: OfficePreviewLane
    let count: Int

    init(_ row: OfficePreviewBoardLane) {
        lane = row.lane
        count = row.tasks.count
    }
}

struct OfficeDeskWorkGroups {
    var attention: [OfficePreviewAgentPresentation] = []
    var working: [OfficePreviewAgentPresentation] = []
    var board: [OfficePreviewAgentPresentation] = []
    var active: [OfficePreviewAgentPresentation] { attention + working }

    func adjacent(to id: String?, forward: Bool) -> OfficePreviewAgentPresentation? {
        let rows = active
        guard let index = rows.firstIndex(where: { $0.id == id }) else {
            return forward ? rows.first : rows.last
        }
        return rows[(index + (forward ? 1 : rows.count - 1)) % rows.count]
    }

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

/// A short, presentation-only gesture a bot plays when Hermes reports a status change. It never implies work Hermes did not report.
enum OfficeBotReaction: Equatable {
    case celebrate, alert, nod

    var duration: Double {
        switch self {
        case .celebrate: 1.8
        case .alert: 2.2
        case .nod: 0.9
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

@MainActor
extension OfficeSessionActivity {
    static func belongsToMain(
        profile: String?, session: String, botIDs: Set<String>, botSessions: Set<String>
    ) -> Bool {
        // Session IDs can repeat across profiles. Only infer ownership from the ID for legacy rows.
        if let profile { return !botIDs.contains(profile) }
        return !botSessions.contains(session)
    }

    static func mainSessions(
        model: DockModel, control: ControlCenterModel, botMode: BotModeModel,
        liveWork: [BotLiveWork], activity: OfficeSessionActivity, canonicalID: (String) -> String
    ) -> [OfficeMainSession] {
        let botIDs = Set(botMode.bots.filter { !$0.isDefault }.map(\.id))
        let namedBotSessionIDs = Set(liveWork.filter { botIDs.contains($0.profileID) }.compactMap(\.sessionID))
        let currentProfile = model.activeBotProfileID ?? model.sessionProfileID ?? model.profileScopeID
        let currentID = model.sessionID.map(canonicalID).flatMap {
            belongsToMain(profile: currentProfile, session: $0, botIDs: botIDs, botSessions: namedBotSessionIDs)
                ? $0 : nil
        }
        let sessionsCurrent: Bool
        if case .ready = control.projectionState(for: "sessions") {
            sessionsCurrent = true
        } else {
            sessionsCurrent = false
        }
        var summaries = control.activeSessions.filter { session in
            belongsToMain(
                profile: session.profileID, session: canonicalID(session.id), botIDs: botIDs,
                botSessions: namedBotSessionIDs)
        }
        if let id = currentID, !summaries.contains(where: { canonicalID($0.id) == id }) {
            summaries.append(
                .init(
                    id: id, title: model.sessions.first(where: { $0.id == id })?.displayTitle ?? "Current conversation",
                    state: "unknown", preview: nil, profileID: currentProfile))
        }
        let prompts = model.sidebarPrompts(model.sessionAttention)
        return summaries.map { session in
            let id = canonicalID(session.id)
            let current = id == currentID
            let state: String
            let scope = ProfileScopedID(profileID: session.profileID, resourceID: id)
            if let prompt = prompts[scope], prompt.requiresInput {
                switch prompt {
                case .needsApproval: state = "needs_approval"
                case .needsClarification: state = "needs_clarification"
                default: state = "waiting_for_input"
                }
            } else if current {
                switch model.status {
                case .working: state = "working"
                case .needsApproval: state = "needs_approval"
                case .needsClarification: state = "needs_clarification"
                case .idle: state = "idle"
                case .offline: state = "offline"
                }
            } else {
                state = sessionsCurrent ? session.state : "unknown"
            }
            let key = activity.canonical(ProfileScopedID(profileID: session.profileID, resourceID: session.id))
            let activities = activity.steps[key, default: []].prefix(12).map {
                OfficeMainSession.Activity(id: $0.id, name: $0.activityName, timestamp: $0.timestamp)
            }
            return OfficeMainSession(
                id: id, title: session.title, state: state, isCurrent: current, activities: activities)
        }
    }

    static func liveWork(
        model: DockModel, control: ControlCenterModel, botMode: BotModeModel, activity: OfficeSessionActivity
    ) -> [BotLiveWork] {
        guard model.status != .offline else { return [] }
        let currentProfile =
            model.activeBotProfileID ?? model.sessionProfileID ?? model.profileScopeID
            ?? botMode.bots.first(where: \.isDefault)?.id
        let current = Set(
            model.currentSessionIDs.map {
                activity.canonical(ProfileScopedID(profileID: currentProfile, resourceID: $0))
            })
        var work = model.liveBotWork.map(activity.enriched)
        guard case .ready = control.projectionState(for: "sessions") else { return work }
        var known = Set(
            work.compactMap { item in
                item.sessionID.map { ProfileScopedID(profileID: item.profileID, resourceID: $0) }
            })
        for session in control.activeSessions {
            guard let profile = session.profileID, botMode.botsByID[profile] != nil else { continue }
            let key = activity.canonical(ProfileScopedID(profileID: profile, resourceID: session.id))
            let lane = OfficeMainSession.lane(for: session.state)
            guard !current.contains(key), lane == .running || lane == .blocked, known.insert(key).inserted
            else { continue }
            work.append(
                BotLiveWork(
                    profileID: profile, sessionID: key.resourceID, status: lane == .blocked ? .blocked : .working,
                    title: session.title, detail: lane == .running ? activity.steps[key]?.first?.activityName : nil))
        }
        return work
    }
}

extension OfficePreviewAgentPresentation {
    var workHeadline: String {
        let title = liveWork == nil ? mainSession?.title ?? taskData?.title : liveWork?.title
        return [title, monitorDetail].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "Activity details unavailable"
    }

    func matchesOfficeQuery(_ query: String) -> Bool {
        query.isEmpty || displayName.localizedCaseInsensitiveContains(query)
            || workHeadline.localizedCaseInsensitiveContains(query)
            || reportedWork.contains {
                $0.title?.localizedCaseInsensitiveContains(query) == true
                    || $0.detail?.localizedCaseInsensitiveContains(query) == true
            }
    }
}

/// Slide a sign sideways before dropping its task, keeping the pointer over the bot.
enum OfficeLabelLayout {
    static func place(size: CGSize, above point: CGPoint, bounds: CGRect, flipped: Bool, occupied: [CGRect]) -> CGRect?
    {
        let area = bounds.insetBy(dx: 8, dy: 8)
        guard size.width <= area.width, size.height <= area.height else { return nil }
        let y = flipped ? point.y - size.height - 2 : point.y + 2
        let center = point.x - size.width / 2
        let reach = max(0, size.width / 2 - 12)
        for offset in [0, -reach, reach] {
            let frame = CGRect(
                x: min(area.maxX - size.width, max(area.minX, (center + offset).rounded())),
                y: min(area.maxY - size.height, max(area.minY, y.rounded())),
                width: size.width, height: size.height)
            if !occupied.contains(where: { $0.insetBy(dx: -3, dy: -3).intersects(frame) }) { return frame }
        }
        return nil
    }
}
