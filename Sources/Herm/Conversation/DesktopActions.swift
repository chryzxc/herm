import SwiftUI

struct DesktopActions: View {
    let model: DockModel
    @State private var stale = false
    @ObservedObject private var review = ObservedRequestChanges.shared

    var body: some View {
        if let session = model.workflowSession, let gateway = model.gateway {
            if gateway.isLocal, model.secondaryGatewaySettings == nil,
                let comparison = review.comparisons.last(where: {
                    $0.origin.sessionID == session.id && ($0.origin.profileID ?? "default") == (session.profileID ?? "default")
                }) {
                Button("Review last turn · \(comparison.patches.count) files") {
                    Task {
                        let current = await review.current(for: session, replyID: String(comparison.completionRowID))
                        guard model.workflowSession?.id == session.id else { return }
                        guard current?.id == comparison.id else { stale = true; return }
                        review.requestedReview = ObservedReviewRequest(session: session, path: comparison.path, comparison: current)
                    }
                }.buttonStyle(.dockCompact).help("Includes other local edits made during this turn.")
                .alert("Repository changed since this turn", isPresented: $stale) {
                    Button("OK") {}
                } message: { Text("Open the repository review to see current changes.") }
            } else if !gateway.isLocal, let id = model.sessionID {
                let profile = session.profileID ?? model.profileScopeID ?? "default"
                RemoteActions(gateway: gateway, access: gateway.computerAccess, profile: profile, session: id,
                    machine: model.gatewaySettings.name).id([model.gatewaySettings.id, profile, id])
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
    @State private var showingScreen = false
    @State private var confirming = false
    @State private var identity = UUID()
    @State private var enabling: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(machine).foregroundStyle(Color.dockMetadataText).lineLimit(1)
                Spacer()
                Button("Agent screen") { identity = gateway.connectionIdentity; showingScreen = true }
                if access.scope != nil {
                    Button("Stop Mac access") { access.disable(gateway) }
                } else {
                    Button("Use this Mac…") { confirming = true }.disabled(access.busy || gateway.desktopBase == nil)
                }
            }.buttonStyle(.dockCompact)
            if !access.message.isEmpty { Text(access.message) }
            if let scope = access.scope, scope.session == session, scope.profile == profile {
                Text("\(profile) on \(machine) → \(ProcessInfo.processInfo.hostName) · Ask every time")
                if let approval = access.pending {
                    Text(approval.title).dockFont(.body, weight: .semibold)
                    ScrollView {
                        Text(verbatim: approval.details).monospaced().textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 180)
                    HStack {
                        Button("Deny") { access.decide(false, id: approval.id) }
                        Button("Allow once") { access.decide(true, id: approval.id) }
                    }.id(approval.id)
                }
            }
        }.dockFont(.metadata).dockPadding(8)
            .dockSheet(isPresented: $showingScreen) {
                AgentScreen(gateway: gateway, profile: profile, identity: identity, presented: $showingScreen)
            }
            .confirmationDialog("Allow \(profile) on \(machine) to request commands on this Mac?", isPresented: $confirming,
                titleVisibility: .visible) {
                Button("Ask for each command") {
                    enabling = Task {
                        guard !Task.isCancelled else { return }
                        await access.enable(ComputerScope(profile: profile, session: session), gateway: gateway)
                    }
                }
            } message: {
                Text("Shares this Mac’s hostname, user name, paths and system details with this gateway. Approved commands run as you, outside a sandbox, and send output back. Access ends when you leave this chat or disconnect.")
            }
            .onDisappear {
                enabling?.cancel()
                if access.scope?.session == session && access.scope?.profile == profile { access.disable(gateway) }
            }
    }
}
