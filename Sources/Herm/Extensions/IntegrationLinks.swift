import SwiftUI

/// Account-level evidence only. Never render an arbitrary policy or authentication payload.
struct IntegrationAccess: Equatable {
    let connected: Bool?
    let allowed: Bool?
    let scopes: [String]
    let tools: Set<String>

    init(_ row: [String: Any]) {
        connected = row["connected"] as? Bool
        allowed = row["enabled"] as? Bool
        tools = Set(row["tools"] as? [String] ?? [])
        let grants = row["granted_scopes"] as? [String] ?? []
        scopes = Set(
            grants.filter { scope in
                let parts = scope.split(omittingEmptySubsequences: false) { $0 == ":" || $0 == "." }
                return parts.count <= 4
                    && parts.allSatisfy { part in
                        !part.isEmpty && part.count <= 24
                            && part.allSatisfy { $0.isLowercase && $0.isASCII || $0 == "_" }
                    } && parts.contains { ["read", "write", "readonly", "send", "admin"].contains($0) }
            }
        ).sorted()
    }

    var summary: String {
        let connection = connected.map { $0 ? "Connected" : "Disconnected" } ?? "Connection unknown"
        let access = allowed.map { $0 ? "Allowed" : "Blocked" } ?? "Policy unknown"
        return "\(connection) · \(access)"
    }
}

struct IntegrationRoutine: Identifiable {
    let id: String
    let name: String
    let schedule: String
    let enabled: Bool
    let toolsets: [String]
    let skills: [String]

    func uses(_ name: String, skill: Bool) -> Bool {
        (skill ? skills : toolsets).contains(name)
    }
}

struct IntegrationPath: View {
    let title: String
    let detail: String
    let tools: [String]
    let routines: [IntegrationRoutine]?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).fontWeight(.semibold)
            Text(detail).foregroundStyle(Color.dockSecondaryText)
            if !tools.isEmpty { Text("Tools → " + tools.joined(separator: ", ")).textSelection(.enabled) }
            if let routines {
                if routines.isEmpty { Text("No explicit automation links reported.") }
                ForEach(routines) { routine in
                    VStack(alignment: .leading) {
                        Label(routine.name, systemImage: "arrow.turn.down.right")
                        Text("\(routine.schedule) · \(routine.enabled ? "Enabled" : "Paused")")
                            .foregroundStyle(Color.dockSecondaryText)
                    }
                }
            } else {
                Text("Automation links unavailable.")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
