import SwiftUI

struct DesktopActions: View {
    let model: DockModel
    @State private var localScreenSupported = false

    var body: some View {
        if let session = model.workflowSession, let gateway = model.gateway, let id = model.sessionID {
            let profile = session.profileID ?? model.profileScopeID ?? "default"
            VStack(spacing: 0) {
                if !gateway.isLocal || localScreenSupported {
                    RemoteActions(
                        gateway: gateway, access: gateway.computerAccess, profile: profile, session: id,
                        machine: model.gatewaySettings.name
                    ).id([model.gatewaySettings.id, profile, id])
                }
            }
            .task(id: [
                gateway.connectionIdentity.uuidString, profile, gateway.desktopBase == nil ? "offline" : "online",
            ]) {
                localScreenSupported = false
                guard gateway.isLocal, gateway.desktopBase != nil else { return }
                // A local gateway may host a Linux sandbox even when the Mac cannot host a desktop.
                let state = try? await gateway.request(
                    HermesFeatureIDs.ID.displayStatus.rawValue, params: ["profile": profile])
                guard !Task.isCancelled else { return }
                localScreenSupported = state?["supported"] as? Bool == true
            }
        }
    }
}

private struct RemoteActions: View {
    let gateway: HermesGateway
    @ObservedObject var access: ComputerAccess
    let profile: String
    let session: String
    let machine: String
    private struct Screen: Identifiable { let id: UUID }
    @State private var screen: Screen?
    @State private var confirming = false
    @State private var identity: UUID?
    @State private var enabling: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(machine).foregroundStyle(Color.dockMetadataText).lineLimit(1)
                Spacer()
                Button("Agent screen") {
                    screen = Screen(id: gateway.connectionIdentity)
                }
                .disabled(gateway.desktopBase == nil)
                .help("Watch the agent’s virtual desktop. Your mouse and keyboard stay local until you take control.")
                if !gateway.isLocal {
                    if access.scope != nil {
                        Button("Stop Mac access") { access.disable(gateway) }
                            .help("Stop accepting command requests from this chat on this Mac.")
                    } else {
                        Button("Use this Mac…") {
                            identity = gateway.connectionIdentity
                            confirming = true
                        }.disabled(access.busy || gateway.desktopBase == nil)
                            .help("Let this chat request commands on this Mac. Each command needs your approval.")
                    }
                }
            }.buttonStyle(.dockCompact)
            if !access.message.isEmpty { Text(access.message) }
            if let scope = access.scope, scope.session == session, scope.profile == profile {
                Text("\(profile) on \(machine) → \(ProcessInfo.processInfo.hostName) · Ask every time")
                if let approval = access.pending {
                    Text(approval.title).dockFont(.body, weight: .semibold)
                    ScrollView {
                        Text(verbatim: approval.details).monospaced().textSelection(.enabled).frame(
                            maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 180)
                    HStack {
                        Button("Deny") { access.decide(false, id: approval.id) }
                            .help("Reject this request without turning off future requests.")
                        Button("Allow once") { access.decide(true, id: approval.id) }
                            .help(
                                "Approve only the request shown above. Commands run as you and return output to the agent."
                            )
                    }.buttonStyle(.dockCompact).id(approval.id)
                }
            }
        }.dockFont(.metadata).dockPadding(8)
            .foregroundStyle(Color.dockPrimaryText).tint(Color.dockAccent).background(Color.dockSurface)
            .dockSheet(item: $screen) { target in
                AgentScreen(
                    gateway: gateway, profile: profile, identity: target.id,
                    presented: Binding(
                        get: { screen?.id == target.id }, set: { if !$0 && screen?.id == target.id { screen = nil } }))
            }
            .confirmationDialog(
                "Allow \(profile) on \(machine) to request commands on this Mac?", isPresented: $confirming,
                titleVisibility: .visible, presenting: identity
            ) { identity in
                Button("Ask for each command") {
                    enabling = Task { [identity] in
                        guard gateway.isCurrentConnection(identity), !Task.isCancelled else { return }
                        await access.enable(ComputerScope(profile: profile, session: session), gateway: gateway)
                    }
                }
            } message: { _ in
                Text(
                    "Shares this Mac’s hostname, user name, paths and system details with this gateway. Approved commands run as you, outside a sandbox, and send output back. Access ends when you leave this chat or disconnect."
                )
            }
            .onDisappear {
                enabling?.cancel()
                if access.scope?.session == session && access.scope?.profile == profile { access.disable(gateway) }
            }
    }
}
