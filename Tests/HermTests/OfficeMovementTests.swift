import AppKit
import RealityKit
import Testing

@testable import Herm

struct OfficeMovementTests {
    @Test func cornersEaseIntoMirroredTurns() {
        let left = OfficeCorner(direction: [0, 0, 1], next: [-1, 0, 0])
        let right = OfficeCorner(direction: [0, 0, 1], next: [1, 0, 0])
        #expect(left.look(distance: 0) == -right.look(distance: 0))
        #expect(left.pace(distance: 0) < left.pace(distance: 0.5))
        #expect(left.pace(distance: 1) == 1)
        #expect(OfficeCorner(direction: .zero, next: [1, 0, 0]).pace(distance: 0) == 1)
    }

    @Test func turningOpensTheOutsideArmAndKeepsTheVisorLevel() {
        let left = OfficePreviewWalkPose(distance: 0, look: -0.7)
        let right = OfficePreviewWalkPose(distance: 0, look: 0.7)
        #expect(left.gaze < 0 && left.gaze == -right.gaze)
        #expect(left.sway > 0 && left.sway == -right.sway)
        #expect(left.headRoll * left.sway < 0)
        #expect(abs(left.headRoll) < abs(left.sway))
        #expect(left.rightReach > abs(left.leftReach))
        #expect(left.rightReach == -right.leftReach)
        #expect(left.leftReach == -right.rightReach)
    }

    @Test func pushOffAndBrakingChangeBalanceWithoutChangingTheStep() {
        let start = OfficePreviewWalkPose(distance: 0.2, amount: 0.5, acceleration: 2.2)
        let brake = OfficePreviewWalkPose(distance: 0.2, amount: 0.5, acceleration: -1.5)
        #expect(start.lean > 0 && brake.lean < 0)
        #expect(start.armLead > 0 && brake.armLead < 0)
        #expect(start.rightReach < brake.rightReach)
        #expect(start.legAngle == brake.legAngle)
        let stopped = OfficePreviewWalkPose(distance: 0.2, amount: 0, acceleration: -3.2, look: -0.7)
        #expect(stopped.lean == 0 && stopped.armLead == 0 && stopped.sway == 0)
        #expect(stopped.rightReach == -stopped.leftReach)
    }

    @Test func individualGaitsShareFootfallsButVarySwingAndBounce() {
        let distance = OfficePreviewWalkPose.strideLength / 4
        let easy = OfficePreviewWalkPose(distance: distance, seed: 0)
        let springy = OfficePreviewWalkPose(distance: distance, seed: 10)
        #expect(springy.legAngle == easy.legAngle)
        #expect(springy.leftLift == easy.leftLift)
        #expect(springy.bounce > easy.bounce)
        #expect(abs(springy.armAngle) > abs(easy.armAngle))
        #expect(abs(springy.sway) < abs(easy.sway))
    }

    @MainActor @Test func greetingsRespectTasksAndCooldown() {
        let free = OfficePreviewAgentPresentation(id: "worker", name: "Worker", tasks: [])
        #expect(OfficeGreeting.eligible(free, action: nil, now: 15, last: nil))
        #expect(!OfficeGreeting.eligible(free, action: .charging, now: 15, last: nil))
        #expect(!OfficeGreeting.eligible(free, action: nil, now: 15, last: 6))
        #expect(!OfficeGreeting.eligible(worker, action: nil, now: 15, last: nil))
        let reply = OfficeGreeting(peer: "peer", start: 1, replying: true)
        #expect(reply.elapsed(at: 1.3) < 0)
        #expect(reply.elapsed(at: 1.6) > 0)
    }

    @MainActor private var worker: OfficePreviewAgentPresentation {
        OfficePreviewAgentPresentation(
            id: "worker", name: "Worker", tasks: [],
            liveWork: BotLiveWork(profileID: "worker", sessionID: "session", status: .working))
    }

    @MainActor @Test func signalsFollowWorkAtTheDesk() throws {
        let suite = "OfficeMovementTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let view = OfficePreviewARView(frame: .zero)
        let coordinator = OfficePreviewSceneView.Coordinator(
            placementStore: OfficePlacementStore(defaults: defaults), onSelectAgent: { _ in })
        defer { coordinator.stop() }
        coordinator.showsAgents = true
        coordinator.install(in: view, agents: [worker], reduceMotion: true)
        let anchor = try #require(view.scene.anchors.first)
        let root = try #require(anchor.findEntity(named: "office-agent-worker"))
        let ring = try #require(root.findEntity(named: "work-ring"))
        #expect(ring.isEnabled)
        let lights = (0...22).compactMap {
            anchor.findEntity(named: "work-screen-\($0)")?.findEntity(named: "monitor-work-light")
        }
        #expect(lights.filter(\.isEnabled).count == 1)
        let free = OfficePreviewAgentPresentation(id: "worker", name: "Worker", tasks: [])
        coordinator.update(agents: [free], reduceMotion: true)
        #expect(!ring.isEnabled)
        #expect(lights.filter(\.isEnabled).isEmpty)
    }
}
