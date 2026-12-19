import Foundation
import Testing

@testable import Herm

struct DesktopParityTests {
    @MainActor @Test func refusalDoesNotTriggerGrantRenewal() {
        let frame = ComputerAccess.response(id: "rpc", result: nil)
        #expect(frame["id"] as? String == "rpc")
        #expect((frame["error"] as? [String: Any])?["code"] as? Int == -32000)
        let success = ComputerAccess.response(id: "rpc", result: ["exit_code": 0])
        #expect((success["result"] as? [String: Any])?["exit_code"] as? Int == 0)
    }

    @Test func journeyPreservesEdgesAndDates() {
        let nodes = HermesJourneyNode.parse(
            #"{"nodes":[{"id":"a","timestamp":123,"createdBy":"learn"},{"id":"b"}],"edges":[{"source":"b","target":"a"}]}"#
        )
        #expect(nodes.first?.neighbors == ["b"])
        #expect(nodes.last?.neighbors == ["a"])
        #expect(nodes.first?.date == Date(timeIntervalSince1970: 123))
    }

    @Test func directScreenEndpoints() throws {
        for (base, target) in [
            ("http://localhost:9120", "ws://localhost:9120"),
            ("http://127.0.0.1:9120", "ws://127.0.0.1:9120"),
            ("http://[::1]:9120", "ws://[::1]:9120"),
            ("https://host.example:9443/a%2Fb/", "wss://host.example:9443/a%2Fb"),
            ("https://cloud.example", "wss://cloud.example"),
        ] {
            let url = try DisplayLink.url(URL(string: base)!, ticket: "a+b")
            #expect(url.absoluteString == target + "/api/display/ws?display_ticket=a%2Bb")
        }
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
        var params = ["profile": "p", "session_id": "s", "device_id": scope.deviceID, "grant": "once"]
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
