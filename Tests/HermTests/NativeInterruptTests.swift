import Testing

@testable import Herm

@MainActor
struct NativeInterruptTests {
    @Test func nativeInterruptHandleCountsAsAcceptedStop() throws {
        let handle: [String: Any] = [
            "ref": ["profile_id": "p", "session_id": "s"], "instance_id": "i", "authority_epoch": 1,
            "revision": 4, "execution_generation": 7, "execution_state": "running",
        ]
        let result = try HermesNativeChatAdapter.interruptResult(handle)
        #expect(DockModel.interruptWasAccepted(result))
    }

    @Test func nativeInterruptRejectsUnreadableHandle() {
        #expect(throws: HermesNativeChatAdapter.Invalid.self) {
            try HermesNativeChatAdapter.interruptResult(["status": "ok"])
        }
    }

    @Test func nativeResumeAcceptsLineageTip() throws {
        let snapshot: [String: Any] = [
            "session_id": "tip", "authority_epoch": 7, "subscription_id": "sub", "replay_epoch": "e",
            "last_sequence": 0, "revision": 1, "execution_generation": 0, "pending": [], "prompts": [], "info": [:],
        ]
        let result = try HermesNativeChatAdapter.result(
            "session.resume", params: ["session_id": "root"], value: snapshot, profileID: "p", epoch: 7)
        #expect(result["session_id"] as? String == "tip")
    }

    /// A sibling profile's authority can keep an older epoch than the attach grant reports.
    @Test func nativeSiblingResumeAcceptsItsOwnEpoch() throws {
        var snapshot: [String: Any] = [
            "session_id": "s", "authority_epoch": 6, "subscription_id": "sub", "replay_epoch": "e",
            "last_sequence": 0, "revision": 1, "execution_generation": 0, "pending": [], "prompts": [], "info": [:],
        ]
        _ = try HermesNativeChatAdapter.result(
            "session.resume", params: ["session_id": "s"], value: snapshot, profileID: "p", epoch: nil)
        #expect(throws: HermesNativeChatAdapter.Invalid.self) {
            try HermesNativeChatAdapter.result(
                "session.resume", params: ["session_id": "s"], value: snapshot, profileID: "p", epoch: 7)
        }
        snapshot["authority_epoch"] = 0
        #expect(throws: HermesNativeChatAdapter.Invalid.self) {
            try HermesNativeChatAdapter.result(
                "session.resume", params: ["session_id": "s"], value: snapshot, profileID: "p", epoch: nil)
        }
    }
}
