/// Recent live and replayed sequence numbers within one gateway epoch.
struct GatewayReplayHistory {
    private struct Session {
        var epoch: String? = nil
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
    func epoch(for id: String) -> String? { sessions[id]?.epoch }

    mutating func accept(_ sequence: Int, for id: String, epoch: String? = nil) -> Int? {
        guard sequence >= 0 else { return nil }
        if let epoch, !epoch.isEmpty, epoch != sessions[id]?.epoch {
            // A canonical relay publishes a per-session epoch. Its sequence can restart
            // without invalidating any other session's replay window.
            sessions[id] = Session(epoch: epoch)
        }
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

/// Checkpoints for profile-bound sockets. Only the authenticated transport may
/// admit an origin; event payloads must never supply these identity fields.
struct ScopedGatewayReplayHistory {
    struct Origin: Equatable {
        let profileID: String
        let instanceID: String
        let authorityEpoch: Int
        let parentGeneration: UInt64
        let generation: UInt64
    }

    struct Checkpoint {
        fileprivate let origin: Origin
        fileprivate let sessionID: String
        fileprivate let revision: UInt64
    }

    private struct Scope {
        let origin: Origin
        var active = true
        var epoch: String?
        var history = GatewayReplayHistory()
        var revisions: [String: UInt64] = [:]
    }

    private var scopes: [String: Scope] = [:]

    mutating func admit(_ origin: Origin) {
        guard !origin.profileID.isEmpty, !origin.instanceID.isEmpty, origin.authorityEpoch > 0 else { return }
        if let current = scopes[origin.profileID]?.origin {
            if current == origin { return }
            guard
                origin.parentGeneration > current.parentGeneration
                    || (origin.parentGeneration == current.parentGeneration && origin.generation > current.generation)
            else { return }
        }
        scopes[origin.profileID] = Scope(origin: origin)
    }

    mutating func retire(_ origin: Origin) {
        if scopes[origin.profileID]?.origin == origin { scopes[origin.profileID]?.active = false }
    }

    mutating func accept(_ sequence: Int, sessionID: String, origin: Origin, epoch: String) -> Int? {
        guard !sessionID.isEmpty, !epoch.isEmpty, var scope = scopes[origin.profileID],
            scope.active, scope.origin == origin, scope.epoch == nil || scope.epoch == epoch
        else { return nil }
        scope.epoch = epoch
        guard let previous = scope.history.accept(sequence, for: sessionID) else { return nil }
        scope.revisions[sessionID, default: 0] &+= 1
        scopes[origin.profileID] = scope
        return previous
    }

    func checkpoint(sessionID: String, origin: Origin) -> Checkpoint? {
        guard !sessionID.isEmpty, let scope = scopes[origin.profileID], scope.active, scope.origin == origin else {
            return nil
        }
        return Checkpoint(origin: origin, sessionID: sessionID, revision: scope.revisions[sessionID, default: 0])
    }

    mutating func commit(_ checkpoint: Checkpoint, epoch: String, sequence: Int) -> Bool {
        guard !epoch.isEmpty, sequence >= 0, var scope = scopes[checkpoint.origin.profileID],
            scope.active, scope.origin == checkpoint.origin,
            scope.revisions[checkpoint.sessionID, default: 0] == checkpoint.revision,
            scope.epoch == nil || scope.epoch == epoch,
            sequence >= (scope.history.highest(for: checkpoint.sessionID) ?? 0)
        else { return false }
        scope.epoch = epoch
        _ = scope.history.accept(sequence, for: checkpoint.sessionID)
        scope.revisions[checkpoint.sessionID, default: 0] &+= 1
        scopes[checkpoint.origin.profileID] = scope
        return true
    }

    func highest(sessionID: String, origin: Origin) -> Int? {
        guard let scope = scopes[origin.profileID], scope.active, scope.origin == origin else { return nil }
        return scope.history.highest(for: sessionID)
    }
}
