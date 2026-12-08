#if NATIVE_CHAT_ADAPTER_CHECK
    import Foundation

    @main
    struct NativeChatAdapterCheck {
        @MainActor static func main() async throws {
            let promptSnapshot: [String: Any] = [
                "session_id": "same", "execution_generation": 3, "open_requests": [],
                "prompts": [
                    ["kind": "clarify", "prompt_id": "q", "execution_generation": 3, "question": "Which?"],
                    ["kind": "approval", "prompt_id": "a", "execution_generation": 3, "choices": ["deny"]],
                ],
            ]
            let frames = try HermesNativePromptRecovery.frames(promptSnapshot, session: "same", profile: "second")
            precondition(frames.compactMap { $0["method"] as? String } == ["clarify", "approval"])
            precondition(frames.allSatisfy { ($0["params"] as? [String: Any])?["profile"] as? String == "second" })
            let hidden = try HermesNativeChatAdapter.mutation("session.set_hidden", params: ["hidden": true])
            precondition(hidden?.operation == "sidebar" && hidden?.payload["hidden"] as? Bool == true)
            do {
                _ = try HermesNativeChatAdapter.mutation("session.branch", params: ["count": 2])
                fatalError("A partial branch must have a stored boundary")
            } catch HermesNativeChatAdapter.Invalid.request {}
            let history = try HermesNativeSessionHistory("/api/profiles/sessions?profile=all&limit=1")
            guard let history else { throw HermesNativeSessionHistory.Invalid.query }
            let resultPage = try await history.read { path in
                if path == "/api/profiles" { return ["profiles": [["name": "a"], ["name": "b"], ["name": "c"]]] }
                let query = URLComponents(string: path)?.queryItems
                guard let profile = query?.first(where: { $0.name == "profile" })?.value,
                    ["a", "b", "c"].contains(profile)
                else { throw HermesNativeSessionHistory.Invalid.query }
                if profile == "c" { throw HermesNativeSessionHistory.Invalid.response }
                let row: [String: Any] = [
                    "id": "same", "profile": profile, "started_at": profile == "a" ? 1 : 2, "pinned": profile == "a",
                ]
                return ["total": 1, "sessions": [row]]
            }
            precondition(resultPage["total"] as? Int == 2)
            precondition(
                (resultPage["sessions"] as? [[String: Any]])?.compactMap { $0["profile"] as? String } == ["b", "a"])
            precondition((resultPage["errors"] as? [[String: String]])?.first?["profile"] == "c")
            let resume = try HermesNativeChatAdapter.prepare(
                "session.resume", params: ["session_id": "s1", "lazy": true, "profile": "default"])
            precondition(resume["session_id"] as? String == "s1" && resume["omit_messages"] as? Bool == false)
            precondition(resume["lazy"] == nil && resume["profile"] as? String == "default")
            let create = try HermesNativeChatAdapter.prepare(
                "session.create",
                params: ["source": "herm", "cwd": "/work", "reasoning_effort": "high", "idempotency_key": "draft-1"])
            precondition(create["source"] as? String == "gui")
            precondition(create["request_id"] as? String == "draft-1")
            precondition(create["reasoning"] as? String == "high")
            let snapshot = try HermesNativeChatAdapter.result(
                "session.create", params: create,
                value: [
                    "session_id": "s1", "authority_epoch": 7, "subscription_id": "sub",
                    "replay_epoch": "epoch", "last_sequence": 0, "revision": 1, "execution_generation": 0,
                    "pending": [], "prompts": [], "info": [:],
                ], profileID: "/fixture", epoch: 7)
            precondition(snapshot["session_id"] as? String == "s1")
            do {
                _ = try HermesNativeChatAdapter.result(
                    "session.resume", params: ["session_id": "s1"],
                    value: ["session_id": "other", "authority_epoch": 7], profileID: "/fixture", epoch: 7)
                fatalError("wrong snapshot accepted")
            } catch HermesNativeChatAdapter.Invalid.response {}
            let submit = try HermesNativeChatAdapter.prepare(
                "prompt.submit", params: ["session_id": "s1", "text": "hello"])
            precondition(!(submit["submission_id"] as? String ?? "").isEmpty)
            let result = try HermesNativeChatAdapter.result(
                "prompt.submit", params: submit,
                value: [
                    "ref": ["session_id": "s1", "profile_id": "/fixture"], "admission_id": "a1", "status": "started",
                    "authority_epoch": 7,
                ], profileID: "/fixture", epoch: 7)
            guard result["status"] as? String == "streaming" else {
                throw HermesNativeChatAdapter.Invalid.response
            }
            precondition(result["session_id"] as? String == "s1")
            precondition(result["native_status"] as? String == "started")
            precondition(result["submission_id"] as? String == submit["submission_id"] as? String)
            let stopped = try HermesNativeChatAdapter.result(
                "prompt.submit", params: submit,
                value: ["voice_stopped": true], profileID: "/fixture", epoch: 7)
            precondition(stopped["voice_stopped"] as? Bool == true)
            do {
                _ = try HermesNativeChatAdapter.result(
                    "prompt.submit", params: submit,
                    value: ["voice_stopped": true, "ref": ["session_id": "other"]],
                    profileID: "/fixture", epoch: 7)
                fatalError("conflicting stop accepted")
            } catch HermesNativeChatAdapter.Invalid.response {}
            do {
                _ = try HermesNativeChatAdapter.prepare(
                    "prompt.submit",
                    params: [
                        "session_id": "s1", "text": "hello", "unsupported": true,
                    ])
                fatalError("unsupported option silently discarded")
            } catch HermesNativeChatAdapter.Invalid.request {}
            do {
                _ = try HermesNativeChatAdapter.result(
                    "prompt.submit", params: submit,
                    value: [
                        "ref": ["session_id": "other", "profile_id": "/fixture"], "admission_id": "a1",
                        "status": "started", "authority_epoch": 7,
                    ], profileID: "/fixture", epoch: 7)
                fatalError("mismatch accepted")
            } catch HermesNativeChatAdapter.Invalid.response {}
            print("native chat adapter checks passed")
        }
    }
#endif
