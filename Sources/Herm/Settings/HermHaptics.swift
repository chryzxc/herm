import AppKit

/// AppKit chooses the current input device and suppresses feedback without trackpad contact.
@MainActor
enum HermHaptics {
    static let enabledKey = "herm.haptics.enabled"

    static func perform(
        _ pattern: NSHapticFeedbackManager.FeedbackPattern,
        defaults: UserDefaults = .standard,
        performer: (NSHapticFeedbackManager.FeedbackPattern) -> Void = {
            NSHapticFeedbackManager.defaultPerformer.perform($0, performanceTime: .drawCompleted)
        }
    ) {
        guard defaults.object(forKey: enabledKey) as? Bool ?? true else { return }
        performer(pattern)
    }
}
