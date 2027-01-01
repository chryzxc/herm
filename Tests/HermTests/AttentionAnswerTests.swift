import AppKit
import Combine
import Foundation
import Testing

@testable import Herm

@MainActor
private final class AttentionAnswerRPC: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var requests: [(String, [String: Any])] = []
    var pending: CheckedContinuation<[String: Any], Error>?
    var pendingApprovals: [[String: Any]] = []
    var openRequests: [[String: Any]]?
    var nativeVerified = false
    var replayResult: [String: Any]?
    var resumeResult: [String: Any]?
    var transcriptRows: [[String: Any]] = []

    func connect() async throws {}
    func close() {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        requests.append((method, params))
        if method == "approval.pending" { return ["approvals": pendingApprovals] }
        if method == "session.events.since" { return replayResult ?? openRequests.map { ["open_requests": $0] } ?? [:] }
        if method == "session.resume", let resumeResult { return resumeResult }
        if ["approval.respond", "clarify.respond", "request.answer"].contains(method) {
            return try await withCheckedThrowingContinuation { pending = $0 }
        }
        return [:]
    }

    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        ["messages": transcriptRows, "pagination": ["returned": transcriptRows.count]]
    }
}

@MainActor
struct AttentionAnswerTests {
    @Test func decisionGlimpseHoverKeepsExactRequest() async throws {
        let rpc = AttentionAnswerRPC()
        let model = makeModel(rpc)
        var scheduled: [(TimeInterval, DispatchWorkItem)] = []
        let controller = EdgeDockController(
            model: model, controlCenter: ControlCenterModel(), defaults: model.defaults,
            openQuota: {}, openKanban: { _ in }, openDock: {}, startsRuntime: false,
            scheduleCollapseWork: { scheduled.append(($0, $1)) }, pointerInPanel: { _ in false })
        defer {
            controller.shutdown()
            controller.panel.orderOut(nil)
            model.shutdown()
        }
        let request = try ask(model)
        try await waitUntil { controller.state.glimpsing }
        let deadline = try #require(scheduled.last)
        #expect(deadline.0 == 6)
        #expect(controller.state.glimpseTasks.contains { $0.attentionRequest == request })
        controller.hoverChanged(true)
        #expect(deadline.1.isCancelled)
        #expect(controller.state.glimpsing)
        #expect(controller.state.glimpseTasks.contains { $0.attentionRequest == request })
        controller.hoverChanged(false)
        #expect(scheduled.last?.0 == 0.4)
        let exit = try #require(scheduled.last?.1)
        controller.hoverChanged(true)
        #expect(exit.isCancelled)
        #expect(controller.state.glimpsing)
        controller.hoverChanged(false)
        scheduled.last?.1.perform()
        #expect(!controller.state.expanded)
        #expect(model.sessionAttention["current"]?.responseTarget == request)
    }

    @Test func decisionGlimpseTimesOutWithoutLosingPending() async throws {
        let rpc = AttentionAnswerRPC()
        let model = makeModel(rpc)
        var scheduled: [(TimeInterval, DispatchWorkItem)] = []
        let controller = EdgeDockController(
            model: model, controlCenter: ControlCenterModel(), defaults: model.defaults,
            openQuota: {}, openKanban: { _ in }, openDock: {}, startsRuntime: false,
            scheduleCollapseWork: { scheduled.append(($0, $1)) }, pointerInPanel: { _ in false })
        defer {
            controller.shutdown()
            controller.panel.orderOut(nil)
            model.shutdown()
        }
        let request = try ask(model, approval: true)
        try await waitUntil { controller.state.glimpsing }
        let deadline = try #require(scheduled.last)
        #expect(deadline.0 == 6)
        deadline.1.perform()
        #expect(!controller.state.expanded)
        #expect(controller.state.glimpsing)
        #expect(model.sessionAttention["current"]?.responseTarget == request)
        #expect(!rpc.requests.contains { $0.0 == "approval.respond" })
    }

    @Test func decisionGlimpseSelectsOnlyItsLiveOwner() {
        let request = AttentionRequest(sessionID: "session", profileID: "profile", requestID: "request")
        let instance = UUID()
        let otherInstance = UUID()
        func row(_ instanceID: UUID, live: Bool = true) -> EdgeNotchTask {
            EdgeNotchTask(
                id: "session", gatewayID: "peer", gatewayInstanceID: instanceID,
                title: "Session", phase: .attention, statusLabel: "Approval", detail: nil,
                updatedAt: nil, isCurrent: false, isStatusCurrent: live, session: nil,
                attentionRequest: request)
        }
        let glimpse = EdgeNotchDecisionGlimpse.request(request, gatewayID: "peer", instanceID: instance)
        #expect(glimpse.select(from: [row(otherInstance), row(instance)]) == [row(instance)])
        #expect(glimpse.select(from: [row(otherInstance), row(instance, live: false)]).isEmpty)
        #expect(glimpse.select(from: []).isEmpty)
    }

    @Test(arguments: [false, true])
    func decisionReplacementKeepsNewRequest(hovered: Bool) async throws {
        let rpc = AttentionAnswerRPC()
        let model = makeModel(rpc)
        var scheduled: [(TimeInterval, DispatchWorkItem)] = []
        let controller = EdgeDockController(
            model: model, controlCenter: ControlCenterModel(), defaults: model.defaults,
            openQuota: {}, openKanban: { _ in }, openDock: {}, startsRuntime: false,
            scheduleCollapseWork: { scheduled.append(($0, $1)) }, pointerInPanel: { _ in false })
        defer {
            controller.shutdown()
            controller.panel.orderOut(nil)
            model.shutdown()
        }
        let old = try ask(model, id: "old")
        try await waitUntil { controller.state.glimpseTasks.contains { $0.attentionRequest == old } }
        if hovered { controller.hoverChanged(true) }
        let replacement = try ask(model, id: "new")
        try await waitUntil { controller.state.glimpseTasks.contains { $0.attentionRequest == replacement } }
        #expect(controller.state.glimpsing)
        #expect(!controller.state.glimpseTasks.contains { $0.attentionRequest == old })
        if hovered { controller.hoverChanged(false) }
        scheduled.last?.1.perform()
        #expect(controller.state.glimpsing)
        #expect(model.sessionAttention["current"]?.responseTarget == replacement)
        let row = try #require(controller.state.tasks.first { $0.attentionRequest == replacement })
        controller.answer(row, choice: "Staging")
        try await waitUntil { rpc.pending != nil }
        let params = try #require(rpc.requests.first { $0.0 == "request.answer" }?.1)
        #expect(params["id"] as? String == "new")
        #expect(params["profile"] as? String == "builder")
        rpc.pending?.resume(returning: ["status": "ok"])
        rpc.pending = nil
        try await waitUntil { model.sessionAttention["current"] == nil }
    }

    @Test func queuedDecisionWaitsForCollapseCompletion() throws {
        let model = makeModel(AttentionAnswerRPC())
        var scheduled: [(TimeInterval, DispatchWorkItem)] = []
        let controller = EdgeDockController(
            model: model, controlCenter: ControlCenterModel(), defaults: model.defaults,
            openQuota: {}, openKanban: { _ in }, openDock: {}, startsRuntime: false,
            scheduleCollapseWork: { scheduled.append(($0, $1)) }, pointerInPanel: { _ in false })
        defer {
            controller.shutdown()
            controller.panel.orderOut(nil)
            model.shutdown()
        }
        func question(_ id: String) -> EdgeDeliveryQuestion {
            EdgeDeliveryQuestion(
                taskID: id, sessionID: id, profileID: "builder", question: "Choose?",
                choices: ["Yes"], file: URL(fileURLWithPath: "/synthetic/\(id).json"))
        }
        let first = question("first")
        let second = question("second")
        controller.applyDeliveryQuestions([first])
        controller.applyDeliveryQuestions([first, second])
        try #require(scheduled.last).1.perform()
        controller.applyDeliveryQuestions([second])
        #expect(!controller.state.expanded)
        let host = try #require(controller.panel.contentView?.subviews.first as? EdgeDockHostingView<EdgeNotchView>)
        host.rootView.onCollapseCompleted()
        #expect(controller.state.expanded)
        #expect(controller.state.glimpseTasks.first?.deliveryQuestion == second)
    }

    @Test func quietNoticeDuringDecisionCollapseStaysInDigest() async throws {
        let model = makeModel(AttentionAnswerRPC())
        model.isHermesConnected = true
        let interruptions = HermInterruptionCoordinator()
        var scheduled: [(TimeInterval, DispatchWorkItem)] = []
        let controller = EdgeDockController(
            model: model, controlCenter: ControlCenterModel(), defaults: model.defaults,
            interruptions: interruptions, openQuota: {}, openKanban: { _ in }, openDock: {}, startsRuntime: false,
            scheduleCollapseWork: { scheduled.append(($0, $1)) }, pointerInPanel: { _ in false })
        defer {
            controller.shutdown()
            controller.panel.orderOut(nil)
            model.shutdown()
        }
        let question = EdgeDeliveryQuestion(
            taskID: "fixture", sessionID: "current", profileID: "builder", question: "Choose?",
            choices: ["Yes"], file: URL(fileURLWithPath: "/synthetic/question.json"))
        controller.applyDeliveryQuestions([question])
        try #require(scheduled.last).1.perform()
        interruptions.start()
        let notice = HermNotice(
            kind: .information, source: .activity, profileID: nil, sourceID: "fixture", eventID: "event")
        interruptions.remoteDecisions.send(notice)
        try await waitUntil { interruptions.entries.contains { $0.id == notice.id } }
        #expect(!controller.state.expanded)
        interruptions.end()
        #expect(!controller.state.expanded)
        let host = try #require(controller.panel.contentView?.subviews.first as? EdgeDockHostingView<EdgeNotchView>)
        host.rootView.onCollapseCompleted()
        try await waitUntil { controller.state.showingDigest }
        #expect(interruptions.entries.contains { $0.id == notice.id })
        #expect(controller.state.showingDigest)
        #expect(!controller.state.glimpseIDs.contains(notice.sourceID))
    }

    @Test func deliveryDecisionSurvivesCollapse() throws {
        let model = makeModel(AttentionAnswerRPC())
        var scheduled: [(TimeInterval, DispatchWorkItem)] = []
        let controller = EdgeDockController(
            model: model, controlCenter: ControlCenterModel(), defaults: model.defaults,
            openQuota: {}, openKanban: { _ in }, openDock: {}, startsRuntime: false,
            scheduleCollapseWork: { scheduled.append(($0, $1)) }, pointerInPanel: { _ in false })
        defer {
            controller.shutdown()
            controller.panel.orderOut(nil)
            model.shutdown()
        }
        let question = EdgeDeliveryQuestion(
            taskID: "fixture", sessionID: "current", profileID: "builder", question: "Choose?",
            choices: ["Yes", "No"], file: URL(fileURLWithPath: "/synthetic/question.json"))
        controller.applyDeliveryQuestions([question])
        #expect(controller.state.glimpseTasks.first?.deliveryQuestion == question)
        let deadline = try #require(scheduled.last)
        #expect(deadline.0 == 6)
        deadline.1.perform()
        #expect(!controller.state.expanded)
        #expect(controller.state.tasks.contains { $0.deliveryQuestion == question })
    }

    @Test func stalePeerNoticeDoesNotSelectReplacement() throws {
        let model = makeModel(AttentionAnswerRPC())
        let controller = EdgeDockController(
            model: model, controlCenter: ControlCenterModel(), defaults: model.defaults,
            openQuota: {}, openKanban: { _ in }, openDock: {}, startsRuntime: false)
        defer {
            controller.shutdown()
            controller.panel.orderOut(nil)
            model.shutdown()
        }
        let old = try ask(model, id: "old")
        let notice = HermNotice(
            kind: .clarification, source: .session, profileID: old.profileID,
            sourceID: old.sessionID, eventID: old.requestID, gatewayID: "peer",
            gatewayInstanceID: model.notificationInstanceID)
        #expect(controller.decision(for: notice, owner: model) != nil)
        _ = try ask(model, id: "new")
        #expect(controller.decision(for: notice, owner: model) == nil)
        var replacedInstance = notice
        replacedInstance.gatewayInstanceID = UUID()
        #expect(controller.decision(for: replacedInstance, owner: model) == nil)
    }

    @Test func peerNoticesCarryCanonicalGenerationAndRejectStaleRequests() throws {
        for kind in ["clarify", "approval"] {
            let gateway = GatewayConnectionSettings(mode: .ssh, sshHost: "fixture")
            let model = makeModel(AttentionAnswerRPC(), gateway: gateway)
            let interruptions = HermInterruptionCoordinator()
            model.interruptionCoordinator = interruptions
            let controller = EdgeDockController(
                model: model, controlCenter: ControlCenterModel(), defaults: model.defaults,
                openQuota: {}, openKanban: { _ in }, openDock: {}, startsRuntime: false)
            defer {
                controller.shutdown()
                controller.panel.orderOut(nil)
                model.shutdown()
            }
            var notices: [HermNotice] = []
            let subscription = interruptions.remoteDecisions.sink { notices.append($0) }
            defer { subscription.cancel() }
            model.restoreOpenConversationPrompts(from: canonicalSnapshot(kind: kind, id: kind), for: "current")
            model.notifyPendingDecision(kind == "clarify" ? "clarify.request" : "approval.request", owner: "current")
            let notice = try #require(notices.last)
            #expect(notice.gatewayID == gateway.id)
            #expect(notice.executionGeneration == 7)
            #expect(controller.decision(for: notice, owner: model) != nil)
            var stale = notice
            stale.executionGeneration = 6
            #expect(controller.decision(for: stale, owner: model) == nil)
            #expect(interruptions.admit(notice, channel: .notch))
            #expect(!interruptions.admit(notice, channel: .notch))
            var replacement = notice
            replacement.executionGeneration = 8
            #expect(interruptions.admit(replacement, channel: .notch))
        }
    }

    @Test func deferredDigestWaitsForDecisionCollapse() throws {
        let model = makeModel(AttentionAnswerRPC())
        let interruptions = HermInterruptionCoordinator()
        var scheduled: [(TimeInterval, DispatchWorkItem)] = []
        let controller = EdgeDockController(
            model: model, controlCenter: ControlCenterModel(), defaults: model.defaults,
            interruptions: interruptions, openQuota: {}, openKanban: { _ in }, openDock: {}, startsRuntime: false,
            scheduleCollapseWork: { scheduled.append(($0, $1)) }, pointerInPanel: { _ in false })
        defer {
            controller.shutdown()
            controller.panel.orderOut(nil)
            model.shutdown()
        }
        interruptions.start()
        _ = interruptions.admit(
            HermNotice(kind: .information, source: .activity, profileID: nil, sourceID: "test", eventID: "event"),
            channel: .notch)
        let question = EdgeDeliveryQuestion(
            taskID: "fixture", sessionID: "current", profileID: "builder", question: "Choose?",
            choices: ["Yes"], file: URL(fileURLWithPath: "/synthetic/question.json"))
        controller.applyDeliveryQuestions([question])
        controller.hoverChanged(true)
        interruptions.end()
        controller.hoverChanged(false)
        try #require(scheduled.last).1.perform()
        #expect(interruptions.pendingDigest)
        #expect(controller.state.glimpsing)
        controller.decisionCollapseCompleted()
        #expect(!interruptions.pendingDigest)
        #expect(controller.state.showingDigest)
    }

    @Test func clarificationCardLeavesTheUnrelatedDraftAlone() async throws {
        let rpc = AttentionAnswerRPC()
        let model = makeModel(rpc)
        defer { model.shutdown() }
        model.restoreOpenConversationPrompts(
            from: canonicalSnapshot(kind: "clarify", id: "question"), for: "current")
        model.draft = "Next request"
        let url = URL(fileURLWithPath: "/example/other.pdf")
        model.pendingPDFURLs = [url]
        #expect(model.respondToClarification("Staging", fromCard: true))
        try await waitUntil { rpc.pending != nil }
        let answer = try #require(rpc.requests.first { $0.0 == "clarify.respond" })
        #expect(answer.1["answer"] as? String == "Staging")
        rpc.pending?.resume(returning: ["status": "resolved", "prompt_id": "question"])
        rpc.pending = nil
        try await waitUntil { !model.isRespondingToClarification }
        #expect(model.draft == "Next request")
        #expect(model.pendingPDFURLs == [url])
    }

    @Test func remoteCanonicalSnapshotRestoresAnAnswerableClarification() async throws {
        let rpc = AttentionAnswerRPC()
        let model = makeModel(rpc)
        model.restoreOpenConversationPrompts(
            from: canonicalSnapshot(kind: "clarify", id: "gateway-question"), for: "current")
        #expect(model.status == .needsClarification)
        #expect(model.clarificationQuestion == "Which environment?")
        #expect(model.clarificationChoices == ["Staging", "Production"])

        #expect(model.respondToClarification("Staging"))
        try await waitUntil { rpc.pending != nil }
        let answer = try #require(rpc.requests.first { $0.0 == "clarify.respond" })
        #expect(answer.1["session_id"] as? String == "current")
        #expect(answer.1["profile"] as? String == "builder")
        #expect(answer.1["prompt_id"] as? String == "gateway-question")
        #expect(answer.1["execution_generation"] as? Int == 7)
        #expect(answer.1["answer"] as? String == "Staging")
        #expect(!rpc.requests.contains { $0.0 == "request.answer" })
        rpc.pending?.resume(returning: ["status": "resolved", "prompt_id": "gateway-question"])
        rpc.pending = nil
        try await waitUntil { !model.isRespondingToClarification }
        #expect(model.clarificationQuestion == nil)
    }

    private func refusal(_ reason: String) -> NSError {
        NSError(
            domain: "Hermes", code: 1,
            userInfo: [NSLocalizedDescriptionKey: reason, "HermesReason": reason])
    }

    @Test(arguments: [false, true])
    func answerToAFinishedTurnClosesTheQuestion(fromNotch: Bool) async throws {
        let rpc = AttentionAnswerRPC()
        let model = makeModel(rpc)
        defer { model.shutdown() }
        let snapshot = canonicalSnapshot(kind: "clarify", id: "gateway-question")
        model.restoreOpenConversationPrompts(from: snapshot, for: "current")
        if fromNotch {
            let request = try #require(model.sessionAttention["current"]?.responseTarget)
            model.answerAttention(request, choice: "Staging")
        } else {
            #expect(model.respondToClarification("Staging"))
        }
        try await waitUntil { rpc.pending != nil }
        rpc.pending?.resume(throwing: refusal("stale_generation"))
        rpc.pending = nil
        try await waitUntil { model.clarificationQuestion == nil }
        #expect(model.status == .idle)
        #expect(model.clarificationResponseError?.contains("stale_generation") == false)
        #expect(!model.messages.contains { $0.role == .user })
        model.restoreOpenConversationPrompts(from: snapshot, for: "current")
        model.restorePendingClarification(for: ["current"])
        #expect(model.clarificationQuestion == nil)
    }

    @Test func retriedAnswersDoNotStackInTheTranscript() async throws {
        let rpc = AttentionAnswerRPC()
        let model = makeModel(rpc)
        defer { model.shutdown() }
        model.restoreOpenConversationPrompts(
            from: canonicalSnapshot(kind: "clarify", id: "gateway-question"), for: "current")
        for _ in 0..<2 {
            #expect(model.respondToClarification("A custom answer"))
            try await waitUntil { rpc.pending != nil }
            rpc.pending?.resume(throwing: URLError(.networkConnectionLost))
            rpc.pending = nil
            try await waitUntil { !model.isRespondingToClarification }
            #expect(model.clarificationQuestion == "Which environment?")
            #expect(model.draft == "A custom answer")
            #expect(!model.messages.contains { $0.role == .user })
        }
    }

    @Test func settledAnswerStaysClosedWhenItsAcknowledgmentIsLost() async throws {
        let rpc = AttentionAnswerRPC()
        let model = makeModel(rpc)
        defer { model.shutdown() }
        model.restoreOpenConversationPrompts(
            from: canonicalSnapshot(kind: "clarify", id: "gateway-question"), for: "current")
        #expect(model.respondToClarification("Staging"))
        try await waitUntil { rpc.pending != nil }
        model.receiveGatewayEvent(
            "clarify.settled",
            params: [
                "session_id": "current", "profile": "builder",
                "payload": ["prompt_id": "gateway-question", "execution_generation": 7],
            ])
        rpc.pending?.resume(throwing: URLError(.networkConnectionLost))
        rpc.pending = nil
        try await waitUntil { !model.isRespondingToClarification }
        #expect(model.clarificationQuestion == nil)
        #expect(model.messages.filter { $0.role == .user }.map(\.text) == ["Staging"])
    }

    @Test func answerAcknowledgedAfterAResumeClearsTheRestoredQuestion() async throws {
        let rpc = AttentionAnswerRPC()
        let model = makeModel(rpc)
        defer { model.shutdown() }
        model.restoreOpenConversationPrompts(
            from: canonicalSnapshot(kind: "clarify", id: "gateway-question"), for: "current")
        #expect(model.respondToClarification("Staging"))
        try await waitUntil { rpc.pending != nil }
        model.sessionResumeGeneration += 1
        model.restorePendingClarification(for: ["current"])
        #expect(model.clarificationQuestion != nil)
        rpc.pending?.resume(returning: ["status": "resolved", "prompt_id": "gateway-question"])
        rpc.pending = nil
        try await waitUntil { model.clarificationQuestion == nil }
        #expect(model.status == .working)
    }

    @Test(arguments: [(7, true, true), (7, false, false), (8, true, false)])
    func reconnectSnapshotDropsAQuestionFromAFinishedTurn(
        generation: Int, running: Bool, staysOpen: Bool
    ) {
        let model = makeModel(AttentionAnswerRPC())
        defer { model.shutdown() }
        model.restoreOpenConversationPrompts(
            from: canonicalSnapshot(kind: "clarify", id: "gateway-question"), for: "current")
        model.restoreOpenConversationPrompts(
            from: [
                "session_id": "current", "execution_generation": generation, "running": running,
                "prompts": [[String: Any]](), "open_requests": [[String: Any]](),
            ], for: "current")
        model.restorePendingClarification(for: ["current"])
        #expect((model.clarificationQuestion != nil) == staysOpen)
    }

    @Test(arguments: [
        "delta", "delta-boundary", "interim", "complete", "continuation", "request-only", "request-before-activity",
    ])
    func clarificationStaysAboveItsAnswerWhenTheSameTurnRepeatsIt(echo: String) async throws {
        let rpc = AttentionAnswerRPC()
        let model = makeModel(rpc)
        defer { model.shutdown() }
        let question = "Which environment?"
        let answer = "Staging"
        let final = echo == "continuation" ? question + " I checked staging." : "I checked staging."
        func send(_ type: String, _ payload: [String: Any] = [:]) {
            model.receiveGatewayEvent(
                type, params: ["session_id": "current", "profile": "builder", "payload": payload])
        }

        let requestFirst = echo == "request-before-activity"
        let questionFromStream = echo != "request-only" && !requestFirst
        if !requestFirst { send("message.start") }
        let originalLiveID = model.streamingMessageID
        if questionFromStream {
            send("message.delta", ["text": question])
            if echo != "delta" {
                send("message.interim", ["text": question, "already_streamed": true])
            }
        }
        if !requestFirst { send("tool.start", ["id": "clarify-tool", "name": "clarify"]) }
        let request = ["request_id": "environment", "question": question]
        send("clarify.request", request)
        if requestFirst { send("tool.start", ["id": "clarify-tool", "name": "clarify"]) }
        let questionRows = model.messages.filter(\.hasBodyText)
        #expect(questionRows.map(\.text) == [question])
        let questionID = try #require(questionRows.first?.id)
        if questionFromStream { #expect(questionID == originalLiveID) }
        #expect(model.respondToClarification(answer))
        send("clarify.request", request)
        #expect(model.messages.filter(\.hasBodyText).map(\.text) == [question, answer])

        try await waitUntil { rpc.pending != nil }
        rpc.pending?.resume(returning: ["status": "ok"])
        rpc.pending = nil
        try await waitUntil { !model.isRespondingToClarification }
        send("tool.result", ["id": "clarify-tool", "result": answer])
        send("message.start")
        send("tool.start", ["id": "check", "name": "terminal"])
        if echo == "delta" || echo == "delta-boundary" {
            send("message.delta", ["text": "Which "])
            model.flushStreamingMessage()
            #expect(model.streamingText.text.isEmpty)
            send("message.delta", ["text": "environment?"])
            model.flushStreamingMessage()
            #expect(model.streamingText.text.isEmpty)
            if echo == "delta-boundary" {
                send("message.delta", ["text": NSNull()])
                send("message.delta", ["text": final])
                model.flushStreamingMessage()
                #expect(model.streamingText.text == final)
            } else {
                send("tool.start", ["id": "verify", "name": "terminal"])
            }
        } else if echo == "interim" || !questionFromStream {
            send("message.interim", ["text": question, "already_streamed": false])
        } else if echo == "continuation" {
            send("message.delta", ["text": question])
            model.flushStreamingMessage()
            #expect(model.streamingText.text.isEmpty)
            send("message.delta", ["text": " I checked staging."])
            model.flushStreamingMessage()
            #expect(model.streamingText.text == final)
        }
        #expect(model.messages.filter(\.hasBodyText).map(\.text) == [question, answer])
        send("message.complete", ["text": echo == "complete" ? question : final])
        let visible = model.messages.filter(\.hasBodyText)
        #expect(visible.map(\.text) == (echo == "complete" ? [question, answer] : [question, answer, final]))
        #expect(visible.map(\.timestamp) == visible.map(\.timestamp).sorted())
        #expect(visible.first?.id == questionID)
        #expect(model.messages.flatMap(\.activity).first { $0.id == "clarify-tool" }?.result == answer)
        #expect(model.messages.flatMap(\.activity).contains { $0.id == "check" })

        send("message.start")
        send("message.complete", ["text": question])
        #expect(model.messages.last?.text == question)
        #expect(model.messages.last?.id != questionID)
    }

    /// The relay sends live questions without a sequence number, so the next event triggers a replay of
    /// the same questions under their original IDs.
    @Test func replayDoesNotRepeatAnsweredRelayQuestions() async throws {
        let model = makeModel(
            AttentionAnswerRPC(), gateway: GatewayConnectionSettings(mode: .ssh, sshHost: "fixture"))
        defer { model.shutdown() }
        func send(_ type: String, _ payload: [String: Any] = [:]) {
            model.receiveGatewayEvent(
                type, params: ["session_id": "current", "profile": "builder", "payload": payload])
        }
        let questions = [("one", "Which environment?", "Staging"), ("two", "Which region?", "West")]
        send("message.start")
        send("tool.start", ["id": "clarify-tool", "name": "clarify"])
        for (id, question, answer) in questions {
            let event = try #require(
                HermesGateway.event(forServerRequest: [
                    "id": "relay-prompt-" + id, "method": "clarify",
                    "params": ["session_id": "current", "questions": [["qid": id, "question": question]]],
                ]))
            model.receiveGatewayEvent(event.type, params: event.params)
            #expect(model.respondToClarification(answer))
            try await waitUntil { !model.isRespondingToClarification }
        }
        send("tool.result", ["id": "clarify-tool", "result": "West"])
        for (id, question, _) in questions {
            send("clarify.request", ["prompt_id": id, "execution_generation": 7, "question": question])
            send("clarify.settled", ["prompt_id": id, "execution_generation": 7])
        }
        #expect(model.messages.filter(\.hasBodyText).map(\.text) == questions.flatMap { [$0.1, $0.2] })
        #expect(model.clarificationQuestion == nil)
        #expect(model.status == .working)
    }

    @Test func remoteCanonicalLiveApprovalUsesExactPromptAndGeneration() async throws {
        let rpc = AttentionAnswerRPC()
        let model = makeModel(rpc)
        let snapshot = canonicalSnapshot(kind: "approval", id: "gateway-approval")
        let prompt = try #require((snapshot["prompts"] as? [[String: Any]])?.first)
        model.receiveGatewayEvent("approval.request", params: ["session_id": "other", "payload": prompt])
        #expect(model.currentConversationApproval == nil)
        model.receiveGatewayEvent("approval.request", params: ["session_id": "current", "payload": prompt])
        #expect(model.status == .needsApproval)
        #expect(model.currentConversationApproval?.approval.requestID == "gateway-approval")
        #expect(model.currentConversationApproval?.approval.choices == ["once", "deny"])

        model.respondToApproval("once")
        try await waitUntil { rpc.pending != nil }
        let answer = try #require(rpc.requests.first { $0.0 == "approval.respond" })
        #expect(answer.1["session_id"] as? String == "current")
        #expect(answer.1["profile"] as? String == "builder")
        #expect(answer.1["prompt_id"] as? String == "gateway-approval")
        #expect(answer.1["execution_generation"] as? Int == 7)
        #expect(answer.1["choice"] as? String == "once")
        #expect(answer.1["request_id"] == nil)
        rpc.pending?.resume(returning: ["status": "resolved", "prompt_id": "gateway-approval"])
        rpc.pending = nil
        try await waitUntil { model.currentConversationApproval?.resolved == true }
    }

    @Test(arguments: ["pending", "expired", "wrong-profile", "conflicting-profile"])
    func sshRelayApprovalRechecksItsOwningProfileAndPrompt(_ scenario: String) async throws {
        let rpc = AttentionAnswerRPC()
        let model = makeModel(rpc, gateway: GatewayConnectionSettings(mode: .ssh, sshHost: "fixture"))
        defer { model.shutdown() }
        let id = "gateway-approval"
        var snapshot = canonicalSnapshot(kind: "approval", id: scenario == "expired" ? "replacement" : id)
        snapshot["profile"] = scenario == "wrong-profile" ? "other" : "builder"
        if scenario == "conflicting-profile" { snapshot["info"] = ["profile": "other"] }
        rpc.resumeResult = snapshot
        let event = try #require(
            HermesGateway.event(forServerRequest: [
                "id": "relay-prompt-" + id, "method": "approval",
                "params": ["session_id": "current", "request_id": id, "command": "echo fixture"],
            ]))
        model.receiveGatewayEvent(event.type, params: event.params)
        let request = try #require(model.currentConversationApproval?.target)
        #expect(request.executionGeneration == nil)
        let answer = try #require(model.submitAttention(request, choice: "deny", freeText: false, inlineApproval: true))
        if scenario == "pending" {
            try await waitUntil { rpc.pending != nil }
            let send = try #require(rpc.requests.first { $0.0 == "approval.respond" })
            #expect(send.1["profile"] as? String == "builder")
            #expect(send.1["session_id"] as? String == "current")
            #expect(send.1["prompt_id"] as? String == id)
            #expect(send.1["request_id"] == nil)
            #expect(send.1["choice"] as? String == "deny")
            #expect(send.1["execution_generation"] as? Int == 7)
            rpc.pending?.resume(returning: ["status": "resolved", "prompt_id": id])
            rpc.pending = nil
        }
        #expect(await answer.value == (scenario == "pending"))
        let resume = try #require(rpc.requests.first { $0.0 == "session.resume" })
        #expect(resume.1["profile"] as? String == "builder")
        if scenario != "pending" { #expect(!rpc.requests.contains { $0.0 == "approval.respond" }) }
        #expect(model.currentConversationApproval?.resolved == (scenario == "pending" || scenario == "expired"))
    }

    @Test func remoteCanonicalReconnectRestoresPendingQuestionAndSettlementClosesOnlyItsGeneration() async throws {
        let rpc = AttentionAnswerRPC()
        let model = makeModel(rpc)
        rpc.replayResult = ["snapshot_required": true, "replay_epoch": "remote-epoch", "events": []]
        rpc.resumeResult = canonicalSnapshot(kind: "clarify", id: "gateway-question")
        model.replayGatewayEvents(for: "current", after: 12)
        try await waitUntil { model.gatewayReplayInFlight.isEmpty }
        #expect(model.clarificationRequestID == "gateway-question")
        let offersRefresh = model.shouldOfferConversationRefresh
        #expect(offersRefresh)
        let resume = try #require(rpc.requests.first { $0.0 == "session.resume" })
        #expect(resume.1["profile"] as? String == "builder")
        #expect(resume.1["omit_messages"] as? Bool == true)

        func settle(generation: Int) {
            model.receiveGatewayEvent(
                "clarify.settled",
                params: [
                    "session_id": "current",
                    "payload": ["prompt_id": "gateway-question", "execution_generation": generation],
                ])
        }
        settle(generation: 6)
        #expect(model.clarificationRequestID == "gateway-question")
        settle(generation: 7)
        #expect(model.clarificationQuestion == nil)
        #expect(model.clarificationResponseError == nil)
        #expect(model.pendingClarificationsBySessionID["current"] == nil)
    }

    @Test func aRemoteGapReplaysWithThatConversationsEpoch() async throws {
        let rpc = AttentionAnswerRPC()
        let model = makeModel(rpc)
        rpc.replayResult = ["replay_epoch": "selected-epoch", "events": []]
        #expect(
            model.acceptGatewayEvent(
                type: "session.info", params: ["session_id": "current", "seq": 12, "replay_epoch": "selected-epoch"]))
        #expect(
            model.acceptGatewayEvent(
                type: "session.info", params: ["session_id": "other", "seq": 14, "replay_epoch": "other-epoch"]))
        model.replayGatewayEvents(for: "current", after: 12)
        try await waitUntil { model.gatewayReplayInFlight.isEmpty }
        let replay = try #require(rpc.requests.first { $0.0 == "session.events.since" })
        #expect(replay.1["replay_epoch"] as? String == "selected-epoch")
        #expect(replay.1["last_seen"] as? Int == 12)
        #expect(model.gatewayReplayHistory.highest(for: "other") == 14)
        let offersRefresh = model.shouldOfferConversationRefresh
        #expect(!offersRefresh)
    }

    private func canonicalSnapshot(kind: String, id: String) -> [String: Any] {
        let prompt: [String: Any] =
            kind == "approval"
            ? ["command": "git push", "choices": ["once", "deny"]]
            : ["question": "Which environment?", "choices": ["Staging", "Production"]]
        return [
            "session_id": "current", "execution_generation": 7,
            "prompts": [
                prompt.merging([
                    "kind": kind, "prompt_id": id, "execution_generation": 7,
                ]) { _, value in value }
            ],
            "open_requests": [],
        ]
    }

    @Test func nativeAttentionKeepsOriginProfileForSameSessionID() {
        let rpc = AttentionAnswerRPC()
        rpc.nativeVerified = true
        let model = makeModel(rpc)
        #expect(model.promptSessionIDs.contains("current"))
        #expect(model.attentionProfile(sessionID: "current", params: ["profile": "second"]) == "second")
        #expect(model.sessionProfileID == "builder")
    }

    @Test(arguments: [false, true])
    func nativeForegroundReplayGapReconcilesWithoutOpening(hasLocalPrompt: Bool) async throws {
        let rpc = AttentionAnswerRPC()
        rpc.nativeVerified = true
        rpc.replayResult = ["snapshot_required": true, "events": [], "epoch": "epoch"]
        rpc.resumeResult = [
            "session_id": "current", "stored_session_id": "current", "running": false,
            "last_sequence": 15, "replay_epoch": "epoch", "open_requests": [],
        ]
        rpc.transcriptRows = [
            ["role": "user", "id": 1, "timestamp": 100, "content": "Question"],
            ["role": "assistant", "id": 3, "timestamp": 130, "content": "Completed while disconnected"],
        ]
        let model = makeModel(rpc)
        defer { model.shutdown() }
        model.sessionStorageID = "current"
        model.messages = [ChatMessage(role: .user, text: "Question")]
        let prompt = ChatMessage(role: .user, text: "Follow-up", timestamp: Date(timeIntervalSince1970: 120))
        if hasLocalPrompt {
            model.appendChatMessage(prompt)
            model.pendingSessionSends = [
                .init(
                    id: UUID(), owner: model.composerDraftKey,
                    snapshot: .init(
                        text: prompt.text, images: [], pdfURLs: [], contexts: [], replyQuote: nil,
                        attachmentError: nil, pdfError: nil),
                    message: prompt, baselineRowID: 1, phase: .uncertain)
            ]
        }
        model.draft = "Keep this draft"
        model.replayGatewayEvents(for: "current", after: 12)
        try await waitUntil { model.gatewayReplayInFlight.isEmpty }
        let expected =
            hasLocalPrompt
            ? ["Question", "Follow-up", "Completed while disconnected"] : ["Question", "Completed while disconnected"]
        #expect(model.messages.map(\.text) == expected)
        if hasLocalPrompt { #expect(model.messages.dropFirst().first?.id == prompt.id) }
        #expect(model.sessionID == "current")
        #expect(model.sessionProfileID == "builder")
        #expect(model.draft == "Keep this draft")
        let offersRefresh = model.shouldOfferConversationRefresh
        #expect(!offersRefresh)
        #expect(!rpc.requests.contains { ["prompt.submit", "session.interrupt"].contains($0.0) })
    }

    @Test func nativeReplayUsesCanonicalSequenceParameter() async throws {
        let rpc = AttentionAnswerRPC()
        rpc.nativeVerified = true
        let model = makeModel(rpc)
        model.replayGatewayEvents(for: "current", after: 12)
        try await waitUntil { model.gatewayReplayInFlight.isEmpty }
        let call = try #require(rpc.requests.first { $0.0 == "session.events.since" })
        #expect(call.1["last_sequence"] as? Int == 12)
        #expect(call.1["last_seen"] == nil)
    }

    @Test func concurrentTerminalTrafficDoesNotTriggerReplayForDeliveredSequences() async throws {
        let workspaceRPC = AttentionAnswerRPC()
        let workspace = makeModel(workspaceRPC)
        let gateway = HermesGateway()
        gateway.onEvent = { workspace.receiveGatewayEvent($0, params: $1) }
        let chats = (0..<3).map { index in
            let rpc = AttentionAnswerRPC()
            rpc.nativeVerified = true
            let chat = DockModel(initialSessionID: "pane-\(index)", loadArchives: false, rpcClient: rpc)
            chat.sessionProfileID = "fixture-profile"
            let subscription = chat.subscribeSessionEvents(from: workspace.eventRouter, requestedSessionID: nil)
            return (chat, rpc, subscription)
        }
        var terminalEventsInWorkspace = 0
        let observer = workspace.eventRouter.subscribe { type, _ in
            if type == "agent.terminal.output" { terminalEventsInWorkspace += 1 }
        }
        defer {
            gateway.onEvent = nil
            workspace.eventRouter.unsubscribe(observer)
            for (chat, _, subscription) in chats {
                workspace.eventRouter.unsubscribe(subscription)
                chat.shutdown()
            }
            workspace.shutdown()
        }
        func deliver(_ type: String, seq: Int, pane: Int, payload: [String: String] = [:]) throws {
            let data = try JSONSerialization.data(withJSONObject: [
                "method": "event",
                "params": [
                    "type": type, "seq": seq, "session_id": "pane-\(pane)", "profile": "fixture-profile",
                    "payload": payload,
                ],
            ])
            let frame = try #require(HermesGatewayResponse.decode(.string(String(decoding: data, as: UTF8.self))))
            gateway.handle(frame)
        }

        for pane in chats.indices { try deliver("message.start", seq: 1, pane: pane) }
        for batch in 0..<40 {
            for pane in chats.indices {
                try deliver("agent.terminal.output", seq: 2 + batch * 2, pane: pane, payload: ["chunk": "test output"])
                try deliver("message.delta", seq: 3 + batch * 2, pane: pane, payload: ["delta": "\(pane) "])
            }
        }
        #expect(terminalEventsInWorkspace == 0)
        #expect(workspace.gatewayReplayInFlight.isEmpty)
        for (pane, (chat, _, _)) in chats.enumerated() {
            #expect(chat.streamingMessageBuffer == String(repeating: "\(pane) ", count: 40))
            #expect(chat.gatewayReplayHistory.highest(for: "pane-\(pane)") == 81)
            #expect(chat.gatewayReplayInFlight.isEmpty)
            #expect(chat.recentEvents.allSatisfy { $0.type != "agent.terminal.output" })
        }

        // A genuinely missing frame still enters the established recovery path for its owner.
        try deliver("message.delta", seq: 83, pane: 1, payload: ["delta": "gap"])
        try await waitUntil { workspace.gatewayReplayInFlight.isEmpty && chats[1].0.gatewayReplayInFlight.isEmpty }
        #expect(chats[1].1.requests.contains { $0.0 == "session.events.since" && $0.1["last_sequence"] as? Int == 81 })
        #expect(chats[0].1.requests.allSatisfy { $0.0 != "session.events.since" })
        #expect(chats[2].1.requests.allSatisfy { $0.0 != "session.events.since" })
    }

    @Test func nativeReplayGapRestoresThePromptForAnActiveTurn() async throws {
        let rpc = AttentionAnswerRPC()
        rpc.nativeVerified = true
        rpc.replayResult = ["snapshot_required": true, "events": [], "epoch": "epoch"]
        rpc.resumeResult = [
            "session_id": "current", "stored_session_id": "current", "running": true,
            "last_sequence": 15, "replay_epoch": "epoch",
            "open_requests": [
                [
                    "id": "question-1", "method": "clarify",
                    "params": ["session_id": "current", "profile": "builder", "question": "Which color?"],
                ]
            ],
        ]
        let model = makeModel(rpc)
        model.sessionStorageID = "current"
        let existing = ChatMessage(role: .user, text: "Keep this in place")
        model.messages = [existing]
        model.replayGatewayEvents(for: "current", after: 0)
        try await waitUntil { model.gatewayReplayInFlight.isEmpty }
        #expect(model.clarificationRequestID == "question-1")
        #expect(model.messages.first?.id == existing.id)
        #expect(model.messages.map(\.text) == ["Keep this in place", "Which color?"])
    }

    private func makeModel(_ rpc: AttentionAnswerRPC, gateway: GatewayConnectionSettings? = nil) -> DockModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = DockModel(
            sessionAgentStateFileURL: root.appendingPathComponent("agents.json"),
            defaults: UserDefaults(suiteName: UUID().uuidString)!,
            initialSessionID: "current", botActivityFileURL: root.appendingPathComponent("bots.json"),
            rpcClient: rpc, secondaryGatewaySettings: gateway)
        model.sessionProfileID = "builder"
        return model
    }

    private func ask(
        _ model: DockModel, session: String = "current", id: String = "question",
        approval: Bool = false,
        profile: String = "builder"
    ) throws -> AttentionRequest {
        model.receiveGatewayEvent(
            approval ? "approval.request" : "clarify.request",
            params: [
                "session_id": session,
                "payload": [
                    "profile": profile, "request_id": id, "question": "Which environment?",
                    "choices": ["Staging", "Production"], "command": "git push",
                ],
            ])
        return try #require(model.sessionAttention[session]?.responseTarget)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<2000 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(1))
        }
        Issue.record("Timed out waiting for the answer")
    }

    @Test(arguments: [false, true])
    func notchAnswerReachesThePaneThatShowsTheRequest(approval: Bool) async throws {
        let rpc = AttentionAnswerRPC()
        let runtime = makeModel(rpc)
        let pane = makeModel(rpc)
        defer {
            runtime.shutdown()
            pane.shutdown()
        }
        runtime.sessionID = "elsewhere"
        let request = try ask(runtime, approval: approval)
        _ = try ask(pane, approval: approval)
        let choice = approval ? ApprovalChoice.once : "Staging"
        runtime.answerAttention(request, choice: choice)
        try await waitUntil { rpc.pending != nil }
        #expect(runtime.attentionAnswers[request] == .sending(choice))
        rpc.pending?.resume(returning: approval ? ["resolved": 1] : ["status": "ok"])
        rpc.pending = nil
        try await waitUntil { runtime.sessionAttention["current"] == nil && pane.sessionAttention["current"] == nil }
        #expect(rpc.requests.filter { ["approval.respond", "request.answer"].contains($0.0) }.count == 1)
        if !approval {
            #expect(pane.clarificationQuestion == nil)
            #expect(pane.messages.contains { $0.role == .user && $0.text == "Staging" })
        }
    }

    @Test func reconnectRestoresAnOpenQuestionMissingFromEventHistory() async throws {
        let rpc = AttentionAnswerRPC()
        let model = makeModel(rpc)
        rpc.openRequests = [
            ["id": "srq-replay", "method": "clarify", "params": ["session_id": "current", "question": "Which task?"]]
        ]
        for _ in 0..<2 {
            model.replayGatewayEvents(for: "current", after: 1)
            try await waitUntil { model.gatewayReplayInFlight.isEmpty }
        }
        #expect(model.status == .needsClarification)
        #expect(model.clarificationRequestID == "srq-replay")
        #expect(model.messages.map(\.text) == ["Which task?"])
    }

    @Test func currentQuickAnswerPreservesWorkspaceAndBlocksOtherAnswerSurfaces() async throws {
        let rpc = AttentionAnswerRPC()
        let model = makeModel(rpc)
        defer { model.shutdown() }
        model.receiveGatewayEvent("message.start", params: ["session_id": "current"])
        let request = try ask(model)
        model.draft = "Workspace draft"
        let image = ImageAttachment(
            image: NSImage(size: NSSize(width: 2, height: 2)),
            fileURL: URL(fileURLWithPath: "/tmp/workspace-image.png"))
        model.pendingImages = [image]
        let pdf = FileManager.default.temporaryDirectory.appendingPathComponent(
            UUID().uuidString + ".pdf")
        try Data("%PDF-1.4".utf8).write(to: pdf)
        defer { try? FileManager.default.removeItem(at: pdf) }
        model.stagePDFFile(at: pdf)
        model.answerAttention(request, choice: "Staging")
        model.answerAttention(request, choice: "Production")
        model.respondToClarification("Production")
        try await waitUntil { rpc.pending != nil }
        #expect(rpc.requests.filter { $0.0 == "request.answer" }.count == 1)
        #expect(model.attentionAnswers[request] == .sending("Staging"))
        let params = try #require(rpc.requests.first { $0.0 == "request.answer" }?.1)
        #expect(params["profile"] as? String == "builder")
        #expect(params["id"] as? String == "question")
        #expect((params["result"] as? [String: Any])?["answers"] as? [String: String] == ["q0": "Staging"])
        rpc.pending?.resume(returning: ["status": "ok"])
        rpc.pending = nil
        try await waitUntil { model.sessionAttention["current"] == nil }
        #expect(model.draft == "Workspace draft")
        #expect(model.pendingImages.map(\.id) == [image.id])
        #expect(model.pendingPDFURLs == [pdf])
        #expect(model.clarificationQuestion == nil)
        #expect(model.status == .working)
        model.receiveGatewayEvent(
            "message.delta", params: ["session_id": "current", "payload": ["text": "Which environment?"]])
        model.receiveGatewayEvent(
            "message.complete", params: ["session_id": "current", "payload": ["text": "Setup complete."]])
        #expect(
            model.messages.filter(\.hasBodyText).map(\.text) == [
                "Which environment?", "Staging", "Setup complete.",
            ])
    }

    @Test func lateApprovalAcknowledgmentCannotClearReplacementOrAnotherProfile() async throws {
        let rpc = AttentionAnswerRPC()
        let model = makeModel(rpc)
        let old = try ask(model, session: "background", id: "old", approval: true)
        model.answerAttention(old, choice: ApprovalChoice.once)
        try await waitUntil { rpc.pending != nil }
        let replacement = try ask(
            model, session: "background", id: "new", approval: true, profile: "research")
        rpc.pending?.resume(returning: ["resolved": 1])
        rpc.pending = nil
        await Task.yield()
        #expect(model.sessionAttention["background"]?.responseTarget == replacement)
        #expect(model.attentionAnswers[old] == nil)
        model.answerAttention(old, choice: ApprovalChoice.deny)
        await Task.yield()
        #expect(rpc.requests.filter { $0.0 == "approval.respond" }.count == 1)
        let params = try #require(rpc.requests.first { $0.0 == "approval.respond" }?.1)
        #expect(params["session_id"] as? String == "background")
        #expect(params["request_id"] as? String == "old")
        #expect(params["profile"] as? String == "builder")
    }

    @Test func knownRefusalKeepsRequestAndAllowsExplicitRetry() async throws {
        let rpc = AttentionAnswerRPC()
        let model = makeModel(rpc)
        let request = try ask(model, session: "background", approval: true)
        model.answerAttention(request, choice: ApprovalChoice.once)
        try await waitUntil { rpc.pending != nil }
        rpc.pending?.resume(
            throwing: NSError(
                domain: "Hermes", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Approval rejected"]))
        rpc.pending = nil
        try await waitUntil {
            model.attentionAnswers[request] == .failed(ApprovalChoice.once, "Approval rejected")
        }
        #expect(model.sessionAttention["background"] != nil)
        model.answerAttention(request, choice: ApprovalChoice.once)
        try await waitUntil { rpc.pending != nil }
        rpc.pending?.resume(returning: ["resolved": 1])
        rpc.pending = nil
        try await waitUntil { model.sessionAttention["background"] == nil }
        #expect(rpc.requests.filter { $0.0 == "approval.respond" }.count == 2)
    }

    @Test func ambiguousResponsePreservesRequestAndDoesNotResubmit() async throws {
        let rpc = AttentionAnswerRPC()
        let model = makeModel(rpc)
        let request = try ask(model, session: "background")
        model.answerAttention(request, choice: "Staging")
        try await waitUntil { rpc.pending != nil }
        rpc.pending?.resume(returning: [:])
        rpc.pending = nil
        try await waitUntil {
            if case .uncertain = model.attentionAnswers[request] { return true }
            return false
        }
        model.answerAttention(request, choice: "Staging")
        await Task.yield()
        #expect(model.sessionAttention["background"] != nil)
        #expect(rpc.requests.filter { $0.0 == "request.answer" }.count == 1)
    }

    @Test func expiredAnswerClearsOnlyItsQuestionAndPreservesWorkspaceDraft() async throws {
        let rpc = AttentionAnswerRPC()
        let model = makeModel(rpc)
        let request = try ask(model)
        _ = try ask(model, session: "background", id: "other")
        model.draft = "Keep this"
        model.answerAttention(request, choice: "Staging")
        try await waitUntil { rpc.pending != nil }
        rpc.pending?.resume(returning: ["status": "expired"])
        rpc.pending = nil
        try await waitUntil { model.sessionAttention["current"] == nil }
        #expect(model.sessionAttention["background"]?.requestID == "other")
        #expect(model.clarificationQuestion == nil)
        #expect(model.clarificationResponseError?.contains("expired") == true)
        #expect(model.draft == "Keep this")
        #expect(model.status == .idle)
    }

    @Test func lateExpirationCannotDismissNewApproval() throws {
        let model = makeModel(AttentionAnswerRPC())
        _ = try ask(model, id: "old", approval: true)
        let replacement = try ask(model, id: "new", approval: true)
        model.receiveGatewayEvent(
            "approval.expire",
            params: [
                "session_id": "current", "payload": ["request_id": "old"],
            ])
        #expect(model.sessionAttention["current"]?.responseTarget == replacement)
    }

    @Test func uncertainApprovalRequiresFreshPendingReadBeforeRetry() async throws {
        let rpc = AttentionAnswerRPC()
        let model = makeModel(rpc)
        let request = try ask(model, session: "background", approval: true)
        model.answerAttention(request, choice: ApprovalChoice.once)
        try await waitUntil { rpc.pending != nil }
        rpc.pending?.resume(throwing: HermesGateway.GatewayError.disconnected)
        rpc.pending = nil
        try await waitUntil {
            if case .uncertain = model.attentionAnswers[request] { return true }
            return false
        }
        rpc.pendingApprovals = [["request_id": request.requestID]]
        model.recheckAttention(request)
        try await waitUntil { model.attentionAnswers[request] == nil }
        let check = try #require(rpc.requests.first { $0.0 == "approval.pending" }?.1)
        #expect(check["session_id"] as? String == "background")
        #expect(check["profile"] as? String == "builder")
        model.answerAttention(request, choice: ApprovalChoice.deny)
        try await waitUntil { rpc.pending != nil }
        rpc.pending?.resume(returning: ["resolved": 1])
        rpc.pending = nil
        try await waitUntil { model.sessionAttention["background"] == nil }
    }

    @Test func serverCancellationMatchesApprovalWithoutClearingItsReplacement() throws {
        let model = makeModel(AttentionAnswerRPC())
        func deliver(_ serverID: String, _ approvalID: String) throws {
            let event = try #require(
                HermesGateway.event(forServerRequest: [
                    "id": serverID, "method": "approval",
                    "params": ["session_id": "current", "request_id": approvalID, "command": "git push"],
                ]))
            model.receiveGatewayEvent(event.type, params: event.params)
        }
        try deliver("srq-old", "tool-old")
        try deliver("srq-new", "tool-new")
        model.receiveGatewayEvent(
            "approval.expire", params: ["session_id": "current", "payload": ["request_id": "srq-old"]])
        #expect(model.sessionAttention["current"]?.requestID == "tool-new")
        model.receiveGatewayEvent(
            "approval.expire", params: ["session_id": "current", "payload": ["request_id": "srq-new"]])
        #expect(model.sessionAttention["current"] == nil)
    }

    @Test func uncertainClarificationRequiresValidOpenRequestsBeforeRetry() async throws {
        let rpc = AttentionAnswerRPC()
        let model = makeModel(rpc)
        let request = try ask(model, session: "background")
        model.answerAttention(request, choice: "Staging")
        try await waitUntil { rpc.pending != nil }
        rpc.pending?.resume(throwing: HermesGateway.GatewayError.disconnected)
        rpc.pending = nil
        try await waitUntil {
            if case .uncertain = model.attentionAnswers[request] { return true }
            return false
        }
        model.recheckAttention(request)
        try await waitUntil {
            rpc.requests.contains { $0.0 == "session.events.since" }
                && model.attentionAnswers[request]?.blocksSubmission == true
        }
        await Task.yield()
        #expect(model.sessionAttention["background"] != nil)
        rpc.openRequests = [
            ["id": "question", "method": "clarify", "params": ["session_id": "background"]]
        ]
        // Wait for the malformed first read to restore uncertain state.
        try await waitUntil {
            if case .uncertain = model.attentionAnswers[request] { return true }
            return false
        }
        model.recheckAttention(request)
        try await waitUntil { model.attentionAnswers[request] == nil }
        #expect(model.sessionAttention["background"] != nil)
        model.answerAttention(request, choice: "Production")
        try await waitUntil { rpc.pending != nil }
        rpc.pending?.resume(throwing: HermesGateway.GatewayError.disconnected)
        rpc.pending = nil
        try await waitUntil {
            if case .uncertain = model.attentionAnswers[request] { return true }
            return false
        }
        rpc.openRequests = []
        model.recheckAttention(request)
        try await waitUntil { model.sessionAttention["background"] == nil }
        #expect(rpc.requests.filter { $0.0 == "request.answer" }.count == 2)
    }
}
