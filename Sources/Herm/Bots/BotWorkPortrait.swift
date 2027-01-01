import SwiftUI

struct BotWorkPortrait: View {
    let name: String
    let profile: String
    let gateway: String?
    let description: String?
    let capabilities: String?
    let current: Bool
    let busy: Bool?
    let recent: String?
    let lastActive: Date?

    nonisolated static func availability(current: Bool, busy: Bool?) -> String {
        guard current else { return "Not current" }
        guard let busy else { return "Not reported" }
        return busy ? "Busy" : "Idle"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(name).fontWeight(.semibold)
            Text([profile, gateway].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(Color.dockSecondaryText)
            if let description, !description.isEmpty { Text(description).lineLimit(5) }
            Divider()
            DockLabeledRow("Live sessions", value: Self.availability(current: current, busy: busy))
            if let capabilities { DockLabeledRow("Enabled", value: capabilities) }
            if let recent, !recent.isEmpty {
                Divider()
                Text("Recent session").fontWeight(.medium)
                Text(recent).lineLimit(3)
                if let lastActive { Text(lastActive, style: .relative).foregroundStyle(Color.dockSecondaryText) }
            }
        }
        .textSelection(.enabled)
    }
}
