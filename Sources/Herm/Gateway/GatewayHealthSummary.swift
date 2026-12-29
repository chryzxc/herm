import SwiftUI

struct GatewayRouteSelection {
    private(set) var id: String?

    mutating func toggle(_ gatewayID: String) {
        id = id == gatewayID ? nil : gatewayID
    }
}

struct GatewayHealthSummary: View {
    enum Health: String {
        case failed = "Connection failed"
        case offline = "Offline"
        case connecting = "Connecting"
        case reconciling = "Reconciling"
        case online = "Online"

        var canOpenSession: Bool { self == .online }

        init(failed: Bool, connected: Bool, offline: Bool, reconciling: Bool) {
            if failed {
                self = .failed
            } else if !connected {
                self = offline ? .offline : .connecting
            } else {
                self = reconciling ? .reconciling : .online
            }
        }
    }

    let health: Health
    let agents: [String]?
    let processOwner: String?
    let processStates: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !health.canOpenSession {
                Text("Last known activity. Delivery not verified.")
            }
            if let agents {
                Text(agents.isEmpty ? "No bots reported." : "Bots: " + agents.joined(separator: ", "))
            } else {
                Text("Bot inventory unavailable.").foregroundStyle(Color.dockSecondaryText)
            }
            if let processOwner {
                Text("Last reported processes · \(processOwner)")
                if processStates.isEmpty { Text("No processes reported.") }
                let counts = Dictionary(grouping: processStates, by: { $0 }).mapValues(\.count)
                ForEach(counts.keys.sorted(), id: \.self) { state in
                    Text("↳ \(counts[state, default: 0]) · \(state)")
                }
            } else {
                Text("Focused process inventory unavailable.").foregroundStyle(Color.dockSecondaryText)
            }
        }
    }
}
