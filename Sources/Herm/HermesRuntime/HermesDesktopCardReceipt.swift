import Foundation

struct HermesDesktopCardReceipt {
    static let tools: Set<String> = ["manage_connections", "manage_catalog", "setup_beat", "set_theme"]

    let title: String
    let lines: [String]

    static func from(tool: String, result: String?) -> Self? {
        guard tools.contains(tool),
            let result, let data = result.data(using: .utf8),
            let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        switch tool {
        case "manage_connections", "manage_catalog":
            let title = tool == "manage_catalog" ? "Catalog setup" : "Connection setup"
            if let targets = payload["targets"] as? [[String: Any]], payload["settled_at"] is Double {
                let rows = targets.compactMap { target -> String? in
                    guard let name = (target["display"] ?? target["name"]) as? String,
                        let state = target["state"] as? String
                    else { return nil }
                    let status =
                        switch state {
                        case "connected": target["kind"] as? String == "connector" ? "Connected" : "Completed"
                        case "skipped": "Skipped"
                        case "failed": "Failed"
                        case "expired": "Expired"
                        case "pending", "initiated", "not_connected": "Didn’t complete"
                        default: "Status unavailable"
                        }
                    return "\(name) · \(status)"
                }
                let timedOut = payload["settled_by"] as? String == "deadline" ? ["Request timed out"] : []
                if !rows.isEmpty { return Self(title: title, lines: timedOut + rows) }
            }
            if tool == "manage_connections", let connected = payload["newly_connected"] as? [String] {
                let lines = connected.isEmpty ? ["No new apps connected"] : connected.map { "\($0) · Connected" }
                return Self(title: "Connector directory", lines: lines)
            }
        case "setup_beat":
            return setup(from: payload)
        case "set_theme":
            if let applied = (payload["applied"] ?? payload["picked"]) as? [String: Any] {
                let values = ["accent", "layout", "mode"].compactMap { applied[$0] as? String }
                if !values.isEmpty { return Self(title: "Appearance", lines: values) }
            }
            if payload["cancelled"] as? Bool == true || payload["timed_out"] as? Bool == true {
                return Self(title: "Appearance", lines: ["No new appearance selected"])
            }
        default: break
        }
        return nil
    }

    private static func setup(from payload: [String: Any]) -> Self? {
        guard let beat = payload["beat"] as? String,
            ["name", "layout", "theme", "connectors", "plugins", "tour", "build"].contains(beat)
        else { return nil }
        let title = "Guided setup · \(beat.capitalized)"
        if payload["timed_out"] as? Bool == true { return Self(title: title, lines: ["No answer received"]) }
        if let said = payload["said"] as? String, !said.isEmpty { return Self(title: title, lines: [said]) }
        guard let answer = payload["answer"] as? [String: Any] else { return nil }
        let key = beat == "theme" ? "accent" : beat
        if let value = (answer["label"] ?? answer[key]) as? String { return Self(title: title, lines: [value]) }
        if let values = (answer["connected"] ?? answer["installed"]) as? [String] {
            return Self(title: title, lines: values.isEmpty ? ["None selected"] : values)
        }
        return nil
    }
}
