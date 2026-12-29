import Combine
import SwiftUI

/// Read existing projections only while the connection inspector is expanded.
struct GatewayTopology: View {
    let primary: DockModel
    let control: ControlCenterModel
    let workspaces: [SecondaryGatewayWorkspace]
    let open: (SecondaryGatewayWorkspace?, HermesSession) -> Void
    @State private var expanded = false

    var body: some View {
        DisclosureGroup("Machines, agents and live panes", isExpanded: $expanded) {
            if expanded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        GatewayBranch(model: primary, control: control, workspace: nil, panes: .shared, open: open)
                        ForEach(workspaces) { workspace in
                            Divider()
                            GatewayBranch(
                                model: workspace.model, control: workspace.control, workspace: workspace,
                                panes: workspace.panes, open: open)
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
    let model: DockModel
    let control: ControlCenterModel
    @State private var presentationRevision = 0
    let workspace: SecondaryGatewayWorkspace?
    @ObservedObject var panes: SessionPaneStore
    let open: (SecondaryGatewayWorkspace?, HermesSession) -> Void

    private var branchChanges: AnyPublisher<Void, Never> {
        var changes = [
            DockModel.changed(model.$hermesConnectionIssue), DockModel.changed(model.$isHermesConnected),
            DockModel.changed(model.$status), DockModel.changed(model.$isRestoringSession),
            DockModel.changed(model.$deliveryChecksInFlight), model.conversationQueueChanges.eraseToAnyPublisher(),
            DockModel.changed(model.$sessionAttention), DockModel.changed(control.$processes),
            control.processOwnerChanges.eraseToAnyPublisher(), model.botModeLoadChanges.eraseToAnyPublisher(),
        ]
        if workspace == nil { changes.append(DockModel.changed(model.$sessions)) }
        if model.isBotModeLoaded {
            let names = model.botMode.$inventory.map { $0.bots.map(\.name) }.removeDuplicates().dropFirst()
            changes.append(names.map { _ in () }.eraseToAnyPublisher())
        }
        if let chat = control.conversationModel {
            changes += [
                DockModel.changed(chat.$sessionID), DockModel.changed(chat.$sessionProfileID),
                DockModel.changed(chat.$currentSessionTitle),
            ]
        }
        changes.append(model.paneVisibilityChanges.eraseToAnyPublisher())
        for panel in panes.panels {
            if let projection = projection(for: panel) {
                changes.append(projection.paneVisibilityChanges.eraseToAnyPublisher())
            }
        }
        return Publishers.MergeMany(changes).eraseToAnyPublisher()
    }

    private func projection(for panel: SessionPaneStore.Panel) -> DockModel? {
        guard let chat = panel.chat.conversation, chat !== model,
            chat.secondaryGatewaySettings?.id == model.secondaryGatewaySettings?.id
        else { return nil }
        return chat
    }

    @ViewBuilder private func paneReport(_ chat: DockModel) -> some View {
        let count = chat.visibleTranscriptCoordinators.allObjects.count
        if count > 0 && chat.isPopoverVisible { GatewayPaneReport(model: chat, count: count) }
    }

    private var machine: String {
        switch model.gatewaySettings.endpoint {
        case .local: "This Mac"
        case .ssh(let host, _, _, _, _): host
        case .url(let url): URLComponents(string: url)?.host ?? "Remote host unavailable"
        }
    }

    private var health: GatewayHealthSummary.Health {
        .init(
            failed: workspace?.reachability == .unavailable || model.hermesConnectionIssue != nil,
            connected: model.isHermesConnected, offline: model.status == .offline,
            reconciling: model.reconcilingGateway || model.isRestoringSession || !model.deliveryChecksInFlight.isEmpty
                || workspace.map({ $0.reachability != .connected }) == true)
    }

    private var processOwner: String? {
        guard let chat = control.conversationModel, let id = chat.sessionID, id == control.processSessionID,
            id == control.verifiedProcessSessionID,
            chat.secondaryGatewaySettings?.id == model.secondaryGatewaySettings?.id
        else { return nil }
        return "\(chat.sessionProfileID ?? "Launch profile") → \(chat.currentSessionTitle ?? "Current chat")"
    }

    var body: some View {
        let _ = presentationRevision
        let sessions = (workspace?.sessions ?? model.sessions).filter { !$0.isHidden && $0.appearsInSessionList }
        let active = sessions.filter { $0.isWorking || decision($0) != nil }
        let agents = model.isBotModeLoaded ? model.botMode.bots.map(\.name) : []
        VStack(alignment: .leading, spacing: 5) {
            GatewayHealthSummary(
                machine: machine, gateway: model.gatewaySettings.name, health: health,
                agents: agents, processOwner: processOwner, processStates: control.processes.map(\.state))
            if active.isEmpty { Text("No active sessions reported.") }
            ForEach(active, id: \.scopedID) { session in
                Button {
                    guard health == .online else { return }
                    open(workspace, session)
                } label: {
                    Text(
                        "\(session.profileID ?? "Launch profile") → \(session.displayTitle) · \(decision(session) ?? "Working")"
                    )
                    .lineLimit(2)
                }.buttonStyle(.dockLink).disabled(health != .online)
            }
            paneReport(model)
            ForEach(panes.panels) { panel in
                if let chat = projection(for: panel) { paneReport(chat) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .onReceive(branchChanges) { presentationRevision &+= 1 }
    }

    private func decision(_ session: HermesSession) -> String? {
        guard let item = model.sessionAttention[session.id], item.ownerProfileID == session.profileID,
            item.status == .needsApproval || item.status == .needsClarification
        else { return nil }
        return item.status.label
    }
}

private struct GatewayPaneReport: View {
    let model: DockModel
    let count: Int
    @State private var presentationRevision = 0

    var body: some View {
        let _ = presentationRevision
        let reason =
            model.status == .needsApproval
            ? "pending decision"
            : model.isSending || model.status == .working ? "turn activity" : "new messages and session changes"
        Text("\(model.currentSessionTitle ?? "Chat") · \(count) visible transcript(s) · \(reason)")
            .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
            .onReceive(
                Publishers.MergeMany(
                    DockModel.changed(model.$currentSessionTitle), DockModel.changed(model.$status),
                    DockModel.changed(model.$isSending)
                )
            ) { presentationRevision &+= 1 }
    }
}
