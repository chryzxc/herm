import Foundation

/// Dashboard rows share the sidebar's canonical session and attention projection.
enum SessionDashboardSection: String, CaseIterable, Identifiable, Sendable {
    case attention = "Needs you"
    case review = "Ready to review"
    case working = "In progress"
    case recent = "Recent"

    var id: Self { self }

    static func section(for status: SidebarSessionStatus) -> Self {
        if status.requiresInput || status == .failed { return .attention }
        if status == .unreadComplete { return .review }
        return status == .working ? .working : .recent
    }
}

struct SessionDashboardRow: Identifiable, Equatable, Sendable {
    let session: HermesSession
    let status: SidebarSessionStatus
    let project: String?
    var id: String { session.id }
    var section: SessionDashboardSection { .section(for: status) }
    /// A running chat's update time moves every poll; its start keeps tiles from reshuffling.
    var sortDate: Date {
        (status == .working ? session.startedAt : nil) ?? session.lastUpdatedAt ?? .distantPast
    }
}

enum SessionDashboardProjection {
    /// Sidebar-only changes such as renaming or refreshing should not start a board rebuild.
    static func sameBoardInputs(_ lhs: SessionNavSidebarSnapshot, _ rhs: SessionNavSidebarSnapshot) -> Bool {
        let a = lhs.inputs
        let b = rhs.inputs
        return a.activeSessionID == b.activeSessionID && a.activeStatus == b.activeStatus
            && a.profileScopeID == b.profileScopeID && a.activeSessions == b.activeSessions
            && a.attention == b.attention && a.latestActivities == b.latestActivities
            && a.pendingPrompts == b.pendingPrompts && a.seenAtByKey == b.seenAtByKey
            && a.baselinedProfiles == b.baselinedProfiles && lhs.attentionDots == rhs.attentionDots
            && lhs.projectNameBySessionID == rhs.projectNameBySessionID
            && lhs.unreadInventory.sessions == rhs.unreadInventory.sessions
    }

    static func aliases(in inputs: SessionNavSidebarSnapshot.Inputs) -> [String: String] {
        Dictionary(
            inputs.activeSessions.filter {
                $0.profileID == nil || ($0.profileID ?? "default") == (inputs.profileScopeID ?? "default")
            }.compactMap { summary in
                summary.storedSessionID.map { (summary.id, $0) }
            }, uniquingKeysWith: { first, _ in first })
    }

    static func sessions(in snapshot: SessionNavSidebarSnapshot) -> [HermesSession] {
        snapshot.unreadInventory.sessions
    }

    static func sessions(
        in inputs: SessionNavSidebarSnapshot.Inputs, allBotConversations: [HermesSession]
    ) -> [HermesSession] {
        let aliases = aliases(in: inputs)
        // Saved records own identity and visibility; a live runtime alias is not another chat.
        // Every bot's chats share one board; the all-bot scan covers the unselected bots.
        let saved = [inputs.sessions, inputs.pinnedSessions, allBotConversations].joined()
        let scanned: [HermesSession]
        switch inputs.allBotSessionsState {
        case .ready(let rows), .stale(let rows, _): scanned = rows
        default: scanned = []
        }
        let internalSessions = Set(
            [inputs.sessions, inputs.pinnedSessions, allBotConversations, scanned].joined().lazy.filter {
                !$0.appearsInSessionList
            }.map {
                ProfileScopedID(
                    profileID: $0.profileID ?? inputs.profileScopeID ?? "default", resourceID: aliases[$0.id] ?? $0.id)
            })
        let savedIDs = Set(saved.lazy.map(\.id))
        let known = saved.lazy.filter { session in
            guard let storedID = aliases[session.id], storedID != session.id else { return true }
            return !savedIDs.contains(storedID)
        }.map { session in
            guard let id = aliases[session.id], id != session.id else { return session }
            return HermesSession(
                id: id, profileID: session.profileID, title: session.title, preview: session.preview,
                startedAt: session.startedAt, updatedAt: session.updatedAt, messageCount: session.messageCount,
                source: session.source, isHidden: session.isHidden, isWorking: session.isWorking,
                hasUnreadUpdate: session.hasUnreadUpdate, isPinned: session.isPinned, modelName: session.modelName)
        }

        let knownRows = Array(known)
        let knownIDs = Set(knownRows.lazy.map(\.id))
        let active = inputs.activeSessions.filter {
            let profile = $0.profileID ?? inputs.profileScopeID ?? "default"
            let storedID = $0.storedSessionID ?? aliases[$0.id] ?? $0.id
            return $0.appearsInSessionList && !knownIDs.contains(aliases[$0.id] ?? $0.id)
                && !internalSessions.contains(.init(profileID: profile, resourceID: storedID))
        }.map {
            summary in
            HermesSession(
                id: aliases[summary.id] ?? summary.id, profileID: summary.profileID ?? inputs.profileScopeID,
                title: summary.title, preview: summary.preview ?? "", startedAt: nil,
                updatedAt: summary.updatedAt, messageCount: 0, source: HermesFeatureIDs.sessionSource,
                isWorking: SessionLifecyclePresentation.status(for: summary) == .active)
        }
        // A runtime alias can omit the source of its saved execution transcript.
        return [knownRows, active].joined().filter {
            $0.appearsInSessionList
                && !internalSessions.contains(
                    .init(
                        profileID: $0.profileID ?? inputs.profileScopeID ?? "default", resourceID: $0.id))
        }
    }

    static func rows(
        sessions: [HermesSession], statuses: [String: SidebarSessionStatus],
        projects: [String: String], query: String = "", project: String? = nil
    ) -> [SessionDashboardRow] {
        rows(sessions: sessions, projects: projects, query: query, project: project) { statuses[$0.id] ?? .none }
    }

    static func rows(
        sessions: [HermesSession], projects: [String: String], query: String = "", project: String? = nil,
        status: (HermesSession) -> SidebarSessionStatus
    ) -> [SessionDashboardRow] {
        var seen = Set<ProfileScopedID>()
        let rows = sessions.compactMap { session -> SessionDashboardRow? in
            guard session.appearsInSessionList, seen.insert(session.scopedID).inserted, !session.isHidden
            else { return nil }
            return SessionDashboardRow(
                session: session, status: status(session), project: projects[session.id])
        }.sorted {
            let left = $0.sortDate
            let right = $1.sortDate
            return left == right ? $0.id < $1.id : left > right
        }
        return filter(rows, query: query, project: project)
    }

    /// Search and project filters only narrow already-projected rows, so typing never re-resolves statuses.
    static func filter(
        _ rows: [SessionDashboardRow], query: String, project: String?, previews: [String: String] = [:]
    ) -> [SessionDashboardRow] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty || project != nil else { return rows }
        return rows.filter { row in
            guard !Task.isCancelled, project == nil || row.project == project else { return false }
            return query.isEmpty
                || row.session.displayTitle.localizedCaseInsensitiveContains(query)
                || (previews[row.session.preview] ?? row.session.displayPreview)?.localizedCaseInsensitiveContains(
                    query)
                    == true
                || row.project?.localizedCaseInsensitiveContains(query) == true
        }
    }
}

/// The board's projection of one sidebar snapshot. It is rebuilt only when the
/// snapshot or seen state changes, never per render: resolving every session's
/// status on each body pass stalled scrolling with a thousand-plus chats.
struct SessionDashboardBoard: Equatable, Sendable {
    /// Every visible session, sorted, before search and project filters.
    private(set) var rows: [SessionDashboardRow] = []
    private(set) var attention: [String: AttentionItem] = [:]
    private(set) var activity: [String: LatestActivityItem] = [:]
    private(set) var runtimeIDs: [String: [String]] = [:]
    private(set) var live: Set<String> = []
    private(set) var remoteLive: Set<ProfileScopedID> = []
    private(set) var projectNames: [String] = []
    private(set) var profileScopeID: String?
    private var searchPreviews: [String: String] = [:]

    init() {}

    init(snapshot: SessionNavSidebarSnapshot, reusing previous: Self? = nil, tilesOnly: Bool = false) {
        let inputs = snapshot.inputs
        let aliases = SessionDashboardProjection.aliases(in: inputs)
        func canonical(_ id: String) -> String { aliases[id] ?? id }
        let sessions = SessionDashboardProjection.sessions(in: snapshot)
        let activeByID = Dictionary(
            inputs.activeSessions.map { (canonical($0.id), $0) }, uniquingKeysWith: { first, _ in first })
        let activeID = inputs.activeSessionID.map(canonical)
        var statuses: [ProfileScopedID: SidebarSessionStatus] = [:]
        statuses.reserveCapacity(sessions.count)
        for session in sessions where statuses[session.scopedID] == nil {
            if Task.isCancelled { return }
            let summary = activeByID[session.id]
            let owner = session.profileID ?? inputs.profileScopeID
            let prompt = inputs.pendingPrompts[ProfileScopedID(profileID: owner ?? "default", resourceID: session.id)]
            statuses[session.scopedID] =
                prompt
                ?? SidebarSessionStatusResolver.resolve(
                    session: session, summary: summary, activeSessionID: activeID,
                    activeStatus: inputs.activeStatus,
                    attention: snapshot.attentionDots[session.id] ?? summary.flatMap { snapshot.attentionDots[$0.id] },
                    seenAt: inputs.seenAtByKey[SidebarSessionSeenStore.key(profileID: owner, sessionID: session.id)],
                    isProfileBaselined: inputs.baselinedProfiles.contains(owner ?? ""))
        }
        var projects = snapshot.projectNameBySessionID
        for (alias, id) in aliases where projects[id] == nil { projects[id] = projects[alias] }
        // Settled history belongs to List. Skip sorting, summarizing and searching it in Tiles.
        let candidates = tilesOnly ? sessions.filter { statuses[$0.scopedID] != SidebarSessionStatus.none } : sessions
        rows = SessionDashboardProjection.rows(sessions: candidates, projects: projects) {
            statuses[$0.scopedID] ?? .none
        }
        indexPreviews(previous)

        for request in inputs.attention where request.state == .open {
            guard let id = request.reference.sessionID.map(canonical), attention[id] == nil else { continue }
            attention[id] = request
        }
        for item in inputs.latestActivities where activity[canonical(item.sessionID)] == nil {
            activity[canonical(item.sessionID)] = item
        }
        for (alias, id) in aliases { runtimeIDs[id, default: []].append(alias) }
        for session in inputs.activeSessions where SessionLifecyclePresentation.status(for: session) == .active {
            live.insert(canonical(session.id))
        }
        projectNames = Set(rows.compactMap(\.project)).sorted()
        profileScopeID = inputs.profileScopeID
    }

    init(remote: SessionDashboardRemoteInput, reusing previous: Self?) {
        rows = remote.rows()
        remoteLive = Set(remote.sessions.live.values.lazy.filter(\.isWorking).map(\.scopedID))
        projectNames = Set(rows.compactMap(\.project)).sorted()
        indexPreviews(previous)
    }

    private mutating func indexPreviews(_ previous: Self?) {
        for row in rows where searchPreviews[row.session.preview] == nil {
            if Task.isCancelled { return }
            searchPreviews[row.session.preview] =
                previous?.searchPreviews[row.session.preview]
                ?? row.session.displayPreview ?? ""
        }
    }

    func visibleRows(query: String, project: String?) -> SessionDashboardVisibleRows {
        SessionDashboardVisibleRows(
            SessionDashboardProjection.filter(rows, query: query, project: project, previews: searchPreviews))
    }
}

struct SessionDashboardVisibleRows: Equatable, Sendable {
    private(set) var bySection: [SessionDashboardSection: [SessionDashboardRow]] = [:]
    var isEmpty: Bool { bySection.isEmpty }

    init() {}

    init(_ rows: [SessionDashboardRow]) {
        bySection = Dictionary(grouping: rows, by: \.section)
    }

    func members(_ section: SessionDashboardSection) -> [SessionDashboardRow] { bySection[section] ?? [] }
    var counts: [SessionDashboardSection: Int] { bySection.mapValues(\.count) }
}

/// A completed load must still belong to the selected row before enabling replies.
struct SessionDashboardSelection: Equatable {
    private(set) var session: HermesSession?
    private(set) var generation = UUID()
    private(set) var isLoading = false
    private(set) var isLoaded = false

    mutating func begin(_ session: HermesSession) -> UUID {
        self.session = session
        generation = UUID()
        isLoading = true
        isLoaded = false
        return generation
    }

    mutating func finish(_ request: UUID, loaded: Bool) {
        guard generation == request else { return }
        isLoading = false
        isLoaded = loaded
    }

    func canRespond(activeSessionID: String?, activeProfileID: String?, profileID: String?) -> Bool {
        isLoaded && !isLoading
            && matches(activeSessionID: activeSessionID, activeProfileID: activeProfileID, profileID: profileID)
    }

    func matches(activeSessionID: String?, activeProfileID: String?, profileID: String?) -> Bool {
        guard let session else { return false }
        return session.id == activeSessionID
            && (session.profileID ?? profileID ?? "default") == (activeProfileID ?? "default")
    }

    func canShowTranscript(
        activeSessionID: String?, activeProfileID: String?, profileID: String?,
        hasStoredTranscript: Bool, hasCurrentMessages: Bool
    ) -> Bool {
        matches(activeSessionID: activeSessionID, activeProfileID: activeProfileID, profileID: profileID)
            && (hasStoredTranscript || (isLoading && hasCurrentMessages))
    }
}
