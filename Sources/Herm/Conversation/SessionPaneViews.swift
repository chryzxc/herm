import Combine
import SwiftUI
import UniformTypeIdentifiers

/// The conversation workspace as columns, each a tab group of sessions. The active
/// column shows the full header. Dragging a sidebar session over the row opens a new
/// column or adds a tab to the column under the cursor.
struct SessionPaneRow<ActiveHeader: View, Conversation: View>: View {
    @ObservedObject var store: SessionPaneStore
    let control: ControlCenterModel
    let bots: BotModeModel
    let isEnabled: Bool
    let headerHeight: CGFloat
    let usesWindowChrome: Bool
    /// Sidebar toggle and history, shown by whichever column is leftmost when the chat list is hidden.
    let leadingControls: AnyView?
    /// The inspector, drawn right after the active column while split (one at a time).
    var inspector: AnyView?
    /// Opens the inspector; inactive columns call it after taking over as the active column.
    var onOpenInspector: () -> Void = {}
    /// The actions menu for an inactive column's session. Session modes can activate the column.
    var columnControls: ((QuickDestination, SessionPaneStore.Panel, @escaping () -> Void) -> AnyView)?
    /// The main conversation's metrics, so every column's composer sits at the same height.
    var metrics = ConversationWorkspaceMetrics.resolve(isFullscreen: false)
    /// Only the header changes branches when focus moves between mounted columns.
    @ViewBuilder let activeHeader: (Bool) -> ActiveHeader
    @ViewBuilder let conversation: (SessionPaneStore.Panel?, DockModel?, Bool) -> Conversation
    private struct Slot: Identifiable {
        let panel: SessionPaneStore.Panel?
        let isActive: Bool
        var id: String { panel?.id ?? SessionPaneStore.baseColumnID }
    }

    private var slots: [Slot] {
        guard isEnabled, !store.panels.isEmpty else {
            return [Slot(panel: store.activePanel, isActive: true)]
        }
        return store.panels.enumerated().map {
            Slot(panel: $0.element, isActive: $0.offset == store.activeIndex)
        }
    }

    var body: some View {
        let visible = slots
        let columns = visible.enumerated().map { index, slot in
            SessionPaneColumn(id: slot.id, isActive: slot.isActive, content: column(slot, isLeading: index == 0))
        }
        SessionPaneColumns(
            slots: columns, store: store, isEnabled: isEnabled, headerHeight: headerHeight,
            inspector: visible.count > 1 && store.activePanel?.selected?.groupRoomID == nil ? inspector : nil
        )
        .onChange(of: store.currentChat?.navigatorKey, initial: true) { store.recordVisit() }
        .onChange(of: store.panels.map { $0.tabs.map(\.navigatorKey) + [$0.selected?.navigatorKey] }) {
            store.rememberLayout()
        }
        .onChange(of: store.activeIndex) { store.rememberLayout() }
    }

    @ViewBuilder
    private func column(_ slot: Slot, isLeading: Bool) -> some View {
        if let panel = slot.panel {
            let workspace = store.workspaceConversation(for: panel)
            SessionPanelView(panel: panel, store: store, control: control, bots: bots, metrics: metrics) { tabs in
                if slot.isActive, panel.selected?.groupRoomID == nil {
                    activeHeader(isLeading)
                } else {
                    header(tabs, panel: panel, isLeading: isLeading)
                }
            } conversation: { projected in
                conversation(panel, workspace ?? projected, slot.isActive)
            }
        } else {
            VStack(spacing: 0) {
                activeHeader(isLeading)
                conversation(nil, store.runtime, true)
            }
        }
    }

    /// An inactive column's title row, matching the primary header's height, fill and separator.
    private func header(_ content: AnyView, panel: SessionPaneStore.Panel, isLeading: Bool) -> some View {
        let showsLeading = isLeading && leadingControls != nil
        return HStack(spacing: 4) {
            if showsLeading, let leadingControls { leadingControls }
            content
            // A room column has no session to activate; its actions sit in the room's own bar.
            if let destination = panel.selected, let selectedID = destination.paneID, destination.groupRoomID == nil {
                let activate = { store.activate(selectedID, in: panel.id) }
                Spacer(minLength: 8)
                columnControls?(destination, panel, activate)
                // The inspector follows the active column: opening it here makes this column active.
                DockSidebarToggle(isCollapsed: true, edge: .trailing) {
                    activate()
                    onOpenInspector()
                }
            } else if panel.usesWorkspaceConversation, panel.selected == nil {
                Spacer(minLength: 8)
                DockSidebarToggle(isCollapsed: true, edge: .trailing) {
                    store.focusWorkspaceConversation()
                    onOpenInspector()
                }
            }
        }
        .dockPadding(.leading, showsLeading && usesWindowChrome ? DockWindowChrome.sidebarToggleLeading : 8)
        .dockPadding(.trailing, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: headerHeight)
        .background { if usesWindowChrome { TitlebarDoubleClickArea() } }
        .dockShellChrome(usesWindowChrome)
        .background(usesWindowChrome ? Color.clear : Color.dockCanvas)
        .overlay(alignment: .bottom) { if usesWindowChrome { DockWindowChrome.titleRowSeparator } }
    }
}

private struct SessionPaneColumn<Content: View>: Identifiable {
    let id: String
    let isActive: Bool
    let content: Content
}

/// Keep changing widths and drag hints below the conversation builders. A divider
/// movement should place the existing columns without rebuilding their routers.
private struct SessionPaneColumns<Content: View>: View {
    let slots: [SessionPaneColumn<Content>]
    let store: SessionPaneStore
    let isEnabled: Bool
    let headerHeight: CGFloat
    let inspector: AnyView?
    @State private var target: SessionPaneTarget?
    /// Resized column shares; ignored (equal columns) once the column count changes.
    @State private var columnFractions: [CGFloat] = []
    @State private var locked: (index: Int, width: CGFloat)?
    @Environment(\.dockHostResizing) private var hostResizing
    @State private var resizeStart: [CGFloat]?
    @State private var dividerUpdates = DockDividerUpdates()
    @GestureState private var draggedDivider: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            // Beside the active column while every column keeps its minimum width; when that
            // would crowd them, it floats over the neighbor instead of squeezing every column.
            let dividerWidth = DockLayout.paneDivider
            let columnDividerWidth = CGFloat(slots.count - 1) * dividerWidth
            let dockedInspectorWidth = Self.inspectorWidth + dividerWidth
            let proposed = SessionPaneStore.fractions(
                columnFractions.isEmpty ? store.columnShares : columnFractions, count: slots.count)
            let docked =
                inspector != nil
                && SessionPaneStore.canDockInspector(
                    availableColumnWidth: geometry.size.width - columnDividerWidth - dockedInspectorWidth,
                    fractions: resizeStart ?? proposed)
            let inspectorWidth = docked ? dockedInspectorWidth : 0
            // Explicit widths from the column shares: columns never overflow the window or clip a composer.
            let available = max(
                0, geometry.size.width - inspectorWidth - columnDividerWidth)
            let fractions = NavigatorLayout.fit(
                proposed, width: available, minimum: SessionPaneStore.minColumnWidth, lock: locked)
            let widths = fractions.map { $0 * available }
            let activeSlot = slots.firstIndex(where: \.isActive) ?? 0
            let inspectorStart = widths.prefix(activeSlot + 1).reduce(0, +) + CGFloat(activeSlot) * dividerWidth
            // Columns keep their widths while a drag hovers: only the hints change, so the
            // transcripts never re-lay out mid-drag. The new column appears on drop.
            let zone = isEnabled ? SessionPaneStore.newColumnZone(columnCount: slots.count) : 0
            let isLast = { (index: Int) in index == slots.count - 1 }
            HStack(spacing: 0) {
                ForEach(Array(slots.enumerated()), id: \.element.id) { index, slot in
                    HStack(spacing: 0) {
                        if index > 0 {
                            divider(before: index, fractions: fractions, available: available).zIndex(1)
                        }
                        let lane = DockPaneResizeLane.column(
                            index, count: slots.count, divider: hostResizing ? nil : draggedDivider)
                        DockPaneViewport(resizeLane: lane) { slot.content }
                            .environment(\.dockHostResizing, hostResizing || (draggedDivider != nil && lane != nil))
                            .frame(width: widths[index], height: geometry.size.height)
                            // The hovered column's chat clears below its header so the drop hint
                            // never sits over a visible transcript. Use bounds clipping in normal use.
                            .clipShape(
                                SessionPaneDropClip(
                                    headerHeight: headerHeight, hidesBody: isTabTarget(slot),
                                    trailingInset: isNewColumnTarget && isLast(index) ? widths[index] * zone : 0
                                )
                            )
                            .overlay(alignment: .leading) {
                                // While a session is dragged over the row, every column shows it
                                // takes a tab; the hovered one lights up.
                                if target != nil {
                                    SessionPaneDropHint(
                                        title: "Add as tab · Column \(index + 1)", icon: .plus,
                                        isActive: isTabTarget(slot)
                                    )
                                    .padding(.top, headerHeight)
                                    .frame(width: widths[index] * (isLast(index) ? 1 - zone : 1))
                                }
                            }
                        if index == activeSlot, docked {
                            Color.clear.frame(width: inspectorWidth)
                        }
                    }
                    .transition(DockMotion.reveal(from: .trailing, reduceMotion: reduceMotion))
                }
            }
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    if let inspector {
                        // After the active column, or before it when that would run off the window.
                        let floatingInspectorWidth = Self.inspectorWidth + 2 * dividerWidth
                        let opensAfter = docked || inspectorStart + floatingInspectorWidth <= geometry.size.width
                        let x =
                            opensAfter
                            ? inspectorStart : max(0, inspectorStart - widths[activeSlot] - floatingInspectorWidth)
                        HStack(spacing: 0) {
                            Color.dockBorder.frame(width: dividerWidth)
                            inspector.frame(width: Self.inspectorWidth)
                            if !docked { Color.dockBorder.frame(width: dividerWidth) }
                        }
                        .frame(height: geometry.size.height)
                        .background { if !docked { Color.dockOpaqueCanvas } }
                        .transition(
                            DockMotion.reveal(from: opensAfter ? .leading : .trailing, reduceMotion: reduceMotion)
                        )
                        .offset(x: x)
                    }
                }
                .animation(DockMotion.disclosure(reduceMotion: reduceMotion), value: inspector != nil)
            }
            .overlay(alignment: .trailing) {
                if target != nil, zone > 0 {
                    SessionPaneDropHint(
                        title: "New column \(slots.count + 1)", icon: .columnsPlusRight, isActive: isNewColumnTarget
                    )
                    .padding(.top, headerHeight)
                    .frame(width: (widths.last ?? 0) * zone)
                }
            }
            .animation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.28), value: slots.map(\.id))
            .animation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.2), value: target)
            .onChange(of: draggedDivider) { _, divider in
                if divider == nil { endResize() }
            }
            .onChange(of: geometry.size.width, initial: true) { store.rowWidth = geometry.size.width }
            .onChange(of: slots.map(\.id)) {
                locked = nil
                columnFractions = []
                endResize()
            }
            .onDisappear { endResize() }
            .onDrop(
                of: [SessionPaneDrag.contentType],
                delegate: SessionPaneDropDelegate(
                    store: store, width: geometry.size.width,
                    fractions: fractions, dividerWidth: dividerWidth,
                    inspectorStart: inspectorStart, inspectorWidth: inspectorWidth,
                    fixedTarget: isEnabled ? nil : .tab(store.activeIndex), reduceMotion: reduceMotion, target: $target)
            )
        }
    }

    static var inspectorWidth: CGFloat { 360 }

    /// A pane divider with a wider grab area: dragging trades width between its two
    /// neighbors (each at least `minColumnWidth`); double-clicking evens the columns.
    private func divider(before index: Int, fractions: [CGFloat], available: CGFloat) -> some View {
        Color.dockBorder
            .frame(width: DockLayout.paneDivider)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .modifier(ColumnResizeCursor())
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .updating($draggedDivider) { _, divider, _ in
                                if available > 0 { divider = index }
                            }
                            .onChanged { value in
                                if #unavailable(macOS 15) { NSCursor.resizeLeftRight.set() }
                                guard available > 0 else { return }
                                if resizeStart == nil { resizeStart = fractions }
                                let delta = value.translation.width
                                dividerUpdates.submit {
                                    resizeColumn(before: index, delta: delta, available: available)
                                }
                            }
                            .onEnded { value in
                                resizeColumn(before: index, delta: value.translation.width, available: available)
                                endResize()
                            }
                    )
                    .onTapGesture(count: 2) {
                        locked = nil
                        columnFractions = []
                        store.columnShares = []
                        store.rememberLayout()
                    }
                    .contextMenu {
                        ForEach([index - 1, index], id: \.self) { side in
                            Button("Lock column \(side + 1) width") { locked = (side, fractions[side] * available) }
                        }
                        if locked != nil {
                            Button("Unlock width") {
                                columnFractions = fractions
                                store.columnShares = fractions
                                store.rememberLayout()
                                locked = nil
                            }
                        }
                    }
                    .accessibilityValue(locked.map { "Column \($0.index + 1) locked" } ?? "Unlocked")
                    .accessibilityLabel("Resize columns")
            }
    }

    private func resizeColumn(before index: Int, delta: CGFloat, available: CGFloat) {
        guard available > 0, let resizeStart else { return }
        if let locked, locked.index == index || locked.index == index - 1 { return }
        let next = SessionPaneStore.resized(
            resizeStart, divider: index - 1, delta: delta / available,
            minFraction: SessionPaneStore.minColumnWidth / available)
        if columnFractions != next { columnFractions = next }
    }

    private func endResize() {
        dividerUpdates.cancel()
        if resizeStart != nil, columnFractions.count == slots.count {
            store.columnShares = columnFractions
            store.rememberLayout()
        }
        resizeStart = nil
    }

    private var isNewColumnTarget: Bool {
        if case .newPanel = target { return true }
        return false
    }

    private func isTabTarget(_ slot: SessionPaneColumn<Content>) -> Bool {
        guard case .tab(let index) = target else { return false }
        return index == (slots.firstIndex { $0.id == slot.id } ?? 0)
    }
}

private struct SessionPaneDropClip: Shape {
    let headerHeight: CGFloat
    let hidesBody: Bool
    let trailingInset: CGFloat

    func path(in rect: CGRect) -> Path {
        if !hidesBody, trailingInset == 0 { return Path(rect) }
        let header = min(headerHeight, rect.height)
        var result = Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: header))
        if !hidesBody {
            result.addRect(
                CGRect(
                    x: rect.minX, y: rect.minY + header, width: max(0, rect.width - trailingInset),
                    height: rect.height - header))
        }
        return result
    }
}

/// Re-renders only its content when the split threshold changes, so the window shell can
/// move the inspector beside the active column without observing every pane update.
struct SessionPaneSplitReader<Content: View>: View {
    let store: SessionPaneStore
    @ViewBuilder let content: (Bool) -> Content
    @State private var isSplit: Bool?

    var body: some View {
        content(isSplit ?? (store.panels.count > 1))
            .onReceive(store.splitLayoutChanges) { next in
                if isSplit != next { isSplit = next }
            }
    }
}

/// Tabs of the active column, shown in the main header in place of the session title
/// once the column holds more than one session.
struct SessionPaneActiveTabs<Fallback: View>: View {
    @ObservedObject var store: SessionPaneStore
    let liveTitle: String?
    @ViewBuilder let fallback: Fallback

    var body: some View {
        // While split, the active column keeps its tab strip too, so its close button is always reachable.
        if let panel = store.activePanel, !panel.tabs.isEmpty,
            panel.tabs.count > 1 || store.panels.count > 1 || store.workspaceConversation(for: panel) == nil
        {
            SessionPaneTabStrip(
                store: store, tabs: SessionPaneTabStrip.items(panel: panel, store: store, liveTitle: liveTitle))
        } else {
            fallback
        }
    }
}

/// Session tabs that share the row width; titles truncate with an ellipsis instead of
/// collapsing to icons, and the selected tab keeps its title longest.
struct SessionPaneTabStrip: View {
    let store: SessionPaneStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spotlight: (id: String, token: UUID)?
    let tabs: [SessionInspectorTabItem]

    static func items(panel: SessionPaneStore.Panel, store: SessionPaneStore, liveTitle: String?)
        -> [SessionInspectorTabItem]
    {
        panel.tabs.compactMap { tab in
            guard let id = tab.paneID else { return nil }
            let isSelected = id == panel.selectedID
            return SessionInspectorTabItem(
                id: id, title: isSelected ? liveTitle ?? tab.title : tab.title,
                icon: tab.groupRoomID == nil ? .chatCircle : .usersThree,
                isSelected: isSelected,
                select: { store.select(id, in: panel.id) }, close: { store.closeTab(id, in: panel.id) },
                groupRoomID: tab.groupRoomID, profileID: tab.profileID, gatewayID: tab.gatewayID,
                sessionID: tab.sessionID)
        }
    }

    @Environment(\.chatContextRouter) private var router
    @State private var statuses: [String: SessionPaneTabStatusModel.Entry] = [:]
    @ObservedObject private var gateways = GatewayWorkspaces.shared

    var body: some View {
        // Tabs keep readable titles (up to 220pt each); a narrow column scrolls the strip
        // sideways instead of squeezing every title to a letter.
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(tabs) { tab in
                        // A Bot's main chat shows the Bot's avatar and name instead of the chat glyph.
                        let gateway = tab.gatewayID.flatMap(gateways.workspace)
                        let roster = tab.gatewayID == nil ? router?.primaryBots : gateway?.bots
                        let mainChatBot = BotChatReference.owner(
                            in: roster?.bots ?? [], sessionID: tab.groupRoomID == nil ? tab.sessionID : nil,
                            profileID: tab.profileID)
                        // Any other session shows the avatar of the Bot it came from.
                        let bot =
                            mainChatBot
                            ?? (tab.groupRoomID == nil
                                ? roster.flatMap {
                                    SidebarAgentGrouping.ownerBot(
                                        profileID: tab.profileID, scopeProfileID: $0.selectedProfileID,
                                        bots: $0.bots.filter { !$0.isHidden })
                                } : nil)
                        // A group chat shows its members' avatars instead of the group glyph.
                        let members =
                            tab.groupRoomID.flatMap { roomID in
                                roster?.groupChats.rooms.first { $0.id == roomID }?.members
                            } ?? []
                        SessionPaneTab(
                            tab: tab, bot: bot, isMainChat: mainChatBot != nil,
                            avatar: bot.flatMap { roster?.avatarImages[$0.id] },
                            members: members, botsByID: roster?.botsByID ?? [:],
                            avatarImages: roster?.avatarImages ?? [:],
                            status: statuses[tab.id],
                            gatewayName: gateway?.settings.name
                        )
                        .overlay {
                            if let spotlight, spotlight.id == tab.id {
                                MessageSpotlightEffect(shape: AnyShape(RoundedRectangle(cornerRadius: 6)))
                                    .id(spotlight.token)
                                    .transition(.opacity)
                                    .accessibilityHidden(true)
                            }
                        }
                        .id(tab.id)
                    }
                }
            }
            .onReceive(store.tabSpotlights) { id in
                guard tabs.contains(where: { $0.id == id }) else { return }
                proxy.scrollTo(id)
                spotlight = (id, UUID())
            }
            .task(id: spotlight?.token) {
                guard let token = spotlight?.token else { return }
                do { try await Task.sleep(for: .seconds(2.2)) } catch { return }
                guard token == spotlight?.token else { return }
                withAnimation(reduceMotion ? nil : .dockEase(duration: 0.6)) { spotlight = nil }
            }
            .onAppear { scrollToSelected(proxy) }
            .onChange(of: selectedID) { _, _ in scrollToSelected(proxy) }
        }
        .onReceive(statusUpdates) {
            if statuses != $0 { statuses = $0 }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Wins width over the header's spacer, which would otherwise take half and clip the tabs.
        .layoutPriority(1)
    }

    private var selectedID: String? { tabs.first(where: \.isSelected)?.id }

    private var statusUpdates: AnyPublisher<[String: SessionPaneTabStatusModel.Entry], Never> {
        SessionPaneStore.shared.tabStatus.entries(for: tabs.filter { $0.gatewayID == nil }.map(\.id))
    }

    private func scrollToSelected(_ proxy: ScrollViewProxy) {
        guard let selectedID else { return }
        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(selectedID) }
    }
}

/// Hugs its content up to `maxWidth`, truncating past it; `.frame(maxWidth:)` would stretch to it.
private struct SessionPaneTabWidth: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = min(proposal.width ?? maxWidth, maxWidth)
        return subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: proposal.height)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

private struct SessionPaneTab: View {
    let tab: SessionInspectorTabItem
    let bot: BotSummary?
    var isMainChat = false
    let avatar: Data?
    var members: [GroupRoom.Member] = []
    var botsByID: [String: BotSummary] = [:]
    var avatarImages: [String: Data] = [:]
    let status: SessionPaneTabStatusModel.Entry?
    let gatewayName: String?
    @State private var hovered = false

    /// A Bot's main chat carries Hermes' canonical "Bot Chat" title; the Bot's name identifies it.
    private var title: String { isMainChat ? bot?.name ?? tab.title : tab.title }

    var body: some View {
        SessionPaneTabWidth(maxWidth: 220) {
            HStack(spacing: 0) {
                Button(action: tab.select) {
                    HStack(spacing: 6) {
                        if let bot {
                            BotAvatarView(bot: bot, imageData: avatar, size: 16, animated: false)
                        } else if !members.isEmpty {
                            HStack(spacing: -5) {
                                ForEach(members.prefix(3), id: \.memberID) { member in
                                    GroupMemberFace(tabMember: member, bots: botsByID, images: avatarImages)
                                        .overlay(Circle().stroke(Color.dockCanvas, lineWidth: 1))
                                }
                            }
                        } else {
                            DockIcon(
                                tab.icon, size: 12, weight: tab.isSelected ? .fill : .regular,
                                color: tab.isSelected ? .dockPrimaryText : .dockSecondaryText)
                        }
                        Text(title).lineLimit(1).truncationMode(.tail)
                        if gatewayName != nil {
                            DockIcon(.globe, size: 10, color: .dockSecondaryText)
                        }
                        if let status {
                            SidebarSessionStatusIndicator(session: status.session, status: status.status)
                        }
                    }
                    .dockPadding(.leading, 8)
                    .dockPadding(.trailing, 2)
                    .frame(height: 26)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.dockHover)
                .help(gatewayName.map { "\(title) on \($0)" } ?? title)
                .accessibilityLabel(gatewayName.map { "\(title) on \($0)" } ?? title)
                .accessibilityAddTraits(tab.isSelected ? .isSelected : [])
                if let close = tab.close {
                    DockTabCloseButton(title: title, compact: true, action: close)
                }
            }
        }
        .dockFont(.control, weight: tab.isSelected ? .medium : .regular)
        .dockWorkspaceTab(selected: tab.isSelected, hovered: hovered)
        .onHover { hovered = $0 }
        .contextMenu {
            if let close = tab.close { Button("Close tab", icon: .x, action: close) }
        }
    }
}

/// A group chat opened from Bots has no columns yet. Dropping a session on it makes the room
/// the first column's tab and opens the session as a tab or new column beside it, like any chat.
struct SessionPaneRoomDrop: ViewModifier {
    let store: SessionPaneStore
    let room: GroupRoom
    let allowsSplit: Bool
    let headerHeight: CGFloat
    /// The room now lives in the columns; the caller stops showing it on its own.
    let onAdopted: @MainActor () -> Void
    @State private var target: SessionPaneTarget?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        GeometryReader { geometry in
            let zone = allowsSplit ? SessionPaneStore.newColumnZone(columnCount: 1) : 0
            content
                .overlay {
                    if let target {
                        HStack(spacing: 0) {
                            SessionPaneDropHint(title: "Add as tab", icon: .plus, isActive: target == .tab(0))
                                .frame(width: geometry.size.width * (1 - zone))
                            if allowsSplit {
                                SessionPaneDropHint(
                                    title: "New column", icon: .columnsPlusRight, isActive: target != .tab(0)
                                )
                                .frame(width: geometry.size.width * zone)
                            }
                        }
                        .padding(.top, headerHeight)
                    }
                }
                .onDrop(
                    of: [SessionPaneDrag.contentType],
                    delegate: SessionPaneDropDelegate(
                        store: store, width: geometry.size.width, fractions: [],
                        fixedTarget: allowsSplit ? nil : .tab(0), reduceMotion: reduceMotion, target: $target,
                        standalone: .init(room: room, onAdopted: onAdopted)))
        }
    }
}

extension View {
    @ViewBuilder
    func sessionPaneRoomDrop(
        store: SessionPaneStore, room: GroupRoom, allowsSplit: Bool, headerHeight: CGFloat, isEnabled: Bool = true,
        onAdopted: @escaping @MainActor () -> Void
    ) -> some View {
        if isEnabled {
            modifier(
                SessionPaneRoomDrop(
                    store: store, room: room,
                    allowsSplit: allowsSplit && store.panels.count < SessionPaneStore.maxColumns,
                    headerHeight: headerHeight, onAdopted: onAdopted))
        } else {
            self
        }
    }
}

/// Inspector tools aren't chat tabs. Dropping a conversation here adds it to
/// the active chat column without replacing a terminal, file, or tool tab.
struct SessionPaneInspectorDrop: ViewModifier {
    let store: SessionPaneStore
    @State private var target: SessionPaneTarget?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay {
                if target != nil {
                    SessionPaneDropHint(title: "Add as chat tab", icon: .plus, isActive: true)
                }
            }
            .onDrop(
                of: [SessionPaneDrag.contentType],
                delegate: SessionPaneDropDelegate(
                    store: store, width: 0, fractions: [], fixedTarget: .tab(store.activeIndex),
                    reduceMotion: reduceMotion, target: $target))
    }
}

/// A drop zone. Idle zones are a small solid pill; the hovered zone is a dashed outline
/// over its column, whose chat the row masks away while hovered.
private struct SessionPaneDropHint: View {
    let title: String
    let icon: Ph
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if isActive {
                DockThemeShape(cornerRadius: DockLayout.paneRadius, role: .pane)
                    .stroke(Color.dockBorderStrong, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .dockPadding(12)
                    .transition(.opacity)
            }
            HStack(spacing: 6) {
                DockIcon(icon, size: isActive ? 16 : 13, color: isActive ? .dockPrimaryText : .dockSecondaryText)
                Text(title).dockFont(.body, weight: .semibold)
                    .foregroundStyle(isActive ? Color.dockPrimaryText : Color.dockSecondaryText)
                    .lineLimit(1)
            }
            .dockPadding(.horizontal, 12)
            .dockPadding(.vertical, 7)
            .dockHUDSurface(tint: .dockBorderStrong)
            .scaleEffect(isActive ? 1.06 : 1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Mutes the transcript underneath so the drop choices read clearly.
        .background(Color.dockOpaqueCanvas.opacity(isActive ? 0.92 : 0.8))
        .animation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.18), value: isActive)
        .transition(.opacity)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}

private struct SessionPanelView<Header: View, Conversation: View>: View {
    let panel: SessionPaneStore.Panel
    let store: SessionPaneStore
    let control: ControlCenterModel
    let bots: BotModeModel
    let metrics: ConversationWorkspaceMetrics
    let header: (AnyView) -> Header
    let conversation: (DockModel?) -> Conversation
    @ObservedObject private var chat: EdgeQuickConversationModel

    init(
        panel: SessionPaneStore.Panel, store: SessionPaneStore, control: ControlCenterModel, bots: BotModeModel,
        metrics: ConversationWorkspaceMetrics,
        @ViewBuilder header: @escaping (AnyView) -> Header,
        @ViewBuilder conversation: @escaping (DockModel?) -> Conversation
    ) {
        self.panel = panel
        self.store = store
        self.control = control
        self.bots = bots
        self.metrics = metrics
        self.header = header
        self.conversation = conversation
        chat = panel.chat
    }

    private var tabStrip: some View {
        SessionPaneTabStrip(
            store: store,
            tabs: SessionPaneTabStrip.items(
                panel: panel, store: store,
                liveTitle: store.workspaceConversation(for: panel)?.currentSessionTitle
                    ?? chat.conversation?.currentSessionTitle))
    }

    var body: some View {
        if let roomID = panel.selected?.groupRoomID, let bots = router?.bots {
            // The tab names the room; its thread and room actions sit at the tab row's trailing
            // edge, where a bot chat keeps its menu.
            GroupChatView(
                store: bots.groupChats, botMode: bots, roomID: roomID, metrics: metrics,
                quotaControl: control,
                gatewaySharesMacFiles: router?.workspaceModel?.sharesMacWorkspace == true,
                toolbar: { _, actions in
                    AnyView(
                        header(
                            AnyView(
                                HStack(spacing: 4) {
                                    tabStrip
                                    Spacer(minLength: 8)
                                    actions
                                })))
                }
            ) {
                store.closeTab(panel.selectedID ?? "", in: panel.id)
            } onPopOut: {
                // Detaching closes this tab; the room then lives in its window.
                if let tab = panel.selected { ConversationWindowStore.shared.open(tab) }
            }
            .id(roomID)
        } else {
            VStack(spacing: 0) {
                header(AnyView(tabStrip))
                Group {
                    if panel.selected?.groupRoomID != nil {
                        DockLoadingState(title: "Loading group chat…")
                    } else {
                        conversation(chat.conversation)
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    @Environment(\.chatContextRouter) private var router
}

/// A projected conversation in its loaded, failed, or loading state; shared by split
/// columns and detached conversation windows.
struct SessionPaneChatContent: View {
    @ObservedObject var chat: EdgeQuickConversationModel
    let control: ControlCenterModel
    let bots: BotModeModel
    let metrics: ConversationWorkspaceMetrics
    /// Rebuilds the chat (scroll position, search) when the shown session changes.
    var contentID: String?
    var accessories = SessionPaneChatAccessories()
    var trailingContentInset: CGFloat = 0
    let onRetry: () -> Void

    static func canShowConversation(_ chat: EdgeQuickConversationModel, conversation: DockModel) -> Bool {
        (!chat.paneLoadFailed || conversation.hasReadableStoredTranscript)
            && !(chat.isLoading && conversation.sessionTranscriptPreview == nil && conversation.messages.isEmpty)
    }

    var body: some View {
        // One loading state at a time: the transcript has its own, so the pane never
        // overlays a second one on top of it.
        if let conversation = chat.conversation, Self.canShowConversation(chat, conversation: conversation) {
            VStack(spacing: 0) {
                SessionPaneChat(
                    model: conversation, control: control, bots: bots, metrics: metrics, accessories: accessories,
                    trailingContentInset: trailingContentInset
                )
                .id(contentID)
                if chat.paneLoadFailed || conversation.isShowingReadOnlyStoredTranscript {
                    Self.retryButton(isLoading: chat.isLoading, onRetry: onRetry)
                        .padding(.trailing, trailingContentInset)
                }
            }
        } else if chat.paneLoadFailed {
            VStack(spacing: 6) {
                Text("Conversation unavailable").dockFont(.body, weight: .semibold)
                Text(
                    chat.gatewayUnavailable
                        ? "The gateway is not connected to this workspace."
                        : chat.conversation?.sessionTranscriptLoadState.failureMessage
                            ?? "Hermes couldn't load this session."
                )
                .dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                Self.retryButton(isLoading: chat.isLoading, onRetry: onRetry)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.trailing, trailingContentInset)
        } else {
            ConversationLoadingState()
                .padding(.trailing, trailingContentInset)
        }
    }

    static func retryButton(isLoading: Bool, onRetry: @escaping () -> Void) -> some View {
        Button("Retry", action: onRetry)
            .buttonStyle(.dockSecondary)
            .disabled(isLoading)
    }
}

/// What a chat outside the main window adds beyond a split column's transcript and composer.
struct SessionPaneChatAccessories {
    var openQuota: (() -> Void)?
    var worktreeBar: (DockModel) -> WorktreePicker? = { _ in nil }
    /// A window of its own takes ⌘F, the quota banner and session-scoped previews; split
    /// columns leave those to the main conversation beside them.
    var isStandalone = false
    var supportsKeyboardSearch = false
    var centersWelcome = false
    var messageSearch: Binding<Bool>?
    var pinnedJump: Binding<UUID?>?
    var latestJumpRequest = 0
    var handlesLatestJumpRequest = true
    /// Set for a chat hosted as a tab: its files and previews open beside the host chat.
    var previewWorkspace: String?
}

/// Transcript and composer for an inactive column, mirroring the PR floating chat.
struct SessionPaneChat: View {
    let model: DockModel
    let control: ControlCenterModel
    let bots: BotModeModel
    @StateObject private var speech = SpeechInput()
    @StateObject private var voice = VoiceOutput()
    @StateObject private var actions = ConversationMessageActionState()
    @State private var searching = false
    @State private var jumpID: UUID?
    @State private var image: ChatImagePreview?
    @State private var presentationRevision = 0
    @Environment(\.sessionPreviewWorkspace) private var previewWorkspace
    @Environment(\.markdownOpenURL) private var markdownOpenURL
    let metrics: ConversationWorkspaceMetrics
    let accessories: SessionPaneChatAccessories
    let trailingContentInset: CGFloat

    init(
        model: DockModel, control: ControlCenterModel, bots: BotModeModel, metrics: ConversationWorkspaceMetrics,
        accessories: SessionPaneChatAccessories = SessionPaneChatAccessories(), trailingContentInset: CGFloat = 0
    ) {
        self.model = model
        self.control = control
        self.bots = bots
        self.metrics = metrics
        self.accessories = accessories
        self.trailingContentInset = trailingContentInset
    }

    var body: some View {
        let _ = presentationRevision
        let face = bots.orbHermFaceID(profileID: model.activeBotProfileID ?? model.sessionProfileID)
        let showsWelcome =
            accessories.centersWelcome && model.displayedTranscriptMessages.isEmpty
            && model.currentConversationApproval?.resolved != false
            && !model.isRestoringSession && (model.sessionTranscriptPreview != nil || model.status != .working)
        return ConversationComposerLayout(
            showsWelcome: showsWelcome, hermFaceID: face, trailingContentInset: trailingContentInset
        ) {
            ConversationTranscriptView(
                model: model, controlCenter: control, botMode: bots, messageActionState: actions,
                voiceOutput: voice, conversationMetrics: metrics, conversationHermFaceID: face,
                isShowingMessageSearch: accessories.messageSearch ?? $searching,
                pinnedMessageJumpID: accessories.pinnedJump ?? $jumpID, selectedChatImage: $image,
                trailingContentInset: trailingContentInset,
                latestJumpRequest: accessories.latestJumpRequest,
                handlesLatestJumpRequest: accessories.handlesLatestJumpRequest,
                animatesEmptyState: !accessories.centersWelcome
            )
            .equatable()
            .environment(
                \.sessionPreviewWorkspace,
                accessories.previewWorkspace
                    ?? (accessories.isStandalone || model.secondaryGatewaySettings != nil
                        ? WorkspaceIdentity.session(model) : previewWorkspace)
            )
            .environment(
                \.markdownOpenURL,
                model.sharesMacWorkspace
                    ? markdownOpenURL
                    : OpenURLAction { url in
                        if url.isFileURL {
                            SessionMessageTabs.shared.open(
                                .file(url), in: accessories.previewWorkspace ?? WorkspaceIdentity.session(model))
                            return .handled
                        }
                        return ["https", "http"].contains(url.scheme?.lowercased()) ? .systemAction : .discarded
                    }
            )
            .frame(maxHeight: .infinity)
        } composer: { visibleApprovalID in
            ChatComposerView(
                model: model, composer: model.composer, speechInput: speech, botMode: bots,
                onStop: { model.stop() }, metrics: metrics, controlCenter: control,
                openQuota: accessories.openQuota ?? ConversationWindowStore.shared.showQuota,
                worktreeBar: accessories.worktreeBar(model), returnApprovalID: visibleApprovalID
            )
            .padding(.trailing, trailingContentInset)
        }
        .overlay(alignment: .top) {
            if accessories.isStandalone || accessories.supportsKeyboardSearch {
                ChatQuotaBanner(control: control, metrics: metrics)
                    .padding(.trailing, trailingContentInset)
            }
        }
        .background {
            if accessories.messageSearch == nil, accessories.isStandalone || accessories.supportsKeyboardSearch {
                // As in the main chat, search has no visible button; this keeps ⌘F working.
                Button("") { searching.toggle() }
                    .keyboardShortcut("f", modifiers: .command)
                    .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
            }
        }

        .dockSheet(item: $image) { ChatImagePreviewModal(image: $0.image) }
        .onReceive(
            Publishers.MergeMany(
                DockModel.change(model.$sessionID), DockModel.change(model.$sessionStorageID),
                DockModel.change(model.$profileScopeID), DockModel.change(model.$status),
                DockModel.change(model.$isSending))
        ) { _ in
            if accessories.isStandalone || accessories.supportsKeyboardSearch { presentationRevision &+= 1 }
        }
    }
}

/// The divider's resize cursor. A push/pop pair loses to the transcripts' text cursors and the
/// app's cursor arbiter, which reset it the moment it shows; the native pointer style rides
/// SwiftUI's own cursor updates, and the macOS 14 fallback re-asserts it on every move.
struct ColumnResizeCursor: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.pointerStyle(.columnResize)
        } else {
            content.onContinuousHover { phase in
                if case .active = phase { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
            }
        }
    }
}
