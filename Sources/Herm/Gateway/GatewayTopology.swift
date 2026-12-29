import SwiftUI

/// Read existing projections only while the connection inspector is expanded.
struct GatewayTopology: View {
    let primary: DockModel
    let workspaces: [SecondaryGatewayWorkspace]
    let open: (SecondaryGatewayWorkspace?, HermesSession) -> Void
    @State private var expanded = false

    var body: some View {
        DisclosureGroup("Machines, agents and live panes", isExpanded: $expanded) {
            if expanded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        GatewayBranch(model: primary, workspace: nil, panes: .shared, open: open)
                        ForEach(workspaces) { workspace in
                            Divider()
                            GatewayBranch(model: workspace.model, workspace: workspace, panes: workspace.panes, open: open)
                        }
                    }
                }.frame(height: 208)
            }
        }
        .disclosureGroupStyle(DockDisclosureGroupStyle())
        .dockFont(.body)
    }
}

private struct GatewayBranch: View {
    @ObservedObject var model: DockModel
    let workspace: SecondaryGatewayWorkspace?
    @ObservedObject var panes: SessionPaneStore
    let open: (SecondaryGatewayWorkspace?, HermesSession) -> Void

    private var machine: String {
        switch model.gatewaySettings.endpoint {
        case .local: "This Mac"
        case .ssh(let host, _, _, _, _): host
        case .url(let url): URLComponents(string: url)?.host ?? "Remote host unavailable"
        }
    }

    private var health: String {
        if workspace?.reachability == .unavailable || model.hermesConnectionIssue != nil { return "Connection failed" }
        guard model.isHermesConnected else { return model.status == .offline ? "Offline" : "Connecting" }
        if model.reconcilingGateway || model.isRestoringSession || !model.deliveryChecksInFlight.isEmpty
            || workspace.map({ $0.reachability != .connected }) == true { return "Reconciling" }
        return "Online"
    }

    var body: some View {
        let sessions = (workspace?.sessions ?? model.sessions).filter { !$0.isHidden && $0.appearsInSessionList }
        let active = sessions.filter { $0.isWorking || decision($0) != nil }
        let agents = model.isBotModeLoaded ? model.botMode.bots.map(\.name) : []
        VStack(alignment: .leading, spacing: 5) {
            Text("\(machine) → \(model.gatewaySettings.name)").fontWeight(.semibold)
            Text("Hermes Agent · \(health)").foregroundStyle(Color.dockSecondaryText)
            if health != "Online" { Text("Last known activity. Delivery not verified.") }
            if !agents.isEmpty { Text("Bots: " + agents.joined(separator: ", ")) }
            if active.isEmpty { Text("No active sessions reported.") }
            ForEach(active, id: \.scopedID) { session in
                Button {
                    guard health == "Online" else { return }
                    open(workspace, session)
                } label: {
                    Text("\(session.profileID ?? "Launch profile") → \(session.displayTitle) · \(decision(session) ?? "Working")")
                        .lineLimit(2)
                }.buttonStyle(.dockLink).disabled(health != "Online")
            }
            GatewayPaneReport(model: model)
            ForEach(panes.panels) { panel in
                if let projection = panel.chat.conversation, projection !== model,
                    projection.secondaryGatewaySettings?.id == model.secondaryGatewaySettings?.id {
                    GatewayPaneReport(model: projection)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func decision(_ session: HermesSession) -> String? {
        guard let item = model.sessionAttention[session.id], item.ownerProfileID == session.profileID,
            item.status == .needsApproval || item.status == .needsClarification else { return nil }
        return item.status.label
    }
}

private struct GatewayPaneReport: View {
    @ObservedObject var model: DockModel
    var body: some View {
        let count = model.visibleTranscriptCoordinators.allObjects.count
        if count > 0 && model.isPopoverVisible {
            let reason = model.status == .needsApproval ? "pending decision" :
                model.isSending || model.status == .working ? "turn activity" : "new messages and session changes"
            Text("\(model.currentSessionTitle ?? "Chat") · \(count) visible transcript(s) · \(reason)")
                .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
        }
    }
}
