import Foundation
import Testing

@testable import Herm

@MainActor
private final class ManualCompactionRPCClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var duringCompress: (() -> Void)?
    var fails = true
    var resultStatus = "compressed"
    var resultMessage: String?
    var failureReason: String?
    private(set) var compressionCalls = 0
    private(set) var compressionParams: [String: Any] = [:]
    private(set) var warmupParams: [String: Any] = [:]
    private(set) var promptParams: [String: Any] = [:]
    var resumeResponse: [String: Any]?

    func connect() async throws {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        if method == "session.resume", let resumeResponse { return resumeResponse }
        if method == "prompt.submit" { promptParams = params }
        if method == "approval.pending" { warmupParams = params }
        guard method == "session.compress" else { return [:] }
        compressionCalls += 1
        compressionParams = params
        duringCompress?()
        if fails {
            throw NSError(
                domain: "Hermes", code: 408,
                userInfo: [
                    NSLocalizedDescriptionKey: "Hermes did not respond in time.", "HermesReason": failureReason as Any,
                ])
        }
        var result: [String: Any] = ["status": resultStatus]
        result["message"] = resultMessage
        return result
    }

    func close() {}
}

@MainActor
struct ManualCompactionTests {
    @Test func compressionUsesLongRunningRequestBudget() {
        #expect(HermesGateway.requestTimeout(for: "session.compress") == 1500)
        #expect(HermesGateway.requestTimeout(for: "session.mutate", params: ["operation": "compress"]) == 1500)
        #expect(HermesGateway.requestTimeout(for: "session.mutate", params: ["operation": "rename"]) == 15)
        #expect(HermesGateway.requestTimeout(for: "session.title") == 15)
        #expect(HermesGateway.requestTimeout(for: "file.attach") == 300)
        #expect(HermesGateway.requestTimeout(for: "image.attach_bytes") == 300)
        #expect(HermesGateway.requestTimeout(for: HermesFeatureIDs.ID.botRelayDeliver.rawValue) == 1500)
        #expect(HermesGateway.requestTimeout(for: "plugins.manage", params: ["action": "install"]) == 300)
        #expect(HermesGateway.requestTimeout(for: "plugins.manage", params: ["action": "list"]) == 45)
    }

    @Test(arguments: ["compress", "compact"])
    func timedOutManualCompactionDoesNotLeaveComposerCompacting(command: String) async throws {
        let client = ManualCompactionRPCClient()
        let model = DockModel(initialSessionID: "owner", rpcClient: client)
        client.duringCompress = {
            model.receiveGatewayEvent(
                "status.update", params: ["session_id": "owner", "payload": ["kind": "compressing"]])
        }
        model.draft = "/\(command)"
        model.send()
        try await waitUntil { model.messages.contains { $0.isError } && !model.isSending }
        #expect(client.compressionCalls == 1)
        #expect(model.messages.last?.text.contains("did not respond in time") == true)
        #expect(model.compactingSessionID == nil)
        #expect(model.status == .idle)
    }

    @Test(arguments: ["compress", "compact"])
    func acknowledgedManualCompactionClearsProgressWithoutTerminalEvent(command: String) async throws {
        let client = ManualCompactionRPCClient()
        client.fails = false
        let model = DockModel(initialSessionID: "owner", rpcClient: client)
        client.duringCompress = {
            model.receiveGatewayEvent(
                "status.update", params: ["session_id": "owner", "payload": ["kind": "compressing"]])
        }
        model.draft = "/\(command)"
        model.send()
        try await waitUntil { model.messages.contains { $0.text == "Context compressed." } && !model.isSending }
        #expect(client.compressionCalls == 1)
        #expect(model.compactingSessionID == nil)
        #expect(model.status == .idle)
    }

    @Test(arguments: ["pending", "aborted"])
    func reportedStatusDoesNotClaimSuccess(resultStatus: String) async throws {
        let client = ManualCompactionRPCClient()
        client.fails = false
        client.resultStatus = resultStatus
        let model = DockModel(initialSessionID: "owner", rpcClient: client)
        model.draft = "/compress"
        model.send()
        try await waitUntil { model.messages.count >= 2 && !model.isSending }
        #expect(!model.messages.contains { $0.text == "Context compressed." })
        #expect(model.messages.last?.isError == (resultStatus == "aborted"))
    }

    @Test(arguments: ["compressed", "noop", "aborted"])
    func scopedCompactionSettles(resultStatus: String) async throws {
        let client = ManualCompactionRPCClient()
        client.fails = false
        client.resultStatus = resultStatus
        let model = DockModel(initialSessionID: "bot_tip", rpcClient: client)
        model.sessionProfileID = "second"
        model.draft = "/compact decisions"
        model.send()
        try await waitUntil { model.messages.count >= 2 && !model.isSending }
        #expect(client.compressionCalls == 1)
        #expect(client.warmupParams["profile"] as? String == "second")
        #expect(client.compressionParams["profile"] as? String == "second")
        #expect(client.compressionParams["session_id"] as? String == "bot_tip")
        #expect(client.compressionParams["focus_topic"] as? String == "decisions")
        #expect(model.messages.last?.isError == (resultStatus == "aborted"))
        #expect((model.messages.last?.text == "Context compressed.") == (resultStatus == "compressed"))
        #expect(model.compactingSessionID == nil)
    }

    @Test func lateCompactionResultDoesNotModifyAnotherSession() async throws {
        let client = ManualCompactionRPCClient()
        client.fails = false
        let model = DockModel(initialSessionID: "bot_tip", rpcClient: client)
        client.duringCompress = {
            model.sessionResumeGeneration &+= 1
            model.sessionID = "other"
            model.messages = []
            model.isSending = true
            model.compactingSessionID = "other"
        }
        model.draft = "/compact"
        model.send()
        try await waitUntil { client.compressionCalls == 1 }
        await Task.yield()
        #expect(model.sessionID == "other")
        #expect(model.messages.isEmpty)
        #expect(model.isSending)
        #expect(model.compactingSessionID == "other")
    }

    @Test(arguments: ["compressed", "noop", "pending", "aborted", "unknown"])
    func sidebarCompactsFocusedBotOnItsClient(outcome: String) async {
        let owner = ManualCompactionRPCClient()
        let focused = ManualCompactionRPCClient()
        focused.fails = false
        focused.resultStatus = outcome
        let dock = DockModel(initialSessionID: "bot_tip", rpcClient: focused)
        dock.sessionProfileID = "second"
        let control = ControlCenterModel(
            rpc: HermesControlRPC(client: owner),
            capabilities: [
                CapabilityState(
                    id: "rpc-sessions", title: "Sessions", detail: "Available", isAvailable: true, recovery: nil)
            ])
        control.focusedConversation = dock
        let accepted = await control.compressActiveSession(focusTopic: "decisions")
        #expect(accepted == (outcome == "compressed"))
        #expect(owner.compressionCalls == 0)
        #expect(focused.compressionCalls == 1)
        #expect(focused.compressionParams["session_id"] as? String == "bot_tip")
        #expect(focused.compressionParams["profile"] as? String == "second")
        #expect(focused.compressionParams["focus_topic"] as? String == "decisions")
    }

    @Test(arguments: ["refused", "timeout", "blank-aborted"])
    func compactionReportsDistinctFailures(outcome: String) async throws {
        let client = ManualCompactionRPCClient()
        client.fails = outcome != "blank-aborted"
        client.failureReason = outcome == "refused" ? "session_busy" : nil
        client.resultStatus = "aborted"
        client.resultMessage = "   "
        let model = DockModel(initialSessionID: "owner", rpcClient: client)
        model.draft = "/compact"
        model.send()
        try await waitUntil { model.messages.contains { $0.isError } && !model.isSending }
        let text = try #require(model.messages.last?.text)
        switch outcome {
        case "refused":
            #expect(text.contains("Compaction was refused"))
            #expect(!text.contains("may still be running"))
        case "timeout":
            #expect(text.contains("could not confirm completion"))
            #expect(text.contains("may still be running"))
        default:
            #expect(text == "Compaction was aborted.")
        }
    }

    @Test(arguments: ["compressed", "aborted", "timeout"])
    func botMainChatCompactionSettlesAndCanSend(outcome: String) async throws {
        let client = ManualCompactionRPCClient()
        client.resumeResponse = [
            "session_id": "bot_tip", "session_key": BotService.canonicalBotChatTitle, "messages": [],
        ]
        client.fails = outcome == "timeout"
        client.resultStatus = outcome
        let model = DockModel(rpcClient: client)
        let bot = BotSummary(
            id: "second", name: "Assistant", title: nil, description: nil, model: nil, isActive: false,
            chat: nil, avatarURL: nil, preview: nil, lastActive: nil, isHidden: false, hasAvatar: false,
            isDefault: false)
        model.resumeBotChat(bot)
        try await waitUntil("resume") {
            model.sessionID == "bot_tip" && !model.isRestoringSession && model.sessionActionsReady
        }
        client.duringCompress = {
            model.receiveGatewayEvent(
                "status.update", params: ["session_id": "bot_tip", "payload": ["kind": "compressing"]])
        }
        model.draft = "/compact decisions"
        model.send()
        try await waitUntil("compact") { client.compressionCalls == 1 && !model.isSending }
        #expect(client.warmupParams["session_id"] as? String == "bot_tip")
        #expect(client.warmupParams["profile"] as? String == "second")
        #expect(client.compressionParams["session_id"] as? String == "bot_tip")
        #expect(client.compressionParams["profile"] as? String == "second")
        #expect(client.compressionParams["focus_topic"] as? String == "decisions")
        #expect(model.messages.filter { $0.text == "Context compressed." }.count == (outcome == "compressed" ? 1 : 0))
        #expect(model.messages.last?.isError == (outcome != "compressed"))
        #expect(model.compactingSessionID == nil)
        model.draft = "Follow up"
        model.send()
        try await waitUntil("follow-up") { !client.promptParams.isEmpty }
        #expect(client.promptParams["session_id"] as? String == "bot_tip")
        #expect(client.promptParams["profile"] as? String == "second")
        let submitted = try #require(client.promptParams["text"] as? String)
        let file = DesignFile(profile: bot.id, session: BotService.canonicalBotChatTitle)
        #expect(submitted == DesignCommand.prompt("Follow up", file: file))
        #expect(GenerativeUIIntegration.displayUserText(submitted) == "Follow up")
    }

    private func waitUntil(_ stage: String = "compaction", _ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Manual compaction did not settle at \(stage)")
        throw CancellationError()
    }
}
