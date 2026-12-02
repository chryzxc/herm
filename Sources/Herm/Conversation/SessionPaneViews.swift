import Combine
import SwiftUI

/// The conversation workspace as columns, each a tab group of sessions. The active
/// column shows the full header. Dragging a sidebar session over the row opens a new
/// column or adds a tab to the column under the cursor.
struct SessionPaneRow<Primary: View>: View {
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
    var onOpenMarkdown: ((URL, DockModel) -> OpenURLAction.Result)?
    /// The actions menu for an inactive column's session. Session modes can activate the column.
    var columnControls: ((_ destination: QuickDestination, _ activate: @escaping () -> Void) -> AnyView)?
    /// The main conversation's metrics, so every column's composer sits at the same height.
    var metrics = ConversationWorkspaceMetrics.resolve(isFullscreen: false)
    /// The active conversation; the flag says whether it is the leftmost column.
    @ViewBuilder let primary: (Bool) -> Primary
    @State private var target: SessionPaneTarget?
    /// Resized column shares; ignored (equal columns) once the column count changes.
    @State private var columnFractions: [CGFloat] = []
    @Environment(\.dockHostResizing) private var hostResizing
    @State private var resizeStart: [CGFloat]?
    @State private var dividerUpdates = DockDividerUpdates()
    @GestureState private var isResizingColumns = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Slot: Identifiable {
        /// The active column, keyed by its own panel id: a fixed id would collide with the
        /// base column once another column is active, and SwiftUI would draw one view twice.
        case primary(id: String)
        case panel(SessionPaneStore.Panel)
        var id: String {
            switch self {
            case .primary(let id): id
            case .panel(let panel): panel.id
            }
        }
    }

    private var slots: [Slot] {
        guard isEnabled, !store.panels.isEmpty else {
            return [.primary(id: store.activePanel?.id ?? SessionPaneStore.baseColumnID)]
        }
        return store.panels.enumerated().map {
            $0.offset == store.activeIndex ? .primary(id: $0.element.id) : .panel($0.element)
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let slots = slots
            // The inspector follows the main conversation, which a room tab hides.
            let inspector =
                slots.count > 1 && store.activePanel?.selected?.groupRoomID == nil ? inspector : nil
            // Beside the active column while every column keeps its minimum width; when that
            // would crowd them, it floats over the neighbor instead of squeezing every column.
            let fitsBeside =
                (geometry.size.width - Self.inspectorWidth) / CGFloat(slots.count) >= SessionPaneStore.minColumnWidth
            let docked = fitsBeside ? inspector : nil
            let inspectorWidth = docked == nil ? 0 : Self.inspectorWidth + DockLayout.hairline
            // Explicit widths from the column shares: columns never overflow the window or clip a composer.
            let available = max(
                0, geometry.size.width - inspectorWidth - CGFloat(slots.count - 1) * DockLayout.hairline)
            let fractions = SessionPaneStore.fractions(columnFractions, count: slots.count)
            let widths = fractions.map { $0 * available }
            let activeSlot = slots.firstIndex { if case .primary = $0 { true } else { false } } ?? 0
            let inspectorStart = widths.prefix(activeSlot + 1).reduce(0, +) + CGFloat(activeSlot) * DockLayout.hairline
            // Columns keep their widths while a drag hovers: only the hints change, so the
            // transcripts never re-lay out mid-drag. The new column appears on drop.
            let zone = isEnabled ? SessionPaneStore.newColumnZone(columnCount: store.panels.count) : 0
            let isLast = { (index: Int) in index == slots.count - 1 }
            HStack(spacing: 0) {
                ForEach(Array(slots.enumerated()), id: \.element.id) { index, slot in
                    HStack(spacing: 0) {
                        if index > 0 {
                            divider(before: index, fractions: fractions, available: available).zIndex(1)
                        }
                        DockPaneViewport {
                            // Read the paced content width, not the moving divider's width.
                            GeometryReader { pane in
                                column(slot, isLeading: index == 0, width: pane.size.width)
                            }
                        }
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
                                    title: "Add as tab", icon: .plus, isActive: isTabTarget(slot)
                                )
                                .padding(.top, headerHeight)
                                .frame(width: widths[index] * (isLast(index) ? 1 - zone : 1))
                            }
                        }
                        if index == activeSlot, let inspector = docked {
                            Color.dockBorderLight.frame(width: DockLayout.hairline)
                            inspector.frame(width: Self.inspectorWidth)
                        }
                    }
                    .transition(DockMotion.reveal(from: .trailing, reduceMotion: reduceMotion))
                }
            }
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    if let inspector, docked == nil {
                        // After the active column, or before it when that would run off the window.
                        let end = inspectorStart
                        let x =
                            end + Self.inspectorWidth <= geometry.size.width
                            ? end : max(0, end - widths[activeSlot] - Self.inspectorWidth - DockLayout.hairline)
                        HStack(spacing: 0) {
                            Color.dockBorderLight.frame(width: DockLayout.hairline)
                            inspector.frame(width: Self.inspectorWidth)
                            Color.dockBorderLight.frame(width: DockLayout.hairline)
                        }
                        .frame(height: geometry.size.height)
                        .background(Color.dockOpaqueCanvas)
                        .transition(
                            DockMotion.reveal(from: end == x ? .leading : .trailing, reduceMotion: reduceMotion)
                        )
                        .offset(x: x)
                    }
                }
                .animation(DockMotion.disclosure(reduceMotion: reduceMotion), value: inspector != nil)
            }
            .overlay(alignment: .trailing) {
                if target != nil, zone > 0 {
                    SessionPaneDropHint(title: "New column", icon: .columnsPlusRight, isActive: isNewColumnTarget)
                        .padding(.top, headerHeight)
                        .frame(width: (widths.last ?? 0) * zone)
                }
            }
            .animation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.28), value: slots.map(\.id))
            .animation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.2), value: target)
            .environment(\.dockHostResizing, hostResizing || isResizingColumns)
            .onChange(of: isResizingColumns) { _, active in
                if !active { endResize() }
            }
            .onChange(of: slots.map(\.id)) { _, _ in endResize() }
            .onDisappear { endResize() }
            .onDrop(
                of: [SessionPaneDrag.pasteboardType.rawValue],
                delegate: SessionPaneDropDelegate(
                    store: store, width: geometry.size.width,
                    fractions: fractions, inspectorStart: inspectorStart, inspectorWidth: inspectorWidth,
                    fixedTarget: isEnabled ? nil : .tab(store.activeIndex), reduceMotion: reduceMotion, target: $target)
            )
        }
    }

    static var inspectorWidth: CGFloat { 360 }

    /// A hairline with a wider grab area: dragging trades width between its two
    /// neighbors (each at least `minColumnWidth`); double-clicking evens the columns.
    private func divider(before index: Int, fractions: [CGFloat], available: CGFloat) -> some View {
        Color.dockBorderLight
            .frame(width: DockLayout.hairline)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .modifier(ColumnResizeCursor())
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .updating($isResizingColumns) { _, active, _ in active = available > 0 }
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
                    .onTapGesture(count: 2) { columnFractions = [] }
                    .accessibilityLabel("Resize columns")
            }
    }

    private func resizeColumn(before index: Int, delta: CGFloat, available: CGFloat) {
        guard available > 0, let resizeStart else { return }
        let next = SessionPaneStore.resized(
            resizeStart, divider: index - 1, delta: delta / available,
            minFraction: SessionPaneStore.minColumnWidth / available)
        if columnFractions != next { columnFractions = next }
    }

    private func endResize() {
        dividerUpdates.cancel()
        resizeStart = nil
    }

    @ViewBuilder
    private func column(_ slot: Slot, isLeading: Bool, width: CGFloat) -> some View {
        switch slot {
        case .primary:
            // A group chat tab in the active column shows the room, not the main conversation.
            if let panel = store.activePanel, panel.selected?.groupRoomID != nil {
                SessionPanelView(panel: panel, store: store, control: control, bots: bots, metrics: metrics) {
                    header($0, panel: panel, isLeading: isLeading, width: width)
                }
            } else {
                primary(isLeading)
            }
        case .panel(let panel):
            SessionPanelView(
                panel: panel, store: store, control: control, bots: bots, metrics: metrics,
                workspaceConversation: store.workspaceConversation(for: panel),
                onOpenMarkdown: onOpenMarkdown
            ) {
                header($0, panel: panel, isLeading: isLeading, width: width)
            }
        }
    }

    private var isNewColumnTarget: Bool {
        if case .newPanel = target { return true }
        return false
    }

    private func isTabTarget(_ slot: Slot) -> Bool {
        guard case .tab(let index) = target else { return false }
        switch slot {
        case .primary: return index == (store.panels.isEmpty ? 0 : store.activeIndex)
        case .panel(let panel): return store.panels.firstIndex { $0.id == panel.id } == index
        }
    }

    /// An inactive column's title row, matching the primary header's height, fill and separator.
    private func header(_ content: AnyView, panel: SessionPaneStore.Panel, isLeading: Bool, width: CGFloat)
        -> some View
    {
        let showsLeading = isLeading && leadingControls != nil
        return HStack(spacing: 4) {
            if showsLeading, let leadingControls { leadingControls }
            content
            // A room column has no session to activate; its actions sit in the room's own bar.
            if let destination = panel.selected, let selectedID = destination.paneID, destination.groupRoomID == nil {
                let activate = { store.activate(selectedID, in: panel.id) }
                Spacer(minLength: 8)
                columnControls?(destination, activate)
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
                tabs: SessionPaneTabStrip.items(panel: panel, store: store, liveTitle: liveTitle))
        } else {
            fallback
        }
    }
}

/// Session tabs that share the row width; titles truncate with an ellipsis instead of
/// collapsing to icons, and the selected tab keeps its title longest.
struct SessionPaneTabStrip: View {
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
    @ObservedObject private var status = SessionPaneStore.shared.tabStatus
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
                        let mainChatBot = roster?.bots.first {
                            $0.chat?.sessionID == tab.sessionID && $0.chat != nil
                        }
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
                        let members: [BotSummary] =
                            tab.groupRoomID.flatMap { roomID in
                                roster?.groupChats.rooms.first { $0.id == roomID }?.members.compactMap {
                                    roster?.botsByID[$0.profile]
                                }
                            } ?? []
                        SessionPaneTab(
                            tab: tab, bot: bot, isMainChat: mainChatBot != nil,
                            avatar: bot.flatMap { roster?.avatarImages[$0.id] },
                            members: members, avatarImages: roster?.avatarImages ?? [:],
                            status: tab.gatewayID == nil ? status.entries[tab.id] : nil,
                            gatewayName: gateway?.settings.name
                        )
                        .id(tab.id)
                    }
                }
            }
            .onAppear { scrollToSelected(proxy) }
            .onChange(of: selectedID) { _, _ in scrollToSelected(proxy) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Wins width over the header's spacer, which would otherwise take half and clip the tabs.
        .layoutPriority(1)
    }

    private var selectedID: String? { tabs.first(where: \.isSelected)?.id }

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
    var members: [BotSummary] = []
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
                                ForEach(members.prefix(3)) { member in
                                    BotAvatarView(
                                        bot: member, imageData: avatarImages[member.id], size: 16, animated: false
                                    )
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
                    Button(action: close) {
                        DockIcon(.x, size: 10, color: tab.isSelected ? .dockPrimaryText : .dockSecondaryText)
                            .frame(width: 22, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.dockHover)
                    .accessibilityLabel("Close \(title)")
                }
            }
        }
        .dockFont(.control, weight: .medium)
        .foregroundStyle(tab.isSelected ? Color.dockPrimaryText : Color.dockSecondaryText)
        .dockSelectionBackground(
            DockThemeShape(cornerRadius: DockLayout.controlRadius - 1), active: tab.isSelected,
            fill: DockThemePalette(theme: DockThemeRuntime.current).selectedFill, allowsInvert: false
        )
        .background(!tab.isSelected && hovered ? Color.dockSurface2 : Color.clear)
        .clipShape(DockThemeShape(cornerRadius: DockLayout.controlRadius - 1))
        .onHover { hovered = $0 }
        .contextMenu {
            if let close = tab.close { Button("Close tab", action: close) }
        }
    }
}

/// A group chat opened from Bots has no columns yet. Dropping a session on it makes the room
/// the first column's tab and opens the session as a tab or new column beside it, like any chat.
struct SessionPaneRoomDrop: ViewModifier {
    let store: SessionPaneStore
    let room: GroupRoom
    let headerHeight: CGFloat
    /// The room now lives in the columns; the caller stops showing it on its own.
    let onAdopted: () -> Void
    @State private var target: SessionPaneTarget?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        GeometryReader { geometry in
            let zone = SessionPaneStore.newColumnZone(columnCount: 1)
            content
                .overlay {
                    if let target {
                        HStack(spacing: 0) {
                            SessionPaneDropHint(title: "Add as tab", icon: .plus, isActive: target == .tab(0))
                                .frame(width: geometry.size.width * (1 - zone))
                            SessionPaneDropHint(
                                title: "New column", icon: .columnsPlusRight, isActive: target != .tab(0)
                            )
                            .frame(width: geometry.size.width * zone)
                        }
                        .padding(.top, headerHeight)
                    }
                }
                .onDrop(
                    of: [SessionPaneDrag.pasteboardType.rawValue],
                    delegate: SessionPaneDropDelegate(
                        store: store, width: geometry.size.width, fractions: [], reduceMotion: reduceMotion,
                        target: $target,
                        prepare: {
                            store.open(SessionPaneDrag(room: room).destination, target: .tab(0))
                            onAdopted()
                        }))
        }
    }
}

extension View {
    @ViewBuilder
    func sessionPaneRoomDrop(
        store: SessionPaneStore, room: GroupRoom, headerHeight: CGFloat, isEnabled: Bool = true,
        onAdopted: @escaping () -> Void
    ) -> some View {
        if isEnabled {
            modifier(SessionPaneRoomDrop(store: store, room: room, headerHeight: headerHeight, onAdopted: onAdopted))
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
                of: [SessionPaneDrag.pasteboardType.rawValue],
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

private struct SessionPanelView<Header: View>: View {
    let panel: SessionPaneStore.Panel
    let store: SessionPaneStore
    let control: ControlCenterModel
    let bots: BotModeModel
    let metrics: ConversationWorkspaceMetrics
    let workspaceConversation: DockModel?
    let onOpenMarkdown: ((URL, DockModel) -> OpenURLAction.Result)?
    let header: (AnyView) -> Header
    @ObservedObject private var chat: EdgeQuickConversationModel

    init(
        panel: SessionPaneStore.Panel, store: SessionPaneStore, control: ControlCenterModel, bots: BotModeModel,
        metrics: ConversationWorkspaceMetrics, workspaceConversation: DockModel? = nil,
        onOpenMarkdown: ((URL, DockModel) -> OpenURLAction.Result)? = nil,
        header: @escaping (AnyView) -> Header
    ) {
        self.panel = panel
        self.store = store
        self.control = control
        self.bots = bots
        self.metrics = metrics
        self.workspaceConversation = workspaceConversation
        self.onOpenMarkdown = onOpenMarkdown
        self.header = header
        chat = panel.chat
    }

    private var tabStrip: some View {
        SessionPaneTabStrip(
            tabs: SessionPaneTabStrip.items(
                panel: panel, store: store,
                liveTitle: workspaceConversation?.currentSessionTitle ?? chat.conversation?.currentSessionTitle))
    }

    var body: some View {
        if let roomID = panel.selected?.groupRoomID, let bots = router?.bots {
            // The tab names the room; its thread and room actions sit at the tab row's trailing
            // edge, where a bot chat keeps its menu.
            GroupChatView(
                store: bots.groupChats, botMode: bots, roomID: roomID, metrics: metrics,
                quotaControl: control,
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
            } onOpenRoom: { id in
                // A group edited into a new one opens as a tab beside this room.
                guard let room = bots.groupChats.rooms.first(where: { $0.id == id }),
                    let index = store.panels.firstIndex(where: { $0.id == panel.id })
                else { return }
                store.open(SessionPaneDrag(room: room).destination, target: .tab(index))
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
                        sessionContent
                            .environment(\.richHostActionRouter, gateway == nil ? hostRouter : nil)
                            .environment(\.botActivityPresentation, (gateway?.bots ?? bots).activityPresentation)
                            .environment(
                                \.markdownOpenURL,
                                OpenURLAction { url in
                                    guard let onOpenMarkdown,
                                        let conversation = workspaceConversation ?? chat.conversation
                                    else { return .systemAction }
                                    if let id = panel.selectedID {
                                        store.activate(id, in: panel.id)
                                    } else {
                                        store.focusWorkspaceConversation()
                                    }
                                    return onOpenMarkdown(url, conversation)
                                })
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    @Environment(\.chatContextRouter) private var router
    @Environment(\.richHostActionRouter) private var hostRouter

    private var gateway: SecondaryGatewayWorkspace? {
        panel.selected?.gatewayID.flatMap(GatewayWorkspaces.shared.workspace)
            ?? (panel.selected == nil
                ? store.runtime?.secondaryGatewaySettings.flatMap {
                    GatewayWorkspaces.shared.workspace($0.id)
                } : nil)
    }

    private func context(for conversation: DockModel?) -> ChatContextRouter? {
        guard let conversation else { return nil }
        if let gateway { return router?.scope(to: gateway, model: conversation) }
        return router?.scopeToPrimary(model: conversation)
    }

    @ViewBuilder private var sessionContent: some View {
        if let workspaceConversation {
            SessionPaneChat(
                model: workspaceConversation, control: gateway?.control ?? control,
                bots: gateway?.bots ?? bots, metrics: metrics
            )
            .environment(\.chatContextRouter, context(for: workspaceConversation))
        } else {
            SessionPaneChatContent(
                chat: chat, control: gateway?.control ?? control, bots: gateway?.bots ?? bots,
                metrics: metrics, contentID: panel.selectedID
            ) {
                store.retry(panel.id)
            }
            .environment(\.chatContextRouter, context(for: chat.conversation))
        }
    }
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
    let onRetry: () -> Void

    var body: some View {
        // One loading state at a time: the transcript has its own, so the pane never
        // overlays a second one on top of it.
        if let conversation = chat.conversation, !chat.paneLoadFailed || conversation.hasReadableStoredTranscript,
            !(chat.isLoading && conversation.sessionTranscriptPreview == nil && conversation.messages.isEmpty)
        {
            VStack(spacing: 0) {
                SessionPaneChat(
                    model: conversation, control: control, bots: bots, metrics: metrics, accessories: accessories
                )
                .id(contentID)
                if chat.paneLoadFailed || conversation.isShowingReadOnlyStoredTranscript { retryButton }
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
                retryButton
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ConversationLoadingState()
        }
    }

    private var retryButton: some View {
        Button("Retry", action: onRetry)
            .buttonStyle(.dockSecondary)
            .disabled(chat.isLoading)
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

    init(
        model: DockModel, control: ControlCenterModel, bots: BotModeModel, metrics: ConversationWorkspaceMetrics,
        accessories: SessionPaneChatAccessories = SessionPaneChatAccessories()
    ) {
        self.model = model
        self.control = control
        self.bots = bots
        self.metrics = metrics
        self.accessories = accessories
    }

    var body: some View {
        let _ = presentationRevision
        let showsWelcome =
            accessories.centersWelcome && model.displayedTranscriptMessages.isEmpty
            && model.currentConversationApproval?.resolved != false
            && !model.isRestoringSession && (model.sessionTranscriptPreview != nil || model.status != .working)
        return ConversationComposerLayout(showsWelcome: showsWelcome, hermFaceID: nil) {
            ConversationTranscriptView(
                model: model, controlCenter: control, botMode: bots, messageActionState: actions,
                voiceOutput: voice, conversationMetrics: metrics, conversationHermFaceID: nil,
                isShowingMessageSearch: accessories.messageSearch ?? $searching,
                pinnedMessageJumpID: accessories.pinnedJump ?? $jumpID, selectedChatImage: $image,
                latestJumpRequest: accessories.latestJumpRequest, animatesEmptyState: !accessories.centersWelcome
            )
            .equatable()
            .environment(
                \.sessionPreviewWorkspace,
                accessories.isStandalone || model.secondaryGatewaySettings != nil
                    ? WorkspaceIdentity.session(model) : previewWorkspace
            )
            .environment(
                \.markdownOpenURL,
                model.sharesMacWorkspace
                    ? markdownOpenURL
                    : OpenURLAction { url in
                        if url.isFileURL {
                            SessionMessageTabs.shared.open(.file(url), in: WorkspaceIdentity.session(model))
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
                worktreeBar: accessories.worktreeBar(model), returnApprovalID: visibleApprovalID)
        }
        .overlay(alignment: .top) {
            if accessories.isStandalone || accessories.supportsKeyboardSearch {
                ChatQuotaBanner(control: control, metrics: metrics)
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
