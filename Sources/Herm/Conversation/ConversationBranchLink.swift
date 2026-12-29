import SwiftUI

/// A session-local navigation trail; stored row references survive paging and remounts.
struct ConversationBranchLink {
    let parent: QuickDestination
    let messageID: UUID
    let reference: StoredMessageReference?

    @MainActor static func panes(for model: DockModel) -> SessionPaneStore? {
        if let id = model.secondaryGatewaySettings?.id {
            return GatewayWorkspaces.shared.workspace(id)?.panes
        }
        return .shared
    }

    @MainActor func goBack(from child: DockModel) {
        guard let id = parent.sessionID, let panes = Self.panes(for: child),
            child.secondaryGatewaySettings?.id == parent.gatewayID else { return }
        if let panel = panes.panels.first(where: { $0.tabs.contains(where: { $0.paneID == parent.paneID }) }),
            let key = parent.paneID
        {
            panes.activate(key, in: panel.id)
            if let owner = panes.workspaceConversation(for: panel) ?? panel.chat.conversation,
                owner.navigationSessionID == id, owner.messages.contains(where: { $0.id == messageID })
            {
                owner.sidebarMessageJump.send(messageID)
            }
            return
        }
        Task { @MainActor in
            let session = HermesSession(id: id, profileID: parent.profileID, title: parent.title, preview: "",
                startedAt: nil, messageCount: 0, source: HermesFeatureIDs.sessionSource)
            _ = await child.resumeSession(session, reportFailure: true)
            guard child.navigationSessionID == id else { return }
            if let reference {
                let pin = PinnedMessage(rowID: reference.rowID, uid: reference.uid, role: "assistant", preview: "")
                if let target = await child.messageID(forPin: pin) { child.sidebarMessageJump.send(target) }
            } else if child.messages.contains(where: { $0.id == messageID }) {
                child.sidebarMessageJump.send(messageID)
            }
        }
    }
}

struct ConversationBranchReturn: View {
    let model: DockModel
    var body: some View {
        if let id = model.navigationSessionID, let panes = ConversationBranchLink.panes(for: model),
            let key = QuickDestination(profileID: model.sessionProfileID ?? model.profileScopeID,
                sessionID: id, gatewayID: model.secondaryGatewaySettings?.id).paneID,
            let link = panes.branchLinks[key]
        {
            Button("↩ Parent · \(link.parent.title)") { link.goBack(from: model) }
                .buttonStyle(.dockLink).lineLimit(1).help("Return to the parent message")
        }
    }
}
