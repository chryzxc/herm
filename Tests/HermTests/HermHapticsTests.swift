import AppKit
import Foundation
import Testing

@testable import Herm

@MainActor
@Suite struct HermHapticsTests {
    @Test func firesByDefaultAndStaysSilentWhenDisabled() {
        let defaults = UserDefaults(suiteName: "HermHapticsTests-\(UUID())")!
        var count = 0
        HermHaptics.perform(.alignment, defaults: defaults, performer: { _ in count += 1 })
        #expect(count == 1)
        defaults.set(false, forKey: HermHaptics.enabledKey)
        HermHaptics.perform(.alignment, defaults: defaults, performer: { _ in count += 1 })
        #expect(count == 1)
    }
}
