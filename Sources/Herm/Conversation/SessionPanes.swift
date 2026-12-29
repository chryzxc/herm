import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// A sidebar session dragged toward the chat area to open beside the primary conversation.
struct SessionPaneDrag: Codable, Equatable, Transferable {
    let sessionID: String
    let profileID: String?
    let title: String
    var gatewayID: String?
    static let pasteboardType = NSPasteboard.PasteboardType("io.github.chryzxc.Herm.session-pane")
    static let contentType = UTType(exportedAs: pasteboardType.rawValue, conformingTo: .data)

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: contentType)
    }

    var destination: QuickDestination {
        QuickDestination(profileID: profileID, sessionID: sessionID, title: title, gatewayID: gatewayID)
    }
}

extension SessionPaneDrag {
    init(session: HermesSession, gatewayID: String? = nil) {
        self.init(
            sessionID: session.id, profileID: session.profileID, title: session.displayTitle, gatewayID: gatewayID)
    }

    /// A group chat room. Rooms are not Hermes sessions; the tab id carries the room id.
    init(room: GroupRoom) {
        self.init(sessionID: QuickDestination.groupRoomTabID(room.id), profileID: nil, title: room.name)
    }

    /// A Bot's canonical chat; nil until Hermes has created it (the roster then only knows its title).
    init?(bot: BotSummary, gatewayID: String? = nil) {
        guard let chat = bot.chat else { return nil }
        self.init(sessionID: chat.sessionID, profileID: chat.profileID, title: bot.name, gatewayID: gatewayID)
    }
}

extension QuickDestination {
    var navigatorKey: NavigatorLayout.Key? {
        guard groupRoomID == nil, let sessionID, !sessionID.isEmpty else { return nil }
        return .init(gateway: gatewayID, profile: profileID ?? "default", session: sessionID)
    }

    // ponytail: rooms ride the session-keyed tab model behind an id prefix; give tabs a
    // real kind if more non-session tab types appear.
    static let groupRoomPrefix = "group-room:"
    /// The tab (and detached-window) id that stands for a group room.
    static func groupRoomTabID(_ roomID: String) -> String { groupRoomPrefix + roomID }
    var groupRoomID: String? {
        guard gatewayID == nil, let id = sessionID, id.hasPrefix(Self.groupRoomPrefix) else { return nil }
        return String(id.dropFirst(Self.groupRoomPrefix.count))
    }
}

extension View {
    /// Lets a sidebar row be dragged into the chat area to open in split view.
    @ViewBuilder
    func sessionPaneDraggable(
        _ drag: SessionPaneDrag?, isEnabled: Bool = true, pinnedDrag: PinnedSessionDrag? = nil
    ) -> some View {
        if let pinnedDrag, isEnabled {
            draggable(pinnedDrag) {
                SidebarReorderDragPreview(title: pinnedDrag.session.title, icon: .pushPin)
            }
            .modifier(DockDragCursor(isEnabled: true, isDragging: false))
        } else if let drag, pinnedDrag == nil, isEnabled {
            draggable(drag) {
                HStack(spacing: 8) {
                    // A bot always shows its avatar beside its name; a group chat its group mark.
                    if drag.gatewayID == nil,
                        let (bot, avatar) = BotMentions.mainChatBot(drag.sessionID, profileID: drag.profileID)
                    {
                        BotAvatarView(bot: bot, imageData: avatar, size: 22, animated: false, mood: .happy)
                    } else {
                        DockIcon(
                            drag.destination.groupRoomID == nil ? .chatCircle : .usersThree, size: 14,
                            weight: .fill, color: .dockPrimaryText)
                    }
                    Text(drag.title)
                        .dockFont(.navigation, weight: .semibold)
                        .lineLimit(1)
                        .frame(maxWidth: 260, alignment: .leading)
                }
                .dockCard(padding: 10, isActive: true)
                // Upright, with room around it: the preview is rasterized to its own bounds, so a
                // tilt or a flush border clips the card's corners, stroke and shadow.
                .dockDragPreviewChrome()
            }
            .modifier(DockDragCursor(isEnabled: isEnabled, isDragging: false))
        } else {
            self
        }
    }
}

/// Where a dropped session lands: a new column at a slot, or a tab in an existing column.
enum SessionPaneTarget: Hashable {
    case newPanel(Int)
    case tab(Int)
}

/// What opening a session does once duplicates are accounted for.
enum SessionPaneResolution: Equatable {
    case newPanel(Int)
    case addTab(Int)
    case select(panel: Int, tab: Int)
}

/// The workspace column uses the shared model. Other columns keep a live
/// projection of their selected tab. Focus selects the header and inspector.
@MainActor
final class SessionPaneStore: ObservableObject {
    static let shared = SessionPaneStore()
    var branchLinks: [String: ConversationBranchLink] = [:]
    nonisolated static let maxColumns = 3
    /// The unsplit primary column keeps this id once split, so it never re-animates in.
    nonisolated static let baseColumnID = "session-pane-base"
    /// Set by `performDrop` and cleared on the next `dropEntered`, so the late update AppKit
    /// can deliver after a drop cannot re-arm the tab/column hints.
    var dropPerformed = false

    @MainActor struct Panel: Identifiable {
        var id = UUID().uuidString
        var tabs: [QuickDestination]
        var selectedID: String?
        let chat = EdgeQuickConversationModel(preservesTabDrafts: true)
        var selected: QuickDestination? { tabs.first { $0.paneID == selectedID } }
        var usesWorkspaceConversation: Bool { id == SessionPaneStore.baseColumnID }
    }

    /// Empty while unsplit; otherwise 2...3 columns, or 1 column holding several tabs.
    @Published private(set) var panels: [Panel] = []
    var splitLayoutChanges: AnyPublisher<Bool, Never> {
        $panels.map { $0.count > 1 }.removeDuplicates().eraseToAnyPublisher()
    }
    private var previousPanelID: String?
    @Published private(set) var activeIndex = 0 {
        willSet { if newValue != activeIndex, let panel = activePanel { previousPanelID = panel.id } }
    }
    func togglePreviousPanel() {
        guard let panel = panels.first(where: { $0.id == previousPanelID }), let tab = panel.selectedID else { return }
        activate(tab, in: panel.id)
    }
    @Published private(set) var focusedProjection: DockModel?
    weak var runtime: DockModel?
    var gatewayRuntime: (String?) -> DockModel? = { GatewayWorkspaces.shared.paneRuntime($0) }

    func owner(of destination: QuickDestination) -> DockModel? {
        if let runtime,
            destination.gatewayID == runtime.secondaryGatewaySettings?.id
                || destination.gatewayID == runtime.gatewaySettings.id
        {
            return runtime
        }
        return gatewayRuntime(destination.gatewayID)
    }

    func workspaceConversation(for panel: Panel) -> DockModel? {
        guard panel.usesWorkspaceConversation, let runtime else { return nil }
        guard let destination = panel.selected else { return runtime }
        return destination.groupRoomID == nil && destination.gatewayID == runtime.secondaryGatewaySettings?.id
            ? runtime : nil
    }
    /// Sidebar status of every open tab; bound by the window shell.
    let tabStatus = SessionPaneTabStatusModel()
    private var showsBotsLayout = false
    private var parkedLayouts: [Bool: (panels: [Panel], activeIndex: Int, shares: [CGFloat])] = [:]
    private var layoutRestoreTask: Task<Void, Never>?
    var columnShares: [CGFloat] = []
    var rowWidth: CGFloat = 0
    private(set) var recentChats: [NavigatorLayout.Key] = []
    var currentChat: QuickDestination? {
        if let activePanel { return activePanel.selected }
        return runtime?.navigationSessionID.map(primaryDestination)
    }

    func recordVisit() {
        guard let key = currentChat?.navigatorKey else { return }
        recentChats.removeAll { $0 == key }
        recentChats.insert(key, at: 0)
        recentChats = Array(recentChats.prefix(8))
    }

    func preserveReaders() {
        let conversations = panels.compactMap { workspaceConversation(for: $0) ?? $0.chat.conversation }
        for model in panels.isEmpty ? [runtime].compactMap({ $0 }) : conversations {
            NotificationCenter.default.post(name: .preserveWorkspaceReader, object: model)
        }
    }
    private var layoutKey: String? {
        runtime.map { "chat-columns:\($0.gatewaySettings.id):\(showsBotsLayout ? "bots" : "chats")" }
    }

    var lastLayout: NavigatorLayout? {
        guard let layoutKey, let data = WorkspacePresentationStore.shared.defaultsData(layoutKey) else { return nil }
        return try? JSONDecoder().decode(NavigatorLayout.self, from: data)
    }

    func rememberLayout() {
        guard let layoutKey, panels.count > 1 else { return }
        let columns = panels.map { $0.tabs.compactMap(\.navigatorKey) }
        let selections = panels.compactMap { $0.selected?.navigatorKey }
        guard selections.count == panels.count else { return }
        let layout = NavigatorLayout(
            columns: columns, selections: selections, active: activeIndex,
            shares: Self.fractions(columnShares, count: panels.count))
        if let data = try? JSONEncoder().encode(layout) {
            WorkspacePresentationStore.shared.saveData(data, identity: layoutKey)
        }
    }

    /// Assemble from a fresh inventory only. Never replace a live split and its parked drafts.
    func install(_ layout: NavigatorLayout, inventory: [NavigatorLayout.Key: QuickDestination]) -> Int {
        guard panels.isEmpty, let runtime else { return 0 }
        let available = inventory.filter { key, tab in
            key == tab.navigatorKey && owner(of: tab) != nil && ConversationWindowStore.shared.window(for: tab) == nil
        }
        let resolved = layout.resolved(available: Set(available.keys))
        guard !resolved.columns.isEmpty else { return 0 }
        let tabs = resolved.columns.map { keys in keys.compactMap { available[$0] } }
        let ids = tabs.flatMap { $0.compactMap(\.paneID) }
        guard Set(ids).count == ids.count else { return 0 }
        let primary = runtime.navigationSessionID.flatMap { primaryDestination($0).navigatorKey }
        let base = resolved.columns.firstIndex { column in primary.map(column.contains) ?? false } ?? 0
        columnShares = resolved.shares
        panels = tabs.indices.map { index in
            Panel(
                id: index == base ? Self.baseColumnID : UUID().uuidString, tabs: tabs[index],
                selectedID: available[resolved.selections[index]]?.paneID)
        }
        activeIndex = resolved.active
        for index in panels.indices { load(index, passive: true) }
        updateFocusedProjection()
        return ids.count
    }

    var activePanel: Panel? { panels.indices.contains(activeIndex) ? panels[activeIndex] : nil }

    /// An unavailable tab or a group room must not send chat commands to the workspace behind it.
    var commandConversation: DockModel? {
        guard let activePanel else { return runtime }
        return focusedProjection ?? workspaceConversation(for: activePanel)
    }

    var commandGatewayID: String? {
        if let tab = activePanel?.selected { return tab.gatewayID }
        return runtime?.secondaryGatewaySettings?.id
    }

    private var workspacePanelIndex: Int? { panels.firstIndex(where: \.usesWorkspaceConversation) }

    func focusWorkspaceConversation() {
        if let index = workspacePanelIndex {
            if activeIndex != index { activeIndex = index }
            if let destination = panels[index].selected, destination.groupRoomID == nil,
                workspaceConversation(for: panels[index]) == nil
            {
                panels[index].chat.park()
                panels[index].selectedID = runtime?.navigationSessionID.flatMap { id in
                    let paneID = primaryDestination(id).paneID
                    return panels[index].tabs.contains { $0.paneID == paneID } ? paneID : nil
                }
            }
        } else if panels.indices.contains(activeIndex) {
            let base = Panel(id: Self.baseColumnID, tabs: [], selectedID: nil)
            if panels.count < Self.maxColumns {
                activeIndex += 1
                panels.insert(base, at: activeIndex)
            } else {
                panels[activeIndex].chat.shutdown()
                panels[activeIndex] = base
            }
        }
        updateFocusedProjection()
    }

    // A sidebar reminder targets the strip alone. Publishing a panel change here
    // would also invalidate the live transcripts and their composers.
    let tabSpotlights = PassthroughSubject<String, Never>()

    func spotlightOpenSession(_ sessionID: String, profileID: String?, gatewayID: String?) -> Bool {
        let identity = ProfileScopedID(profileID: profileID ?? "default", resourceID: sessionID)
        for panel in panels {
            guard
                let tab = panel.tabs.first(where: {
                    $0.gatewayID == gatewayID && $0.groupRoomID == nil && $0.sessionID == sessionID
                        && ProfileScopedID(profileID: $0.profileID ?? "default", resourceID: sessionID) == identity
                }), let id = tab.paneID
            else { continue }
            tabSpotlights.send(id)
            return true
        }
        return false
    }

    @discardableResult
    func focusOpenSession(
        _ sessionID: String, profileID: String?, includeWorkspace: Bool = true,
        beforeActivation: ((DockModel) -> Void)? = nil
    ) -> Bool {
        guard let index = panelIndex(for: sessionID, profileID: profileID, includeWorkspace: includeWorkspace) else {
            return false
        }
        let key = QuickDestination(
            profileID: profileID, sessionID: sessionID, gatewayID: runtime?.secondaryGatewaySettings?.id)
        if let id = key.paneID {
            if let projection = panels[index].chat.conversation { beforeActivation?(projection) }
            activate(id, at: index)
        }
        return true
    }

    func hasOpenSession(_ sessionID: String, profileID: String?) -> Bool {
        panelIndex(for: sessionID, profileID: profileID, includeWorkspace: true) != nil
    }

    private func panelIndex(for sessionID: String, profileID: String?, includeWorkspace: Bool) -> Int? {
        let identity = ProfileScopedID(profileID: profileID, resourceID: sessionID)
        return panels.firstIndex { panel in
            (includeWorkspace || !panel.usesWorkspaceConversation)
                && panel.tabs.contains {
                    $0.gatewayID == runtime?.secondaryGatewaySettings?.id && $0.sessionID == sessionID
                        && ProfileScopedID(profileID: $0.profileID, resourceID: sessionID)
                            == identity
                }
        }
    }

    private func updateFocusedProjection() {
        let next = activePanel?.chat.conversation
        if focusedProjection !== next { focusedProjection = next }
    }

    /// Conversations detached into their own windows, mirrored from `ConversationWindowStore`
    /// so the sidebar views that observe this store redraw when one opens or closes.
    @Published var detachedSessionIDs: Set<String> = []

    /// Sessions on screen in any column or detached window; the sidebar highlights all of them.
    var shownSessionIDs: Set<String> { Set(panels.compactMap(\.selectedID)).union(detachedSessionIDs) }

    /// Single-row lookups avoid allocating the whole selection set while scrolling.
    func isShowingSession(_ id: String) -> Bool {
        detachedSessionIDs.contains(id) || panels.contains { $0.selectedID == id }
    }

    /// Share of the last column, at its trailing edge, that opens a new column; 0 when full.
    nonisolated static func newColumnZone(columnCount: Int) -> CGFloat {
        let count = max(columnCount, 1)
        return count >= maxColumns ? 0 : count == 1 ? 0.5 : 0.25
    }

    /// The smallest a resized column may get.
    nonisolated static let minColumnWidth: CGFloat = 280

    /// Column shares of the row: the user's resized `fractions` when they match the
    /// column count, otherwise equal shares.
    nonisolated static func fractions(_ fractions: [CGFloat], count: Int) -> [CGFloat] {
        let count = max(count, 1)
        return fractions.count == count ? fractions : Array(repeating: 1 / CGFloat(count), count: count)
    }

    nonisolated static func canDockInspector(availableColumnWidth: CGFloat, fractions: [CGFloat]) -> Bool {
        fractions.allSatisfy { $0 * availableColumnWidth >= minColumnWidth }
    }

    /// Drags the divider before column `divider + 1` by `delta` (a share of the row),
    /// trading width only between its two neighbors, each kept at least `minFraction`.
    nonisolated static func resized(
        _ fractions: [CGFloat], divider: Int, delta: CGFloat, minFraction: CGFloat
    ) -> [CGFloat] {
        guard fractions.indices.contains(divider), fractions.indices.contains(divider + 1) else { return fractions }
        var result = fractions
        let pair = fractions[divider] + fractions[divider + 1]
        let floor = min(minFraction, pair / 2)
        result[divider] = min(max(fractions[divider] + delta, floor), pair - floor)
        result[divider + 1] = pair - result[divider]
        return result
    }

    /// The column under the cursor, using the row's column shares. The trailing zone of
    /// the last column opens a new column while there is room; anywhere else adds a tab
    /// to the column under the cursor, including the first.
    nonisolated static func dropTarget(
        x: CGFloat, width: CGFloat, columnCount: Int, fractions: [CGFloat] = [], dividerWidth: CGFloat = 0
    ) -> SessionPaneTarget {
        let count = max(columnCount, 1)
        let available = width - CGFloat(count - 1) * dividerWidth
        guard available > 0 else { return .tab(0) }
        let shares = Self.fractions(fractions, count: count)
        var start: CGFloat = 0
        var column = 0
        while column < count - 1 {
            let nextStart = start + shares[column] * available + dividerWidth
            if x < nextStart { return .tab(column) }
            start = nextStart
            column += 1
        }
        let zone = newColumnZone(columnCount: count)
        if zone > 0, x >= start + shares[column] * available * (1 - zone) { return .newPanel(count) }
        return .tab(column)
    }

    /// A session already in a column is selected there instead of opening twice; the
    /// unsplit primary session resolves to nil.
    nonisolated static func resolve(
        sessionID: String, primaryID: String?, panelTabs: [[String]], target: SessionPaneTarget
    ) -> SessionPaneResolution? {
        for (panel, tabs) in panelTabs.enumerated() {
            if let tab = tabs.firstIndex(of: sessionID) { return .select(panel: panel, tab: tab) }
        }
        guard sessionID != primaryID else { return nil }
        let count = max(panelTabs.count, 1)
        switch target {
        case .newPanel(let index) where count < maxColumns:
            return .newPanel(min(max(index, 0), count))
        case .newPanel(let index), .tab(let index):
            return .addTab(min(max(index, 0), count - 1))
        }
    }

    /// A new tab opens beside the tab it came from (the selected one), not at the far end.
    nonisolated static func tabInsertionIndex(tabs: [QuickDestination], selectedID: String?) -> Int {
        tabs.firstIndex { $0.paneID == selectedID }.map { $0 + 1 } ?? tabs.count
    }

    /// The menu action opens beside the active column, not at the far right.
    func open(_ drag: SessionPaneDrag) {
        withAnimation(
            DockMotion.animation(
                reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, duration: 0.28)
        ) {
            open(drag.destination, target: .newPanel(activeIndex + 1))
        }
    }

    /// Seat a standalone room in the layout before opening a conversation beside it.
    func open(_ drag: SessionPaneDrag, beside room: GroupRoom, inSplitView: Bool = true) -> Bool {
        let roomDestination = SessionPaneDrag(room: room).destination
        let destination = drag.destination
        guard runtime != nil, owner(of: destination) != nil,
            let roomID = roomDestination.paneID, roomID != destination.paneID,
            !ConversationWindowStore.shared.focus(destination)
        else { return false }

        open(roomDestination, target: .tab(activeIndex))
        guard let index = panels.firstIndex(where: { $0.selectedID == roomID }) else { return false }
        activate(roomID, at: index)
        if !inSplitView || panels.count == Self.maxColumns {
            open(destination, target: .tab(activeIndex))
            if !inSplitView, let id = destination.paneID,
                let index = panels.firstIndex(where: { $0.selectedID == id })
            {
                activate(id, at: index)
            }
        } else {
            open(drag)
        }
        return true
    }

    func open(_ destination: QuickDestination, target: SessionPaneTarget) {
        guard let runtime, let owner = owner(of: destination) else { return }
        // A launch gateway can arrive by its configured ID. Its stored tab identity
        // uses nil so the same chat cannot appear a second time under an alias.
        var destination = destination
        destination.gatewayID = owner.secondaryGatewaySettings?.id
        // A detached conversation lives in its own window; bring that forward instead.
        if ConversationWindowStore.shared.focus(destination) { return }
        guard let id = destination.paneID,
            let resolution = Self.resolve(
                sessionID: id, primaryID: runtime.navigationSessionID.flatMap { primaryDestination($0).paneID },
                panelTabs: panels.map { $0.tabs.compactMap(\.paneID) }, target: target)
        else { return }
        if panels.isEmpty {
            let primary = runtime.navigationSessionID.map { primaryDestination($0) }
            panels = [Panel(id: Self.baseColumnID, tabs: primary.map { [$0] } ?? [], selectedID: primary?.paneID)]
            activeIndex = 0
        }
        switch resolution {
        case .newPanel(let index):
            panels.insert(Panel(tabs: [destination], selectedID: id), at: index)
            if index <= activeIndex { activeIndex += 1 }
            load(index)
        case .addTab(let index):
            panels[index].tabs.insert(
                destination, at: Self.tabInsertionIndex(tabs: panels[index].tabs, selectedID: panels[index].selectedID))
            select(id, at: index)
        case .select(let panel, _):
            select(id, at: panel)
        }
    }

    func select(_ sessionID: String, in panelID: String) {
        guard let index = panels.firstIndex(where: { $0.id == panelID }) else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { select(sessionID, at: index) }
    }

    /// Makes a column's session the main one (inspector, sidebar and modes follow it).
    func activate(_ sessionID: String, in panelID: String) {
        guard let index = panels.firstIndex(where: { $0.id == panelID }) else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { activate(sessionID, at: index) }
    }

    /// Every column is its own session: picking a tab switches only that column. The
    /// main column's tabs drive the main conversation; other columns load theirs.
    private func select(_ sessionID: String, at index: Int) {
        guard index != activeIndex else { return activate(sessionID, at: index) }
        guard panels[index].tabs.contains(where: { $0.paneID == sessionID }) else { return }
        guard panels[index].selectedID != sessionID else { return }
        panels[index].selectedID = sessionID
        load(index)
    }

    /// Keeps a tab's title in step after a rename from its column's menu.
    func retitle(_ sessionID: String, to title: String) {
        for index in panels.indices {
            for tab in panels[index].tabs.indices where panels[index].tabs[tab].paneID == sessionID {
                panels[index].tabs[tab].title = title
            }
        }
    }

    /// Moves the header, inspector and modes to this column.
    private func activate(_ sessionID: String, at index: Int) {
        guard let tab = panels[index].tabs.first(where: { $0.paneID == sessionID }) else { return }
        refreshWorkspaceTitle()
        let changedTab = panels[index].selectedID != sessionID
        if activeIndex != index { activeIndex = index }
        if changedTab { panels[index].selectedID = sessionID }
        if workspaceConversation(for: panels[index]) != nil || changedTab
            || (panels[index].chat.conversation == nil && tab.groupRoomID == nil)
        {
            load(index)
        }
        updateFocusedProjection()
        collapseIfUnsplit()
    }

    /// Every session with a tab in any column, selected or not.
    var projectedSessionIDs: Set<String> { Set(panels.flatMap { $0.tabs.compactMap(\.paneID) }) }

    /// Closes a session's tab wherever it is; used when it detaches into its own window.
    func closeSession(_ sessionID: String) {
        guard let panel = panels.first(where: { $0.tabs.contains { $0.paneID == sessionID } }) else { return }
        closeTab(sessionID, in: panel.id)
    }

    func closeTab(_ sessionID: String, in panelID: String) {
        guard let index = panels.firstIndex(where: { $0.id == panelID }),
            let tab = panels[index].tabs.firstIndex(where: { $0.paneID == sessionID })
        else { return }
        let ownedByWorkspace = workspaceConversation(for: panels[index]) != nil
        let wasSelected = panels[index].selectedID == sessionID
        let removedTab = panels[index].tabs.remove(at: tab)
        panels[index].chat.discardTabDraft(removedTab)
        if !panels[index].tabs.isEmpty {
            if wasSelected, let next = panels[index].tabs[min(tab, panels[index].tabs.count - 1)].paneID {
                if index == activeIndex {
                    activate(next, at: index)
                } else {
                    panels[index].selectedID = next
                    load(index)
                }
            }
        } else {
            let removed = panels.remove(at: index)
            removed.chat.shutdown()
            if index < activeIndex { activeIndex -= 1 }
            activeIndex = min(activeIndex, max(0, panels.count - 1))
            if ownedByWorkspace { runtime?.newChat() }
        }
        updateFocusedProjection()
        collapseIfUnsplit()
    }

    /// Workspace navigation changes the workspace column's tab.
    func syncPrimary(_ sessionID: String?) {
        guard runtime != nil, !panels.isEmpty else { return }
        if workspacePanelIndex == nil, sessionID != nil { focusWorkspaceConversation() }
        guard let index = workspacePanelIndex else { return }
        if let destination = panels[index].selected, destination.groupRoomID == nil,
            workspaceConversation(for: panels[index]) == nil
        {
            return
        }
        guard let sessionID else {
            if let selected = panels[index].selected, selected.groupRoomID == nil { panels[index].selectedID = nil }
            return
        }
        let destination = primaryDestination(sessionID)
        guard let paneID = destination.paneID else { return }
        if !panels[index].tabs.contains(where: { $0.paneID == paneID }) {
            if let selected = panels[index].tabs.firstIndex(where: { $0.paneID == panels[index].selectedID }) {
                panels[index].tabs[selected] = destination
            } else {
                panels[index].tabs.append(destination)
            }
        }
        if panels[index].selectedID != paneID {
            panels[index].selectedID = paneID
            activeIndex = index
            updateFocusedProjection()
        }
    }

    /// Keep at most one ready projection in the hidden layout. Other tabs retain only their drafts
    /// and the usual bounded transcript preview, so repeated page switches don't keep every chat live.
    func showLayout(bots: Bool) {
        guard bots != showsBotsLayout else { return }
        layoutRestoreTask?.cancel()
        layoutRestoreTask = nil
        refreshWorkspaceTitle()
        let warmIndex = ([activeIndex] + panels.indices.filter { $0 != activeIndex }).first { index in
            guard panels.indices.contains(index), let destination = panels[index].selected,
                let runtime = owner(of: destination)
            else { return false }
            let chat = panels[index].chat
            return chat.canParkWarm && chat.canReuse(destination, runtime: runtime)
        }
        for (index, panel) in panels.enumerated() {
            if index == warmIndex {
                panel.chat.parkWarm()
            } else {
                panel.chat.park()
            }
        }
        parkedLayouts[showsBotsLayout] = (panels, activeIndex, columnShares)
        showsBotsLayout = bots
        (panels, activeIndex, columnShares) = parkedLayouts.removeValue(forKey: bots) ?? ([], 0, [])
        let remaining = panels.indices.filter { $0 != activeIndex }.map { panels[$0].id }
        let parkedProjection = panels.first { $0.chat.conversation != nil }?.chat
        let focused = panels.indices.contains(activeIndex) ? load(activeIndex, reusingParked: true) : nil
        updateFocusedProjection()
        guard !remaining.isEmpty else { return }
        layoutRestoreTask = Task { [weak self] in
            _ = await focused?.value
            for id in remaining {
                guard !Task.isCancelled, let self, self.showsBotsLayout == bots else { return }
                guard let index = self.panels.firstIndex(where: { $0.id == id }),
                    self.panels[index].chat.conversation == nil || self.panels[index].chat === parkedProjection
                else { continue }
                let next = self.load(index, reusingParked: true)
                _ = await next?.value
            }
        }
    }

    func retry(_ panelID: String) {
        if let index = panels.firstIndex(where: { $0.id == panelID }) { load(index) }
    }

    /// Dropped tabs in another layout cannot keep borrowing a retired transport.
    func gatewayWasRemoved(_ id: String) {
        for panel in panels + parkedLayouts.values.flatMap(\.panels) where panel.selected?.gatewayID == id {
            panel.chat.markGatewayUnavailable()
        }
        updateFocusedProjection()
    }

    func closeAll() {
        layoutRestoreTask?.cancel()
        for panel in panels + parkedLayouts.values.flatMap(\.panels) { panel.chat.shutdown() }
        parkedLayouts.removeAll()
        recentChats.removeAll()
        columnShares = []
        panels = []
        activeIndex = 0
        updateFocusedProjection()
    }

    private func primaryDestination(_ sessionID: String) -> QuickDestination {
        QuickDestination(
            profileID: runtime?.sessionProfileID, sessionID: sessionID,
            title: runtime?.currentSessionTitle ?? "Session", gatewayID: runtime?.secondaryGatewaySettings?.id)
    }

    private func refreshWorkspaceTitle() {
        guard let title = runtime?.currentSessionTitle, let index = workspacePanelIndex,
            let sessionID = runtime?.navigationSessionID,
            primaryDestination(sessionID).paneID == panels[index].selectedID,
            let tab = panels[index].tabs.firstIndex(where: { $0.paneID == panels[index].selectedID }),
            panels[index].tabs[tab].title != title
        else { return }
        panels[index].tabs[tab].title = title
    }

    private func collapseIfUnsplit() {
        // A lone room tab stays: unsplit, the workspace shows only the main conversation.
        let usesWorkspace = panels.first.map { workspaceConversation(for: $0) != nil } ?? true
        guard panels.count <= 1, (panels.first?.tabs.count ?? 0) <= 1, panels.first?.selected?.groupRoomID == nil,
            usesWorkspace
        else { return }
        panels.first?.chat.shutdown()
        panels = []
        activeIndex = 0
        updateFocusedProjection()
    }

    @discardableResult
    private func load(_ index: Int, reusingParked: Bool = false, passive: Bool = false) -> Task<Bool, Never>? {
        guard let destination = panels[index].selected else { return nil }
        let chat = panels[index].chat
        if let runtime = workspaceConversation(for: panels[index]) {
            chat.park()
            if let session = destination.session,
                runtime.navigationSessionID.flatMap({ primaryDestination($0).paneID }) != destination.paneID
            {
                if passive {
                    runtime.holdQueuedPromptsForExternalNavigation(sessionID: session.id, profileID: session.profileID)
                    return runtime.startSessionResume(
                        session, reportFailure: true, profileID: session.profileID, reviewUnread: false)
                }
                runtime.resumeSession(session, profileID: session.profileID)
                return runtime.sessionResumeTask
            }
            return nil
        }
        guard destination.groupRoomID == nil else {
            chat.park()
            updateFocusedProjection()
            return nil
        }
        guard let runtime = owner(of: destination) else {
            chat.markGatewayUnavailable()
            updateFocusedProjection()
            return nil
        }
        chat.onSessionIdentityChange = { [weak self, weak chat] model in
            guard let self, let chat, let index = panels.firstIndex(where: { $0.chat === chat }) else { return }
            synchronizeProjection(model, at: index)
        }
        let task =
            reusingParked && chat.reuseWarm(destination, runtime: runtime)
            ? nil : chat.startLoad(destination, runtime: runtime, passive: passive)
        updateFocusedProjection()
        return task
    }

    private func synchronizeProjection(_ model: DockModel, at index: Int) {
        let selected = panels[index].selectedID
        if let id = model.navigationSessionID {
            let destination = QuickDestination(
                profileID: model.sessionProfileID, sessionID: id, title: model.currentSessionTitle ?? "Session",
                gatewayID: model.secondaryGatewaySettings?.id)
            guard selected != destination.paneID else { return }
            if let tab = panels[index].tabs.firstIndex(where: { $0.paneID == selected }) {
                panels[index].tabs[tab] = destination
            } else if !panels[index].tabs.contains(where: { $0.paneID == destination.paneID }) {
                panels[index].tabs.append(destination)
            }
            panels[index].chat.retarget(destination)
            panels[index].selectedID = destination.paneID
        } else {
            panels[index].selectedID = nil
        }
    }
}

struct SessionPaneDropDelegate: DropDelegate {
    let store: SessionPaneStore
    let width: CGFloat
    let fractions: [CGFloat]
    var dividerWidth: CGFloat = 0
    /// The inspector's span beside the active column; drops map past it onto the columns.
    var inspectorStart: CGFloat = 0
    var inspectorWidth: CGFloat = 0
    var fixedTarget: SessionPaneTarget?
    let reduceMotion: Bool
    @Binding var target: SessionPaneTarget?
    struct StandaloneRoom {
        let room: GroupRoom
        let onAdopted: @MainActor () -> Void
    }
    var standalone: StandaloneRoom?

    private var animation: Animation? { DockMotion.animation(reduceMotion: reduceMotion, duration: 0.28) }

    /// Only an explicit conversation representation belongs to the pane. A provider
    /// may also include fallback content or a pinned-session reorder representation.
    static func sessionProvider(in providers: [NSItemProvider]) -> NSItemProvider? {
        providers.first { provider in
            provider.registeredTypeIdentifiers.contains {
                $0.caseInsensitiveCompare(SessionPaneDrag.pasteboardType.rawValue) == .orderedSame
            }
        }
    }

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [SessionPaneDrag.contentType]) }

    func dropTarget(at x: CGFloat) -> SessionPaneTarget {
        fixedTarget
            ?? SessionPaneStore.dropTarget(
                x: x > inspectorStart ? max(inspectorStart, x - inspectorWidth) : x,
                width: width - inspectorWidth, columnCount: standalone == nil ? store.panels.count : 1,
                fractions: fractions,
                dividerWidth: dividerWidth)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        // AppKit can deliver one more update after `performDrop`; re-arming the hints then
        // would leave them stuck on screen. Mouse-button state is not a usable signal here:
        // it reads released during an AppKit drag session and with trackpad drag gestures.
        guard validateDrop(info: info), !store.dropPerformed else {
            if target != nil { target = nil }
            return DropProposal(operation: .cancel)
        }
        NSCursor.closedHand.set()
        let next = dropTarget(at: info.location.x)
        if next != target {
            HermHaptics.perform(.alignment)
            withAnimation(animation) { target = next }
        }
        return DropProposal(operation: .copy)
    }

    func dropEntered(info: DropInfo) {
        store.dropPerformed = false
    }

    func dropExited(info: DropInfo) {
        withAnimation(animation) { target = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        guard !store.dropPerformed,
            let provider = Self.sessionProvider(in: info.itemProviders(for: [SessionPaneDrag.contentType]))
        else { return false }
        let dropped = dropTarget(at: info.location.x)
        store.dropPerformed = true
        Self.openSession(from: provider, in: store, target: dropped, animation: animation, standalone: standalone)
        withAnimation(animation) { target = nil }
        return true
    }

    static func openSession(
        from provider: NSItemProvider, in store: SessionPaneStore, target: SessionPaneTarget,
        animation: Animation? = nil, standalone: StandaloneRoom? = nil
    ) {
        _ = provider.loadTransferable(type: SessionPaneDrag.self) { result in
            guard case .success(let payload) = result else { return }
            Task { @MainActor in
                withAnimation(animation) {
                    if let standalone {
                        let split = target != .tab(0)
                        if store.open(payload, beside: standalone.room, inSplitView: split) {
                            standalone.onAdopted()
                        }
                    } else {
                        store.open(payload.destination, target: target)
                    }
                }
            }
        }
    }
}

/// Sidebar statuses for the sessions open as split tabs, projected from the same
/// snapshot and resolver as the rail, so a tab never disagrees with its row.
@MainActor
final class SessionPaneTabStatusModel: ObservableObject {
    struct Entry: Equatable {
        let session: HermesSession
        let status: SidebarSessionStatus
    }

    @Published private(set) var entries: [String: Entry] = [:]
    private var sidebar: SessionNavSidebarModel?
    private var cancellable: AnyCancellable?

    /// Binds once; the window shell calls it on appear.
    func bind(model: DockModel, control: ControlCenterModel, store: WorkspaceStore, panes: SessionPaneStore) {
        guard sidebar == nil else { return }
        let sidebar = SessionNavSidebarModel.shared(model: model, control: control, store: store)
        self.sidebar = sidebar
        let seenStore = SidebarSessionSeenStore.shared
        cancellable = Publishers.Merge3(
            sidebar.$snapshot.map { _ in () },
            seenStore.objectWillChange.map { _ in () },
            panes.$panels.map { _ in () }
        )
        .receive(on: DispatchQueue.main)
        .debounce(for: .milliseconds(1), scheduler: DispatchQueue.main)
        .sink { [weak self, weak panes] _ in
            guard let self, let panes else { return }
            let open = Set(panes.panels.flatMap { $0.tabs.filter { $0.gatewayID == nil }.compactMap(\.sessionID) })
            self.update(from: sidebar.snapshot, open: open, seenStore: seenStore)
        }
    }

    func update(from snapshot: SessionNavSidebarSnapshot, open: Set<String>, seenStore: SidebarSessionSeenStore) {
        let next = Dictionary(
            uniqueKeysWithValues: open.compactMap { id in
                snapshot.tabStatus(
                    for: id, seenAtByKey: seenStore.seenAtByKey, baselinedProfiles: seenStore.baselinedProfiles
                )
                .map { (id, Entry(session: $0.session, status: $0.status)) }
            })
        if next != entries { entries = next }
    }

    func entries(for tabIDs: [String]) -> AnyPublisher<[String: Entry], Never> {
        let ids = Set(tabIDs)
        return $entries.map { entries in
            Dictionary(uniqueKeysWithValues: ids.compactMap { id in entries[id].map { (id, $0) } })
        }.removeDuplicates().eraseToAnyPublisher()
    }
}
