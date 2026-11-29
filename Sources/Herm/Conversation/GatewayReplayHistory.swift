/// Recent live and replayed sequence numbers within one gateway epoch.
struct GatewayReplayHistory {
    private struct Session {
        var highest = 0
        var lastTouched: UInt64 = 0
        var seen: Set<Int> = []
        var sessionInfoSequence = -1

        mutating func accept(_ sequence: Int, stamp: UInt64) -> Int? {
            guard seen.insert(sequence).inserted else { return nil }
            let previous = highest
            highest = max(highest, sequence)
            lastTouched = stamp
            if seen.count > 1_024 {
                // Bound remembered duplicates, not valid arrivals. A pending
                // replay can deliver a frame below the live cursor's new window.
                let floor = max(0, highest - 512)
                seen = seen.filter { $0 >= floor }
                seen.insert(sequence)
            }
            return previous
        }
    }

    static let inactiveLimit = 128
    private var sessions: [String: Session] = [:]
    private var stamp: UInt64 = 0
    var count: Int { sessions.count }

    func highest(for id: String) -> Int? { sessions[id].flatMap { $0.seen.isEmpty ? nil : $0.highest } }

    mutating func accept(_ sequence: Int, for id: String) -> Int? {
        guard sequence >= 0 else { return nil }
        stamp &+= 1
        return sessions[id, default: Session()].accept(sequence, stamp: stamp)
    }

    mutating func acceptSessionInfo(_ sequence: Int, for id: String) -> Bool {
        guard sequence > (sessions[id]?.sessionInfoSequence ?? -1) else { return false }
        stamp &+= 1
        sessions[id, default: Session()].sessionInfoSequence = sequence
        sessions[id]?.lastTouched = stamp
        return true
    }

    /// Active, selected and recovering sessions keep their exact replay state.
    /// Old unopened sessions fetch canonical history if selected again.
    mutating func trimInactive(limit: Int = Self.inactiveLimit, isProtected: (String) -> Bool) {
        guard sessions.count > limit else { return }
        let idle = sessions.filter { !isProtected($0.key) }.sorted { $0.value.lastTouched > $1.value.lastTouched }
        for entry in idle.dropFirst(limit) { sessions[entry.key] = nil }
    }
}
