import Foundation
import simd

/// Turn the head before the body reaches a bend. The feet stay on the routed segment.
struct OfficeCorner {
    let angle: Float

    init(direction: SIMD3<Float>, next: SIMD3<Float>) {
        let a = SIMD2(direction.x, direction.z)
        let b = SIMD2(next.x, next.z)
        guard simd_length_squared(a) > 0.0001, simd_length_squared(b) > 0.0001 else {
            angle = 0
            return
        }
        angle = atan2(a.y * b.x - a.x * b.y, simd_dot(a, b))
    }

    func look(distance: Float) -> Float {
        let t = min(1, max(0, 1 - distance / 0.95))
        return min(0.72, max(-0.72, angle)) * t * t * (3 - 2 * t)
    }

    func pace(distance: Float) -> Float {
        1 - abs(look(distance: distance)) * 0.45
    }
}

/// A short exchange between free colleagues. Keep the timing on the simulation clock.
struct OfficeGreeting {
    let peer: String
    let start: TimeInterval
    let replying: Bool

    func elapsed(at time: TimeInterval) -> TimeInterval {
        time - start - (replying ? 0.48 : 0)
    }

    static func eligible(
        _ agent: OfficePreviewAgentPresentation, action: OfficeDesignNavigation.LeisureAction?,
        now: TimeInterval, last: TimeInterval?
    ) -> Bool {
        guard agent.hasNoPendingTasks, now - (last ?? -.infinity) > 12 else { return false }
        switch action {
        case .charging, .socializing, .arcade, .tinkering, .mail, .snack: return false
        default: return true
        }
    }
}

/// Use the same personal space for route planning and movement between frames.
enum OfficeTraffic {
    static let clearance: Float = 0.8

    static func overlaps(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Bool {
        abs(a.x - b.x) < clearance && abs(a.z - b.z) < clearance
    }

    /// Distance along a unit heading before entering a colleague's space.
    /// A bot already too close must still be able to move away or sideways.
    static func travelLimit(from here: SIMD3<Float>, direction: SIMD3<Float>, peer: SIMD3<Float>) -> Float {
        let delta = peer - here
        // Intersect the ray with the same square used by the grid planner.
        // Both axis intervals must overlap in front of the walker.
        if overlaps(here, peer) {
            return simd_dot(delta, direction) > 0.0001 ? 0 : .infinity
        }
        var enter: Float = 0
        var exit = Float.infinity
        for axis in [0, 2] {
            let velocity = direction[axis]
            if abs(velocity) < 0.0001 {
                if abs(delta[axis]) >= clearance { return .infinity }
                continue
            }
            let first = (delta[axis] - clearance) / velocity
            let last = (delta[axis] + clearance) / velocity
            enter = max(enter, min(first, last))
            exit = min(exit, max(first, last))
            if exit <= enter { return .infinity }
        }
        return enter
    }

    /// One walker yields first. Give the other a turn if the first is boxed in.
    static func shouldYield(id: String, peer: String, attempts: Int) -> Bool {
        attempts > 0 && ((id > peer) != attempts.isMultiple(of: 4))
    }
}

extension OfficePreviewLayout {
    /// Find a passing place without requiring the starting point to be clear
    /// of other bots. Every segment must still clear walls and furniture.
    func passingSteps(from start: SIMD3<Float>, peer: SIMD3<Float>, avoiding occupied: [SIMD3<Float>]) async -> [Node] {
        guard isWalkable(start) else { return [] }
        let delta = peer - start
        let forward = simd_length_squared(delta) > 0.0001 ? simd_normalize(delta) : SIMD3<Float>(0, 0, 1)
        let side = SIMD3<Float>(forward.z, 0, -forward.x)
        func clear(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Bool {
            let length = simd_distance(a, b)
            guard length > 0 else { return true }
            let direction = (b - a) / length
            return isClear(from: a, to: b)
                && !occupied.contains {
                    OfficeTraffic.travelLimit(from: a, direction: direction, peer: $0) < length
                }
        }
        func waypoint(_ p: SIMD3<Float>) -> Node {
            Node(slot: -1, index: 0, isStation: false, connectorPosition: p)
        }
        var retreat: [Node] = []
        for step in 0...8 {
            let back = start - forward * (Float(step) * 0.5)
            guard !Task.isCancelled, clear(start, back) else { break }
            let path = step == 0 ? [] : [waypoint(back)]
            if step == 2 { retreat = path }
            for offset: Float in [1.25, -1.25, 1, -1] {
                let point = back + side * offset
                if clear(back, point) { return path + [waypoint(point)] }
            }
        }
        return retreat
    }
}
