import Foundation

enum HermesNativePromptRecovery {
    struct Reply {
        let method: String
        let params: [String: Any]
        let key: [String]

        func acknowledged(_ result: [String: Any]) throws -> [String: Any] {
            if method == "clarify.lock" {
                guard let status = result["status"] as? String, ["ok", "expired"].contains(status) else {
                    throw HermesNativeChatAdapter.Invalid.response
                }
                return result
            }
            guard result["prompt_id"] as? String == params["prompt_id"] as? String,
                let status = result["status"] as? String, ["resolved", "already_resolved"].contains(status)
            else { throw HermesNativeChatAdapter.Invalid.response }
            return method == "approval.respond"
                ? ["resolved": status == "resolved" ? 1 : 0] : ["status": status == "resolved" ? "ok" : "expired"]
        }
    }

    static func generation(in payload: [String: Any]) -> Int? {
        guard let id = payload["prompt_id"] as? String, !id.isEmpty,
            let generation = payload["execution_generation"] as? Int, generation >= 0
        else { return nil }
        return generation
    }

    static func isTranslatedApproval(_ serverID: String?, requestID: String) -> Bool {
        serverID == relayPrefix + requestID
    }

    private static let relayPrefix = "relay-prompt-"

    /// The relay renames a live prompt, but replays and snapshots keep its original ID.
    static func canonicalID(_ requestID: String) -> String {
        requestID.hasPrefix(relayPrefix) ? String(requestID.dropFirst(relayPrefix.count)) : requestID
    }

    static func pendingApprovalGeneration(
        in snapshot: [String: Any], session: String, profile: String?, promptID: String, expectedGeneration: Int?
    ) throws -> Int? {
        let info = snapshot["info"] as? [String: Any] ?? snapshot
        let reportedProfiles = [snapshot["profile"], info["profile_name"], info["profile"]]
            .compactMap { $0 as? String }
        guard snapshot["session_id"] as? String == session,
            reportedProfiles.allSatisfy({ $0 == (profile ?? "default") }),
            let generation = snapshot["execution_generation"] as? Int, generation >= 0,
            let prompts = snapshot["prompts"] as? [[String: Any]]
        else { throw HermesNativeChatAdapter.Invalid.response }
        let matches = prompts.filter { $0["prompt_id"] as? String == promptID }
        guard let prompt = matches.first, expectedGeneration == nil || expectedGeneration == generation else {
            return nil
        }
        guard matches.count == 1, prompt["kind"] as? String == "approval", Self.generation(in: prompt) == generation
        else { throw HermesNativeChatAdapter.Invalid.response }
        return generation
    }

    /// The relay exposes the same canonical prompt controls as a native owner,
    /// even though the app uses the legacy-compatible WebSocket transport.
    @MainActor static func respond(
        using client: HermesRPCClientProtocol, approval: Bool, session: String, profile: String?,
        promptID: String, generation: Int, value: String
    ) async throws -> [String: Any] {
        let method = approval ? "approval.respond" : "clarify.respond"
        var params: [String: Any] = [
            "session_id": session, "prompt_id": promptID, "execution_generation": generation,
            approval ? "choice" : "answer": value,
        ]
        params["profile"] = profile
        let reply = Reply(method: method, params: params, key: [])
        return try await reply.acknowledged(client.request(method, params: params))
    }

    static func reply(_ method: String, params: [String: Any], snapshot: [String: Any], profile: String) throws -> Reply
    {
        let approval = method == "approval.respond"
        guard let session = params["session_id"] as? String, let id = (params["request_id"] ?? params["id"]) as? String,
            let frame = try frames(snapshot, session: session, profile: profile).first(where: {
                $0["id"] as? String == id && $0["method"] as? String == (approval ? "approval" : "clarify")
            }), let prompt = frame["params"] as? [String: Any],
            let generation = snapshot["execution_generation"] as? Int,
            params["execution_generation"] == nil || params["execution_generation"] as? Int == generation
        else { throw HermesNativeChatAdapter.Invalid.request }
        let key = [profile, session, String(generation), id]
        let answers = (params["result"] as? [String: Any])?["answers"] as? [String: String]
        let answer = answers?.values.first ?? params["answer"] as? String
        if !approval, let questions = prompt["questions"] as? [[String: Any]] {
            let question =
                params["question_id"] as? String ?? (questions.count == 1 ? questions.first?["qid"] as? String : nil)
                ?? answers?.keys.first
            guard let question, let answer, questions.contains(where: { $0["qid"] as? String == question }) else {
                throw HermesNativeChatAdapter.Invalid.request
            }
            return Reply(
                method: "clarify.lock",
                params: ["profile": profile, "request_id": id, "question_id": question, "answer": answer],
                key: key + [question])
        }
        guard prompt["prompt_id"] as? String == id, prompt["execution_generation"] as? Int == generation,
            let value = approval ? params["choice"] as? String : answer
        else { throw HermesNativeChatAdapter.Invalid.request }
        return Reply(
            method: approval ? "approval.respond" : "clarify.respond",
            params: [
                "profile": profile, "session_id": session, "prompt_id": id, "execution_generation": generation,
                approval ? "choice" : "answer": value,
            ], key: key)
    }

    static func frames(_ snapshot: [String: Any], session: String, profile: String?) throws -> [[String: Any]] {
        guard snapshot["session_id"] as? String == session, let generation = snapshot["execution_generation"] as? Int,
            let prompts = snapshot["prompts"] as? [[String: Any]]
        else { throw HermesNativeChatAdapter.Invalid.response }
        var frames: [[String: Any]] = []
        var ids = Set<String>()
        for var frame in snapshot["open_requests"] as? [[String: Any]] ?? [] {
            guard let id = frame["id"] as? String, var params = frame["params"] as? [String: Any],
                params["session_id"] as? String == session,
                params["profile"] == nil || params["profile"] as? String == profile,
                ids.insert(id).inserted
            else { throw HermesNativeChatAdapter.Invalid.response }
            params["profile"] = profile
            frame["params"] = params
            frames.append(frame)
        }
        for var prompt in prompts {
            guard let kind = prompt["kind"] as? String, ["approval", "clarify"].contains(kind) else { continue }
            guard let id = prompt["prompt_id"] as? String, !id.isEmpty,
                prompt["execution_generation"] as? Int == generation
            else { throw HermesNativeChatAdapter.Invalid.response }
            guard ids.insert(id).inserted else { continue }
            prompt["session_id"] = session
            prompt["profile"] = profile
            prompt["request_id"] = id
            frames.append(["method": kind, "id": id, "params": prompt])
        }
        return frames
    }
}
