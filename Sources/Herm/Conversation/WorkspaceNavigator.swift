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

    fileprivate struct Row: Identifiable {
        let id: NavigatorLayout.Key
        let drag: SessionPaneDrag
        let host: String
        let session: HermesSession
        let project: String?
        let branch: String?
        let column: Int?
        var state: String { session.isWorking ? "Working" : session.hasUnreadUpdate ? "Unread" : "Other" }
        func metadata(showColumn: Bool) -> String {
            let count = session.messageCount
            let position = showColumn ? column.map { "Column \($0)" } : nil
            return [
                position, column == nil ? nil : host, project, branch, session.modelName,
                count == 1 ? "1 message" : "\(count) messages",
            ]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    @State private var presentationRevision = 0

    private var liveConversations: [DockModel] {
        let mounted = panes.panels.compactMap { panes.workspaceConversation(for: $0) ?? $0.chat.conversation }
        return mounted.isEmpty ? [panes.runtime ?? primary] : mounted
    }

    private var navigatorChanges: AnyPublisher<Void, Never> {
        var changes = [
            DockModel.changed(primary.$sessions), DockModel.changed(primary.$pinnedSessions),
            primary.sessionHistoryTotalChanges.eraseToAnyPublisher(),
            projects.projectPathsDidChange.eraseToAnyPublisher(),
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
        let columns =
            panes.panels.isEmpty ? [panes.currentChat?.navigatorKey] : panes.panels.map { $0.selected?.navigatorKey }
        func collect(_ sessions: [HermesSession], gateway: SecondaryGatewayWorkspace?) -> [Row] {
            let name = gateway?.settings.name ?? primary.gatewaySettings.name
            return sessions.compactMap { session in
                let drag = SessionPaneDrag(session: session, gatewayID: gateway?.id)
                guard !session.isHidden, let key = drag.destination.navigatorKey, seen.insert(key).inserted else {
                    return nil
                }
                let mounted = live.first {
                    $0.secondaryGatewaySettings?.id == key.gateway && $0.navigationSessionID == key.session
                        && ($0.sessionProfileID ?? "default") == key.profile
                }
                let workspace = mounted?.sessionWorkspace
                let path =
                    workspace?.repositoryPath ?? (gateway == nil ? projects.projectPathsBySessionID[session.id] : nil)
                let project =
                    gateway?.project(for: session)?.name
                    ?? path.map { URL(fileURLWithPath: $0, isDirectory: true).lastPathComponent }
                return Row(
                    id: key, drag: drag, host: name, session: session, project: project, branch: workspace?.branch,
                    column: columns.firstIndex(of: key).map { $0 + 1 })
            }
        }
        var result = collect(primary.sessions, gateway: nil)
        result += collect(primary.pinnedSessions, gateway: nil)
        for gateway in gateways.workspaces { result += collect(gateway.sidebarSessions, gateway: gateway) }
        let primaryID = primary.gatewaySettings.id
        return result.sorted { lhs, rhs in
            if lhs.column != rhs.column { return (lhs.column ?? .max) < (rhs.column ?? .max) }
            let left = lhs.id.gateway ?? primaryID
            let right = rhs.id.gateway ?? primaryID
            if left != right { return left < right }
            return (lhs.session.lastUpdatedAt ?? .distantPast) > (rhs.session.lastUpdatedAt ?? .distantPast)
        }
    }

    var body: some View {
        let _ = presentationRevision
        NavigatorBrowser(
            all: rows, panes: panes, primary: primary, gateways: gateways, canSplit: canSplit,
            hideInspector: hideInspector, revealTool: revealTool, reveal: reveal, close: close
        )
        .onReceive(navigatorChanges) { presentationRevision &+= 1 }
    }
}

/// Keep keyboard, drag and filter state below the construction of the ordered session inventory.
private struct NavigatorBrowser: View {
    typealias Row = WorkspaceNavigator.Row
    let all: [Row]
    @ObservedObject var panes: SessionPaneStore
    let primary: DockModel
    let gateways: GatewayWorkspaces
    let canSplit: Bool
    let hideInspector: () -> Void
    let revealTool: (SessionInspector.Section) -> Void
    let reveal: (UUID) -> Void
    let close: () -> Void

    @State private var state: String?
    @State private var host: String?
    @State private var project: String?
    @State private var branch: String?
    @State private var model: String?
    @State private var query = ""
    @State private var selected: [NavigatorLayout.Key] = []
    @State private var target: NavigatorLayout.Key?
    @State private var notice = ""
    @FocusState private var searching: Bool
    @State private var cursor: NavigatorLayout.Key?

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
        let visible = all.filter { matches($0) }
        let bounds =
            NSApp.keyWindow?.screen?.visibleFrame.size ?? NSScreen.main?.visibleFrame.size
            ?? CGSize(width: 920, height: 760)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Workspace").dockFont(.pageTitle, weight: .semibold)
                Text(coverage(all)).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).lineLimit(1)
                Spacer()

                if panes.panels.isEmpty, let saved = panes.lastLayout {
                    Button("Restore last layout") { install(saved, from: all) }
                        .buttonStyle(.dockSecondary).disabled(!canSplit)
                }
            }
            ScrollView(.horizontal) { breadcrumbs(all) }.fixedSize(horizontal: false, vertical: true)
            DockSearchField(
                placeholder: "Search chats, projects or hosts", text: $query, focus: $searching, onEscape: close
            )
            .onAppear { searching = true }
            .onChange(of: query) { cursor = nil }
            .onSubmit {
                if let row = visible.first(where: { $0.id == cursor }) ?? (visible.count == 1 ? visible.first : nil) {
                    open(row)
                }
            }
            .onMoveCommand { direction in
                guard !visible.isEmpty, direction == .up || direction == .down else { return }
                let index = visible.firstIndex { $0.id == cursor } ?? (direction == .down ? -1 : 0)
                cursor = visible[(index + (direction == .down ? 1 : -1) + visible.count) % visible.count].id
            }
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    filter("State", values: all.map(\.state), selection: $state)
                    hostFilter(all)
                    branchFilter(all)
                    filter("Model", values: all.compactMap { $0.session.modelName }, selection: $model)
                    let recent = panes.recentChats.compactMap { key in visible.first { $0.id == key } }
                    if !recent.isEmpty {
                        DockMenu {
                            ForEach(recent) { row in Button("\(row.host) · \(row.drag.title)") { open(row) } }
                        } label: {
                            filterLabel("Recent")
                        }
                    }
                }
            }.fixedSize(horizontal: false, vertical: true)
            Divider()
            if visible.isEmpty {
                NavigatorEmpty(
                    title: all.isEmpty ? "No chats loaded" : "No chats match these filters",
                    actionTitle: all.isEmpty ? "Back to workspace" : "Clear search and filters",
                    action: all.isEmpty ? close : resetFilters)
            } else {
                NavigatorStage(
                    rows: visible, column: \.column, hostID: hostID, host: \.host,
                    shares: panes.columnShares, cursor: cursor
                ) { row in
                    card(row, all: all)
                }
            }
            Divider()
            if !notice.isEmpty { Text(notice).dockFont(.metadata).accessibilityLabel(notice) }
            ScrollView(.horizontal) { layoutPicker(all) }.fixedSize(horizontal: false, vertical: true)
        }
        .dockPadding(14)
        .frame(width: min(700, max(340, bounds.width - 120)), height: min(600, max(410, bounds.height - 110)))
        .onExitCommand(perform: close)
    }

    private func resetFilters() {
        query = ""
        state = nil
        host = nil
        branch = nil
        project = nil
        model = nil
        searching = true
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
        guard let base else { return "\(scoped.count) loaded" }
        let total = max(local, base) + remote
        return "\(scoped.count) of \(total)\(partial ? "+" : "") chats"
    }

    @ViewBuilder private func breadcrumbs(_ all: [Row]) -> some View {
        if let current = all.first(where: { $0.id == panes.currentChat?.navigatorKey }) {
            HStack(spacing: 6) {
                Button(current.host) {
                    host = hostID(current)
                    branch = nil
                    project = nil
                }.buttonStyle(.dockHover)
                if let name = current.project {
                    DockIcon(.caretRight, size: 10).accessibilityHidden(true)
                    Button(name) {
                        host = hostID(current)
                        branch = nil
                        project = name
                    }.buttonStyle(.dockHover)
                }
                DockIcon(.caretRight, size: 10).accessibilityHidden(true)
                Button(current.drag.title) { open(current) }.buttonStyle(.dockHover)
                if let conversation = panes.commandConversation {
                    let workspace = SessionMessageTabs.shared.workspace(WorkspaceIdentity.session(conversation))
                    if let tab = workspace.tabs.first(where: { $0.id == workspace.selection }),
                        let name = tab.content.navigatorTitle
                    {
                        DockIcon(.caretRight, size: 10).accessibilityHidden(true)
                        Button(name) {
                            reveal(tab.id)
                            close()
                        }.buttonStyle(.dockHover)
                    }
                }
                if project != nil { Button("Clear project") { project = nil }.buttonStyle(.dockSecondary) }
            }.lineLimit(1).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
        }
    }

    private func filterLabel(_ title: String) -> some View {
        HStack(spacing: 4) {
            Text(title).dockFont(.body)
            DockIcon(.caretDown, size: 10).foregroundStyle(Color.dockSecondaryText)
        }.dockHoverInset()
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
                filterLabel(title)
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
                filterLabel("Branch")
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
                filterLabel("Host")
            }
        }
    }

    private func card(_ row: Row, all: [Row]) -> some View {
        let active = row.id == (cursor ?? panes.currentChat?.navigatorKey)
        let chosen = selected.contains(row.id)
        let selectable = panes.panels.isEmpty && fits(2)
        return Button {
            open(row)
        } label: {
            NavigatorTile(
                title: row.drag.title,
                status: row.state, metadata: row.metadata(showColumn: panes.panels.count > 1),
                isOpen: row.column != nil,
                active: active || chosen, targeted: target == row.id, selectable: selectable
            )
        }
        .buttonStyle(.dockHover)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityHint("Open chat on \(row.host)")
        .overlay(alignment: .trailing) {
            if selectable {
                Button {
                    toggle(row)
                } label: {
                    DockIcon(chosen ? .checkCircle : .plusCircle, size: 16, weight: chosen ? .fill : .regular)
                        .foregroundStyle(chosen ? Color.dockAccent : Color.dockSecondaryText)
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.dockHover).disabled(!chosen && !fits(selected.count + 1))
                .accessibilityLabel(
                    chosen ? "Remove \(row.drag.title) from split" : "Select \(row.drag.title) for split"
                )
                .help(chosen ? "Remove from split" : "Select for split")
            }
        }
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
                Button(chosen ? "Remove from split" : "Select for split") { toggle(row) }
                    .disabled(!chosen && !fits(selected.count + 1))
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

    private func toggle(_ row: Row) {
        if selected.contains(row.id) {
            selected.removeAll { $0 == row.id }
        } else if fits(selected.count + 1) {
            selected.append(row.id)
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
                Text(selected.isEmpty ? "Drag chats together or select with +." : "Select another chat to split.")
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
                    .dockHoverInset()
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
        case .output(let record):
            switch record.kind {
            case .link: "Link preview"
            case .image: "Image preview"
            case .file, .interactive: record.label
            }
        case .message: "Message preview"
        case .activity: "Activity preview"
        default: nil
        }
    }
}
