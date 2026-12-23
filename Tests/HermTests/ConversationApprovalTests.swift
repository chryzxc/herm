import AppKit
import Foundation
import SwiftUI
import Testing

@testable import Herm

@MainActor
private final class ConversationApprovalRPC: HermesRPCClientProtocol {
    var nativeVerified = false
    var onEvent: ((String, [String: Any]) -> Void)?
    var requests: [(String, [String: Any])] = []
    var response: CheckedContinuation<[String: Any], Error>?
    var approvals: [[String: Any]] = []
    var processes: [String: [[String: Any]]] = [:]

    func connect() async throws {}
    func close() {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        requests.append((method, params))
        if method == "process.list", let profile = params["profile"] as? String, let rows = processes[profile] {
            return ["processes": rows]
        }
        if method == "approval.pending" { return ["approvals": approvals] }
        if method == "approval.respond" {
            return try await withCheckedThrowingContinuation { response = $0 }
        }
        return [:]
    }
}

@MainActor
struct ConversationApprovalTests {
    @Test func nativeDispatchReconcilesOnlyItsOriginAndExactHandle() async {
        let rpc = ConversationApprovalRPC()
        rpc.nativeVerified = true
        let model = makeModel(rpc)
        for (profile, handle) in [("a", "shared"), ("b", "shared"), ("a", "running"), ("a", "missing")] {
            model.sessionProfileID = profile
            let call = profile + handle
            model.recordBotDispatch(toolCallID: call, toolName: "message_agent", args: ["target": "other"])
            model.bindBotDispatch(toolCallID: call, result: "{\"process_id\":\"proc_\(handle)\"}")
        }
        model.profileScopeID = "elsewhere"
        model.sessionProfileID = "elsewhere"
        rpc.processes = [
            "a": [
                ["session_id": "proc_shared", "status": "exited", "exit_code": 0],
                ["session_id": "proc_running", "status": "running", "exit_code": 0],
            ],
            "b": [["session_id": "proc_shared", "status": "exited", "exit_code": 1]],
        ]
        await model.reconcileBotDispatches()
        let reads = rpc.requests.filter { $0.0 == "process.list" }
        #expect(reads.compactMap { $0.1["profile"] as? String }.sorted() == ["a", "b"])
        #expect(reads.allSatisfy { $0.1["session_id"] as? String == "current" })
        #expect(model.botActivityBySessionID["current"]?.map(\.state) == [.completed, .failed, .working, .working])
    }

    @Test func nativeDispatchWithoutOriginProfileReadsOnlyTheAttachedScope() async {
        let rpc = ConversationApprovalRPC()
        rpc.nativeVerified = true
        let model = makeModel(rpc)
        var record = BotActivityRecord(
            id: "bot-dispatch:fixture", originSessionID: "current", botID: "second", botName: "second",
            summary: "Fixture", state: .working, createdAt: Date(), updatedAt: Date())
        record.processID = "proc_fixture"
        model.insertBotActivity(record)
        await model.reconcileBotDispatches()
        #expect(!rpc.requests.contains { $0.0 == "agents.list" })
        let reads = rpc.requests.filter { $0.0 == "process.list" }
        #expect(reads.count == 1)
        #expect(reads.first?.1["session_id"] as? String == "current")
        #expect(model.botActivityBySessionID["current"]?.first?.state == .working)
    }

    private func makeModel(_ rpc: ConversationApprovalRPC = ConversationApprovalRPC()) -> DockModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return DockModel(
            sessionAgentStateFileURL: root.appendingPathComponent("agents.json"),
            defaults: UserDefaults(suiteName: UUID().uuidString)!, approvalSoundPlayer: {},
            initialSessionID: "current", botActivityFileURL: root.appendingPathComponent("bots.json"), rpcClient: rpc)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<2000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        Issue.record("Timed out waiting for approval state")
    }

    private func request(
        _ model: DockModel, session: String, id: String, profile: String = "builder",
        choices: [String] = ["once", "deny"]
    ) {
        model.receiveGatewayEvent(
            "approval.request",
            params: [
                "session_id": session,
                "payload": [
                    "profile": profile, "request_id": id, "server_request_id": "server-\(id)",
                    "command": "git status", "reason": "Review command", "choices": choices,
                ],
            ])
    }

    @Test func cancelledApprovalIsWithdrawnOnlyFromItsOwnRequest() {
        let model = makeModel()
        model.sessionProfileID = "builder"
        request(model, session: "current", id: "one")
        request(model, session: "background", id: "two")
        func cancel(_ session: String, _ ids: [String]) {
            model.receiveGatewayEvent(
                "approval.cancelled",
                params: [
                    "session_id": session,
                    "payload": [
                        "session_id": session, "reason": "interrupt", "cancelled_count": 1, "request_ids": ids,
                    ],
                ])
        }
        func notices() -> Int { model.messages.filter { $0.systemEvent?.label == "Approval cancelled" }.count }

        cancel("current", ["another"])
        cancel("elsewhere", ["one"])
        #expect(model.pendingApprovalsBySessionID["current"] != nil)
        #expect(model.pendingApprovalsBySessionID["background"] != nil)
        #expect(notices() == 0)

        cancel("background", ["two"])
        #expect(model.pendingApprovalsBySessionID["background"] == nil)
        #expect(model.pendingApprovalsBySessionID["current"] != nil)
        #expect(notices() == 0)

        cancel("current", ["server-one"])
        #expect(model.pendingApprovalsBySessionID["current"] == nil)
        #expect(model.status == .idle)
        #expect(notices() == 1)
    }

    @Test func expectedApprovalRecordMustStillMatchBeforeSubmission() throws {
        let rpc = ConversationApprovalRPC()
        let model = makeModel(rpc)
        model.sessionProfileID = "builder"
        request(model, session: "current", id: "one")
        let pending = try #require(model.pendingApprovalsBySessionID["current"])
        let target = try #require(pending.responseTarget)
        var stale = try #require(model.currentConversationApproval)
        stale.resolved = true
        let task = model.submitAttention(
            target, choice: "once", freeText: false, inlineApproval: true, expectedApproval: stale)
        #expect(task == nil)
        #expect(!rpc.requests.contains { $0.0 == "approval.respond" })
    }

    @Test(arguments: [AttentionAction.approve, .deny])
    func controlApprovalWithoutConversationRecordStillResponds(action: AttentionAction) async throws {
        let rpc = ConversationApprovalRPC()
        let model = makeModel(rpc)
        let control = ControlCenterModel(
            rpc: HermesControlRPC(client: rpc), presentationDefaults: UserDefaults(suiteName: UUID().uuidString)!)
        control.dockModel = model
        control.ingestEvent(
            "approval.request", params: ["session_id": "background", "payload": ["command": "git status"]])
        let item = try #require(control.attention.first { $0.reference.sessionID == "background" })
        control.respond(to: item, action: action)
        try await waitUntil { rpc.response != nil }
        #expect(rpc.requests.last?.1["session_id"] as? String == "background")
        #expect(rpc.requests.last?.1["choice"] as? String == (action == .approve ? "once" : "deny"))
        rpc.response?.resume(returning: ["resolved": 1])
        rpc.response = nil
        try await waitUntil { control.attention.first(where: { $0.id == item.id })?.state == .resolved }
    }

    @Test func controlApprovalWithoutRecordDoesNotResolveNewRequest() async throws {
        let rpc = ConversationApprovalRPC()
        let model = makeModel(rpc)
        let control = ControlCenterModel(
            rpc: HermesControlRPC(client: rpc), presentationDefaults: UserDefaults(suiteName: UUID().uuidString)!)
        control.dockModel = model
        control.ingestEvent("approval.request", params: ["session_id": "background", "payload": ["command": "first"]])
        let item = try #require(control.attention.first { $0.reference.sessionID == "background" })
        control.respond(to: item, action: .approve)
        try await waitUntil { rpc.response != nil }
        model.receiveGatewayEvent(
            "approval.request", params: ["session_id": "background", "payload": ["command": "second"]])
        rpc.response?.resume(returning: ["resolved": 1])
        rpc.response = nil
        try await waitUntil { control.pendingActionIDs.isEmpty }
        #expect(model.pendingApprovalsBySessionID["background"] != nil)
        #expect(model.conversationApprovals.last?.resolved == false)
        #expect(control.attention.first(where: { $0.id == item.id })?.state != .resolved)
    }

    @Test func controlApprovalWithoutRecordRejectsMalformedAcknowledgment() async throws {
        let rpc = ConversationApprovalRPC()
        let model = makeModel(rpc)
        let control = ControlCenterModel(
            rpc: HermesControlRPC(client: rpc), presentationDefaults: UserDefaults(suiteName: UUID().uuidString)!)
        control.dockModel = model
        control.ingestEvent("approval.request", params: ["session_id": "background", "payload": ["command": "first"]])
        let item = try #require(control.attention.first { $0.reference.sessionID == "background" })
        control.respond(to: item, action: .deny)
        try await waitUntil { rpc.response != nil }
        rpc.response?.resume(returning: [:])
        rpc.response = nil
        try await waitUntil { control.pendingActionIDs.isEmpty }
        #expect(control.attention.first(where: { $0.id == item.id })?.state != .resolved)
        #expect(control.lastError != nil)
    }

    @Test(arguments: [false, true])
    func controlApprovalMalformedRequiresRecheck(identified: Bool) async throws {
        let rpc = ConversationApprovalRPC()
        let model = makeModel(rpc)
        model.sessionProfileID = "builder"
        if identified {
            request(model, session: "current", id: "one")
        } else {
            model.receiveGatewayEvent(
                "approval.request", params: ["session_id": "current", "payload": ["command": "git status"]])
        }
        let record = try #require(model.currentConversationApproval)
        let control = ControlCenterModel(
            rpc: HermesControlRPC(client: rpc), presentationDefaults: UserDefaults(suiteName: UUID().uuidString)!)
        control.dockModel = model
        let item = AttentionItem(
            id: "approval", reference: .init(source: .hermesApproval, sourceID: "current", sessionID: "current"),
            kind: .approval, title: "Approval", detail: "", createdAt: .now, state: .open, actions: [.approve])
        control.respond(to: item, action: .approve)
        try await waitUntil { rpc.response != nil }
        rpc.response?.resume(returning: [:])
        rpc.response = nil
        try await waitUntil {
            let answer =
                record.target.flatMap { model.attentionAnswers[$0] }
                ?? model.currentConversationApproval?.legacyAnswer
            if case .uncertain = answer { return true }
            return false
        }
        #expect(model.pendingApprovalsBySessionID["current"] != nil)
        #expect(model.currentConversationApproval?.resolved == false)
        control.respond(to: item, action: .approve)
        await Task.yield()
        #expect(rpc.requests.filter { $0.0 == "approval.respond" }.count == 1)
        if let target = record.target {
            rpc.approvals = [["request_id": "one"]]
            model.recheckAttention(target)
            try await waitUntil { model.attentionAnswers[target] == nil }
        } else {
            rpc.approvals = [["command": "git status"]]
            model.recheckLegacyApproval(record.id)
            try await waitUntil { model.currentConversationApproval?.legacyAnswer == nil }
        }
        #expect(rpc.requests.contains { $0.0 == "approval.pending" })
    }

    @Test(arguments: [AttentionAction.approve, .deny])
    func controlApprovalZeroResolvesWithoutResuming(action: AttentionAction) async throws {
        let rpc = ConversationApprovalRPC()
        let model = makeModel(rpc)
        model.receiveGatewayEvent(
            "approval.request", params: ["session_id": "current", "payload": ["command": "git status"]])
        let control = ControlCenterModel(
            rpc: HermesControlRPC(client: rpc), presentationDefaults: UserDefaults(suiteName: UUID().uuidString)!)
        control.dockModel = model
        let item = AttentionItem(
            id: "approval", reference: .init(source: .hermesApproval, sourceID: "current", sessionID: "current"),
            kind: .approval, title: "Approval", detail: "", createdAt: .now, state: .open, actions: [action])
        control.respond(to: item, action: action)
        try await waitUntil { rpc.response != nil }
        rpc.response?.resume(returning: ["resolved": 0])
        rpc.response = nil
        try await waitUntil { model.currentConversationApproval?.resolved == true }
        #expect(model.pendingApprovalsBySessionID["current"] == nil)
        #expect(model.status == .idle)
    }

    @Test func pendingCardPreservesDetailsAndOfferedChoices() throws {
        let model = makeModel()
        model.sessionProfileID = "builder"
        request(model, session: "current", id: "one")
        let record = try #require(model.currentConversationApproval)
        #expect(record.approval.detail == "git status")
        #expect(record.approval.reason == "Review command")
        #expect(record.approval.choices == ["once", "deny"])
        request(model, session: "current", id: "one")
        #expect(model.currentConversationApproval?.id == record.id)
    }

    @Test(arguments: [false, true], [CGFloat(320), 640])
    func enterInEmptyComposerOnlyAnswersTheVisibleApproval(isVisible: Bool, width: CGFloat) async throws {
        _ = NSApplication.shared
        let rpc = ConversationApprovalRPC()
        let model = makeModel(rpc)
        defer {
            rpc.response?.resume(returning: ["resolved": 1])
            model.shutdown()
        }
        model.sessionProfileID = "builder"
        request(model, session: "current", id: "one", choices: ApprovalChoice.all)
        let record = try #require(model.currentConversationApproval)
        let metrics = ConversationWorkspaceMetrics.resolve(isFullscreen: false)
        let layout = ConversationComposerLayout(showsWelcome: false, hermFaceID: nil) {
            ScrollView {
                if !isVisible { Color.clear.frame(height: 800) }
                ConversationPromptRows(
                    model: model, conversationMetrics: metrics, conversationApproval: record, transcriptMode: true)
            }
        } composer: { id in
            ChatComposerView(
                model: model, composer: model.composer, speechInput: SpeechInput(), botMode: BotModeModel(),
                onStop: {}, returnApprovalID: id)
        }
        let size = NSRect(x: 0, y: 0, width: width, height: 580)
        let host = NSHostingView(rootView: layout.frame(width: size.width, height: size.height))
        let window = NSWindow(contentRect: size, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        for _ in 0..<3 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
        func editor(in view: NSView) -> ComposerInputTextView? {
            if let text = view as? ComposerInputTextView { return text }
            return view.subviews.lazy.compactMap { editor(in: $0) }.first
        }
        let text = try #require(editor(in: host))
        try #require(window.makeFirstResponder(text))
        let enter = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\r",
                charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        text.keyDown(with: enter)
        if isVisible {
            try await waitUntil { rpc.response != nil }
            #expect(rpc.requests.last { $0.0 == "approval.respond" }?.1["request_id"] as? String == "one")
            #expect(rpc.requests.last { $0.0 == "approval.respond" }?.1["choice"] as? String == "once")
        } else {
            await Task.yield()
            #expect(!rpc.requests.contains { $0.0 == "approval.respond" })
        }
    }

    @Test func emptyComposerApprovalDoesNotReplaceDraftOrAnswerAStaleCard() throws {
        let rpc = ConversationApprovalRPC()
        let model = makeModel(rpc)
        defer { model.shutdown() }
        model.sessionProfileID = "builder"
        request(model, session: "current", id: "one")
        let first = try #require(model.currentConversationApproval?.id)
        request(model, session: "current", id: "two")
        let current = try #require(model.currentConversationApproval?.id)
        #expect(!model.allowOnceFromEmptyComposer(requestID: first))
        model.draft = "Keep this draft"
        #expect(!model.allowOnceFromEmptyComposer(requestID: current))
        #expect(model.draft == "Keep this draft")
    }

    @Test func replacementAndCancellationKeepExactIdentity() throws {
        let model = makeModel()
        model.sessionProfileID = "builder"
        request(model, session: "current", id: "one")
        let first = try #require(model.currentConversationApproval)
        request(model, session: "current", id: "two")
        let second = try #require(model.currentConversationApproval)
        #expect(first.id != second.id)
        model.resolveApproval(for: "current", requestID: "server-one", resumesWork: false)
        #expect(model.currentConversationApproval == second)
        model.resolveApproval(for: "current", requestID: "server-two", resumesWork: false)
        #expect(model.currentConversationApproval?.resolved == true)
        request(model, session: "current", id: "two")
        #expect(model.currentConversationApproval?.resolved == true)
        #expect(model.pendingApprovalsBySessionID["current"] == nil)
    }

    @Test func resolvedCardDoesNotLeakAcrossProfiles() throws {
        let model = makeModel()
        model.sessionProfileID = "builder"
        request(model, session: "current", id: "one")
        model.resolveApproval(for: "current", requestID: "one", resumesWork: false)
        #expect(model.currentConversationApproval?.resolved == true)
        model.sessionProfileID = "another"
        #expect(model.currentConversationApproval == nil)
        model.sessionProfileID = "builder"
        #expect(model.currentConversationApproval?.resolved == true)
    }

    @Test func legacyUncertainResponseRequiresPendingReadBeforeRetry() async throws {
        let rpc = ConversationApprovalRPC()
        let model = makeModel(rpc)
        model.receiveGatewayEvent(
            "approval.request",
            params: [
                "session_id": "current", "payload": ["command": "git status"],
            ])
        let record = try #require(model.currentConversationApproval)
        model.respondToApproval(ApprovalChoice.once)
        try await waitUntil { rpc.response != nil }
        #expect(rpc.requests.first { $0.0 == "approval.respond" }?.1["request_id"] == nil)
        rpc.response?.resume(throwing: HermesGateway.GatewayError.disconnected)
        rpc.response = nil
        try await waitUntil {
            if case .uncertain = model.currentConversationApproval?.legacyAnswer { return true }
            return false
        }
        model.respondToApproval(ApprovalChoice.once)
        #expect(rpc.requests.filter { $0.0 == "approval.respond" }.count == 1)
        rpc.approvals = [["command": "git status"]]
        model.recheckLegacyApproval(record.id)
        try await waitUntil { model.currentConversationApproval?.legacyAnswer == nil }
        model.respondToApproval(ApprovalChoice.deny)
        try await waitUntil { rpc.response != nil }
        rpc.response?.resume(returning: ["resolved": 1])
        rpc.response = nil
        try await waitUntil { model.currentConversationApproval?.resolved == true }
    }

    @Test func legacyRefusalRemainsRetryable() async throws {
        let rpc = ConversationApprovalRPC()
        let model = makeModel(rpc)
        model.receiveGatewayEvent(
            "approval.request",
            params: [
                "session_id": "current", "payload": ["command": "git status"],
            ])
        model.respondToApproval(ApprovalChoice.once)
        try await waitUntil { rpc.response != nil }
        rpc.response?.resume(throwing: NSError(domain: "Hermes", code: 1))
        rpc.response = nil
        try await waitUntil {
            if case .failed = model.currentConversationApproval?.legacyAnswer { return true }
            return false
        }
        #expect(model.currentConversationApproval?.resolved == false)
        #expect(model.currentConversationApproval?.legacyAnswer?.blocksSubmission == false)
    }

    @Test func notchAnswerPublishesIntoOpenTranscript() async throws {
        let rpc = ConversationApprovalRPC()
        let model = makeModel(rpc)
        model.sessionProfileID = "builder"
        let source = ConversationTranscriptSource(
            model: model, bots: BotModeModel(), actions: ConversationMessageActionState(),
            voice: VoiceOutput(), coordinator: ConversationTranscriptCoordinator())
        request(model, session: "current", id: "one")
        try await waitUntil { source.snapshot.context.conversationApproval != nil }
        let record = try #require(source.snapshot.context.conversationApproval)
        let target = try #require(record.target)
        model.answerAttention(target, choice: ApprovalChoice.once)
        try await waitUntil { rpc.response != nil }
        try await waitUntil { source.snapshot.context.approvalAnswer == .sending(ApprovalChoice.once) }
        rpc.response?.resume(returning: ["resolved": 1])
        rpc.response = nil
        try await waitUntil { model.currentConversationApproval?.resolved == true }
        try await waitUntil { source.snapshot.context.conversationApproval == nil }
        #expect(source.snapshot.context.approvalAnswer == nil)
    }

    @Test func inlineAcknowledgmentRetainsResolvedCard() async throws {
        let rpc = ConversationApprovalRPC()
        let model = makeModel(rpc)
        model.sessionProfileID = "builder"
        request(model, session: "current", id: "one")
        let record = try #require(model.currentConversationApproval)
        model.respondToApproval(ApprovalChoice.once)
        model.respondToApproval(ApprovalChoice.deny)
        try await waitUntil { rpc.response != nil }
        let sent = try #require(rpc.requests.first { $0.0 == "approval.respond" }?.1)
        #expect(sent["request_id"] as? String == "one")
        #expect(sent["profile"] as? String == "builder")
        #expect(rpc.requests.filter { $0.0 == "approval.respond" }.count == 1)
        rpc.response?.resume(returning: ["resolved": 1])
        rpc.response = nil
        try await waitUntil { model.currentConversationApproval?.resolved == true }
        #expect(model.currentConversationApproval?.id == record.id)
        #expect(model.currentConversationApproval?.approval == record.approval)
    }

    @Test func resolvedCardSurvivesAliasDiscovery() throws {
        let model = makeModel()
        model.sessionProfileID = "builder"
        request(model, session: "current", id: "one")
        model.resolveApproval(for: "current", requestID: "one", resumesWork: false)
        model.restorePendingApproval(for: ["current", "stored"])
        model.sessionID = "stored"
        model.sessionStorageID = "stored"
        model.kanbanAttributionSessionID = "stored"
        #expect(model.currentConversationApproval?.resolved == true)
    }

    @Test(arguments: [false, true])
    func legacyLateAcknowledgmentCannotResolveAnotherProfile(generationChanged: Bool) async throws {
        let rpc = ConversationApprovalRPC()
        let model = makeModel(rpc)
        model.sessionProfileID = "first"
        model.receiveGatewayEvent(
            "approval.request", params: ["session_id": "current", "payload": ["command": "git status"]])
        let original = try #require(model.currentConversationApproval)
        model.respondToApproval(ApprovalChoice.once)
        try await waitUntil { rpc.response != nil }
        model.sessionProfileID = "second"
        if generationChanged { model.sessionResumeGeneration += 1 }
        model.receiveGatewayEvent(
            "approval.request", params: ["session_id": "current", "payload": ["command": "git status"]])
        let replacement = try #require(model.currentConversationApproval)
        rpc.response?.resume(returning: ["resolved": 1])
        rpc.response = nil
        try await waitUntil {
            guard let old = model.conversationApprovals.first(where: { $0.id == original.id }) else { return false }
            if case .uncertain = old.legacyAnswer { return true }
            return false
        }
        #expect(model.currentConversationApproval?.id == replacement.id)
        #expect(model.currentConversationApproval?.resolved == false)
        #expect(model.pendingApprovalsBySessionID["current"] != nil)
        model.restorePendingApproval(for: ["current", "stored"])
        #expect(model.conversationApprovals.first { $0.id == original.id }?.aliases.contains("stored") == false)
        #expect(model.currentConversationApproval?.aliases.contains("stored") == true)
        model.resolveApproval(for: "current", recordID: original.id)
        #expect(model.pendingApprovalsBySessionID["current"] != nil)
        #expect(model.currentConversationApproval?.resolved == false)
        model.isRespondingToApproval = false
        model.respondToApproval(ApprovalChoice.deny)
        try await waitUntil { rpc.response != nil }
        rpc.response?.resume(returning: ["resolved": 1])
        rpc.response = nil
        try await waitUntil { model.currentConversationApproval?.resolved == true }
        #expect(model.conversationApprovals.first { $0.id == original.id }?.resolved == false)
        #expect(model.currentConversationApproval?.id == replacement.id)
    }

    @Test func backgroundLegacyApprovalUsesSessionOwner() async throws {
        let rpc = ConversationApprovalRPC()
        let model = makeModel(rpc)
        model.sessions = [
            HermesSession(
                id: "background", profileID: "builder", title: "Background", preview: "", startedAt: nil,
                messageCount: 1, source: "herm")
        ]
        model.receiveGatewayEvent(
            "approval.request", params: ["session_id": "background", "payload": ["command": "git status"]])
        model.sessionID = "background"
        model.sessionStorageID = "background"
        model.sessionProfileID = "builder"
        model.restorePendingApproval(for: ["background"])
        #expect(model.currentConversationApproval?.profileID == "builder")
        model.respondToApproval(ApprovalChoice.once)
        try await waitUntil { rpc.response != nil }
        let params = try #require(rpc.requests.first { $0.0 == "approval.respond" }?.1)
        #expect(params["session_id"] as? String == "background")
        #expect(params["profile"] as? String == "builder")
        #expect(params["request_id"] == nil)
        rpc.response?.resume(returning: ["resolved": 1])
        rpc.response = nil
        try await waitUntil { model.currentConversationApproval?.resolved == true }
    }

    @Test func voiceApprovalTracksSharedAnswerAndOmitsResolved() async throws {
        let rpc = ConversationApprovalRPC()
        let model = makeModel(rpc)
        model.sessionProfileID = "builder"
        request(model, session: "current", id: "one")
        let target = try #require(model.currentConversationApproval?.target)
        model.answerAttention(target, choice: ApprovalChoice.once)
        try await waitUntil { rpc.response != nil }
        #expect(model.voiceApproval?.answer == .sending(ApprovalChoice.once))
        rpc.response?.resume(throwing: HermesGateway.GatewayError.disconnected)
        rpc.response = nil
        try await waitUntil {
            if case .uncertain = model.voiceApproval?.answer { return true }
            return false
        }
        rpc.approvals = [["request_id": "one"]]
        model.recheckAttention(target)
        try await waitUntil { model.voiceApproval?.answer == nil }
        #expect(rpc.requests.contains { $0.0 == "approval.pending" })
        model.resolveApproval(for: "current", requestID: "one", resumesWork: false)
        #expect(model.voiceApproval == nil)
    }

    @Test func legacyRecheckDoesNotResolveReplacement() async throws {
        let rpc = ConversationApprovalRPC()
        let model = makeModel(rpc)
        model.receiveGatewayEvent(
            "approval.request",
            params: [
                "session_id": "current", "payload": ["command": "git status"],
            ])
        let old = try #require(model.currentConversationApproval)
        model.respondToApproval(ApprovalChoice.once)
        try await waitUntil { rpc.response != nil }
        rpc.response?.resume(throwing: HermesGateway.GatewayError.disconnected)
        rpc.response = nil
        try await waitUntil {
            if case .uncertain = model.currentConversationApproval?.legacyAnswer { return true }
            return false
        }
        model.receiveGatewayEvent(
            "approval.request",
            params: [
                "session_id": "current", "payload": ["request_id": "replacement", "command": "other"],
            ])
        model.recheckLegacyApproval(old.id)
        #expect(!rpc.requests.contains { $0.0 == "approval.pending" })
        #expect(model.pendingApprovalsBySessionID["current"]?.presentation.requestID == "replacement")
    }
}

extension ConversationApprovalTests {
    @Test func newApprovalReopensAfterAnEarlierDecisionInTheSameSession() throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let control = ControlCenterModel(presentationDefaults: defaults)
        control.ingestEvent("approval.request", params: ["session_id": "background", "payload": ["command": "first"]])
        var item = try #require(control.attention.first { $0.reference.sessionID == "background" })
        item.state = .resolved
        control.knownAttention[item.id] = item
        control.persistPresentationState()
        control.rebuildAttention()
        #expect(control.attention.isEmpty)
        // A relaunch restores the earlier decision; Hermes' next request must still surface.
        let restored = ControlCenterModel(presentationDefaults: defaults)
        restored.ingestEvent(
            "approval.request", params: ["session_id": "background", "payload": ["command": "second"]])
        #expect(restored.attention.first { $0.reference.sessionID == "background" }?.detail == "second")
    }
}
