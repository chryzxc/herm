import CoreFoundation
import Foundation

/// The two canonical write contracts used by Herm chat. A write is never retried here.
enum HermesNativeChatAdapter {
    enum Invalid: LocalizedError {
        case request, response
        var errorDescription: String? {
            switch self {
            case .request: "Herm built a request Hermes Agent can't accept."
            case .response: "Hermes Agent sent an unexpected reply."
            }
        }
    }

    struct Mutation {
        let operation: String
        let payload: [String: Any]
    }

    /// Native turn controls that refuse a request without the running turn's `execution_generation`.
    static let generationFenced: Set<String> = ["session.interrupt", "session.steer", "session.redirect"]

    /// Native `session.interrupt` answers with the session handle, not the classic `status`; a refusal
    /// arrives as an RPC error, so any handle means the Stop was accepted.
    static func interruptResult(_ value: [String: Any]) throws -> [String: Any] {
        guard value["execution_generation"] is Int, value["execution_state"] is String else { throw Invalid.response }
        return ["status": "interrupted", "execution_state": value["execution_state"] as Any]
    }

    static func mutation(_ method: String, params: [String: Any]) throws -> Mutation? {
        switch method {
        case "session.title" where params["title"] != nil:
            guard let title = params["title"] as? String else { throw Invalid.request }
            return Mutation(operation: "rename", payload: ["title": title])
        case "session.archive", "session.set_hidden":
            let field = method == "session.archive" ? "archived" : "hidden"
            guard let value = params[field] as? Bool else { throw Invalid.request }
            return Mutation(operation: field == "hidden" ? "sidebar" : "archive", payload: [field: value])
        case "session.cwd.set", "session.workspace.move":
            guard let cwd = params["cwd"] as? String, !cwd.isEmpty else { throw Invalid.request }
            return Mutation(operation: "workspace", payload: ["cwd": cwd])
        case "session.branch":
            guard let id = params["through_message_id"] as? Int, id > 0 else { throw Invalid.request }
            return Mutation(operation: "branch", payload: ["through_message_id": id])
        case "session.compress":
            var payload: [String: Any] = [:]
            if let value = params["focus_topic"] {
                guard let focus = value as? String else { throw Invalid.request }
                if !focus.isEmpty { payload["focus"] = focus }
            }
            return Mutation(operation: "compress", payload: payload)
        case "session.delete": return Mutation(operation: "delete", payload: [:])
        default: return nil
        }
    }

    static func compressionResult(_ value: [String: Any], sessionID: String) throws -> [String: Any] {
        guard value["session_id"] as? String == sessionID, value["operation"] as? String == "compress" else {
            throw Invalid.response
        }
        var result = value
        if let status = value["status"] {
            guard status as? String == "noop" else { throw Invalid.response }
            guard value["summary"] == nil || value["summary"] is [String: Any] else { throw Invalid.response }
            let summary = value["summary"] as? [String: Any] ?? [:]
            let flags = ["aborted", "blocked_by_data_policy", "refused_would_grow"]
            guard
                flags.allSatisfy({ key in
                    guard let value = summary[key] else { return true }
                    guard let number = value as? NSNumber else { return false }
                    return CFGetTypeID(number) == CFBooleanGetTypeID()
                })
            else { throw Invalid.response }
            let refused = flags.contains { summary[$0] as? Bool == true }
            result["status"] = refused ? "aborted" : "noop"
            let parts = [summary["headline"] as? String, summary["note"] as? String].compactMap { text in
                text.flatMap { $0.isEmpty ? nil : $0 }
            }
            if !parts.isEmpty { result["message"] = parts.joined(separator: " ") }
        } else {
            guard let number = value["revision"] as? NSNumber,
                CFGetTypeID(number) != CFBooleanGetTypeID(),
                !["f", "d"].contains(String(cString: number.objCType)),
                let revision = value["revision"] as? Int, revision >= 0
            else { throw Invalid.response }
            result["status"] = "compressed"
        }
        return result
    }

    static func prepare(_ method: String, params: [String: Any]) throws -> [String: Any] {
        switch method {
        case "session.resume":
            guard let session = params["session_id"] as? String, !session.isEmpty else { throw Invalid.request }
            var wire = params
            if wire.removeValue(forKey: "lazy") != nil { wire["omit_messages"] = false }
            return wire
        case "session.create":
            var wire: [String: Any] = ["source": "gui"]
            let allowed = [
                "cwd", "model", "provider", "toolsets", "reasoning", "title", "hidden",
                "follow_profile_config", "service_tier", "cwd_explicit", "request_id",
            ]
            let translated = [
                "profile", "source", "cols", "reasoning_effort", "fast", "room_plumbing", "idempotency_key",
            ]
            guard Set(params.keys).isSubset(of: Set(allowed + translated)) else { throw Invalid.request }
            for key in allowed {
                if let value = params[key] { wire[key] = value }
            }
            if wire["request_id"] == nil {
                wire["request_id"] = params["idempotency_key"] ?? UUID().uuidString
            }
            if let reasoning = params["reasoning_effort"] { wire["reasoning"] = reasoning }
            if params["room_plumbing"] as? Bool == true { wire["follow_profile_config"] = true }
            if wire["service_tier"] == nil, let fast = params["fast"] as? Bool {
                wire["service_tier"] = fast ? "priority" : "normal"
            }
            return wire
        case "prompt.submit":
            guard let session = params["session_id"] as? String, !session.isEmpty,
                let text = params["text"] as? String
            else { throw Invalid.request }
            let allowed = [
                "attachments", "queued", "voice_turn", "input_id", "finite", "unattended", "surface",
                "voice_context", "interrupted", "display_kind", "title_preview", "turn_author", "api_text",
                "model_override", "clarify_batch",
            ]
            guard Set(params.keys).isSubset(of: Set(allowed + ["session_id", "text", "submission_id", "profile"]))
            else { throw Invalid.request }
            var wire: [String: Any] = ["session_id": session, "text": text]
            for key in allowed {
                if let value = params[key] { wire[key] = value }
            }
            wire["submission_id"] = params["submission_id"] ?? params["input_id"] ?? UUID().uuidString
            guard let id = wire["submission_id"] as? String, !id.isEmpty else { throw Invalid.request }
            return wire
        default:
            throw Invalid.request
        }
    }

    /// `nil` epoch: a sibling profile whose authority epoch Herm cannot know in advance.
    private static func fenced(_ value: [String: Any], _ epoch: Int?) -> Bool {
        guard let actual = value["authority_epoch"] as? Int else { return false }
        return epoch.map { $0 == actual } ?? (actual > 0)
    }

    static func result(_ method: String, params: [String: Any], value: [String: Any], profileID: String, epoch: Int?)
        throws -> [String: Any]
    {
        if method == "session.create" || method == "session.resume" {
            guard let session = value["session_id"] as? String, !session.isEmpty,
                fenced(value, epoch),
                let subscription = value["subscription_id"] as? String, !subscription.isEmpty,
                let replayEpoch = value["replay_epoch"] as? String, !replayEpoch.isEmpty,
                let sequence = value["last_sequence"] as? Int, sequence >= 0,
                value["revision"] is Int, value["execution_generation"] is Int,
                // Resume may name a different id: Hermes attaches a compressed chat (Bot Chat) at its lineage tip.
                value["pending"] is [Any], value["prompts"] is [Any], value["info"] is [String: Any]
            else { throw Invalid.response }
            var normalized = value
            normalized["session_id"] = session
            normalized["open_requests"] = try HermesNativePromptRecovery.frames(
                value, session: session, profile: params["profile"] as? String)
            return normalized
        }
        if method == "prompt.submit", value["voice_stopped"] as? Bool == true,
            Set(value.keys) == ["voice_stopped"]
        {
            return value
        }
        guard method == "prompt.submit", let ref = value["ref"] as? [String: Any],
            ref["profile_id"] as? String == profileID,
            ref["session_id"] as? String == params["session_id"] as? String,
            fenced(value, epoch),
            let admission = value["admission_id"] as? String, !admission.isEmpty,
            let status = value["status"] as? String,
            ["queued", "started", "unknown", "terminal"].contains(status)
        else { throw Invalid.response }
        var normalized = value
        if status == "started" {
            normalized["native_status"] = status
            normalized["status"] = "streaming"
        }
        normalized["session_id"] = ref["session_id"]
        normalized["submission_id"] = params["submission_id"]
        return normalized
    }
}
