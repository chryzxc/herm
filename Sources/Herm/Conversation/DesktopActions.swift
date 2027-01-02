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
                        machine: model.gatewaySettings.name, openScreen: { model.revealInspector(.agentScreen) }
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
    let openScreen: () -> Void
    @State private var confirming = false
    @State private var identity: UUID?
    @State private var enabling: Task<Void, Never>?

    private func tools(labels: Bool) -> some View {
        DockToolGroup {
            Button(action: openScreen) {
                HStack(spacing: DockSpacing.tight) {
                    DockIcon(.monitor, size: 14)
                    if labels { Text("Screen") }
                }.frame(minHeight: ComposerControlLabel.hitSize).dockPadding(.horizontal, DockSpacing.tight)
            }
            .buttonStyle(.dockHover)
            .disabled(gateway.desktopBase == nil)
            .accessibilityLabel("Agent screen")
            .help(
                "Watch the agent’s screen in the side panel. Your mouse and keyboard stay local until you take control."
            )

            if !gateway.isLocal {
                if access.scope != nil {
                    Button("Stop Mac access") { access.disable(gateway) }
                        .help("Stop accepting command requests from this chat on this Mac.")
                } else {
                    Button {
                        identity = gateway.connectionIdentity
                        confirming = true
                    } label: {
                        HStack(spacing: DockSpacing.tight) {
                            DockIcon(.laptop, size: 14)
                            if labels { Text("Use this Mac…") }
                        }.frame(minHeight: ComposerControlLabel.hitSize).dockPadding(
                            .horizontal, DockSpacing.tight)
                    }
                    .accessibilityLabel("Use this Mac…")
                    .disabled(access.busy || gateway.desktopBase == nil)
                    .help("Let this chat request commands on this Mac. Each command needs your approval.")
                }
            }
        }
        .buttonStyle(.dockHover)
        .fixedSize()
    }

    private var accessStatus: some View {
        let host = ProcessInfo.processInfo.hostName
        let name = host.hasSuffix(".local") ? String(host.dropLast(6)) : host
        return HStack(spacing: DockSpacing.tight) {
            DockIcon(.laptop, size: 14)
                .accessibilityHidden(true)
            Text("Can request commands on \(name)")
                .lineLimit(1)
                .truncationMode(.middle)
            Text("Asks every time")
                .fixedSize()
                .dockPill()
        }
        .foregroundStyle(Color.dockMetadataText)
        .dockPadding(.bottom, DockSpacing.tight)
        .accessibilityElement(children: .combine)
        .help("\(profile) on \(machine) can request commands on \(host). Each command needs your approval.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: DockSpacing.control) {
                HStack(spacing: DockSpacing.tight) {
                    DockIcon(gateway.isLocal ? .laptop : .hardDrives, size: 14)
                        .accessibilityHidden(true)
                    Text(verbatim: machine)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .foregroundStyle(Color.dockMetadataText)
                .help(machine)
                .frame(minWidth: 96, maxWidth: .infinity, alignment: .leading)

                ViewThatFits(in: .horizontal) {
                    tools(labels: true)
                    tools(labels: false)
                }
            }
            if !access.message.isEmpty { Text(access.message) }
            if let scope = access.scope, scope.session == session, scope.profile == profile {
                accessStatus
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
        }
        .dockFont(.metadata)
        .dockPadding(.horizontal, DockSpacing.group)
        .dockPadding(.vertical, DockSpacing.micro)
        .foregroundStyle(Color.dockPrimaryText)
        .tint(Color.dockAccent)
        .dockConfirmation(
            "Allow \(profile) on \(machine) to request commands on this Mac?", isPresented: $confirming,
            presenting: identity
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
