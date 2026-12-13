import Foundation

/// Page-owned work: cancellation stops queued sessions and discards partial results.
enum ArtifactIndexLoader {
    struct SessionProgress: Sendable {
        let sessionID: String
        let profileID: String?
        let records: [ArtifactRecord]
        let pagesRead: Int
    }
    typealias ProgressHandler = @MainActor @Sendable (SessionProgress) -> Void

    struct SessionResult: Sendable {
        let sessionID: String
        let profileID: String?
        let records: [ArtifactRecord]
        let error: String?
        var newest: ArtifactService.RowMarker? = nil
    }

    struct CachedSession: Sendable {
        let session: HermesSession
        let records: [ArtifactRecord]
        var newest: ArtifactService.RowMarker? = nil

        func matches(_ current: HermesSession) -> Bool {
            session.scopedID == current.scopedID && current.lastUpdatedAt != nil
                && session.lastUpdatedAt == current.lastUpdatedAt && session.messageCount == current.messageCount
                && session.displayTitle == current.displayTitle
        }
    }

    @MainActor
    static func load(
        sessions: [HermesSession],
        cache: [ProfileScopedID: CachedSession] = [:],
        index: ArtifactIndexStore? = nil,
        owner: ObjectIdentifier? = nil,
        force: Bool = false,
        invalidatedSessions: Set<ProfileScopedID> = [],
        appendingTo previous: CachedSession? = nil,
        onSession: @MainActor (SessionResult) -> Void = { _ in },
        onProgress: @escaping ProgressHandler = { _ in },
        messages: @escaping @MainActor @Sendable (HermesSession, Int) async throws -> [String: Any]
    ) async -> [SessionResult] {
        await withTaskGroup(of: SessionResult.self) { group in
            var remaining = sessions.makeIterator()
            func add(_ session: HermesSession) {
                let force = force || invalidatedSessions.contains(session.scopedID)
                // A rail's count describes loaded display rows. The saved tail below verifies an append.
                let previous =
                    force
                    ? nil
                    : previous.flatMap { old in
                        old.session.scopedID == session.scopedID && old.session.displayTitle == session.displayTitle
                            && (session.lastUpdatedAt ?? .distantPast) >= (old.session.lastUpdatedAt ?? .distantPast)
                            ? old : nil
                    }
                group.addTask {
                    if let index, let owner {
                        return await index.load(owner: owner, session: session, force: force, onProgress: onProgress) {
                            progress in
                            await loadSession(
                                session, cached: force ? nil : cache[session.scopedID], previous: previous,
                                onProgress: progress, messages: messages)
                        }
                    }
                    return await loadSession(
                        session, cached: force ? nil : cache[session.scopedID], previous: previous,
                        onProgress: onProgress, messages: messages)
                }
            }
            for _ in 0..<4 {
                guard !Task.isCancelled, let session = remaining.next() else { break }
                add(session)
            }
            var results: [SessionResult] = []
            while let result = await group.next() {
                guard !Task.isCancelled else {
                    group.cancelAll()
                    return []
                }
                results.append(result)
                onSession(result)
                if let session = remaining.next() { add(session) }
            }
            return results
        }
    }

    @MainActor
    private static func loadSession(
        _ session: HermesSession,
        cached: CachedSession?,
        previous: CachedSession?,
        onProgress: ProgressHandler,
        messages: @MainActor @Sendable (HermesSession, Int) async throws -> [String: Any]
    ) async -> SessionResult {
        do {
            try Task.checkCancellation()
            if let cached, cached.matches(session) {
                return SessionResult(
                    sessionID: session.id, profileID: session.profileID, records: cached.records, error: nil,
                    newest: cached.newest)
            }
            var found: [String: ArtifactRecord] = [:]
            var offset = 0
            var pagesRead = 0
            var newest: ArtifactService.RowMarker?
            while true {
                try Task.checkCancellation()
                let page = try await messages(session, offset)
                let extracted = try await ArtifactService.extractPageInBackground(
                    session: session, page: page, previousTail: previous?.newest, capturesNewest: pagesRead == 0)
                if pagesRead == 0 { newest = extracted.newest }
                // Later pages are older, so repeated outputs retain their first citation.
                for record in extracted.records {
                    found[record.id] = record
                }
                if extracted.reachedPreviousTail, let previous {
                    // The verified older citation still wins over a new reference to the same output.
                    for record in previous.records { found[record.id] = record }
                }
                pagesRead += 1
                onProgress(
                    .init(
                        sessionID: session.id, profileID: session.profileID,
                        records: Array(found.values), pagesRead: pagesRead))
                guard extracted.hasMore, !extracted.reachedPreviousTail else { break }
                offset += extracted.messageCount
            }
            return SessionResult(
                sessionID: session.id, profileID: session.profileID, records: Array(found.values), error: nil,
                newest: newest)
        } catch {
            return SessionResult(
                sessionID: session.id, profileID: session.profileID, records: [],
                error: HermesDiagnosticsService.safeSummary(error.localizedDescription))
        }
    }
}
