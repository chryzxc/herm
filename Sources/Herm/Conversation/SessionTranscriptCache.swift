import AppKit
import Foundation

/// A disposable projection of a transcript that Hermes has already returned.
struct SessionTranscriptPreview {
    struct ReadCoverage {
        let updatedAt: Date
        let latestRowAt: Date
    }

    let messages: [ChatMessage]
    let rowIDs: [Int: UUID]
    let references: [UUID: StoredMessageReference]
    // A background read does not establish that this chat has been opened before.
    var isPreloaded = false
    var isRunningPreview = false
    var readCoverage: ReadCoverage?
    let navigator = MessageNavigatorSnapshot(items: [])
}

enum SessionTranscriptLoadState: Equatable {
    case ready
    case loading
    case refreshing
    case failed(String)

    var allowsActions: Bool {
        if case .ready = self { return true }
        return false
    }

    var statusText: String? {
        switch self {
        case .ready: nil
        case .loading: "Loading…"
        case .refreshing: "Refreshing…"
        case .failed: "Not current"
        }
    }

    var failureMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }
}

@MainActor
final class SessionTranscriptCache {
    struct BotPreviewSource: Equatable, Sendable {
        let owner: UUID
        let sessionID: String
        let epoch: UInt64
        let revision: UInt64
    }

    private final class Entry {
        let id = UUID()
        let preview: SessionTranscriptPreview
        let cost: Int
        var activity: Activity?
        var botSource: BotPreviewSource?
        var botPreview: SessionTranscriptPreview?
        var botWork: Task<Void, Never>?

        init(preview: SessionTranscriptPreview, cost: Int) {
            self.preview = preview
            self.cost = cost
        }
    }

    nonisolated static let messageLimit = 36
    private let maximumEntries = 8
    private let maximumCost = 16 * 1024 * 1024
    private var entries: [String: Entry] = [:]
    private var rejected: [String: Activity] = [:]
    private var order: [String] = []
    private var totalCost = 0
    private struct PageKey: Hashable {
        let client: ObjectIdentifier
        let path: String
    }
    let externalReads = ExternalTranscriptReads()
    private let botReads = ExternalTranscriptReads(lifetime: .seconds(5))
    private final class PageFlight {
        let id: UUID
        let task: Task<UncheckedTranscriptValue<[String: Any]>, Error>
        var invalidated = false
        var readers = 1

        init(id: UUID, task: Task<UncheckedTranscriptValue<[String: Any]>, Error>) {
            self.id = id
            self.task = task
        }
    }
    private var warmingPages: [PageKey: PageFlight] = [:]
    private var preloadTokens: [String: Set<UUID>] = [:]
    private(set) var foregroundReads = 0

    func beginForegroundRead() { foregroundReads += 1 }
    func endForegroundRead() { foregroundReads -= 1 }

    /// Background gateway reads yield to chat opens and history refills across panes.
    func waitForBackgroundReadWindow() async -> Bool {
        while await DockScrollActivity.waitForInputIdle() {
            guard foregroundReads > 0 else { return true }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
        }
        return false
    }

    func readBotActivity(
        _ path: String, client: HermesRPCClientProtocol, project: @escaping ([String: Any]) -> [String: Any]
    ) async throws -> [String: Any] {
        guard await waitForBackgroundReadWindow() else { throw CancellationError() }
        return try await botReads.fetch(path, client: client, project: project)
    }

    func warmFirstPage(path: String, client: HermesRPCClientProtocol) async throws -> [String: Any] {
        let key = PageKey(client: ObjectIdentifier(client), path: path)
        if let pending = warmingPages[key] {
            HermPerformanceRecorder.mark("preload.shared")
            pending.readers += 1
            defer { releasePage(pending, for: key) }
            let value = try await pending.task.value.value
            guard !pending.invalidated else { throw CancellationError() }
            return value
        }
        let task = Task(priority: .utility) { UncheckedTranscriptValue(value: try await client.fetchHTTP(path)) }
        let flight = PageFlight(id: UUID(), task: task)
        warmingPages[key] = flight
        defer { releasePage(flight, for: key) }
        // The shared read may still have a foreground reader if warm-up is cancelled.
        let value = try await task.value.value
        guard !flight.invalidated else { throw CancellationError() }
        return value
    }

    func firstPage(path: String, client: HermesRPCClientProtocol) async throws -> [String: Any] {
        let key = PageKey(client: ObjectIdentifier(client), path: path)
        if let pending = warmingPages[key] {
            pending.readers += 1
            defer { releasePage(pending, for: key) }
            do {
                let value = try await pending.task.value.value
                if !pending.invalidated {
                    HermPerformanceRecorder.mark("preload.reused")
                    return value
                }
            } catch {
                try Task.checkCancellation()
                // A failed speculative request must not prevent a foreground retry.
            }
        }
        return try await client.fetchHTTP(path)
    }

    private func releasePage(_ flight: PageFlight, for key: PageKey) {
        flight.readers -= 1
        if flight.readers == 0, warmingPages[key]?.id == flight.id { warmingPages[key] = nil }
    }

    func beginPreload(for key: String) -> UUID {
        let token = UUID()
        preloadTokens[key, default: []].insert(token)
        return token
    }

    func isCurrentPreload(_ token: UUID, for key: String) -> Bool {
        preloadTokens[key]?.contains(token) == true
    }

    func endPreload(_ token: UUID, for key: String) {
        preloadTokens[key]?.remove(token)
        if preloadTokens[key]?.isEmpty == true { preloadTokens[key] = nil }
    }

    func invalidate(_ key: String, path: String?, client: HermesRPCClientProtocol) {
        remove(key)
        preloadTokens[key] = nil
        if let path {
            let page = PageKey(client: ObjectIdentifier(client), path: path)
            warmingPages.removeValue(forKey: page)?.invalidated = true
        }
    }

    var hasPreloadCapacity: Bool { entries.count < maximumEntries && totalCost < maximumCost }

    func contains(_ key: String) -> Bool { entries[key] != nil }

    func value(for key: String) -> SessionTranscriptPreview? {
        guard let entry = entries[key] else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return entry.preview
    }

    func openingValue(for key: String, botSource: BotPreviewSource) -> SessionTranscriptPreview? {
        guard let preview = value(for: key), let entry = entries[key] else { return nil }
        if preview.isPreloaded { HermPerformanceRecorder.mark("preload.opened") }
        return entry.botSource == botSource ? entry.botPreview ?? preview : preview
    }

    func entryID(for key: String) -> UUID? { entries[key]?.id }

    func hasPreparedBotPreview(for key: String, entryID: UUID, source: BotPreviewSource) -> Bool {
        guard let entry = entries[key] else { return false }
        return entry.id == entryID && entry.botSource == source && entry.botPreview != nil
    }

    func botPreviewKeys(owner: UUID, sessionID: String?) -> [(key: String, sessionID: String)] {
        entries.compactMap { key, entry in
            guard let source = entry.botSource, source.owner == owner,
                sessionID == nil || source.sessionID == sessionID
            else { return nil }
            return (key, source.sessionID)
        }
    }

    @discardableResult
    func prepareBotPreview(
        for key: String, source: BotPreviewSource, records: [BotActivityRecord]
    ) -> Task<Void, Never>? {
        guard let entry = entries[key] else { return nil }
        if entry.botSource == source { return entry.botWork }
        entry.botWork?.cancel()
        entry.botSource = source
        entry.botWork = nil
        entry.botPreview = nil
        guard !records.isEmpty else { return nil }
        let base = UncheckedTranscriptValue(value: entry.preview)
        let task = Task { [weak entry] in
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .utility) {
                UncheckedTranscriptValue(
                    value: Self.mergeBotPreview(base.value, sessionID: source.sessionID, records: records))
            }
            let result = await withTaskCancellationHandler {
                await worker.value.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, let entry, entry.botSource == source else { return }
            entry.botPreview = result
            entry.botWork = nil
        }
        entry.botWork = task
        return task
    }

    private nonisolated static func mergeBotPreview(
        _ preview: SessionTranscriptPreview, sessionID: String, records: [BotActivityRecord]
    ) -> SessionTranscriptPreview {
        let recent = BotTranscriptProjection.previewRecords(records, limit: messageLimit)
        guard !recent.isEmpty else { return preview }
        let merged = BotTranscriptProjection.merge(preview.messages, sessionIDs: [sessionID], records: recent)
        let tail = Array(merged.suffix(messageLimit))
        let ids = Set(tail.map(\.id))
        return SessionTranscriptPreview(
            messages: tail, rowIDs: preview.rowIDs.filter { ids.contains($0.value) },
            references: preview.references.filter { ids.contains($0.key) },
            isPreloaded: preview.isPreloaded, readCoverage: preview.readCoverage)
    }

    func store(_ restored: RestoredTranscript, references: [UUID: StoredMessageReference], for key: String) {
        remove(key)
        guard let entry = makeEntry(restored, references: references) else { return }
        insert(entry, for: key)
    }

    /// Replaces the entry only when the new transcript is cacheable; otherwise the existing one stays.
    func refresh(_ restored: RestoredTranscript, references: [UUID: StoredMessageReference], for key: String) {
        guard let entry = makeEntry(restored, references: references) else { return }
        remove(key)
        insert(entry, for: key)
    }

    private struct Activity {
        let updated: Date?
        let working: Bool
        var pinned: Bool
        let count: Int
        let unread: Bool
        let fetched = ContinuousClock.now

        init(_ session: HermesSession) {
            updated = session.lastUpdatedAt
            working = session.isWorking
            pinned = session.isPinned
            count = session.messageCount
            unread = session.hasUnreadUpdate
        }
    }

    // A full cache should follow recents without rotating through the entire sidebar.
    // Only speculative, idle entries can lose a slot. Ties keep the existing preview.
    private func replacement(for session: HermesSession) -> String? {
        var oldest: (key: String, rank: (Int, Date))?
        for key in order {
            guard let entry = entries[key], entry.preview.isPreloaded,
                let activity = entry.activity, !activity.working
            else { continue }
            let rank = (activity.pinned ? 1 : 0, activity.updated ?? Date.distantPast)
            if let oldest, oldest.rank <= rank { continue }
            oldest = (key, rank)
        }
        guard let oldest else { return nil }
        let rank = (session.isPinned ? 1 : 0, session.lastUpdatedAt ?? Date.distantPast)
        return session.isWorking || rank > oldest.rank ? oldest.key : nil
    }

    func needsPreload(_ session: HermesSession, for key: String) -> Bool {
        if let last = rejected[key], last.updated == session.lastUpdatedAt, last.count == session.messageCount,
            last.working == session.isWorking, last.unread == session.hasUnreadUpdate,
            last.fetched.duration(to: .now) < .seconds(session.isWorking ? 5 : 60)
        {
            HermPerformanceRecorder.mark("preload.suppressed")
            return false
        }
        guard let entry = entries[key] else {
            return hasPreloadCapacity || (entries.count >= maximumEntries && replacement(for: session) != nil)
        }
        entry.activity?.pinned = session.isPinned
        guard let last = entry.activity else {
            return session.isWorking || session.hasUnreadUpdate
                || (session.lastUpdatedAt ?? .distantPast) > (entry.preview.messages.last?.timestamp ?? .distantFuture)
        }
        if let updated = last.updated, let incoming = session.lastUpdatedAt, incoming < updated { return false }
        if last.working != session.isWorking { return true }
        if session.isWorking { return last.fetched.duration(to: .now) >= .seconds(5) }
        return (session.lastUpdatedAt ?? .distantPast) > (last.updated ?? .distantPast)
            || session.messageCount > last.count || (session.hasUnreadUpdate && !last.unread)
    }

    /// Reuse stored row identities so measured heights and reading anchors survive a refresh.
    private func refreshedEntry(
        _ restored: RestoredTranscript, references: [UUID: StoredMessageReference],
        previous: SessionTranscriptPreview?, readCoverage: SessionTranscriptPreview.ReadCoverage?
    ) -> Entry? {
        guard let previous else {
            return makeEntry(restored, references: references, isPreloaded: true, readCoverage: readCoverage)
        }
        let stable = DockModel.keepingMessageIDs(
            restored, previous: previous.rowIDs, previousMessages: previous.messages)
        var remapped: [UUID: StoredMessageReference] = [:]
        for (original, current) in zip(restored.messages, stable.messages) {
            remapped[current.id] = references[original.id]
        }
        // Reuse cached image references only for a matching stored row.
        let previousImages = Dictionary(
            previous.messages.filter { !$0.restoredImageURLs.isEmpty }.map { ($0.id, $0.restoredImageURLs) },
            uniquingKeysWith: { first, _ in first })
        let storedIDs = Set(stable.rowIDs.values)
        let messages = stable.messages.map { message in
            guard storedIDs.contains(message.id), !message.hasImages, let urls = previousImages[message.id]
            else { return message }
            var message = message
            message.restoredImageURLs = urls
            return message
        }
        return makeEntry(
            RestoredTranscript(messages: messages, rowIDs: stable.rowIDs), references: remapped,
            isPreloaded: previous.isPreloaded, readCoverage: readCoverage)
    }

    private func catchesUp(_ incoming: SessionTranscriptPreview, to previous: SessionTranscriptPreview) -> Bool {
        let oldRow = previous.rowIDs.keys.max()
        if let oldRow, (incoming.rowIDs.keys.max() ?? -1) < oldRow { return false }
        guard let last = previous.messages.last else { return true }
        if let oldRow, previous.rowIDs[oldRow] == last.id {
            guard let updated = incoming.messages.first(where: { $0.id == last.id }) else {
                return (incoming.rowIDs.keys.max() ?? -1) > oldRow
            }
            return updated.role == last.role && updated.text.hasPrefix(last.text)
        }
        // An unsaved streaming row has no storage ID. Never replace it with an older partial reply.
        guard !previous.isPreloaded else { return true }
        let boundary = oldRow.flatMap { incoming.rowIDs[$0] }
        for message in incoming.messages.reversed() {
            if message.id == boundary { break }
            if message.role == last.role && message.text.hasPrefix(last.text) { return true }
        }
        return false
    }

    func preload(
        _ restored: RestoredTranscript, references: [UUID: StoredMessageReference], for key: String,
        readCoverage: SessionTranscriptPreview.ReadCoverage?, session: HermesSession,
        replacing expectedID: UUID?
    ) {
        let previous = entries[key]
        guard previous?.id == expectedID else { return }
        guard !restored.messages.isEmpty,
            let entry = refreshedEntry(
                restored, references: references, previous: previous?.preview, readCoverage: readCoverage)
        else {
            // Never suppress foreground reads, transport retries or a newer revision.
            if rejected.count >= maximumEntries * 4,
                let oldest = rejected.min(by: { $0.value.fetched < $1.value.fetched })
            {
                rejected[oldest.key] = nil
            }
            rejected[key] = Activity(session)
            HermPerformanceRecorder.mark("preload.rejected")
            return
        }
        entry.activity = Activity(session)
        if let previous, !catchesUp(entry.preview, to: previous.preview) {
            previous.activity = entry.activity
            return
        }
        var victim = key
        if previous == nil, entries.count >= maximumEntries {
            // A foreground open may have changed the cache during the read.
            guard let idle = replacement(for: session) else { return }
            victim = idle
        }
        guard totalCost - (entries[victim]?.cost ?? 0) + entry.cost <= maximumCost else { return }
        remove(victim)
        insert(entry, for: key)
        HermPerformanceRecorder.mark("preload.admitted")
        HermPerformanceRecorder.mark("preload.previewBytes", count: entry.cost)
    }

    private func makeEntry(
        _ restored: RestoredTranscript, references: [UUID: StoredMessageReference], isPreloaded: Bool = false,
        readCoverage: SessionTranscriptPreview.ReadCoverage? = nil
    ) -> Entry? {
        let messages = Array(restored.messages.suffix(Self.messageLimit))
        let ids = Set(messages.map(\.id))
        let cost = messages.reduce(0) { total, message in
            total + message.text.utf8.count
                + message.activity.reduce(0) { sum, call in
                    sum + call.input.utf8.count + call.context.utf8.count + (call.result?.utf8.count ?? 0)
                        + (call.diffPreview?.utf8.count ?? 0)
                        + (call.args?.reduce(0) { $0 + $1.key.utf8.count + $1.value.utf8.count } ?? 0)
                }
        }
        guard messages.allSatisfy({ $0.images.isEmpty && !$0.isError }),
            messages.allSatisfy({ $0.restoredImageURLs.allSatisfy(\.isFileURL) }), cost <= maximumCost
        else {
            return nil
        }
        let preview = SessionTranscriptPreview(
            messages: messages,
            rowIDs: restored.rowIDs.filter { ids.contains($0.value) },
            references: Dictionary(uniqueKeysWithValues: ids.compactMap { id in references[id].map { (id, $0) } }),
            isPreloaded: isPreloaded,
            readCoverage: readCoverage)
        return Entry(preview: preview, cost: cost)
    }

    private func insert(_ entry: Entry, for key: String) {
        rejected[key] = nil
        entries[key] = entry
        order.append(key)
        totalCost += entry.cost
        while order.count > maximumEntries || totalCost > maximumCost {
            guard let oldest = order.first else { break }
            remove(oldest)
        }
    }

    func remove(_ key: String) {
        rejected[key] = nil
        if let entry = entries.removeValue(forKey: key) {
            entry.botWork?.cancel()
            totalCost -= entry.cost
        }
        order.removeAll { $0 == key }
    }

    func removeAll() {
        rejected.removeAll()
        preloadTokens.removeAll()
        for flight in warmingPages.values { flight.invalidated = true }
        warmingPages.removeAll()
        for entry in entries.values { entry.botWork?.cancel() }
        entries.removeAll()
        order.removeAll()
        totalCost = 0
    }
}

extension DockModel {
    private func botPreviewSource(_ sessionID: String) -> SessionTranscriptCache.BotPreviewSource {
        .init(
            owner: botPreviewOwner, sessionID: sessionID, epoch: botActivityArchiveEpoch,
            revision: botActivityIndex.revisions[sessionID, default: 0])
    }

    @discardableResult
    func prepareBotPreview(for key: String, sessionID: String) -> Task<Void, Never>? {
        sessionTranscriptCache.prepareBotPreview(
            for: key, source: botPreviewSource(sessionID), records: botActivityBySessionID[sessionID] ?? [])
    }

    func refreshCachedBotPreviews(sessionID: String? = nil) {
        for (key, ownerSessionID) in sessionTranscriptCache.botPreviewKeys(owner: botPreviewOwner, sessionID: sessionID)
        {
            prepareBotPreview(for: key, sessionID: ownerSessionID)
        }
    }

    /// A preload contains Hermes rows. A bot may also have finished since the last visit.
    func openingPreview(for key: String, session: HermesSession, seenAt: Date?) -> SessionTranscriptPreview? {
        guard var preview = sessionTranscriptCache.openingValue(for: key, botSource: botPreviewSource(session.id))
        else { return nil }
        preview.isRunningPreview = session.isWorking
        if let coverage = preview.readCoverage {
            if coverage.updatedAt != session.lastUpdatedAt
                || seenAt.map({ $0 >= max(coverage.updatedAt, coverage.latestRowAt) }) != true
                || session.isWorking || session.hasUnreadUpdate
            {
                preview.readCoverage = nil
            }
        }
        return preview
    }

    func finishOpeningBotPreview(
        for key: String, entryID: UUID?, session: HermesSession, seenAt: Date?, generation: Int
    ) async {
        guard let entryID else { return }
        while !Task.isCancelled, sessionResumeGeneration == generation,
            sessionTranscriptCache.entryID(for: key) == entryID, let visible = sessionTranscriptPreview
        {
            let source = botPreviewSource(session.id)
            await prepareBotPreview(for: key, sessionID: session.id)?.value
            guard !Task.isCancelled, sessionResumeGeneration == generation, sessionTranscriptPreview != nil else {
                return
            }
            if source != botPreviewSource(session.id) { continue }
            if sessionTranscriptCache.hasPreparedBotPreview(for: key, entryID: entryID, source: source),
                let prepared = openingPreview(for: key, session: session, seenAt: seenAt),
                prepared.messages != visible.messages
            {
                sessionTranscriptPreview = prepared
            }
            return
        }
    }

    func recordSessionSwitch(
        _ stage: String, startedAt: UInt64, extra: String = "", generation: Int? = nil, token: String? = nil
    ) {
        let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - startedAt) / 1_000_000
        HermPerformanceRecorder.recordSessionOpen(stage: stage, milliseconds: milliseconds)
        DebugLog.writePerformance(
            "session_switch token=\(token ?? sessionSwitchToken) generation=\(generation ?? sessionResumeGeneration) stage=\(stage) ms=\(milliseconds) \(extra)"
        )
    }

    func recordSessionSwitchLayout() {
        guard sessionSwitchStartedAt != 0 else { return }
        if sessionTranscriptPreview != nil {
            guard !sessionSwitchCachedLayoutRecorded else { return }
            sessionSwitchCachedLayoutRecorded = true
            recordSessionSwitch("cached_layout", startedAt: sessionSwitchStartedAt)
        } else if sessionActionsReady {
            guard !sessionSwitchFreshLayoutRecorded else { return }
            sessionSwitchFreshLayoutRecorded = true
            recordSessionSwitch("fresh_layout", startedAt: sessionSwitchStartedAt)
        }
    }
}
