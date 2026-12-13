import Foundation
import Testing

@testable import Herm

private actor ArtifactPreparationGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false
    let entered: AsyncStream<Void>
    private let signal: AsyncStream<Void>.Continuation

    init() { (entered, signal) = AsyncStream.makeStream() }

    func wait() async {
        signal.yield(())
        if released { return }
        await withCheckedContinuation { continuation = $0 }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

@MainActor
struct ArtifactIndexProgressPublisherTests {
    private func record(_ value: String, profile: String) -> ArtifactRecord {
        ArtifactRecord(value: value, sessionID: "session", sessionTitle: "Session", timestamp: .now, profileID: profile)
    }

    private func progress(_ records: [ArtifactRecord], profile: String) -> ArtifactIndexLoader.SessionProgress {
        .init(sessionID: "session", profileID: profile, records: records, pagesRead: 1)
    }

    @Test func finalizationPreservesUnavailableSessionsAndReusesTheFinishedIndex() throws {
        let retained = record("retained.txt", profile: "a")
        let removed = record("removed.txt", profile: "b")
        let added = record("new.txt", profile: "c")
        let base = RichArtifactIndex.Snapshot([retained, added].sorted(by: ArtifactIndexProgressPublisher.newestFirst))
        let indexed = HermesSession(
            id: "session", profileID: "c", title: "Session", preview: "", startedAt: nil,
            messageCount: 1, source: "fixture")
        let result = try ArtifactIndexProgressPublisher.finalize(
            base: base, previous: [retained, removed],
            results: [
                .init(sessionID: "session", profileID: "a", records: [], error: "Unavailable"),
                .init(sessionID: "session", profileID: "c", records: [added], error: nil),
            ], sessions: [indexed.scopedID: indexed], partial: [:], incomplete: false, scope: nil,
            bookmarks: [], resources: [])
        #expect(result.snapshot === base)
        #expect(result.cache[indexed.scopedID]?.records == [added])
        #expect(result.failedSessionCount == 1 && !result.allFailed)
    }

    @Test func coalescesProgressWithoutLosingPendingSessions() async throws {
        let descriptor = try #require(RichFeatureRegistry.local.first { $0.id == "metrics" })
        let source = RichFeatureRegistry.exampleSurface(descriptor)
        var surface = try JSONDecoder().decode(RichSurface.self, from: Data(source.utf8))
        let parent = RichArtifactReference(
            profileID: "a", sessionID: "session", rowID: 1, messageUID: nil,
            surfaceID: "example", sourceDigest: "digest")
        let child = RichArtifactReference(
            profileID: "a", sessionID: "session", rowID: 2, messageUID: nil,
            surfaceID: "example", sourceDigest: "digest")
        let second = ArtifactRecord(
            value: "", sessionID: "session", sessionTitle: "Session", timestamp: Date(timeIntervalSince1970: 1),
            profileID: "a", generated: .init(reference: parent, surface: surface, source: source))
        surface.revisionOf = parent
        let first = ArtifactRecord(
            value: "", sessionID: "session", sessionTitle: "Session", timestamp: Date(timeIntervalSince1970: 2),
            profileID: "a", generated: .init(reference: child, surface: surface, source: source))
        let other = record("other", profile: "b")
        let gate = ArtifactPreparationGate()
        let (noOps, noOp) = AsyncStream<Void>.makeStream()
        let (commits, commit) = AsyncStream<RichArtifactIndex.Snapshot>.makeStream()
        var commitCount = 0
        let publisher = ArtifactIndexProgressPublisher(base: .init([])) {
            commitCount += 1
            commit.yield($0)
        }
        let task = Task {
            await publisher.run { base, updates in
                let result = await ArtifactIndexProgressPublisher.prepareInBackground(base, updates)
                if base.records.isEmpty { await gate.wait() }
                if updates.values.contains(where: { $0.isComplete }) { noOp.yield(()) }
                return result
            }
        }
        publisher.receive(progress([first], profile: "a"))
        var entered = gate.entered.makeAsyncIterator()
        _ = await entered.next()
        let superseded = record("superseded", profile: "a")
        publisher.receive(progress([first, superseded], profile: "a"))
        publisher.receive(progress([first, second], profile: "a"))
        publisher.receive(progress([other], profile: "b"))
        await gate.release()
        var iterator = commits.makeAsyncIterator()
        let initial = try #require(await iterator.next())
        let combined = try #require(await iterator.next())
        #expect(initial.records.map(\.id) == [first.id])
        #expect(Set(combined.records.map(\.id)) == Set([first.id, second.id, other.id]))
        #expect(combined.versions(of: first).map(\.id) == [first.id, second.id])
        #expect(combined.latest.contains { $0.id == first.id })
        #expect(!combined.latest.contains { $0.id == second.id })
        publisher.receive(.init(sessionID: "session", profileID: "a", records: [first, second], error: nil))
        var noOpIterator = noOps.makeAsyncIterator()
        _ = await noOpIterator.next()
        let last = record("last", profile: "b")
        publisher.receive(progress([other, last], profile: "b"))
        let changed = try #require(await iterator.next())
        #expect(changed.records.count == 4)
        #expect(changed.records.contains { $0.id == last.id })
        #expect(commitCount == 3)
        publisher.stop()
        task.cancel()
        await task.value
        commit.finish()
        noOp.finish()
    }

    @Test func stoppedOrCancelledScanCannotPublishLateSnapshot() async {
        for cancel in [false, true] {
            let gate = ArtifactPreparationGate()
            var count = 0
            let publisher = ArtifactIndexProgressPublisher(base: .init([])) { _ in count += 1 }
            let task = Task {
                await publisher.run { base, updates in
                    let result = await ArtifactIndexProgressPublisher.prepareInBackground(base, updates)
                    await gate.wait()
                    return result
                }
            }
            publisher.receive(progress([record("first", profile: "a")], profile: "a"))
            var entered = gate.entered.makeAsyncIterator()
            _ = await entered.next()
            if cancel { task.cancel() } else { publisher.stop() }
            await gate.release()
            await task.value
            #expect(count == 0)
        }
    }

    @Test func emptyCompletionReplacesOnlyItsSessionAndFailureKeepsPartial() async throws {
        let first = record("first", profile: "a")
        let other = record("other", profile: "b")
        let partial = record("partial", profile: "a")
        let (commits, commit) = AsyncStream<RichArtifactIndex.Snapshot>.makeStream()
        let publisher = ArtifactIndexProgressPublisher(base: .init([first, other])) { commit.yield($0) }
        let task = Task { await publisher.run() }
        publisher.receive(progress([partial], profile: "a"))
        publisher.receive(.init(sessionID: "session", profileID: "a", records: [], error: "failed"))
        var iterator = commits.makeAsyncIterator()
        let overlay = try #require(await iterator.next())
        #expect(Set(overlay.records.map(\.id)) == Set([first.id, other.id, partial.id]))
        #expect(publisher.partialRecords[first.scopedSessionID] == [partial])
        publisher.receive(.init(sessionID: "session", profileID: "a", records: [], error: nil))
        let completed = try #require(await iterator.next())
        #expect(completed.records.map(\.id) == [other.id])
        #expect(publisher.partialRecords[first.scopedSessionID] == nil)
        publisher.stop()
        task.cancel()
        await task.value
        commit.finish()
    }
}
