import Foundation

enum SessionRecentsType: Hashable {
    case conversations, automation

    var rowName: String { self == .conversations ? "conversations" : "automations" }

    func matching(_ sessions: [HermesSession]) -> [HermesSession] {
        sessions.filter { $0.appearsInSessionList && $0.isAutomationSession == (self == .automation) }
    }
}

struct SessionRecentsPresentation: Equatable, Sendable {
    let conversations: [HermesSession]
    let automations: [HermesSession]

    init(_ sessions: [HermesSession]) {
        var conversations: [HermesSession] = []
        var automations: [HermesSession] = []
        for session in sessions where session.appearsInSessionList {
            if session.isAutomationSession {
                automations.append(session)
            } else {
                conversations.append(session)
            }
        }
        self.conversations = conversations
        self.automations = automations
    }
}

/// One entry per inventory. Live status, selection and disclosure updates
/// can reuse the same immutable rows without repeating profile checks.
@MainActor
final class SidebarScopedRecents {
    private struct Entry {
        let rows: [HermesSession]
        let scope: SessionSidebarSearch.Scope
        let filtered: [HermesSession]
    }

    private var entries: [SessionRecentsType: Entry] = [:]

    func rows(_ type: SessionRecentsType, in recents: SessionRecentsPresentation, scope: SessionSidebarSearch.Scope)
        -> [HermesSession]
    {
        let rows = type == .conversations ? recents.conversations : recents.automations
        if let entry = entries[type], entry.rows == rows, entry.scope == scope { return entry.filtered }
        let filtered = rows.filter(scope.includes)
        entries[type] = Entry(rows: rows, scope: scope, filtered: filtered)
        return filtered
    }
}

struct GatewaySidebarSession: Identifiable {
    struct ID: Hashable {
        let gatewayID: String?
        let session: ProfileScopedID
    }

    let gatewayID: String?
    let session: HermesSession
    var id: ID { ID(gatewayID: gatewayID, session: session.scopedID) }

    /// Freeze positions, not row values: completion and unread flags stay live.
    /// Rows that newly rank inside the limit follow the held ones. They must never
    /// wait behind Show more, so the result can briefly exceed the limit.
    static func preservingOrder(_ order: [ID]?, in rows: [Self], limit: Int) -> [Self] {
        guard let order else { return Array(rows.prefix(limit)) }
        var current = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result = Array(order.compactMap { current.removeValue(forKey: $0) }.prefix(limit))
        let held = Set(result.map(\.id))
        result += rows.prefix(limit).filter { !held.contains($0.id) }
        return result
    }

    /// The source inventories are already ordered newest-first. Merge their
    /// heads before truncating; a newer remote row must not sit after Show more.
    static func merge(
        primary: [HermesSession], additional: [(gatewayID: String, sessions: [HermesSession])], limit: Int? = nil
    ) -> [Self] {
        let sources: [(gatewayID: String?, sessions: [HermesSession])] =
            [(nil, primary)] + additional.map { (Optional($0.gatewayID), $0.sessions) }
        let count = min(max(0, limit ?? .max), sources.reduce(0) { $0 + $1.sessions.count })
        var cursor = Array(repeating: 0, count: sources.count)
        var rows: [Self] = []
        rows.reserveCapacity(count)
        for _ in 0..<count {
            var next: Int?
            for source in sources.indices where cursor[source] < sources[source].sessions.count {
                if let existing = next,
                    !SidebarAgentGrouping.newestFirst(
                        sources[source].sessions[cursor[source]], sources[existing].sessions[cursor[existing]])
                {
                    continue
                }
                next = source
            }
            guard let next else { break }
            rows.append(Self(gatewayID: sources[next].gatewayID, session: sources[next].sessions[cursor[next]]))
            cursor[next] += 1
        }
        return rows
    }
}

extension HermesSession {
    var appearsInSessionList: Bool { Self.appearsInSessionList(source: source) }

    static func appearsInSessionList(source: String?) -> Bool {
        switch source?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "tool", "oneshot", "subagent", "bot_room", "kanban": false
        default: true
        }
    }

    var isKanbanWorkerSession: Bool {
        source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "kanban"
    }

    var isAutomationSession: Bool {
        ["cron", "cron_output", "automation"].contains(
            source.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }
}
