import Combine
import Foundation
import Observation
import Testing
import os

@testable import Herm

@MainActor
struct GatewayInventoryRefreshTests {
    @Test func remoteAndBatterySyncBoundRepeatedReadsWithoutDelayingFirstChange() {
        let local = GatewaySyncPolicy(remote: false, conservingPower: false)
        #expect(local.inventoryInterval == 10)
        #expect(local.allProfilesInterval(native: true) == 30)
        #expect(local.allProfilesInterval(native: false) == 5)
        #expect(local.recentsDelay(sinceLastRead: .seconds(1)) == .seconds(2))
        for policy in [
            GatewaySyncPolicy(remote: true, conservingPower: false),
            GatewaySyncPolicy(remote: false, conservingPower: true),
            GatewaySyncPolicy(remote: true, conservingPower: true),
        ] {
            #expect(policy.inventoryInterval == 30)
            #expect(policy.allProfilesInterval(native: true) == 60)
            #expect(policy.allProfilesInterval(native: false) == 30)
            #expect(policy.recentsDelay(sinceLastRead: nil) == .seconds(2))
            #expect(policy.recentsDelay(sinceLastRead: .seconds(1)) == .seconds(7))
            #expect(policy.recentsDelay(sinceLastRead: .seconds(20)) == .seconds(2))
        }
    }

    @Test func tilesKeepIdenticalSessionIDsAndReadReceiptsOnTheirGateway() async throws {
        let fixture = try await makeFixture()
        defer { fixture.manager.stop() }
        let gateway = fixture.gateway
        let peer = fixture.peer
        let session = try #require(gateway.sessions.first)
        let params = ["session_id": session.id, "profile": session.profileID ?? "default"]
        let board = SessionDashboardBoardModel(gateway: gateway)
        let other = SessionDashboardBoardModel(gateway: peer)
        for owner in [gateway, peer] {
            owner.model.eventRouter.route(type: "message.start", params: params)
        }
        try await waitUntil {
            [board, other].allSatisfy {
                $0.visible.members(.working).contains { $0.session.scopedID == session.scopedID }
            }
        }
        #expect(board.board.remoteLive == [session.scopedID])
        gateway.model.eventRouter.route(type: "message.complete", params: params)
        try await waitUntil { board.visible.members(.review).contains { $0.session.scopedID == session.scopedID } }
        gateway.markRead([session])
        try await waitUntil { !board.board.rows.contains { $0.session.scopedID == session.scopedID } }
        #expect(other.visible.members(.working).contains { $0.session.scopedID == session.scopedID })
        #expect(peer.model.sidebarSessionSeenStore.seenAt(profileID: session.profileID, sessionID: session.id) == nil)
    }

    @Test func concurrentTurnChangesUpdateOnlyTheirRowsInALargeInventory() async throws {
        let fixture = try await makeFixture(additionalSessions: 3_500)
        defer { fixture.manager.stop() }
        let gateway = fixture.gateway
        let baseline = gateway.fullSessionProjectionCount
        let peerRows = fixture.peer.sessions
        let original = gateway.sessions
        let changedIDs = Set((0..<8).map { "fixture-\($0)" })
        for id in changedIDs {
            let params = ["session_id": id, "profile": "default"]
            gateway.model.eventRouter.route(type: "message.start", params: params)
        }
        #expect(Set(gateway.sessions.prefix(8).map(\.id)) == changedIDs)
        let runningRows = gateway.sessions.prefix(8).filter(\.isWorking)
        #expect(runningRows.count == 8)
        for id in changedIDs {
            let params = ["session_id": id, "profile": "default"]
            gateway.model.eventRouter.route(type: "message.complete", params: params)
        }
        #expect(gateway.fullSessionProjectionCount == baseline)
        #expect(gateway.sessions.prefix(8).allSatisfy { $0.hasUnreadUpdate && !$0.isWorking })
        #expect(Array(gateway.sessions.dropFirst(8)) == original.filter { !changedIDs.contains($0.id) })
        #expect(fixture.peer.sessions == peerRows)
    }

    @Test func livePeerWorkStaysScopedAndDoesNotPollOnStreamingEvents() async throws {
        let fixture = try await makeFixture()
        defer { fixture.manager.stop() }
        let gateway = fixture.gateway
        let peer = fixture.peer
        #expect(
            fixture.manager.notificationDecisionRuntime(
                gatewayID: gateway.id, instanceID: gateway.model.notificationInstanceID) === gateway.model)
        #expect(
            fixture.manager.notificationDecisionRuntime(
                gatewayID: peer.id, instanceID: gateway.model.notificationInstanceID) == nil)
        #expect(
            fixture.manager.notificationDecisionRuntime(
                gatewayID: nil, instanceID: gateway.model.notificationInstanceID) == nil)
        let policy = HermInterruptionCoordinator()
        let projection = GatewayNotchActivity()
        projection.start(registry: fixture.manager, interruptions: policy, announce: { _, _ in }, changed: {})
        let id = try #require(gateway.sessions.first?.id)
        let profile = try #require(gateway.sessions.first?.profileID)
        let start = ["session_id": id, "profile": profile]
        let baseline = fixture.rpc.reads
        let peerBaseline = fixture.peerRPC.reads
        gateway.model.eventRouter.route(type: "message.start", params: ["session_id": id])
        let workingWithoutProfile = gateway.activitySessions.contains { $0.isWorking }
        #expect(!workingWithoutProfile)
        gateway.model.eventRouter.route(type: "message.start", params: start)
        peer.model.eventRouter.route(type: "message.start", params: start)
        for _ in 0..<20 { gateway.model.eventRouter.route(type: "message.delta", params: start) }
        try await waitUntil { projection.tasks.filter { $0.phase == .working }.count == 2 }
        #expect(Set(projection.tasks.map(\.presentationID)).count == 2)
        #expect(Set(projection.tasks.map(\.botPresentationID)).count == 2)
        #expect(fixture.rpc.reads == baseline)
        #expect(fixture.peerRPC.reads == peerBaseline)

        gateway.model.eventRouter.route(type: "message.complete", params: start)
        try await waitUntil {
            projection.tasks.contains { $0.gatewayID == gateway.id && $0.phase == .finished }
        }
        let row = try #require(gateway.sessions.first { $0.id == id && $0.profileID == profile })
        #expect(row.hasUnreadUpdate)
        gateway.markRead([row])
        try await waitUntil { !projection.tasks.contains { $0.gatewayID == gateway.id && $0.phase == .finished } }
        gateway.model.isHermesConnected = false
        try await waitUntil {
            projection.anyConnected
                && projection.tasks.contains {
                    $0.gatewayID == peer.id && $0.isStatusCurrent && $0.phase == .working
                }
        }
    }

    @Test func newerIndexRetiresAnOlderCompletion() async throws {
        let fixture = try await makeFixture()
        defer { fixture.manager.stop() }
        let gateway = fixture.gateway
        let start = ["session_id": "same", "profile": "default"]
        gateway.model.eventRouter.route(type: "message.start", params: start)
        gateway.model.eventRouter.route(type: "message.complete", params: start)
        let completed = try #require(gateway.sessions.first { $0.profileID == "default" })
        #expect(completed.hasUnreadUpdate)

        fixture.rpc.updatedAt = try #require(completed.lastUpdatedAt).timeIntervalSince1970 + 1
        gateway.refresh()
        try await waitUntil { !gateway.isRefreshing }
        let refreshed = try #require(gateway.sessions.first { $0.profileID == "default" })
        #expect(!refreshed.hasUnreadUpdate)
        #expect(refreshed.lastUpdatedAt?.timeIntervalSince1970 == fixture.rpc.updatedAt)
    }

    @Test func completionBurstOnlyRefreshesTheAffectedList() async throws {
        let fixture = try await makeFixture()
        defer { fixture.manager.stop() }
        let (gateway, peer) = (fixture.gateway, fixture.peer)
        let (rpc, peerRPC) = (fixture.rpc, fixture.peerRPC)
        let shell = OSAllocatedUnfairLock(initialState: 0)
        let list = OSAllocatedUnfairLock(initialState: 0)
        let status = OSAllocatedUnfairLock(initialState: 0)
        let observation = fixture.manager.objectWillChange.sink { shell.withLock { $0 += 1 } }
        defer { observation.cancel() }
        withObservationTracking {
            _ = gateway.sessions
        } onChange: {
            list.withLock { $0 += 1 }
        }
        withObservationTracking {
            _ = gateway.issue
            _ = gateway.reachability
            _ = gateway.canStartChat
        } onChange: {
            status.withLock { $0 += 1 }
        }

        gateway.model.draft = "Unsaved remote draft"
        let selection = gateway.model.navigationSessionID
        let transcript = gateway.model.messages.map(\.id)
        let baseline = rpc.reads
        let otherBaseline = peerRPC.reads
        rpc.title = "Finished on SSH"
        for _ in 0..<12 {
            gateway.model.eventRouter.route(type: "message.complete", params: ["session_id": "same"])
            gateway.model.eventRouter.route(type: "sessions.changed", params: [:])
        }
        try await waitUntil { gateway.sessions.first?.title == "Finished on SSH" && !gateway.isRefreshing }
        // Include the Control Center's independent event window in the count.
        try await Task.sleep(for: .milliseconds(400))
        let burst = rpc.reads - baseline
        print(
            "Gateway burst (probe, recents, projects, active sessions, shell, list): \(burst), \(shell.withLock { $0 }), \(list.withLock { $0 })"
        )
        #expect(burst == .init(probe: 0, recents: 1, projects: 0))
        #expect(shell.withLock { $0 } == 0)
        #expect(list.withLock { $0 } == 1)
        #expect(status.withLock { $0 } == 0)
        #expect(peerRPC.reads == otherBaseline)
        #expect(gateway.model.navigationSessionID == selection)
        #expect(gateway.model.messages.map(\.id) == transcript)
        #expect(gateway.model.draft == "Unsaved remote draft")
        #expect(peer.sessions.first?.title == "Peer")
        #expect(peer.sessions.first?.modelName == "provider-two/model")
        #expect(gateway.sessions.first?.modelName == "provider-one/model")
        #expect(gateway.sessions.first?.scopedID == peer.sessions.first?.scopedID)
        #expect(gateway.sessions.last?.scopedID != gateway.sessions.first?.scopedID)

        let beforeProjects = rpc.reads
        rpc.project = "Moved project"
        gateway.model.eventRouter.route(type: "projects.changed", params: [:])
        try await waitUntil { gateway.projects.first?.name == "Moved project" }
        #expect(rpc.reads - beforeProjects == .init(probe: 0, recents: 0, projects: 1))
        #expect(shell.withLock { $0 } == 0)

        let beforeManual = rpc.reads
        gateway.refresh()
        try await waitUntil { !gateway.isRefreshing }
        #expect(rpc.reads - beforeManual == .init(probe: 1, recents: 1, projects: 1))
        #expect(status.withLock { $0 } == 0)

        gateway.model.isHermesConnected = false
        #expect(gateway.reachability == .unavailable)
        #expect(status.withLock { $0 } == 1)
        #expect(gateway.sessions.first?.title == "Finished on SSH")
        #expect(peer.reachability == .connected)
        #expect(shell.withLock { $0 } == 0)
        _ = try fixture.store.setEnabled(gateway.settings, enabled: false)
        #expect(shell.withLock { $0 } == 1)
        #expect(fixture.manager.workspace(gateway.id) == nil)
        #expect(fixture.manager.workspace(peer.id) === peer)
    }

    @Test func recentsWaitForOpeningHistoryAndRejectResultsFromTheOldConnection() async throws {
        let fixture = try await makeFixture()
        defer { fixture.manager.stop() }
        let (gateway, rpc) = (fixture.gateway, fixture.rpc)
        let cache = gateway.model.sessionTranscriptCache
        let baseline = rpc.reads
        cache.beginForegroundRead()
        rpc.title = "Before disconnect"
        gateway.model.eventRouter.route(type: "message.complete", params: [:])
        try await Task.sleep(for: .milliseconds(80))
        #expect(rpc.reads == baseline)
        rpc.suspendRecents = true
        cache.endForegroundRead()
        try await waitUntil { rpc.heldRecents != nil }
        defer { rpc.releaseRecents() }
        gateway.model.isHermesConnected = false
        #expect(gateway.sessions.first?.title == "SSH")
        rpc.title = "New connection"
        gateway.model.isHermesConnected = true
        try await waitUntil { !gateway.isRefreshing && gateway.sessions.first?.title == "New connection" }
        rpc.releaseRecents()
        try await Task.sleep(for: .milliseconds(100))
        #expect(gateway.sessions.first?.title == "New connection")
        #expect(fixture.peer.sessions.first?.title == "Peer")
    }

    @Test func disconnectedGatewayHidesCachedChatsUntilReconnectVerificationFinishes() async throws {
        let fixture = try await makeFixture()
        defer { fixture.manager.stop() }
        let (gateway, rpc) = (fixture.gateway, fixture.rpc)
        let cached = gateway.sessions
        let peerRows = fixture.peer.sidebarSessions
        try #require(!cached.isEmpty && !peerRows.isEmpty && !gateway.sidebarProjects.isEmpty)
        gateway.model.draft = "Keep my remote draft"

        gateway.model.isHermesConnected = false
        #expect(gateway.connectionStatusTitle == "Disconnected")
        #expect(gateway.sessions == cached)
        #expect(gateway.sidebarSessions.isEmpty)
        #expect(gateway.sidebarProjects.isEmpty)
        #expect(gateway.matchingSessions("SSH").isEmpty)
        #expect(fixture.peer.sidebarSessions == peerRows)

        rpc.title = "Fresh chat"
        rpc.project = "Fresh project"
        rpc.suspendProjects = true
        defer { rpc.releaseProjects() }
        gateway.model.isHermesConnected = true
        try await waitUntil { rpc.heldProjects != nil }
        #expect(gateway.sessions.first?.title == "Fresh chat")
        #expect(gateway.reachability == .reconnecting)
        #expect(gateway.sidebarSessions.isEmpty)
        #expect(gateway.sidebarProjects.isEmpty)
        #expect(gateway.matchingSessions("Fresh").isEmpty)
        #expect(!gateway.canStartChat)

        rpc.releaseProjects()
        try await waitUntil { gateway.reachability == .connected }
        #expect(gateway.sidebarSessions.first?.title == "Fresh chat")
        #expect(gateway.sidebarProjects.first?.name == "Fresh project")
        #expect(gateway.matchingSessions("Fresh").map(\.title) == ["Fresh chat"])
        #expect(gateway.model.draft == "Keep my remote draft")
        #expect(fixture.peer.sidebarSessions == peerRows)
    }

    @Test func projectResultsCannotLandAfterAProfileSwitch() async throws {
        let fixture = try await makeFixture()
        defer { fixture.manager.stop() }
        let (gateway, rpc) = (fixture.gateway, fixture.rpc)
        let baseline = rpc.reads
        rpc.suspendProjects = true
        rpc.project = "Old scope"
        gateway.model.eventRouter.route(type: "projects.changed", params: [:])
        try await waitUntil { rpc.heldProjects != nil }
        defer { rpc.releaseProjects() }
        let stale = OSAllocatedUnfairLock(initialState: 0)
        withObservationTracking {
            _ = gateway.projects
        } onChange: {
            stale.withLock { $0 += 1 }
        }
        gateway.model.sessionProfileID = "other"
        rpc.project = "New scope"
        rpc.suspendProjects = true
        rpc.releaseProjects()
        try await waitUntil { rpc.heldProjects != nil }
        #expect(gateway.projects.first?.name == "Initial project")
        #expect(stale.withLock { $0 } == 0)
        rpc.releaseProjects()
        try await waitUntil { gateway.projects.first?.name == "New scope" }
        #expect(stale.withLock { $0 } == 1)
        #expect(gateway.projects.first?.profileID == "other")
        #expect(rpc.reads - baseline == .init(probe: 0, recents: 0, projects: 2))
    }

    @Test func legacyBackstopCoalescesProjectsWithoutAnotherInventoryRead() async throws {
        let fixture = try await makeFixture(projectBackstopDelay: .milliseconds(150))
        defer { fixture.manager.stop() }
        let (gateway, rpc) = (fixture.gateway, fixture.rpc)
        let baseline = rpc.reads
        rpc.project = "Changed without a project event"
        for _ in 0..<12 {
            gateway.model.eventRouter.route(type: "sessions.changed", params: [:])
        }
        try await waitUntil { gateway.projects.first?.name == rpc.project }
        #expect(rpc.reads - baseline == .init(probe: 0, recents: 1, projects: 1))
    }

    @Test func removingAGatewayRejectsItsInFlightResultWithoutTouchingItsPeer() async throws {
        let fixture = try await makeFixture()
        defer { fixture.manager.stop() }
        let (gateway, rpc) = (fixture.gateway, fixture.rpc)
        let peerBaseline = fixture.peerRPC.reads
        rpc.title = "From removed gateway"
        rpc.suspendRecents = true
        gateway.model.eventRouter.route(type: "sessions.changed", params: [:])
        try await waitUntil { rpc.heldRecents != nil }
        defer { rpc.releaseRecents() }
        _ = try fixture.store.setEnabled(gateway.settings, enabled: false)
        rpc.releaseRecents()
        try await Task.sleep(for: .milliseconds(100))
        #expect(fixture.manager.workspace(gateway.id) == nil)
        #expect(gateway.sessions.first?.title == "SSH")
        #expect(fixture.manager.workspace(fixture.peer.id) === fixture.peer)
        #expect(fixture.peer.sessions.first?.title == "Peer")
        #expect(fixture.peerRPC.reads == peerBaseline)
    }

    private func makeFixture(projectBackstopDelay: Duration = .seconds(30), additionalSessions: Int = 0) async throws
        -> Fixture
    {
        let suite = "GatewayInventoryRefreshTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let store = GatewayConnectionStore(defaults: defaults, environment: [:])
        let ssh = try await store.saveAlongside(settings("SSH", host: "ssh.example"), token: "")
        let peer = try await store.saveAlongside(settings("Peer", host: "peer.example"), token: "")
        let rpc = InventoryClient(title: "SSH", model: "provider-one/model")
        rpc.additionalSessions = additionalSessions
        let peerRPC = InventoryClient(title: "Peer", model: "provider-two/model")
        let manager = GatewayWorkspaces { settings in
            let workspace = SecondaryGatewayWorkspace(
                settings: settings, client: settings.id == ssh.id ? rpc : peerRPC,
                refreshDelay: .milliseconds(25), projectBackstopDelay: projectBackstopDelay)
            workspace.model.isHermesConnected = true
            return workspace
        }
        manager.start(store: store)
        let gateway = try #require(manager.workspace(ssh.id))
        let other = try #require(manager.workspace(peer.id))
        try await waitUntil { !gateway.isRefreshing && !other.isRefreshing }
        return Fixture(
            store: store, manager: manager, gateway: gateway, peer: other, rpc: rpc, peerRPC: peerRPC)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition())
    }

    private func settings(_ name: String, host: String) -> GatewayConnectionSettings {
        var settings = GatewayConnectionSettings()
        settings.name = name
        settings.mode = .ssh
        settings.sshHost = host
        settings.sshUser = "developer"
        return settings
    }

    private struct Fixture {
        let store: GatewayConnectionStore
        let manager: GatewayWorkspaces
        let gateway: SecondaryGatewayWorkspace
        let peer: SecondaryGatewayWorkspace
        let rpc: InventoryClient
        let peerRPC: InventoryClient
    }
}

@MainActor
private final class InventoryClient: HermesRPCClientProtocol {
    struct Reads: Equatable, CustomStringConvertible {
        var probe = 0
        var recents = 0
        var projects = 0
        var activeSessions = 0
        var description: String { "\(probe), \(recents), \(projects), \(activeSessions)" }

        static func - (left: Self, right: Self) -> Self {
            .init(
                probe: left.probe - right.probe, recents: left.recents - right.recents,
                projects: left.projects - right.projects, activeSessions: left.activeSessions - right.activeSessions)
        }
    }

    var onEvent: ((String, [String: Any]) -> Void)?
    var title: String
    let model: String
    var updatedAt: TimeInterval = 200
    var project = "Initial project"
    var additionalSessions = 0
    var suspendRecents = false
    var suspendProjects = false
    private(set) var reads = Reads()
    private(set) var heldRecents: CheckedContinuation<Void, Never>?
    private(set) var heldProjects: CheckedContinuation<Void, Never>?

    init(title: String, model: String) {
        self.title = title
        self.model = model
    }
    func connect() async throws {}
    func close() {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        switch method {
        case "session.list":
            if params["limit"] as? Int == 1 { reads.probe += 1 }
            return ["sessions": [[String: Any]]()]
        case "session.active_list":
            reads.activeSessions += 1
            return ["sessions": [[String: Any]]()]
        case "projects.tree":
            reads.projects += 1
            let result = ["projects": [["id": "project", "name": project]]]
            if suspendProjects {
                suspendProjects = false
                await withCheckedContinuation { heldProjects = $0 }
            }
            return result
        default:
            return [:]
        }
    }

    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        guard path.hasPrefix("/api/profiles/sessions/sidebar?") else { return [:] }
        reads.recents += 1
        let extra: [[String: Any]] = (0..<additionalSessions).map { index in
            [
                "id": "fixture-\(index)", "profile": "default", "title": "Session \(index)",
                "message_count": 1, "updated_at": 100,
            ]
        }
        let result: [String: Any] = [
            "recents": [
                "sessions": [
                    [
                        "id": "same", "profile": "default", "title": title, "model": model, "message_count": 1,
                        "updated_at": updatedAt,
                    ],
                    [
                        "id": "same", "profile": "other", "title": "Other profile", "message_count": 1,
                        "updated_at": 100,
                    ],
                ] + extra
            ]
        ]
        if suspendRecents {
            suspendRecents = false
            await withCheckedContinuation { heldRecents = $0 }
        }
        return result
    }

    func sendHTTP(_ method: String, path: String, body: [String: Any]) async throws -> [String: Any] { [:] }

    func releaseRecents() {
        heldRecents?.resume()
        heldRecents = nil
    }

    func releaseProjects() {
        heldProjects?.resume()
        heldProjects = nil
    }
}
