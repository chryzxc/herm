import SwiftUI

/// A session-local navigation trail; stored row references survive paging and remounts.
struct ConversationBranchLink {
    let parent: QuickDestination
    let messageID: UUID
    let excerpt: String
    let reference: StoredMessageReference?

    @MainActor static func panes(for model: DockModel) -> SessionPaneStore? {
        if let id = model.secondaryGatewaySettings?.id {
            return GatewayWorkspaces.shared.workspace(id)?.panes
        }
        return .shared
    }

    @MainActor func goBack(from child: DockModel) {
        guard let id = parent.sessionID, let panes = Self.panes(for: child),
            child.secondaryGatewaySettings?.id == parent.gatewayID
        else { return }
        if let panel = panes.panels.first(where: { $0.tabs.contains(where: { $0.sessionKey == parent.sessionKey }) }),
            let key = parent.paneID
        {
            panes.activate(key, in: panel.id)
            if let owner = panes.commandConversation {
                Task { @MainActor in
                    _ = await owner.sessionResumeTask?.value
                    await reveal(in: owner)
                }
            }
            return
        }
        Task { @MainActor in
            let session = HermesSession(
                id: id, profileID: parent.profileID, title: parent.title, preview: "",
                startedAt: nil, messageCount: 0, source: HermesFeatureIDs.sessionSource)
            _ = await child.resumeSession(session, reportFailure: true)
            await reveal(in: child)
        }
    }

    @MainActor private func reveal(in owner: DockModel) async {
        guard owner.navigationSessionID == parent.sessionID, owner.secondaryGatewaySettings?.id == parent.gatewayID,
            (owner.sessionProfileID ?? owner.profileScopeID ?? "default") == (parent.profileID ?? "default")
        else { return }
        if owner.messages.contains(where: { $0.id == messageID }) {
            owner.sidebarMessageJump.send(messageID)
        } else if let reference {
            let pin = PinnedMessage(rowID: reference.rowID, uid: reference.uid, role: "assistant", preview: "")
            if let target = await owner.messageID(forPin: pin) { owner.sidebarMessageJump.send(target) }
        }
    }
}

struct ConversationBranchReturn: View {
    let model: DockModel
    var body: some View {
        if let id = model.navigationSessionID, let panes = ConversationBranchLink.panes(for: model),
            let link = panes.branchLinks[
                QuickDestination(
                    profileID: model.sessionProfileID ?? model.profileScopeID,
                    sessionID: id, gatewayID: model.secondaryGatewaySettings?.id
                ).sessionKey]
        {
            Button("↩ Parent · \(link.parent.title) · \(link.excerpt)") { link.goBack(from: model) }
                .buttonStyle(.dockLink).lineLimit(1).help("Return to the parent message")
        }
    }
}
