import Combine
import SwiftUI

struct WorkspaceNavigator: View {
    @ObservedObject var panes: SessionPaneStore
    let primary: DockModel
    @ObservedObject var gateways: GatewayWorkspaces
    let projects: WorkspaceStore
    let canSplit: Bool
    let hideInspector: () -> Void
    let revealTool: (SessionInspector.Section) -> Void
    let reveal: (UUID) -> Void
    let close: () -> Void

    private struct Row: Identifiable {
        let id: NavigatorLayout.Key
        let drag: SessionPaneDrag
        let host: String
        let session: HermesSession
        let project: String?
        let branch: String?
        var state: String { session.isWorking ? "Working" : session.hasUnreadUpdate ? "Unread" : "Other" }
        var metadata: String {
            [branch, session.modelName, "\(session.messageCount) messages"].compactMap { $0 }.joined(separator: " · ")
        }
    }

    @State private var state: String?
    @State private var host: String?
    @State private var project: String?
    @State private var branch: String?
    @State private var model: String?
    @State private var query = ""
    @State private var selected: [NavigatorLayout.Key] = []
    @State private var target: NavigatorLayout.Key?
    @State private var notice = ""

    @State private var presentationRevision = 0

    private var liveConversations: [DockModel] {
        let mounted = panes.panels.compactMap { panes.workspaceConversation(for: $0) ?? $0.chat.conversation }
        return mounted.isEmpty ? [panes.runtime ?? primary] : mounted
    }

    private var navigatorChanges: AnyPublisher<Void, Never> {
        var changes = [
            DockModel.changed(primary.$sessions), DockModel.changed(primary.$pinnedSessions),
            primary.sessionHistoryTotalChanges.eraseToAnyPublisher(), DockModel.changed(projects.$tasks),
        ]
        for chat in liveConversations {
            changes += [
                DockModel.changed(chat.$sessionID), DockModel.changed(chat.$sessionStorageID),
                DockModel.changed(chat.$sessionProfileID), DockModel.changed(chat.$profileScopeID),
                DockModel.changed(chat.$sessionWorkspace),
            ]
        }
        return Publishers.MergeMany(changes).eraseToAnyPublisher()
    }

    private var rows: [Row] {
        var seen = Set<NavigatorLayout.Key>()
        let live = liveConversations
        func collect(_ sessions: [HermesSession], gateway: SecondaryGatewayWorkspace?) -> [Row] {
            let name = gateway?.settings.name ?? primary.gatewaySettings.name
            return sessions.compactMap { session in
                let drag = SessionPaneDrag(session: session, gatewayID: gateway?.id)
                guard !session.isHidden, let key = drag.destination.navigatorKey, seen.insert(key).inserted else {
                    return nil
                }
                let workspace = live.first {
                    $0.secondaryGatewaySettings?.id == key.gateway && $0.navigationSessionID == key.session
                        && ($0.sessionProfileID ?? "default") == key.profile
                }?.sessionWorkspace
                let path =
                    workspace?.repositoryPath ?? (gateway == nil ? projects.projectPathsBySessionID[session.id] : nil)
                let project =
                    gateway?.project(for: session)?.name ?? path.map { URL(fileURLWithPath: $0).lastPathComponent }
                return Row(
                    id: key, drag: drag, host: name, session: session, project: project, branch: workspace?.branch)
            }
        }
        var result = collect(primary.sessions + primary.pinnedSessions, gateway: nil)
        for gateway in gateways.workspaces { result += collect(gateway.sidebarSessions, gateway: gateway) }
        return result.sorted { ($0.session.lastUpdatedAt ?? .distantPast) > ($1.session.lastUpdatedAt ?? .distantPast) }
    }

    private func hostID(_ row: Row) -> String { row.id.gateway ?? primary.gatewaySettings.id }

    private func matches(_ row: Row) -> Bool {
        (state == nil || state == row.state) && (host == nil || host == hostID(row))
            && (branch == nil || branch == row.branch) && (project == nil || project == row.project)
            && (model == nil || model == row.session.modelName)
            && (query.isEmpty
                || [row.host, row.project, row.drag.title, row.branch, row.session.modelName]
                    .compactMap { $0 }.contains { $0.localizedCaseInsensitiveContains(query) })
    }

    var body: some View {
        let _ = presentationRevision
        let all = rows
        let visible = all.filter { matches($0) }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Workspace overview").dockFont(.pageTitle, weight: .semibold)
                Spacer()
                Text(coverage(all)).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                if panes.panels.isEmpty, let saved = panes.lastLayout {
                    Button("Restore last layout") { install(saved, from: all) }
                        .buttonStyle(.dockSecondary).disabled(!canSplit)
                }
            }
            breadcrumbs(all)
            HStack(spacing: 6) {
                DockSearchField(placeholder: "Search chats, projects or hosts", text: $query, onEscape: close)
                filter("State", values: all.map(\.state), selection: $state)
                hostFilter(all)
                branchFilter(all)
                filter("Model", values: all.compactMap { $0.session.modelName }, selection: $model)
            }
            let recent = panes.recentChats.compactMap { key in all.first { $0.id == key } }
            if !recent.isEmpty {
                HStack {
                    Text("Recent").dockFont(.metadata)
                    ForEach(recent.prefix(3)) { row in
                        Button("\(row.host) · \(row.drag.title)") { open(row) }.buttonStyle(.dockLink).lineLimit(1)
                    }
                }
            }
            Divider()
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 205), spacing: 8)], spacing: 8) {
                    ForEach(visible) { row in card(row, all: all) }
                }
                if visible.isEmpty { Text("No loaded chats match these filters.").dockFont(.body) }
            }
            Divider()
            if !notice.isEmpty { Text(notice).dockFont(.metadata).accessibilityLabel(notice) }
            layoutPicker(all)
        }
        .dockPadding(14)
        .frame(width: min(730, max(360, (NSScreen.main?.visibleFrame.width ?? 780) - 120)), height: 510)
        .onExitCommand(perform: close)
        .onReceive(navigatorChanges) { presentationRevision &+= 1 }
    }

    private func coverage(_ rows: [Row]) -> String {
        let scoped = rows.filter { host == nil || hostID($0) == host }
        let local = scoped.filter { $0.id.gateway == nil }.count
        let remote = scoped.count - local
        let includesPrimary = host == nil || host == primary.gatewaySettings.id
        let partial = gateways.workspaces.contains { gateway in
            (host == nil || host == gateway.id) && gateway.hasOlderSidebarSessions(profileID: nil)
        }
        let base: Int? = includesPrimary ? primary.sessionHistoryLastTotal : 0
        let total = base.map { String(max(local, $0) + remote) + (partial ? "+" : "") } ?? "unknown"
        let branchCount = scoped.filter { $0.branch != nil }.count
        return "\(scoped.count) loaded / \(total) total · \(branchCount) with branch"
    }

    @ViewBuilder private func breadcrumbs(_ all: [Row]) -> some View {
        if let current = all.first(where: { $0.id == panes.currentChat?.navigatorKey }) {
            HStack(spacing: 6) {
                Button(current.host) {
                    host = hostID(current)
                    branch = nil
                    project = nil
                }.buttonStyle(.dockLink)
                if let name = current.project {
                    Text("/")
                    Button(name) {
                        host = hostID(current)
                        branch = nil
                        project = name
                    }.buttonStyle(.dockLink)
                }
                Text("/")
                Button(current.drag.title) { open(current) }.buttonStyle(.dockLink)
                if let conversation = panes.commandConversation {
                    let workspace = SessionMessageTabs.shared.workspace(WorkspaceIdentity.session(conversation))
                    if let tab = workspace.tabs.first(where: { $0.id == workspace.selection }),
                        let name = tab.content.navigatorTitle
                    {
                        Text("/")
                        Button(name) {
                            reveal(tab.id)
                            close()
                        }.buttonStyle(.dockLink)
                    }
                }
                if project != nil { Button("Clear project") { project = nil }.buttonStyle(.dockSecondary) }
            }.lineLimit(1)
        }
    }

    @ViewBuilder private func filter(_ title: String, values: [String], selection: Binding<String?>) -> some View {
        let options = Set(values.filter { !$0.isEmpty }).sorted()
        if let value = selection.wrappedValue {
            Button("\(value) ×") { selection.wrappedValue = nil }.buttonStyle(.dockSecondary)
                .accessibilityLabel("Remove \(title) filter: \(value)")
        } else if !options.isEmpty {
            DockMenu {
                ForEach(options, id: \.self) { value in Button(value) { selection.wrappedValue = value } }
            } label: {
                Text(title).dockFont(.body)
            }
        }
    }

    @ViewBuilder private func branchFilter(_ all: [Row]) -> some View {
        let reported = all.filter { $0.branch?.isEmpty == false }
        if let host {
            filter("Branch", values: reported.filter { hostID($0) == host }.compactMap(\.branch), selection: $branch)
        } else if !reported.isEmpty {
            let hosts = Dictionary(grouping: reported) { hostID($0) }
            DockMenu {
                ForEach(hosts.keys.sorted(), id: \.self) { id in
                    let rows = hosts[id] ?? []
                    ForEach(Set(rows.compactMap(\.branch)).sorted(), id: \.self) { name in
                        Button("\(rows.first?.host ?? id) · \(name)") {
                            host = id
                            branch = name
                        }
                    }
                }
            } label: {
                Text("Branch").dockFont(.body)
            }
        }
    }

    @ViewBuilder private func hostFilter(_ all: [Row]) -> some View {
        let hosts = Dictionary(grouping: all) { hostID($0) }
        if let host {
            Button("\(hosts[host]?.first?.host ?? "Host") ×") {
                self.host = nil
                project = nil
                branch = nil
            }
            .buttonStyle(.dockSecondary).accessibilityLabel("Remove host filter")
        } else {
            DockMenu {
                ForEach(hosts.keys.sorted(), id: \.self) { id in
                    Button(hosts[id]?.first?.host ?? id) {
                        host = id
                        branch = nil
                    }
                }
            } label: {
                Text("Host").dockFont(.body)
            }
        }
    }

    private func card(_ row: Row, all: [Row]) -> some View {
        Button {
            open(row)
        } label: {
            NavigatorTile(
                title: row.drag.title, host: row.host, project: row.project,
                status: target == row.id ? "Split beside" : row.state,
                metadata: row.metadata, preview: row.session.displayPreview
            ).dockCard(
                padding: 0,
                isActive: target == row.id || selected.contains(row.id) || row.id == panes.currentChat?.navigatorKey)
        }
        .buttonStyle(.dockHover)
        .draggable(row.drag)
        .dropDestination(for: SessionPaneDrag.self) { items, _ in
            guard let drag = items.first, let source = all.first(where: { $0.drag == drag }),
                source.id != row.id, fits(2), panes.panels.isEmpty
            else { return false }
            split([row.id, source.id], shares: [0.5, 0.5], all: all)
            return true
        } isTargeted: { inside in
            target = inside && fits(2) && panes.panels.isEmpty ? row.id : nil
        }
        .contextMenu {
            if panes.panels.isEmpty, fits(2) {
                Button(selected.contains(row.id) ? "Remove from split" : "Select for split") {
                    if selected.contains(row.id) {
                        selected.removeAll { $0 == row.id }
                    } else if selected.count < 3 {
                        selected.append(row.id)
                    }
                }
            }
            if !panes.projectedSessionIDs.contains(row.drag.destination.paneID ?? "") {
                ForEach(0..<max(1, panes.panels.count), id: \.self) { index in
                    Button("Add as tab · Column \(index + 1)") { dock(row, .tab(index)) }
                }
                let next = max(1, panes.panels.count)
                if fits(next + 1) { Button("New column \(next + 1)") { dock(row, .newPanel(next)) } }
            }
        }
    }

    private func fits(_ count: Int) -> Bool {
        canSplit && count <= SessionPaneStore.maxColumns
            && panes.rowWidth >= CGFloat(count) * SessionPaneStore.minColumnWidth + CGFloat(count - 1)
                * DockLayout.paneDivider
    }

    private func layoutPicker(_ all: [Row]) -> some View {
        HStack {
            if !panes.panels.isEmpty {
                Text("Open a chat or use its menu to dock it in a column.")
            } else if !fits(2) {
                Text("Widen the chat area to split conversations.")
            } else if selected.count < 2 {
                Text("Drag a chat onto another to split, or select chats from their menus.")
            } else {
                Text("\(selected.count) selected")
                let equal = Array(repeating: CGFloat(1) / CGFloat(selected.count), count: selected.count)
                let options: [[CGFloat]] =
                    selected.count == 2 && panes.rowWidth >= 701
                    ? [equal, [0.4, 0.6], [0.6, 0.4]] : [equal]
                ForEach(options.indices, id: \.self) { i in
                    Button {
                        split(selected, shares: options[i], all: all)
                    } label: {
                        NavigatorLayoutGlyph(shares: options[i])
                    }.buttonStyle(.dockSecondary).disabled(!fits(selected.count))
                        .accessibilityLabel(["Equal columns", "Wider right column", "Wider left column"][i])
                }
            }
            Spacer()
            if !selected.isEmpty {
                Button("Clear selection") { selected = [] }.buttonStyle(.dockSecondary)
            } else if fits(2), panes.commandConversation?.navigationSessionID != nil {
                DockMenu {
                    Button("Chat + Timeline") {
                        revealTool(.timeline)
                        close()
                    }
                    Button("Chat + Artifacts") {
                        revealTool(.artifacts)
                        close()
                    }
                } label: {
                    HStack {
                        NavigatorLayoutGlyph(shares: [0.6, 0.4])
                        Text("Chat + tool")
                    }
                }
            }
        }.dockFont(.metadata)
    }

    private func split(_ keys: [NavigatorLayout.Key], shares: [CGFloat], all: [Row]) {
        guard fits(keys.count) else { return }
        install(.init(columns: keys.map { [$0] }, selections: keys, active: 0, shares: shares), from: all)
    }

    private func install(_ layout: NavigatorLayout, from all: [Row]) {
        let inventory = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0.drag.destination) })
        let expected = layout.columns.joined().count
        guard !layout.resolved(available: Set(inventory.keys)).columns.isEmpty else {
            notice = "Saved chats are not loaded. Load their gateways or older history and try again."
            return
        }
        hideInspector()
        let count = panes.install(layout, inventory: inventory)
        if count == expected && count > 0 {
            close()
        } else {
            notice = "Skipped \(expected - count) chats: not loaded, unavailable or open in another window."
        }
    }

    private func dock(_ row: Row, _ target: SessionPaneTarget) {
        panes.open(row.drag.destination, target: target)
        close()
    }

    private func open(_ row: Row) {
        panes.visit(row.drag.destination)
        close()
    }
}

extension SessionPaneStore {
    func visit(_ destination: QuickDestination) {
        guard let id = destination.paneID else { return }
        if let panel = panels.first(where: { $0.tabs.contains { $0.navigatorKey == destination.navigatorKey } }) {
            activate(id, in: panel.id)
        } else if currentChat?.navigatorKey != destination.navigatorKey {
            open(destination, target: .tab(activeIndex))
        }
    }
}

extension SessionPreviewContent {
    var navigatorTitle: String? {
        switch self {
        case .file(let url): url.isFileURL ? url.lastPathComponent : nil
        case .pullRequest(let reference): reference.title
        case .output(let record): record.label
        case .message: "Message preview"
        case .activity: "Activity preview"
        default: nil
        }
    }
}
