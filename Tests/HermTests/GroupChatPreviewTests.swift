import Combine
import Foundation
import Testing

@testable import Herm

@MainActor
struct GroupChatPreviewTests {
    @Test func finishedOutcomeRejectsOutOfOrderAndNewerFailure() {
        let reply: [String: Any] = [
            "seq": 2, "event_id": "e2", "created_at": 2.0, "kind": "message.member",
            "payload": ["member_id": "bot", "text": "reply"],
        ]
        let failure: [String: Any] = ["seq": 3, "kind": "turn.failed"]
        #expect(GroupChatStore.hasVerifiedFinishedOutcome([reply], cursor: 2, latest: 2))
        #expect(!GroupChatStore.hasVerifiedFinishedOutcome([reply, failure], cursor: 3, latest: 3))
        #expect(!GroupChatStore.hasVerifiedFinishedOutcome([failure, reply], cursor: 3, latest: 3))
    }

    @Test func closedRoomTracksRunningAndFinishedWithoutOpening() async {
        let client = PreviewRoomClient()
        guard let store = await boundStore(client) else { return }
        client.working = true
        await store.refreshRooms()
        #expect(store.workingRooms.contains("r"))
        client.working = false
        await store.refreshRooms()
        #expect(!store.workingRooms.contains("r"))
        #expect(!store.completedRooms.contains("r"))
        client.revision = 2
        client.previewKind = "message.member"
        await store.refreshRooms()
        #expect(store.completedRooms.contains("r"))
        client.malformedState = true
        await store.refreshRooms()
        #expect(store.roomRunStatus["r"] == nil)
    }

    @Test func unreadCountExcludesBookkeepingAndUserMessages() async {
        let client = PreviewRoomClient()
        guard let store = await boundStore(client) else { return }
        client.revision = 4
        client.countEvents = [
            ["seq": 2, "kind": "message.member", "payload": ["member_id": "bot", "text": "reply"]],
            ["seq": 3, "kind": "turn.started", "payload": ["member_id": "bot"]],
            ["seq": 4, "kind": "message.user", "payload": ["text": "hello"]],
        ]
        await store.refreshRooms()
        #expect(store.unreadReplyCounts["r"] == 1)
        let reads = client.countReads
        await store.refreshRooms()
        #expect(client.countReads == reads)
        store.markSeen("r", through: 4)
        #expect(store.unreadReplyCounts["r"] == nil)
    }

    @Test func unavailableUnreadHistoryDoesNotPublishACount() async {
        let client = PreviewRoomClient()
        guard let store = await boundStore(client) else { return }
        client.revision = 2
        client.failCount = true
        await store.refreshRooms()
        #expect(store.unreadReplyCounts["r"] == nil)
    }

    @Test func newerRoomHeadWithholdsFinishedAndCachedCount() async {
        let client = PreviewRoomClient()
        guard let store = await boundStore(client) else { return }
        client.revision = 2
        client.previewKind = "message.member"
        client.countEvents = [["seq": 2, "kind": "message.member", "payload": ["member_id": "bot", "text": "reply"]]]
        await store.refreshRooms()
        #expect(store.completedRooms.contains("r"))
        #expect(store.unreadReplyCounts["r"] == 1)
        client.stateRevision = 3
        await store.refreshRooms()
        #expect(!store.completedRooms.contains("r"))
        #expect(store.unreadReplyCounts["r"] == nil)
        client.stateRevision = nil
        client.logRevision = 3
        await store.refreshRooms()
        #expect(store.unreadReplyCounts["r"] == nil)
        #expect(!store.completedRooms.contains("r"))
    }

    @Test func disconnectInvalidatesRoomProjectionUntilRefresh() async {
        let client = PreviewRoomClient()
        guard let store = await boundStore(client) else { return }
        client.revision = 2
        client.previewKind = "message.member"
        await store.refreshRooms()
        #expect(store.completedRooms.contains("r"))
        store.invalidateConnection()
        #expect(!store.completedRooms.contains("r"))
        #expect(store.roomRunStatus["r"] == nil)
        await store.refreshRooms()
        #expect(store.completedRooms.contains("r"))
    }

    @Test func disconnectedInFlightStateCannotRestoreRoomStatus() async {
        let client = PreviewRoomClient()
        guard let store = await boundStore(client) else { return }
        client.working = true
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (pause, release) = AsyncStream<Void>.makeStream()
        client.stateStarted = signal
        client.statePause = pause
        let poll = Task { await store.poll("r", retainsHistory: false) }
        guard await waitForLog(started, continuation: signal) else {
            Issue.record("State request did not start")
            release.finish()
            await poll.value
            return
        }
        store.invalidateConnection()
        release.yield(())
        release.finish()
        await poll.value
        #expect(store.roomRunStatus["r"] == nil)
        #expect(!store.completedRooms.contains("r"))
    }

    @Test func oldForegroundStateCannotOverwriteNewerRoomHead() async {
        let client = PreviewRoomClient()
        guard let store = await boundStore(client) else { return }
        client.working = true
        let (started, didStart) = AsyncStream<Void>.makeStream()
        let (pause, release) = AsyncStream<Void>.makeStream()
        client.stateStarted = didStart
        client.statePause = pause
        let oldPoll = Task { await store.poll("r", retainsHistory: false) }
        guard await waitForLog(started, continuation: didStart) else {
            Issue.record("Foreground state request did not start")
            release.finish()
            await oldPoll.value
            return
        }
        client.revision = 2
        client.working = false
        client.previewKind = "message.member"
        await store.refreshRooms()
        #expect(store.completedRooms.contains("r"))
        release.yield(())
        release.finish()
        await oldPoll.value
        #expect(store.rooms.first?.latestSeq == 2)
        #expect(store.roomRunStatus["r"] == false)
        #expect(store.completedRooms.contains("r"))
    }

    @Test func missingForegroundHeadDoesNotKeepFinished() async {
        let client = PreviewRoomClient()
        guard let store = await boundStore(client) else { return }
        client.revision = 2
        client.previewKind = "message.member"
        await store.refreshRooms()
        #expect(store.completedRooms.contains("r"))
        client.missingStateHead = true
        client.working = true
        var publishedRunning = false
        let observation = store.$roomRunStatus.sink { statuses in
            if statuses["r"] == true { publishedRunning = true }
        }
        await store.poll("r", retainsHistory: false)
        observation.cancel()
        #expect(!publishedRunning)
        #expect(store.roomRunStatus["r"] == nil)
        #expect(!store.completedRooms.contains("r"))
        #expect(store.workingRooms.contains("r"))
        client.working = false
        await store.poll("r", retainsHistory: false)
        #expect(!store.workingRooms.contains("r"))
        #expect(store.roomRunStatus["r"] == nil)
    }

    @Test func missingHeadInvalidatesInFlightSidebarState() async {
        let client = PreviewRoomClient()
        guard let store = await boundStore(client) else { return }
        client.revision = 2
        client.previewKind = "message.member"
        await store.refreshRooms()
        #expect(store.completedRooms.contains("r"))
        client.missingStateHead = true
        let (foregroundStarted, foregroundSignal) = AsyncStream<Void>.makeStream()
        let (foregroundPause, foregroundRelease) = AsyncStream<Void>.makeStream()
        client.stateStarted = foregroundSignal
        client.statePause = foregroundPause
        let foreground = Task { await store.poll("r", retainsHistory: false) }
        guard await waitForLog(foregroundStarted, continuation: foregroundSignal) else {
            Issue.record("Foreground request did not start")
            foregroundRelease.finish()
            await foreground.value
            return
        }
        client.missingStateHead = false
        let (sidebarStarted, sidebarSignal) = AsyncStream<Void>.makeStream()
        let (sidebarPause, sidebarRelease) = AsyncStream<Void>.makeStream()
        client.stateStarted = sidebarSignal
        client.statePause = sidebarPause
        let sidebar = Task { await store.refreshRooms() }
        guard await waitForLog(sidebarStarted, continuation: sidebarSignal) else {
            Issue.record("Sidebar request did not start")
            foregroundRelease.finish()
            sidebarRelease.finish()
            await foreground.value
            await sidebar.value
            return
        }
        foregroundRelease.yield(())
        foregroundRelease.finish()
        await foreground.value
        sidebarRelease.yield(())
        sidebarRelease.finish()
        await sidebar.value
        #expect(store.roomRunStatus["r"] == nil)
        #expect(!store.completedRooms.contains("r"))
    }

    @Test func failedPreviewRetriesTheSameRevision() async {
        let client = PreviewRoomClient()
        guard let store = await boundStore(client) else { return }
        client.revision = 2
        client.failPreview = true

        let listed = await store.refreshRooms()
        #expect(listed)
        #expect(store.rooms.first?.latestSeq == 2)
        #expect(store.lastMessages["r"]?.text == "You: message 1")

        client.failPreview = false
        await store.refreshRooms()
        #expect(client.previewRevisions == [1, 2, 2])
        #expect(store.lastMessages["r"]?.text == "You: message 2")
        #expect(store.lastMessages["r"]?.date == Date(timeIntervalSince1970: 2))
    }

    @Test func supersededPreviewDoesNotConsumeTheRevision() async {
        let client = PreviewRoomClient()
        guard let store = await boundStore(client) else { return }
        client.revision = 2
        let (pause, release) = AsyncStream<Void>.makeStream()
        let (started, didStart) = AsyncStream<Void>.makeStream()
        client.logStarted = didStart
        client.logPause = pause
        let superseded = Task { await store.refreshRooms() }
        guard await waitForLog(started, continuation: didStart) else {
            release.finish()
            _ = await superseded.value
            Issue.record("Superseded refresh did not request the preview")
            return
        }

        client.failPreview = true
        let listed = await store.refreshRooms()
        #expect(listed)
        release.yield(())
        release.finish()
        let stale = await superseded.value
        #expect(!stale)
        #expect(store.lastMessages["r"]?.text == "You: message 1")

        client.failPreview = false
        await store.refreshRooms()
        #expect(client.previewRevisions == [1, 2, 2, 2])
        #expect(store.lastMessages["r"]?.text == "You: message 2")
    }

    private func boundStore(_ client: PreviewRoomClient) async -> GroupChatStore? {
        let store = GroupChatStore()
        let (started, didStart) = AsyncStream<Void>.makeStream()
        client.logStarted = didStart
        store.bind(to: client)
        guard await waitForLog(started, continuation: didStart) else {
            Issue.record("Initial refresh did not request the preview")
            return nil
        }
        #expect(store.lastMessages["r"]?.text == "You: message 1")
        return store
    }

    private func waitForLog(
        _ started: AsyncStream<Void>, continuation: AsyncStream<Void>.Continuation
    ) async -> Bool {
        let timeout = Task {
            do {
                try await Task.sleep(for: .seconds(2))
                continuation.finish()
            } catch is CancellationError {
                return
            } catch {
                Issue.record("Preview wait failed: \(error)")
                continuation.finish()
            }
        }
        var iterator = started.makeAsyncIterator()
        let didStart = await iterator.next() != nil
        timeout.cancel()
        await timeout.value
        return didStart
    }
}

@MainActor
private final class PreviewRoomClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var revision = 1
    var stateRevision: Int?
    var logRevision: Int?
    var working = false
    var malformedState = false
    var missingStateHead = false
    var failCount = false
    var countEvents: [[String: Any]] = []
    private(set) var countReads = 0
    var previewKind = "message.user"
    var failPreview = false
    var logStarted: AsyncStream<Void>.Continuation?
    var logPause: AsyncStream<Void>?
    var stateStarted: AsyncStream<Void>.Continuation?
    var statePause: AsyncStream<Void>?
    private(set) var previewRevisions: [Int] = []

    func connect() async throws {}
    func close() {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        switch method {
        case "groups.capabilities": return ["driver": true]
        case "groups.list": return ["rooms": [["room_id": "r", "latest_seq": revision, "members": []]]]
        case "groups.state":
            let result: [String: Any] =
                malformedState
                ? [:]
                : [
                    "driver_status": ["working": working],
                    "room": missingStateHead ? [:] : ["latest_seq": stateRevision ?? revision],
                ]
            if let statePause {
                self.statePause = nil
                stateStarted?.yield(())
                stateStarted?.finish()
                stateStarted = nil
                for await _ in statePause { break }
            }
            return result
        case "groups.log":
            let seq = revision
            if params["limit"] as? Int == 500 {
                countReads += 1
                if failCount { throw HermesGateway.GatewayError.httpRefused(500, "refused") }
                return ["events": countEvents, "cursor": seq, "latest_seq": logRevision ?? seq, "has_more": false]
            }
            previewRevisions.append(seq)
            logStarted?.yield(())
            logStarted?.finish()
            logStarted = nil
            if failPreview { throw HermesGateway.GatewayError.httpRefused(500, "refused") }
            if let logPause {
                self.logPause = nil
                for await _ in logPause { break }
            }
            return [
                "events": [
                    [
                        "seq": seq, "event_id": "e\(seq)", "kind": previewKind, "created_at": Double(seq),
                        "payload": ["member_id": "bot", "text": "message \(seq)\nsecond line"],
                    ]
                ],
                "cursor": seq, "latest_seq": seq, "has_more": false,
            ]
        default: return [:]
        }
    }
}
