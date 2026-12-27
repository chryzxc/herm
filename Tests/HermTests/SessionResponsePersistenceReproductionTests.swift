import AppKit
import Foundation
import SwiftUI
import Testing

@testable import Herm

@MainActor
private final class ResponsePersistenceRPCClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var interruptResponse: [String: Any] = ["status": "interrupted"]
    var holdInterrupt = false
    var interruptIsHeld = false
    var interruptContinuation: CheckedContinuation<Void, Never>?
    var resumeRows: [[String: Any]] = []
    var historyRows: [[String: Any]] = []
    private(set) var historyPaths: [String] = []
    var historyFails = false
    var resumeRunning = false
    var defersHistory = false
    var resumePending: [[String: Any]]?
    var resumeGate: AsyncStream<Void>?
    var queuedPromptReceipt: [String: Any] = [:]
    var queuedPromptCancellation: [String: Any] = [:]
    var holdNextConnect = false
    private(set) var connectIsHeld = false
    private var connectContinuation: CheckedContinuation<Void, Never>?
    var effortContinuation: CheckedContinuation<Void, Never>?
    var effortReturned = false
    var timeoutMethod: String?
    var nextSubmissionError: NSError?
    var resumedRuntimeID: String?
    var submissionReceipt: [String: Any] = ["status": "streaming"]
    private(set) var requests: [(method: String, params: [String: Any])] = []

    func connect() async throws {
        guard holdNextConnect else { return }
        holdNextConnect = false
        connectIsHeld = true
        await withCheckedContinuation { continuation in
            connectContinuation = continuation
        }
        connectIsHeld = false
    }

    func releaseConnect() {
        connectContinuation?.resume()
        connectContinuation = nil
    }

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        requests.append((method, params))
        if method == timeoutMethod {
            throw NSError(
                domain: "Hermes", code: 408, userInfo: [NSLocalizedDescriptionKey: "Hermes did not respond in time."])
        }
        switch method {
        case "gateway.capabilities":
            return ["per_session_exclusive_submit": true]
        case "file.attach":
            return ["attached": true, "ref_text": "@file:attachment"]
        case "image.attach_bytes":
            return ["attached": true]
        case "config.set":
            await withCheckedContinuation { effortContinuation = $0 }
            effortReturned = true
            return ["key": "reasoning", "value": "high", "scope": "session"]
        case "session.resume":
            if let resumeGate {
                for await _ in resumeGate { break }
            }
            var snapshot: [String: Any] = [
                "session_id": resumedRuntimeID ?? params["session_id"] as? String ?? "",
                "messages": resumeRows, "running": resumeRunning,
            ]
            if defersHistory { snapshot["messages_omitted"] = true }
            snapshot["pending"] = resumePending
            return snapshot
        case "prompt.resolve_unknown":
            resumePending = []
            return ["admission_id": params["admission_id"] as Any, "status": "terminal"]
        case "prompt.receipt":
            return queuedPromptReceipt
        case "prompt.cancel":
            return queuedPromptCancellation
        case "session.interrupt":
            if holdInterrupt {
                interruptIsHeld = true
                await withCheckedContinuation { interruptContinuation = $0 }
            }
            return interruptResponse
        case "prompt.submit":
            if let error = nextSubmissionError {
                nextSubmissionError = nil
                throw error
            }
            return submissionReceipt
        default:
            return [:]
        }
    }

    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        historyPaths.append(path)
        if historyFails { throw HermesGateway.GatewayError.malformedResponse }
        return ["messages": historyRows]
    }

    func close() {}
}

@MainActor
struct SessionResponsePersistenceReproductionTests {
    @Test(arguments: ["subscription", "legacy", "differentRuntime", "timeout", "permission"])
    func remoteSendRepairsOnlyAProvenStaleBinding(_ scenario: String) async throws {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(
            rpcClient: rpc, secondaryGatewaySettings: GatewayConnectionSettings(mode: .ssh, sshHost: "fixture"),
            networkPath: HermNetworkPath())
        defer { model.delegationMonitoringTask?.cancel() }
        model.isHermesConnected = true
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        let requestStart = rpc.requests.count
        let historyStart = rpc.historyPaths.count
        if scenario == "timeout" {
            rpc.timeoutMethod = "prompt.submit"
        } else if scenario == "legacy" {
            rpc.nextSubmissionError = NSError(
                domain: "Hermes", code: 1,
                userInfo: ["HermesRPCCode": 4001, NSLocalizedDescriptionKey: "session not found"])
        } else {
            rpc.nextSubmissionError = NSError(
                domain: "Hermes", code: 1,
                userInfo: [
                    "HermesRPCCode": 4001, "HermesReason": "permission_denied",
                    "HermesRefusalField": scenario == "permission" ? "owner" : "subscription",
                    "HermesRefusalDetail": "resume required",
                ])
        }
        if scenario == "differentRuntime" { rpc.resumedRuntimeID = "unrelated" }
        model.draft = "Fixture prompt"
        var completed = false
        var failure: String?
        model.send {
            failure = $0
            completed = true
        }
        try await waitFor { completed }
        let actions = rpc.requests.dropFirst(requestStart).filter {
            $0.method == "prompt.submit" || $0.method == "session.resume"
        }
        let recovered = scenario == "subscription" || scenario == "legacy"
        let expected =
            recovered
            ? ["prompt.submit", "session.resume", "prompt.submit"]
            : scenario == "differentRuntime" ? ["prompt.submit", "session.resume"] : ["prompt.submit"]
        #expect(actions.map(\.method) == expected)
        #expect(actions.allSatisfy { $0.params["session_id"] as? String == "origin" })
        #expect((failure == nil) == recovered)
        if scenario == "timeout" {
            try await waitFor { rpc.historyPaths.count > historyStart }
            expect(model.pendingSessionSends.first?.deliveryStatus == .unconfirmed)
        }
    }

    @Test func canonicalQueueSnapshotMakesRunningTurnStoppableBeforeItsFirstDelta() async {
        let rpc = ResponsePersistenceRPCClient()
        rpc.interruptResponse = [
            "ref": ["session_id": "origin"], "execution_generation": 4, "execution_state": "terminal",
        ]
        let model = DockModel(rpcClient: rpc)
        defer { model.delegationMonitoringTask?.cancel() }
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        model.receiveGatewayEvent(
            "session.info", params: ["session_id": "other", "payload": ["pending": [], "running": true]])
        expect(!model.isSending)
        model.receiveGatewayEvent(
            "session.info",
            params: ["session_id": "origin", "payload": ["pending": [], "running": true, "execution_generation": 4]])
        expect(model.isSending && model.status == .working)
        await model.stop()?.value
        expect(
            rpc.requests.contains {
                $0.method == "session.interrupt" && $0.params["session_id"] as? String == "origin"
                    && $0.params["execution_generation"] as? Int == 4
            })
        expect(!model.isSending && !model.interruptState.isFailed)
    }

    @Test func onlyTheConfirmedLostTurnIsClearedAndTheSameChatRefreshes() async {
        let rpc = ResponsePersistenceRPCClient()
        rpc.resumePending = [
            ["status": "unknown", "admission_id": "lost", "execution_generation": 4],
            ["status": "queued", "admission_id": "later"],
        ]
        let model = DockModel(rpcClient: rpc)
        defer { model.delegationMonitoringTask?.cancel() }
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        let turn = HermesLostTurn(admissionID: "lost", generation: 4)
        expect(model.conversationQueue?.lostTurn == turn && model.conversationQueue?.queuedCount == 1)
        expect(!model.isSending)
        model.draft = "Keep this until I resume"
        model.send()
        expect(model.draft == "Keep this until I resume")
        model.queueDraft()
        let queued = model.currentSessionQueuedPrompts.map(\.id)
        model.drainQueuedPromptIfIdle(resumePausedQueue: true)
        expect(!queued.isEmpty && model.currentSessionQueuedPrompts.map(\.id) == queued)
        expect(!rpc.requests.contains { $0.method == "prompt.submit" })
        let owner = model.composerDraftKey
        await model.resolveLostTurn(HermesLostTurn(admissionID: "lost", generation: 3), owner: owner)
        expect(!rpc.requests.contains { $0.method == "prompt.resolve_unknown" })
        await model.resolveLostTurn(turn, owner: owner)
        let calls = rpc.requests.filter { $0.method == "prompt.resolve_unknown" }
        expect(calls.count == 1)
        expect(calls.first?.params["session_id"] as? String == "origin")
        expect(calls.first?.params["admission_id"] as? String == "lost")
        expect(calls.first?.params["execution_generation"] as? Int == 4)
        expect(model.sessionID == "origin" && model.conversationQueue?.lostTurn == nil)
    }

    @Test func resumeChatConfirmsInTheComposerAndShowsProgressDuringReload() async throws {
        let app = NSApplication.shared
        let accessibility = app.value(forKey: "accessibilityEnhancedUserInterface")
        app.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        defer { app.setValue(accessibility, forKey: "accessibilityEnhancedUserInterface") }

        let rpc = ResponsePersistenceRPCClient()
        rpc.resumePending = [["status": "unknown", "admission_id": "lost", "execution_generation": 4]]
        let model = DockModel(rpcClient: rpc)
        defer { model.delegationMonitoringTask?.cancel() }
        try #require(await model.resumeSession(session("origin"), reportFailure: true))

        let host = NSHostingView(
            rootView: ChatComposerView(
                model: model, composer: model.composer, speechInput: SpeechInput(), botMode: BotModeModel(),
                onStop: {}
            )
            .environment(\.dockHostVisible, false)
            .frame(width: 420, height: 300)
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 300),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }

        func findButton(_ title: String, in element: AnyObject) -> AnyObject? {
            if element.accessibilityRole?() == .button, element.accessibilityLabel?() == title { return element }
            for child in element.accessibilityChildren?() ?? [] {
                if let button = findButton(title, in: child as AnyObject) { return button }
            }
            return nil
        }
        func button(_ title: String) -> AnyObject? {
            host.layoutSubtreeIfNeeded()
            return findButton(title, in: host)
        }

        try await waitFor { button("Resume chat…") != nil }
        #expect(button("Resume chat…")?.accessibilityPerformPress?() == true)
        try await waitFor { button("Cancel") != nil }
        #expect(!rpc.requests.contains { $0.method == "prompt.resolve_unknown" })
        #expect(button("Cancel")?.accessibilityPerformPress?() == true)
        try await waitFor { button("Resume chat…") != nil }

        let (gate, release) = AsyncStream<Void>.makeStream()
        rpc.resumeGate = gate
        defer { release.finish() }
        #expect(button("Resume chat…")?.accessibilityPerformPress?() == true)
        try await waitFor { button("Resume chat") != nil }
        #expect(button("Resume chat")?.accessibilityPerformPress?() == true)
        try await waitFor { model.conversationQueue == nil && button("Resuming…") != nil }
        #expect(button("Resuming…")?.isAccessibilityEnabled?() == false)
        #expect(rpc.requests.filter { $0.method == "prompt.resolve_unknown" }.count == 1)
        release.finish()
        try await waitFor { model.sessionActionsReady && !model.isResolvingLostTurn }
        #expect(button("Resume chat…") == nil)
    }

    @Test func delayedEffortMutationCannotOverwriteRecoveredDestination() async throws {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.delegationMonitoringTask?.cancel() }
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        model.updateSessionReasoning(.high)
        try await waitFor { rpc.effortContinuation != nil }

        let snapshot = SessionComposerDraft(
            text: "recovered destination draft", images: [], pdfURLs: [], contexts: [], replyQuote: nil,
            attachmentError: nil, pdfError: nil)
        let owner = SessionComposerDraft.Key(profileID: model.composerDraftKey.profileID, sessionID: "other")
        model.pendingSessionSends.append(
            SessionPendingSend(
                id: UUID(), owner: owner, snapshot: snapshot,
                message: ChatMessage(role: .user, text: snapshot.text), baselineRowID: 0, phase: .notSent))
        #expect(await model.resumeSession(session("other"), reportFailure: true))
        model.receiveGatewayEvent(
            "session.info", params: ["session_id": "other", "payload": ["reasoning_effort": "low"]])
        expect(model.draft == "recovered destination draft")
        expect(model.sessionReasoningVariant == .low)
        let originReads = rpc.requests.filter {
            $0.method == "config.get" && $0.params["session_id"] as? String == "origin"
        }.count

        rpc.effortContinuation?.resume()
        rpc.effortContinuation = nil
        try await waitFor { rpc.effortReturned }
        await Task.yield()
        expect(model.sessionID == "other")
        expect(model.sessionReasoningVariant == .low)
        expect(model.draft == "recovered destination draft")
        expect(
            rpc.requests.filter {
                $0.method == "config.get" && $0.params["session_id"] as? String == "origin"
            }.count == originReads)
    }
    // Evaluate outside the macro so failure diagnostics cannot reflect the model's cached user history.
    private func expect(_ condition: Bool, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(condition, sourceLocation: sourceLocation)
    }

    private func session(_ id: String) -> HermesSession {
        HermesSession(id: id, title: id, preview: "", startedAt: nil, messageCount: 0, source: "test")
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(2)
        while !condition(), Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition())
    }

    @Test func refusedStopMustNotClaimSuccessOrDiscardContinuingOutput() async throws {
        let rpc = ResponsePersistenceRPCClient()
        rpc.interruptResponse = ["status": "not_interrupted", "interrupted": false]
        let model = DockModel(rpcClient: rpc)
        defer { model.delegationMonitoringTask?.cancel() }
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        model.receiveGatewayEvent("message.start", params: ["session_id": "origin", "payload": [:]])
        model.receiveGatewayEvent(
            "message.delta", params: ["session_id": "origin", "payload": ["delta": "Still working"]])
        let streamingID = try #require(model.streamingMessageIDForPresentation)

        await model.stop()?.value

        expect(model.interruptState.isFailed)
        expect(model.isSending)
        expect(model.streamingMessageIDForPresentation == streamingID)
        expect(!model.isDiscardingStoppedTurn)
        model.receiveGatewayEvent(
            "message.delta", params: ["session_id": "origin", "payload": ["delta": " after refusal"]])
        expect(model.streamingMessageBuffer.contains("after refusal"))
    }

    @Test func stopMustKeepTheOriginProfileWhenNavigationWinsTheTaskRace() async throws {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.delegationMonitoringTask?.cancel() }
        let origin = HermesSession(
            id: "origin", profileID: "alpha", title: "Origin", preview: "", startedAt: nil, messageCount: 0,
            source: "test")
        let other = HermesSession(
            id: "other", profileID: "beta", title: "Other", preview: "", startedAt: nil, messageCount: 0,
            source: "test")
        #expect(await model.resumeSession(origin, reportFailure: true))

        let stop = model.stop()
        #expect(await model.resumeSession(other, reportFailure: true))
        await stop?.value

        let request = try #require(rpc.requests.first { $0.method == "session.interrupt" })
        #expect(request.params["session_id"] as? String == "origin")
        #expect(request.params["profile"] as? String == "alpha")
    }

    @Test func acknowledgedMessageWithoutStartMustSurviveNavigationOrShowAnError() async throws {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.delegationMonitoringTask?.cancel() }
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        model.draft = "Keep this acknowledged message"
        var reportedSubmission = false
        var submissionError: String?
        model.send(onSubmission: { error in
            reportedSubmission = true
            submissionError = error
        })
        try await waitFor { reportedSubmission }
        #expect(submissionError == nil)
        expect(model.messages.contains { $0.role == .user && $0.text == "Keep this acknowledged message" })
        expect(model.streamingMessageIDForPresentation == nil)

        #expect(await model.resumeSession(session("other"), reportFailure: true))
        #expect(await model.resumeSession(session("origin"), reportFailure: true))

        expect(model.messages.contains { $0.role == .user && $0.text == "Keep this acknowledged message" })
        expect(!model.messages.contains { $0.text.localizedCaseInsensitiveContains("could not confirm") })
    }

    @Test(arguments: [false, true])
    func timedOutAttachmentSendKeepsOneCopyOfTheMessage(submissionAttempted: Bool) async throws {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.delegationMonitoringTask?.cancel() }
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        rpc.timeoutMethod = submissionAttempted ? "prompt.submit" : "image.attach_bytes"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        try Data([1, 2, 3]).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let image = ImageAttachment(image: NSImage(size: NSSize(width: 2, height: 2)), fileURL: url)
        var file = ChatContext(id: "file", title: "Attachment", body: "A file")
        file.attachmentURL = url
        model.draft = "Send both attachments"
        model.pendingImages = [image]
        model.attachedContexts = [file]

        var submissionError: String?
        model.send { submissionError = $0 }
        expect(model.draft.isEmpty && model.pendingImages.isEmpty && model.attachedContexts.isEmpty)
        let message = try #require(model.messages.last { $0.role == .user })
        try await waitFor { submissionError != nil }
        #expect(submissionError?.contains("did not respond in time") == true)

        if submissionAttempted {
            expect(model.messages.filter { $0.role == .user }.map(\.id) == [message.id])
            expect(model.composerIsEmptyForRecovery)
            expect(model.pendingSessionSends.first?.deliveryStatus == .unconfirmed)
        } else {
            expect(model.messages.allSatisfy { $0.role != .user })
            expect(model.draft == "Send both attachments")
            expect(model.pendingImages.map(\.id) == [image.id])
            expect(model.attachedContexts == [file])
            expect(!rpc.requests.contains { $0.method == "prompt.submit" })
        }
    }

    @Test(arguments: [false, true])
    func identicalStoredMessageCannotClaimAnOlderRowOrAnUnsubmittedDraft(preparing: Bool) {
        let model = DockModel(rpcClient: ResponsePersistenceRPCClient())
        defer { model.delegationMonitoringTask?.cancel() }
        let old = ChatMessage(role: .user, text: "Repeated prompt")
        let pending = ChatMessage(role: .user, text: "Repeated prompt")
        model.pendingSessionSends.append(
            SessionPendingSend(
                id: UUID(), owner: model.composerDraftKey,
                snapshot: SessionComposerDraft(
                    text: "Repeated prompt", images: [], pdfURLs: [], contexts: [], replyQuote: nil,
                    attachmentError: nil, pdfError: nil), message: pending, baselineRowID: 7,
                phase: preparing ? .preparing : .uncertain))
        let rowID = preparing ? 8 : 7
        let visible = model.reconcilePendingSends(
            for: model.composerDraftKey, transcript: .init(messages: [old], rowIDs: [rowID: old.id]))
        expect(visible.unmatchedSends.contains { $0.message.id == pending.id })
        expect(model.pendingSessionSends.count == 1)
    }

    @Test(arguments: [false, true])
    func refreshingAnUnmatchedPromptKeepsItBeforeItsRestoredReplies(paged: Bool) async {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.shutdown() }
        let origin = session("origin")
        #expect(await model.resumeSession(origin, reportFailure: true, reviewUnread: false))
        let promptText = "/workflow Check the attached example"
        let image = NSImage(size: NSSize(width: 1, height: 1))
        let prompt = ChatMessage(
            role: .user, text: promptText, images: [image], timestamp: Date(timeIntervalSince1970: 120))
        model.appendChatMessage(prompt)
        model.pendingSessionSends = [
            SessionPendingSend(
                id: UUID(), owner: model.composerDraftKey,
                snapshot: .init(
                    text: promptText, images: [], pdfURLs: [], contexts: [], replyQuote: nil,
                    attachmentError: nil, pdfError: nil),
                message: prompt, baselineRowID: 10, phase: .acknowledged)
        ]
        let history: [[String: Any]] = [
            ["role": "assistant", "row_id": 10, "timestamp": 100, "text": "Earlier reply"],
            [
                "role": "user", "row_id": 11, "timestamp": 121, "display_kind": "internal_notification",
                "text": "The workflow was invoked.",
            ],
            ["role": "assistant", "row_id": 12, "timestamp": 130, "display_commentary": ["I found it."]],
            ["role": "user", "row_id": 13, "timestamp": 140, "text": "One more detail"],
            ["role": "assistant", "row_id": 14, "timestamp": 150, "text": "Here is the plan."],
        ]
        if paged {
            rpc.defersHistory = true
            rpc.historyRows = history.map { row in
                var row = row
                row["id"] = row.removeValue(forKey: "row_id")
                row["content"] = row.removeValue(forKey: "text")
                return row
            }
        } else {
            rpc.resumeRows = history
        }

        for _ in 0..<2 {
            #expect(await model.resumeSession(origin, reportFailure: true, reviewUnread: false))
            #expect(
                model.messages.map(\.text) == [
                    "Earlier reply", promptText, "The workflow was invoked.", "I found it.", "One more detail",
                    "Here is the plan.",
                ])
            #expect(model.messages.filter { $0.id == prompt.id }.count == 1)
            #expect(model.messages.first { $0.id == prompt.id }?.images.first === image)
            #expect(model.storedMessageReferences[prompt.id] == nil)
        }
        #expect(model.pendingSessionSends.first?.deliveryStatus == .unconfirmed)
        #expect(!paged || !rpc.historyPaths.isEmpty)
    }

    @Test(arguments: [false, true])
    func refreshedBackgroundSendAppearsOnceBeforeReply(paged: Bool) async {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.shutdown() }
        let origin = session("origin")
        #expect(await model.resumeSession(origin, reportFailure: true, reviewUnread: false))
        let queued = queuedSend(owner: model.composerDraftKey, text: "Check the screenshot")
        let message = ChatMessage(
            role: .user, text: queued.message.text, images: [NSImage(size: NSSize(width: 1, height: 1))],
            timestamp: Date(timeIntervalSince1970: 120))
        model.pendingSessionSends = [
            SessionPendingSend(
                id: queued.id, owner: queued.owner, snapshot: queued.snapshot, message: message,
                baselineRowID: nil, submittedText: message.text, phase: .acknowledged, acceptedStatus: "queued")
        ]
        rpc.defersHistory = paged
        rpc.resumeRows = [
            ["role": "user", "row_id": 10, "timestamp": 110, "text": message.text],
            ["role": "user", "row_id": 11, "timestamp": 121, "text": message.text],
            ["role": "assistant", "row_id": 12, "timestamp": 130, "text": "Done"],
        ]
        rpc.historyRows = rpc.resumeRows.map { row in
            var row = row
            row["id"] = row.removeValue(forKey: "row_id")
            row["content"] = row.removeValue(forKey: "text")
            return row
        }
        for _ in 0..<2 {
            #expect(await model.resumeSession(origin, reportFailure: true, reviewUnread: false))
            #expect(model.messages.map(\.text) == [message.text, message.text, "Done"])
            #expect(model.pendingSessionSends.isEmpty)
            #expect(model.deliveryRowClaims[queued.owner]?[11] == queued.id)
        }
    }

    @Test func backgroundSendNeedsStoredTimeAndCannotClaimQueuedHistory() async {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.shutdown() }
        let origin = session("origin")
        #expect(await model.resumeSession(origin, reportFailure: true, reviewUnread: false))
        let queued = queuedSend(owner: model.composerDraftKey, text: "Check this")
        let pending = SessionPendingSend(
            id: queued.id, owner: queued.owner, snapshot: queued.snapshot, message: queued.message,
            baselineRowID: nil, phase: .acknowledged, acceptedStatus: "queued")
        model.pendingSessionSends = [pending]
        rpc.defersHistory = true
        rpc.historyRows = [
            ["id": 10, "role": "user", "content": pending.message.text],
            [
                "id": 11, "role": "user", "content": pending.message.text,
                "timestamp": pending.message.timestamp.timeIntervalSince1970 + 1,
                "display_metadata": #"{"_queued_prompt":true}"#,
            ],
        ]
        #expect(await model.resumeSession(origin, reportFailure: true, reviewUnread: false))
        #expect(model.messages.count == 2)
        #expect(model.pendingSessionSends.first?.visibleMessageID == model.transcriptMessageIDsByRowID[11])
        #expect(model.pendingSessionSends.first?.deliveryStatus == .queued)
        #expect(await model.checkDeliveryStatus(resendID: pending.id) == false)
        #expect(model.pendingSessionSends.first?.deliveryStatus == .queued)
        #expect(model.deliveryCheckNotes[pending.owner] == "A matching message is queued in Hermes")
    }

    @Test func startedPromptUsesItsSavedBubbleWhileQueueMetadataCatchesUp() async {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.shutdown() }
        let origin = session("origin")
        #expect(await model.resumeSession(origin, reportFailure: true, reviewUnread: false))
        var pending = queuedSend(owner: model.composerDraftKey, text: "Next")
        pending.markQueuedTurnStarted(at: .now)
        model.pendingSessionSends = [pending]
        rpc.resumeRows = [
            ["role": "user", "row_id": 11, "text": "Next", "_queued_prompt": true],
            ["role": "assistant", "row_id": 12, "text": "Done"],
        ]
        #expect(await model.resumeSession(origin, reportFailure: true, reviewUnread: false))
        #expect(model.messages.map(\.text) == ["Next", "Done"])
        #expect(model.pendingSessionSends.first?.id == pending.id)
        #expect(model.pendingSessionSends.first?.deliveryStatus == nil)
        rpc.resumeRows[0]["_queued_prompt"] = false
        #expect(await model.resumeSession(origin, reportFailure: true, reviewUnread: false))
        #expect(model.messages.map(\.text) == ["Next", "Done"])
        #expect(model.pendingSessionSends.isEmpty)
    }

    @Test func queuedPromptStaysAfterTheActiveReplyDuringRefresh() async throws {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.shutdown() }
        let origin = session("origin")
        #expect(await model.resumeSession(origin, reportFailure: true, reviewUnread: false))
        let queued = queuedSend(owner: model.composerDraftKey, text: "Next prompt")
        model.pendingSessionSends = [queued]
        rpc.resumeRunning = true
        rpc.resumeRows = [["role": "user", "text": "Active prompt", "row_id": 10]]

        #expect(await model.resumeSession(origin, reportFailure: true, reviewUnread: false))
        let live = try #require(model.streamingMessageID)
        #expect(model.messages.dropFirst().map(\.id) == [live, queued.message.id])
        #expect(model.pendingSessionSends.first?.deliveryStatus == .queued)
    }

    @Test func restoredOrderWinsOverClockSkewAndMissingTimestamps() {
        let restored = DockModel.parseMessages([
            ["role": "assistant", "row_id": 10, "timestamp": 200, "text": "Already in this chat"],
            ["role": "assistant", "row_id": 11, "timestamp": 110, "text": "Previous turn finished"],
            ["role": "assistant", "row_id": 12, "text": "Note without a timestamp"],
            ["role": "assistant", "row_id": 13, "timestamp": 140, "text": "Reply to queued prompt"],
            ["role": "assistant", "row_id": 14, "timestamp": 130, "text": "A backdated row"],
        ])
        var pending = queuedSend(owner: .init(profileID: nil, sessionID: "origin"), text: "Queued prompt")
        pending.markQueuedTurnStarted(at: Date(timeIntervalSince1970: 120))
        let reconciliation = SessionPendingSendReconciliation(unmatchedSends: [pending])

        #expect(
            reconciliation.mergingUnmatchedSends(into: restored).map(\.text) == [
                "Already in this chat", "Previous turn finished", "Note without a timestamp", "Queued prompt",
                "Reply to queued prompt", "A backdated row",
            ])
    }

    @Test func storedPromptWithSimulatorPreferenceResolvesItsPendingSend() {
        let model = DockModel(rpcClient: ResponsePersistenceRPCClient())
        defer { model.delegationMonitoringTask?.cancel() }
        let pending = ChatMessage(role: .user, text: "Yes go ahead")
        model.pendingSessionSends.append(
            SessionPendingSend(
                id: UUID(), owner: model.composerDraftKey,
                snapshot: SessionComposerDraft(
                    text: pending.text, images: [], pdfURLs: [], contexts: [], replyQuote: nil,
                    attachmentError: nil, pdfError: nil), message: pending, baselineRowID: 7, phase: .uncertain))
        let stored = DockModel.parseMessages([
            [
                "role": "user", "row_id": 8,
                "text": "Yes go ahead\n\n<herm-simulator-preference>\nHerm setting — ON.\n</herm-simulator-preference>",
            ],
            ["role": "assistant", "row_id": 9, "text": "Done."],
        ])
        #expect(stored.messages.first?.text == "Yes go ahead")
        let visible = model.reconcilePendingSends(
            for: model.composerDraftKey, transcript: stored)
        #expect(visible.unmatchedSends.isEmpty)
        #expect(model.pendingSessionSends.isEmpty)
    }

    @Test func unresolvedSendDoesNotCreateAnAssistantWarning() {
        let model = DockModel(rpcClient: ResponsePersistenceRPCClient())
        defer { model.delegationMonitoringTask?.cancel() }
        let snapshot = SessionComposerDraft(
            text: "unconfirmed", images: [], pdfURLs: [], contexts: [], replyQuote: nil,
            attachmentError: nil, pdfError: nil)
        model.pendingSessionSends.append(
            SessionPendingSend(
                id: UUID(), owner: model.composerDraftKey, snapshot: snapshot,
                message: ChatMessage(role: .user, text: snapshot.text), baselineRowID: 0))
        let visible = model.reconcilePendingSends(for: model.composerDraftKey, transcript: .init(messages: []))
        #expect(visible.unmatchedSends.allSatisfy { $0.message.role == .user })
        #expect(model.pendingSessionSends.count == 1)
    }

    @Test func identifiedStartRetiresOnlyTheMatchingQueuedStatus() async {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.delegationMonitoringTask?.cancel() }
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        let first = queuedSend(owner: model.composerDraftKey, text: "same", admissionID: "first")
        let next = queuedSend(owner: model.composerDraftKey, text: "same", admissionID: "next")
        model.pendingSessionSends = [first, next]

        let start: [String: Any] = ["admission_id": "first", "payload": [:]]
        model.receiveGatewayEvent("message.start", params: start.merging(["session_id": "other"]) { _, new in new })
        expect(model.pendingSessionSends.allSatisfy(\.isQueuedAtGateway))
        model.receiveGatewayEvent("message.start", params: start.merging(["session_id": "origin"]) { _, new in new })

        expect(model.pendingSessionSends.map(\.deliveryStatus) == [nil, .queued])
        expect(model.storedMessageReferences[first.message.id] == nil)
        _ = model.reconcilePendingSends(for: model.composerDraftKey, transcript: .init(messages: []))
        expect(model.pendingSessionSends.allSatisfy { $0.phase == .acknowledged })
    }

    @Test func deletingQueuedMessageUsesTheOwningAdmissionAndLeavesTheActiveTurnAlone() async throws {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.shutdown() }
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        model.receiveGatewayEvent("message.start", params: ["session_id": "origin", "payload": [:]])
        let active = try #require(model.streamingMessageID)
        let owner = model.composerDraftKey
        let first = queuedSend(owner: owner, text: "Same message", admissionID: "first")
        let next = queuedSend(owner: owner, text: "Same message", admissionID: "next")
        model.pendingSessionSends = [first, next]
        model.messages.append(contentsOf: [first.message, next.message])
        rpc.queuedPromptReceipt = admissionReceipt("first", status: "queued")
        rpc.queuedPromptCancellation = admissionReceipt("first", status: "terminal", outcome: "cancelled")

        await model.deleteQueuedMessage(first.message.id, owner: owner, generation: model.sessionResumeGeneration)

        let request = try #require(rpc.requests.first { $0.method == "prompt.cancel" })
        #expect(request.params["session_id"] as? String == "origin")
        #expect(request.params["admission_id"] as? String == "first")
        #expect(model.pendingSessionSends.map(\.id) == [next.id])
        #expect(!model.messages.contains { $0.id == first.message.id })
        #expect(model.messages.contains { $0.id == next.message.id })
        #expect(model.streamingMessageID == active)
    }

    @Test(arguments: [
        "started before delete", "started during delete", "cancelled after starting", "wrong receipt",
        "wrong admission", "timeout",
    ])
    func deletingQueuedMessagePreservesRowsWithoutConfirmedCancellation(scenario: String) async throws {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        model.actionErrors = DockActionErrorCenter()
        defer { model.shutdown() }
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        let owner = model.composerDraftKey
        let queued = queuedSend(owner: owner, text: "Keep this message", admissionID: "first")
        model.pendingSessionSends = [queued]
        model.messages.append(queued.message)
        let alreadyStarted = scenario == "started before delete"
        let wrongAdmission = scenario == "wrong admission"
        rpc.queuedPromptReceipt = admissionReceipt(
            wrongAdmission ? "other" : "first", status: alreadyStarted ? "started" : "queued")
        if scenario == "started during delete" {
            rpc.queuedPromptCancellation = admissionReceipt("first", status: "terminal", outcome: "interrupted")
        } else if scenario == "cancelled after starting" {
            var receipt = admissionReceipt("first", status: "terminal", outcome: "cancelled")
            receipt["execution_generation"] = 7
            rpc.queuedPromptCancellation = receipt
        } else {
            rpc.queuedPromptCancellation = admissionReceipt("other", status: "terminal", outcome: "cancelled")
        }
        if scenario == "timeout" { rpc.timeoutMethod = "prompt.cancel" }

        await model.deleteQueuedMessage(queued.message.id, owner: owner, generation: model.sessionResumeGeneration)

        #expect(model.messages.contains { $0.id == queued.message.id })
        #expect(model.pendingSessionSends.map(\.id) == [queued.id])
        #expect(rpc.requests.contains { $0.method == "prompt.cancel" } == (!alreadyStarted && !wrongAdmission))
        #expect(model.actionErrors.current?.title == "Could not delete queued message")
    }

    @Test func queuedCancellationEventDoesNotCompleteTheActiveReply() async throws {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        let workspace = DockModel(rpcClient: ResponsePersistenceRPCClient())
        defer {
            model.shutdown()
            workspace.shutdown()
        }
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        let subscription = model.subscribeSessionEvents(from: workspace.eventRouter, requestedSessionID: nil)
        defer { workspace.eventRouter.unsubscribe(subscription) }
        model.receiveGatewayEvent("message.start", params: ["session_id": "origin", "payload": [:]])
        let active = try #require(model.streamingMessageID)
        let queued = queuedSend(owner: model.composerDraftKey, text: "Withdrawn", admissionID: "queued")
        model.pendingSessionSends = [queued]
        model.messages.append(queued.message)
        workspace.receiveGatewayEvent(
            "message.complete",
            params: [
                "session_id": "origin", "admission_id": "queued",
                "payload": ["text": "", "admission_id": "queued", "outcome": "cancelled"],
            ])
        #expect(model.pendingSessionSends.isEmpty)
        #expect(!model.messages.contains { $0.id == queued.message.id })
        #expect(model.streamingMessageID == active)
        #expect(model.isSending)
    }

    private func admissionReceipt(_ admissionID: String, status: String, outcome: String? = nil) -> [String: Any] {
        var receipt: [String: Any] = [
            "ref": ["session_id": "origin", "profile_id": "/fixture"],
            "admission_id": admissionID, "status": status,
        ]
        receipt["outcome"] = outcome
        return receipt
    }

    @Test func legacyStartChecksStoredTailWithoutClearingLaterQueuedRow() async throws {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.delegationMonitoringTask?.cancel() }
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        let first = queuedSend(owner: model.composerDraftKey, text: "run now")
        let next = queuedSend(owner: model.composerDraftKey, text: "run later")
        model.pendingSessionSends = [first, next]
        rpc.historyRows = [
            ["id": 11, "role": "user", "content": first.message.text],
            [
                "id": 12, "role": "user", "content": next.message.text,
                "display_metadata": #"{"_queued_prompt":true}"#,
            ],
        ]

        model.receiveGatewayEvent("message.start", params: ["session_id": "origin", "payload": [:]])
        try await waitFor { model.storedMessageReferences[first.message.id]?.rowID == 11 }
        expect(model.pendingSessionSends.map(\.id) == [next.id])
        expect(model.pendingSessionSends.first?.isQueuedAtGateway == true)
    }

    private func queuedSend(
        owner: SessionComposerDraft.Key, text: String, admissionID: String? = nil
    ) -> SessionPendingSend {
        SessionPendingSend(
            id: UUID(), owner: owner,
            snapshot: SessionComposerDraft(
                text: text, images: [], pdfURLs: [], contexts: [], replyQuote: nil, attachmentError: nil, pdfError: nil),
            message: ChatMessage(role: .user, text: text), baselineRowID: 10,
            phase: .acknowledged, acceptedStatus: "queued", admissionID: admissionID)
    }

    @Test func earlierCompletionCannotConfirmLaterQueuedSend() {
        let model = DockModel(rpcClient: ResponsePersistenceRPCClient())
        defer { model.delegationMonitoringTask?.cancel() }
        let owner = model.composerDraftKey
        let snapshot = SessionComposerDraft(
            text: "same", images: [], pdfURLs: [], contexts: [], replyQuote: nil,
            attachmentError: nil, pdfError: nil)
        let first = ChatMessage(role: .user, text: "same")
        let second = ChatMessage(role: .user, text: "same")
        let firstID = UUID()
        model.pendingSessionSends = [
            SessionPendingSend(id: firstID, owner: owner, snapshot: snapshot, message: first, baselineRowID: 10),
            SessionPendingSend(
                id: UUID(), owner: owner, snapshot: snapshot, message: second, baselineRowID: 10,
                phase: .acknowledged, acceptedStatus: "queued"),
        ]
        model.confirmPendingSend(firstID, owner: owner, receipt: ["user_row_id": 11])

        let assistant = UUID()
        model.applyMessagePinReceipt(
            ["complete": true, "user_row_id": 11, "final_assistant_row_id": 12],
            assistantMessageID: assistant)
        #expect(model.pendingSessionSends.count == 1)
        #expect(model.storedMessageReferences[second.id] == nil)
        #expect(model.transcriptMessageIDsByRowID[11] == first.id)
        #expect(model.storedMessageReferences[assistant]?.rowID == 12)
    }

    @Test func prependedStoredRowResolvesItsPendingSend() {
        let model = DockModel(rpcClient: ResponsePersistenceRPCClient())
        defer { model.delegationMonitoringTask?.cancel() }
        let message = ChatMessage(role: .user, text: "stored prompt")
        let tail = ChatMessage(role: .hermes, text: "tail")
        let snapshot = SessionComposerDraft(
            text: message.text, images: [], pdfURLs: [], contexts: [], replyQuote: nil,
            attachmentError: nil, pdfError: nil)
        model.messages = [message, tail]
        model.pendingSessionSends.append(
            SessionPendingSend(
                id: UUID(), owner: model.composerDraftKey, snapshot: snapshot, message: message, baselineRowID: 10,
                phase: .uncertain))
        model.prependEarlierTranscript(
            [["row_id": 11, "role": "user", "content": message.text]],
            cursor: TranscriptHistoryCursor(storageSessionID: "stored", profileID: nil))
        #expect(model.pendingSessionSends.isEmpty)
        #expect(model.messages.filter { $0.role == .user }.count == 1)
        #expect(model.storedMessageReferences[message.id]?.rowID == 11)
        #expect(model.messages.last?.id == tail.id)
    }

    @Test func prependedClaimedOrOlderRowCannotResolveAnotherSend() {
        let model = DockModel(rpcClient: ResponsePersistenceRPCClient())
        defer { model.delegationMonitoringTask?.cancel() }
        let owner = model.composerDraftKey
        let snapshot = SessionComposerDraft(
            text: "same", images: [], pdfURLs: [], contexts: [], replyQuote: nil,
            attachmentError: nil, pdfError: nil)
        let first = UUID()
        let second = UUID()
        for id in [first, second] {
            model.pendingSessionSends.append(
                SessionPendingSend(
                    id: id, owner: owner, snapshot: snapshot,
                    message: ChatMessage(role: .user, text: "same"), baselineRowID: 10, phase: .uncertain))
        }
        model.confirmPendingSend(first, owner: owner, receipt: ["user_row_id": 11])
        let cursor = TranscriptHistoryCursor(storageSessionID: "stored", profileID: nil)
        model.prependEarlierTranscript([["row_id": 11, "role": "user", "content": "same"]], cursor: cursor)
        model.prependEarlierTranscript([["row_id": 10, "role": "user", "content": "same"]], cursor: cursor)
        #expect(model.pendingSessionSends.contains { $0.id == second })
        model.prependEarlierTranscript([["row_id": 12, "role": "user", "content": "same"]], cursor: cursor)
        #expect(!model.pendingSessionSends.contains { $0.id == second })
    }

    @Test func repeatedChecksCannotReuseAnIdenticalStoredRow() {
        let model = DockModel(rpcClient: ResponsePersistenceRPCClient())
        defer { model.delegationMonitoringTask?.cancel() }
        let owner = model.composerDraftKey
        let snapshot = SessionComposerDraft(
            text: "same", images: [], pdfURLs: [], contexts: [], replyQuote: nil,
            attachmentError: nil, pdfError: nil)
        for _ in 0..<2 {
            model.pendingSessionSends.append(
                SessionPendingSend(
                    id: UUID(), owner: owner, snapshot: snapshot,
                    message: ChatMessage(role: .user, text: "same"), baselineRowID: 10, phase: .uncertain))
        }
        let stored = ChatMessage(role: .user, text: "same")
        _ = model.reconcilePendingSends(for: owner, transcript: .init(messages: [stored], rowIDs: [11: stored.id]))
        #expect(model.pendingSessionSends.count == 1)
        _ = model.reconcilePendingSends(for: owner, transcript: .init(messages: [stored], rowIDs: [11: stored.id]))
        #expect(model.pendingSessionSends.count == 1)
    }

    @Test func rowClaimsAreOwnerScopedAndRestrictedMatchesAreExact() {
        let model = DockModel(rpcClient: ResponsePersistenceRPCClient())
        defer { model.delegationMonitoringTask?.cancel() }
        let owner = model.composerDraftKey
        let other = SessionComposerDraft.Key(profileID: owner.profileID, sessionID: "other")
        let snapshot = SessionComposerDraft(
            text: "same", images: [], pdfURLs: [], contexts: [], replyQuote: nil,
            attachmentError: nil, pdfError: nil)
        let first = UUID()
        let second = UUID()
        let third = UUID()
        for (id, key) in [(first, owner), (second, owner), (third, other)] {
            model.pendingSessionSends.append(
                SessionPendingSend(
                    id: id, owner: key, snapshot: snapshot,
                    message: ChatMessage(role: .user, text: "same"), baselineRowID: 10, phase: .uncertain))
        }
        let row11 = ChatMessage(role: .user, text: "same")
        let row12 = ChatMessage(role: .user, text: "same")
        let result = model.reconcilePendingSends(
            for: owner, transcript: .init(messages: [row11, row12], rowIDs: [11: row11.id, 12: row12.id]),
            restrictedTo: [second])
        #expect(result.resolved.first?.sendID == second)
        #expect(result.resolved.first?.rowID == 11)
        model.clearMessagePins()
        model.confirmPendingSend(first, owner: owner, receipt: ["user_row_id": 11])
        #expect(model.pendingSessionSends.contains { $0.id == first })
        model.confirmPendingSend(third, owner: other, receipt: ["user_row_id": 11])
        #expect(!model.pendingSessionSends.contains { $0.id == third })
        #expect(model.deliveryRowClaims[owner]?[11] == second)
        #expect(model.deliveryRowClaims[other]?[11] == third)
        #expect(model.storedMessageReferences.isEmpty)
        let later = model.reconcilePendingSends(
            for: owner, transcript: .init(messages: [row11, row12], rowIDs: [11: row11.id, 12: row12.id]))
        #expect(later.resolved.first?.sendID == first)
        #expect(later.resolved.first?.rowID == 12)
    }

    @Test func profilesWithSameSessionOwnIndependentRowClaims() {
        let model = DockModel(rpcClient: ResponsePersistenceRPCClient())
        defer { model.delegationMonitoringTask?.cancel() }
        model.sessionStorageID = "shared"
        let snapshot = SessionComposerDraft(
            text: "same", images: [], pdfURLs: [], contexts: [], replyQuote: nil,
            attachmentError: nil, pdfError: nil)
        var owners: [SessionComposerDraft.Key] = []
        var ids: [UUID] = []
        for profile in ["alpha", "beta"] {
            model.sessionProfileID = profile
            let owner = model.composerDraftKey
            let id = UUID()
            let message = ChatMessage(role: .user, text: "same")
            model.pendingSessionSends.append(
                SessionPendingSend(id: id, owner: owner, snapshot: snapshot, message: message, baselineRowID: 10))
            model.confirmPendingSend(id, owner: owner, receipt: ["user_row_id": 11])
            #expect(model.storedMessageReferences[message.id]?.rowID == 11)
            owners.append(owner)
            ids.append(id)
            model.clearMessagePins()
        }
        #expect(owners[0].sessionID == owners[1].sessionID)
        #expect(owners[0].profileID != owners[1].profileID)
        #expect(model.deliveryRowClaims[owners[0]]?[11] == ids[0])
        #expect(model.deliveryRowClaims[owners[1]]?[11] == ids[1])
        #expect(model.pendingSessionSends.isEmpty)
    }

    @Test func unassociatedCompletionLeavesUserPending() {
        let model = DockModel(rpcClient: ResponsePersistenceRPCClient())
        defer { model.delegationMonitoringTask?.cancel() }
        let snapshot = SessionComposerDraft(
            text: "pending", images: [], pdfURLs: [], contexts: [], replyQuote: nil,
            attachmentError: nil, pdfError: nil)
        let message = ChatMessage(role: .user, text: "pending")
        model.pendingSessionSends.append(
            SessionPendingSend(
                id: UUID(), owner: model.composerDraftKey, snapshot: snapshot,
                message: message, baselineRowID: 0))
        for receipt: [String: Any]? in [
            nil, ["complete": false, "user_row_id": 1],
            ["complete": true, "user_row_id": true], ["complete": true, "user_row_id": 42],
        ] {
            model.applyMessagePinReceipt(receipt, assistantMessageID: nil)
        }
        #expect(model.pendingSessionSends.count == 1)
        #expect(model.storedMessageReferences[message.id] == nil)
    }

    @Test func receiptsConfirmOnlyTheMatchingOwnerAndPositiveInteger() {
        let model = DockModel(rpcClient: ResponsePersistenceRPCClient())
        defer { model.delegationMonitoringTask?.cancel() }
        let owner = model.composerDraftKey
        let other = SessionComposerDraft.Key(profileID: owner.profileID, sessionID: "other")
        let snapshot = SessionComposerDraft(
            text: "receipt", images: [], pdfURLs: [], contexts: [], replyQuote: nil,
            attachmentError: nil, pdfError: nil)
        let id = UUID()
        let message = ChatMessage(role: .user, text: snapshot.text)
        model.pendingSessionSends.append(
            SessionPendingSend(id: id, owner: owner, snapshot: snapshot, message: message, baselineRowID: 0))
        for invalid: Any in [true, 0, -1, "3", 1.5] {
            model.confirmPendingSend(id, owner: owner, receipt: ["user_row_id": invalid])
            #expect(model.pendingSessionSends.count == 1)
        }
        model.confirmPendingSend(id, owner: other, receipt: ["user_row_id": 42])
        #expect(model.pendingSessionSends.count == 1)
        model.confirmPendingSend(id, owner: owner, receipt: ["user_row_id": 42])
        #expect(model.pendingSessionSends.isEmpty)
        #expect(model.storedMessageReferences[message.id]?.rowID == 42)
    }

    @Test func legacyAliasSurvivesEmptyCheckAndUnrelatedPrepend() async throws {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.delegationMonitoringTask?.cancel() }
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        let snapshot = SessionComposerDraft(
            text: "legacy", images: [], pdfURLs: [], contexts: [], replyQuote: nil,
            attachmentError: nil, pdfError: nil)
        let id = UUID()
        let optimistic = ChatMessage(role: .user, text: "legacy")
        model.pendingSessionSends.append(
            SessionPendingSend(
                id: id, owner: model.composerDraftKey, snapshot: snapshot, message: optimistic,
                baselineRowID: 10, phase: .uncertain))
        rpc.resumeRows = [["role": "user", "content": "legacy"]]
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        let alias = try #require(model.messages.first(where: { $0.text == "legacy" })?.id)
        #expect(alias != optimistic.id)
        #expect(model.pendingSessionSends.first?.visibleMessageID == alias)
        await model.checkDeliveryStatus()
        #expect(model.pendingSessionSends.first?.visibleMessageID == alias)
        let unseen = ChatMessage(role: .user, text: "legacy")
        _ = model.reconcilePendingSends(for: model.composerDraftKey, transcript: .init(messages: [unseen], rowIDs: [:]))
        #expect(model.pendingSessionSends.first?.visibleMessageID == alias)
        model.prependEarlierTranscript(
            [["row_id": 4, "role": "user", "content": "unrelated"]],
            cursor: TranscriptHistoryCursor(storageSessionID: "origin", profileID: nil))
        #expect(model.pendingSessionSends.first?.visibleMessageID == alias)
        model.confirmPendingSend(id, owner: model.composerDraftKey, receipt: ["user_row_id": 11])
        #expect(model.storedMessageReferences[alias]?.rowID == 11)
        #expect(model.storedMessageReferences[optimistic.id] == nil)
    }

    @Test func replacingTranscriptClearsObsoleteLegacyAlias() async throws {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.delegationMonitoringTask?.cancel() }
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        let snapshot = SessionComposerDraft(
            text: "legacy", images: [], pdfURLs: [], contexts: [], replyQuote: nil,
            attachmentError: nil, pdfError: nil)
        let optimistic = ChatMessage(role: .user, text: "legacy")
        model.pendingSessionSends.append(
            SessionPendingSend(
                id: UUID(), owner: model.composerDraftKey, snapshot: snapshot, message: optimistic,
                baselineRowID: 10, phase: .uncertain))
        rpc.resumeRows = [["role": "user", "content": "legacy"]]
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        #expect(model.pendingSessionSends.first?.visibleMessageID != nil)
        rpc.resumeRows = []
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        #expect(model.pendingSessionSends.first?.visibleMessageID == nil)
        #expect(model.messages.contains { $0.id == optimistic.id })
    }

    @Test func repeatedHistoryChecksClaimDistinctRowsAcrossNavigation() async throws {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.delegationMonitoringTask?.cancel() }
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        let owner = model.composerDraftKey
        let snapshot = SessionComposerDraft(
            text: "same", images: [], pdfURLs: [], contexts: [], replyQuote: nil,
            attachmentError: nil, pdfError: nil)
        let first = ChatMessage(role: .user, text: "same")
        let second = ChatMessage(role: .user, text: "same")
        model.messages = [first, second]
        for message in [first, second] {
            model.pendingSessionSends.append(
                SessionPendingSend(
                    id: UUID(), owner: owner, snapshot: snapshot, message: message,
                    baselineRowID: 10, phase: .uncertain))
        }
        rpc.historyRows = [["id": 11, "role": "user", "content": "same"]]
        let wrongProfile = SessionComposerDraft.Key(profileID: "other-profile", sessionID: owner.sessionID)
        let pathsBefore = rpc.historyPaths.count
        await model.checkDeliveryStatus(owner: wrongProfile)
        #expect(rpc.historyPaths.count == pathsBefore)
        await model.checkDeliveryStatus()
        #expect(model.storedMessageReferences[first.id]?.rowID == 11)
        #expect(model.storedMessageReferences[second.id] == nil)
        await model.checkDeliveryStatus()
        #expect(model.pendingSessionSends.count == 1)
        #expect(model.storedMessageReferences[second.id] == nil)
        #expect(await model.resumeSession(session("other"), reportFailure: true))
        #expect(model.composerDraftKey != owner)
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        let visible = try #require(model.pendingSessionSends.first?.message.id)
        #expect(visible == second.id)
        rpc.historyRows.append(["id": 12, "role": "user", "content": "same"])
        await model.checkDeliveryStatus()
        #expect(model.pendingSessionSends.isEmpty)
        #expect(model.storedMessageReferences[second.id]?.rowID == 12)
        #expect(model.transcriptMessageIDsByRowID[12] == second.id)
        #expect(model.deliveryRowClaims[owner]?[11] != model.deliveryRowClaims[owner]?[12])
    }

    @Test func recoveryNamespaceSurvivesFreshLocalGatewaySettings() {
        let first = DockModel(rpcClient: ResponsePersistenceRPCClient(), secondaryGatewaySettings: .init())
        let next = DockModel(rpcClient: ResponsePersistenceRPCClient(), secondaryGatewaySettings: .init())
        defer {
            first.shutdown()
            next.shutdown()
        }
        #expect(first.gatewaySettings.id != next.gatewaySettings.id)
        #expect(first.sendRecoveryGatewayID == next.sendRecoveryGatewayID)
    }

    @Test(arguments: [false, true])
    func unconfirmedSendSurvivesRestartAndResendChecksHistory(storedBeforeRetry: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SessionSendRecovery(root: folder.appendingPathComponent("pending"))
        let imageURL = folder.appendingPathComponent("example.png")
        let imageBytes = Data([1, 2, 3])
        try imageBytes.write(to: imageURL)
        let firstRPC = ResponsePersistenceRPCClient()
        firstRPC.timeoutMethod = "prompt.submit"
        let first = DockModel(rpcClient: firstRPC, sendRecovery: store)
        #expect(await first.resumeSession(session("origin"), reportFailure: true))
        first.isVoiceMicMuted = true
        first.voiceSessionID = first.sessionID
        first.voiceState = .listening
        first.draft = "Review this image"
        first.pendingImages = [
            ImageAttachment(image: NSImage(size: NSSize(width: 2, height: 2)), fileURL: imageURL)
        ]
        let originalImage = try #require(first.pendingImages.first)
        var review = ChatContext(id: "browser-review:example", title: "1 browser pin", body: "Pin 2")
        review.browserReviewImages = [2: originalImage.id]
        first.attachedContexts = [review]
        first.send()
        try await waitFor { first.pendingSessionSends.first?.phase == .uncertain && !first.isSending }
        let pending = try #require(first.pendingSessionSends.first)
        let sentText = try #require(pending.submittedText)
        #expect(sentText.contains("Pin 2 screenshot: Image 1"))
        expect(firstRPC.requests.first { $0.method == "prompt.submit" }?.params["voice_turn"] as? Bool == true)
        first.shutdown()
        try FileManager.default.removeItem(at: imageURL)

        let rpc = ResponsePersistenceRPCClient()
        rpc.submissionReceipt = ["status": "streaming", "user_row_id": 5]
        let restarted = DockModel(rpcClient: rpc, sendRecovery: store)
        defer { restarted.shutdown() }
        #expect(await restarted.resumeSession(session("other"), reportFailure: true))
        expect(restarted.pendingSessionSends.isEmpty)
        #expect(await restarted.resumeSession(session("origin"), reportFailure: true))
        let owner = restarted.composerDraftKey
        expect(restarted.pendingSessionSends.first?.deliveryStatus == .unconfirmed)
        let restored = try #require(restarted.pendingSessionSends.first?.snapshot)
        let restoredImage = try #require(restored.images.first)
        #expect(restoredImage.id != originalImage.id)
        #expect(restored.contexts.first?.browserReviewImages?[2] == restoredImage.id)
        expect(restarted.messages.first?.id == pending.message.id)
        expect(restarted.messages.first?.hasImages == true)
        await restarted.refreshCurrentSession()
        expect(restarted.messages.filter { $0.id == pending.message.id }.count == 1)
        expect(rpc.requests.allSatisfy { $0.method != "prompt.submit" })

        if storedBeforeRetry {
            rpc.historyRows = [["id": 5, "role": "user", "content": sentText]]
        }
        restarted.draft = "Keep this newer draft"
        let historyBeforeRetry = rpc.historyPaths.count
        await restarted.resendPendingMessage(
            pending.message.id, owner: owner, generation: restarted.sessionResumeGeneration)
        try await waitFor { restarted.pendingSessionSends.isEmpty }
        expect(restarted.draft == "Keep this newer draft")
        expect(restarted.messages.filter { $0.id == pending.message.id }.count == 1)
        let retryReads = rpc.historyPaths.dropFirst(historyBeforeRetry).filter {
            $0.hasPrefix("/api/sessions/origin/messages?")
        }
        #expect(retryReads.count == 1)
        let submissions = rpc.requests.filter { $0.method == "prompt.submit" }
        if storedBeforeRetry {
            expect(submissions.isEmpty)
        } else {
            expect(submissions.count == 1)
            expect(submissions.first?.params["session_id"] as? String == "origin")
            expect(submissions.first?.params["voice_turn"] as? Bool == true)
            #expect((submissions.first?.params["text"] as? String)?.contains("Pin 2 screenshot: Image 1") == true)
            let attachment = rpc.requests.first { $0.method == "image.attach_bytes" }
            expect(attachment?.params["content_base64"] as? String == imageBytes.base64EncodedString())
        }
        let recovered = try store.load(gatewayID: restarted.sendRecoveryGatewayID, owner: owner)
        expect(recovered.isEmpty)
    }

    @Test func checkingDeliveryReadsHistoryWithoutSubmittingAgain() async throws {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.delegationMonitoringTask?.cancel() }
        #expect(await model.resumeSession(session("origin"), reportFailure: true, reviewUnread: false))
        let snapshot = SessionComposerDraft(
            text: "check me", images: [], pdfURLs: [], contexts: [], replyQuote: nil,
            attachmentError: nil, pdfError: nil)
        let message = ChatMessage(role: .user, text: snapshot.text)
        model.messages.append(message)
        model.pendingSessionSends.append(
            SessionPendingSend(
                id: UUID(), owner: model.composerDraftKey, snapshot: snapshot, message: message,
                baselineRowID: 4, phase: .uncertain))
        rpc.historyRows = [["id": 5, "role": "user", "content": "check me"]]
        // Resume can still refresh configuration and delegation in the background.
        let before = rpc.requests.count { $0.method == "prompt.submit" }
        await model.checkDeliveryStatus()
        #expect(rpc.historyPaths.count == 1)
        #expect(rpc.requests.count { $0.method == "prompt.submit" } == before)
        #expect(model.pendingSessionSends.isEmpty)
        #expect(model.storedMessageReferences[message.id]?.rowID == 5)
        #expect(model.messages.filter { $0.id == message.id }.count == 1)
    }

    @Test func failedDeliveryCheckLeavesMessageUnconfirmed() async throws {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.delegationMonitoringTask?.cancel() }
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        let snapshot = SessionComposerDraft(
            text: "check me", images: [], pdfURLs: [], contexts: [], replyQuote: nil,
            attachmentError: nil, pdfError: nil)
        model.pendingSessionSends.append(
            SessionPendingSend(
                id: UUID(), owner: model.composerDraftKey, snapshot: snapshot,
                message: ChatMessage(role: .user, text: snapshot.text), baselineRowID: 0, phase: .uncertain))
        rpc.historyFails = true
        await model.checkDeliveryStatus()
        #expect(model.pendingSessionSends.count == 1)
        #expect(model.deliveryCheckNotes[model.composerDraftKey] == "Status check unavailable")
        #expect(model.deliveryChecksInFlight.isEmpty)
    }

    @Test func submittedPayloadMatchesParsedResumeRow() async throws {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.delegationMonitoringTask?.cancel() }
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        let payload = "Question\n\n@file:/tmp/reference.txt"
        let snapshot = SessionComposerDraft(
            text: "Question", images: [], pdfURLs: [], contexts: [], replyQuote: nil,
            attachmentError: nil, pdfError: nil)
        model.pendingSessionSends.append(
            SessionPendingSend(
                id: UUID(), owner: model.composerDraftKey, snapshot: snapshot,
                message: ChatMessage(role: .user, text: "Question"), baselineRowID: 0,
                submittedText: payload, phase: .acknowledged))
        rpc.resumeRows = [["row_id": 1, "role": "user", "content": payload]]
        #expect(await model.resumeSession(session("other"), reportFailure: true))
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        expect(model.pendingSessionSends.isEmpty)
        expect(model.messages.filter { $0.role == .user }.count == 1)
    }

    @Test func recalledMemoryDoesNotDuplicateConfirmedMessageOnReturn() async throws {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.delegationMonitoringTask?.cancel() }
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        let prompt = "Fix this error"
        model.pendingSessionSends.append(
            SessionPendingSend(
                id: UUID(), owner: model.composerDraftKey,
                snapshot: SessionComposerDraft(
                    text: prompt, images: [], pdfURLs: [], contexts: [], replyQuote: nil,
                    attachmentError: nil, pdfError: nil),
                message: ChatMessage(role: .user, text: prompt), baselineRowID: 0,
                submittedText: prompt, phase: .acknowledged))
        rpc.resumeRows = [
            [
                "row_id": 1, "role": "user",
                "content": prompt + "\n\n<memory-context>\n"
                    + "[System note: The following is recalled memory context, NOT new user input. Background.]\n"
                    + "Recall\n</memory-context>",
            ]
        ]
        #expect(await model.resumeSession(session("other"), reportFailure: true))
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        expect(model.pendingSessionSends.isEmpty)
        expect(model.messages.filter { $0.role == .user }.map(\.text) == [prompt])
        expect(!model.messages.contains { $0.text.contains("could not confirm") })
        expect(
            DockModel.userTextWithoutRecalledMemory("Explain <memory-context> tags") == "Explain <memory-context> tags")
    }

    @Test func capacityKeepsDequeuedPromptAndAttachments() async throws {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.delegationMonitoringTask?.cancel() }
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        let snapshot = SessionComposerDraft(
            text: "pending", images: [], pdfURLs: [], contexts: [], replyQuote: nil,
            attachmentError: nil, pdfError: nil)
        for _ in 0..<256 {
            model.pendingSessionSends.append(
                SessionPendingSend(
                    id: UUID(), owner: model.composerDraftKey, snapshot: snapshot,
                    message: ChatMessage(role: .user, text: "pending"), baselineRowID: 0))
        }
        let pdf = URL(fileURLWithPath: "/tmp/queued.pdf")
        let queued = QueuedPrompt(sessionID: "origin", text: "queued", images: [], pdfURLs: [pdf])
        model.queuedPrompts = [queued]
        model.drainQueuedPromptIfIdle()
        expect(model.queuedPrompts.first?.id == queued.id)
        expect(model.queuedPrompts.first?.pdfURLs == [pdf])
        expect(!rpc.requests.contains { $0.method == "prompt.submit" })
    }

    @Test func recoveryWaitsUntilNewerDraftIsConsumed() async throws {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.delegationMonitoringTask?.cancel() }
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        let snapshot = SessionComposerDraft(
            text: "older", images: [], pdfURLs: [], contexts: [], replyQuote: nil,
            attachmentError: nil, pdfError: nil)
        model.pendingSessionSends.append(
            SessionPendingSend(
                id: UUID(), owner: model.composerDraftKey, snapshot: snapshot,
                message: ChatMessage(role: .user, text: "older"), baselineRowID: 0, phase: .notSent))
        model.draft = "newer"
        model.send()
        expect(model.draft == "older")
    }

    @Test func recoveryWaitsForAllComposerContentAfterTextIsCleared() async throws {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.delegationMonitoringTask?.cancel() }
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        let snapshot = SessionComposerDraft(
            text: "older", images: [], pdfURLs: [], contexts: [], replyQuote: nil,
            attachmentError: nil, pdfError: nil)
        model.pendingSessionSends.append(
            SessionPendingSend(
                id: UUID(), owner: model.composerDraftKey, snapshot: snapshot,
                message: ChatMessage(role: .user, text: "older"), baselineRowID: 0, phase: .notSent))
        model.draft = "newer"
        model.pendingPDFURLs = [URL(fileURLWithPath: "/tmp/newer.pdf")]
        model.attachedContexts = [ChatContext(id: "new", title: "New", body: "context")]
        model.replyQuote = ReplyQuote(author: "Herm", text: "quote")
        model.draft = ""
        model.restorePendingSendIfPossible(for: model.composerDraftKey)
        expect(model.draft.isEmpty && !model.composerIsEmptyForRecovery)
        model.pendingPDFURLs = []
        model.attachedContexts = []
        model.restorePendingSendIfPossible(for: model.composerDraftKey)
        expect(model.draft.isEmpty && !model.composerIsEmptyForRecovery)
        model.replyQuote = nil
        expect(model.composerIsEmptyForRecovery)
        model.restorePendingSendIfPossible(for: model.composerDraftKey)
        expect(model.draft == "older")
    }

    @Test func acceptedStopSurvivesNavigationAndDoesNotAffectOtherSession() async throws {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.delegationMonitoringTask?.cancel() }
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        model.receiveGatewayEvent("message.start", params: ["session_id": "origin", "payload": [:]])
        model.receiveGatewayEvent(
            "message.delta", params: ["session_id": "origin", "payload": ["delta": "Before stop"]])
        await model.stop()?.value
        expect(!model.isSending)
        #expect(await model.resumeSession(session("other"), reportFailure: true))
        model.receiveGatewayEvent("message.start", params: ["session_id": "other", "payload": [:]])
        model.receiveGatewayEvent(
            "message.delta", params: ["session_id": "other", "payload": ["delta": "Other reply"]])
        model.receiveGatewayEvent(
            "message.delta", params: ["session_id": "origin", "payload": ["delta": "Late output"]])
        expect(model.streamingMessageBuffer == "Other reply")
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        model.receiveGatewayEvent(
            "message.delta", params: ["session_id": "origin", "payload": ["delta": "Late output"]])
        model.receiveGatewayEvent(
            "message.complete", params: ["session_id": "origin", "payload": ["text": "Late output"]])
        expect(!model.isSending)
        expect(!model.messages.contains { $0.text.contains("Late output") })
        #expect(await model.resumeSession(session("other"), reportFailure: true))
        model.receiveGatewayEvent("message.start", params: ["session_id": "other", "payload": [:]])
        model.receiveGatewayEvent(
            "message.delta", params: ["session_id": "other", "payload": ["delta": "Still works"]])
        expect(model.isSending && model.streamingMessageBuffer == "Still works")
    }

    @Test func refusedStopAfterReturnAppearsOnOrigin() async throws {
        let rpc = ResponsePersistenceRPCClient()
        rpc.holdInterrupt = true
        rpc.interruptResponse = ["status": "not_interrupted"]
        rpc.resumeRunning = true
        let model = DockModel(rpcClient: rpc)
        defer {
            model.delegationMonitoringTask?.cancel()
            rpc.interruptContinuation?.resume()
        }
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        let stop = model.stop()
        try await waitFor { rpc.interruptIsHeld }
        #expect(await model.resumeSession(session("other"), reportFailure: true))
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        rpc.interruptContinuation?.resume()
        rpc.interruptContinuation = nil
        await stop?.value
        expect(model.interruptState.isFailed)
    }

    @Test func navigationBeforeSubmissionMustReturnTheUnsentDraftToItsOrigin() async throws {
        let rpc = ResponsePersistenceRPCClient()
        let model = DockModel(rpcClient: rpc)
        defer { model.delegationMonitoringTask?.cancel() }
        #expect(await model.resumeSession(session("origin"), reportFailure: true))
        rpc.holdNextConnect = true
        defer { rpc.releaseConnect() }
        model.draft = "Recover my unsent message"
        var reportedSubmission = false
        var submissionError: String?
        model.send(onSubmission: { error in
            reportedSubmission = true
            submissionError = error
        })
        try await waitFor { rpc.connectIsHeld }
        expect(model.messages.contains { $0.text == "Recover my unsent message" })

        #expect(await model.resumeSession(session("other"), reportFailure: true))
        rpc.releaseConnect()
        try await waitFor { reportedSubmission }
        #expect(submissionError != nil)
        #expect(!rpc.requests.contains { $0.method == "prompt.submit" })
        expect(model.draft.isEmpty)
        #expect(await model.resumeSession(session("origin"), reportFailure: true))

        expect(model.draft == "Recover my unsent message")
        expect(!model.messages.contains { $0.text == "Recover my unsent message" })
    }
}
