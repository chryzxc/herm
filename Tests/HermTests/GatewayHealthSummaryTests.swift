import Testing

@testable import Herm

struct GatewayHealthSummaryTests {
    @Test func replayIsNotOnlineAndDisconnectWins() {
        typealias Health = GatewayHealthSummary.Health
        #expect(Health(failed: false, connected: true, offline: false, reconciling: true) == .reconciling)
        #expect(Health(failed: false, connected: true, offline: false, reconciling: false) == .online)
        #expect(Health(failed: true, connected: true, offline: false, reconciling: true) == .failed)
        #expect(Health(failed: false, connected: false, offline: false, reconciling: true) == .connecting)
    }
}
