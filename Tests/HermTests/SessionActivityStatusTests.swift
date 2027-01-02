import Combine
import Foundation
import Testing

@testable import Herm

@MainActor
private final class SessionActivityStatusRPCClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?

    func connect() async throws {}
    func close() {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        if method == "session.interrupt" { return ["status": "interrupted"] }
        if method == "session.resume" {
            let stored = params["session_id"] as? String ?? ""
            return ["session_id": "runtime-\(stored)", "session_key": stored, "messages": []]
        }
        throw HermesGateway.GatewayError.malformedResponse
    }

    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        throw HermesGateway.GatewayError.malformedResponse
    }
}

@MainActor
struct SessionActivityStatusTests {
    @Test(arguments: ["tool.call", "reasoning.delta"])
    func runningSessionKeepsSidebarAndNotchStatusAfterSwitch(event: String) async throws {
        let suite = "SessionActivityStatusTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DockModel(defaults: defaults, rpcClient: SessionActivityStatusRPCClient())
        defer { model.delegationMonitoringTask?.cancel() }
        let first = session("a")
        let second = session("b")
        model.sessions = [first, second]
        #expect(await model.resumeSession(first, reportFailure: true))
        #expect(model.sessionID == "runtime-a")
        #expect(model.rowSessionID("runtime-a") == "a")

        // Reattachment can begin mid-turn, without replaying message.start.
        model.receiveGatewayEvent(
            event,
            params: [
                "session_id": "runtime-a",
                "payload": ["name": "terminal", "args": ["command": "pwd"], "delta": "Thinking"],
            ])
        #expect(model.status == .working)
        #expect(status(for: try #require(model.sessions.first), model: model) == .working)

        #expect(await model.resumeSession(second, reportFailure: true))
        #expect(model.navigationSessionID == "b")
        #expect(model.status == .idle)
        let background = try #require(model.sessions.first { $0.id == "a" })
        #expect(background.isWorking)
        #expect(status(for: background, model: model) == .working)
        let tasks = EdgeNotchTask.build(
            current: nil, sessions: model.sessions, currentSessionIDs: model.currentSessionIDs, isOnline: true)
        #expect(tasks.first { $0.id == "a" }?.phase == .working)
        #expect(!tasks.contains { $0.id == "b" })

        model.receiveGatewayEvent("message.complete", params: ["session_id": "runtime-a", "payload": [:]])
        let completed = try #require(model.sessions.first { $0.id == "a" })
        #expect(!completed.isWorking)
        #expect(completed.hasUnreadUpdate)
        #expect(model.navigationSessionID == "b")
        #expect(model.status == .idle)
        model.receiveGatewayEvent(event, params: ["session_id": "runtime-a", "payload": [:]])
        #expect(model.sessions.first { $0.id == "a" }?.isWorking == true)
        #expect(model.status == .idle)
        model.receiveGatewayEvent("error", params: ["session_id": "runtime-a", "payload": [:]])
        #expect(model.sessions.first { $0.id == "a" }?.isWorking == false)
        let ended = EdgeNotchTask.build(
            current: nil, sessions: model.sessions, currentSessionIDs: model.currentSessionIDs, isOnline: true)
        #expect(ended.first { $0.id == "a" }?.phase != .working)
        await model.sessionLoadTask?.value
    }

    @Test(arguments: ["tool.call", "reasoning.delta"])
    func stoppedBackgroundTailDoesNotRestoreActivity(event: String) async throws {
        let suite = "SessionActivityStatusTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DockModel(defaults: defaults, rpcClient: SessionActivityStatusRPCClient())
        defer { model.delegationMonitoringTask?.cancel() }
        let first = session("a")
        let second = session("b")
        model.sessions = [first, second]
        model.pinnedSessions = [first]
        #expect(await model.resumeSession(first, reportFailure: true))
        model.receiveGatewayEvent("message.start", params: ["session_id": "runtime-a", "payload": [:]])
        await model.stop()?.value
        let stop = try #require(model.sessionStopAttempts[model.composerDraftKey])
        #expect(stop.outcome == .accepted && stop.tailPending)
        #expect(model.composerDraftKey.sessionID == "a")
        #expect(model.rowSessionID("runtime-a") == "a")
        #expect(model.sessions.first { $0.id == "a" }?.isWorking == false)
        #expect(model.pinnedSessions.first?.isWorking == false)
        #expect(await model.resumeSession(second, reportFailure: true))
        #expect(!model.isDiscardingStoppedTurn)
        model.receiveGatewayEvent(event, params: ["session_id": "runtime-a", "payload": [:]])
        let row = try #require(model.sessions.first { $0.id == "a" })
        #expect(!row.isWorking)
        #expect(model.pinnedSessions.first?.isWorking == false)
        #expect(status(for: row, model: model) != .working)
        let tasks = EdgeNotchTask.build(
            current: nil, sessions: model.sessions, currentSessionIDs: model.currentSessionIDs, isOnline: true)
        #expect(tasks.first { $0.id == "a" }?.phase != .working)
        #expect(model.status == .idle)
        model.receiveGatewayEvent("message.start", params: ["session_id": "runtime-a", "payload": [:]])
        #expect(model.sessions.first { $0.id == "a" }?.isWorking == true)
        #expect(model.pinnedSessions.first?.isWorking == true)
        await model.sessionLoadTask?.value
    }

    @Test func unscopedAndDefaultCopiesShareAnOwner() throws {
        let suite = "SessionActivityStatusTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DockModel(defaults: defaults, rpcClient: SessionActivityStatusRPCClient())
        model.pinnedSessions = [session("a")]
        model.allBotSessionsState = .ready([
            HermesSession(
                id: "a", profileID: "default", title: "A", preview: "", startedAt: nil, messageCount: 1,
                source: "test")
        ])
        #expect(model.sessionProfiles("a").count == 1)
        model.receiveGatewayEvent("message.start", params: ["session_id": "a", "payload": [:]])
        #expect(model.pinnedSessions.first?.isWorking == true)
        if case .ready(let rows) = model.allBotSessionsState {
            #expect(rows.first?.isWorking == true)
        } else {
            Issue.record("Expected the scanned session")
        }
        model.receiveGatewayEvent("message.complete", params: ["session_id": "a", "profile": "default"])
        #expect(model.pinnedSessions.first?.isWorking == false)
        model.receiveGatewayEvent("message.start", params: ["session_id": "a", "profile": "default"])
        model.allBotSessionsState = .ready([
            HermesSession(
                id: "a", profileID: "other", title: "A", preview: "", startedAt: nil, messageCount: 1,
                source: "test")
        ])
        #expect(model.sessionProfiles("a").count == 2)
        model.receiveGatewayEvent("message.complete", params: ["session_id": "a", "payload": [:]])
        #expect(model.pinnedSessions.first?.isWorking == true)
    }

    @Test func pinnedOnlyActivity() throws {
        let suite = "SessionActivityStatusTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DockModel(defaults: defaults, rpcClient: SessionActivityStatusRPCClient())
        model.pinnedSessions = [session("a")]
        model.receiveGatewayEvent("message.start", params: ["session_id": "a", "payload": [:]])
        #expect(model.pinnedSessions.first?.isWorking == true)
        model.receiveGatewayEvent("message.complete", params: ["session_id": "a", "payload": [:]])
        #expect(model.pinnedSessions.first?.isWorking == false)
        #expect(model.pinnedSessions.first?.hasUnreadUpdate == true)
    }

    @Test func stoppedTailAndRepeatedEventsDoNotRepublishActivity() throws {
        let suite = "SessionActivityStatusTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DockModel(defaults: defaults, initialSessionID: "a", rpcClient: SessionActivityStatusRPCClient())
        model.sessions = [session("a"), session("b")]
        model.isDiscardingStoppedTurn = true
        model.receiveGatewayEvent("tool.call", params: ["session_id": "a", "payload": [:]])
        #expect(model.sessions.first?.isWorking == false)
        model.receiveGatewayEvent("tool.call", params: ["session_id": "b", "payload": [:]])
        #expect(model.sessions.last?.isWorking == true)
        var publications = 0
        let subscription = model.objectWillChange.sink { publications += 1 }
        model.receiveGatewayEvent("tool.call", params: ["session_id": "b", "payload": [:]])
        #expect(publications == 0)
        withExtendedLifetime(subscription) {}
    }

    @Test func backgroundTurnsPublishRecencyAndActivityTogether() throws {
        let suite = "SessionActivityStatusTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DockModel(
            defaults: defaults, initialSessionID: "selected", loadArchives: false,
            rpcClient: SessionActivityStatusRPCClient(), refreshesSessionIndexFromEvents: false)
        defer { model.shutdown() }
        model.sessions = [session("selected"), session("background")]
        model.storageIDsByRuntimeID["runtime"] = "background"
        var updates: [HermesSession] = []
        let subscription = model.$sessions.dropFirst().sink { updates.append($0[1]) }
        defer { subscription.cancel() }

        func send(_ type: String, at time: Int) {
            model.receiveGatewayEvent(type, params: ["session_id": "runtime", "timestamp": time])
        }
        send("message.start", at: 100)
        send("reasoning.delta", at: 105)
        send("message.complete", at: 110)
        send("message.start", at: 108)
        send("sessions.changed", at: 120)

        #expect(updates.map(\.isWorking) == [true, false, true, true])
        #expect(updates.map(\.hasUnreadUpdate) == [false, true, true, true])
        #expect(updates.map { $0.updatedAt?.timeIntervalSince1970 } == [100, 110, 110, 120])
        #expect(model.sessions.first == session("selected"))
    }

    @Test func gatewayLifecycleUpdatesPinnedCopiesWithoutWaitingForAPoll() async throws {
        let suite = "SessionActivityStatusTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DockModel(defaults: defaults, rpcClient: SessionActivityStatusRPCClient())
        model.sessions = [session("a"), session("b")]
        model.pinnedSessions = [session("a")]
        model.storageIDsByRuntimeID["runtime-a"] = "a"
        model.receiveGatewayEvent("message.start", params: ["session_id": "runtime-a", "payload": [:]])
        #expect(model.sessions.first?.isWorking == true)
        #expect(model.pinnedSessions.first?.isWorking == true)
        model.receiveGatewayEvent("message.complete", params: ["session_id": "runtime-a", "payload": [:]])
        #expect(model.sessions.first?.isWorking == false)
        #expect(model.pinnedSessions.first?.isWorking == false)
        #expect(model.pinnedSessions.first?.hasUnreadUpdate == true)
        await model.sessionLoadTask?.value
    }

    @Test func cachedBackgroundRuntimeUpdatesItsStoredRow() throws {
        let suite = "SessionActivityStatusTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DockModel(defaults: defaults, rpcClient: SessionActivityStatusRPCClient())
        model.profileScopeID = "other"
        model.quickSessionOwners["runtime-a"] = QuickDestination(profileID: "default", sessionID: "a")
        model.storageIDsByRuntimeID["runtime-a"] = "a"
        model.pinnedSessions = [
            HermesSession(
                id: "a", profileID: "default", title: "A", preview: "", startedAt: nil, messageCount: 0, source: "test")
        ]
        model.receiveGatewayEvent("message.start", params: ["session_id": "runtime-a"])
        #expect(model.pinnedSessions.first?.isWorking == true)
        model.receiveGatewayEvent("message.complete", params: ["session_id": "runtime-a"])
        #expect(model.pinnedSessions.first?.isWorking == false)
        #expect(model.pinnedSessions.first?.hasUnreadUpdate == true)
    }

    @Test func explicitOwnerDoesNotFollowAnotherProfilesAlias() throws {
        let suite = "SessionActivityStatusTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DockModel(defaults: defaults, rpcClient: SessionActivityStatusRPCClient())
        model.quickSessionOwners["shared"] = QuickDestination(profileID: "other", sessionID: "stored")
        model.storageIDsByRuntimeID["shared"] = "stored"
        model.pinnedSessions = [
            HermesSession(
                id: "shared", profileID: "default", title: "A", preview: "", startedAt: nil, messageCount: 0,
                source: "test"),
            HermesSession(
                id: "stored", profileID: "default", title: "B", preview: "", startedAt: nil, messageCount: 0,
                source: "test"),
        ]
        model.receiveGatewayEvent("message.start", params: ["session_id": "shared", "profile": "default"])
        #expect(model.pinnedSessions[0].isWorking)
        #expect(!model.pinnedSessions[1].isWorking)
    }

    @Test(arguments: ["/repos/Alpha", "tmp"])
    func projectSummaryKeepsAuthoritativeActivity(name: String) throws {
        let suite = "SessionActivityStatusTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = SessionActivityStatusRPCClient()
        let model = DockModel(defaults: defaults, rpcClient: client)
        model.sessions = [
            HermesSession(
                id: "a", title: "A", preview: "", startedAt: nil, messageCount: 1,
                source: "test", isWorking: true, hasUnreadUpdate: true),
            HermesSession(
                id: "b", title: "B", preview: "", startedAt: nil, messageCount: 1,
                source: "test", hasUnreadUpdate: true),
        ]
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        var inputs = SessionNavSidebarSnapshot.inputs(model: model, control: control)
        inputs.projects = [
            ProjectSummary(
                id: "p1", name: name, repoCount: 1, sessionCount: 3, sessionIDs: ["a", "b", "c"],
                preview: nil, isActive: false)
        ]
        inputs.projectSessionsByProjectID = [
            "p1": [
                SessionSummary(id: "a", title: "A", state: "completed", preview: nil),
                SessionSummary(id: "b", title: "B", state: "working", preview: nil),
                SessionSummary(id: "c", title: "C", state: "working", preview: nil),
            ]
        ]
        let snapshot = SessionNavSidebarSnapshot(inputs: inputs)
        let row = try #require(snapshot.conversations.first { $0.id == "a" })
        #expect(row.isWorking)
        #expect(row.hasUnreadUpdate)
        #expect(status(for: row, model: model) == .working)
        let completed = try #require(snapshot.conversations.first { $0.id == "b" })
        #expect(!completed.isWorking && completed.hasUnreadUpdate)
        let summaryOnly = try #require(snapshot.conversations.first { $0.id == "c" })
        #expect(!summaryOnly.isWorking && !summaryOnly.hasUnreadUpdate)
    }

    private func session(_ id: String) -> HermesSession {
        HermesSession(id: id, title: id, preview: "", startedAt: nil, messageCount: 0, source: "test")
    }

    private func status(for session: HermesSession, model: DockModel) -> SidebarSessionStatus {
        SidebarSessionStatusResolver.resolve(
            session: session, summary: nil, activeSessionID: model.navigationSessionID,
            activeStatus: model.status, attention: nil, seenAt: nil, isProfileBaselined: false)
    }
}
