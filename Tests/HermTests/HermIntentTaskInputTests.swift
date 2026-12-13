import Foundation
import XCTest

#if !INTENT_ISOLATED_TEST
    @testable import Herm
#endif

final class HermIntentTaskInputTests: XCTestCase {
    func testTrimsTaskFieldsAndTreatsEmptyBoardAsDefault() throws {
        let input = try HermIntentTaskInput(title: "  Example task \n", body: "  Details  ", board: "  ")
        XCTAssertEqual(input.title, "Example task")
        XCTAssertEqual(input.body, "Details")
        XCTAssertNil(input.board)
    }

    func testRejectsEmptyTitle() {
        XCTAssertThrowsError(try HermIntentTaskInput(title: " \n", body: "", board: nil))
    }

    func testPreservesNamedBoard() throws {
        let input = try HermIntentTaskInput(title: "Task", body: "", board: " work ")
        XCTAssertEqual(input.board, "work")
    }
    #if !INTENT_ISOLATED_TEST
        func testEntityIDsPreserveTheirGatewayAndProfile() throws {
            let first = HermIntentEntityID(gatewayID: "gateway-a", profileID: "default", resourceID: "shared")
            let second = HermIntentEntityID(gatewayID: "gateway-b", profileID: "default", resourceID: "shared")
            let sibling = HermIntentEntityID(gatewayID: "gateway-a", profileID: "sibling", resourceID: "shared")
            let encoded = try first.encoded()
            XCTAssertEqual(try HermIntentEntityID.decode(encoded), first)
            XCTAssertEqual(try first.encoded(), encoded)
            XCTAssertNotEqual(try second.encoded(), encoded)
            XCTAssertNotEqual(try sibling.encoded(), encoded)
        }

        func testGatewayIdentitySurvivesLocalRelaunchAndRejectsEndpointChanges() {
            let local = GatewayConnectionSettings()
            var other = GatewayConnectionSettings()
            XCTAssertNotEqual(local.id, other.id)
            XCTAssertEqual(HermIntentEntityID.gatewayKey(for: local), HermIntentEntityID.gatewayKey(for: other))
            other.mode = .remote
            other.remoteURL = "https://first.example"
            let remote = HermIntentEntityID.gatewayKey(for: other)
            other.remoteURL = "https://second.example"
            XCTAssertNotEqual(HermIntentEntityID.gatewayKey(for: other), remote)
        }

        func testNativeApprovalCannotAdoptANewerGeneration() throws {
            let parameters: [String: Any] = [
                "session_id": "shared", "request_id": "approval", "execution_generation": 6, "choice": "deny",
            ]
            let snapshot: [String: Any] = [
                "session_id": "shared", "execution_generation": 7,
                "prompts": [["kind": "approval", "prompt_id": "approval", "execution_generation": 7]],
            ]
            XCTAssertThrowsError(
                try HermesNativePromptRecovery.reply(
                    "approval.respond", params: parameters, snapshot: snapshot, profile: "default"))
        }
    #endif
}
