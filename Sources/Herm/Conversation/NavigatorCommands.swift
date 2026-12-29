import SwiftUI

/// Only the current pane set and the focused conversation's open reading copies.
/// These IDs never enter action recents or browser history.
struct NavigatorCommand: Identifiable {
    let id: String
    let title: String
    let detail: String
    let icon: Ph
    var category = "Open"
    var enabled = true
    var shortcut: HermCommand?
    var live: NavigatorLivePreview?
    let run: @MainActor () -> Void

    static func matches(_ query: String, in rows: [Self]) -> [Self] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
        return rows.filter { row in
            let text = "\(row.title) \(row.detail) \(row.category)".lowercased()
            return terms.allSatisfy { text.contains($0) }
        }.sorted {
            $0.title.localizedCaseInsensitiveCompare(query) == .orderedSame
                && $1.title.localizedCaseInsensitiveCompare(query) != .orderedSame
        }
    }
}

extension DockPopover {
    func navigatorCommands(in panes: SessionPaneStore) -> [NavigatorCommand] {
        guard fullscreenSurface == .conversation || gatewayChatWorkspace != nil || fullscreenSurface == .bots else {
            return []
        }
        var rows: [NavigatorCommand] = []
        for (index, panel) in panes.panels.enumerated() {
            for tab in panel.tabs {
                guard let id = tab.paneID, let owner = panes.owner(of: tab) else { continue }
                let detail = "Column \(index + 1) · \(owner.gatewaySettings.name)"
                let mounted = panes.workspaceConversation(for: panel) ?? panel.chat.conversation
                rows.append(
                    NavigatorCommand(
                        id: "column:\(panel.id):\(id)", title: tab.title, detail: detail, icon: .chatCircle,
                        live: NavigatorLivePreview(mounted, for: tab.navigatorKey)
                    ) {
                        guard panes === commandPanes, panes.owner(of: tab) != nil else { return }
                        if fullscreenSurface == .conversation { selectSessionMode(.chat) }
                        panes.activate(id, in: panel.id)
                    })
            }
        }
        guard let conversation = panes.commandConversation else { return rows }
        let key = WorkspaceIdentity.session(conversation)
        let host = conversation.gatewaySettings.name
        let local = conversation.sharesMacWorkspace && conversation.secondaryGatewaySettings == nil
        if panes.panels.isEmpty, let chat = panes.currentChat {
            rows.append(
                NavigatorCommand(
                    id: "chat:" + key, title: chat.title, detail: "Conversation · " + host, icon: .chatCircle,
                    live: NavigatorLivePreview(conversation, for: chat.navigatorKey)
                ) {
                    if fullscreenSurface == .conversation { selectSessionMode(.chat) }
                    if isNarrowLayout && inspectorPanelIsVisible { toggleInspectorPanel() }
                    conversation.requestComposerFocus()
                })
        }
        for tab in SessionMessageTabs.shared.workspace(key).tabs {
            guard let title = tab.content.navigatorTitle else { continue }
            if case .pullRequest = tab.content, !local { continue }
            let detail: String
            switch tab.content {
            case .file: detail = "File"
            case .pullRequest: detail = "GitHub"
            default: detail = "Preview"
            }
            rows.append(
                NavigatorCommand(
                    id: "preview:" + tab.id.uuidString, title: title, detail: detail + " · " + host,
                    icon: tab.content.icon
                ) {
                    guard commandPanes.commandConversation === conversation,
                        WorkspaceIdentity.session(conversation) == key
                    else { return }
                    if fullscreenSurface == .conversation { selectSessionMode(.chat) }
                    revealNavigatorPreview(tab.id)
                })
        }
        guard local else { return rows }
        if let item = gitHubInspector.item(for: key)?.reference,
            let saved = WorkspacePresentationStore.shared.load(key),
            !saved.closed.split(separator: "|").contains(Substring(SessionInspector.Section.github.rawValue))
        {
            rows.append(
                NavigatorCommand(
                    id: item.id, title: item.title, detail: "GitHub · " + host, icon: .gitPullRequest
                ) {
                    guard commandPanes.commandConversation === conversation,
                        gitHubInspector.item(for: key)?.reference == item
                    else { return }
                    if fullscreenSurface == .conversation { selectSessionMode(.chat) }
                    showSessionRailInspector(.github, conversation: conversation)
                })
        }
        if let file = explorerSelection, file.scope == activeSessionRepositoryScope, conversation === model {
            rows.append(
                NavigatorCommand(
                    id: "editor:" + file.document.id, title: URL(fileURLWithPath: file.document.path).lastPathComponent,
                    detail: "Editor · " + host, icon: .folder
                ) {
                    guard file.scope == activeSessionRepositoryScope else { return }
                    selectSessionMode(.explorer)
                    ensureInspectorPanelVisible()
                })
        }
        return rows
    }
}
