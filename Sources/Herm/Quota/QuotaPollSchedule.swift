import Foundation

/// One per Control Center. Only absence and deadlines survive a refresh.
struct QuotaPollSchedule {
    static let pageChoices = [0, 1, 5, 15]

    static func pageMinutes(_ stored: Int) -> Int {
        pageChoices.contains(stored) ? stored : 0
    }

    static func pageInterval(minutes: Int, visible: Bool) -> Duration? {
        let selected = pageMinutes(minutes)
        guard visible, selected > 0 else { return nil }
        return .seconds(selected * 60)
    }

    struct Scope: Equatable {
        let binding: UInt64
        let client: ObjectIdentifier?
        let profile: String?
        let local: Bool
    }

    struct Request: Equatable {
        let scope: Scope
        let readers: Set<String>?
        let scheduled: Bool
    }

    private var scope: Scope?
    private var active: (request: Request, generation: UUID)?
    private var retries: [String: (delay: Duration, deadline: ContinuousClock.Instant)] = [:]

    mutating func begin(_ request: Request, current: UUID, generation: UUID) -> Bool {
        if let active, active.generation == current, active.request.scope == request.scope {
            if request.scheduled || active.request == request { return false }
        }
        if scope != request.scope {
            retries.removeAll()
            scope = request.scope
        }
        active = (request, generation)
        return true
    }

    mutating func finish(_ generation: UUID) {
        if active?.generation == generation { active = nil }
    }

    func deferredReaders(now: ContinuousClock.Instant = .now) -> Set<String> {
        guard active?.request.scheduled == true, active?.request.readers == nil else { return [] }
        return Set(retries.compactMap { now < $0.value.deadline ? $0.key : nil })
    }

    mutating func record(_ id: String, absent: Bool, now: ContinuousClock.Instant = .now) {
        guard absent else {
            retries[id] = nil
            return
        }
        let delay = min(.seconds(300), (retries[id]?.delay ?? .seconds(30)) * 2)
        retries[id] = (delay, now + delay)
    }
}
