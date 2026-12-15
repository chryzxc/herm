import CryptoKit
import SwiftUI

/// Reads Hermes history without resuming or mutating the session. Counts are
/// disposable projections; only the existing seen timestamp is persisted.
@MainActor
final class SessionUnreadReplies {
    struct Projection: Equatable, Sendable {
        let count: Int
        let firstRowID: Int?
        var hasUnseenFailedTurn = false
    }

    struct BotCounts: Equatable {
        var counts: [String: Int] = [:]
        var unreadSessions: Set<ProfileScopedID> = []
        var incomplete: Bool
    }

    private let client: HermesRPCClientProtocol
    private struct Key: Hashable {
        let identity: ProfileScopedID
        let seenAt: Date
        let cutoff: Date?
    }
    /// The newest stored row a projection was read through, including its
    /// serialized fields. While the newest row is unchanged, the history behind
    /// the projection has neither grown nor had its tail rewritten in place.
    private struct Tail: Equatable, Sendable {
        let rowID: Int
        let timestamp: Double
        let fingerprint: SHA256.Digest
    }
    private struct Entry {
        let projection: Projection
        let tail: Tail?
        let updatedAt: Date?
        let messageCount: Int
        let expiresAt: Date
        /// When the projection was last built from a full read.
        let readAt: Date
        let failureOffset: Int?
    }
    private struct Read: Sendable {
        let projection: Projection
        let tail: Tail?
        let failureOffset: Int?
    }
    private enum HistoryError: Error { case unreadBoundaryUnavailable }
    /// An expired or outdated entry is first revalidated with a one-row probe
    /// instead of re-reading and re-parsing the whole history.
    private static let freshFor: TimeInterval = 10
    static let badgeRetryInterval: Duration = .seconds(15)
    /// The probe only sees the newest row. Hermes can still rewrite older rows
    /// in place (transcript repair, pruning), so a projection is periodically rebuilt.
    private static let maximumReuse: TimeInterval = 300
    private var cached: [Key: Entry] = [:]
    private var botCountEntries: [Key: Entry] = [:]
    private var botCountGeneration = 0
    /// In-flight reads also key on the caller's history metadata so a newer
    /// session snapshot never joins a read started for an older one.
    private struct PendingKey: Hashable {
        let key: Key
        let updatedAt: Date?
        let messageCount: Int
    }
    private struct PendingRead {
        let id: UUID
        let task: Task<Entry, Error>
        var consumers: Set<UUID>
    }
    private var pending: [PendingKey: PendingRead] = [:]
    private var unprovenUntil: [PendingKey: Date] = [:]
    private let backgroundReads = SessionBackgroundReadQueue(limit: 3)

    private let now: () -> Date

    init(client: HermesRPCClientProtocol, now: @escaping () -> Date = Date.init) {
        self.client = client
        self.now = now
    }

    func botCounts(
        sessions: [HermesSession], scopeProfileID: String?, seenStore: SidebarSessionSeenStore, incomplete: Bool
    ) async throws -> BotCounts {
        botCountGeneration &+= 1
        let generation = botCountGeneration
        // Snapshot value types only. The scan and all cache hits stay off the UI thread,
        // leaving just changed or expired histories for the shared read queue.
        let worker = Task.detached(priority: .utility) {
            [
                seen = seenStore.seenAtByKey, baselines = seenStore.baselinedProfiles,
                previous = botCountEntries, recent = cached, time = now(), lifetime = Self.maximumReuse
            ] in
            var result = BotCounts(incomplete: incomplete)
            var visited: Set<ProfileScopedID> = []
            var retained: [Key: Entry] = [:]
            var pending: [(HermesSession, Key)] = []
            for session in sessions where !session.isHidden && !session.isAutomationSession {
                try Task.checkCancellation()
                guard let profileID = session.profileID ?? scopeProfileID else {
                    result.incomplete = true
                    continue
                }
                let identity = ProfileScopedID(profileID: profileID, resourceID: session.id)
                guard visited.insert(identity).inserted, baselines.contains(profileID) else { continue }
                let seenAt =
                    seen[SidebarSessionSeenStore.key(profileID: profileID, sessionID: session.id)] ?? .distantPast
                guard let updatedAt = session.updatedAt else {
                    result.incomplete = true
                    continue
                }
                guard updatedAt > seenAt else { continue }
                let key = Key(identity: identity, seenAt: seenAt, cutoff: nil)
                retained[key] = previous[key]
                guard let entry = previous[key] ?? recent[key], entry.updatedAt == updatedAt,
                    entry.messageCount == session.messageCount, time.timeIntervalSince(entry.readAt) < lifetime
                else {
                    pending.append((session, key))
                    continue
                }
                retained[key] = entry
                if entry.projection.count > 0 {
                    result.counts[profileID, default: 0] += 1
                    result.unreadSessions.insert(identity)
                }
            }
            return (result, retained, pending)
        }
        let (initial, retained, eligible) = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
        try Task.checkCancellation()
        if generation == botCountGeneration { botCountEntries = retained }
        var result = initial
        for (session, key) in eligible {
            try Task.checkCancellation()
            do {
                let previous = botCountEntries[key] ?? cached[key]
                let entry: Entry
                if let previous, previous.updatedAt == session.lastUpdatedAt,
                    previous.messageCount == session.messageCount,
                    now().timeIntervalSince(previous.readAt) < Self.maximumReuse
                {
                    entry = previous
                } else {
                    entry = try await resolve(
                        session: session, key: key, previous: previous, advancesFailureSearch: false)
                }
                try Task.checkCancellation()
                if generation == botCountGeneration { botCountEntries[key] = entry }
                if entry.projection.count > 0, let profileID = key.identity.profileID {
                    result.counts[profileID, default: 0] += 1
                    result.unreadSessions.insert(key.identity)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                result.incomplete = true
            }
        }
        return result
    }

    func count(session: HermesSession, profileID: String?, after seenAt: Date) async throws -> Int {
        try await project(session: session, profileID: profileID, after: seenAt).count
    }

    static func projectLoadedTail(
        _ transcript: RestoredTranscript, cursor: TranscriptHistoryCursor?, sessionID: String,
        after seenAt: Date, through cutoff: Date
    ) -> Projection? {
        guard let cursor, cursor.storageSessionID == sessionID, cursor.isSingleTimestampedTailPage else { return nil }
        // A prompt inside the review window clears any unread count from earlier rows.
        guard
            !cursor.hasMore
                || transcript.messages.contains(where: {
                    $0.role == .user && $0.timestamp > seenAt && $0.timestamp <= cutoff
                })
        else { return nil }
        let projection = projectTranscript(transcript, after: seenAt, through: cutoff)
        return projection.count == 0 || projection.firstRowID != nil ? projection : nil
    }

    nonisolated private static func projectTranscript(
        _ transcript: RestoredTranscript, after seenAt: Date, through cutoff: Date?
    )
        -> Projection
    {
        let unread = ConversationUnreadMessagePolicy.project(transcript.messages, after: seenAt, through: cutoff)
        let firstRowID = unread.firstMessageID.flatMap { firstID in
            transcript.rowIDs.lazy.filter { $0.value == firstID }.map(\.key).min()
        }
        return Projection(count: unread.count, firstRowID: firstRowID)
    }

    func project(session: HermesSession, profileID: String?, after seenAt: Date, through cutoff: Date? = nil)
        async throws -> Projection
    {
        let key = Key(
            identity: ProfileScopedID(profileID: profileID, resourceID: session.id), seenAt: seenAt, cutoff: cutoff)
        return try await refreshEntry(session: session, key: key).projection
    }

    func projectBadge(session: HermesSession, profileID: String?, after seenAt: Date) async throws
        -> (projection: Projection, refreshAfter: Duration)
    {
        try Task.checkCancellation()
        let key = Key(
            identity: ProfileScopedID(profileID: profileID, resourceID: session.id), seenAt: seenAt, cutoff: nil)
        if let entry = cached[key] ?? botCountEntries[key],
            let delay = idleBadgeDelay(entry, session: session, key: key)
        {
            return (entry.projection, delay)
        }
        let entry = try await refreshEntry(session: session, key: key)
        return (entry.projection, idleBadgeDelay(entry, session: session, key: key) ?? Self.badgeRetryInterval)
    }

    private func idleBadgeDelay(_ entry: Entry, session: HermesSession, key: Key) -> Duration? {
        guard !session.isWorking, !session.hasUnreadUpdate, let updatedAt = session.updatedAt,
            entry.updatedAt == updatedAt, entry.messageCount == session.messageCount, updatedAt <= key.seenAt,
            entry.projection.count == 0, !entry.projection.hasUnseenFailedTurn, entry.failureOffset == nil
        else { return nil }
        // Spread idle checks across the sidebar and keep the full-history
        // backstop for repairs that do not change the session metadata or tail.
        let interval = 60 + UInt(bitPattern: key.identity.hashValue) % 60
        let nextProbe = entry.expiresAt.addingTimeInterval(Double(interval) - Self.freshFor)
        let backstop = max(entry.expiresAt, entry.readAt.addingTimeInterval(Self.maximumReuse))
        let remaining = min(nextProbe, backstop).timeIntervalSince(now())
        return remaining > 0 ? .seconds(remaining) : nil
    }

    private func refreshEntry(session: HermesSession, key: Key) async throws -> Entry {
        let entry = try await resolve(session: session, key: key, previous: cached[key] ?? botCountEntries[key])
        if cached[key] == nil, cached.count >= 256, let expired = cached.keys.first { cached[expired] = nil }
        cached[key] = entry
        return entry
    }

    private func resolve(
        session: HermesSession, key: Key, previous entry: Entry?, advancesFailureSearch: Bool = true
    ) async throws -> Entry {
        try Task.checkCancellation()
        let updatedAt = session.lastUpdatedAt
        let currentTime = now()
        if let entry, entry.updatedAt == updatedAt, entry.messageCount == session.messageCount,
            entry.expiresAt > currentTime,
            advancesFailureSearch || currentTime.timeIntervalSince(entry.readAt) < Self.maximumReuse
        {
            return entry
        }
        let pendingKey = PendingKey(key: key, updatedAt: updatedAt, messageCount: session.messageCount)
        if unprovenUntil[pendingKey].map({ $0 > now() }) == true { throw HistoryError.unreadBoundaryUnavailable }
        let consumer = UUID()
        let task: Task<Entry, Error>
        if let existing = pending[pendingKey] {
            task = existing.task
            pending[pendingKey]?.consumers.insert(consumer)
        } else {
            let id = UUID()
            task = Task {
                defer { if pending[pendingKey]?.id == id { pending[pendingKey] = nil } }
                do {
                    if key.cutoff != nil {
                        // Opening a conversation must not queue behind sidebar refreshes.
                        return try await readEntry(session: session, key: key, previous: entry)
                    }
                    guard await DockScrollActivity.waitForInputIdle() else { throw CancellationError() }
                    try await backgroundReads.acquire()
                    defer { backgroundReads.release() }
                    try Task.checkCancellation()
                    return try await readEntry(
                        session: session, key: key, previous: entry, advancesFailureSearch: advancesFailureSearch)
                } catch HistoryError.unreadBoundaryUnavailable {
                    if key.cutoff == nil, !Task.isCancelled {
                        let time = now()
                        unprovenUntil = unprovenUntil.filter { $0.value > time }
                        if unprovenUntil.count >= 256, let expired = unprovenUntil.min(by: { $0.value < $1.value }) {
                            unprovenUntil[expired.key] = nil
                        }
                        unprovenUntil[pendingKey] = time.addingTimeInterval(60)
                    }
                    throw HistoryError.unreadBoundaryUnavailable
                }
            }
            pending[pendingKey] = PendingRead(id: id, task: task, consumers: [consumer])
        }
        return try await withTaskCancellationHandler {
            let entry = try await task.value
            try Task.checkCancellation()
            return entry
        } onCancel: {
            Task { @MainActor in
                guard self.pending[pendingKey]?.consumers.remove(consumer) != nil,
                    self.pending[pendingKey]?.consumers.isEmpty == true
                else { return }
                self.pending.removeValue(forKey: pendingKey)?.task.cancel()
            }
        }
    }

    private func readEntry(
        session: HermesSession, key: Key, previous entry: Entry?, advancesFailureSearch: Bool = true
    ) async throws -> Entry {
        let profile = key.identity.profileID
        let updatedAt = session.lastUpdatedAt
        if let entry, entry.messageCount == session.messageCount, let tail = entry.tail,
            (advancesFailureSearch && entry.failureOffset != nil)
                || now().timeIntervalSince(entry.readAt) < Self.maximumReuse,
            try await newestRow(session: session, profileID: profile) == tail
        {
            var projection = entry.projection
            var failureOffset = entry.failureOffset
            if advancesFailureSearch, let offset = failureOffset,
                let page = try? await historyPage(
                    session: session, profileID: profile, limit: pageLimit, offset: offset),
                let evidence = try? await summarize(page, after: key.seenAt, through: key.cutoff, failuresOnly: true)
            {
                projection.hasUnseenFailedTurn = evidence.projection.hasUnseenFailedTurn
                let hasMore = page.isPaginated && page.returned >= pageLimit
                failureOffset =
                    hasMore && !evidence.reachedSeen && !projection.hasUnseenFailedTurn
                    ? offset + page.returned : nil
            }
            try Task.checkCancellation()
            return Entry(
                projection: projection, tail: tail, updatedAt: updatedAt, messageCount: session.messageCount,
                expiresAt: now().addingTimeInterval(Self.freshFor), readAt: entry.readAt, failureOffset: failureOffset)
        }
        let read = try await read(session: session, profileID: profile, after: key.seenAt, through: key.cutoff)
        let readAt = now()
        return Entry(
            projection: read.projection, tail: read.tail, updatedAt: updatedAt, messageCount: session.messageCount,
            expiresAt: readAt.addingTimeInterval(Self.freshFor), readAt: readAt, failureOffset: read.failureOffset)
    }

    private var pageLimit: Int { TranscriptHistoryPaging.maximumPageRowLimit }

    private func historyPage(session: HermesSession, profileID: String?, limit: Int, offset: Int) async throws
        -> TranscriptHistoryPaging.Page
    {
        guard
            let path = TranscriptHistoryPaging.pagePath(
                sessionID: session.id, profileID: profileID, limit: limit, offset: offset, inlineImages: false),
            let page = TranscriptHistoryPaging.page(from: try await client.fetchHTTP(path))
        else { throw HermesGateway.GatewayError.malformedResponse }
        try Task.checkCancellation()
        return page
    }

    private func newestRow(session: HermesSession, profileID: String?) async throws -> Tail? {
        let page = try await historyPage(session: session, profileID: profileID, limit: 1, offset: 0)
        return await Self.tail(of: UncheckedTranscriptValue(value: page.rows.last))
    }

    nonisolated private static func tail(of input: UncheckedTranscriptValue<[String: Any]?>) async -> Tail? {
        guard let row = input.value, let id = (row["id"] as? NSNumber)?.intValue,
            let timestamp = (row["timestamp"] as? NSNumber)?.doubleValue,
            JSONSerialization.isValidJSONObject(row),
            let fingerprint = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
        else { return nil }
        return Tail(rowID: id, timestamp: timestamp, fingerprint: SHA256.hash(data: fingerprint))
    }

    private struct PageEvidence: Sendable {
        let projection: Projection
        let reachedSeen: Bool
        let containsPrompt: Bool
        let tail: Tail?
    }

    private func summarize(
        _ page: TranscriptHistoryPaging.Page, uniqueRows: [[String: Any]]? = nil, after seenAt: Date,
        through cutoff: Date?, failuresOnly: Bool = false, captureTail: Bool = false
    ) async throws -> PageEvidence {
        let input = UncheckedTranscriptValue(value: (all: page.rows, unique: uniqueRows ?? page.rows))
        let worker = Task.detached(priority: cutoff == nil ? .utility : .userInitiated) {
            let times = try input.value.all.map { row in
                try Task.checkCancellation()
                guard let time = (row["timestamp"] as? NSNumber)?.doubleValue, time.isFinite else {
                    throw HermesGateway.GatewayError.malformedResponse
                }
                return time
            }
            let rows =
                failuresOnly
                ? input.value.unique.filter { $0["display_kind"] as? String == "failed_turn" }
                : input.value.unique
            let projected = TranscriptHistoryPaging.displayRows(
                fromStoredRows: rows, cancelOnTask: true, includeActivity: false)
            let transcript =
                failuresOnly
                ? RestoredTranscript(messages: [])
                : DockModel.parseMessages(projected, cancelOnTask: true)
            try Task.checkCancellation()
            var projection = Self.projectTranscript(transcript, after: seenAt, through: cutoff)
            projection.hasUnseenFailedTurn = SessionFailureWarningPolicy.hasUnseenFailure(
                in: projected, after: seenAt, through: cutoff)
            let containsPrompt = transcript.messages.contains { message in
                message.role == .user && message.timestamp > seenAt
                    && (cutoff.map { message.timestamp <= $0 } ?? true)
            }
            let tail = captureTail ? await Self.tail(of: UncheckedTranscriptValue(value: input.value.all.last)) : nil
            return PageEvidence(
                projection: projection, reachedSeen: times.allSatisfy { $0 <= seenAt.timeIntervalSince1970 },
                containsPrompt: containsPrompt, tail: tail)
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    private func read(session: HermesSession, profileID: String?, after seenAt: Date, through cutoff: Date?)
        async throws -> Read
    {
        var cursor = TranscriptHistoryCursor(storageSessionID: session.id, profileID: profileID)
        var count = 0
        var firstID: Int?
        var foundFailure = false
        var tail: Tail?
        for index in 0..<TranscriptHistoryPaging.maximumPagesPerLoad {
            let page = try await historyPage(
                session: session, profileID: profileID, limit: pageLimit, offset: cursor.nextOffset)
            let rows = TranscriptHistoryPaging.advance(&cursor, with: page, limit: pageLimit)
            let evidence = try await summarize(
                page, uniqueRows: rows, after: seenAt, through: cutoff, captureTail: index == 0)
            if index == 0 { tail = evidence.tail }
            foundFailure = foundFailure || evidence.projection.hasUnseenFailedTurn
            count += evidence.projection.count
            if evidence.projection.count > 0 { firstID = evidence.projection.firstRowID }

            let reachedEnd = !cursor.hasMore || evidence.reachedSeen
            // The newest visible prompt proves the count. An older unseen failure
            // still matters to the badge, so continue its scan in bounded follow-up polls.
            if reachedEnd || evidence.containsPrompt {
                let failureOffset = cutoff == nil && !reachedEnd && !foundFailure ? cursor.nextOffset : nil
                return Read(
                    projection: Projection(count: count, firstRowID: firstID, hasUnseenFailedTurn: foundFailure),
                    tail: tail, failureOffset: failureOffset)
            }
        }
        throw HistoryError.unreadBoundaryUnavailable
    }

}

struct SessionUnreadReplyContext {
    let replies: SessionUnreadReplies
    let profileID: String?
}

private struct SessionUnreadRepliesKey: EnvironmentKey {
    static let defaultValue: SessionUnreadReplyContext? = nil
}

extension EnvironmentValues {
    var sessionUnreadReplies: SessionUnreadReplyContext? {
        get { self[SessionUnreadRepliesKey.self] }
        set { self[SessionUnreadRepliesKey.self] = newValue }
    }
}

/// Red count pill shared by session rows and the chats rail button.
struct UnreadCountPill: View {
    let label: String
    /// Least height (and width, so one digit is a disc); nil sizes to the text.
    var markSize: CGFloat? = nil
    @Environment(\.dockWorkspaceScale) private var scale

    var body: some View {
        let metrics = DockPillMetrics(compact: true)
        let horizontal = DockWorkspaceScale.spacing(metrics.horizontal, scale: scale)
        let vertical = DockWorkspaceScale.spacing(metrics.vertical, scale: scale)
        Text(label)
            .monospacedDigit()
            .frame(
                minWidth: markSize.map { max(0, $0 - 2 * horizontal) },
                minHeight: markSize.map { max(0, $0 - 2 * vertical) }
            )
            .foregroundStyle(DockAccentColor.unreadBadgeText)
            .dockPill(tint: DockAccentColor.unreadBadgeFill, solid: true, compact: true)
            .fixedSize()
    }
}

struct SessionUnreadReplyBadge: View {
    let session: HermesSession
    var showUnavailable = true
    var hasKnownFailure = false
    enum Layout {
        case inline, leadingSlot

        func showsCount(hasFailure: Bool) -> Bool {
            self == .inline || !hasFailure
        }
    }

    var layout: Layout = .inline
    @Environment(\.sessionUnreadReplies) private var replies
    @Environment(\.dockHostVisible) private var hostVisible
    var seenStore = SidebarSessionSeenStore.shared
    @State private var result: CountState?
    @State private var lastRead: Read?
    @State private var seenRevision = 0

    private enum CountState: Equatable {
        case loaded(SessionUnreadReplies.Projection)
        case unavailable
    }

    private struct Read: Hashable {
        let identity: ProfileScopedID
        let updatedAt: Date?
        let fallbackStartedAt: Date?
        let messageCount: Int
        let seenAt: Date?
        let baselined: Bool
        let isWorking: Bool
        let hasUnreadUpdate: Bool
    }

    var body: some View {
        let _ = seenRevision
        let profileID = session.profileID ?? replies?.profileID
        let read = Read(
            identity: ProfileScopedID(profileID: profileID, resourceID: session.id),
            updatedAt: session.updatedAt, fallbackStartedAt: session.updatedAt == nil ? session.startedAt : nil,
            messageCount: session.messageCount,
            seenAt: seenStore.seenAt(profileID: profileID, sessionID: session.id),
            baselined: seenStore.isBaselined(profileID: profileID), isWorking: session.isWorking,
            hasUnreadUpdate: session.hasUnreadUpdate)
        let showsFailure = !session.isWorking && (hasKnownFailure || loadedFailure)
        HStack(spacing: 4) {
            if showsFailure {
                SessionFailureWarning()
            }
            if layout.showsCount(hasFailure: showsFailure) {
                countBadge
            }
        }
        .fixedSize()
        .onReceive(seenStore.changes(profileID: profileID, sessionID: session.id)) { _ in
            seenRevision &+= 1
        }
        .task(id: hostVisible ? read : nil) {
            guard hostVisible else { return }
            if lastRead?.identity != read.identity || lastRead?.seenAt != read.seenAt
                || lastRead?.baselined != read.baselined
            {
                result = nil
            }
            lastRead = read
            guard let replies, read.seenAt != nil || read.baselined else { return }
            while !Task.isCancelled {
                let delay = await refreshBadge(read, from: replies.replies)
                do { try await Task.sleep(for: delay) } catch { return }
            }
        }
    }

    private func refreshBadge(_ read: Read, from replies: SessionUnreadReplies) async -> Duration {
        do {
            let badge = try await replies.projectBadge(
                session: session, profileID: read.identity.profileID, after: read.seenAt ?? .distantPast)
            try Task.checkCancellation()
            let next = CountState.loaded(badge.projection)
            if result != next { result = next }
            return badge.refreshAfter
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled && result != .unavailable { result = .unavailable }
        }
        return SessionUnreadReplies.badgeRetryInterval
    }

    @ViewBuilder
    private var countBadge: some View {
        switch result {
        case .loaded(let projection) where projection.count > 0:
            let label = "\(projection.count) unread AI \(projection.count == 1 ? "response" : "responses")"
            UnreadCountPill(
                label: projection.count > 99 ? "99+" : "\(projection.count)",
                markSize: DockSidebarListMetrics.statusMark
            )
            .accessibilityLabel(label)
            .reportSessionStatusLabel(label)
        case .unavailable where showUnavailable:
            Text("?")
                .dockFont(.compactStatus, weight: .semibold)
                .foregroundStyle(Color.dockPrimaryText)
                .dockPill(tint: .dockSecondaryText, compact: true)
                .fixedSize()
                .accessibilityLabel("Unread response count unavailable")
                .help("Could not read the unread AI response count")
        default:
            EmptyView()
        }
    }

    private var loadedFailure: Bool {
        if case .loaded(let projection) = result { return projection.hasUnseenFailedTurn }
        return false
    }
}

/// The sidebar row's status slot: a spinner or attention glyph while a turn needs
/// watching, otherwise the unread reply count. Split tabs reuse it so both agree.
struct SidebarSessionStatusIndicator: View {
    let session: HermesSession
    let status: SidebarSessionStatus

    var body: some View {
        if status.allowsUnreadCount {
            SessionUnreadReplyBadge(
                session: session, showUnavailable: status == .unreadComplete, layout: .leadingSlot)
        } else if let state = status.activityState {
            DockActivityIndicator(state: state, role: .status, unreadDot: true)
                .accessibilityLabel(status.label)
        }
    }
}
