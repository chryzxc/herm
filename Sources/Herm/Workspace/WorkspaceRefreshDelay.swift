/// Keep the first follow-up prompt, then back off only while the source is unchanged.
struct WorkspaceRefreshDelay {
    private let seconds: Int
    private let maximum: Int
    private var current: Int

    init(seconds: Int, maximum: Int) {
        self.seconds = seconds
        self.maximum = maximum
        current = seconds
    }

    mutating func next(changed: Bool) -> Duration {
        if changed { current = seconds }
        let interval = current
        if !changed { current = min(maximum, current * 2) }
        return .seconds(interval)
    }
}
