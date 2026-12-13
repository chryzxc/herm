import Foundation

@MainActor
final class ArtifactIndexProgressPublisher {
    struct Update: Sendable {
        let records: [ArtifactRecord]
        let isComplete: Bool
    }

    struct FinalIndex: Sendable {
        let snapshot: RichArtifactIndex.Snapshot
        let cache: [ProfileScopedID: ArtifactIndexLoader.CachedSession]
        let failedSessionCount: Int
        let allFailed: Bool
        let lastFailure: String?
        let bookmarks: [RichArtifactBookmark]
    }

    typealias Prepare =
        @Sendable (RichArtifactIndex.Snapshot, [ProfileScopedID: Update]) async -> RichArtifactIndex.Snapshot?

    private var base: RichArtifactIndex.Snapshot
    private let commit: @MainActor (RichArtifactIndex.Snapshot) -> Void
    private var pending: [ProfileScopedID: Update] = [:]
    private(set) var partialRecords: [ProfileScopedID: [ArtifactRecord]] = [:]
    private var isStopped = false
    private let wakes: AsyncStream<Void>
    private let wake: AsyncStream<Void>.Continuation

    init(base: RichArtifactIndex.Snapshot, commit: @escaping @MainActor (RichArtifactIndex.Snapshot) -> Void) {
        self.base = base
        self.commit = commit
        (wakes, wake) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    func receive(_ progress: ArtifactIndexLoader.SessionProgress) {
        guard !isStopped, !progress.records.isEmpty else { return }
        let key = ProfileScopedID(profileID: progress.profileID, resourceID: progress.sessionID)
        guard partialRecords[key] != progress.records else { return }
        partialRecords[key] = progress.records
        pending[key] = Update(records: progress.records, isComplete: false)
        wake.yield(())
    }

    func receive(_ result: ArtifactIndexLoader.SessionResult) {
        guard !isStopped, result.error == nil else { return }
        let key = ProfileScopedID(profileID: result.profileID, resourceID: result.sessionID)
        partialRecords.removeValue(forKey: key)
        pending[key] = Update(records: result.records, isComplete: true)
        wake.yield(())
    }

    func stop() {
        isStopped = true
        pending.removeAll()
        wake.finish()
    }

    func run(prepare: @escaping Prepare = ArtifactIndexProgressPublisher.prepareInBackground) async {
        for await _ in wakes {
            guard !Task.isCancelled, !isStopped else { return }
            do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
            guard !Task.isCancelled, !isStopped else { return }
            let updates = pending
            pending.removeAll()
            guard !updates.isEmpty else { continue }
            let next = await prepare(base, updates)
            guard !Task.isCancelled, !isStopped else { return }
            if let next, next !== base {
                base = next
                commit(next)
            }
        }
    }

    nonisolated static func newestFirst(_ lhs: ArtifactRecord, _ rhs: ArtifactRecord) -> Bool {
        if lhs.timestamp != rhs.timestamp { return lhs.timestamp > rhs.timestamp }
        return lhs.id < rhs.id
    }

    nonisolated static func finalize(
        base: RichArtifactIndex.Snapshot, previous: [ArtifactRecord],
        results: [ArtifactIndexLoader.SessionResult], sessions: [ProfileScopedID: HermesSession],
        partial: [ProfileScopedID: [ArtifactRecord]], incomplete: Bool, scope: ProfileScopedID?,
        bookmarks: [RichArtifactBookmark], resources: [ArtifactResourceBookmark]
    ) throws -> FinalIndex {
        var next: [ArtifactRecord] = []
        var failedSessionIDs = Set<ProfileScopedID>()
        var lastFailure: String?
        var cache: [ProfileScopedID: ArtifactIndexLoader.CachedSession] = [:]
        for result in results {
            try Task.checkCancellation()
            let key = ProfileScopedID(profileID: result.profileID, resourceID: result.sessionID)
            if let error = result.error {
                failedSessionIDs.insert(key)
                lastFailure = error
            } else {
                next.append(contentsOf: result.records)
                if let session = sessions[key] {
                    cache[key] = .init(session: session, records: result.records)
                }
            }
        }
        next.append(contentsOf: partial.values.flatMap { $0 })
        // Keep prior files from unavailable sessions until an authoritative read can replace them.
        next.append(
            contentsOf: previous.filter {
                failedSessionIDs.contains($0.scopedSessionID) || (incomplete && sessions[$0.scopedSessionID] == nil)
            })
        var records = Dictionary(next.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let allFailed = !failedSessionIDs.isEmpty && records.isEmpty
        for bookmark in resources where records[bookmark.id] == nil {
            guard scope == nil || scope == bookmark.record.scopedSessionID else { continue }
            records[bookmark.id] = bookmark.record
        }
        try Task.checkCancellation()
        var ordered = records.values.sorted(by: newestFirst)
        let reconciled = RichArtifactStateStore.reconciledBookmarks(
            bookmarks, with: ordered.compactMap { $0.generated?.reference })
        for bookmark in reconciled where records[bookmark.id] == nil {
            let reference = bookmark.reference
            let owner = ProfileScopedID(profileID: reference.profileID, resourceID: reference.sessionID)
            guard scope == nil || scope == owner else { continue }
            ordered.append(
                ArtifactRecord(
                    value: "", sessionID: reference.sessionID, sessionTitle: bookmark.sessionTitle,
                    timestamp: .distantPast, profileID: reference.profileID, unavailableBookmark: bookmark))
        }
        try Task.checkCancellation()
        let snapshot = base.records == ordered ? base : RichArtifactIndex.Snapshot(ordered)
        return FinalIndex(
            snapshot: snapshot, cache: cache, failedSessionCount: failedSessionIDs.count, allFailed: allFailed,
            lastFailure: lastFailure, bookmarks: reconciled)
    }

    nonisolated static func prepareInBackground(
        _ base: RichArtifactIndex.Snapshot, _ updates: [ProfileScopedID: Update]
    ) async -> RichArtifactIndex.Snapshot? {
        let worker = Task.detached(priority: .userInitiated) { () -> RichArtifactIndex.Snapshot? in
            var merged: [String: ArtifactRecord] = [:]
            for record in base.records {
                guard !Task.isCancelled else { return nil }
                if updates[record.scopedSessionID]?.isComplete != true { merged[record.id] = record }
            }
            for update in updates.values {
                for record in update.records {
                    guard !Task.isCancelled else { return nil }
                    merged[record.id] = record
                }
            }
            guard !Task.isCancelled else { return nil }
            if merged.count == base.records.count && base.records.allSatisfy({ merged[$0.id] == $0 }) {
                return base
            }
            let ordered = merged.values.sorted(by: newestFirst)
            guard !Task.isCancelled else { return nil }
            let snapshot = RichArtifactIndex.Snapshot(ordered)
            return Task.isCancelled ? nil : snapshot
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
}
