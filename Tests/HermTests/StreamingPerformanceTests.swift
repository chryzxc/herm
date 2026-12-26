import AppKit
import Combine
import Foundation
import Testing

@testable import Herm

@MainActor
private final class StreamingAttachmentRPCClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    private(set) var requests: [(method: String, params: [String: Any])] = []
    var redirectStatus = "redirected"

    func connect() async throws {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        requests.append((method, params))
        if method == "session.redirect" { return ["status": redirectStatus] }
        return [:]
    }

    func close() {}
}

@MainActor
struct StreamingPerformanceTests {
    @Test func fourStreamsDeferOnlyWithoutViewersAndCompleteHiddenFences() {
        let models = (0..<4).map {
            DockModel(initialSessionID: "stream-\($0)", loadArchives: false, rpcClient: StreamingAttachmentRPCClient())
        }
        defer { for model in models { model.shutdown() } }
        func viewer(_ model: DockModel) -> ConversationTranscriptSource {
            ConversationTranscriptSource(
                model: model, bots: BotModeModel(), actions: ConversationMessageActionState(),
                voice: VoiceOutput(), coordinator: ConversationTranscriptCoordinator(), needsNavigator: false)
        }
        let sources = models.map(viewer)
        sources[0].resume()
        for source in sources.dropFirst() { source.suspend() }
        var counts = [0, 0, 0, 0]
        let observers = models.enumerated().map { index, model in
            model.streamingText.$chunks.dropFirst().sink { _ in counts[index] += 1 }
        }
        defer { withExtendedLifetime(observers) {} }
        func emit(_ model: DockModel, _ type: String, _ delta: String = "") {
            model.receiveGatewayEvent(
                type, params: ["session_id": model.sessionID ?? "", "payload": ["delta": delta]])
        }
        for model in models { emit(model, "message.start") }
        counts = [0, 0, 0, 0]
        let second = viewer(models[1])
        var expected = ""
        for index in 0..<100 {
            if index == 50 { second.resume() }
            let delta = index == 0 ? "~~~swift\n" : "let item = 1\n"
            expected += delta
            for model in models {
                emit(model, "message.delta", delta)
                model.flushStreamingMessage()
            }
        }
        #expect(counts == [100, 51, 0, 0])
        #expect(models[1].streamingText.text == expected)
        sources[1].resume()
        second.suspend()
        #expect(!models[1].streamingText.presentationSuspended)
        for source in sources { source.suspend() }
        for (model, source) in zip(models, sources) {
            emit(model, "message.delta", "~~~")
            emit(model, "message.complete")
            source.resume()
            #expect(model.messages.last?.text == expected + "~~~")
            #expect(model.streamingText.chunks.isEmpty)
            source.suspend()
        }
    }

    @Test func activityPreparationKeepsOrderAndReusesUnchangedSegments() {
        let calls = (0..<1_000).map { index in
            ActiveToolCall(
                id: "call-\(index)", name: "terminal", input: "", context: "", startedAt: .distantPast,
                isComplete: false)
        }
        var dispatches: [String: BotActivityRecord] = [:]
        for index in 100..<900 {
            dispatches["call-\(index)"] = BotActivityRecord(
                id: "bot-\(index)", originSessionID: "session", botID: "bot", botName: "Bot", summary: "")
        }
        let preparation = TurnActivityPreparation()
        let first = preparation.value(activity: calls, dispatches: dispatches)
        #expect(first.flatMap(\.calls).map(\.id) == calls.map(\.id))
        #expect(first.filter { !$0.records.isEmpty }.first?.records.count == 800)
        _ = preparation.value(activity: calls, dispatches: dispatches)
        #expect(preparation.preparationCount == 1)
        var updated = calls
        updated[500].isComplete = true
        let next = preparation.value(activity: updated, dispatches: dispatches)
        #expect(preparation.preparationCount == 2)
        #expect(next.flatMap(\.calls)[500].isComplete)
    }

    @Test func roughElapsedClockOnlyWakesWhenItsDisplayedUnitChanges() {
        let since = Date(timeIntervalSinceReferenceDate: 100.25)
        let schedule = ConversationRoughElapsedSchedule(since: since)
        func ticks(after elapsed: TimeInterval) -> [TimeInterval] {
            schedule.entries(from: since.addingTimeInterval(elapsed), mode: .normal)
                .prefix(4).map { $0.timeIntervalSince(since) }
        }
        #expect(ticks(after: 58.5) == [58.5, 59, 60, 120])
        #expect(ticks(after: 3_580.5) == [3_580.5, 3_600, 7_200, 10_800])
        #expect(ticks(after: 7_208) == [7_208, 10_800, 14_400, 18_000])
    }

    @Test func activityUpsertPreservesFirstPositionsAndLastUpdates() {
        func call(_ id: String, _ input: String) -> ActiveToolCall {
            ActiveToolCall(
                id: id, name: "terminal", input: input, context: "", startedAt: .distantPast, isComplete: false)
        }
        var log = ConversationToolCallLog([call("one", "old"), call("two", "old"), call("one", "duplicate")])
        log.upsert(call("two", "updated"))
        log.upsert(call("three", "first"))
        log.upsert(call("three", "last"))
        let duplicateChangedLog = log.upsert(call("three", "last"))
        #expect(!duplicateChangedLog)
        #expect(log.calls.map(\.id) == ["one", "two", "one", "three"])
        #expect(log.calls.map(\.input) == ["old", "updated", "duplicate", "last"])
    }

    @Test func hundredsOfSequentialToolEventsStayOrderedAcrossThreeConversations() {
        let models = (0..<3).map {
            DockModel(
                sessionAgentStateFileURL: FileManager.default.temporaryDirectory.appendingPathComponent(
                    "tools-\(UUID().uuidString).json"),
                initialSessionID: "tool-fixture-\($0)", loadArchives: false, rpcClient: StreamingAttachmentRPCClient())
        }
        defer {
            for model in models { model.shutdown() }
        }
        let count = 300
        for index in 0..<count {
            for (pane, model) in models.enumerated() {
                let id = "step-\(pane)-\(index)"
                let session = "tool-fixture-\(pane)"
                model.receiveGatewayEvent(
                    "tool.start", params: ["session_id": session, "payload": ["id": id, "name": "terminal"]])
                model.receiveGatewayEvent(
                    "tool.result", params: ["session_id": session, "payload": ["id": id, "result": "result \(index)"]])
            }
        }
        for (pane, model) in models.enumerated() {
            let ordered = (0..<count).map { "step-\(pane)-\($0)" }
            #expect(model.streamingTurnActivity.map(\.id) == ordered)
            #expect(model.streamingTurnActivity.count(where: \.isComplete) == count)
            #expect(model.streamingTurnActivity.last?.result == "result \(count - 1)")
            #expect(model.delegationRefreshTask == nil)
            model.receiveGatewayEvent(
                "tool.start",
                params: ["session_id": "tool-fixture-\(pane)", "payload": ["id": ordered[0], "name": "terminal"]])
            #expect(model.streamingTurnActivity.map(\.id) == ordered)
        }
    }

    @Test func delegationStillRefreshesForToolAliasesAndWorkerBoundaries() {
        let client = StreamingAttachmentRPCClient()
        let session = "worker-fixture"
        let model = DockModel(initialSessionID: session, loadArchives: false, rpcClient: client)
        defer { model.shutdown() }
        model.receiveGatewayEvent(
            "tool_use", params: ["session_id": session, "payload": ["id": "parent", "name": "delegate_task"]])
        #expect(model.delegationRefreshTask != nil)
        model.delegationRefreshTask?.cancel()
        model.delegationRefreshTask = nil
        model.receiveGatewayEvent(
            "tool_complete", params: ["session_id": session, "payload": ["id": "parent", "result": "Done"]])
        #expect(model.delegationRefreshTask != nil)
        model.delegationRefreshTask?.cancel()
        model.delegationRefreshTask = nil
        model.receiveGatewayEvent(
            "tool.result",
            params: [
                "session_id": session, "payload": ["id": "unseen-start", "name": "delegate_task", "result": "Done"],
            ])
        #expect(model.delegationRefreshTask != nil)
        #expect(DockModel.isDelegationLifecycleEvent("subagent.start"))
        #expect(DockModel.isDelegationLifecycleEvent("subagent.complete"))
        #expect(!DockModel.isDelegationLifecycleEvent("subagent.progress"))
    }

    @Test func midTurnTextRedirectsAndLandsAsPlainUserMessageBelowStreamedOutput() async throws {
        let client = StreamingAttachmentRPCClient()
        let model = DockModel(
            sessionAgentStateFileURL: FileManager.default.temporaryDirectory.appendingPathComponent(
                "redirect-\(UUID().uuidString).json"),
            initialSessionID: "redirect-session",
            rpcClient: client
        )
        model.status = .working
        model.isSending = true
        model.receiveGatewayEvent("message.start", params: ["session_id": "redirect-session", "payload": [:]])
        model.receiveGatewayEvent(
            "message.delta", params: ["session_id": "redirect-session", "payload": ["delta": "Before"]])
        model.draft = "Check the logs instead"

        model.submitComposerInput()

        #expect(model.draft.isEmpty)
        #expect(model.queuedPrompts.isEmpty)
        #expect(model.messages.map(\.role) == [.hermes, .user, .hermes])
        #expect(model.messages[0].text == "Before")
        #expect(model.messages[1].text == "Check the logs instead")
        #expect(model.messages[1].isSteering == false)
        #expect(model.streamingMessageIDForPresentation == model.messages[2].id)

        let deadline = Date().addingTimeInterval(2)
        while !client.requests.contains(where: { $0.method == "session.redirect" }), Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(20))
        #expect(model.messages.count == 3)
        #expect(model.queuedPrompts.isEmpty)
    }

    @Test func rejectedRedirectQueuesTextAndSendsItWhenTheTurnSettles() async throws {
        let client = StreamingAttachmentRPCClient()
        client.redirectStatus = "rejected"
        let model = DockModel(
            sessionAgentStateFileURL: FileManager.default.temporaryDirectory.appendingPathComponent(
                "redirect-\(UUID().uuidString).json"),
            initialSessionID: "redirect-reject-session",
            rpcClient: client
        )
        model.status = .working
        model.isSending = true
        model.draft = "Also update the docs"

        model.submitComposerInput()
        let deadline = Date().addingTimeInterval(2)
        while model.queuedPrompts.isEmpty, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.queuedPrompts.map(\.text) == ["Also update the docs"])
        #expect(!model.messages.contains { $0.text == "Also update the docs" })

        model.receiveGatewayEvent(
            "message.complete", params: ["session_id": "redirect-reject-session", "payload": ["text": "Done"]])

        #expect(model.queuedPrompts.isEmpty)
        #expect(model.isSending)
        #expect(model.messages.last?.text == "Also update the docs")
    }

    @Test func attachmentsDuringATurnStayWithTheirQueuedTextAndCanBeRemoved() {
        let model = DockModel(initialSessionID: "queue-image-session")
        let imageURL = FileManager.default.temporaryDirectory.appendingPathComponent(
            "queue-image-\(UUID().uuidString).png")
        model.pendingImages = [ImageAttachment(image: NSImage(size: NSSize(width: 2, height: 2)), fileURL: imageURL)]
        model.draft = "Use this image"
        model.status = .working
        model.isSending = true

        model.submitComposerInput()

        #expect(model.draft.isEmpty)
        #expect(model.pendingImages.isEmpty)
        #expect(!model.messages.contains { $0.text == "Use this image" })
        #expect(model.queuedPrompts.count == 1)
        #expect(model.queuedPrompts.first?.text == "Use this image")
        #expect(model.queuedPrompts.first?.images.count == 1)

        model.removeQueuedPrompt(model.queuedPrompts[0].id)
        #expect(model.queuedPrompts.isEmpty)
    }

    @Test func toolEventOfATurnAlreadyRunningAtAttachOpensTheLiveRow() {
        let model = DockModel(initialSessionID: "attached-mid-turn")
        model.messages = [ChatMessage(role: .user, text: "commit it")]
        model.receiveGatewayEvent(
            "tool.start",
            params: [
                "session_id": "attached-mid-turn",
                "payload": ["id": "t1", "name": "patch"],
            ])

        #expect(model.status == .working)
        #expect(model.messages.last?.role == .hermes)
        #expect(model.streamingMessageIDForPresentation == model.messages.last?.id)
        #expect(model.activeToolCalls.map(\.name) == ["patch"])
        model.receiveGatewayEvent("message.start", params: ["session_id": "attached-mid-turn", "payload": [:]])
        #expect(model.messages.count == 2)
    }

    @Test func responseStartAfterAcceptedSteeringCannotReuseOutgoingImageRow() {
        let model = DockModel(initialSessionID: "steering-boundary-session")
        let image = NSImage(size: NSSize(width: 2, height: 2))
        model.messages = [ChatMessage(role: .hermes, text: "Earlier response")]
        model.receiveGatewayEvent(
            "message.start",
            params: [
                "session_id": "steering-boundary-session",
                "payload": [:],
            ])
        model.messages.append(ChatMessage(role: .user, text: "Use this image", image: image))
        model.receiveGatewayEvent(
            "message.complete",
            params: [
                "session_id": "steering-boundary-session",
                "payload": [:],
            ])
        model.receiveGatewayEvent(
            "message.start",
            params: [
                "session_id": "steering-boundary-session",
                "payload": [:],
            ])

        #expect(model.messages.last?.role == .hermes)
        #expect(model.messages.dropLast().last?.images.count == 1)
        #expect(model.streamingMessageIDForPresentation == model.messages.last?.id)
    }

    @Test func duplicateResponseStartAfterAcceptedSteeringKeepsActiveStreamBoundary() {
        let model = DockModel(initialSessionID: "steering-duplicate-start-session")
        model.messages = [ChatMessage(role: .hermes, text: "Earlier response")]

        model.receiveGatewayEvent(
            "message.start",
            params: [
                "session_id": "steering-duplicate-start-session",
                "payload": [:],
            ])
        let activeResponseID = model.streamingMessageIDForPresentation
        model.messages.append(
            ChatMessage(
                role: .user,
                text: "Use this image",
                image: NSImage(size: NSSize(width: 2, height: 2)),
                isSteering: true,
                steeringStatus: "QUEUED"
            ))

        model.receiveGatewayEvent(
            "message.start",
            params: [
                "session_id": "steering-duplicate-start-session",
                "payload": [:],
            ])

        #expect(model.streamingMessageIDForPresentation == activeResponseID)
        #expect(model.messages.filter { $0.role == .hermes }.count == 2)
        #expect(model.messages.last?.isSteering == true)
        #expect(model.messages.last?.steeringStatus == "QUEUED")
        #expect(model.messages.firstIndex(where: { $0.id == activeResponseID }) ?? -1 < model.messages.count - 1)

        model.receiveGatewayEvent(
            "message.complete",
            params: [
                "session_id": "steering-duplicate-start-session",
                "payload": [:],
            ])
        model.receiveGatewayEvent(
            "message.start",
            params: [
                "session_id": "steering-duplicate-start-session",
                "payload": [:],
            ])

        #expect(model.messages.filter { $0.role == .hermes }.count == 3)
        #expect(model.streamingMessageIDForPresentation != activeResponseID)
        let newResponseIndex = model.messages.lastIndex(where: { $0.role == .hermes }) ?? -1
        let steerIndex = model.messages.firstIndex(where: { $0.isSteering }) ?? -1
        #expect(steerIndex >= 0)
        #expect(steerIndex < newResponseIndex)
    }

    @Test func sendingWithoutAnExplicitNewChatDoesNotCreateOrMutateASession() {
        let model = DockModel(
            sessionAgentStateFileURL: FileManager.default.temporaryDirectory.appendingPathComponent(
                "session-creation-(UUID().uuidString).json"))
        model.draft = "This must not implicitly create a session"

        model.send()

        #expect(model.sessionID == nil)
        #expect(model.messages.isEmpty)
        #expect(model.draft == "This must not implicitly create a session")
        #expect(!model.isSending)
    }

    @Test func streamedDeltasDoNotPublishDockModelChanges() {
        let sessionID = "stream-silence"
        let model = DockModel(
            sessionAgentStateFileURL: FileManager.default.temporaryDirectory.appendingPathComponent(
                "stream-silence-(UUID().uuidString).json"),
            initialSessionID: sessionID
        )
        var publishes = 0
        let cancellable = model.objectWillChange.sink { _ in publishes += 1 }
        model.receiveGatewayEvent("message.start", params: ["session_id": sessionID, "payload": ["model": "test"]])
        let publishesAfterStart = publishes

        for index in 0..<1_000 {
            model.receiveGatewayEvent(
                "message.delta", params: ["session_id": sessionID, "payload": ["delta": " \(index)"]])
        }

        #expect(publishes == publishesAfterStart)
        withExtendedLifetime(cancellable) {}
    }

    @Test func voiceTurnDeltasPublishTelemetryOnlyForTheFirstResponse() {
        let sessionID = "voice-stream-silence"
        let model = DockModel(
            sessionAgentStateFileURL: FileManager.default.temporaryDirectory.appendingPathComponent(
                "voice-stream-silence-\(UUID().uuidString).json"),
            initialSessionID: sessionID
        )
        // Paused keeps the turn a native voice conversation without starting speech.
        model.voiceState = .paused
        model.receiveGatewayEvent("message.start", params: ["session_id": sessionID, "payload": ["model": "test"]])
        model.receiveGatewayEvent("message.delta", params: ["session_id": sessionID, "payload": ["delta": "First"]])
        #expect(model.voiceTelemetry.firstResponseAt != nil)
        var publishes = 0
        let cancellable = model.objectWillChange.sink { _ in publishes += 1 }

        for index in 0..<1_000 {
            model.receiveGatewayEvent(
                "message.delta", params: ["session_id": sessionID, "payload": ["delta": " \(index)"]])
        }

        #expect(publishes == 0)
        withExtendedLifetime(cancellable) {}
    }

    @Test func visionErrorSplitAcrossFlushesIsStillDetected() {
        let sessionID = "vision-split"
        let model = DockModel(initialSessionID: sessionID)
        model.receiveGatewayEvent("message.start", params: ["session_id": sessionID, "payload": [:]])
        model.receiveGatewayEvent(
            "message.delta", params: ["session_id": sessionID, "payload": ["delta": "Error: model does not sup"]])
        model.flushStreamingMessage()
        #expect(!model.streamingMessageIsVisionNotice)
        model.receiveGatewayEvent(
            "message.delta", params: ["session_id": sessionID, "payload": ["delta": "port images."]])
        model.flushStreamingMessage()
        #expect(model.streamingMessageIsVisionNotice)
    }

    @Test func streamedDeltasPublishExactTextOnlyAtCompletionBoundary() {
        let sessionID = "stream-session"
        let model = DockModel(
            sessionAgentStateFileURL: FileManager.default.temporaryDirectory.appendingPathComponent(
                "stream-(UUID().uuidString).json"),
            initialSessionID: sessionID
        )
        model.receiveGatewayEvent("message.start", params: ["session_id": sessionID, "payload": ["model": "test"]])

        let parts = (0..<10_000).map { index in index.isMultiple(of: 2) ? "é" : " (index % 10)" }
        for part in parts {
            model.receiveGatewayEvent("message.delta", params: ["session_id": sessionID, "payload": ["delta": part]])
        }

        #expect(model.recentEvents.allSatisfy { $0.type != "message.delta" })
        model.receiveGatewayEvent("message.complete", params: ["session_id": sessionID, "payload": [:]])
        #expect(model.messages.last?.text == parts.joined())
        #expect(model.conversationActivityPhase == .idle)
    }

    @Test func visibleReplySurvivesCompletionWhileItsMarkdownUpdateIsQueued() async throws {
        let sessionID = "completion-handoff"
        let model = DockModel(
            initialSessionID: sessionID, loadArchives: false, rpcClient: StreamingAttachmentRPCClient())
        defer { model.shutdown() }
        func send(_ event: String, payload: [String: Any] = [:]) {
            model.receiveGatewayEvent(event, params: ["session_id": sessionID, "payload": payload])
        }

        let prefix =
            "Already visible before the final burst.\n\n"
            + String(repeating: "A **rendered** paragraph.\n\n", count: 400)
        let queued = String(repeating: "A queued Markdown paragraph with `code`.\n\n", count: 800)
        send("message.start")
        let replyID = try #require(model.streamingMessageID)
        send("message.delta", payload: ["delta": prefix])
        model.flushStreamingMessage()
        let deadline = ContinuousClock.now + .seconds(3)
        while model.streamingText.text != prefix, .now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        let visibleChunks = model.streamingText.chunks
        try #require(!visibleChunks.isEmpty)
        var visibility: [Bool] = []
        let liveRow = ConversationMessageRow.visibleTextChanges(model.streamingText, messageID: replyID)
            .sink { visibility.append($0) }

        send("message.delta", payload: ["delta": queued])
        model.flushStreamingMessage()
        #expect(model.streamingText.text == prefix, "The final burst must still be queued at completion")
        send("message.complete")

        let retained = try #require(model.streamingText.retainedCompletion(for: replyID))
        #expect(retained.chunks == visibleChunks)
        #expect(retained.text == prefix)
        #expect(model.streamingText.chunks.isEmpty)
        #expect(model.streamingText.completionChunks(matching: prefix + queued, messageID: replyID) == nil)
        #expect(model.messages.map(\.id) == [replyID])
        #expect(model.messages.last?.text == prefix + queued)
        #expect(visibility == [true])
        liveRow.cancel()

        send("message.start")
        #expect(model.streamingText.retainedCompletion(for: replyID) == nil)
    }

    @Test(arguments: [false, true])
    func streamedInterimReplySurvivesASeparateFinalReply(alreadyStreamed: Bool) throws {
        let sessionID = "interim-markdown"
        let model = DockModel(
            initialSessionID: sessionID, loadArchives: false, rpcClient: StreamingAttachmentRPCClient())
        defer { model.shutdown() }
        func send(_ event: String, _ payload: [String: Any] = [:]) {
            model.receiveGatewayEvent(event, params: ["session_id": sessionID, "payload": payload])
        }

        let visible = "## Draft\n\nThis **Markdown** is visible."
        let interim = visible + "\n\nThe last paragraph was not streamed."
        let final = "## Final\n\nThe checks passed."
        send("message.start")
        let interimID = try #require(model.streamingMessageID)
        send("message.delta", ["text": visible])
        model.flushStreamingMessage()
        #expect(model.streamingText.text == visible)
        send("message.interim", ["text": interim, "already_streamed": alreadyStreamed])

        #expect(model.isSending)
        #expect(model.messages.first?.id == interimID)
        #expect(model.messages.first?.text == interim)
        #expect(model.streamingMessageID != interimID)
        #expect(model.streamingText.retainedCompletion(for: interimID)?.text == interim)
        send("message.delta", ["text": final])
        send("message.complete", ["text": final])

        #expect(model.messages.map(\.text) == [interim, final])
        #expect(model.messages.first?.id == interimID)
        #expect(!model.isSending)
    }

    @Test(arguments: [false, true])
    func splitTurnKeepsFinalTextAndActivityWhenTheFinalReplyWasNotStreamed(cumulative: Bool) {
        let sessionID = "final-after-tools"
        let model = DockModel(
            initialSessionID: sessionID, loadArchives: false, rpcClient: StreamingAttachmentRPCClient())
        defer { model.shutdown() }
        func send(_ event: String, _ payload: [String: Any] = [:]) {
            model.receiveGatewayEvent(event, params: ["session_id": sessionID, "payload": payload])
        }

        let progress = "I’ll check the source.\n\n"
        let final = "**Result** The check passed."
        send("message.start")
        send("message.delta", ["text": progress])
        send("tool.start", ["name": "read_file", "id": "read"])
        send("message.complete", ["text": cumulative ? progress + final : final])

        #expect(model.messages.map(\.text) == [progress, final])
        #expect(model.messages.last?.activity.map(\.id) == ["read"])
        #expect(model.messages.last?.activity.allSatisfy(\.isComplete) == true)
    }

    @Test(arguments: ["", "response_previewed", "response_reused"])
    func identicalFinalReplyReusesSealedInterimOnlyWhenHermesConfirmsIt(flag: String) {
        let sessionID = "interim-reuse"
        let model = DockModel(
            initialSessionID: sessionID, loadArchives: false, rpcClient: StreamingAttachmentRPCClient())
        defer { model.shutdown() }
        func send(_ event: String, _ payload: [String: Any] = [:]) {
            model.receiveGatewayEvent(event, params: ["session_id": sessionID, "payload": payload])
        }

        let reply = "The verification completed."
        send("message.start")
        send("message.interim", ["text": reply, "already_streamed": false])
        send("message.delta", ["text": reply])
        var completion: [String: Any] = ["text": reply]
        if !flag.isEmpty { completion[flag] = true }
        send("message.complete", completion)

        #expect(model.messages.map(\.text) == (flag.isEmpty ? [reply, reply] : [reply]))
        #expect(!model.isSending)
    }

    @Test func reusedBotReplySuppliesTheResultWhenToolActivityFollowsIt() {
        let sessionID = "reused-bot-result"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = DockModel(
            initialSessionID: sessionID, botActivityFileURL: url, loadArchives: false,
            rpcClient: StreamingAttachmentRPCClient())
        defer {
            model.shutdown()
            try? FileManager.default.removeItem(at: url)
        }
        let record = BotActivityRecord(originSessionID: "origin", botID: "bot", botName: "Bot", summary: "Review")
        model.appendBotActivityRecord(record)
        model.inFlightBotActivities[record.id] = .init(
            activityID: record.id, originSessionID: "origin", botID: "bot", botChatSessionID: sessionID)
        func send(_ type: String, _ payload: [String: Any] = [:]) {
            model.receiveGatewayEvent(type, params: ["session_id": sessionID, "payload": payload])
        }
        let reply = "The checks passed."
        send("message.start")
        send("message.interim", ["text": reply])
        send("tool.start", ["id": "read", "name": "read_file"])
        model.updateSessionTokenUsage(sessionID: sessionID, total: 10)
        send("message.complete", ["text": reply, "response_previewed": true, "usage": ["total": 25]])
        #expect(model.messages.map(\.text) == [reply, ""])
        #expect(model.messages.last?.activity.map(\.id) == ["read"])
        #expect(model.messages.first?.tokenCount == 15)
        #expect(model.botActivityBySessionID["origin"]?.first?.result == reply)
    }

    @Test func concurrentMentionRepliesKeepRouterOwnershipStableAcrossChunks() {
        let router = HermesEventRouter()
        var routingChanges = 0
        let chats = (0..<3).map { pane in
            let chat = DockModel(
                initialSessionID: "origin-\(pane)", loadArchives: false, rpcClient: StreamingAttachmentRPCClient())
            _ = chat.subscribeSessionEvents(from: router, requestedSessionID: nil)
            let refresh = chat.sessionEventOwnersChanged
            chat.sessionEventOwnersChanged = {
                routingChanges += 1
                refresh?()
            }
            chat.inFlightBotActivities["mention"] = .init(
                activityID: "mention", originSessionID: "origin-\(pane)", botID: "reviewer",
                botChatSessionID: "recipient-\(pane)", submissionStarted: true)
            return chat
        }
        defer { for chat in chats { chat.shutdown() } }
        #expect(routingChanges == 3)
        for _ in 0..<500 {
            for pane in chats.indices {
                router.route(
                    type: "message.delta",
                    params: [
                        "session_id": "recipient-\(pane)", "payload": ["delta": "\(pane) "],
                    ])
            }
        }
        #expect(routingChanges == 3)
        for (pane, chat) in chats.enumerated() {
            #expect(chat.inFlightBotActivities["mention"]?.replyText == String(repeating: "\(pane) ", count: 500))
        }
        chats[0].inFlightBotActivities.removeValue(forKey: "mention")
        #expect(routingChanges == 4)
    }

    @Test(arguments: [false, true])
    func differentFinalTextKeepsVisibleProseUnlessHermesRewroteIt(transformed: Bool) {
        let sessionID = "changed-final"
        let model = DockModel(
            initialSessionID: sessionID, loadArchives: false, rpcClient: StreamingAttachmentRPCClient())
        defer { model.shutdown() }
        func send(_ event: String, _ payload: [String: Any] = [:]) {
            model.receiveGatewayEvent(event, params: ["session_id": sessionID, "payload": payload])
        }

        let visible = "## First result"
        let final = "## Verified result"
        send("message.start")
        send("message.delta", ["text": visible])
        model.flushStreamingMessage()
        #expect(model.streamingText.text == visible)
        send("message.complete", ["text": final, "response_transformed": transformed])

        #expect(model.messages.map(\.text) == (transformed ? [final] : [visible, final]))
    }

    @Test(arguments: [false, true])
    func replayReusesOnlyInterimCopiesConfirmedInTheStoredTurn(includesInterim: Bool) {
        let sessionID = "replayed-interim"
        let model = DockModel(
            initialSessionID: sessionID, loadArchives: false, rpcClient: StreamingAttachmentRPCClient())
        defer { model.shutdown() }
        let interim = ChatMessage(role: .hermes, text: "Here are the checks so far.")
        let final = ChatMessage(role: .hermes, text: "The checks passed.")
        let older = ChatMessage(role: .hermes, text: interim.text)
        model.messages = includesInterim ? [older, interim, final] : [older, final]
        let rows = includesInterim ? [1: older.id, 2: interim.id, 3: final.id] : [1: older.id, 3: final.id]
        model.replaceTranscriptRowIDs(rows)
        model.storedTranscriptAttach = .publishing
        func queue(_ type: String, _ payload: [String: Any] = [:]) {
            model.receiveGatewayEvent(type, params: ["session_id": sessionID, "payload": payload])
        }

        queue("message.start")
        queue("message.delta", ["text": interim.text])
        queue("message.interim", ["text": interim.text, "already_streamed": true])
        queue(
            "message.complete",
            [
                "text": final.text,
                "persisted_turn": [
                    "complete": true, "row_ids": includesInterim ? [2, 3] : [3], "final_assistant_row_id": 3,
                ],
            ])
        model.publishPendingAttachedEvents()

        #expect(model.messages.map(\.text) == [older.text, interim.text, final.text])
        #expect(model.messages.first?.id == older.id)
        #expect(model.messages.contains { $0.id == final.id })
        #expect(model.messages.contains { $0.id == interim.id } == includesInterim)
    }

    @Test func completionErrorAppearsInTranscriptAndReleasesSendingState() {
        let sessionID = "quota-session"
        let model = DockModel(
            sessionAgentStateFileURL: FileManager.default.temporaryDirectory.appendingPathComponent(
                "quota-(UUID().uuidString).json"),
            initialSessionID: sessionID
        )
        model.receiveGatewayEvent("message.start", params: ["session_id": sessionID, "payload": [:]])
        model.receiveGatewayEvent(
            "message.complete",
            params: [
                "session_id": sessionID,
                "payload": ["error": "HTTP 429: The usage limit has been reached"],
            ])

        #expect(model.messages.count == 1)
        #expect(model.messages.last?.isError == true)
        #expect(model.messages.last?.text == "HTTP 429: The usage limit has been reached")
        #expect(model.status == .idle)
        #expect(!model.isSending)
    }

    @Test func structuredCompletionErrorUsesNestedMessage() {
        #expect(
            DockModel.messageCompletionError(from: [
                "error": ["message": "The usage limit has been reached", "code": "rate_limit"]
            ]) == "The usage limit has been reached")
    }

    @Test func staleScheduledStreamingFlushCannotChangeAReplacedConversation() async {
        let sessionID = "stream-session"
        let model = DockModel(
            sessionAgentStateFileURL: FileManager.default.temporaryDirectory.appendingPathComponent(
                "stream-(UUID().uuidString).json"),
            initialSessionID: sessionID
        )
        model.receiveGatewayEvent("message.start", params: ["session_id": sessionID, "payload": [:]])
        model.receiveGatewayEvent("message.delta", params: ["session_id": sessionID, "payload": ["delta": "old"]])
        model.newChat()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(model.messages.isEmpty)
    }

    @Test func streamedDeltasDoNotMutateTheTranscriptArrayBeforeCompletion() async {
        let sessionID = "stream-isolated"
        let model = DockModel(
            sessionAgentStateFileURL: FileManager.default.temporaryDirectory.appendingPathComponent(
                "stream-(UUID().uuidString).json"),
            initialSessionID: sessionID
        )
        model.receiveGatewayEvent("message.start", params: ["session_id": sessionID, "payload": [:]])
        let placeholderMessage = model.messages.last

        for part in ["Hel", "lo ", "stream", "ing"] {
            model.receiveGatewayEvent("message.delta", params: ["session_id": sessionID, "payload": ["delta": part]])
        }

        // The transcript array must stay untouched per delta so DockModel
        // observers are not re-rendered at the streaming cadence.
        #expect(model.messages.last?.text == "")
        #expect(model.messages.last?.id == placeholderMessage?.id)
        for _ in 0..<50 where !model.streamingText.text.contains("streaming") {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.streamingText.text == "Hello streaming")

        model.receiveGatewayEvent("message.complete", params: ["session_id": sessionID, "payload": [:]])
        #expect(model.messages.last?.text == "Hello streaming")
        #expect(model.streamingText.text.isEmpty)
    }

    @Test func reasoningDeltasCoalesceIntoTheReasoningState() async {
        let sessionID = "reason-session"
        let model = DockModel(
            sessionAgentStateFileURL: FileManager.default.temporaryDirectory.appendingPathComponent(
                "reason-(UUID().uuidString).json"),
            initialSessionID: sessionID
        )
        model.receiveGatewayEvent("reasoning.start", params: ["session_id": sessionID, "payload": [:]])
        for part in ["plan", " ", "step"] {
            model.receiveGatewayEvent("reasoning.delta", params: ["session_id": sessionID, "payload": ["delta": part]])
        }
        #expect(model.reasoningState?.text.isEmpty == true)

        for _ in 0..<50 where model.reasoningState?.text != "plan step" {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.reasoningState?.text == "plan step")

        model.receiveGatewayEvent("reasoning.complete", params: ["session_id": sessionID, "payload": [:]])
        #expect(model.reasoningState?.isComplete == true)
        #expect(model.reasoningState?.text == "plan step")
    }

    @Test func reasoningFlushesLeaveTheThinkingStepUnchangedUntilItCompletes() async {
        let sessionID = "thinking-step"
        let model = DockModel(
            sessionAgentStateFileURL: FileManager.default.temporaryDirectory.appendingPathComponent(
                "thinking-\(UUID().uuidString).json"),
            initialSessionID: sessionID
        )
        model.receiveGatewayEvent("message.start", params: ["session_id": sessionID, "payload": [:]])
        model.receiveGatewayEvent("reasoning.delta", params: ["session_id": sessionID, "payload": ["delta": "plan"]])
        for _ in 0..<50 where model.liveReasoning.text != "plan" {
            try? await Task.sleep(for: .milliseconds(20))
        }
        let opened = model.streamingTurnActivity
        #expect(opened.count == 1)

        model.receiveGatewayEvent("reasoning.delta", params: ["session_id": sessionID, "payload": ["delta": " step"]])
        for _ in 0..<50 where model.liveReasoning.text != "plan step" {
            try? await Task.sleep(for: .milliseconds(20))
        }
        // TurnActivityView's equality holds across flushes; only the live leaf sees the text.
        #expect(model.liveReasoning.text == "plan step")
        #expect(model.streamingTurnActivity == opened)

        model.receiveGatewayEvent("reasoning.complete", params: ["session_id": sessionID, "payload": [:]])
        #expect(model.streamingTurnActivity.first?.isComplete == true)
        #expect(model.streamingTurnActivity.first?.result == "plan step")
    }

    @Test func agentPresentationSnapshotIsSharedAndStableAcrossConsumers() {
        let model = DockModel(
            sessionAgentStateFileURL: FileManager.default.temporaryDirectory.appendingPathComponent(
                "agents-\(UUID().uuidString).json"))
        model.activeSubagents = (0..<8).map { index in
            HermesSubagent(
                id: "agent-\(index)",
                parentID: index == 1 ? "agent-0" : nil,
                goal: "Task \(index)",
                status: index < 4 ? "running" : "complete",
                toolCount: index
            )
        }
        let first = model.agentPresentationSnapshot
        let second = model.agentPresentationSnapshot
        #expect(first == second)
        #expect(first.displayedSubagents.count == 8)
        #expect(first.activeAgentIDs.count == 4)
    }

    @Test func markdownBlocksMatchAcrossStreamingBoundaries() {
        let streaming = StreamingText()
        let source =
            "# Heading\n\n" + String(repeating: "**bold** and `code` words. ", count: 200)
            + "\n\n```swift\nlet value = 1\n\n" + String(repeating: "// code\n", count: 700)
            + "```\n\n> Quote\n\n- Item with *emphasis*"
        var remainder = source[...]
        while !remainder.isEmpty {
            let delta = remainder.prefix(37)
            streaming.appendPresentation(String(delta))
            remainder = remainder.dropFirst(delta.count)
        }
        #expect(streaming.chunks.map(\.text).joined() == source)
        let streamed = streaming.chunks.flatMap { MarkdownMessageView.renderBlocks(for: $0.text) }
        #expect(streamed == MarkdownMessageView.renderBlocks(for: source))
    }

    @Test func blankLinesInsideAnOpenFenceNeverPromoteCodeToProse() {
        for marker in ["```", "~~~~", "````"] {
            let streaming = StreamingText()
            let source = marker + "swift\n" + String(repeating: "let x = 1\n\n", count: 1_000)
            streaming.appendPresentation(source)
            #expect(streaming.chunks.count > 1)
            #expect(
                streaming.chunks.dropFirst().allSatisfy { chunk in
                    if case .fencedCode(let chunkMarker, let length, let language) = chunk.context {
                        return String(repeating: String(chunkMarker), count: length) == String(marker.prefix(length))
                            && language == "swift"
                    }
                    return false
                })
            #expect(MarkdownMessageView.codeBlockLanguages(in: source).first == "swift")
            streaming.appendPresentation("\n" + marker + "\n\nDone")
            #expect(streaming.chunks.count == 2)
            #expect(streaming.chunks.map(\.text).joined() == streaming.text)
        }
    }

    @Test func shorterFenceAndBackticksWithTextRemainCode() {
        let source = "````swift\n```\n```not a closing fence\nlet value = 1\n````"
        #expect(
            MarkdownMessageView.renderBlocks(for: source) == [
                .code("```\n```not a closing fence\nlet value = 1", language: "swift")
            ])
    }

    @Test func incompleteMarkdownIsRenderedWithoutChangingSource() {
        let streaming = StreamingText()
        streaming.appendPresentation("# Title\n\n**complete** and **partial")
        #expect(
            MarkdownMessageView.renderBlocks(for: streaming.chunks[0].text)
                == MarkdownMessageView.renderBlocks(for: streaming.text))
        streaming.appendPresentation(" bold**")
        guard case .paragraph(let text) = MarkdownMessageView.renderBlocks(for: streaming.text).last else {
            Issue.record("Expected a Markdown paragraph")
            return
        }
        #expect(String(text.characters) == "complete and partial bold")
        #expect(streaming.text.hasSuffix("**partial bold**"))
    }

    @Test func smallPresentationAppendRemainsOneMutableTail() {
        let streaming = StreamingText()
        streaming.appendPresentation("short response")

        #expect(streaming.chunks.count == 1)
        #expect(streaming.chunks[0].isMutableTail)
        #expect(streaming.chunks.map(\.text).joined() == streaming.text)
    }

    @Test func paragraphBoundaryPromotesStablePrefixWithoutChangingText() {
        let streaming = StreamingText()
        let prefix = String(repeating: "a", count: 4_096)
        let value = prefix + "\n\n" + String(repeating: "b", count: 5_000)
        streaming.appendPresentation(value)

        #expect(streaming.chunks.count == 2)
        #expect(streaming.chunks[0].isMutableTail == false)
        #expect(streaming.chunks[1].isMutableTail)
        #expect(streaming.chunks.map(\.text).joined() == value)
    }

    @Test func stableChunksRemainStableWhenTailGrows() {
        let streaming = StreamingText()
        streaming.appendPresentation(
            String(repeating: "a", count: 4_096) + "\n\n" + String(repeating: "b", count: 5_000)
        )
        let stable = streaming.chunks[0]
        let oldTailRevision = streaming.chunks[1].revision

        streaming.appendPresentation(" and more")

        #expect(streaming.chunks[0] == stable)
        #expect(streaming.chunks[1].revision > oldTailRevision)
        #expect(streaming.chunks.map(\.text).joined() == streaming.text)
    }

    @Test func largeTextWithoutParagraphBoundaryStaysBoundedAndExact() {
        let streaming = StreamingText()
        let value = String(repeating: "a", count: 20_000)
        streaming.appendPresentation(value)

        #expect(streaming.chunks.count > 1)
        #expect(streaming.chunks.last?.isMutableTail == true)
        #expect(streaming.chunks.last?.text.utf8.count ?? .max <= StreamingChunkPolicy.maxMutableTailBytes)
        #expect(streaming.text == value)
        #expect(streaming.chunks.map(\.text).joined() == value)
    }

    @Test func unicodePromotionNeverSplitsACharacter() {
        let streaming = StreamingText()
        let value = String(repeating: "🙂", count: 8_000)
        streaming.appendPresentation(value)

        #expect(streaming.text == value)
        #expect(streaming.chunks.map(\.text).joined() == value)
        #expect(streaming.chunks.last?.text.utf8.count ?? .max <= StreamingChunkPolicy.maxMutableTailBytes)
    }

    @Test func promotedContinuationKeepsTheOriginalFenceMarker() {
        let streaming = StreamingText()
        let prefix =
            "````swift\n"
            + String(repeating: "``` literal code\nlet value = 1\n", count: 500)
        let source = prefix + "````\n"
        streaming.appendPresentation(prefix)
        streaming.appendPresentation("````\n")

        #expect(streaming.text == source)
        #expect(streaming.chunks.map(\.text).joined() == source)
        #expect(
            streaming.chunks.contains { chunk in
                if case .fencedCode(let marker, let length, let language) = chunk.context {
                    return marker == "`" && length == 4 && language == "swift"
                }
                return false
            })
    }

    @Test func replacementAndClearNeverReuseRenderedChunkRevisions() {
        let streaming = StreamingText()
        let prefix = String(repeating: "a", count: 4_096) + "\n\n"
        streaming.appendPresentation(prefix + String(repeating: "b", count: 5_000))
        let old = streaming.chunks
        streaming.replacePresentation(with: prefix.uppercased() + String(repeating: "c", count: 5_000))
        #expect(streaming.chunks[0] != old[0])
        #expect(streaming.chunks[1] != old[1])
        let previousTail = streaming.chunks.last
        streaming.clearPresentation()
        streaming.appendPresentation("different response")
        #expect(streaming.chunks.last != previousTail)
    }

    @Test func completionSnapshotSurvivesLiveRowHandoff() {
        let streaming = StreamingText()
        let source = String(repeating: "A completed response. ", count: 600)
        streaming.appendPresentation(source)
        streaming.retainCompletionPresentation()
        let expected = streaming.chunks
        streaming.clearLivePresentation()

        #expect(streaming.text.isEmpty)
        #expect(streaming.chunks.isEmpty)
        #expect(streaming.completionChunks(matching: source) == expected)
        #expect(streaming.completionChunks(matching: "different") == nil)
    }

    @Test func completionReconciliationAppendsOnlyTheMissingSuffix() {
        let streaming = StreamingText()
        let prefix = String(repeating: "stable ", count: 1_400)
        streaming.appendPresentation(prefix)
        let stableIDs = streaming.chunks.filter { !$0.isMutableTail }.map(\.id)

        streaming.reconcilePresentation(with: prefix + "final")

        #expect(streaming.text == prefix + "final")
        #expect(streaming.chunks.filter { !$0.isMutableTail }.map(\.id) == stableIDs)
    }

    @Test func replacementResetsPreviousChunks() {
        let streaming = StreamingText()
        streaming.appendPresentation(String(repeating: "a", count: 4_096) + "\n\nold")

        streaming.replacePresentation(with: "replacement")

        #expect(streaming.chunks.count == 1)
        #expect(streaming.chunks[0].isMutableTail)
        #expect(streaming.chunks[0].text == "replacement")
        #expect(streaming.text == "replacement")
    }

    @Test func clearPresentationResetsCanonicalTextAndChunks() {
        let streaming = StreamingText()
        streaming.appendPresentation("response")

        streaming.clearPresentation()

        #expect(streaming.text.isEmpty)
        #expect(streaming.chunks.isEmpty)
    }

    @Test func longUnfinishedInlineSpansSplitAtTheLastSafeWhitespace() throws {
        for opening in ["`", "``", "[", "*", "_"] {
            let prefix = "Safe **bold** and `code` words. "
            let source = prefix + opening + String(repeating: "unfinished words ", count: 700)
            let boundary = try #require(StreamingChunkPolicy.promotionBoundary(in: source))
            #expect(String(source[..<boundary]) == prefix)
        }
    }

    @Test func closedAndEscapedInlineSpansRetainWhitespaceBoundaries() throws {
        for prefix in ["`closed code` ", "[closed link](url) ", "\\*escaped ", "\\ whitespace ", "👩🏽‍💻 café "] {
            let source = prefix + "`" + String(repeating: "unfinished words ", count: 700)
            let boundary = try #require(StreamingChunkPolicy.promotionBoundary(in: source))
            #expect(String(source[..<boundary]) == prefix)
        }
        let source = "`" + String(repeating: "unfinished words ", count: 1_000)
        let boundary = try #require(StreamingChunkPolicy.promotionBoundary(in: source))
        #expect(source[..<boundary].utf8.count == StreamingChunkPolicy.maxMutableTailBytes)
    }

    @Test func restoredStreamingBurstPublishesInOrderWithoutLosingUnicode() async throws {
        let streaming = StreamingText()
        let restored = String(repeating: "👩🏽‍💻 café ", count: 16_000)
        streaming.enqueuePresentation(restored)
        #expect(streaming.chunks.isEmpty)
        streaming.enqueuePresentation(" first")
        streaming.enqueuePresentation(" second")
        let expected = restored + " first second"
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while streaming.text != expected, .now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(streaming.text == expected)
        #expect(streaming.chunks.map(\.text).joined() == expected)
        #expect(streaming.chunks.last?.text.utf8.count ?? .max <= StreamingChunkPolicy.maxMutableTailBytes)
    }

    @Test func ordinaryDeltasPromoteLongMarkdownOffMainAcrossThreeReplies() async throws {
        let streams = (0..<3).map { _ in StreamingText() }
        let fixture = ScrollPerformanceFixture(
            projectCount: 0, sessionCount: 3, messageCount: 0, streamingBytes: 70_000,
            streamingCadenceMilliseconds: 0)
        let source = fixture.idleLongMarkdown
        // The existing prefix is long, but each incoming flush is well below the old burst threshold.
        for stream in streams { stream.appendPresentation(source) }
        let deltas = streams.map { stream in
            let remaining = StreamingChunkPolicy.maxMutableTailBytes - (stream.chunks.last?.text.utf8.count ?? 0)
            return String(repeating: "x", count: remaining)
                + "\n\n| **Update** | Result |\n| --- | --- |\n| cafè | ✅ |\n"
        }
        for (stream, delta) in zip(streams, deltas) {
            stream.enqueuePresentation(delta)
            #expect(stream.text == source, "Chunk promotion must not happen in the caller's main-actor turn")
            stream.enqueuePresentation("\n\n- Final `result`.\n")
        }
        let finals = deltas.map { source + $0 + "\n\n- Final `result`.\n" }
        let deadline = ContinuousClock.now + .seconds(5)
        while zip(streams, finals).contains(where: { $0.0.text != $0.1 }), .now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        for (stream, final) in zip(streams, finals) {
            #expect(stream.text == final)
            #expect(stream.chunks.map(\.text).joined() == final)
            #expect(stream.chunks.last?.text.utf8.count ?? .max <= StreamingChunkPolicy.maxMutableTailBytes)
        }
    }

    @Test func completionAndReplacementDoNotWaitForAnObsoleteLargeBurst() async throws {
        let streaming = StreamingText()
        let restored = String(repeating: "unfinished reply ", count: 20_000)
        streaming.enqueuePresentation(restored)
        #expect(!streaming.reconcileForCompletion(with: restored + " done"))
        streaming.clearLivePresentation()
        streaming.enqueuePresentation("the next turn")
        try await Task.sleep(for: .milliseconds(30))
        #expect(streaming.text == "the next turn")
        #expect(streaming.chunks.map(\.text) == ["the next turn"])
    }

    @Test func chunkPromotionUsesStrictMutableTailThreshold() {
        let exact = String(repeating: "a", count: StreamingChunkPolicy.maxMutableTailBytes)
        #expect(StreamingChunkPolicy.promotionBoundary(in: exact) == nil)

        let promoted = exact + "\n\nmore"
        #expect(StreamingChunkPolicy.promotionBoundary(in: promoted) != nil)
    }
}
