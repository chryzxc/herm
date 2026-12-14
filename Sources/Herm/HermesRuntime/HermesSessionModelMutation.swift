import Foundation

/// The gateway owns the session revision and rejects picks against an older execution.
@MainActor
enum HermesSessionModelMutation {
    private static let uncachedContextWarning =
        "Your next reply will reread this chat’s context without the previous model’s cache and may incur a one-time full-price input charge."

    static func apply(
        _ option: HermesModelOption, sessionID: String, profileID: String?,
        reasoning: HermesReasoningVariant? = nil, client: HermesRPCClientProtocol,
        confirmContextSwitch: (String) async -> Bool = { _ in false }
    ) async throws -> (model: String, contextWarning: String?) {
        let acknowledgmentError = QuickDraftError.message(
            "Hermes has not acknowledged the model change. Refresh before retrying.")
        let pathCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard !sessionID.isEmpty, sessionID != ".", sessionID != "..",
            let encoded = sessionID.addingPercentEncoding(withAllowedCharacters: pathCharacters),
            var url = URLComponents(string: "/api/sessions/\(encoded)/mutation-snapshot")
        else { throw HermesGateway.GatewayError.malformedResponse }
        if let profileID, !profileID.isEmpty {
            url.queryItems = [URLQueryItem(name: "profile", value: profileID)]
        }
        guard let path = url.string else { throw HermesGateway.GatewayError.malformedResponse }
        let snapshot: [String: Any]
        do {
            snapshot = try await client.fetchHTTP(path)
        } catch HermesGateway.GatewayError.httpError(404) where !client.nativeVerified {
            // Older managed backends have no mutation-snapshot route.
            // Never fall back after a mutation was attempted.
            let reasoningFlag = reasoning.map { " --reasoning \($0.rawValue)" } ?? ""
            var params = HermesRuntimeModelSwitchRequest(
                sessionID: sessionID, value: "\(option.model) --provider \(option.provider) --session\(reasoningFlag)"
            ).parameters
            params["profile"] = profileID
            let result = try await client.request(HermesFeatureIDs.ID.configSet.rawValue, params: params)
            guard result["key"] as? String == "model", result["scope"] as? String == "session",
                result["confirm_required"] as? Bool != true, result["deferred"] as? Bool != true,
                let model = result["value"] as? String, !model.isEmpty
            else {
                throw acknowledgmentError
            }
            return (model, nil)
        }
        let verificationError = QuickDraftError.message(
            "Hermes could not verify this session. Refresh it before switching models.")
        guard snapshot["session_id"] as? String == sessionID, let exists = snapshot["exists"] as? Bool
        else {
            throw verificationError
        }

        var revision = snapshot["runtime_revision"] as? Int
        var generation = snapshot["runtime_generation"] as? Int
        if !exists || snapshot["runtime_generation"] is NSNull {
            // A live runtime ID may not have a row in the HTTP history store.
            var resume: [String: Any] = ["session_id": sessionID, "omit_messages": true]
            resume["profile"] = profileID
            let live = try await client.request(HermesFeatureIDs.ID.sessionResume.rawValue, params: resume)
            let info = live["info"] as? [String: Any]
            let owner = live["profile"] as? String ?? info?["profile_name"] as? String
            guard live["session_id"] as? String == sessionID, profileID == nil || owner == profileID
            else {
                throw verificationError
            }
            revision = live["revision"] as? Int
            generation = live["execution_generation"] as? Int
        }
        guard let revision, revision >= 0, let generation, generation >= 0 else {
            throw verificationError
        }

        var payload = ["model": option.model, "provider": option.provider]
        payload["reasoning"] = reasoning?.rawValue
        var params: [String: Any] = [
            "session_id": sessionID, "request_id": UUID().uuidString,
            "expected_revision": revision, "expected_generation": generation,
            "operation": "model", "payload": payload,
        ]
        params["profile"] = profileID
        let method = HermesFeatureIDs.ID.sessionMutate.rawValue
        var result = try await client.request(method, params: params)
        var contextWarning: String?
        if requiresConfirmation(result) {
            guard result["session_id"] as? String == sessionID, result["operation"] as? String == "model",
                let confirmation = result["confirm"] as? String, !confirmation.isEmpty,
                let warnings = result["warnings"] as? [[String: Any]], !warnings.isEmpty,
                warnings.allSatisfy({ $0["kind"] as? String == "context_cache" })
            else {
                throw QuickDraftError.message(
                    result["confirm_message"] as? String ?? "Hermes requires confirmation for this model change.")
            }
            guard await confirmContextSwitch(uncachedContextWarning) else { throw CancellationError() }
            try Task.checkCancellation()
            payload["confirm"] = confirmation
            params["payload"] = payload
            params["request_id"] = UUID().uuidString
            result = try await client.request(method, params: params)
            contextWarning = uncachedContextWarning
        }
        guard result["session_id"] as? String == sessionID, result["operation"] as? String == "model",
            !requiresConfirmation(result), result["status"] as? String != "deferred",
            result["deferred"] as? Bool != true
        else { throw acknowledgmentError }
        // SessionMutateResult does not guarantee `model`; a committed mutate applied the requested one.
        if let model = result["model"] as? String, !model.isEmpty { return (model, contextWarning) }
        return (option.model, contextWarning)
    }

    private static func requiresConfirmation(_ result: [String: Any]) -> Bool {
        result["status"] as? String == "confirmation_required" || result["confirm_required"] as? Bool == true
    }
}
