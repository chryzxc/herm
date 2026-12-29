import XCTest

@testable import Herm

final class GatewayCompletionMuteTests: XCTestCase {
    @MainActor func testMuteDoesNotChangeDecisionsOrOtherGateways() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date()
        let coordinator = HermInterruptionCoordinator(defaults: defaults, now: { now })
        defaults.set(now.timeIntervalSince1970 + 60, forKey: GatewayCompletionMute.key("peer"))
        func notice(_ kind: HermNotice.Kind, _ gateway: String) -> HermNotice {
            HermNotice(
                kind: kind, source: .session, profileID: "sample", sourceID: "row", eventID: "one", gatewayID: gateway)
        }
        XCTAssertFalse(coordinator.admit(notice(.completion, "peer"), channel: .system))
        XCTAssertTrue(coordinator.admit(notice(.completion, "other"), channel: .system))
        XCTAssertTrue(coordinator.admit(notice(.approval, "peer"), channel: .system))
        XCTAssertTrue(coordinator.admit(notice(.failure, "peer"), channel: .notch))
        XCTAssertFalse(
            GatewayCompletionMute.active(gateway: "peer", defaults: defaults, now: now.addingTimeInterval(60)))
    }
}
