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
