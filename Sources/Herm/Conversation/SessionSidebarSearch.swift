import Foundation

/// Compare roster identities only within the gateway that supplied them.
struct SessionSidebarBotChats: Equatable, Sendable {
    private let mainChats: Set<ProfileScopedID>

    init(_ bots: [BotSummary] = []) {
        mainChats = Set(
            bots.compactMap { bot in
                bot.chat.map { ProfileScopedID(profileID: $0.profileID, resourceID: $0.sessionID) }
            })
    }

    func excludes(id: String, profileID: String?) -> Bool {
        id == BotService.canonicalBotChatTitle
            || mainChats.contains(.init(profileID: profileID ?? "default", resourceID: id))
    }

    func includes(_ session: HermesSession, fallbackProfileID: String? = nil) -> Bool {
        !session.hasBotChatRoot && session.title != BotService.canonicalBotChatTitle
            && !excludes(id: session.id, profileID: session.profileID ?? fallbackProfileID)
    }
}

struct BotRailSessionOwnership {
    private let botsByID: [String: BotSummary]
    private let pointersBySession: [String: [BotSummary]]

    init(bots: [BotSummary]) {
        botsByID = Dictionary(bots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var pointers: [String: [BotSummary]] = [:]
        for bot in bots {
            let chat = bot.chat?.sessionID
            if let chat { pointers[chat, default: []].append(bot) }
            if let worker = bot.worker?.sessionID, worker != chat {
                pointers[worker, default: []].append(bot)
            }
        }
        pointersBySession = pointers
    }

    func owner(id: String, profileID: String?, canonical: Bool = false, worker: Bool = false) -> String? {
        let pointers = pointersBySession[id] ?? []
        let scoped =
            profileID.map { profile in
                pointers.filter {
                    ($0.chat?.sessionID == id && $0.chat?.profileID == profile)
                        || ($0.worker?.sessionID == id && $0.id == profile)
                }
            } ?? pointers
        if scoped.count == 1, let bot = scoped.first, !bot.isHidden { return bot.id }
        if !scoped.isEmpty { return nil }
        guard canonical || worker, let profileID,
            let bot = botsByID[profileID], !bot.isHidden
        else { return nil }
        return bot.id
    }

    func owner(_ session: HermesSession, fallbackProfileID: String? = nil) -> String? {
        guard !session.isHidden else { return nil }
        return owner(
            id: session.id, profileID: session.profileID ?? fallbackProfileID,
            canonical: session.hasBotChatRoot || session.title == BotService.canonicalBotChatTitle,
            worker: session.isKanbanWorkerSession)
    }

    func foregroundOwner(ids: [String], profileID: String?, signals: [BotSessionSignal]) -> String? {
        for id in ids {
            let row = signals.first { $0.id == id && ($0.profileID == nil || $0.profileID == profileID) }
            if row?.isHidden == true { continue }
            if let owner = owner(
                id: id, profileID: profileID, canonical: row?.isCanonical == true, worker: row?.isWorker == true)
            {
                return owner
            }
        }
        return nil
    }
}

enum SessionSidebarSearch {
    struct Scope: Equatable, Sendable {
        let mainChatIDs: Set<String>
        let showsAllProfiles: Bool
        let selectedBotID: String?
        let visibleBots: [BotSummary]
        var profileScopeID: String? = nil
        var botChats = SessionSidebarBotChats()

        func includes(_ session: HermesSession) -> Bool {
            guard session.appearsInSessionList, !mainChatIDs.contains(session.id),
                botChats.includes(session, fallbackProfileID: profileScopeID)
            else { return false }
            if showsAllProfiles || session.source != "hermes-bot" { return true }
            let bot =
                visibleBots.first { $0.id == session.profileID }
                ?? visibleBots.first { $0.name == session.title }
            return bot?.id == selectedBotID
        }
    }

    struct Request: Equatable, Sendable {
        let query: String
        let conversations: [HermesSession]
        let pinned: [HermesSession]
        let projects: [String: String]
        let scope: Scope

        func resolve() -> Results {
            Results(query: query, scope: scope, sessions: matches())
        }

        func matches() -> [HermesSession] {
            SessionSidebarSearch.sessions(
                matching: query, in: [conversations, pinned].joined(), projects: projects, scope: scope)
        }
    }

    struct Results: Sendable {
        let query: String
        let scope: Scope
        let sessions: [HermesSession]

        func sessions(for request: Request?) -> [HermesSession]? {
            guard let request, query == request.query, scope == request.scope else { return nil }
            return sessions
        }
    }

    static func sessions(
        matching query: String, in sessions: some Sequence<HermesSession>, projects: [String: String],
        scope: Scope? = nil
    ) -> [HermesSession] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var seen = Set<String>()
        var matches: [HermesSession] = []
        for session in sessions {
            if Task.isCancelled { return [] }
            guard scope?.includes(session) ?? session.appearsInSessionList, seen.insert(session.id).inserted else {
                continue
            }
            if query.isEmpty
                || session.displayTitle.localizedCaseInsensitiveContains(query)
                || projects[session.id]?.localizedCaseInsensitiveContains(query) == true
                || session.displayPreview?.localizedCaseInsensitiveContains(query) == true
            {
                matches.append(session)
            }
        }
        return SidebarAgentGrouping.sortedNewestFirst(matches, tieBreakByID: false)
    }
}

/// Capture only immutable gateway data on the UI thread. Index project names once per
/// search, including sessions outside the recents window.
struct GatewaySessionSearch: Equatable, Sendable {
    let gatewayID: String
    let name: String
    let profileID: String?
    let botChats: SessionSidebarBotChats
    let sessions: [HermesSession]
    let indexed: [HermesSession]
    let projects: [GatewayProject]
    let hydrated: [ProfileScopedID: HermesProjectionState<[HermesSession]>]

    func matches(_ rawQuery: String) -> [HermesSession] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchesGateway = name.localizedCaseInsensitiveContains(query)
        var names: [ProfileScopedID: String] = [:]
        var rows = sessions
        if !projects.isEmpty {
            var index: [ProfileScopedID: HermesSession] = [:]
            var hidden = Set<ProfileScopedID>()
            index.reserveCapacity(indexed.count)
            for session in indexed {
                if Task.isCancelled { return [] }
                let key = session.scopedID
                if index[key] == nil { index[key] = session }
                if session.isHidden || !session.appearsInSessionList { hidden.insert(key) }
            }
            for project in projects {
                if Task.isCancelled { return [] }
                let title = SessionNavSidebarSnapshot.projectDisplayName(project.name)
                for id in project.summary.sessionIDs {
                    if Task.isCancelled { return [] }
                    let key = ProfileScopedID(profileID: project.profileID, resourceID: id)
                    if names[key] == nil { names[key] = title }
                    if let row = index[key], !hidden.contains(key) { rows.append(row) }
                    if project.profileID == "default" {
                        let legacy = ProfileScopedID(profileID: nil, resourceID: id)
                        if names[legacy] == nil { names[legacy] = title }
                        if let row = index[legacy], !hidden.contains(legacy) { rows.append(row) }
                    }
                }
                switch hydrated[project.id] {
                case .ready(let entries), .stale(let entries, _):
                    rows += entries.filter { !hidden.contains($0.scopedID) }
                default: break
                }
                for preview in project.summary.previewSessions ?? [] {
                    let row = preview.projectConversation(profileID: project.profileID)
                    if !hidden.contains(row.scopedID) { rows.append(index[row.scopedID] ?? row) }
                }
            }
        }
        var seen = Set<ProfileScopedID>()
        var matches: [HermesSession] = []
        for session in rows {
            if Task.isCancelled { return [] }
            guard !session.isHidden, profileID == nil || profileID == (session.profileID ?? "default"),
                session.appearsInSessionList, botChats.includes(session)
            else { continue }
            let key = session.scopedID
            guard seen.insert(key).inserted else { continue }
            if query.isEmpty || matchesGateway || session.displayTitle.localizedCaseInsensitiveContains(query)
                || names[key]?.localizedCaseInsensitiveContains(query) == true
                || session.displayPreview?.localizedCaseInsensitiveContains(query) == true
            {
                matches.append(session)
            }
        }
        return matches
    }
}
