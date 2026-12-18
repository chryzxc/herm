import Foundation
import Testing
@testable import Herm

struct DesktopParityTests {
    @Test func journeyPreservesEdgesAndDates() {
        let nodes = HermesJourneyNode.parse(#"{"nodes":[{"id":"a","timestamp":123,"createdBy":"learn"},{"id":"b"}],"edges":[{"source":"b","target":"a"}]}"#)
        #expect(nodes.first?.neighbors == ["b"])
        #expect(nodes.last?.neighbors == ["a"])
        #expect(nodes.first?.date == Date(timeIntervalSince1970: 123))
    }

    @Test func displayIsBoundToItsAuthenticatedHost() throws {
        #expect(throws: (any Error).self) { try DisplayLink.url(URL(string: "http://example.org")!, ticket: "abc") }
        let url = try DisplayLink.url(URL(string: "https://example.org/path?token=secret")!, ticket: "a&b")
        #expect(url.absoluteString == "wss://example.org/path/api/display/ws?display_ticket=a%26b")
        #expect(!DisplayLink.owns(["holder": "human", "viewer_hash": "other"], viewer: "mine"))
    }

    @MainActor @Test func refusesDeviceRequestsByDefault() {
        let access = ComputerAccess()
        for method in ["device.authorize", "device.exec", "device.release", "device.cancel"] {
            var refused = false
            access.receive(method, id: "request", params: [:]) { refused = $0 == nil }
            #expect(refused)
            #expect(access.pending == nil)
        }
    }

    @Test func deviceRequiresExactOwnerAndGrant() {
        let scope = ComputerScope(profile: "p", session: "s")
        var params = ["profile":"p", "session_id":"s", "device_id":scope.deviceID, "grant":"once"]
        #expect(!scope.accepts(params, grant: nil))
        #expect(scope.accepts(params, grant: "once"))
        for key in ["profile", "session_id", "device_id", "grant"] {
            var different = params
            different[key] = "other"
            #expect(!scope.accepts(different, grant: "once"))
        }
        params.removeValue(forKey: "profile")
        #expect(!scope.accepts(params, grant: "once"))
    }
}
