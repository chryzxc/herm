import Testing

@testable import Herm

struct GatewayHealthSummaryTests {
    @Test func onlyVerifiedRoutesOfferSessionNavigation() {
        typealias Health = GatewayHealthSummary.Health
        #expect(Health.online.canOpenSession)
        for state in [Health.failed, .offline, .connecting, .reconciling] {
            #expect(!state.canOpenSession)
        }
        #expect(Health(failed: false, connected: false, offline: true, reconciling: true) == .offline)
    }

    @Test func inspectSwitchAndReturnWithoutChangingGatewayScope() {
        var selection = GatewayRouteSelection()
        #expect(selection.id == nil)
        selection.toggle("first")
        #expect(selection.id == "first")
        selection.toggle("second")
        #expect(selection.id == "second")
        selection.toggle("second")
        #expect(selection.id == nil)
    }

    @Test func replayIsNotOnlineAndDisconnectWins() {
        typealias Health = GatewayHealthSummary.Health
        #expect(Health(failed: false, connected: true, offline: false, reconciling: true) == .reconciling)
        #expect(Health(failed: false, connected: true, offline: false, reconciling: false) == .online)
        #expect(Health(failed: true, connected: true, offline: false, reconciling: true) == .failed)
        #expect(Health(failed: false, connected: false, offline: false, reconciling: true) == .connecting)
    }
}
