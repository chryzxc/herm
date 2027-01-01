import Foundation
import Testing

@testable import Herm

@MainActor
private final class PreloadingRegressionRPC: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var nativeVerified = false
    var fetchedPaths: [String] = []
    var failScan = false
    var holdTranscript = false
    var pendingTranscript: CheckedContinuation<Void, Never>?
    var holdScan = false
    var collision = false
    var partialScan = false
    var pendingScan: CheckedContinuation<Void, Never>?

    func connect() async throws {}
    func close() {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        guard method == "session.resume" else { return [:] }
        let id = params["session_id"] as? String ?? ""
        return [
            "session_id": "runtime-\(id)", "session_key": id,
            "messages": [["role": "assistant", "text": "stored \(id)", "row_id": 1]],
        ]
    }

    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        fetchedPaths.append(path)
        if path.hasPrefix("/api/profiles/sessions/sidebar") {
            if failScan { throw HermesGateway.GatewayError.malformedResponse }
            if holdScan { await withCheckedContinuation { pendingScan = $0 } }
            let rows: [[String: Any]] =
                (partialScan
                    ? []
                    : [
                        ["id": "shared", "profile": "two", "title": "Other", "pinned": true]
                    ]) + (collision ? [["id": "shared", "profile": "one", "title": "Sibling"]] : [])
                + [["id": "unknown", "title": "Unknown", "pinned": true]]
            return [
                "recents": ["sessions": rows],
                "errors": partialScan ? [["profile": "two"]] : [],
            ]
        }
        if path.hasPrefix("/api/sessions/") {
            if holdTranscript {
                holdTranscript = false
                await withCheckedContinuation { pendingTranscript = $0 }
            }
            return ["messages": [["id": 1, "role": "assistant", "content": "stored tail"]]]
        }
        throw HermesGateway.GatewayError.malformedResponse
    }
}

@MainActor
struct SessionPreloadingRegressionTests {
    @Test func emptyPreloadWaitsForAChangedRevisionOrInvalidation() {
        let cache = SessionTranscriptCache()
        func session(_ count: Int) -> HermesSession {
            HermesSession(
                id: "chat", profileID: "one", title: "Chat", preview: "", startedAt: nil,
                messageCount: count, source: "test", isWorking: false)
        }
        cache.preload(
            RestoredTranscript(messages: [], rowIDs: [:]), references: [:], for: "chat",
            readCoverage: nil, session: session(2), replacing: nil)
        #expect(!cache.needsPreload(session(2), for: "chat"))
        #expect(!cache.contains("chat"))
        #expect(cache.needsPreload(session(3), for: "chat"))
        cache.remove("chat")
        #expect(cache.needsPreload(session(2), for: "chat"))
    }

    @Test func runningChatPreemptsIdlePreloadsAndRefreshesOnCompletion() async throws {
        let suite = "SessionPreloadingRegressionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let client = PreloadingRegressionRPC()
        let model = DockModel(defaults: defaults, rpcClient: client)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
        }
        model.profileScopeID = "one"
        func row(_ id: String, working: Bool = false) -> HermesSession {
            HermesSession(
                id: id, profileID: "one", title: id, preview: "", startedAt: nil,
                messageCount: 1, source: "test", isWorking: working)
        }
        model.sessions = (0..<8).map { row("idle\($0)") }
        model.scheduleTranscriptPreload(scanned: [])
        await model.sessionTranscriptPreloadTask?.value
        #expect(!model.sessionTranscriptCache.hasPreloadCapacity)
        let key = WorkspaceIdentity.session(profileID: "one", sessionID: "live")
        model.sessions.append(row("live", working: true))
        model.scheduleTranscriptPreload()
        await model.sessionTranscriptPreloadTask?.value
        let first = try #require(model.sessionTranscriptCache.entryID(for: key))
        let reads = client.fetchedPaths.count
        model.scheduleTranscriptPreload()
        await model.sessionTranscriptPreloadTask?.value
        #expect(client.fetchedPaths.count == reads)
        model.sessions = [row("live")]
        model.scheduleTranscriptPreload()
        await model.sessionTranscriptPreloadTask?.value
        #expect(client.fetchedPaths.count == reads + 1)
        #expect(client.fetchedPaths.last?.contains("inline_images=false") == true)
        #expect(client.fetchedPaths.last?.contains("limit=\(TranscriptHistoryPaging.pageRowLimit)") == true)
        #expect(model.sessionTranscriptCache.entryID(for: key) != first)
    }

    @Test func newerRecentsReplaceOnlyIdleSpeculativeTailsAndStopOnceWarm() async throws {
        let client = PreloadingRegressionRPC()
        let suite = "SessionPreloadingRegressionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let model = DockModel(defaults: defaults, loadArchives: false, rpcClient: client)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
        }
        model.profileScopeID = "one"
        func row(_ index: Int) -> HermesSession {
            HermesSession(
                id: "chat-\(index)", profileID: "one", title: "Chat", preview: "",
                startedAt: Date(timeIntervalSince1970: Double(index)), messageCount: 1, source: "test")
        }
        func key(_ index: Int) -> String {
            model.workspaceIdentity(profileID: "one", sessionID: row(index).id)
        }
        let cache = model.sessionTranscriptCache
        cache.store(
            RestoredTranscript(messages: [.init(role: .user, text: "Already visited")]),
            references: [:], for: key(0))
        model.pinnedSessions = [row(1)]
        model.sessions = (2...7).reversed().map { row($0) }
        model.scheduleTranscriptPreload(scanned: [])
        await model.sessionTranscriptPreloadTask?.value
        #expect(!cache.hasPreloadCapacity)
        let reads = client.fetchedPaths.count
        model.sessions.insert(row(8), at: 0)
        model.scheduleTranscriptPreload()
        await model.sessionTranscriptPreloadTask?.value
        #expect(client.fetchedPaths.count == reads + 1)
        #expect(cache.contains(key(8)))
        #expect(!cache.contains(key(2)))
        #expect(cache.contains(key(0)))
        #expect(cache.contains(key(1)))
        model.scheduleTranscriptPreload(scanned: [])
        await model.sessionTranscriptPreloadTask?.value
        #expect(client.fetchedPaths.count == reads + 1)
    }

    @Test func rapidTurnBoundariesCoalesceBeforeReading() async throws {
        let client = PreloadingRegressionRPC()
        let suite = "SessionPreloadingRegressionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let model = DockModel(defaults: defaults, loadArchives: false, rpcClient: client)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
        }
        model.profileScopeID = "one"
        let key = model.workspaceIdentity(profileID: "one", sessionID: "chat")
        let stored = ChatMessage(role: .hermes, text: "stored tail")
        model.sessionTranscriptCache.store(
            RestoredTranscript(messages: [stored], rowIDs: [1: stored.id]), references: [:], for: key)
        for running in [true, false] {
            let row = HermesSession(
                id: "chat", profileID: "one", title: "Chat", preview: "", startedAt: nil,
                messageCount: 1, source: "test", isWorking: running, hasUnreadUpdate: !running)
            model.scheduleTranscriptPreload(priority: (row, "one"))
        }
        #expect(model.pendingTranscriptRefreshes.count == 1)
        #expect(model.pendingTranscriptRefreshes.first?.0.isWorking == false)
        await model.sessionTranscriptPreloadTask?.value
        #expect(client.fetchedPaths.filter { $0.contains("/sessions/chat/messages") }.count == 1)
        #expect(model.pendingTranscriptRefreshes.isEmpty)
    }

    @Test func backgroundRefreshKeepsRowIdentityAndRejectsOlderTails() throws {
        let cache = SessionTranscriptCache()
        let row = HermesSession(
            id: "chat", profileID: "one", title: "Chat", preview: "", startedAt: nil,
            messageCount: 2, source: "test", isWorking: true)
        let image = URL(fileURLWithPath: "/tmp/fixture.png")
        let prompt = ChatMessage(role: .user, text: "Request", restoredImageURLs: [image])
        let partial = ChatMessage(role: .hermes, text: "In progress")
        cache.store(
            RestoredTranscript(messages: [prompt, partial], rowIDs: [1: prompt.id]),
            references: [:], for: "chat")
        let first = try #require(cache.entryID(for: "chat"))
        func receive(_ text: String) {
            let reread = ChatMessage(role: .user, text: "Request")
            let reply = ChatMessage(role: .hermes, text: text)
            cache.preload(
                RestoredTranscript(messages: [reread, reply], rowIDs: [1: reread.id, 2: reply.id]),
                references: [:], for: "chat", readCoverage: nil, session: row, replacing: first)
        }
        receive("In")
        #expect(cache.value(for: "chat")?.messages.last?.text == "In progress")
        receive("In progress now")
        let refreshed = try #require(cache.value(for: "chat"))
        #expect(refreshed.messages.first?.id == prompt.id)
        #expect(refreshed.messages.first?.restoredImageURLs == [image])
        #expect(refreshed.messages.last?.text == "In progress now")
        #expect(!refreshed.isPreloaded)
        receive("In progress but obsolete")
        #expect(cache.value(for: "chat")?.messages.last?.text == "In progress now")
    }

    @Test func heldScanKeepsDefaultActivityOnUnscopedRow() async throws {
        let suite = "SessionPreloadingRegressionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let client = PreloadingRegressionRPC()
        let model = DockModel(defaults: defaults, rpcClient: client)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
        }
        client.holdScan = true
        model.loadAllBotSessions(force: true)
        for _ in 0..<1000 where client.pendingScan == nil { await Task.yield() }
        let pending = try #require(client.pendingScan)
        model.receiveGatewayEvent("message.start", params: ["session_id": "unknown", "profile": "default"])
        model.profileScopeID = "other"
        client.pendingScan = nil
        client.holdScan = false
        pending.resume()
        await model.allBotSessionsTask?.value
        guard case .ready(let rows) = model.allBotSessionsState else {
            Issue.record("Expected scanned rows")
            return
        }
        #expect(rows.first(where: { $0.id == "unknown" })?.isWorking == true)
    }

    @Test func heldScanPreservesScopedTurnTransitions() async throws {
        let suite = "SessionPreloadingRegressionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let client = PreloadingRegressionRPC()
        client.collision = true
        let model = DockModel(defaults: defaults, rpcClient: client)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
        }
        for working in [true, false] {
            client.holdScan = true
            model.loadAllBotSessions(force: true)
            for _ in 0..<1000 where client.pendingScan == nil { await Task.yield() }
            let pending = try #require(client.pendingScan)
            model.receiveGatewayEvent(
                working ? "message.start" : "message.complete",
                params: ["session_id": "shared", "profile": "two"])
            client.pendingScan = nil
            client.holdScan = false
            pending.resume()
            await model.allBotSessionsTask?.value
            guard case .ready(let rows) = model.allBotSessionsState else {
                Issue.record("Expected scanned rows")
                return
            }
            #expect(rows.first(where: { $0.id == "shared" && $0.profileID == "two" })?.isWorking == working)
            #expect(rows.first(where: { $0.id == "shared" && $0.profileID == "one" })?.isWorking == false)
            if working {
                client.partialScan = true
                model.loadAllBotSessions(force: true)
                await model.allBotSessionsTask?.value
                guard case .stale(let partial, _) = model.allBotSessionsState else {
                    Issue.record("Expected partial scan")
                    return
                }
                #expect(partial.first(where: { $0.profileID == "two" })?.isWorking == true)
                client.partialScan = false
            }
            model.loadAllBotSessions(force: true)
            await model.allBotSessionsTask?.value
            guard case .ready(let afterRescan) = model.allBotSessionsState else {
                Issue.record("Expected rescanned rows")
                return
            }
            #expect(afterRescan.first(where: { $0.id == "shared" && $0.profileID == "two" })?.isWorking == working)
        }
        client.partialScan = true
        client.holdScan = true
        model.loadAllBotSessions(force: true)
        for _ in 0..<1000 where client.pendingScan == nil { await Task.yield() }
        let pending = try #require(client.pendingScan)
        model.receiveGatewayEvent("message.start", params: ["session_id": "shared", "profile": "two"])
        client.pendingScan = nil
        client.holdScan = false
        pending.resume()
        await model.allBotSessionsTask?.value
        guard case .stale(let partial, _) = model.allBotSessionsState else {
            Issue.record("Expected partial scan")
            return
        }
        #expect(partial.first(where: { $0.profileID == "two" })?.isWorking == true)
        client.partialScan = false
        model.loadAllBotSessions(force: true)
        await model.allBotSessionsTask?.value
        guard case .ready(let recovered) = model.allBotSessionsState else {
            Issue.record("Expected recovered scan")
            return
        }
        #expect(recovered.first(where: { $0.profileID == "two" })?.isWorking == true)
        model.allBotSessionsState = .ready(recovered.filter { $0.profileID != "two" })
        client.partialScan = true
        client.holdScan = true
        model.loadAllBotSessions(force: true)
        for _ in 0..<1000 where client.pendingScan == nil { await Task.yield() }
        let missing = try #require(client.pendingScan)
        model.receiveGatewayEvent("message.start", params: ["session_id": "shared", "profile": "two"])
        client.pendingScan = nil
        client.holdScan = false
        missing.resume()
        await model.allBotSessionsTask?.value
        client.partialScan = false
        model.loadAllBotSessions(force: true)
        await model.allBotSessionsTask?.value
        guard case .ready(let discovered) = model.allBotSessionsState else {
            Issue.record("Expected recovered session")
            return
        }
        #expect(discovered.first(where: { $0.profileID == "two" })?.isWorking == true)
    }
    @Test func sidebarSwitchCachesTheTailBeforeMarkingItLoading() async throws {
        let suite = "SessionPreloadingRegressionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let model = DockModel(
            sessionAgentStateFileURL: root.appendingPathComponent("agents.json"), defaults: defaults,
            botActivityFileURL: root.appendingPathComponent("bots.json"), rpcClient: PreloadingRegressionRPC())
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
        }
        func session(_ id: String) -> HermesSession {
            HermesSession(
                id: id, profileID: "one", title: id, preview: "", startedAt: nil,
                messageCount: 1, source: "test")
        }
        #expect(await model.resumeSession(session("a"), reportFailure: true))
        model.messages.append(ChatMessage(role: .hermes, text: "completed while viewing"))
        model.resumeSession(session("b"))
        _ = await model.sessionResumeTask?.value
        let key = WorkspaceIdentity.session(profileID: "one", sessionID: "a")
        #expect(model.sessionTranscriptCache.value(for: key)?.messages.last?.text == "completed while viewing")
    }

    @Test func loadedPinsRemainVisibleDuringAnIndexRefresh() {
        let pin = HermesSession(
            id: "pin", profileID: "one", title: "Pinned", preview: "", startedAt: nil,
            messageCount: 1, source: "test", isPinned: true)
        let presentation = PinnedSessionPresentation(pinned: [pin], live: [], projection: .loading)
        #expect(presentation.sessions.map(\.scopedID) == [pin.scopedID])
    }

    @Test func backgroundScanPreloadsPinsAcrossProfiles() async throws {
        let suite = "SessionPreloadingRegressionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let client = PreloadingRegressionRPC()
        let model = DockModel(defaults: defaults, rpcClient: client)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
        }
        model.profileScopeID = "one"
        model.pinnedSessions = [
            HermesSession(
                id: "shared", profileID: "one", title: "Pin", preview: "", startedAt: nil,
                messageCount: 1, source: "test", isPinned: true)
        ]
        model.loadAllBotSessions(force: true)
        await model.allBotSessionsTask?.value
        await model.sessionTranscriptPreloadTask?.value
        for profile in ["one", "two"] {
            let key = WorkspaceIdentity.session(profileID: profile, sessionID: "shared")
            #expect(model.sessionTranscriptCache.value(for: key)?.messages.last?.text == "stored tail")
            #expect(client.fetchedPaths.contains { $0.contains("profile=\(profile)") })
        }
        #expect(!client.fetchedPaths.contains { $0.contains("/unknown/") })
    }

    @Test func scanFailureStillPreloadsCurrentPins() async throws {
        let suite = "SessionPreloadingRegressionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let client = PreloadingRegressionRPC()
        client.failScan = true
        let model = DockModel(defaults: defaults, rpcClient: client)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
        }
        model.profileScopeID = "one"
        model.pinnedSessions = [
            HermesSession(
                id: "pin", profileID: nil, title: "Pin", preview: "", startedAt: nil,
                messageCount: 1, source: "test", isPinned: true)
        ]
        model.loadAllBotSessions(force: true)
        await model.allBotSessionsTask?.value
        await model.sessionTranscriptPreloadTask?.value
        let key = WorkspaceIdentity.session(profileID: "one", sessionID: "pin")
        #expect(model.sessionTranscriptCache.value(for: key)?.messages.last?.text == "stored tail")
    }

    @Test func forcedScanDoesNotWaitForTranscriptRead() async throws {
        let suite = "SessionPreloadingRegressionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let client = PreloadingRegressionRPC()
        client.holdTranscript = true
        let model = DockModel(defaults: defaults, rpcClient: client)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
        }
        model.loadAllBotSessions(force: true)
        await model.allBotSessionsTask?.value
        for _ in 0..<100 where client.pendingTranscript == nil { await Task.yield() }
        #expect(client.pendingTranscript != nil)
        model.loadAllBotSessions(force: true)
        await model.allBotSessionsTask?.value
        #expect(client.fetchedPaths.filter { $0.hasPrefix("/api/profiles/sessions/sidebar") }.count == 2)
        client.holdTranscript = false
        client.pendingTranscript?.resume()
        client.pendingTranscript = nil
        await model.sessionTranscriptPreloadTask?.value
    }

    @Test func switchingCachesBufferedStreamingText() async throws {
        let suite = "SessionPreloadingRegressionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let model = DockModel(defaults: defaults, rpcClient: PreloadingRegressionRPC())
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
        }
        func session(_ id: String) -> HermesSession {
            HermesSession(
                id: id, profileID: "one", title: id, preview: "", startedAt: nil,
                messageCount: 1, source: "test")
        }
        #expect(await model.resumeSession(session("a"), reportFailure: true))
        let message = ChatMessage(role: .hermes, text: "")
        model.messages.append(message)
        model.streamingMessageID = message.id
        model.streamingMessageSessionID = model.sessionID
        model.streamingMessageBuffer = "buffered response"
        model.resumeSession(session("b"))
        #expect(!model.sessionActionsReady)
        let key = WorkspaceIdentity.session(profileID: "one", sessionID: "a")
        #expect(model.sessionTranscriptCache.value(for: key)?.messages.last?.text == "buffered response")
        _ = await model.sessionResumeTask?.value
        #expect(model.sessionTranscriptCache.value(for: key)?.messages.last?.text == "buffered response")
    }

    @Test func routineRefreshDoesNotCancelRemotePreload() async throws {
        let suite = "SessionPreloadingRegressionTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let client = PreloadingRegressionRPC()
        client.holdTranscript = true
        let model = DockModel(defaults: defaults, rpcClient: client)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
        }
        model.loadAllBotSessions(force: true)
        await model.allBotSessionsTask?.value
        for _ in 0..<100 where client.pendingTranscript == nil { await Task.yield() }
        #expect(client.pendingTranscript != nil)
        let task = model.sessionTranscriptPreloadTask
        model.loadAllBotSessions()
        client.pendingTranscript?.resume()
        client.pendingTranscript = nil
        await task?.value
        let key = WorkspaceIdentity.session(profileID: "two", sessionID: "shared")
        #expect(model.sessionTranscriptCache.value(for: key)?.messages.last?.text == "stored tail")
    }

    @Test func nativeSidebarFanOutHasItsOwnCadenceAndManualRefreshBypassesIt() async {
        let client = PreloadingRegressionRPC()
        client.nativeVerified = true
        let model = DockModel(loadArchives: false, rpcClient: client)
        defer { model.shutdown() }
        model.loadAllBotSessions(force: true)
        await model.allBotSessionsTask?.value
        model.allBotSessionsLoadedAt = Date().addingTimeInterval(-10)
        model.loadAllBotSessions()
        #expect(model.allBotSessionsTask == nil)

        model.loadAllBotSessions(force: true)
        await model.allBotSessionsTask?.value
        let scans = client.fetchedPaths.filter { $0.hasPrefix("/api/profiles/sessions/sidebar") }
        #expect(scans.count == 2)
    }
}
