import AppKit

/// Trackpad haptics for agent completion and approvals. Silent when the toggle is off
/// or the hardware has no haptic trackpad (the performer is then a no-op).
enum HermHaptics {
    static let enabledKey = "herm.haptics.enabled"

    static func perform(
        _ pattern: NSHapticFeedbackManager.FeedbackPattern = .levelChange,
        defaults: UserDefaults = .standard,
        performer: (NSHapticFeedbackManager.FeedbackPattern) -> Void = {
            NSHapticFeedbackManager.defaultPerformer.perform($0, performanceTime: .now)
        }
    ) {
        guard defaults.object(forKey: enabledKey) as? Bool ?? true else { return }
        performer(pattern)
    }
}
