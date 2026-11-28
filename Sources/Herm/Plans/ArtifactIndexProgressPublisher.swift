import Foundation

@MainActor
final class ArtifactIndexProgressPublisher {
    struct Update: Sendable {
        let records: [ArtifactRecord]
        let isComplete: Bool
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
