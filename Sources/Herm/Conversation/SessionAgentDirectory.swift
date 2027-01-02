import Combine
import SwiftUI
import UniformTypeIdentifiers

struct SessionAgentDrag: Codable, Transferable {
    let gateway: String
    let id: String
    /// The agent's main chat, so the same drag can also open it in split view.
    var split: SessionPaneDrag?

    static let pasteboardType = "io.github.chryzxc.Herm.sidebar-agent"
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(
            contentType: UTType(exportedAs: pasteboardType, conformingTo: .data))
        // The condition keeps the fallback from ever being exported.
        ProxyRepresentation(exporting: { (agent: Self) in
            agent.split ?? SessionPaneDrag(sessionID: "", profileID: nil, title: "")
        })
        .exportingCondition { $0.split != nil }
    }

    @MainActor func drop(on target: String, gateway: String, bots: [BotSummary], order: DockProfilePickerOrder) -> Bool
    {
        guard self.gateway == gateway, id != target else { return false }
        let visible = order.ordered(bots)
        guard let from = visible.firstIndex(where: { $0.id == id }),
            let to = visible.firstIndex(where: { $0.id == target })
        else { return false }
        order.move(id, relativeTo: target, after: from < to, in: visible)
        return true
    }
}

struct SessionAgentDetail: Equatable {
    let preview: String?
    let date: Date?

    init(bot: BotSummary, status: BotActivityStatus, work: [BotLiveWork], latest: HermesSession?) {
        date = Self.date(bot: bot, latest: latest)
        preview = Self.preview(bot: bot, status: status, work: work)
    }

    static func date(bot: BotSummary, latest: HermesSession?) -> Date? {
        [bot.lastActive, bot.chat?.lastActive, latest?.lastUpdatedAt].compactMap { $0 }.max()
    }

    static func preview(bot: BotSummary, status: BotActivityStatus, work: [BotLiveWork]) -> String? {
        // The agent row stands for its main chat; work in its other sessions shows on their own rows.
        let live = work.first {
            $0.profileID == bot.id && $0.status == status
                && ($0.sessionID == nil || $0.sessionID == bot.chat?.sessionID)
        }
        let candidates: [String?]
        switch (status, live) {
        case (.blocked, let live?): candidates = [live.detail, live.title]
        case (.working, let live?): candidates = [live.detail, live.title, "Working"]
        default: candidates = [bot.chat?.preview, bot.preview, bot.title]
        }
        return candidates.lazy.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }
}

/// Index one gateway update once. Only the preview reads the observed work,
/// so a tool step avoids reordering folders or laying out unrelated histories.
@MainActor @Observable
final class SessionAgentWork {
    @Observable fileprivate final class Entry {
        var rows: [BotLiveWork]
        init(_ rows: [BotLiveWork]) { self.rows = rows }
    }

    private var entries: [String: Entry] = [:]

    func update(_ work: [BotLiveWork]) {
        let grouped = Dictionary(grouping: work, by: \.profileID)
        for id in entries.keys where grouped[id] == nil { entries.removeValue(forKey: id) }
        for (id, rows) in grouped {
            if let entry = entries[id] {
                if entry.rows != rows { entry.rows = rows }
            } else {
                entries[id] = Entry(rows)
            }
        }
    }

    subscript(_ id: String) -> [BotLiveWork] { entries[id]?.rows ?? [] }
}

private struct SessionAgentLivePreview: View {
    let work: SessionAgentWork
    let bot: BotSummary
    let status: BotActivityStatus

    var body: some View {
        if let preview = SessionAgentDetail.preview(bot: bot, status: status, work: work[bot.id]) {
            Text(preview).dockFont(.metadata)
        }
    }
}

extension Binding where Value == Set<String> {
    func agentGatewayExpanded(_ id: String) -> Binding<Bool> {
        Binding<Bool>(
            get: { !wrappedValue.contains(id) },
            set: { expanded in
                if expanded { wrappedValue.remove(id) } else { wrappedValue.insert(id) }
            })
    }
}

/// One gateway per directory. Profile and session IDs are local to that gateway.
struct SessionAgentDirectory<SessionRow: View>: View {
    @ObservedObject var order: DockProfilePickerOrder
    let sort: ChatListSort
    let gateway: SecondaryGatewayWorkspace?
    let runtime: DockModel
    let roster: BotModeModel
    let bots: [BotSummary]
    let sessions: [HermesSession]
    let scope: String?
    let showsGatewayHeader: Bool
    /// Mixed lists mark each avatar with its gateway, since no section header names it.
    var gatewayBadge: AgentGatewayBadge?
    let prefix: String
    let source: GatewayBotListSource
    @ObservedObject var folders: BotFolderStore
    let query: String
    @Binding var renameRequest: String?
    let selectedRoomID: String?
    let panes: SessionPaneStore
    let openRoom: (String) -> Void
    @State private var localRoomStatus = GatewayRoomStatus.loading
    /// Set when this directory draws one stretch of a Mixed list that combines gateways.
    var run: AgentDirectoryRun? = nil
    @State private var revision = 0
    let selectedID: String?
    let style: DockThemePalette
    @Binding var isExpanded: Bool
    @Binding var collapsed: Set<String>
    @Binding var limits: [String: Int]
    let open: (BotSummary) -> Void
    let create: (BotSummary) -> Void
    @ViewBuilder let row: (HermesSession) -> SessionRow
    @State private var localWork = SessionAgentWork()
    private var work: SessionAgentWork { run?.work ?? localWork }
    @State private var grouping = SidebarAgentSessions()
    @State private var editingBot: BotSummary?
    @Environment(\.dockWorkspaceScale) private var workspaceScale

    private var roomStatus: GatewayRoomStatus { run?.roomStatus.wrappedValue ?? localRoomStatus }
    private var leads: Bool { run?.isLead != false }

    var body: some View {
        let _ = revision
        let store = roster.groupChats
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let groups = run?.groups ?? grouping.groups(sessions, scopeProfileID: runtime.profileScopeID, bots: bots)
        let content =
            run?.content
            ?? AgentDirectoryContent.make(
                order: order, bots: bots, roster: roster, folders: folders, scope: scope, query: query, sort: sort,
                groups: groups, prefix: prefix)
        let visible = content.visible
        let rooms = content.rooms
        let board = roster.activity
        VStack(spacing: 0) {
            if showsGatewayHeader {
                let working = visible.filter { board.status(of: $0.id) == .working }.count
                DockSectionHeader(
                    title: source.name, count: rooms.count + visible.count,
                    isExpanded: needle.isEmpty ? $isExpanded : nil,
                    style: style, titleRole: .navigation
                ) {
                    if roomStatus == .loading && rooms.isEmpty && (isExpanded || !needle.isEmpty) {
                        DockLoadingIndicator().controlSize(.mini)
                            .help("Loading group chats…").accessibilityLabel("Loading group chats")
                    }
                    if working > 0 {
                        DockActivityIndicator(state: .running, role: .compact)
                        Text("\(working) working").dockFont(.metadata).foregroundStyle(style.secondaryText)
                    }
                }
                .dockPadding(.trailing, 8)
            } else if leads && roomStatus == .loading && rooms.isEmpty && visible.isEmpty {
                DockLoadingIndicator().controlSize(.mini).accessibilityLabel("Loading group chats")
            }
        }
        .onChange(of: leads, initial: true) { _, active in
            if active { work.update(runtime.liveBotWork) }
        }
        .onReceive(leads ? runtime.liveBotWorkUpdates : Empty().eraseToAnyPublisher()) {
            work.update(runtime.liveBotWork)
        }
        .modifier(
            AgentDirectoryLead(
                enabled: leads, source: source, roster: roster, folders: folders,
                status: run?.roomStatus ?? $localRoomStatus)
        )
        .onReceive(run == nil ? store.sidebarInventoryChanges : Empty().eraseToAnyPublisher()) { _ in revision &+= 1 }
        .dockSheet(item: $editingBot) { bot in
            BotProfileEditorSheet(model: roster, bot: roster.botsByID[bot.id] ?? bot) {
                Task {
                    await roster.refreshNow(force: true)
                    await roster.loadAvatars()
                    await roster.loadRuntimeConfigs(force: true)
                }
            }
        }
        if !showsGatewayHeader || isExpanded || !needle.isEmpty {
            let items = content.items
            if leads && items.isEmpty && roomStatus == .ready && (folders.folders.isEmpty || !needle.isEmpty) {
                Text(needle.isEmpty ? "No agents or group chats" : "No matching agents or groups")
                    .dockFont(.metadata).foregroundStyle(style.secondaryText)
            } else if leads && roomStatus != .ready && roomStatus != .loading {
                roomStatus.notice(
                    empty: rooms.isEmpty, searching: !needle.isEmpty, gateway: gatewayBadge.map { _ in source.name })
            }
            let sections = content.sections
            let directory = run.map { content.directory.restricted(to: $0.ids) } ?? content.directory
            if !needle.isEmpty {
                ForEach(directory.root) { result in
                    if case .item(let item) = result { entry(item, groups: groups, board: board) }
                }
            } else {
                BotFolderRoster(
                    folders: folders, gatewayID: source.gatewayID, visibleBots: bots, style: style,
                    sections: sections, directory: directory, renameRequest: $renameRequest,
                    mixedPlace: run?.place, mixedStep: run?.step
                ) { item in
                    entry(item, groups: groups, board: board)
                }
            }
        }
    }

    @ViewBuilder private func entry(
        _ item: BotChatsItem, groups: [String: [HermesSession]], board: BotActivityBoard
    ) -> some View {
        switch item {
        case .room(let room, let date):
            GroupChatSidebarRow(
                room: room, store: roster.groupChats, botMode: roster, style: style,
                isSelected: selectedRoomID == room.id
                    || panes.shownSessionIDs.contains(QuickDestination.groupRoomTabID(room.id)),
                date: date, onOpen: { openRoom(room.id) }, isConnected: roomStatus != .offline,
                onSplit: source.gatewayID == nil ? { panes.open(SessionPaneDrag(room: room)) } : nil,
                onPopOut: source.gatewayID == nil
                    ? { ConversationWindowStore.shared.open(SessionPaneDrag(room: room).destination) } : nil
            )
            .botRoomFolderDraggable(room, gatewayID: source.gatewayID)
        case .bot(let bot):
            let key = prefix + bot.id
            let children = groups[bot.id] ?? []
            let hasHistory = gateway?.hasOlderSidebarSessions(profileID: bot.id) == true
            let loading = gateway?.loadingSidebarHistory(profileID: bot.id) == true
            let expanded = !collapsed.contains(key) && (!children.isEmpty || loading)
            VStack(alignment: .leading, spacing: 0) {
                // The menu belongs to the agent row, not the sessions nested under it.
                agent(bot, board: board, latest: children.first, expanded: expanded, hasHistory: hasHistory)
                    .dockContextMenu {
                        Button("Agent settings", icon: .gear) { editingBot = bot }
                            .disabled(roster.deletingBotID == bot.id)
                        BotFolderMoveMenu(itemID: item.id, folders: folders) { renameRequest = $0 }
                    }
                if expanded {
                    let shown = Array(children.prefix(limits[key] ?? 2))
                    ForEach(shown) { session in
                        row(session)
                            .dockPadding(.leading, 40)
                            .background(alignment: .leading) {
                                SessionAgentBranch(last: session.id == shown.last?.id)
                                    .stroke(style.secondaryText.opacity(0.45), lineWidth: 1)
                                    .frame(width: 12)
                                    .dockPadding(.leading, 28)
                                    .allowsHitTesting(false)
                            }
                    }
                    if children.count > 2 || hasHistory {
                        let more = SidebarPage.additional(visible: shown.count, total: children.count)
                        let fetch = more == 0 && hasHistory
                        Button {
                            if fetch, let gateway {
                                limits[key] = shown.count + SidebarPage.size
                                Task { await gateway.loadOlderSidebarSessions(profileID: bot.id) }
                            } else {
                                limits[key] = SidebarPage.next(visible: shown.count, total: children.count)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if loading {
                                    DockLoadingIndicator(size: 12).accessibilityHidden(true)
                                    Text("Loading sessions…")
                                } else {
                                    Text(fetch ? "Show more" : more == 0 ? "Show fewer" : "Show \(more) more")
                                }
                            }
                        }
                        .buttonStyle(.dockPaginationLink)
                        .disabled(loading)
                        .dockPadding(.leading, 52)
                    }
                }
            }
            .dockPadding(.bottom, 6)
        }
    }

    private func agent(
        _ bot: BotSummary, board: BotActivityBoard, latest: HermesSession?, expanded: Bool, hasHistory: Bool
    ) -> some View {
        let status = board.status(of: bot.id)
        let selected = selectedID == bot.id
        let split = SessionPaneDrag(bot: bot, gatewayID: source.gatewayID)
        let tools = latest != nil || hasHistory ? 2 : 1
        func toggle() {
            let key = prefix + bot.id
            if expanded {
                collapsed.insert(key)
            } else {
                collapsed.remove(key)
                if latest == nil, let gateway {
                    Task { await gateway.loadOlderSidebarSessions(profileID: bot.id) }
                }
            }
        }
        return AgentRowHover { hovered in
            HStack(spacing: 2) {
                let canMove = sort == .manual && query.isEmpty
                // A tap action, not a Button: a Button's mouse tracking swallows the drag.
                HStack(spacing: 10) {
                    BotAvatarView(
                        bot: bot, imageData: roster.avatarImages[bot.id], size: 36,
                        animatesToolRing: true, mood: board.mood(for: bot.id)
                    )
                    .modifier(AgentRowMotion())
                    .overlay(alignment: .bottomTrailing) { gatewayBadge.offset(x: 2, y: 2) }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(bot.name).dockFont(.rowTitle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if status == .working || status == .blocked {
                            SessionAgentLivePreview(work: work, bot: bot, status: status)
                                .foregroundStyle(style.secondaryText)
                        } else if let preview = SessionAgentDetail.preview(bot: bot, status: status, work: []),
                            !expanded || preview != latest?.displayTitle
                        {
                            Text(preview).dockFont(.metadata).foregroundStyle(style.secondaryText)
                        }
                    }.lineLimit(1)
                }
                .contentShape(Rectangle())
                .dockHoverable()
                // Tap and drag sit inside focus and accessibility, as on the Bots page, so the drag starts.
                .dockTapAction { open(bot) }
                .modifier(
                    AgentDragSource(
                        canMove: canMove, bot: bot, avatar: roster.avatarImages[bot.id],
                        drag: SessionAgentDrag(gateway: prefix, id: bot.id, split: split))
                )
                .focusable()
                .focusEffectDisabled()
                .onKeyPress(.return) {
                    open(bot)
                    return .handled
                }
                .onKeyPress(.space) {
                    open(bot)
                    return .handled
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(selected ? .isSelected : [])
                // The hover-only buttons, for VoiceOver and keyboard users who never hover.
                .accessibilityAction(named: "New chat") { create(bot) }
                .accessibilityActions {
                    if tools > 1 { Button(expanded ? "Collapse sessions" : "Expand sessions") { toggle() } }
                }
                .help(
                    (gatewayBadge == nil ? "Open \(bot.name)" : "Open \(bot.name) on \(source.name)")
                        + (canMove ? ", or drag to reorder" : "")
                        + (split == nil ? "" : ". Drag into the chat to split.")
                )
                VStack(alignment: .trailing, spacing: 0) {
                    HStack(spacing: 4) {
                        if status == .blocked {
                            Text("Waiting").foregroundStyle(style.warning)
                        }
                        if let date = SessionAgentDetail.date(bot: bot, latest: latest) {
                            SidebarSessionAge(date: date).foregroundStyle(style.metadataText)
                        }
                    }
                    .dockFont(.metadata)
                    .fixedSize()
                    // Space stays reserved so hovering never reflows the name; the buttons mount
                    // only on hover or selection, because their hover trackers on every row cost each scroll frame.
                    Color.clear
                        .frame(
                            width: DockWorkspaceScale.points(
                                CGFloat(tools) * 26 + CGFloat(tools - 1) * 2, scale: workspaceScale),
                            height: DockWorkspaceScale.points(26, scale: workspaceScale)
                        )
                        .overlay(alignment: .trailing) {
                            if hovered || selected {
                                DockToolGroup {
                                    DockIconButton(
                                        icon: .notePencil, label: "New chat with " + bot.name, hasBackground: false,
                                        size: 26, style: style
                                    ) {
                                        create(bot)
                                    }
                                    if tools > 1 {
                                        DockIconButton(
                                            icon: expanded ? .caretDown : .caretRight,
                                            label: (expanded ? "Collapse " : "Expand ") + bot.name + " sessions",
                                            hasBackground: false, size: 26, style: style
                                        ) {
                                            toggle()
                                        }
                                    }
                                }
                                .fixedSize()
                            }
                        }
                }
            }
            .dockPadding(.leading, 10)
            .dockPadding(.trailing, DockSidebarListMetrics.sessionInset)
            .dockPadding(.vertical, 4)
            .dockSelectionBackground(
                DockThemeShape(cornerRadius: DockControlMetrics.cornerRadius), active: selected,
                fill: style.selectedFill, allowsInvert: false, theme: style.theme)
        }
    }
}

struct AgentRowMotion: ViewModifier {
    @Environment(\.dockHostVisible) private var hostVisible
    @State private var inView = false

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.environment(\.dockHostVisible, hostVisible && inView)
                .onScrollVisibilityChange(threshold: 0.01) { visible in inView = visible }
        } else {
            content
        }
    }
}

enum AgentDirectoryContent {
    typealias Projection = (
        visible: [BotSummary], rooms: [GroupRoom], items: [BotChatsItem],
        sections: (folders: [BotFolderSection], loose: [BotChatsItem]), directory: BotDirectoryOrder
    )
    /// The agents, group chats and folders one gateway shows, in display order.
    @MainActor static func make(
        order: DockProfilePickerOrder, bots: [BotSummary], roster: BotModeModel, folders: BotFolderStore,
        scope: String?, query: String, sort: ChatListSort, groups: [String: [HermesSession]], prefix: String
    ) -> Projection {
        let store = roster.groupChats
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = order.ordered(bots).filter {
            (scope == nil || $0.id == scope) && (needle.isEmpty || $0.name.localizedCaseInsensitiveContains(needle))
        }
        let rooms = store.rooms.filter {
            BotChatsOrdering.includes($0, profile: scope)
                && (needle.isEmpty || $0.name.localizedCaseInsensitiveContains(needle))
        }
        let items =
            BotChatsOrdering.items([], rooms: rooms.map { ($0, store.lastMessages[$0.id]?.date ?? $0.updatedAt) })
            + visible.map(BotChatsItem.bot)
        let sections = BotChatsOrdering.sections(
            items, folders: folders.folders, botSections: folders.botSections, isSearching: !needle.isEmpty)
        let directory = BotDirectoryOrder(
            sections: sections, order: order, gateway: prefix, sort: sort, sessions: groups)
        return (visible, rooms, items, sections, directory)
    }
}

/// One stretch of a Mixed agent list that comes from a single gateway.
struct AgentDirectoryRun {
    let bots: [BotSummary]
    let groups: [String: [HermesSession]]
    let content: AgentDirectoryContent.Projection
    let work: SessionAgentWork
    /// This gateway's top-level entry IDs in the stretch, in order.
    let ids: [String]
    /// A gateway's first stretch refreshes its group chats and shows its notices.
    let isLead: Bool
    let roomStatus: Binding<GatewayRoomStatus>
    /// Places a dragged top-level entry beside one of this stretch's keys, or after the stretch for nil.
    let place: (DirectoryDrag, _ target: String?, _ after: Bool) -> Void
    let step: (String, AccessibilityAdjustmentDirection) -> Void
}

/// Group-chat refresh and folder sync run once per gateway, not once per stretch.
private struct AgentDirectoryLead: ViewModifier {
    let enabled: Bool
    let source: GatewayBotListSource
    let roster: BotModeModel
    let folders: BotFolderStore
    let status: Binding<GatewayRoomStatus>

    func body(content: Content) -> some View {
        if enabled {
            content
                .modifier(GatewayRoomRefresh(source: source, store: roster.groupChats, status: status))
                .onChange(of: roster.bots, initial: true) { _, value in folders.sync(value, model: roster) }
        } else {
            content
        }
    }
}

/// One hover tracker per agent row, so its tools can mount only while the pointer is on it.
private struct AgentRowHover<Content: View>: View {
    @ViewBuilder let content: (Bool) -> Content
    @State private var hovered = false

    var body: some View {
        content(hovered).onHover { hovered = $0 }
    }
}

/// The local or remote mark on an agent avatar when several gateways share one list.
struct AgentGatewayBadge: View {
    let isLocal: Bool

    var body: some View {
        DockIcon(isLocal ? .desktop : .globe, size: 10, color: .dockSecondaryText)
            .dockPadding(2)
            .background(Circle().fill(Color.dockSurface))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Reorders the agent in manual order; either way its main chat can be dragged into a split.
private struct AgentDragSource: ViewModifier {
    let canMove: Bool
    let bot: BotSummary
    let avatar: Data?
    let drag: SessionAgentDrag

    func body(content: Content) -> some View {
        if canMove {
            // An explicit preview: snapshotting the live, animated avatar can cancel the drag.
            content.draggable(drag) {
                SidebarReorderDragPreview(title: bot.name) {
                    BotAvatarView(bot: bot, imageData: avatar, size: 18, animated: false)
                }
            }
            .modifier(DockDragCursor(isEnabled: true, isDragging: false))
        } else {
            content.sessionPaneDraggable(drag.split)
        }
    }
}

private struct SessionAgentBranch: Shape {
    let last: Bool

    func path(in rect: CGRect) -> Path {
        let y = rect.height * 0.33
        var path = Path()
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: 0, y: max(0, y - 6)))
        path.addQuadCurve(to: CGPoint(x: 6, y: y), control: CGPoint(x: 0, y: y))
        path.addLine(to: CGPoint(x: rect.width, y: y))
        if !last {
            path.move(to: .zero)
            path.addLine(to: CGPoint(x: 0, y: rect.height))
        }
        return path
    }
}

/// One `SidebarAgentSessions` per gateway prefix, so a Mixed list's date order reuses grouping work.
@MainActor final class MixedAgentGroupings {
    private var byPrefix: [String: SidebarAgentSessions] = [:]
    private var workByPrefix: [String: SessionAgentWork] = [:]

    func work(for prefix: String) -> SessionAgentWork {
        if let cached = workByPrefix[prefix] { return cached }
        let work = SessionAgentWork()
        workByPrefix[prefix] = work
        return work
    }

    func groups(
        _ prefix: String, _ sessions: [HermesSession], scopeProfileID: String?, bots: [BotSummary]
    ) -> [String: [HermesSession]] {
        let grouping = byPrefix[prefix] ?? SidebarAgentSessions()
        byPrefix[prefix] = grouping
        return grouping.groups(sessions, scopeProfileID: scopeProfileID, bots: bots)
    }
}

/// A stretch of consecutive Mixed entries from one gateway. The first stretch per gateway leads:
/// it owns that gateway's refresh and notices. A gateway with no entries still gets an empty lead.
struct MixedAgentRuns: Equatable {
    let prefix: String
    let ids: [String]
    let isLead: Bool
    var id: String { prefix + "#" + (ids.first ?? "") }

    static func split(_ entries: [(prefix: String, id: String)], prefixes: [String]) -> [MixedAgentRuns] {
        var runs: [(prefix: String, ids: [String])] = []
        for entry in entries {
            if runs.last?.prefix == entry.prefix {
                runs[runs.count - 1].ids.append(entry.id)
            } else {
                runs.append((entry.prefix, [entry.id]))
            }
        }
        var led = Set<String>()
        var result = runs.map { run in
            MixedAgentRuns(prefix: run.prefix, ids: run.ids, isLead: led.insert(run.prefix).inserted)
        }
        result += prefixes.filter { !led.contains($0) }.map { MixedAgentRuns(prefix: $0, ids: [], isLead: true) }
        return result
    }
}
