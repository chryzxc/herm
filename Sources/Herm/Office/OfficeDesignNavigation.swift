import Foundation

/// Navigation captured from the same authored furniture and walls that are rendered.
struct OfficeDesignNavigation {
    enum LeisureAction {
        case coffee, arcade, reading, strolling, socializing, charging, tinkering, browsing, mail, snack

        /// The idle bubble's line for a bot that has arrived at this spot.
        var activityLabel: String {
            switch self {
            case .mail: "Sorting mail"
            case .snack: "Getting a snack"
            case .coffee: "Getting coffee"
            case .arcade: "Playing arcade"
            case .reading: "Reading"
            case .strolling: "Stretching legs"
            case .socializing: "Chatting"
            case .charging: "Recharging"
            case .tinkering: "Tinkering"
            case .browsing: "Looking around"
            }
        }
    }
    struct LeisureSpot {
        let station: Station
        let action: LeisureAction
        var isOutdoor = false
    }
    struct Station {
        let position: SIMD3<Float>
        let approach: SIMD3<Float>
        let yaw: Float
        var seated = true
    }
    var stations: [OfficePreviewLocation: [Station]] = [:]
    var standingDesks: [Station] = []
    var obstacles: [OfficePreviewLayout.Footprint] = []
    var front: Float = 18
    var minX: Float = -19
    var maxX: Float = 23
    var back: Float = -16
    var leisureSpots: [LeisureSpot] = []
    /// Named room floors for the minimap and heatmap, named without the "-floor" suffix.
    var rooms: [OfficePreviewLayout.Footprint] = []

    func station(slot: Int, location: OfficePreviewLocation) -> Station {
        if let candidates = stations[location], candidates.indices.contains(slot) { return candidates[slot] }
        let desks = stations[.desk] ?? []
        if desks.indices.contains(slot) { return desks[slot] }
        let index = slot - desks.count
        if standingDesks.indices.contains(index) { return standingDesks[index] }
        // Incomplete layouts and obsolete slots must still resolve inside the hall.
        return Station(position: .zero, approach: .zero, yaw: 0, seated: false)
    }
}
