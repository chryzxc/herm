import AppKit
import Combine
import Foundation
import SwiftUI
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

    @Test func emptyLaunchProfileFindsDefaultRoomsAndRoutesTheirActions() async throws {
        let client = PreviewRoomClient()
        client.roomName = nil
        client.defaultRoomName = "Shared discussion"
        let store = GroupChatStore()
        store.bind(to: client)
        #expect(await store.refreshRooms())
        #expect(store.rooms.map(\.name) == ["Shared discussion"])
        #expect(client.defaultRequests.contains("groups.log"))
        await store.poll("root-room")
        #expect(client.defaultRequests.contains("groups.state"))
        #expect(await store.rename("root-room", to: "Updated discussion"))
        #expect(client.defaultRequests.contains("groups.rename"))
        client.roomName = "New discussion"
        #expect(await store.refreshRooms())
        #expect(Set(store.rooms.map(\.id)) == ["r", "root-room"])
        client.failDefaultList = true
        #expect(await store.refreshRooms() == false)
        #expect(store.rooms.count == 2)
        client.failDefaultList = false
        client.defaultRoomName = nil
        #expect(await store.refreshRooms())
        #expect(store.rooms.map(\.id) == ["r"])
    }

    @Test func mergedDirectoryRefreshesRoomsEvenWithoutAgents() async throws {
        let app = NSApplication.shared
        let previous = app.value(forKey: "accessibilityEnhancedUserInterface")
        app.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        defer { app.setValue(previous, forKey: "accessibilityEnhancedUserInterface") }
        let primary = BotModeModel()
        let peer = BotModeModel()
        let localClient = PreviewRoomClient()
        let remoteClient = PreviewRoomClient()
        localClient.roomName = "Local discussion"
        remoteClient.roomName = nil
        let runtime = DockModel(loadArchives: false, rpcClient: remoteClient)
        defer { runtime.shutdown() }
        runtime.isHermesConnected = true
        primary.groupChats.bind(to: localClient)
        peer.groupChats.bind(to: remoteClient)
        // The first inventory can be empty before the sidebar becomes visible.
        _ = await peer.groupChats.refreshRooms()
        #expect(peer.groupChats.rooms.isEmpty)
        remoteClient.roomName = "Peer discussion"
        let style = DockThemePalette(theme: .clean)
        let sources = [
            GatewayBotListSource(gatewayID: nil, name: "Primary", isLocal: true, bots: primary),
            GatewayBotListSource(gatewayID: "peer", name: "Secondary", isLocal: false, bots: peer, runtime: runtime),
        ]
        let directory = VStack {
            ForEach(sources) { source in
                SessionAgentDirectory(
                    order: DockProfilePickerOrder(), sort: .manual, gateway: nil, runtime: runtime, roster: source.bots,
                    bots: [], sessions: [],
                    scope: nil, showsGatewayHeader: true, prefix: source.id, source: source,
                    folders: source.bots.folders,
                    query: "", renameRequest: .constant(nil), selectedRoomID: nil, panes: SessionPaneStore(),
                    openRoom: { _ in }, selectedID: nil, style: style, isExpanded: .constant(true),
                    collapsed: .constant([]), limits: .constant([:]), open: { _ in }, create: { _ in },
                    row: { _ in EmptyView() })
            }
        }
        let host = NSHostingView(
            rootView: directory.frame(width: 340, height: 520).environment(\.dockHostVisible, true))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 340, height: 520), styleMask: .borderless,
            backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        func labels(_ view: AnyObject) -> [String] {
            [view.accessibilityLabel?() ?? "", String(describing: view.accessibilityValue?() ?? "")]
                + (view.accessibilityChildren?() ?? []).flatMap { labels($0 as AnyObject) }
        }
        func waitFor(_ text: String) async throws {
            for _ in 0..<60 {
                host.layoutSubtreeIfNeeded()
                if labels(host).contains(where: { $0.contains(text) }) { return }
                try await Task.sleep(for: .milliseconds(25))
            }
            Issue.record("Missing group sidebar label: \(text)")
        }
        try await waitFor("Local discussion")
        try await waitFor("Peer discussion")
        #expect(primary.groupChats.rooms.first?.id == peer.groupChats.rooms.first?.id)
        runtime.isHermesConnected = false
        try await waitFor("Showing saved group chats")
        remoteClient.roomName = "Reconnected discussion"
        runtime.isHermesConnected = true
        try await waitFor("Reconnected discussion")
        #expect(primary.groupChats.rooms.first?.name == "Local discussion")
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
    var roomName: String? = "r"
    var defaultRoomName: String?
    var failDefaultList = false
    var defaultRequests: [String] = []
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
        let root = params["profile"] as? String == "default"
        if root { defaultRequests.append(method) }
        if let id = params["room_id"] as? String { #expect(root == (id == "root-room")) }
        switch method {
        case "groups.capabilities": return ["driver": true]
        case "groups.list":
            if root && failDefaultList { throw HermesGateway.GatewayError.disconnected }
            if root {
                guard let defaultRoomName else { return ["rooms": []] }
                return [
                    "rooms": [["room_id": "root-room", "name": defaultRoomName, "latest_seq": revision, "members": []]]
                ]
            }
            guard let roomName else { return ["rooms": []] }
            return ["rooms": [["room_id": "r", "name": roomName, "latest_seq": revision, "members": []]]]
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
