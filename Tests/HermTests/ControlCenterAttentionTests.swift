import Combine
import Foundation
import Testing

@testable import Herm

@MainActor
private final class ClarificationResponseRPCClient: HermesRPCClientProtocol {
    struct Call {
        let method: String
        let params: [String: Any]
    }

    var onEvent: ((String, [String: Any]) -> Void)?
    private(set) var calls: [Call] = []
    var suspendFirstSessionRead = false
    var firstSessionRead: CheckedContinuation<[String: Any], Never>?
    var sessions: [[String: Any]] = []
    var agents: [[String: Any]] = []
    var projects: [[String: Any]] = []
    var promptTokens = 0
    private(set) var httpPaths: [String] = []

    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        httpPaths.append(path)
        return ["data": [[String: Any]](), "has_more": false]
    }

    func connect() async throws {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        calls.append(Call(method: method, params: params))
        if method == "session.active_list" {
            if suspendFirstSessionRead {
                suspendFirstSessionRead = false
                return await withCheckedContinuation { firstSessionRead = $0 }
            }
            return ["sessions": sessions]
        }
        if method == "session.list" { return ["data": [[String: Any]](), "has_more": false] }
        if method == "projects.tree" { return ["projects": projects] }
        if method == "projects.project_sessions" { return ["sessions": [[String: Any]]()] }
        if method == "delegation.status" { return ["agents": agents] }
        if method == "shell.exec" { return ["stdout": "{\"total_tokens\":\(promptTokens)}", "code": 0] }
        return [:]
    }

    func close() {}
}

@MainActor
struct ControlCenterAttentionTests {
    @Test func restoredCompletedItemTargetsItsSession() {
        let reference = ControlCenterModel.restoredAttentionReference(for: "completed:session-42")

        #expect(reference.source == .hermesSession)
        #expect(reference.sourceID == "session-42")
        #expect(reference.sessionID == "session-42")
    }

    @Test func restoredSpecializedItemsKeepTheirSource() {
        let approval = ControlCenterModel.restoredAttentionReference(for: "approval:session-approval")
        let reminder = ControlCenterModel.restoredAttentionReference(for: "reminder:reminder-1")

        #expect(approval.source == .hermesApproval)
        #expect(approval.sessionID == "session-approval")
        #expect(reminder.source == .appleReminder)
        #expect(reminder.sourceID == "reminder-1")
    }

    @Test func sessionAttentionProjectionExcludesOtherSessions() {
        let model = ControlCenterModel()
        model.ingestEvent(
            "approval.request",
            params: [
                "session_id": "session-a",
                "payload": ["command": "echo A"],
            ])
        model.ingestEvent(
            "approval.request",
            params: [
                "session_id": "session-b",
                "payload": ["command": "echo B"],
            ])

        #expect(model.attention(for: "session-a").count == 1)
        #expect(model.attention(for: "session-a").first?.detail == "echo A")
        #expect(model.attention(for: "session-b").count == 1)
        #expect(model.attention(for: "session-b").first?.detail == "echo B")
        #expect(model.attention(for: "session-missing").isEmpty)
        #expect(model.openAttention(for: "session-a").map(\.detail) == ["echo A"])
        #expect(model.openAttention(for: "session-b").map(\.detail) == ["echo B"])
        #expect(model.openAttention(for: "session-missing").isEmpty)
    }

    @Test func boundInboxFollowsConfirmedPromptRemovalEvenForBackgroundChats() async throws {
        let client = ClarificationResponseRPCClient()
        let dock = DockModel(initialSessionID: "front", loadArchives: false, rpcClient: client)
        defer { dock.shutdown() }
        let control = ControlCenterModel()
        control.bind(to: dock)
        dock.receiveGatewayEvent(
            "approval.request", params: ["session_id": "background", "payload": ["command": "echo fixture"]])
        dock.receiveGatewayEvent(
            "clarify.request",
            params: ["session_id": "background", "payload": ["question": "Which test?", "request_id": "question"]])
        #expect(Set(control.openAttention(for: "background").map(\.kind)) == [.approval, .clarification])

        _ = dock.removePendingClarification(for: "background", requestID: "question")
        let clarificationDeadline = ContinuousClock.now + .seconds(2)
        while control.openAttention(for: "background").contains(where: { $0.kind == .clarification }),
            ContinuousClock.now < clarificationDeadline
        {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(control.openAttention(for: "background").map(\.kind) == [.approval])

        dock.resolveApproval(for: "background")
        let deadline = ContinuousClock.now + .seconds(2)
        while !control.openAttention(for: "background").isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(control.openAttention(for: "background").isEmpty)
        dock.receiveGatewayEvent(
            "clarify.request",
            params: ["session_id": "background", "payload": ["question": "A new question", "request_id": "next"]])
        #expect(control.openAttention(for: "background").map(\.reference.clarificationRequestID) == ["next"])
    }

    @Test func approvalEventsExposeActionTitleAndDetails() {
        let model = ControlCenterModel()

        model.ingestEvent(
            "approval.request",
            params: [
                "session_id": "session-approval-title",
                "payload": [
                    "title": "Review repository activity",
                    "command": "gh api repos/example/project/events",
                    "description": "network access",
                ],
            ])

        #expect(model.attention.first?.title == "Review repository activity")
        #expect(model.attention.first?.detail == "gh api repos/example/project/events")
    }

    @Test func approvalEventsShowExactCommandInsteadOfSafetyCategory() {
        let model = ControlCenterModel()

        model.ingestEvent(
            "approval.request",
            params: [
                "session_id": "session-recursive-delete",
                "payload": [
                    "command": "rm -rf -- .omo",
                    "description": "recursive delete",
                    "pattern_key": "recursive delete",
                ],
            ])

        let item = model.attention.first
        #expect(item?.title == "Run command")
        #expect(item?.detail == "rm -rf -- .omo")
    }

    @Test func refreshEventsCoalesceWithoutLosingTheirKinds() {
        let model = ControlCenterModel()
        model.ingestEvent("process.changed", params: ["session_id": "session-a"])
        model.ingestEvent("process.changed", params: ["session_id": "session-b"])
        model.ingestEvent("cron.changed", params: ["session_id": "session-a"])
        #expect(Set(model.pendingEventRefreshes.map(\.kind)) == ["process.changed", "cron.changed"])
        #expect(
            Set(model.pendingEventRefreshes.filter { $0.kind == "process.changed" }.compactMap(\.sessionID))
                == ["session-a", "session-b"])
        model.eventRefreshTask?.cancel()
    }

    @Test func visibleSessionDoesNotReadFocusedDetailsForForeignEvents() async throws {
        let client = ClarificationResponseRPCClient()
        let rpc = HermesControlRPC(client: client)
        let model = ControlCenterModel(rpc: rpc, capabilities: [])
        let dock = DockModel(initialSessionID: "front", loadArchives: false, rpcClient: client)
        defer { dock.shutdown() }
        dock.sessionProfileID = "front-profile"
        dock.presentationDemand.update(UUID(), visible: true)
        model.dockModel = dock
        model.cli = HermesCLIAdapter(rpc: rpc)
        model.processSessionID = "front"
        model.developmentContext = .init(
            path: "/work/repo", branch: "main", changedFiles: 0, latestCommit: "", isGitRepository: true)
        model.ingestEvent("process.changed", params: ["session_id": "other"])
        model.ingestEvent("message.complete", params: ["session_id": "front", "profile": "other-profile"])
        model.ingestEvent("message.complete", params: [:])
        let refresh = try #require(model.eventRefreshTask)
        await refresh.value
        #expect(client.calls.map(\.method) == ["session.active_list"])
    }

    @Test func toolProgressDoesNotRebuildAttention() {
        let suite = "attention-tool-progress-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ControlCenterModel(presentationDefaults: defaults)
        model.upsertAttention(
            AttentionItem(
                id: "approval:earlier", reference: .init(source: .hermesApproval, sourceID: "earlier"),
                kind: .approval, title: "Pending approval", detail: "Review the request",
                createdAt: .distantPast, state: .open, actions: [.approve]))

        model.ingestEvent("tool.call", params: ["session_id": "background", "payload": ["name": "terminal"]])
        model.ingestEvent("tool.result", params: ["session_id": "background"])
        #expect(model.attention.isEmpty)

        model.ingestEvent("approval.request", params: ["session_id": "background"])
        #expect(Set(model.attention.map(\.id)) == ["approval:earlier", "approval:background"])
    }

    @Test func noiseSkipsAttentionRebuildButTransitionsRemainImmediate() {
        let suite = "attention-noise-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ControlCenterModel(presentationDefaults: defaults)
        model.upsertAttention(
            AttentionItem(
                id: "failure:earlier", reference: .init(source: .hermesSession, sourceID: "earlier"),
                kind: .failure, title: "Failure", detail: "Recover", createdAt: .distantPast,
                state: .open, actions: [.resume]))

        for type in ["process.changed", "cron.changed", "sessions.changed", "message.complete", "other"] {
            model.ingestEvent(type, params: ["session_id": "background"])
        }
        #expect(model.attention.isEmpty)
        model.ingestEvent("error", params: ["session_id": "background", "message": "Failed"])
        #expect(Set(model.attention.map(\.id)) == ["failure:earlier", "failure:background"])
        model.ingestEvent("message.complete", params: ["session_id": "background"])
        #expect(model.attention.map(\.id) == ["failure:earlier"])
        model.ingestEvent("approval.request", params: ["session_id": "background"])
        #expect(Set(model.attention.map(\.id)) == ["failure:earlier", "approval:background"])
        model.eventRefreshTask?.cancel()
    }

    @Test func hiddenMessageRefreshOnlyReadsSharedSessionsWithoutPublishingUnchangedState() async {
        let client = ClarificationResponseRPCClient()
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client), capabilities: [])
        let dock = DockModel(rpcClient: client)
        model.bind(to: dock)
        model.projectProfileScopeUnavailable = false
        model.verification = VerificationSummary(state: .notApplicable, evidence: nil)
        model.promptBudget = PromptBudgetSummary(totalTokens: 0, tokenLimit: nil, percent: nil, model: nil)
        model.recordProjectionSuccess("sessions")
        model.recordProjectionSuccess("projects")
        model.recordProjectionSuccess("latest.activity")
        model.recordProjectionSuccess("agents")
        model.recordProjectionSuccess("prompt.budget")
        model.ingestEvent("message.complete", params: ["session_id": "session-a"])
        await model.eventRefreshTask?.value
        try? await Task.sleep(for: .milliseconds(500))
        var publications = 0
        let subscription = model.objectWillChange.sink { publications += 1 }
        model.ingestEvent("message.complete", params: ["session_id": "session-a"])
        model.ingestEvent("process.changed", params: ["session_id": "session-a"])
        await model.eventRefreshTask?.value
        try? await Task.sleep(for: .milliseconds(200))
        #expect(publications == 0)
        #expect(client.calls.contains { $0.method == "session.active_list" })
        #expect(!client.calls.contains { $0.method == "projects.tree" })
        #expect(!client.httpPaths.contains { $0.hasPrefix("/api/sessions?") })
        #expect(!client.calls.contains { $0.method == "shell.exec" })
        withExtendedLifetime(subscription) {}
    }

    @Test func boundEventsPublishChangedSessionsAgentsAndPromptBudget() async throws {
        let client = ClarificationResponseRPCClient()
        let model = ControlCenterModel()
        let dock = DockModel(initialSessionID: "runtime-a", loadArchives: false, rpcClient: client)
        defer { dock.shutdown() }
        dock.sessionStorageID = "session-a"
        model.bind(to: dock)
        model.visibleSidebarTabs[UUID()] = .core
        dock.presentationDemand.update(UUID(), visible: true)
        model.projectProfileScopeUnavailable = false
        model.verification = VerificationSummary(state: .notApplicable, evidence: nil)
        client.sessions = [["id": "session-a", "title": "Changed"]]
        client.agents = [["id": "agent-a", "status": "running"]]
        client.promptTokens = 42
        model.ingestEvent("message.complete", params: ["session_id": "session-a"])
        model.ingestEvent("process.changed", params: ["session_id": "session-a"])
        await model.eventRefreshTask?.value
        try await Task.sleep(for: .milliseconds(200))
        #expect(model.activeSessions.first?.title == "Changed")
        #expect(model.activeAgents.first?.id == "agent-a")
        #expect(model.promptBudget?.totalTokens == 42)
        #expect(client.calls.contains { $0.method == "shell.exec" })
    }

    @Test func sessionChangesRefreshOnlyTargetedProjections() async {
        let client = ClarificationResponseRPCClient()
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client), capabilities: [])
        let dock = DockModel(loadArchives: false, rpcClient: client)
        defer { dock.shutdown() }
        model.dockModel = dock
        model.projectProfileScopeUnavailable = false
        model.visibleSidebarTabs[UUID()] = .projects
        client.projects = [["id": "project-a", "path": "/work/project-a", "sessionCount": 1]]
        model.ingestEvent("sessions.changed", params: ["session_id": "session-a"])
        await model.eventRefreshTask?.value
        #expect(model.projects.map(\.id) == ["project-a"])
        #expect(client.calls.map(\.method) == ["session.active_list", "projects.tree"])
        #expect(client.httpPaths.isEmpty)
    }

    @Test func invalidatedProjectRowsSurviveAnUnchangedTree() {
        let model = ControlCenterModel()
        let project = ProjectSummary(
            id: "project-a", name: "/work/project-a", repoCount: 1, sessionCount: 1,
            sessionIDs: [], preview: nil, isActive: false, previewSessions: nil)
        #expect(model.applyProjectTree([project]).isEmpty)
        model.projectSessionsByProjectID[project.id] = []
        let changed = ProjectSummary(
            id: project.id, name: project.name, repoCount: 1, sessionCount: 2,
            sessionIDs: [], preview: nil, isActive: false, previewSessions: nil)
        #expect(model.applyProjectTree([changed]) == ["project-a"])
        #expect(model.applyProjectTree([changed]) == ["project-a"])
    }

    @Test func authoritativeProjectMembershipRemovesOnlyDisprovedOwners() {
        let model = ControlCenterModel()
        model.resolvedProjectIDBySessionID = ["gone": "a", "kept": "a", "unknown": "b"]
        model.projectIDBySessionID = model.resolvedProjectIDBySessionID
        model.applyProjectMembership(projectID: "a", sessionIDs: ["kept", "new"])
        #expect(model.resolvedProjectIDBySessionID == ["kept": "a", "new": "a", "unknown": "b"])
        #expect(model.projectIDBySessionID == model.resolvedProjectIDBySessionID)
    }

    @Test func membershipPublishesOnlyTheCompleteChange() {
        let model = ControlCenterModel()
        model.resolvedProjectIDBySessionID = ["old": "a", "resolved": "b"]
        model.projectIDBySessionID = ["old": "a", "tree": "c"]
        let ids = Set((0..<1000).map { "chat-\($0)" })
        var publications = 0
        let subscription = model.$projectIDBySessionID.dropFirst().sink { _ in publications += 1 }
        defer { subscription.cancel() }

        model.applyProjectMembership(projectID: "a", sessionIDs: ids)
        #expect(publications == 1)
        #expect(model.projectIDBySessionID.filter { $0.value != "a" } == ["tree": "c"])
        #expect(model.resolvedProjectIDBySessionID.filter { $0.value != "a" } == ["resolved": "b"])
        #expect(Set(model.projectIDBySessionID.filter { $0.value == "a" }.keys) == ids)
        model.applyProjectMembership(projectID: "a", sessionIDs: ids)
        #expect(publications == 1)
    }

    @Test func navigationRefreshPublishesOneMembershipSnapshotAndSkipsReplays() {
        let model = ControlCenterModel()
        model.projectIDBySessionID = ["moved": "a", "unread": "c"]
        model.resolvedProjectIDBySessionID = model.projectIDBySessionID
        var snapshots: [[String: String]] = []
        let subscription = model.$projectIDBySessionID.dropFirst().sink { snapshots.append($0) }
        defer { subscription.cancel() }
        for _ in 0..<2 {
            let generation = UUID()
            model.projectNavigationRefreshGeneration = generation
            model.projectNavigationRefreshIDs = ["a", "b", "c"]
            model.pendingProjectNavigationSessions = [
                "a": [],
                "b": [SessionSummary(id: "moved", title: "Chat", state: "active", preview: nil, updatedAt: nil)],
            ]
            for id in ["a", "b", "c"] { model.completeProjectNavigationRefresh(id, generation: generation) }
        }
        #expect(snapshots == [["moved": "b", "unread": "c"]])
        #expect(model.resolvedProjectIDBySessionID == model.projectIDBySessionID)
    }

    @Test func profileProjectRefreshReadsEachHydratedProjectOnlyOnce() async {
        let client = ClarificationResponseRPCClient()
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client), capabilities: [])
        let dock = DockModel(loadArchives: false, rpcClient: client)
        defer { dock.shutdown() }
        model.dockModel = dock
        model.projectProfileID = "test-profile"
        model.projectProfileScopeUnavailable = false
        client.projects = [
            ["id": "changed", "path": "/work/changed", "sessionCount": 1],
            ["id": "unchanged", "path": "/work/unchanged", "sessionCount": 1],
        ]
        await model.refreshEventActivity()
        model.projectSessionsByProjectID = ["changed": [], "unchanged": []]
        model.currentFocus = ControlReference(source: .hermesSession, sourceID: "loose", sessionID: "loose")
        model.selectedProjectID = "unchanged"
        model.selectedProject = model.projects.first { $0.id == "unchanged" }
        var selections = 0
        let subscription = model.$selectedProject.dropFirst().sink { _ in selections += 1 }
        defer { subscription.cancel() }
        client.projects[0]["sessionCount"] = 2
        await model.refreshEventActivity()
        for _ in 0..<20 { await Task.yield() }

        #expect(selections == 0)
        let reads = client.calls.filter { $0.method == "projects.project_sessions" }
        #expect(reads.compactMap { $0.params["project_id"] as? String }.sorted() == ["changed", "unchanged"])
        #expect(reads.allSatisfy { $0.params["profile"] as? String == "test-profile" })
        #expect(model.invalidatedProjectSessionIDs.isEmpty)
    }

    @Test func unchangedProjectsRecoverFromError() async {
        let client = ClarificationResponseRPCClient()
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client), capabilities: [])
        let dock = DockModel(rpcClient: client)
        model.dockModel = dock
        model.projectProfileScopeUnavailable = false
        model.recordProjectionSuccess("projects")
        model.recordProjectionFailure("projects", error: "temporary failure")
        await model.refreshEventActivity()
        #expect(model.refreshState(for: "projects")?.error == nil)
        #expect(model.refreshState(for: "projects")?.isStale == false)
    }

    @Test func eventReadsAreSerializedAcrossOverlappingEvents() async throws {
        let client = ClarificationResponseRPCClient()
        client.suspendFirstSessionRead = true
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client), capabilities: [])
        let dock = DockModel(rpcClient: client)
        model.dockModel = dock
        model.recordProjectionSuccess("sessions")
        model.recordProjectionSuccess("agents")
        model.ingestEvent("process.changed", params: ["session_id": "a"])
        let task = try #require(model.eventRefreshTask)
        for _ in 0..<100 where client.firstSessionRead == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        let firstRead = try #require(client.firstSessionRead)
        model.ingestEvent("process.changed", params: ["session_id": "a"])
        try await Task.sleep(for: .milliseconds(500))
        #expect(client.calls.filter { $0.method == "session.active_list" }.count == 1)
        firstRead.resume(returning: ["sessions": [["id": "old", "title": "Old"]]])
        await task.value
        #expect(client.calls.filter { $0.method == "session.active_list" }.count == 2)
        #expect(model.activeSessions.isEmpty)
    }

    @Test func completedResponsesDoNotAppearAsNeedsMeAttention() {
        let model = ControlCenterModel()

        model.ingestEvent(
            "message.complete",
            params: [
                "session_id": "session-complete",
                "payload": [:],
            ])

        #expect(model.openAttention(for: "session-complete").isEmpty)
    }

    @Test func clarificationEventsExposeAResponseAction() {
        let model = ControlCenterModel()

        model.ingestEvent(
            "clarification.request",
            params: [
                "session_id": "session-clarify",
                "payload": ["question": "Which account should I use?"],
            ])

        let item = model.attention.first
        #expect(item?.kind == .clarification)
        #expect(item?.detail == "Which account should I use?")
        #expect(item?.actions.contains(.respond) == true)
    }

    @Test func clarificationEventsPreserveSuggestedResponses() {
        let model = ControlCenterModel()

        model.ingestEvent(
            "clarify.request",
            params: [
                "session_id": "session-clarify-choices",
                "payload": [
                    "question": "Which approach should I take?",
                    "choices": ["Use the first approach", "Use the second approach"],
                ],
            ])

        #expect(model.attention.first?.choices == ["Use the first approach", "Use the second approach"])
    }

    @Test func clarificationEventsPreserveHermesRequestIdentity() {
        let model = ControlCenterModel()

        model.ingestEvent(
            "clarify.request",
            params: [
                "session_id": "session-clarify-request",
                "payload": [
                    "request_id": "clarify-42",
                    "question": "Which environment?",
                ],
            ])

        #expect(model.attention.first?.reference.sessionID == "session-clarify-request")
        #expect(model.attention.first?.reference.clarificationRequestID == "clarify-42")
    }

    @Test func partialClarificationEventPreservesExistingRequestIdentity() {
        let model = ControlCenterModel()

        model.ingestEvent(
            "clarify.request",
            params: [
                "session_id": "session-clarify-partial",
                "payload": [
                    "request_id": "clarify-preserved-42",
                    "question": "Which environment?",
                ],
            ])
        model.ingestEvent(
            "clarification.request",
            params: [
                "session_id": "session-clarify-partial",
                "payload": ["message": "Please choose an environment."],
            ])

        #expect(model.attention.first?.reference.clarificationRequestID == "clarify-preserved-42")
    }

    @Test func respondingToClarificationUsesRequestIdentityAndResolvesAfterRPC() async {
        let client = ClarificationResponseRPCClient()
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client))
        let sessionID = "session-clarify-response-\(UUID().uuidString)"
        model.ingestEvent(
            "clarify.request",
            params: [
                "session_id": sessionID,
                "payload": [
                    "request_id": "clarify-response-42",
                    "question": "Which environment?",
                ],
            ])
        let item = try! #require(model.attention.first)

        model.respond(to: item, action: .respond, response: "production")
        for _ in 0..<20 { await Task.yield() }

        let clarificationCalls = client.calls.filter { $0.method == "request.answer" }
        #expect(clarificationCalls.count == 1)
        #expect(clarificationCalls.first?.params["id"] as? String == "clarify-response-42")
        #expect(
            (clarificationCalls.first?.params["result"] as? [String: Any])?["answers"] as? [String: String] == [
                "q0": "production"
            ])
        #expect(model.attention.first?.state == .resolved)
    }

    @Test func respondingToClarificationWithoutUsableRequestIdentityFailsSafely() async {
        let client = ClarificationResponseRPCClient()
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client))
        let sessionID = "session-clarify-invalid-\(UUID().uuidString)"
        model.ingestEvent(
            "clarify.request",
            params: [
                "session_id": sessionID,
                "payload": ["question": "Which environment?"],
            ])
        let item = try! #require(model.attention.first)

        model.respond(to: item, action: .respond, response: "production")
        for _ in 0..<20 { await Task.yield() }

        #expect(client.calls.filter { $0.method == "request.answer" }.isEmpty)
        #expect(model.attention.first?.state == .open)
    }

    @Test func respondingToClarificationWithWhitespaceRequestIdentityFailsSafely() async {
        let client = ClarificationResponseRPCClient()
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client))
        let sessionID = "session-clarify-whitespace-\(UUID().uuidString)"
        model.ingestEvent(
            "clarify.request",
            params: [
                "session_id": sessionID,
                "payload": [
                    "request_id": "   ",
                    "question": "Which environment?",
                ],
            ])
        let item = try! #require(model.attention.first)

        model.respond(to: item, action: .respond, response: "production")
        for _ in 0..<20 { await Task.yield() }

        #expect(client.calls.filter { $0.method == "request.answer" }.isEmpty)
        #expect(model.attention.first?.state == .open)
    }

    @Test func partialAttentionEventsPreserveExistingDetail() {
        let model = ControlCenterModel()

        model.ingestEvent(
            "approval.request",
            params: [
                "session_id": "session-approval",
                "payload": ["command": "delete the temporary export"],
            ])
        model.ingestEvent(
            "approval.request",
            params: [
                "session_id": "session-approval",
                "payload": [:],
            ])

        #expect(model.attention.first?.detail == "delete the temporary export")
    }

    @Test func reminderProjectionUsesStableAppleReference() {
        let reminder = ReminderSummary(
            id: "rem-1", title: "Call back", list: "Personal", dueDate: Date(), isOverdue: true)
        let item = ControlCenterModel.reminderAttention(for: reminder)

        #expect(item.id == "reminder:rem-1")
        #expect(item.reference == ControlReference(source: .appleReminder, sourceID: "rem-1"))
        #expect(item.kind == .reminder)
        #expect(item.actions.contains(.complete))
    }

    @Test func overdueRemindersRankBeforeOrdinaryReminders() {
        let overdue = ControlCenterModel.reminderAttention(
            for: ReminderSummary(id: "overdue", title: "Urgent", list: nil, dueDate: Date(), isOverdue: true))
        let ordinary = ControlCenterModel.reminderAttention(
            for: ReminderSummary(id: "ordinary", title: "Later", list: nil, dueDate: Date(), isOverdue: false))

        #expect(ControlCenterModel.attentionRank(overdue) < ControlCenterModel.attentionRank(ordinary))
    }
}
