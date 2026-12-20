import Foundation
import Testing

@testable import Herm

@MainActor
private final class DirectBotRoutingRPCClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var onResume: (() -> Void)?
    var onSubmit: (() -> Void)?
    var resumeResult: [String: Any]?
    var submitError: Error?
    var onFetchHTTP: ((String) async throws -> [String: Any])?
    private(set) var requests: [(method: String, params: [String: Any])] = []

    func connect() async throws {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        requests.append((method, params))
        switch method {
        case "profiles.list":
            return ["profiles": [["id": "default", "display_name": "Pilot"]]]
        case "session.resume":
            onResume?()
            return resumeResult ?? [
                "session_id": "recipient-chat", "resumed": params["session_id"] ?? "",
                "info": ["profile_name": params["profile"] ?? "default"], "running": false,
            ]
        case "prompt.submit":
            onSubmit?()
            if let submitError { throw submitError }
            return ["status": "streaming"]
        default:
            return [:]
        }
    }

    func close() {}

    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        try await onFetchHTTP?(path) ?? [:]
    }
}

@MainActor
struct DirectBotRoutingTests {
    private var pilot: BotSummary {
        BotSummary(
            id: "default", name: "Pilot", title: nil, description: nil, model: nil,
            isActive: true, chat: nil, avatarURL: nil, preview: nil, lastActive: nil,
            isHidden: false, hasAvatar: false, isDefault: true)
    }

    private func pickPilot(in model: DockModel) {
        let controller = ComposerCompletionController()
        model.draft = "@ne"
        controller.configure(
            model: model, botMode: BotModeModel(), text: { model.draft },
            apply: { text, _ in model.draft = text },
            onBotSelected: { model.composer.selectBot($0.bot, range: $0.range) })
        controller.update(for: model.draft, caret: model.draft.utf16.count)
        let items = ComposerCompletion.mentionResult(
            from: ["items": [["text": "@Pilot"]]],
            bots: [ComposerCompletionItem(text: "@default", display: "Pilot", meta: "", group: "", bot: pilot)]
        ).items
        controller.accept(items[0])
        model.draft += "hey"
    }

    private func model(_ rpc: DirectBotRoutingRPCClient) -> DockModel {
        DockModel(
            initialSessionID: "zephyr-chat",
            botActivityFileURL: FileManager.default.temporaryDirectory.appendingPathComponent(
                "direct-bot-\(UUID().uuidString).json"),
            rpcClient: rpc)
    }

    private func waitForSubmission(_ rpc: DirectBotRoutingRPCClient) async {
        for _ in 0..<50 where !rpc.requests.contains(where: { $0.method == "prompt.submit" }) {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func pressingEnterOnAFullyTypedPickerRowStillSelectsTheBot() async {
        let rpc = DirectBotRoutingRPCClient()
        let model = model(rpc)
        defer { model.shutdown() }
        let bots = BotModeModel()
        bots.bind(to: rpc, capabilityAvailable: true)
        await bots.refreshNow(force: true)
        bots.searchText = "Zephyr"
        #expect(bots.visibleBots.isEmpty)
        let controller = ComposerCompletionController()
        controller.configure(
            model: model, botMode: bots, text: { model.draft }, apply: { text, _ in model.draft = text },
            onBotSelected: { model.composer.selectBot($0.bot, range: $0.range) })
        model.draft = "@default"
        controller.update(for: model.draft, caret: model.draft.utf16.count)

        #expect(controller.result.items.first?.display == "Pilot")
        #expect(controller.result.items.first?.text == "@default")
        #expect(controller.handleKey(.enter))
        #expect(model.composer.selectedBots.map(\.id) == ["default"])
        #expect(model.draft == "@default ")
        #expect(!rpc.requests.contains { $0.method == "prompt.submit" })
    }

    @Test func pickerAcceptanceMarksOnlyTheTokenAtItsCaret() {
        let rpc = DirectBotRoutingRPCClient()
        let model = model(rpc)
        defer { model.shutdown() }
        let controller = ComposerCompletionController()
        controller.configure(
            model: model, botMode: BotModeModel(), text: { model.draft }, apply: { text, _ in model.draft = text },
            onBotSelected: { model.composer.selectBot($0.bot, range: $0.range) })
        model.draft = "@default and @ne hey"
        controller.update(for: model.draft, caret: 16)
        controller.accept(ComposerCompletionItem(text: "@default", display: "Pilot", meta: "", group: "", bot: pilot))

        #expect(model.draft == "@default and @default hey")
        #expect(model.composer.botMentions.map(\.range) == [NSRange(location: 13, length: 8)])
    }

    @Test func pickerSelectionRoutesToItsHermesProfileAfterTheRosterChanges() async throws {
        let rpc = DirectBotRoutingRPCClient()
        let model = model(rpc)
        defer { model.shutdown() }
        model.sessionProfileID = "zephyr"
        pickPilot(in: model)

        model.submitComposerInput(bots: [])
        await waitForSubmission(rpc)

        let submit = try #require(rpc.requests.first { $0.method == "prompt.submit" })
        #expect(submit.params["session_id"] as? String == "recipient-chat")
        #expect(submit.params["profile"] as? String == "default")
        #expect(submit.params["text"] as? String == "hey")
        #expect(model.messages.first?.text == "@default hey")
        #expect(model.messages.first?.botMentions.map(\.bot.id) == ["default"])
        #expect(model.composer.selectedBots.isEmpty)
        model.receiveGatewayEvent(
            "message.complete", params: ["session_id": "recipient-chat", "payload": ["text": "Hello from Pilot."]])
        #expect(model.messages.last?.botProfileID == "default")
        #expect(model.messages.last?.botDisplayName == "Pilot")
    }

    @Test func typedHandleRoutesWithoutPickerMetadata() async throws {
        let rpc = DirectBotRoutingRPCClient()
        let model = model(rpc)
        defer { model.shutdown() }
        model.draft = "@default hey"

        model.submitComposerInput(bots: [pilot])
        await waitForSubmission(rpc)

        #expect(model.messages.first?.text == "@default hey")
        #expect(model.messages.first?.botMentions.isEmpty == true)
        #expect(rpc.requests.last?.params["profile"] as? String == "default")
    }

    @Test func unopenedBotChatSendsOriginalTextWithoutLoadingVisualContext() async throws {
        let rpc = DirectBotRoutingRPCClient()
        let model = model(rpc)
        defer { model.shutdown() }
        let request = "Create an interactive savings calculator"
        var requestedVisualContext = false
        model.richGenerationContextProvider = { destination in
            requestedVisualContext = true
            return RichGenerationContext(profileID: destination.profileID, sessionID: destination.sessionID)
        }

        model.sendDirectBotRequest(
            profileID: "default", displayName: "Pilot", text: request, chatSessionID: "recipient-chat")
        await waitForSubmission(rpc)

        let submit = try #require(rpc.requests.first { $0.method == "prompt.submit" })
        #expect(
            submit.params["text"] as? String
                == request)
        #expect(!requestedVisualContext)
        #expect(model.sessionID == "zephyr-chat")
        #expect(model.messages.first?.text == "@Pilot " + request)
    }

    @Test func pickedBotOwnsDeliveryWhenTheRequestAlsoTypesAnotherHandle() async throws {
        let rpc = DirectBotRoutingRPCClient()
        let model = model(rpc)
        defer { model.shutdown() }
        pickPilot(in: model)
        model.draft += ", ask @zephyr about the audit"
        let zephyr = BotSummary(
            id: "zephyr", name: "Zephyr", title: nil, description: nil, model: nil, isActive: false, chat: nil,
            avatarURL: nil, preview: nil, lastActive: nil, isHidden: false, hasAvatar: false, isDefault: false)

        model.submitComposerInput(bots: [pilot, zephyr])
        await waitForSubmission(rpc)

        #expect(rpc.requests.last?.params["profile"] as? String == "default")
        #expect(model.messages.first?.botMentions.map(\.bot.id) == ["default"])
    }

    @Test func queuedPickerSelectionKeepsItsRecipientAndDoesNotConsumeTheNextDraft() async throws {
        let rpc = DirectBotRoutingRPCClient()
        let model = model(rpc)
        defer { model.shutdown() }
        model.status = .working
        model.isSending = true
        model.draft = "Earlier message"
        model.queueDraft()
        pickPilot(in: model)
        model.submitComposerInput(bots: [pilot])
        #expect(model.currentSessionQueuedPrompts.last?.botRecipient?.id == "default")
        #expect(model.currentSessionQueuedPrompts.last?.botMentions.map(\.bot.id) == ["default"])
        #expect(!model.canSteerQueuedPrompt(try #require(model.currentSessionQueuedPrompts.last)))
        model.draft = "Later message"
        model.submitComposerInput(bots: [])
        model.draft = "Unsent draft"
        for count in 1...2 {
            model.receiveGatewayEvent(
                "message.complete", params: ["session_id": "zephyr-chat", "payload": ["text": "Done"]])
            for _ in 0..<50 where rpc.requests.filter({ $0.method == "prompt.submit" }).count < count {
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        let submits = rpc.requests.filter { $0.method == "prompt.submit" }
        #expect(submits.count == 2)
        #expect(submits.last?.params["session_id"] as? String == "recipient-chat")
        #expect(submits.last?.params["profile"] as? String == "default")
        #expect(model.currentSessionQueuedPrompts.map(\.text) == ["Later message"])
        #expect(model.draft == "Unsent draft")
        #expect(model.messages.last?.botMentions.map(\.bot.id) == ["default"])

        model.receiveGatewayEvent(
            "message.complete", params: ["session_id": "recipient-chat", "payload": ["text": "Hello"]])
        for _ in 0..<50 where rpc.requests.filter({ $0.method == "prompt.submit" }).count < 3 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(rpc.requests.last { $0.method == "prompt.submit" }?.params["session_id"] as? String == "zephyr-chat")
        #expect(model.draft == "Unsent draft")
    }

    @Test func unsupportedPickerPayloadKeepsTheDraftInsteadOfAskingTheCurrentBot() {
        let rpc = DirectBotRoutingRPCClient()
        let model = model(rpc)
        defer { model.shutdown() }
        pickPilot(in: model)
        model.pendingPDFURLs = [URL(fileURLWithPath: "/tmp/mention-document.pdf")]

        model.submitComposerInput(bots: [pilot])

        #expect(rpc.requests.isEmpty)
        #expect(model.draft == "@default hey")
        #expect(model.composer.selectedBots.map(\.id) == ["default"])
        #expect(model.pendingAttachmentError?.contains("text only") == true)
    }

    @Test(arguments: ["@default start working on RO2 using /cpipe", "hey @default start working on RO2 using /cpipe"])
    func leadingAndEmbeddedMentionsSubmitToTheNamedBot(text: String) async throws {
        let rpc = DirectBotRoutingRPCClient()
        let model = model(rpc)
        defer { model.shutdown() }
        model.sessionProfileID = "zephyr"
        model.draft = text
        let pilot = BotSummary(
            id: "default", name: "Pilot", title: nil, description: nil, model: nil,
            isActive: true, chat: nil, avatarURL: nil, preview: nil, lastActive: nil,
            isHidden: false, hasAvatar: false, isDefault: true)

        model.submitComposerInput(bots: [pilot])
        await waitForSubmission(rpc)

        let resume = try #require(rpc.requests.first(where: { $0.method == "session.resume" }))
        #expect(resume.params["profile"] as? String == "default")
        #expect(resume.params["session_id"] as? String == "Bot Chat")
        let submit = try #require(rpc.requests.first(where: { $0.method == "prompt.submit" }))
        #expect(submit.params["profile"] as? String == "default")
        #expect(submit.params["session_id"] as? String == "recipient-chat")
        #expect((submit.params["text"] as? String)?.contains("start working on RO2 using /cpipe") == true)
        #expect(!rpc.requests.contains(where: { $0.method == "bot_relay.deliver" }))
        #expect(model.sessionID == "zephyr-chat")
        #expect(model.sessionProfileID == "zephyr")

        model.receiveGatewayEvent(
            "message.complete", params: ["session_id": "recipient-chat", "payload": ["text": "I’ll handle RO2."]])
        #expect(model.messages.last?.text == "I’ll handle RO2.")
        #expect(model.messages.last?.botProfileID == "default")
        #expect(model.messages.last?.botDisplayName == "Pilot")
        #expect(model.botActivityBySessionID["zephyr-chat"]?.first?.state == .completed)
    }

    @Test func explicitBotChatIsValidatedBeforeOneSubmission() async throws {
        let rpc = DirectBotRoutingRPCClient()
        let model = model(rpc)
        defer { model.shutdown() }

        model.sendDirectBotRequest(
            profileID: "lumen", displayName: "Lumen", text: "audit", chatSessionID: "lumen-chat")
        await waitForSubmission(rpc)

        #expect(rpc.requests.map(\.method) == ["session.resume", "prompt.submit"])
        #expect(rpc.requests.first?.params["session_id"] as? String == "lumen-chat")
        #expect(rpc.requests.last?.params["profile"] as? String == "lumen")
        #expect(model.botActivityBySessionID["zephyr-chat"]?.first?.botChatSessionID == "recipient-chat")
    }

    @Test func botRequestDuringBusyTurnDoesNotIdleTheCurrentBot() async throws {
        let rpc = DirectBotRoutingRPCClient()
        let model = model(rpc)
        defer { model.shutdown() }
        model.status = .working
        model.isSending = true

        model.sendDirectBotRequest(profileID: "default", displayName: "Pilot", text: "start task 4")
        await waitForSubmission(rpc)
        model.receiveGatewayEvent(
            "message.complete", params: ["session_id": "recipient-chat", "payload": ["text": "Done"]])

        #expect(model.messages.last?.botDisplayName == "Pilot")
        #expect(model.status == .working)
        #expect(model.isSending)
    }

    @Test func unrelatedEventsCannotSupplyTheMentionedBotsReply() async throws {
        let rpc = DirectBotRoutingRPCClient()
        let model = model(rpc)
        defer { model.shutdown() }
        model.sendDirectBotRequest(profileID: "lumen", displayName: "Lumen", text: "audit")
        await waitForSubmission(rpc)

        model.receiveGatewayEvent(
            "message.complete", params: ["session_id": "unrelated", "payload": ["text": "Wrong bot"]])
        #expect(model.messages.count == 1)
        #expect(model.botActivityBySessionID["zephyr-chat"]?.first?.state == .working)
    }

    @Test func streamedReplyCompletesOnceWithoutCompletionText() async throws {
        let rpc = DirectBotRoutingRPCClient()
        let model = model(rpc)
        defer { model.shutdown() }
        model.sendDirectBotRequest(profileID: "lumen", displayName: "Lumen", text: "audit")
        await waitForSubmission(rpc)

        model.receiveGatewayEvent(
            "message.delta", params: ["session_id": "recipient-chat", "payload": ["text": "Audit "]])
        model.receiveGatewayEvent(
            "message.delta", params: ["session_id": "recipient-chat", "payload": ["delta": "complete."]])
        for _ in 0..<2 {
            model.receiveGatewayEvent(
                "message.complete", params: ["session_id": "recipient-chat", "payload": ["text": ""]])
        }
        #expect(model.messages.map(\.text) == ["@Lumen audit", "Audit complete."])
        #expect(model.botActivityBySessionID["zephyr-chat"]?.first?.result == "Audit complete.")
    }

    @Test func mentionedBotActivityReachesTheLoadingAreaAndSurvivesNavigation() async throws {
        let rpc = DirectBotRoutingRPCClient()
        let model = model(rpc)
        defer { model.shutdown() }
        model.sendDirectBotRequest(profileID: "default", displayName: "Pilot", text: "audit")
        await waitForSubmission(rpc)
        let id = try #require(model.pendingBotMentions.first?.id)
        let source = ConversationTranscriptSource(
            model: model, bots: BotModeModel(), actions: ConversationMessageActionState(), voice: VoiceOutput(),
            coordinator: ConversationTranscriptCoordinator())
        model.receiveGatewayEvent(
            "tool.call",
            params: [
                "session_id": "recipient-chat",
                "payload": ["name": "read_file", "arguments": ["path": "README.md"]],
            ])
        source.refresh()
        #expect(source.snapshot.context.botSteps == [id: "Read README.md"])
        #expect(source.snapshot.context.mentionMoods == ["default": .tool])
        #expect(model.activeToolCalls.isEmpty)
        model.receiveGatewayEvent(
            "tool.call", params: ["session_id": "unrelated", "payload": ["name": "terminal"]])
        await model.refreshBotLiveSteps()
        #expect(model.botLiveSteps == [id: "Read README.md"])

        model.newChat()
        model.receiveGatewayEvent(
            "tool.start",
            params: [
                "session_id": "recipient-chat",
                "payload": ["tool_name": "terminal", "args_text": #"{"command":"swift build"}"#],
            ])
        source.refresh()
        #expect(source.snapshot.context.botSteps.isEmpty)
        #expect(source.snapshot.context.mentionMoods.isEmpty)
        #expect(model.messages.isEmpty)
        rpc.resumeResult = ["session_id": "zephyr-chat", "messages": [], "running": false]
        #expect(
            await model.resumeSession(
                HermesSession(
                    id: "zephyr-chat", title: "Zephyr", preview: "", startedAt: nil, messageCount: 0, source: "herm"),
                reportFailure: true))
        source.refresh()
        #expect(source.snapshot.context.botSteps == [id: "Run swift build"])

        model.receiveGatewayEvent(
            "message.complete", params: ["session_id": "recipient-chat", "payload": ["text": "Done"]])
        source.refresh()
        #expect(source.snapshot.context.botSteps.isEmpty)
        #expect(model.botLiveSteps[id] == nil)
    }

    @Test func mentionActivityUsesReportedPhasesWithoutReasoningOrToolOutput() {
        #expect(DockModel.botMentionActivity(type: "message.delta", payload: [:])?.mood == .replying)
        #expect(DockModel.botMentionActivity(type: "approval.request", payload: [:])?.mood == .approval)
        #expect(DockModel.botMentionActivity(type: "clarify.request", payload: [:])?.mood == .clarify)
        for type in ["reasoning.start", "reasoning.delta", "thinking.delta"] {
            #expect(DockModel.botMentionActivity(type: type, payload: ["text": "Private thought"])?.title == "Thinking")
        }
        #expect(DockModel.botMentionActivity(type: "message.delta", payload: [:])?.title == "Responding")
        #expect(DockModel.botMentionActivity(type: "approval.request", payload: [:])?.title == "Waiting for approval")
        #expect(DockModel.botMentionActivity(type: "clarify.request", payload: [:])?.title == "Waiting for your answer")
        #expect(DockModel.botMentionActivity(type: "tool.result", payload: ["output": "Raw output"]) == nil)
        for type in ["tool.call", "tool.start", "tool.use", "tool_use"] {
            #expect(
                DockModel.botMentionActivity(
                    type: type, payload: ["name": "read_file", "args": ["path": "README.md"]])?.title
                    == "Read README.md")
        }
    }

    @Test(arguments: [false, true])
    func handoffPollingCannotOverwriteNewerMentionActivity(completesDuringRead: Bool) async throws {
        let rpc = DirectBotRoutingRPCClient()
        let model = model(rpc)
        defer { model.shutdown() }
        model.sendDirectBotRequest(profileID: "default", displayName: "Pilot", text: "audit")
        await waitForSubmission(rpc)
        let id = try #require(model.pendingBotMentions.first?.id)
        model.botLiveSteps[id] = "Earlier step"
        model.insertBotActivity(
            BotActivityRecord(
                id: "bot-dispatch:other", originSessionID: "zephyr-chat", botID: "lumen", botName: "Lumen",
                summary: "Other work", state: .working, botChatSessionID: "other-recipient"))
        rpc.onFetchHTTP = { _ in
            model.receiveGatewayEvent(
                completesDuringRead ? "message.complete" : "thinking.delta",
                params: ["session_id": "recipient-chat", "payload": ["text": "Done"]])
            return ["messages": []]
        }
        await model.refreshBotLiveSteps()
        #expect(model.botLiveSteps[id] == (completesDuringRead ? nil : "Thinking"))
    }

    @Test func splitChatsShareBotActivityReadsForTheSameGatewayPath() async {
        let rpc = DirectBotRoutingRPCClient()
        let cache = SessionTranscriptCache()
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let panes = (0..<3).map { index in
            DockModel(
                initialSessionID: "origin-\(index)",
                botActivityFileURL: scratch.appendingPathComponent("pane-\(index)/bots.json"), loadArchives: false,
                rpcClient: rpc, sessionTranscriptCache: cache)
        }
        defer {
            for pane in panes { pane.shutdown() }
            try? FileManager.default.removeItem(at: scratch)
        }
        var requestedPaths: [String] = []
        let dispatchedAt = Date()
        rpc.onFetchHTTP = { path in
            requestedPaths.append(path)
            await Task.yield()
            if path.hasPrefix("/api/sessions?") {
                return ["sessions": [["id": "bot-run", "started_at": dispatchedAt.timeIntervalSince1970]]]
            }
            return [
                "messages": [
                    ["role": "assistant", "tool_calls": [["name": "read_file", "input": ["path": "notes.md"]]]]
                ]
            ]
        }
        for (index, pane) in panes.enumerated() {
            pane.insertBotActivity(
                BotActivityRecord(
                    id: "bot-dispatch:\(index)", originSessionID: "origin-\(index)", botID: "worker",
                    botName: "Worker", summary: "Review notes", state: .working, createdAt: dispatchedAt))
        }

        async let first: Void = panes[0].refreshBotLiveSteps()
        async let second: Void = panes[1].refreshBotLiveSteps()
        async let third: Void = panes[2].refreshBotLiveSteps()
        _ = await (first, second, third)
        #expect(requestedPaths.count == 2)
        #expect(requestedPaths.last?.contains("inline_images=false") == true)
        for (index, pane) in panes.enumerated() {
            #expect(pane.botLiveSteps["bot-dispatch:\(index)"] == "Read notes.md")
        }
    }

    @Test func streamingCrewRetainsMentionUntilRecipientFinishes() async {
        let rpc = DirectBotRoutingRPCClient()
        let model = model(rpc)
        defer { model.shutdown() }
        model.sendDirectBotRequest(profileID: "default", displayName: "Pilot", text: "audit")
        await waitForSubmission(rpc)
        let followUp = ChatMessage(role: .user, text: "Second request")
        let reply = ChatMessage(role: .hermes, text: "")
        model.messages.append(contentsOf: [followUp, reply])
        model.streamingMessageID = reply.id
        let source = ConversationTranscriptSource(
            model: model, bots: BotModeModel(), actions: ConversationMessageActionState(),
            voice: VoiceOutput(), coordinator: ConversationTranscriptCoordinator())
        let roster = [pilot.id: pilot]
        #expect(source.snapshot.context.streamingID == reply.id)
        #expect(source.snapshot.context.streamingCrew(botsByID: roster) == [pilot])
        let dispatch = BotActivityRecord(
            id: "bot-dispatch:other", originSessionID: "zephyr-chat", botID: pilot.id, botName: pilot.name,
            summary: "Other work", state: .working)
        model.insertBotActivity(dispatch)
        source.refresh()
        #expect(source.snapshot.context.streamingCrew(botsByID: roster) == [pilot])
        model.updateBotActivity(id: dispatch.id, state: .completed)
        model.receiveGatewayEvent(
            "message.complete", params: ["session_id": "recipient-chat", "payload": ["text": "Done"]])
        source.refresh()
        let expected = ["@Pilot audit", "Done", followUp.text, reply.text]
        #expect(model.messages.map(\.text) == expected)
        model.messages = [followUp, reply]
        model.mergePersistedBotActivities(for: ["zephyr-chat"])
        model.mergePersistedBotActivities(for: ["zephyr-chat"])
        #expect(model.messages.map(\.text) == expected)
        #expect(source.snapshot.context.streamingCrew(botsByID: roster).isEmpty)
        #expect(source.snapshot.context.streamingID == reply.id)
    }

    @Test func mentionLoadingAreaIncludesTheReplyingBotsOwnActivity() {
        let row = BotCrewRow(
            from: pilot, partners: [], since: .now, repliesToUser: true, steps: ["default": "Read README.md"])
        #expect(row.activitySteps.map(\.bot.id) == ["default"])
        #expect(row.activitySteps.map(\.step) == ["Read README.md"])
        let handoff = BotCrewRow(from: pilot, partners: [], since: .now, steps: ["default": "Old lead step"])
        #expect(handoff.activitySteps.isEmpty)
    }

    @Test(arguments: [false, true])
    func mentionedBotReplySurvivesSessionNavigation(completesWhileAway: Bool) async throws {
        let rpc = DirectBotRoutingRPCClient()
        let model = model(rpc)
        defer { model.shutdown() }
        model.sessionProfileID = "zephyr"
        model.sendDirectBotRequest(profileID: "lumen", displayName: "Lumen", text: "audit")
        await waitForSubmission(rpc)
        model.receiveGatewayEvent(
            "message.delta", params: ["session_id": "recipient-chat", "payload": ["delta": "Audit "]])

        rpc.resumeResult = ["session_id": "other-chat", "messages": [], "running": false]
        #expect(
            await model.resumeSession(
                HermesSession(
                    id: "other-chat", title: "Other", preview: "", startedAt: nil, messageCount: 0, source: "herm"),
                reportFailure: true))
        #expect(model.botActivityBySessionID["zephyr-chat"]?.first?.state == .working)
        #expect(model.pendingBotMentions.isEmpty)
        if completesWhileAway {
            model.receiveGatewayEvent(
                "message.complete", params: ["session_id": "recipient-chat", "payload": ["text": "Audit complete."]])
        }
        #expect(model.messages.isEmpty)

        rpc.resumeResult = ["session_id": "zephyr-chat", "messages": [], "running": false]
        #expect(
            await model.resumeSession(
                HermesSession(
                    id: "zephyr-chat", title: "Zephyr", preview: "", startedAt: nil, messageCount: 0, source: "herm"),
                reportFailure: true))
        if !completesWhileAway {
            #expect(model.pendingBotMentions.map(\.botID) == ["lumen"])
            model.receiveGatewayEvent(
                "message.delta", params: ["session_id": "recipient-chat", "payload": ["delta": "complete."]])
            model.receiveGatewayEvent(
                "message.complete", params: ["session_id": "recipient-chat", "payload": ["text": ""]])
        }
        model.mergePersistedBotActivities(for: ["zephyr-chat"])
        #expect(model.messages.map(\.text) == ["@Lumen audit", "Audit complete."])
        #expect(model.messages.last?.botProfileID == "lumen")
        #expect(model.messages.last?.botDisplayName == "Lumen")
        #expect(model.pendingBotMentions.isEmpty)
    }

    @Test func identicalDeliveriesFromDifferentBotsSurviveTranscriptRefresh() {
        let model = model(DirectBotRoutingRPCClient())
        defer { model.shutdown() }
        model.messages = [
            ChatMessage(role: .hermes, text: "Done", botProfileID: "zephyr", botDisplayName: "Zephyr"),
            ChatMessage(role: .hermes, text: "Done", botProfileID: "default", botDisplayName: "Pilot"),
        ]
        model.projectBotMessagesIntoActivity()
        model.messages = []
        model.mergePersistedBotActivities(for: ["zephyr-chat"])
        model.mergePersistedBotActivities(for: ["zephyr-chat"])
        #expect(model.messages.map(\.botProfileID) == ["zephyr", "default"])
    }

    @Test func mentionedBotReplyRehydratesFromSavedActivity() async throws {
        let rpc = DirectBotRoutingRPCClient()
        let model = model(rpc)
        defer { model.shutdown() }
        let report = "    Audit complete.\n"
        model.sendDirectBotRequest(profileID: "lumen", displayName: "Lumen", text: "first audit")
        await waitForSubmission(rpc)
        model.receiveGatewayEvent(
            "message.delta", params: ["session_id": "recipient-chat", "payload": ["delta": report]])
        model.receiveGatewayEvent(
            "message.complete", params: ["session_id": "recipient-chat", "payload": ["text": ""]])
        model.sendDirectBotRequest(profileID: "default", displayName: "Pilot", text: "second audit")
        for _ in 0..<50 where rpc.requests.filter({ $0.method == "prompt.submit" }).count < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        model.newChat()
        model.receiveGatewayEvent(
            "message.delta", params: ["session_id": "recipient-chat", "payload": ["delta": report]])
        model.receiveGatewayEvent(
            "message.complete", params: ["session_id": "recipient-chat", "payload": ["text": ""]])
        model.shutdown()

        let restored = DockModel(botActivityFileURL: model.botActivityStore.fileURL, rpcClient: rpc)
        defer { restored.shutdown() }
        rpc.resumeResult = ["session_id": "zephyr-chat", "messages": [], "running": false]
        #expect(
            await restored.resumeSession(
                HermesSession(
                    id: "zephyr-chat", title: "Zephyr", preview: "", startedAt: nil, messageCount: 0, source: "herm"),
                reportFailure: true))
        #expect(restored.messages.map(\.text) == ["@Lumen first audit", report, "@Pilot second audit", report])
        #expect(restored.messages.filter { $0.role == .hermes }.map(\.botProfileID) == ["lumen", "default"])
    }

    @Test func botCompletionDuringNavigationStaysOutOfTheLoadingConversation() async {
        let rpc = DirectBotRoutingRPCClient()
        let model = model(rpc)
        defer { model.shutdown() }
        model.sendDirectBotRequest(profileID: "lumen", displayName: "Lumen", text: "audit")
        await waitForSubmission(rpc)
        rpc.onResume = {
            model.receiveGatewayEvent(
                "message.complete", params: ["session_id": "recipient-chat", "payload": ["text": "Audit complete."]])
            #expect(model.messages.isEmpty)
        }
        rpc.resumeResult = ["session_id": "other-chat", "messages": [], "running": false]
        #expect(
            await model.resumeSession(
                HermesSession(
                    id: "other-chat", title: "Other", preview: "", startedAt: nil, messageCount: 0, source: "herm"),
                reportFailure: true))
        #expect(model.messages.isEmpty)
        #expect(model.botActivityBySessionID["zephyr-chat"]?.first?.result == "Audit complete.")
    }

    @Test func rehydratedBotRequestPrecedesItsReplyWhenTimestampsMatch() {
        let model = model(DirectBotRoutingRPCClient())
        defer { model.shutdown() }
        let timestamp = Date(timeIntervalSince1970: 1_000)
        model.insertBotActivity(
            BotActivityRecord(
                originSessionID: "zephyr-chat", botID: "lumen", botName: "Lumen", summary: "audit",
                state: .completed, createdAt: timestamp, updatedAt: timestamp, result: "Audit complete."))
        model.mergePersistedBotActivities(for: ["zephyr-chat"])
        #expect(model.messages.map(\.text) == ["@Lumen audit", "Audit complete."])
    }

    @Test func submissionFailureAfterNavigationUpdatesOnlyTheOriginActivity() async throws {
        let rpc = DirectBotRoutingRPCClient()
        let model = model(rpc)
        defer { model.shutdown() }
        rpc.onSubmit = { model.newChat() }
        rpc.submitError = NSError(domain: "Hermes", code: 408, userInfo: [NSLocalizedDescriptionKey: "connection lost"])
        model.sendDirectBotRequest(profileID: "default", displayName: "Pilot", text: "audit")
        await waitForSubmission(rpc)
        #expect(model.messages.isEmpty)
        #expect(model.botActivityBySessionID["zephyr-chat"]?.first?.state == .failed)
        #expect(
            model.botActivityBySessionID["zephyr-chat"]?.first?.result?.contains("submission was not confirmed") == true
        )
        rpc.onSubmit = nil
        rpc.resumeResult = ["session_id": "zephyr-chat", "messages": [], "running": false]
        #expect(
            await model.resumeSession(
                HermesSession(
                    id: "zephyr-chat", title: "Zephyr", preview: "", startedAt: nil, messageCount: 0, source: "herm"),
                reportFailure: true))
        #expect(model.messages.last?.isError == true)
        #expect(model.messages.last?.botProfileID == "default")
    }

    @Test(arguments: ["wrong-session", "wrong-profile", "busy"])
    func unconfirmedOrBusyDestinationsNeverReceiveTheMessage(reason: String) async throws {
        let rpc = DirectBotRoutingRPCClient()
        rpc.resumeResult = [
            "session_id": "recipient-chat", "resumed": reason == "wrong-session" ? "other" : "Bot Chat",
            "profile": reason == "wrong-profile" ? "zephyr" : "default", "running": reason == "busy",
        ]
        let model = model(rpc)
        defer { model.shutdown() }
        model.sendDirectBotRequest(profileID: "default", displayName: "Pilot", text: "start task 4")
        for _ in 0..<50 where model.messages.last?.isError != true {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.messages.last?.isError == true)
        #expect(!rpc.requests.contains(where: { $0.method == "prompt.submit" }))
        #expect(model.botActivityBySessionID["zephyr-chat"]?.first?.state == .failed)
    }

    @Test func submissionFailureNeverRetriesOrUsesTheCurrentBot() async throws {
        let rpc = DirectBotRoutingRPCClient()
        rpc.submitError = NSError(domain: "Hermes", code: 408, userInfo: [NSLocalizedDescriptionKey: "connection lost"])
        let model = model(rpc)
        defer { model.shutdown() }
        model.sendDirectBotRequest(profileID: "default", displayName: "Pilot", text: "start task 4")
        for _ in 0..<50 where model.messages.last?.isError != true {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(rpc.requests.map(\.method) == ["session.resume", "prompt.submit"])
        #expect(model.messages.last?.isError == true)
        #expect(model.sessionID == "zephyr-chat")
    }

    @Test func recipientFailureIsAttributedToTheMentionedBot() async throws {
        let rpc = DirectBotRoutingRPCClient()
        let model = model(rpc)
        defer { model.shutdown() }
        model.sendDirectBotRequest(profileID: "default", displayName: "Pilot", text: "start task 4")
        await waitForSubmission(rpc)
        model.receiveGatewayEvent(
            "error", params: ["session_id": "recipient-chat", "payload": ["error": "Request failed"]])
        #expect(model.messages.last?.isError == true)
        #expect(model.messages.last?.botDisplayName == "Pilot")
        #expect(model.botActivityBySessionID["zephyr-chat"]?.first?.state == .failed)
    }

    @Test(arguments: [nil, "recipient-chat"] as [String?])
    func switchingChatsDuringResumePreventsSubmission(chatSessionID: String?) async throws {
        let rpc = DirectBotRoutingRPCClient()
        let model = model(rpc)
        defer { model.shutdown() }
        rpc.onResume = { model.newChat() }
        model.sendDirectBotRequest(
            profileID: "default", displayName: "Pilot", text: "start task 4", chatSessionID: chatSessionID)
        for _ in 0..<50 where !rpc.requests.contains(where: { $0.method == "session.resume" }) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(!rpc.requests.contains(where: { $0.method == "prompt.submit" }))
        #expect(model.messages.isEmpty)
        #expect(model.botActivityBySessionID["zephyr-chat"]?.first?.state == .canceled)
    }

    @Test func everyBotReceivesTheCurrentSessionContext() {
        let context = [
            ChatMessage(role: .user, text: "Review origin."), ChatMessage(role: .hermes, text: "Repository loaded."),
        ]
        let message = DockModel.botRelayMessage(request: "check security", transcript: context)
        #expect(message.contains("User: Review origin."))
        #expect(message.contains("Assistant: Repository loaded."))
        #expect(message.contains("Respond to this request: check security"))
    }
}
