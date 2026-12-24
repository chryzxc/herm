import Foundation
import Testing

@testable import Herm

@MainActor
private final class InterruptTestRPCClient: HermesRPCClientProtocol {
    enum TestError: Error { case rejected }

    enum Result {
        case success([String: Any])
        case failure(TestError)
    }

    let result: Result
    var onEvent: ((String, [String: Any]) -> Void)?
    private(set) var interruptCallCount = 0
    private(set) var requests: [(method: String, params: [String: Any])] = []

    init(result: Result) { self.result = result }
    func connect() async throws {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        requests.append((method, params))
        interruptCallCount += method == "session.interrupt" ? 1 : 0
        switch result {
        case .success(let response): return response
        case .failure(let error): throw error
        }
    }
    func close() {}
}

@MainActor
private final class SessionProjectionTestRPCClient: HermesRPCClientProtocol {
    enum TestError: Error { case rejected }
    enum Result {
        case success([String: Any])
        case failure(TestError)
    }

    var results: [String: [Result]]
    var onEvent: ((String, [String: Any]) -> Void)?
    private(set) var requestedMethods: [String] = []

    init(results: [String: [Result]]) { self.results = results }
    func connect() async throws {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        requestedMethods.append(method)
        let result = results[method]?.isEmpty == false ? results[method]!.removeFirst() : .failure(.rejected)
        switch result {
        case .success(let response): return response
        case .failure(let error): throw error
        }
    }
    func close() {}
}

@MainActor
private final class SessionWorkingSnapshotRPCClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var beforeActiveResult: (() -> Void)?
    private let rows = ["live", "completed", "missed", "new"].map { ["id": $0, "title": "Chat \($0)"] }

    func connect() async throws {}
    func close() {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        switch method {
        case HermesFeatureIDs.ID.sessionList.rawValue:
            return ["sessions": rows]
        case HermesFeatureIDs.ID.sessionActiveList.rawValue:
            beforeActiveResult?()
            return ["sessions": [["session_key": "completed", "status": "working"]]]
        default:
            return ["sessions": []]
        }
    }

    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        ["sessions": rows, "total": rows.count]
    }
}

@MainActor
private final class LatestActivityProjectionRPCClient: HermesRPCClientProtocol {
    enum TestError: Error { case rejected }
    var onEvent: ((String, [String: Any]) -> Void)?
    var pages: [[String: Any]]
    let messages: [String: Any]
    private(set) var sessionPagePaths: [String] = []

    init(pages: [[String: Any]], messages: [String: Any]) {
        self.pages = pages
        self.messages = messages
    }

    func connect() async throws {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        throw TestError.rejected
    }
    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        if path == "/api/plugins/kanban/boards" { return ["boards": []] }
        if path.contains("/messages?") { return messages }
        sessionPagePaths.append(path)
        guard path.contains("limit=100") else { throw TestError.rejected }
        guard !pages.isEmpty else { throw TestError.rejected }
        return pages.removeFirst()
    }
    func close() {}
}

@MainActor
private final class ControllableInterruptRPCClient: HermesRPCClientProtocol {
    enum TestError: Error { case rejected }
    var onEvent: ((String, [String: Any]) -> Void)?
    private var started: CheckedContinuation<Void, Never>?
    private var didStart = false
    private var release: CheckedContinuation<Void, Never>?

    func connect() async throws {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        guard method == "session.interrupt" else { return [:] }
        didStart = true
        started?.resume()
        started = nil
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            release = continuation
        }
        throw TestError.rejected
    }
    func close() {}

    func waitUntilInterruptStarts() async {
        if didStart { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            started = continuation
        }
    }

    func releaseInterrupt() {
        release?.resume()
        release = nil
    }
}

@MainActor
struct DockNotificationTests {
    @Test func clarificationRequestStopsWorkingStateAndPreservesChoices() {
        let model = DockModel(initialSessionID: "session-clarify")
        model.receiveGatewayEvent(
            "clarify.request",
            params: [
                "session_id": "session-clarify",
                "payload": [
                    "question": "Which task list should I check?",
                    "request_id": "clarify-123",
                    "choices": ["Personal", "Work"],
                ],
            ])

        #expect(model.status == .needsClarification)
        #expect(model.clarificationQuestion == "Which task list should I check?")
        #expect(model.clarificationChoices == ["Personal", "Work"])
        #expect(model.clarificationRequestID == "clarify-123")
        #expect(!model.isSending)
        #expect(model.messages.last?.role == .hermes)
        #expect(model.messages.last?.text.contains("Which task list should I check?") == true)
        #expect(model.messages.last?.text == "Which task list should I check?")
    }

    @Test func repeatedMessageStartKeepsTheClarificationCardAvailable() {
        let model = DockModel(initialSessionID: "session-clarify")
        let start: [String: Any] = ["session_id": "session-clarify", "payload": [:]]
        model.receiveGatewayEvent("message.start", params: start)
        model.receiveGatewayEvent(
            "clarify.request",
            params: [
                "session_id": "session-clarify",
                "payload": ["request_id": "srq-task", "question": "Which task?"],
            ])
        model.receiveGatewayEvent("message.start", params: start)
        #expect(model.status == .needsClarification)
        #expect(!model.isSending)
        #expect(model.clarificationRequestID == "srq-task")
    }

    @Test func clarificationReplyUsesHermesRequestIDAndAnswerFields() async throws {
        let client = InterruptTestRPCClient(result: .success(["status": "ok"]))
        let model = DockModel(initialSessionID: "session-clarify", rpcClient: client)
        model.receiveGatewayEvent(
            "clarify.request",
            params: [
                "session_id": "session-clarify",
                "payload": ["request_id": "clarify-123", "question": "Which task list?"],
            ])

        model.respondToClarification("Work")
        let deadline = ContinuousClock.now + .seconds(2)
        while model.clarificationQuestion != nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }

        let request = try #require(client.requests.first(where: { $0.method == "request.answer" }))
        #expect(request.params["id"] as? String == "clarify-123")
        #expect((request.params["result"] as? [String: Any])?["answers"] as? [String: String] == ["q0": "Work"])
        #expect(model.clarificationQuestion == nil)
    }

    @Test func batchClarificationLocksEachAnswerAndAdvances() async throws {
        let client = InterruptTestRPCClient(result: .success(["status": "ok"]))
        let model = DockModel(initialSessionID: "session-clarify", rpcClient: client)
        model.receiveGatewayEvent(
            "clarify.request",
            params: [
                "session_id": "session-clarify",
                "payload": [
                    "request_id": "srq-batch", "question": "Which env?",
                    "questions": [
                        ["qid": "env", "question": "Which env?", "choices": ["Staging", "Prod"]],
                        ["qid": "tags", "question": "Which tags?", "choices": ["a", "b"], "multi_select": true],
                    ],
                ],
            ])
        #expect(model.clarificationProgress == "Question 1 of 2")

        model.respondToClarification("Staging")
        for _ in 0..<5 { await Task.yield() }
        #expect(model.clarificationQuestion == "Which tags?")
        #expect(model.clarificationMultiSelect)
        #expect(model.status == .needsClarification)

        model.respondToClarification(ClarifyQuestion.multiSelectAnswer(["a", "b"]), displayText: "a, b")
        for _ in 0..<5 { await Task.yield() }
        let locks = client.requests.filter { $0.method == "clarify.lock" }
        #expect(locks.map { $0.params["question_id"] as? String } == ["env", "tags"])
        #expect(locks.last?.params["answer"] as? String == "[\"a\",\"b\"]")
        #expect(model.messages.contains { $0.role == .user && $0.text == "a, b" })
        #expect(model.clarificationQuestion == nil)
    }

    @Test func valuePromptAnswersWithValueAndClearsOnCancel() async throws {
        let client = InterruptTestRPCClient(result: .success(["status": "ok"]))
        let model = DockModel(initialSessionID: "session-clarify", rpcClient: client)
        let sudo = try #require(
            HermesGateway.event(forServerRequest: [
                "id": "srq-sudo", "method": "sudo",
                "params": ["session_id": "session-clarify", "command": "apt install x"],
            ]))
        model.receiveGatewayEvent(sudo.type, params: sudo.params)
        #expect(model.valuePrompt?.isSecret == true)
        #expect(model.sessionAttention["session-clarify"]?.status == .needsInput)

        model.respondToValuePrompt("hunter2")
        for _ in 0..<5 { await Task.yield() }
        let answer = try #require(client.requests.first(where: { $0.method == "request.answer" }))
        #expect(answer.params["id"] as? String == "srq-sudo")
        #expect((answer.params["result"] as? [String: Any])?["value"] as? String == "hunter2")
        #expect(model.valuePrompt == nil)
        #expect(model.sessionAttention.isEmpty)

        model.receiveGatewayEvent(
            "prompt.request",
            params: [
                "session_id": "session-clarify",
                "payload": [
                    "request_id": "srq-code", "method": "vault.code", "site": "github.com",
                ],
            ])
        #expect(model.valuePrompt?.title == "Verification code for github.com")
        model.receiveGatewayEvent(
            "prompt.expire", params: ["session_id": "session-clarify", "payload": ["request_id": "srq-code"]])
        #expect(model.valuePrompt == nil)
    }

    @Test func clarificationResumeAppendsTheNextHermesReplyAfterTheAnswer() {
        let client = InterruptTestRPCClient(result: .success(["status": "ok"]))
        let model = DockModel(initialSessionID: "session-clarify", rpcClient: client)
        model.receiveGatewayEvent(
            "clarify.request",
            params: [
                "session_id": "session-clarify",
                "payload": ["request_id": "clarify-123", "question": "Which task list?"],
            ])

        model.respondToClarification("Work")
        model.receiveGatewayEvent(
            "message.delta",
            params: [
                "session_id": "session-clarify",
                "payload": ["delta": "I'll check Work."],
            ])
        model.receiveGatewayEvent(
            "message.complete",
            params: [
                "session_id": "session-clarify", "payload": [:],
            ])

        #expect(model.messages.map(\.text) == ["Which task list?", "Work", "I'll check Work."])
    }

    @Test func clarificationResumeDoesNotDuplicateAnAssistantRowWhenMessageStartArrivesLate() {
        let client = InterruptTestRPCClient(result: .success(["status": "ok"]))
        let model = DockModel(initialSessionID: "session-clarify", rpcClient: client)
        model.receiveGatewayEvent(
            "clarify.request",
            params: [
                "session_id": "session-clarify",
                "payload": ["request_id": "clarify-123", "question": "Which task list?"],
            ])

        model.respondToClarification("Work")
        model.receiveGatewayEvent(
            "message.delta",
            params: [
                "session_id": "session-clarify", "payload": ["delta": "I'll check Work."],
            ])
        model.receiveGatewayEvent(
            "message.start",
            params: [
                "session_id": "session-clarify", "payload": [:],
            ])
        model.receiveGatewayEvent(
            "message.complete",
            params: [
                "session_id": "session-clarify", "payload": [:],
            ])

        #expect(model.messages.map(\.text) == ["Which task list?", "Work", "I'll check Work."])
    }

    @Test func completedAssistantMessageProjectsWhenCompletionArrivesWithoutStreamingEvents() {
        let model = DockModel(initialSessionID: "session-complete")

        model.receiveGatewayEvent(
            "message.complete",
            params: [
                "session_id": "session-complete",
                "payload": ["text": "The completed answer arrived."],
            ])

        #expect(model.messages.map(\.text) == ["The completed answer arrived."])
        #expect(model.messages.last?.role == .hermes)
        #expect(model.status == .idle)
    }

    @Test func completedAssistantMessageReplacesPartialStreamWithAuthoritativeText() {
        let model = DockModel(initialSessionID: "session-complete")

        model.receiveGatewayEvent(
            "message.start",
            params: [
                "session_id": "session-complete", "payload": [:],
            ])
        model.receiveGatewayEvent(
            "message.delta",
            params: [
                "session_id": "session-complete",
                "payload": ["delta": "Partial answer"],
            ])
        model.receiveGatewayEvent(
            "message.complete",
            params: [
                "session_id": "session-complete",
                "payload": ["text": "The complete authoritative answer."],
            ])

        #expect(model.messages.map(\.text) == ["The complete authoritative answer."])
        #expect(model.messages.filter { $0.role == .hermes }.count == 1)
    }

    @Test func replayedClarificationRequestDoesNotAppendItsQuestionAgain() {
        let client = InterruptTestRPCClient(result: .success(["status": "ok"]))
        let model = DockModel(initialSessionID: "session-clarify", rpcClient: client)
        let event: [String: Any] = [
            "session_id": "session-clarify",
            "payload": ["request_id": "clarify-123", "question": "Which task list?"],
        ]

        model.receiveGatewayEvent("clarify.request", params: event)
        model.respondToClarification("Work")
        model.receiveGatewayEvent("clarification.request", params: event)

        #expect(model.messages.map(\.text) == ["Which task list?", "Work", ""])
        #expect(model.status == .working)
    }

    @Test func interruptReleasesPendingClarificationForNormalPrompting() async {
        let model = DockModel(
            initialSessionID: "session-clarify",
            rpcClient: InterruptTestRPCClient(result: .success(["accepted": true]))
        )
        model.receiveGatewayEvent(
            "clarify.request",
            params: [
                "session_id": "session-clarify",
                "payload": ["question": "Which task list?"],
            ])
        #expect(model.status == .needsClarification)

        let task = model.stop()
        await task?.value

        #expect(model.interruptState == .idle)
        #expect(model.status == .idle)
        #expect(model.clarificationQuestion == nil)
    }

    @Test func rejectedInterruptPreservesActiveConversationState() async {
        let client = InterruptTestRPCClient(result: .failure(InterruptTestRPCClient.TestError.rejected))
        let model = DockModel(initialSessionID: "session-interrupt", rpcClient: client)
        model.receiveGatewayEvent(
            "message.start",
            params: [
                "session_id": "session-interrupt",
                "payload": [:],
            ])
        model.receiveGatewayEvent(
            "approval.request",
            params: [
                "session_id": "session-interrupt",
                "payload": ["command": "git push"],
            ])
        let tool = ActiveToolCall(
            id: "tool-1", name: "shell", input: "{}", context: "", startedAt: .now, result: nil, isComplete: false)
        model.activeToolCalls = [tool]

        let task = model.stop()
        await task?.value

        #expect(model.interruptState.isFailed)
        #expect(model.status == .needsApproval)
        #expect(model.approvalText == "git push")
        #expect(model.activeToolCalls == [tool])
        #expect(model.streamingMessageIDForPresentation != nil)
    }

    @Test func acceptedInterruptSettlesAtOnceAndDropsTheStoppedTurnTail() async {
        let client = InterruptTestRPCClient(result: .success(["status": "interrupted"]))
        let model = DockModel(initialSessionID: "session-interrupt", rpcClient: client)
        let event = { (type: String, payload: [String: Any]) in
            model.receiveGatewayEvent(type, params: ["session_id": "session-interrupt", "payload": payload])
        }
        event("message.start", [:])
        event("message.delta", ["delta": "Partial"])

        await model.stop()?.value

        #expect(model.interruptState == .idle)
        #expect(model.status == .idle)
        #expect(!model.isSending)
        #expect(model.streamingMessageIDForPresentation == nil)
        let settled = model.messages.count

        // The unwinding turn's tail must not reopen the settled turn.
        event("tool.start", ["tool_id": "late", "name": "shell"])
        event("message.delta", ["delta": " more"])
        event("message.complete", ["text": "Partial more", "status": "interrupted"])
        #expect(model.status == .idle)
        #expect(model.messages.count == settled)

        event("message.start", [:])
        #expect(model.status == .working)
        #expect(model.streamingMessageIDForPresentation != nil)
    }

    @Test func stopEndedByCancelledBeforeReadyErrorIsNotAFailure() async {
        let client = ControllableInterruptRPCClient()
        let model = DockModel(initialSessionID: "session-interrupt", rpcClient: client)
        model.status = .working
        model.isSending = true
        let task = model.stop()
        await client.waitUntilInterruptStarts()

        model.receiveGatewayEvent(
            "error",
            params: [
                "session_id": "session-interrupt",
                "payload": ["message": "Turn cancelled before the agent was ready"],
            ])
        client.releaseInterrupt()
        await task?.value

        #expect(model.interruptState == .idle)
        #expect(model.status == .idle)
        #expect(!model.messages.contains { $0.isError })
    }

    @Test func duplicateStopTapsDoNotIssueAnotherInterrupt() async {
        let client = InterruptTestRPCClient(result: .success(["accepted": true]))
        let model = DockModel(initialSessionID: "session-interrupt", rpcClient: client)
        model.status = .working

        let first = model.stop()
        let second = model.stop()
        await first?.value
        await second?.value

        #expect(client.interruptCallCount == 1)
        #expect(model.interruptState == .idle)
    }

    @Test func inFlightInterruptCannotFailAfterSessionSwitch() async {
        let client = ControllableInterruptRPCClient()
        let model = DockModel(initialSessionID: "old-session", rpcClient: client)
        let task = model.stop()
        await client.waitUntilInterruptStarts()

        model.newChat()
        client.releaseInterrupt()
        await task?.value

        #expect(model.sessionID == nil)
        #expect(model.interruptState == .idle)
    }

    @Test func unselectedSessionCannotProjectGatewayActivity() {
        let model = DockModel()

        model.receiveGatewayEvent(
            "approval.request",
            params: [
                "session_id": "other-session",
                "payload": ["command": "git push"],
            ])

        #expect(model.approvalText == nil)
        #expect(model.recentEvents.isEmpty)
    }

    @Test func switchingSessionsClearsPendingApprovalFromPreviousSession() {
        let model = DockModel(initialSessionID: "session-approval")
        model.receiveGatewayEvent(
            "approval.request",
            params: [
                "session_id": "session-approval",
                "payload": ["command": "git push"],
            ])

        #expect(model.approvalText == "git push")

        model.newChat()

        #expect(model.approvalTitle == nil)
        #expect(model.approvalText == nil)
        #expect(model.status == .idle)
    }

    @Test func reasoningDeltasWithoutStartBecomeAThoughtStep() {
        let model = DockModel(initialSessionID: "session-think")
        let send = { (type: String, payload: [String: Any]) in
            model.receiveGatewayEvent(type, params: ["session_id": "session-think", "payload": payload])
        }
        send("message.start", [:])
        send("thinking.delta", ["text": "waiting for provider"])
        send("reasoning.delta", ["text": "Assessing "])
        send("reasoning.delta", ["text": "CI setup"])
        send("reasoning.available", ["text": "Assessing CI setup"])
        send("tool.start", ["tool_id": "c1", "name": "terminal", "context": "ls"])
        send("reasoning.available", ["text": "Next plan"])

        let thoughts = model.streamingTurnActivity.filter { $0.name == ActiveToolCall.thinkingName }
        // The open thought's text reaches the row on the next coalesced flush.
        #expect(thoughts.map(\.result) == ["Assessing CI setup", ""])
        #expect(model.streamingReasoningBuffer == "Next plan")
        #expect(thoughts.first?.isComplete == true)
        #expect(thoughts.first?.completedAt != nil)
    }

    @Test func stepDurationsReadLikeTheDesktop() {
        #expect(TurnActivityView.stepDuration(0.065) == "65ms")
        #expect(TurnActivityView.stepDuration(3.34) == "3.3s")
        #expect(TurnActivityView.stepDuration(77) == "1m 17s")
    }

    @Test func reopeningLiveRowDoesNotLatchStreamingFlushOff() {
        let model = DockModel()
        model.beginStreamingMessage()
        model.scheduleStreamingMessageFlush()
        model.beginStreamingMessage()

        #expect(model.streamingMessageFlushTask == nil)
        model.scheduleStreamingMessageFlush()
        #expect(model.streamingMessageFlushTask != nil)
    }

    @Test func completionNotificationsAreOptIn() {
        let model = DockModel()
        model.setCompletionNotificationsEnabled(true)
        #expect(model.completionNotificationsEnabled == true)
        model.setCompletionNotificationsEnabled(false)
        #expect(model.completionNotificationsEnabled == false)
    }

    @Test func composerFocusRequestIsObservableByThePopover() {
        let model = DockModel()
        let initial = model.composerFocusRequest

        model.requestComposerFocus()

        #expect(model.composerFocusRequest == initial &+ 1)
    }

    @Test func hiddenUpdatesRemainUnreadUntilThePopoverOpens() {
        let model = DockModel()

        model.markPopoverHidden()
        model.markUnreadUpdate()
        #expect(model.hasUnreadResponse)

        model.markPopoverVisible()
        #expect(!model.hasUnreadResponse)
    }

    @Test func visibleUpdatesDoNotCreateAnUnreadBadge() {
        let model = DockModel()

        model.markPopoverVisible()
        model.markUnreadUpdate()

        #expect(!model.hasUnreadResponse)
    }

    @Test func commandCenterUpdatesBecomeUnreadAtTheGlobalBoundary() {
        let model = DockModel()
        model.markPopoverHidden()

        model.receiveGatewayEvent(
            "background.complete",
            params: [
                "session_id": "another-session",
                "payload": ["task_id": "background-task", "text": "Finished"],
            ])

        #expect(model.hasUnreadResponse)
    }

    @Test func routineProgressDoesNotCreateAnUnreadBadge() {
        let model = DockModel()
        model.markPopoverHidden()

        model.receiveGatewayEvent(
            "message.delta",
            params: [
                "session_id": "another-session",
                "payload": ["delta": "Still working"],
            ])

        #expect(!model.hasUnreadResponse)
    }

    @Test func approvalPanelPlaysASoundOnlyWhenFirstPresented() {
        var soundCount = 0
        let model = DockModel(
            defaults: UserDefaults(suiteName: UUID().uuidString)!, approvalSoundPlayer: { soundCount += 1 },
            initialSessionID: "session-approval")
        let event: [String: Any] = ["session_id": "session-approval", "payload": ["command": "git push"]]

        model.receiveGatewayEvent("approval.request", params: event)
        model.receiveGatewayEvent("approval.request", params: event)

        #expect(model.approvalText == "git push")
        #expect(soundCount == 1)
    }

    @Test(arguments: ["approval.request", "clarify.request", "message.error"])
    func backgroundAttentionPlaysOnceAndFollowsNotificationPreferences(event: String) {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var soundCount = 0
        let model = DockModel(
            defaults: defaults, approvalSoundPlayer: { soundCount += 1 }, initialSessionID: "foreground")
        let interruptions = HermInterruptionCoordinator()
        model.interruptionCoordinator = interruptions

        func send(_ session: String, sequence: Int) {
            model.receiveGatewayEvent(
                event,
                params: [
                    "session_id": session, "seq": sequence,
                    "payload": ["request_id": "request-\(sequence)", "command": "review", "question": "Continue?"],
                ])
        }

        send("background", sequence: 1)
        send("background", sequence: 1)
        #expect(soundCount == 1)
        defaults.set(false, forKey: HermNotificationPreferences.soundKey)
        send("muted", sequence: 2)
        #expect(soundCount == 1)
        defaults.set(true, forKey: HermNotificationPreferences.soundKey)
        defaults.set(Date.distantFuture.timeIntervalSince1970, forKey: HermNotificationPreferences.snoozeKey)
        send("snoozed", sequence: 3)
        #expect(soundCount == 1)
    }

    @Test func missingSessionsResponsePublishesFailedProjectionInsteadOfEmptySuccess() async {
        let client = SessionProjectionTestRPCClient(results: ["session.list": [.success([:])]])
        let model = DockModel(rpcClient: client)

        let task = model.loadSessions()
        await task?.value

        #expect(model.sessions.isEmpty)
        #expect(
            model.sessionProjectionState == .failed(safeMessage: "Hermes session data is unavailable. Try refreshing."))
    }

    @Test func nonArraySessionsResponseRetainsPriorProjectionAsStale() async {
        let validSession: [String: Any] = ["id": "session-1", "title": "Project"]
        let client = SessionProjectionTestRPCClient(results: [
            "session.list": [.success(["sessions": [validSession]]), .success(["sessions": "not-an-array"])]
        ])
        let model = DockModel(rpcClient: client)

        let initialTask = model.loadSessions()
        await initialTask?.value
        let previousSessions = model.sessions
        #expect(model.sessionProjectionState == .ready(previousSessions))

        let refreshTask = model.loadSessions()
        await refreshTask?.value

        #expect(
            model.sessionProjectionState
                == .stale(previousSessions, safeMessage: "Hermes session data is unavailable. Try refreshing."))
    }

    @Test func backgroundSessionRefreshKeepsLoadedProjectionVisible() {
        let session = HermesSession(
            id: "session-1", title: "Project", preview: "Latest", startedAt: nil, messageCount: 1, source: "")

        #expect(
            DockModel.refreshingProjectionState(.ready([session]))
                == .stale([session], safeMessage: "Refreshing conversations…"))
        #expect(DockModel.refreshingProjectionState(HermesProjectionState<[HermesSession]>.empty) == .loading)
    }

    @Test func completedMessageRefreshesTheSessionIndex() async throws {
        let latestSession: [String: Any] = [
            "id": "session-1",
            "title": "Latest conversation",
            "preview": "The completed response",
            "updated_at": 1_789_000_000,
        ]
        let client = SessionProjectionTestRPCClient(results: [
            "session.list": [.success(["sessions": [latestSession]])]
        ])
        let model = DockModel(initialSessionID: "session-1", rpcClient: client)

        model.receiveGatewayEvent("message.complete", params: ["session_id": "session-1", "payload": [:]])
        let refresh = try #require(model.sessionLoadTask)
        await refresh.value

        #expect(client.requestedMethods.filter { $0 == "session.list" }.count == 1)
        #expect(model.sessions.first?.title == "Latest conversation")
        #expect(model.sessions.first?.preview == "The completed response")
    }

    @Test func sessionIndexUsesCanonicalLastActivityTimestamp() async {
        let client = SessionProjectionTestRPCClient(results: [
            "session.list": [
                .success([
                    "sessions": [
                        [
                            "id": "session-1",
                            "title": "Conversation",
                            "updated_at": 100,
                            "last_activity_at": 200,
                        ]
                    ]
                ])
            ]
        ])
        let model = DockModel(rpcClient: client)

        let task = model.loadSessions()
        await task?.value

        #expect(model.sessions.first?.lastUpdatedAt == Date(timeIntervalSince1970: 200))
    }

    @Test func sessionIndexParsesISO8601TimestampsAcrossRefreshes() async {
        let client = SessionProjectionTestRPCClient(results: [
            "session.list": ["1970-01-01T00:03:20Z", "1970-01-01T01:05:00+01:00"].map { timestamp in
                .success(["sessions": [["id": "session-1", "last_activity_at": timestamp]]])
            }
        ])
        let model = DockModel(rpcClient: client)
        for seconds in [200.0, 300.0] {
            await model.loadSessions()?.value
            #expect(model.sessions.first?.lastUpdatedAt == Date(timeIntervalSince1970: seconds))
        }
    }

    @Test func delayedSessionIndexDoesNotOverwriteNewerLiveActivityTime() async {
        let initialSession: [String: Any] = [
            "id": "session-1",
            "title": "Conversation",
            "preview": "Earlier response",
            "updated_at": 100,
        ]
        let delayedIndexRow: [String: Any] = [
            "id": "session-1",
            "title": "Conversation",
            "preview": "Earlier response",
            "updated_at": 100,
        ]
        let client = SessionProjectionTestRPCClient(results: [
            "session.list": [
                .success(["sessions": [initialSession]]),
                .success(["sessions": [delayedIndexRow]]),
            ]
        ])
        let model = DockModel(initialSessionID: "session-1", rpcClient: client)

        let initialTask = model.loadSessions()
        await initialTask?.value
        model.receiveGatewayEvent(
            "message.complete",
            params: [
                "session_id": "session-1",
                "timestamp": 200,
                "payload": [:],
            ])
        for _ in 0..<10 { await Task.yield() }

        #expect(model.sessions.first?.lastUpdatedAt == Date(timeIntervalSince1970: 200))
    }

    @Test func activityDuringIndexLoadOverridesOnlyItsOwnRows() async throws {
        let suite = "working-snapshot-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let client = SessionWorkingSnapshotRPCClient()
        let model = DockModel(defaults: defaults, loadArchives: false, rpcClient: client)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
        }
        model.sessions = ["live", "completed", "missed"].map { id in
            HermesSession(
                id: id, title: "Chat \(id)", preview: "", startedAt: nil, updatedAt: nil,
                messageCount: 0, source: "", isWorking: true)
        }
        client.beforeActiveResult = { [weak model] in
            for _ in 0..<100 { model?.updateSessionActivity(sessionID: "live", isWorking: true) }
            model?.updateSessionActivity(sessionID: "completed", isWorking: false)
            model?.updateSessionActivity(sessionID: "new", isWorking: true)
        }

        let load = try #require(model.loadSessions())
        await load.value

        #expect(model.sessions.count == 4)
        #expect(Set(model.sessions.filter(\.isWorking).map(\.id)) == ["live", "new"])
        #expect(model.sessionIndexWorkingEvents == nil)
    }

    @Test func malformedRestoreResponsePreservesPersistedLastSessionID() async {
        let defaults = UserDefaults(suiteName: "projection-malformed-restore-\(UUID().uuidString)")!
        defaults.set("saved-session", forKey: "hermes.session.last-active.v1")
        let client = SessionProjectionTestRPCClient(results: [
            "session.resume": [.failure(.rejected)],
            "session.list": [.success(["sessions": NSNull()])],
        ])
        let model = DockModel(defaults: defaults, rpcClient: client)

        let task = model.restoreLatestSessionIfNeeded()
        await task?.value

        #expect(defaults.string(forKey: "hermes.session.last-active.v1") == "saved-session")
        #expect(
            model.sessionProjectionState == .failed(safeMessage: "Hermes session data is unavailable. Try refreshing."))
        #expect(model.messages.allSatisfy { !$0.text.contains("rejected") })
    }

    @Test func failedSessionListPublishesFailedProjectionInsteadOfEmptySuccess() async {
        let model = DockModel(rpcClient: InterruptTestRPCClient(result: .failure(.rejected)))

        let task = model.loadSessions()
        await task?.value

        #expect(model.sessions.isEmpty)
        #expect(
            model.sessionProjectionState == .failed(safeMessage: "Hermes session data is unavailable. Try refreshing."))
    }

    @Test func failedSessionRestorePublishesFailedProjection() async {
        let defaults = UserDefaults(suiteName: "projection-restore-\(UUID().uuidString)")!
        defaults.set("saved-session", forKey: "hermes.session.last-active.v1")
        let model = DockModel(defaults: defaults, rpcClient: InterruptTestRPCClient(result: .failure(.rejected)))

        let task = model.restoreLatestSessionIfNeeded()
        await task?.value

        #expect(
            model.sessionProjectionState == .failed(safeMessage: "Hermes session data is unavailable. Try refreshing."))
    }

    @Test func failedNewSessionCreationPublishesFailedProjection() async {
        let model = DockModel(rpcClient: InterruptTestRPCClient(result: .failure(.rejected)))

        await model.startNewChat(in: "/tmp/project")

        #expect(
            model.sessionProjectionState == .failed(safeMessage: "Hermes could not start a new session. Try again."))
    }

    @Test func unsupportedProjectionFailurePublishesUnavailableState() {
        let model = ControlCenterModel()

        model.recordProjectionFailure("sessions", error: "RPC method unsupported")

        #expect(
            model.projectionState(for: "sessions")
                == .unavailable(
                    safeMessage:
                        "Hermes projection is unavailable because this capability is not supported or authorized. Reconnect Hermes and retry."
                ))
    }

    @Test func refreshWithoutBoundGatewayPublishesUnavailableProjection() {
        let model = ControlCenterModel()

        model.refresh()

        #expect(
            model.projectionState(for: "sessions")
                == .unavailable(
                    safeMessage:
                        "Hermes projection is unavailable because this capability is not supported or authorized. Reconnect Hermes and retry."
                ))
        #expect(model.projectionState(for: "sessions") != .empty)
    }

    @Test func controlCenterProjectionStateDistinguishesFailureFromEmptySuccess() {
        let model = ControlCenterModel()

        #expect(model.projectionState(for: "sessions") == nil)
        model.recordProjectionSuccess("sessions", count: 0)
        #expect(model.projectionState(for: "sessions") == .empty)
        model.recordProjectionFailure("sessions", error: "token=secret-value")
        #expect(
            model.projectionState(for: "sessions")
                == .stale(0, safeMessage: "Hermes projection is unavailable. Refresh to try again."))
        #expect(model.refreshState(for: "sessions")?.error?.contains("secret-value") == false)
    }

    @Test func latestActivityFailureIsPublishedForTodayProjectionNotice() {
        let model = ControlCenterModel()

        model.recordProjectionFailure("latest.activity", error: "activity request failed")

        #expect(model.latestActivities.isEmpty)
        #expect(
            model.projectionState(for: "latest.activity")
                == .failed(safeMessage: "Hermes projection is unavailable. Refresh to try again."))
    }

    @Test func latestActivityAcceptsHermesNumericMessageIDs() {
        let steps = ControlCenterModel.parseActivityStepsEnvelope([
            "data": [["id": 1, "role": "assistant"]]
        ])

        #expect(steps?.count == 1)
        #expect(steps?.first?.id == "1-0")
    }

    @Test func latestActivityRefreshUsesHermesCompatibleSessionPageLimit() async {
        let client = LatestActivityProjectionRPCClient(
            pages: [
                ["data": [["id": "session-1", "title": "Project"]], "has_more": true],
                ["data": [["id": "session-2", "title": "Project"]], "has_more": false],
            ],
            messages: ["data": [["id": "activity-1", "role": "assistant"]]]
        )
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client))

        model.refreshLatestActivityProjection()
        await model.latestActivityRefreshTask?.value

        #expect(model.latestActivities.count == 2)
        #expect(
            client.sessionPagePaths == [
                "/api/sessions?limit=100&offset=0",
                "/api/sessions?limit=100&offset=1",
            ])
    }

    @Test func emptyPageWithMoreResultsRetainsPriorActivityAndPublishesStaleFailure() async {
        let client = LatestActivityProjectionRPCClient(
            pages: [
                ["data": [["id": "session-1", "title": "Project"]], "has_more": false],
                ["data": [], "has_more": true],
            ],
            messages: ["data": [["id": "activity-1", "role": "assistant"]]]
        )
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client))

        model.refreshLatestActivityProjection()
        await model.latestActivityRefreshTask?.value
        let previousActivities = model.latestActivities
        #expect(!previousActivities.isEmpty)

        model.refreshLatestActivityProjection()
        await model.latestActivityRefreshTask?.value

        #expect(model.latestActivities == previousActivities)
        let isStale: Bool
        if case .stale = model.projectionState(for: "latest.activity") {
            isStale = true
        } else {
            isStale = false
        }
        #expect(isStale)
    }

    @Test func clientRebindClearsRetainedActivityProjectionState() {
        let oldClient = LatestActivityProjectionRPCClient(
            pages: [],
            messages: ["data": []]
        )
        let newClient = LatestActivityProjectionRPCClient(
            pages: [],
            messages: ["data": []]
        )
        let oldDock = DockModel(rpcClient: oldClient)
        let newDock = DockModel(rpcClient: newClient)
        let model = ControlCenterModel()

        model.recordProjectionSuccess("latest.activity", count: 2)
        #expect(model.projectionState(for: "latest.activity") == .ready(2))

        let projectionNames = [
            "reminders", "cron.jobs", "sessions", "latest.activity", "agents", "processes", "projects",
        ]
        for projection in projectionNames {
            model.recordProjectionSuccess(projection, count: 2)
        }

        model.bind(to: oldDock)
        for projection in projectionNames {
            #expect(model.projectionState(for: projection) == nil)
            #expect(model.refreshState(for: projection) == nil)
        }
        #expect(model.latestActivities.isEmpty)

        model.recordProjectionSuccess("latest.activity", count: 1)
        model.bind(to: newDock)
        for projection in projectionNames {
            #expect(model.projectionState(for: projection) == nil)
            #expect(model.refreshState(for: projection) == nil)
        }
        #expect(model.latestActivities.isEmpty)
    }

    @Test func kanbanStderrIsSanitizedBeforeBecomingLastError() {
        let diagnostic = ControlCenterModel.safeUserDiagnostic("token=secret-value at /Users/example/private")

        #expect(!diagnostic.contains("secret-value"))
        #expect(!diagnostic.contains("/Users/example/private"))
    }
}
