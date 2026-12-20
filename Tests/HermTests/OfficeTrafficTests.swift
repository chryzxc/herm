import Testing
import simd

@testable import Herm

struct OfficeTrafficTests {
    private func aisle() -> OfficePreviewLayout {
        var floor = OfficeDesignNavigation()
        floor.stations[.desk] = [Float(-4), 4].map {
            .init(position: [$0, 0, 0], approach: [$0, 0, 0], yaw: 0, seated: false)
        }
        floor.obstacles = [Float(-1), 1].map {
            .init(name: "partition", center: [0, $0], size: [2.2, 0.5])
        }
        var layout = OfficePreviewLayout()
        layout.authored = floor
        return layout
    }

    @Test func brakingKeepsOncomingWalkersApartAndAllowsEscape() {
        let right = SIMD3<Float>(1, 0, 0)
        var a = -right
        var b = right
        for _ in 0..<25 {
            a += right * min(0.06, max(0, OfficeTraffic.travelLimit(from: a, direction: right, peer: b) - 0.025))
            b -= right * min(0.06, max(0, OfficeTraffic.travelLimit(from: b, direction: -right, peer: a) - 0.025))
            #expect(!OfficeTraffic.overlaps(a, b))
        }
        #expect(simd_distance(a, b) < 0.85)
        let diagonal = simd_normalize(SIMD3<Float>(1, 0, 1))
        let limit = OfficeTraffic.travelLimit(from: .zero, direction: diagonal, peer: [1, 0, 1])
        #expect(abs(limit - 0.2 * Float(2).squareRoot()) < 0.0001)
        let close = right * 0.5
        #expect(OfficeTraffic.travelLimit(from: .zero, direction: right, peer: close) == 0)
        #expect(OfficeTraffic.travelLimit(from: .zero, direction: -right, peer: close).isInfinite)
        #expect(OfficeTraffic.travelLimit(from: .zero, direction: right, peer: [1, 0, 1]).isInfinite)
    }

    @Test func headOnWalkersCanPassAndResumeTheirOriginalRoutes() async throws {
        let layout = aisle()
        let peer = SIMD3<Float>(0.825, 0, 0)
        let start = OfficePreviewLayout.Node(slot: -1, index: 0, isStation: false, connectorPosition: peer)
        let left = layout.node(slot: 0, location: .desk)
        let right = layout.node(slot: 1, location: .desk)
        #expect(layout.route(from: start, to: left, avoiding: [.zero]).isEmpty)
        let steps = await layout.passingSteps(from: .zero, peer: peer, avoiding: [peer])
        #expect(steps.count == 2)
        var here = SIMD3<Float>.zero
        for step in steps {
            let point = layout.position(step)
            #expect(layout.isClear(from: here, to: point, avoiding: [peer]))
            here = point
        }
        let parked = try #require(steps.last)
        #expect(layout.route(from: start, to: left, avoiding: [here]).last == left)
        #expect(layout.route(from: parked, to: right, avoiding: [layout.position(left)]).last == right)
    }

    @Test func thirdBotBlocksRetreatSoOtherWalkerYields() async {
        let layout = aisle()
        let peer = SIMD3<Float>(0.825, 0, 0)
        let queue = SIMD3<Float>(-0.95, 0, 0)
        #expect(OfficeTraffic.shouldYield(id: "b", peer: "a", attempts: 1))
        #expect(!OfficeTraffic.shouldYield(id: "a", peer: "b", attempts: 1))
        let boxed = await layout.passingSteps(from: .zero, peer: peer, avoiding: [peer, queue])
        #expect(boxed.isEmpty)
        #expect(!OfficeTraffic.shouldYield(id: "b", peer: "a", attempts: 4))
        #expect(OfficeTraffic.shouldYield(id: "a", peer: "b", attempts: 4))
        let escape = await layout.passingSteps(from: peer, peer: .zero, avoiding: [.zero, queue])
        #expect(!escape.isEmpty)
    }

    @Test func overlappingStartCanMoveSidewaysWithoutCrossingAnyone() async throws {
        let layout = aisle()
        let here = SIMD3<Float>(-3, 0, 0)
        let peer = SIMD3<Float>(-2.45, 0, 0)
        let steps = await layout.passingSteps(from: here, peer: peer, avoiding: [peer])
        let point = layout.position(try #require(steps.first))
        #expect(point.x == here.x)
        #expect(!OfficeTraffic.overlaps(point, peer))
        #expect(layout.isClear(from: here, to: point))
    }
}
