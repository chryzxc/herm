import Foundation
import Testing

@testable import Herm

@MainActor
private final class RecordingRPCClient: HermesRPCClientProtocol {
    struct Call {
        let method: String
        let params: [String: Any]
    }

    var onEvent: ((String, [String: Any]) -> Void)?
    var calls: [Call] = []
    var responses: [[String: Any]] = []
    var nativeVerified = false
    var cannedReply: ((Call) -> [String: Any])?

    func connect() async throws {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        let call = Call(method: method, params: params)
        calls.append(call)
        if let cannedReply { return cannedReply(call) }
        return responses.isEmpty ? [:] : responses.removeFirst()
    }

    func close() {}
}

@MainActor
private final class HTTPEnvelopeRPCClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var responses: [[String: Any]]
    private(set) var requestedPaths: [String] = []

    init(responses: [[String: Any]]) {
        self.responses = responses
    }

    func connect() async throws {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] { [:] }
    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        requestedPaths.append(path)
        guard !responses.isEmpty else {
            throw NSError(domain: "HermesControlTransportTests", code: 1)
        }
        return responses.removeFirst()
    }
    func close() {}
}

private actor ConnectionAttemptCounter {
    private var value = 0

    func increment() { value += 1 }
    func currentValue() -> Int { value }
}

@MainActor
struct HermesControlTransportTests {
    @Test func nativeHistoryOrdersByActivityRatherThanCreation() async throws {
        let history = try #require(try HermesNativeSessionHistory("/api/profiles/sessions?profile=all&limit=1"))
        let result = try await history.read { path in
            if path == "/api/profiles" { return ["profiles": [["name": "a"], ["name": "b"]]] }
            let profile = URLComponents(string: path)?.queryItems?.first { $0.name == "profile" }?.value
            let row: [String: Any] = [
                "id": profile ?? "", "profile": profile ?? "", "started_at": profile == "a" ? 1 : 2,
                "last_activity_at": profile == "a" ? 4 : 3,
            ]
            return ["sessions": [row], "total": 1]
        }
        #expect((result["sessions"] as? [[String: Any]])?.first?["id"] as? String == "a")
    }

    @Test func nativeArchiveReadsEachNamedPageOnceAndRetainsAvailableProfiles() async throws {
        let history = try #require(
            try HermesNativeSessionHistory("/api/profiles/sessions?profile=all&archived=only&limit=2"))
        var requests: [String] = []
        var ids: [String] = []
        let incomplete = try await history.scanArchive { path in
            if path == "/api/profiles" {
                requests.append("registry")
                return ["profiles": [["name": "a"], ["name": "b"], ["name": "closed"]]]
            }
            let args = URLComponents(string: path)?.queryItems ?? []
            let owner = try #require(args.first { $0.name == "profile" }?.value)
            let offset = try #require(args.first { $0.name == "offset" }?.value.flatMap(Int.init))
            requests.append("\(owner):\(offset)")
            if owner == "closed" { return ["errors": [["profile": owner]]] }
            let rows: [[String: Any]] = (offset..<min(3, offset + 2)).map {
                ["id": "\(owner)-\($0)", "profile": owner, "archived": true]
            }
            return [
                "sessions": rows + [["id": "pin", "profile": owner, "pinned": true, "archived": false]], "total": 3,
            ]
        } onPage: { rows in
            ids += rows.compactMap { $0["id"] as? String }
        }
        #expect(incomplete)
        #expect(requests == ["registry", "a:0", "b:0", "closed:0", "a:2", "b:2"])
        #expect(ids == ["a-0", "a-1", "b-0", "b-1", "a-2", "b-2"])
    }

    @Test func nativeAuthorizedHistoryProjection() async throws {
        let history = try #require(try HermesNativeSessionHistory("/api/profiles/sessions?profile=all&limit=1"))
        let result = try await history.read { path in
            if path == "/api/profiles" { return ["profiles": [["name": "default"], ["name": "second"]]] }
            let profile = URLComponents(string: path)?.queryItems?.first { $0.name == "profile" }?.value
            guard profile == "default" else { throw HermesNativeSessionHistory.Invalid.response }
            return ["sessions": [["id": "one", "profile": "default"]], "total": 1]
        }
        #expect(result["total"] as? Int == 1)
        #expect((result["sessions"] as? [[String: String]])?.first?["id"] == "one")
        #expect((result["errors"] as? [[String: String]])?.first?["profile"] == "second")
    }

    @Test func nativeHermesCommandPreservesArgvAndHonorsRefusal() async throws {
        let client = RecordingRPCClient()
        client.nativeVerified = true
        client.responses = [["blocked": true, "output": "", "code": 0]]
        let rpc = HermesControlRPC(client: client)
        await #expect(throws: (any Error).self) {
            _ = try await rpc.runCommand(HermesCLICommand(["hermes", "kanban", "show", "a b"]))
        }
        #expect(client.calls.map(\.method) == ["cli.exec"])
        #expect(client.calls.first?.params["argv"] as? [String] == ["kanban", "show", "a b"])
    }
    @Test func sidebarLiveSectionsShareProfileReadsAndReportFailuresIndependently() async throws {
        let client = RecordingRPCClient()
        client.cannedReply = { call in
            let profile = call.params["profile"] as? String
            if call.method == "approval.pending" {
                if profile == "work" { return ["approvals": [["request_id": "approval"]]] }
                return profile == "personal" ? ["approvals": []] : [:]
            }
            var rows = [["id": "runtime", "session_key": "same", "status": "waiting"]]
            if profile == "work" {
                rows.append(["id": "worker", "session_key": "running", "status": "working"])
            }
            return ["sessions": rows]
        }
        let profiles = ["work", "personal", "unavailable"]
        let statuses = await HermesControlRPC(client: client).sharedSidebarLiveStatus(
            for: [.needsYou, .running], profiles: profiles, connectionEpoch: 1)
        let status = try #require(statuses[.needsYou])
        #expect(
            status.attention == [
                .init(profileID: "work", resourceID: "same"): .needsApproval,
                .init(profileID: "unavailable", resourceID: "same"): .needsInput,
            ])
        #expect(status.isIncomplete)
        #expect(statuses[.running] == SessionSidebarLiveStatus(ids: [.init(profileID: "work", resourceID: "running")]))
        for method in ["session.active_list", "approval.pending"] {
            let readProfiles = client.calls.filter { $0.method == method }.compactMap {
                $0.params["profile"] as? String
            }
            #expect(readProfiles.sorted() == profiles.sorted())
        }
    }

    @Test func sidebarWindowsShareMatchingReadsButNeverAcrossAReconnect() async {
        let client = RecordingRPCClient()
        client.responses = [
            ["sessions": [["id": "worker", "session_key": "running", "status": "working"]]],
            ["sessions": []],
        ]
        let rpc = HermesControlRPC(client: client)
        async let first = rpc.sharedSidebarLiveStatus(for: [.running], profiles: ["work"], connectionEpoch: 1)
        async let second = rpc.sharedSidebarLiveStatus(for: [.running], profiles: ["work"], connectionEpoch: 1)
        let (a, b) = await (first, second)
        #expect(a == b)
        #expect(a[.running]?.ids == [.init(profileID: "work", resourceID: "running")])
        #expect(client.calls.count == 1)
        let afterReconnect = await rpc.sharedSidebarLiveStatus(
            for: [.running], profiles: ["work"], connectionEpoch: 2)
        #expect(afterReconnect[.running]?.ids.isEmpty == true)
        #expect(client.calls.count == 2)
    }

    @Test(arguments: [1, 10]) func sidebarRefreshTargetsOnlyChangedProfile(count: Int) async {
        let client = RecordingRPCClient()
        let profiles = (0..<count).map { "profile-\($0)" }
        client.cannedReply = { call in
            if call.method == "approval.pending" {
                return ["approvals": (call.params["profile"] as? String) == profiles[0] ? [["request_id": "a"]] : []]
            }
            return ["sessions": [["id": "same", "status": "waiting"]]]
        }
        let rpc = HermesControlRPC(client: client)
        var firstDeadline: ContinuousClock.Instant?
        for revision in 0...1 {
            let result = await rpc.sharedSidebarLiveStatus(
                for: [.needsYou], profiles: profiles, connectionEpoch: 1,
                profileRevisions: [profiles[0]: UInt64(revision)])
            if let firstDeadline { #expect(rpc.sidebarRecheck == firstDeadline) }
            firstDeadline = rpc.sidebarRecheck
            let approvals = result[.needsYou]?.attention.filter { $0.value == .needsApproval }
            #expect(approvals?.count == 1)
            #expect(approvals?.keys.first?.profileID == profiles[0])
        }
        #expect(client.calls.count == 2 * (count + 1))
        _ = await rpc.sharedSidebarLiveStatus(for: [.needsYou], profiles: profiles, connectionEpoch: 2)
        #expect(client.calls.count == 2 * (2 * count + 1))
    }

    @Test func settledPromptForcesNewNeedsYouRead() async {
        let client = RecordingRPCClient()
        client.responses = [
            ["sessions": [["id": "question", "status": "needs_clarification"]]],
            ["sessions": [["id": "question", "status": "working"]]],
        ]
        let rpc = HermesControlRPC(client: client)
        let before = await rpc.sharedSidebarLiveStatus(
            for: [.needsYou], profiles: ["work"], connectionEpoch: 1, promptRevision: 1)
        #expect(before[.needsYou]?.attention == [.init(profileID: "work", resourceID: "question"): .needsClarification])
        let after = await rpc.sharedSidebarLiveStatus(
            for: [.needsYou], profiles: ["work"], connectionEpoch: 1, promptRevision: 2)
        #expect(after[.needsYou]?.attention.isEmpty == true)
        #expect(client.calls.count == 2)
    }

    @Test func sidebarNeedsYouUsesExplicitWaitStatesButOmitsIdleAndRunningSessions() async throws {
        let client = RecordingRPCClient()
        client.responses = [
            [
                "sessions": [
                    ["id": "runtime-question", "session_key": "question", "status": "needs_clarification"],
                    ["id": "runtime-approval", "session_key": "approval", "status": "needs_approval"],
                    ["id": "blocked", "status": "blocked"],
                    ["id": "input", "status": "waiting_for_input"],
                    ["id": "current", "status": "working"],
                    ["id": "resolved", "status": "idle"],
                    ["id": "foreign", "status": "waiting", "profile": "another"],
                ]
            ],
            ["sessions": [["id": "runtime-question", "session_key": "question", "status": "working"]]],
        ]
        let rpc = HermesControlRPC(client: client)
        let states = await rpc.sharedSidebarLiveStatus(for: [.needsYou], profiles: ["work"], connectionEpoch: 1)
        #expect(
            states[.needsYou]?.attention == [
                .init(profileID: "work", resourceID: "question"): .needsClarification,
                .init(profileID: "work", resourceID: "approval"): .needsApproval,
                .init(profileID: "work", resourceID: "blocked"): .blocked,
                .init(profileID: "work", resourceID: "input"): .needsInput,
            ])
        let refreshed = await rpc.sharedSidebarLiveStatus(
            for: [.needsYou], profiles: ["work"], connectionEpoch: 1, promptRevision: 1)
        #expect(refreshed[.needsYou]?.attention.isEmpty == true)
        #expect(client.calls.map(\.method) == ["session.active_list", "session.active_list"])
    }

    @Test func sidebarRunningRetainsQualifiedMatchesWhenSiblingReadFails() async throws {
        let client = RecordingRPCClient()
        client.cannedReply = { call in
            guard call.params["profile"] as? String == "work" else { return [:] }
            return [
                "sessions": [
                    ["id": "live", "session_key": "saved", "status": "working"],
                    ["id": "idle", "status": "idle"],
                ]
            ]
        }
        let statuses = await HermesControlRPC(client: client).sharedSidebarLiveStatus(
            for: [.running], profiles: ["work", "personal"], connectionEpoch: 1)
        let status = try #require(statuses[.running])
        #expect(status.ids == [.init(profileID: "work", resourceID: "saved")])
        #expect(status.isIncomplete)
        #expect(client.calls.map(\.method) == ["session.active_list", "session.active_list"])
    }

    @Test func sidebarWindowsWithDifferentFiltersReuseTheirOverlappingProfile() async {
        let client = RecordingRPCClient()
        client.cannedReply = { call in
            if call.method == "approval.pending" { return ["approvals": []] }
            let profile = call.params["profile"] as? String ?? ""
            return ["sessions": [["id": profile, "status": profile == "work" ? "waiting" : "working"]]]
        }
        let rpc = HermesControlRPC(client: client)
        async let running = rpc.sharedSidebarLiveStatus(
            for: [.running], profiles: ["work", "personal"], connectionEpoch: 1, promptRevision: 2)
        async let needsYou = rpc.sharedSidebarLiveStatus(
            for: [.needsYou], profiles: ["work"], connectionEpoch: 1, promptRevision: 2)
        let (active, waiting) = await (running, needsYou)
        #expect(active[.running]?.ids == [.init(profileID: "personal", resourceID: "personal")])
        // A bare wait with no pending approval is a prompt only Herm's own state can show.
        #expect(waiting[.needsYou]?.attention.isEmpty == true)
        #expect(client.calls.filter { $0.method == "session.active_list" }.count == 2)
        #expect(client.calls.filter { $0.method == "approval.pending" }.count == 1)
    }

    @Test func concurrentConnectionRequestsShareOneAttempt() async throws {
        let gate = HermesConnectionGate()
        let counter = ConnectionAttemptCounter()

        async let first: Void = gate.perform {
            await counter.increment()
            try await Task.sleep(for: .milliseconds(20))
        }
        async let second: Void = gate.perform {
            await counter.increment()
        }

        _ = try await (first, second)
        let attemptCount = await counter.currentValue()

        #expect(attemptCount == 1)
    }

    @Test func routesEventsToSubscribers() {
        let router = HermesEventRouter()
        var received: [(String, String)] = []
        _ = router.subscribe { type, params in
            received.append((type, params["session_id"] as? String ?? ""))
        }

        router.route(type: "approval.request", params: ["session_id": "session-7"])

        #expect(received.count == 1)
        #expect(received.first?.0 == "approval.request")
        #expect(received.first?.1 == "session-7")
    }

    @Test func unsubscribedHandlersStopReceivingEvents() {
        let router = HermesEventRouter()
        var callCount = 0
        let subscription = router.subscribe { _, _ in callCount += 1 }

        router.unsubscribe(subscription)
        router.route(type: "message.complete", params: [:])

        #expect(callCount == 0)
    }

    @Test func sessionScopedSubscriptionIgnoresOtherSessions() {
        let router = HermesEventRouter()
        var received = 0
        _ = router.subscribe(sessionID: "session-1") { _, _ in received += 1 }

        router.route(type: "message.delta", params: ["session_id": "session-2"])
        router.route(type: "message.delta", params: ["session_id": "session-1"])

        #expect(received == 1)
    }

    @Test func conversationRoutingUpdatesAliasesAndKeepsWorkerAndGlobalEvents() {
        let router = HermesEventRouter()
        var received: [String] = []
        var workerChecks = 0
        let subscription = router.subscribeConversation(
            sessionIDs: ["stored", "runtime"],
            matchesWorker: { event in
                workerChecks += 1
                return event.sessionID == "worker"
            },
            handler: { type, _ in received.append(type) })
        router.route(type: "message.delta", params: ["payload": ["session_id": "runtime"]])
        router.route(type: "message.complete", params: ["session_id": "unrelated"])
        router.updateSessionIDs(["stored", "new", "worker"], for: subscription)
        router.route(type: "message.complete", params: ["session_id": "runtime"])
        router.route(type: "message.complete", params: ["session_id": "new"])
        router.route(type: "subagent.progress", params: ["session_id": "worker"])
        router.updateSessionIDs(["stored", "new"], for: subscription)
        router.route(type: "subagent.complete", params: ["session_id": "worker"])
        router.route(type: "gateway.ready", params: ["session_id": "unrelated"])
        router.route(type: "status.update", params: [:])
        router.unsubscribe(subscription)
        router.route(type: "message.delta", params: ["session_id": "stored"])
        #expect(workerChecks == 1)
        #expect(
            received == [
                "message.delta", "message.complete", "subagent.progress", "subagent.complete", "gateway.ready",
                "status.update",
            ])
    }

    @Test func webSocketRequestUsesCompatibleUpgradeCredentials() {
        let request = HermesGateway.webSocketRequest(port: 54321, token: "secret-session-token")

        #expect(request.url?.absoluteString == "ws://127.0.0.1:54321/api/ws?token=secret-session-token")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret-session-token")
    }

    @Test func normalizesCurrentHermesSessionRESTEnvelopesForActivityProjection() async throws {
        let client = HTTPEnvelopeRPCClient(responses: [
            ["sessions": [["id": "session-1"]], "total": 2, "limit": 1, "offset": 0],
            ["session_id": "session-1", "messages": [["id": "message-1", "role": "assistant"]], "pagination": [:]],
        ])
        let rpc = HermesControlRPC(client: client)

        let page = try await rpc.sessionPages(limit: 1, offset: 0)
        let messages = try await rpc.sessionMessages(sessionID: "session-1")

        #expect((page["data"] as? [[String: Any]])?.count == 1)
        #expect(page["has_more"] as? Bool == true)
        #expect((messages["data"] as? [[String: Any]])?.first?["id"] as? String == "message-1")
        #expect(messages["messages"] == nil)
    }

    @Test func activitySessionPageUsesHermesCompatiblePageSize() async throws {
        let client = HTTPEnvelopeRPCClient(responses: [["data": [], "has_more": false]])

        _ = try await HermesControlRPC(client: client).sessionPages()

        #expect(client.requestedPaths == ["/api/sessions?limit=100&offset=0"])
    }

    @Test func namedProjectRPCsUseHermesMethodNames() async throws {
        let client = RecordingRPCClient()
        let rpc = HermesControlRPC(client: client)

        _ = try await rpc.projectsTree()
        _ = try await rpc.projectSessions(projectID: "project-1")

        #expect(client.calls.map(\.method) == ["projects.tree", "projects.project_sessions"])
        #expect(client.calls.last?.params["project_id"] as? String == "project-1")
    }

    @Test func reloadMCPRequiresExplicitConfirmationParameter() async throws {
        let client = RecordingRPCClient()
        let rpc = HermesControlRPC(client: client)

        _ = try await rpc.reloadMCP(sessionID: "session-1")

        #expect(client.calls.last?.method == "reload.mcp")
        #expect(client.calls.last?.params["confirm"] as? Bool == true)
    }

    @Test func sessionScopedCockpitAndProcessRPCsForwardSessionIDs() async throws {
        let client = RecordingRPCClient()
        let rpc = HermesControlRPC(client: client)

        _ = try await rpc.sessionUsage(sessionID: "session-1")
        _ = try await rpc.sessionContextBreakdown(sessionID: "session-1")
        _ = try await rpc.processes(sessionID: "session-1")

        #expect(client.calls.map(\.method) == ["session.usage", "session.context_breakdown", "process.list"])
        #expect(client.calls.allSatisfy { $0.params["session_id"] as? String == "session-1" })
    }

    @Test func deletingSessionUsesSessionDeleteRPC() async throws {
        let client = RecordingRPCClient()
        let rpc = HermesControlRPC(client: client)

        _ = try await rpc.delete(sessionID: "session-1")

        #expect(client.calls.last?.method == "session.delete")
        #expect(client.calls.last?.params["session_id"] as? String == "session-1")
    }

    @Test func steeringRPCForwardsSessionAndText() async throws {
        let client = RecordingRPCClient()
        let rpc = HermesControlRPC(client: client)

        _ = try await rpc.steer(sessionID: "session-1", text: "focus on the auth module")

        #expect(client.calls.last?.method == "session.steer")
        #expect(client.calls.last?.params["session_id"] as? String == "session-1")
        #expect(client.calls.last?.params["text"] as? String == "focus on the auth module")
    }

    @Test func clarificationRPCUsesRequestIdentityAndAnswerValue() async throws {
        let client = RecordingRPCClient()
        let rpc = HermesControlRPC(client: client)

        _ = try await rpc.respondToClarification(requestID: "clarify-1", answer: "Work")

        #expect(client.calls.last?.method == "request.answer")
        #expect(client.calls.last?.params["id"] as? String == "clarify-1")
        #expect(
            (client.calls.last?.params["result"] as? [String: Any])?["answers"] as? [String: String] == ["q0": "Work"])
        #expect(client.calls.last?.params["session_id"] == nil)
    }

    @Test func workflowRPCsUseHermesContracts() async throws {
        let client = RecordingRPCClient()
        let rpc = HermesControlRPC(client: client)
        _ = try await rpc.projectFacts(cwd: "/work/app")
        _ = try await rpc.verificationStatus(sessionID: "s1", cwd: "/work/app")
        _ = try await rpc.startBackgroundPrompt(sessionID: "s1", text: "Run tests")
        _ = try await rpc.undo(sessionID: "s1")
        _ = try await rpc.redirect(sessionID: "s1", text: "Focus")
        _ = try await rpc.pauseDelegation(true)
        _ = try await rpc.interruptSubagent(subagentID: "a1")

        #expect(
            client.calls.map(\.method) == [
                "project.facts", "verification.status", "prompt.background", "session.undo", "session.redirect",
                "delegation.pause", "subagent.interrupt",
            ])
        #expect(client.calls.last?.params["subagent_id"] as? String == "a1")
    }

    @Test func offlineAvailableFixtureUsesTypedSessionRPC() async throws {
        let client = HermesOfflineFixtureRPCClient(scenario: .available)
        let result = try await HermesControlRPC(client: client).activeSessions()

        #expect(
            (result["sessions"] as? [[String: Any]])?.first?["id"] as? String == HermesOfflineContractFixtures.sessionID
        )
        #expect(client.calls.map(\.method) == ["session.active_list"])
    }

    @Test func offlineUnavailableAndDeniedFixturesFailClosed() async {
        for scenario in [HermesOfflineContractFixtures.Scenario.unavailable, .denied] {
            let client = HermesOfflineFixtureRPCClient(scenario: scenario)
            do {
                _ = try await HermesControlRPC(client: client).activeSessions()
                #expect(Bool(false), "expected fixture failure for \(scenario)")
            } catch let error as HermesOfflineTransportError {
                #expect(error == HermesOfflineContractFixtures.error(for: scenario))
            } catch {
                #expect(Bool(false), "unexpected fixture error")
            }
        }
    }

    @Test func offlineMalformedFixtureRemainsRawShapeForTypedAdapterValidation() async throws {
        let client = HermesOfflineFixtureRPCClient(scenario: .malformed)
        let result = try await HermesControlRPC(client: client).activeSessions()

        #expect(result["sessions"] is String)
        #expect(client.calls.first?.method == "session.active_list")
    }

    @Test func offlineStaleFixturePreservesStaleMarker() async throws {
        let client = HermesOfflineFixtureRPCClient(scenario: .stale)
        let result = try await HermesControlRPC(client: client).activeSessions()

        #expect(result["stale"] as? Bool == true)
        #expect((result["sessions"] as? [[String: Any]])?.first?["state"] as? String == "stale")
    }

    @Test func offlineTransientFixtureDoesNotInventAResponse() async {
        let client = HermesOfflineFixtureRPCClient(scenario: .transient)
        do {
            _ = try await HermesControlRPC(client: client).sessionUsage(
                sessionID: HermesOfflineContractFixtures.sessionID)
            #expect(Bool(false), "expected transient fixture failure")
        } catch let error as HermesOfflineTransportError {
            #expect(error == .transient)
        } catch {
            #expect(Bool(false), "unexpected fixture error")
        }
    }

    @Test func viewsDoNotInvokeRawShellExec() throws {
        let testDirectory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let sourceDirectory =
            testDirectory
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/Herm")
        let files =
            FileManager.default.enumerator(at: sourceDirectory, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent.hasSuffix("View.swift") } ?? []

        #expect(!files.isEmpty)
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            #expect(!source.contains("shell.exec"), "raw shell.exec in \(file.lastPathComponent)")
        }
    }

    @Test func offlineSuccessAfterMutationUsesNamedRPCAndReadback() async throws {
        let client = HermesOfflineFixtureRPCClient(scenario: .successAfterMutation)
        let rpc = HermesControlRPC(client: client)

        _ = try await rpc.setSessionTitle(
            sessionID: HermesOfflineContractFixtures.sessionID, title: "Updated fixture title")
        let result = try await rpc.sessionTitle(sessionID: HermesOfflineContractFixtures.sessionID)

        #expect(result["title"] as? String == "Updated fixture title")
        #expect(client.calls.map(\.method) == ["session.title", "session.title"])
        #expect(
            client.calls.allSatisfy { $0.params["session_id"] as? String == HermesOfflineContractFixtures.sessionID })
    }
}

@MainActor
struct HermesServerRequestTests {
    @Test func clarifyServerRequestBecomesClarifyEventKeyedByRequestID() throws {
        let event = try #require(
            HermesGateway.event(forServerRequest: [
                "jsonrpc": "2.0", "id": "srq-abc", "method": "clarify",
                "params": ["session_id": "s1", "question": "Which env?", "choices": ["Staging"]],
            ]))
        let payload = try #require(event.params["payload"] as? [String: Any])
        #expect(event.type == "clarify.request")
        #expect(event.params["session_id"] as? String == "s1")
        #expect(payload["request_id"] as? String == "srq-abc")
        #expect(payload["question"] as? String == "Which env?")
    }

    @Test func batchClarifyKeepsFirstQuestionMultiSelectForSingleQuestionSurfaces() throws {
        let event = try #require(
            HermesGateway.event(forServerRequest: [
                "id": "srq-b", "method": "clarify",
                "params": [
                    "session_id": "s1",
                    "questions": [
                        ["qid": "q1", "question": "Which envs?", "choices": ["Staging", "Prod"], "multi_select": true]
                    ],
                ],
            ]))
        let payload = try #require(event.params["payload"] as? [String: Any])
        #expect(payload["multi_select"] as? Bool == true)
    }

    @Test func approvalServerRequestKeepsItsPayloadAndUnknownMethodsAreRejected() throws {
        let event = try #require(
            HermesGateway.event(forServerRequest: [
                "id": "srq-1", "method": "approval",
                "params": ["session_id": "s1", "request_id": "ap-1", "command": "rm -rf build"],
            ]))
        #expect(event.type == "approval.request")
        #expect((event.params["payload"] as? [String: Any])?["command"] as? String == "rm -rf build")
        #expect(HermesGateway.event(forServerRequest: ["id": "srq-2", "method": "tour", "params": [:]]) == nil)
        #expect(HermesGateway.event(forServerRequest: ["id": 3, "method": "approval"]) == nil)
    }

    @Test func vaultSaveLoginAnswersWithIdentifierAndPasswordJSON() throws {
        let event = try #require(
            HermesGateway.event(forServerRequest: [
                "id": "srq-v", "method": "vault.save_login",
                "params": ["session_id": "s1", "origin": "https://x.dev", "site": "x.dev"],
            ]))
        #expect(event.type == "prompt.request")
        let payload = try #require(event.params["payload"] as? [String: Any])
        let prompt = try #require(ValuePrompt.from(payload: payload))
        #expect(prompt.asksForLogin)
        let answer = try #require(
            JSONSerialization.jsonObject(with: Data(prompt.answer(value: "pw", identifier: "me").utf8))
                as? [String: String])
        #expect(answer == ["identifier": "me", "password": "pw"])
    }
}

extension HermesControlTransportTests {
    @Test func artifactSessionIndexPagesPastSidebarLimitAcrossProfiles() async throws {
        let first = (0..<100).map { ["id": "s\($0)", "profile": "work"] }
        let client = HTTPEnvelopeRPCClient(responses: [
            ["sessions": first, "total": 101],
            ["sessions": [["id": "older", "profile": "personal"]], "total": 101],
        ])
        var rows: [[String: Any]] = []
        var requestsAtPublication: [Int] = []
        let incomplete = try await HermesControlRPC(client: client).artifactSessions { page in
            rows.append(contentsOf: page)
            requestsAtPublication.append(client.requestedPaths.count)
        }
        #expect(!incomplete)
        #expect(requestsAtPublication == [1, 2])
        #expect(rows.count == 101)
        #expect(rows.last?["profile"] as? String == "personal")
        #expect(
            client.requestedPaths
                == [0, 100].map {
                    "/api/profiles/sessions?limit=100&offset=\($0)&min_messages=1&archived=exclude&order=recent&profile=all"
                })
    }

    @Test func artifactTranscriptsIncludeCompactedMessagesAndExplicitOffsets() async throws {
        let client = HTTPEnvelopeRPCClient(responses: [["messages": [], "pagination": ["limit": 100]]])
        _ = try await HermesControlRPC(client: client).sessionMessages(
            sessionID: "s", profileID: "work", latest: true, limit: 100, offset: 500, includeCompacted: true)
        #expect(
            client.requestedPaths == [
                "/api/sessions/s/messages?limit=100&order=latest&profile=work&offset=500&include_compacted=true"
            ])
    }

    @Test func archivedSessionsPageByServerWindowAndKeepProfileIdentity() async throws {
        let firstPage: [[String: Any]] = (0..<100).map {
            ["id": "session-\($0)", "profile": "work", "archived": true, "source": $0 == 99 ? "oneshot" : "gui"]
        }
        let livePin: [String: Any] = ["id": "live-pin", "profile": "work", "pinned": true, "archived": false]
        let client = HTTPEnvelopeRPCClient(responses: [
            ["sessions": firstPage + [livePin], "total": 101],
            ["sessions": [["id": "session-0", "profile": "personal", "archived": true]], "total": 101],
        ])
        let archive = try await HermesControlRPC(client: client).archivedSidebarSessions(scope: .allProfiles)
        #expect(
            client.requestedPaths == [
                "/api/profiles/sessions?profile=all&archived=only&order=recent&limit=100&offset=0",
                "/api/profiles/sessions?profile=all&archived=only&order=recent&limit=100&offset=100",
            ])
        #expect(!archive.isIncomplete)
        #expect(archive.sessions.count == 100)
        #expect(!archive.sessions.contains { ["live-pin", "session-99"].contains($0.id) })
        #expect(archive.sessions.filter { $0.id == "session-0" }.compactMap(\.profileID) == ["work", "personal"])
    }

    @Test func archivedSessionsRequireExplicitMembershipAndStayInRequestedProfile() async throws {
        let rows: [[String: Any]] = [
            ["id": "saved", "profile": "work", "archived": true],
            ["id": "hidden", "profile": "work", "hidden": true],
            ["id": "other", "profile": "personal", "archived": true],
            ["id": "untagged", "archived": true],
        ]
        let client = HTTPEnvelopeRPCClient(responses: [["sessions": rows, "total": 4]])
        let archive = try await HermesControlRPC(client: client).archivedSidebarSessions(scope: .profile("work"))
        let path = "/api/profiles/sessions?profile=work&archived=only&order=recent&limit=100&offset=0"
        #expect(client.requestedPaths == [path])
        #expect(archive.isIncomplete)
        #expect(archive.sessions.map(\.id) == ["saved"])
        #expect(archive.sessions.first?.profileID == "work")
    }

    @Test func archivedSessionsDistinguishEmptyPartialAndUnavailableReads() async throws {
        let empty = HTTPEnvelopeRPCClient(responses: [["sessions": [], "total": 0]])
        let partial = HTTPEnvelopeRPCClient(responses: [
            ["sessions": [["id": "saved", "profile": "work", "archived": true]], "total": 2]
        ])
        let unavailable = HTTPEnvelopeRPCClient(responses: [])
        let result = try await HermesControlRPC(client: empty).archivedSidebarSessions(scope: .allProfiles)
        #expect(result == SessionSidebarArchive(sessions: [], isIncomplete: false))
        let retained = try await HermesControlRPC(client: partial).archivedSidebarSessions(scope: .allProfiles)
        #expect(retained.isIncomplete)
        #expect(retained.sessions.map(\.id) == ["saved"])
        await #expect(throws: NSError.self) {
            try await HermesControlRPC(client: unavailable).archivedSidebarSessions(scope: .allProfiles)
        }
    }

    @Test func archivedSessionsDoNotCountLivePinsTowardsTheArchiveTotal() async throws {
        let livePin: [String: Any] = ["id": "live-pin", "profile": "work", "pinned": true, "archived": false]
        let client = HTTPEnvelopeRPCClient(responses: [["sessions": [livePin], "total": 1]])
        let archive = try await HermesControlRPC(client: client).archivedSidebarSessions(scope: .allProfiles)

        #expect(archive.sessions.isEmpty)
        #expect(archive.isIncomplete)
        #expect(client.requestedPaths.count == 1)
    }

    @Test func incompleteProfileIndexKeepsReadableSessionsWithWarning() async throws {
        let client = HTTPEnvelopeRPCClient(responses: [
            [
                "sessions": [["id": "readable", "profile": "personal"]], "total": 1,
                "errors": [["profile": "work"]],
            ]
        ])
        var ids: [String] = []
        let incomplete = try await HermesControlRPC(client: client).artifactSessions { page in
            ids.append(contentsOf: page.compactMap { $0["id"] as? String })
        }
        #expect(incomplete)
        #expect(ids == ["readable"])
    }

    @Test func earlyEndOfIndexKeepsEarlierPagesWithWarning() async throws {
        let client = HTTPEnvelopeRPCClient(responses: [
            ["sessions": [["id": "readable"]], "total": 2],
            ["sessions": [], "total": 2],
        ])
        var rowCount = 0
        let incomplete = try await HermesControlRPC(client: client).artifactSessions { rowCount += $0.count }
        #expect(incomplete)
        #expect(rowCount == 1)
    }

    @Test func failedLaterIndexPageKeepsEarlierPagesWithWarning() async throws {
        let client = HTTPEnvelopeRPCClient(responses: [["sessions": [["id": "readable"]], "total": 2]])
        var rowCount = 0
        let incomplete = try await HermesControlRPC(client: client).artifactSessions { rowCount += $0.count }
        #expect(incomplete)
        #expect(rowCount == 1)
        #expect(client.requestedPaths.count == 2)
    }
}
