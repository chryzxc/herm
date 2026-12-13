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
                matching: query, in: (conversations + pinned).filter(scope.includes), projects: projects)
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
        matching query: String, in sessions: [HermesSession], projects: [String: String]
    ) -> [HermesSession] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var seen = Set<String>()
        return sessions.filter { session in
            guard !Task.isCancelled, session.appearsInSessionList, seen.insert(session.id).inserted else {
                return false
            }
            return query.isEmpty
                || session.displayTitle.localizedCaseInsensitiveContains(query)
                || session.displayPreview?.localizedCaseInsensitiveContains(query) == true
                || projects[session.id]?.localizedCaseInsensitiveContains(query) == true
        }.sorted { ($0.lastUpdatedAt ?? .distantPast) > ($1.lastUpdatedAt ?? .distantPast) }
    }
}
