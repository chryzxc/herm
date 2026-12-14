import Foundation

/// A transient, session-owned projection of a Hermes connection operation.
struct HermesConnectionOperation: Equatable {
    struct Target: Decodable, Equatable, Identifiable {
        struct Field: Decodable, Equatable, Identifiable {
            let name: String
            let required: Bool
            var id: String { name }
        }

        struct Launch: Decodable, Equatable {
            let kind: String
            let target: String
            let cwd: String?
            let previousTarget: String?
        }

        struct Scan: Decodable, Equatable {
            let status: String
            let summary: String
        }

        let name: String
        let kind: String
        let action: String
        let state: String
        let resolved: Bool?
        let display: String?
        let alias: String?
        let description: String?
        let detail: String?
        let launch: Launch?
        let repo: String?
        let tier: String?
        let sha: String?
        let scan: Scan?
        let targetProfile: String?
        let requiredEnv: [Field]?
        private let connectUrl: String?

        var id: String { name }
        var authorizationURL: URL? { HermesWorkflowRPC.connectorLogoURL(connectUrl) }
        var canRetryAuthorization: Bool {
            kind == "connector" && resolved != true && ["failed", "expired"].contains(state)
        }
        var canSkip: Bool {
            resolved != true && ["pending", "failed", "initiated", "expired"].contains(state)
        }
        var canApprove: Bool {
            guard resolved != true, state == "pending" else { return false }
            switch kind {
            case "mcp":
                return ["install", "connect", "authorize", "reconnect", "enable", "disable", "remove"].contains(action)
            case "plugin":
                return action == "install" && repo?.isEmpty == false && scan?.status != "failed"
            case "skill":
                return action == "install" && ["official", "community"].contains(tier)
            default:
                return false
            }
        }
    }

    private struct Snapshot: Decodable {
        struct Display: Decodable { let suggested: [String] }
        let opId: String
        let toolCallId: String?
        let seq: Int
        let deadlineAt: Double
        let targets: [Target]
        let settled: Bool?
        let settledBy: String?
        let display: Display?
    }

    let sessionID: String
    let id: String
    let toolCallID: String?
    let sequence: Int
    let deadline: Date
    let targets: [Target]
    let suggested: [String]?
    let settled: Bool
    let settledBy: String?

    static func parse(
        _ payload: [String: Any], sessionID: String, previous: Self?, isUpdate: Bool
    ) -> Self? {
        guard !sessionID.isEmpty,
            let data = try? JSONSerialization.data(withJSONObject: payload),
            let snapshot = try? decoder.decode(Snapshot.self, from: data),
            !snapshot.opId.isEmpty, snapshot.seq >= 0, snapshot.deadlineAt.isFinite,
            Set(snapshot.targets.map(\.name)).count == snapshot.targets.count,
            snapshot.targets.allSatisfy({
                let fieldNames = ($0.requiredEnv ?? []).map(\.name)
                return !$0.name.isEmpty && !fieldNames.contains("") && Set(fieldNames).count == fieldNames.count
            })
        else { return nil }
        let matching = previous?.id == snapshot.opId && previous?.sessionID == sessionID ? previous : nil
        if isUpdate {
            guard matching != nil, snapshot.settled != nil else { return nil }
        } else {
            guard snapshot.display != nil || !snapshot.targets.isEmpty else { return nil }
        }
        if let matching, matching.settled || matching.sequence >= snapshot.seq { return nil }
        return Self(
            sessionID: sessionID, id: snapshot.opId, toolCallID: snapshot.toolCallId ?? matching?.toolCallID,
            sequence: snapshot.seq,
            deadline: Date(timeIntervalSince1970: snapshot.deadlineAt),
            targets: snapshot.targets, suggested: snapshot.display?.suggested ?? matching?.suggested,
            settled: snapshot.settled == true, settledBy: snapshot.settledBy)
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    enum Answer {
        case approve(String, env: [String: String])
        case skip(String)
        case finish

        var wireValue: [String: Any] {
            switch self {
            case .approve(let name, let env):
                ["targets": [["name": name, "status": "approved", "env": env]]]
            case .skip(let name):
                ["targets": [["name": name, "status": "skipped"]]]
            case .finish:
                ["settled_by": "continue"]
            }
        }
    }
}
