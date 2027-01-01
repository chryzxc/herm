import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Fullscreen navigation stays visible as a quiet operational queue. It is
/// intentionally list-led rather than another dashboard: selecting an item
/// always changes the central work surface.
enum SessionAttentionDot: Equatable, Sendable {
    case warning, clarification, failure, success, activity

    var color: Color {
        switch self {
        case .warning: .dockWarning
        case .clarification: DockStatusTone.working.color
        case .failure: .dockDestructive
        case .success: .dockSuccess
        case .activity: DockStatusTone.working.color
        }
    }
}

/// A session's live working/unread state, shown alongside `SessionAttentionDot`
/// wherever a session row is rendered. Working takes priority over unread; both
/// stay silent when the session is idle and read.
struct SessionActivityGlyph: View {
    let isWorking: Bool
    let hasUnreadUpdate: Bool
    var session: HermesSession? = nil

    var body: some View {
        if isWorking {
            DockActivityIndicator(state: .running, role: .compact)
        } else if hasUnreadUpdate, let session {
            SessionUnreadReplyBadge(session: session)
        }
    }
}

/// Aggregate the resolved statuses used by conversation rows.
struct ChatRailActivity: Equatable, Sendable {
    let isWorking: Bool
    let unreadCount: Int

    init(statuses: [SidebarSessionStatus], foregroundWorking: Bool, isConnected: Bool) {
        isWorking = isConnected && (foregroundWorking || statuses.contains(.working))
        unreadCount = statuses.filter { $0 == .unreadComplete }.count
    }

    init(merging activities: [Self]) {
        isWorking = activities.contains(where: \.isWorking)
        unreadCount = activities.reduce(0) { $0 + $1.unreadCount }
    }

    var unreadBadgeLabel: String { unreadCount > 99 ? "99+" : "\(unreadCount)" }

    var summary: String {
        var parts: [String] = []
        if isWorking { parts.append("Sessions running") }
        if unreadCount > 0 {
            parts.append("\(unreadCount) completed chat\(unreadCount == 1 ? "" : "s") to review")
        }
        return parts.joined(separator: ", ")
    }
}

struct ConversationRepositoryBadgePresentation: Equatable {
    static let maximumLabelLength = 24

    let label: String
    let accessibilityLabel: String

    static func make(projectName: String?, isProjectLinked: Bool) -> Self? {
        guard isProjectLinked,
            let projectName,
            !projectName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }

        let trimmedName = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastPathComponent = URL(fileURLWithPath: trimmedName).lastPathComponent
        let normalizedName = lastPathComponent.isEmpty ? trimmedName : lastPathComponent
        guard !normalizedName.isEmpty else { return nil }

        let label: String
        if normalizedName.count > maximumLabelLength {
            label = String(normalizedName.prefix(maximumLabelLength - 1)) + "…"
        } else {
            label = normalizedName
        }
        return Self(
            label: label,
            accessibilityLabel: "Repository \(label)"
        )
    }
}

struct ConversationRepositoryBadgeAssociationProjection {
    struct Group {
        let sessionIDs: Set<String>
        let title: String
        let isLinked: Bool

        init(sessionIDs: [String], title: String, isLinked: Bool) {
            self.sessionIDs = Set(sessionIDs)
            self.title = title
            self.isLinked = isLinked
        }
    }

    let linkedSessionIDs: Set<String>
    let projectNameBySessionID: [String: String]

    init(groups: [Group]) {
        var linkedSessionIDs = Set<String>()
        var projectNameBySessionID: [String: String] = [:]
        for group in groups where group.isLinked {
            linkedSessionIDs.formUnion(group.sessionIDs)
            for sessionID in group.sessionIDs where projectNameBySessionID[sessionID] == nil {
                projectNameBySessionID[sessionID] = group.title
            }
        }
        self.linkedSessionIDs = linkedSessionIDs
        self.projectNameBySessionID = projectNameBySessionID
    }

    func badge(for sessionID: String) -> ConversationRepositoryBadgePresentation? {
        ConversationRepositoryBadgePresentation.make(
            projectName: projectNameBySessionID[sessionID],
            isProjectLinked: linkedSessionIDs.contains(sessionID)
        )
    }

    func isLinked(sessionID: String) -> Bool {
        linkedSessionIDs.contains(sessionID)
    }

    func projectName(for sessionID: String) -> String? {
        projectNameBySessionID[sessionID]
    }
}

/// Primary navigation: Chats, pinned destinations, and a menu for every destination. Chats opens the
/// session lists panel; GitHub supplies its own section navigation beside its page.
struct SessionNavRail: View {
    let model: DockModel
    let controlCenter: ControlCenterModel
    let pullRequestCenter: PullRequestCenterModel
    let workspaceStore: WorkspaceStore
    @ObservedObject var agentUpdateService: HermesUpdateService
    @ObservedObject var appUpdater = HermAppUpdater.shared
    @ObservedObject var navigationState: SessionNavigationState
    @ObservedObject var dockThemeStore: DockThemeStore
    @AppStorage(DockRailDestination.pinsKey) private var pinnedDestinations = DockRailDestination.defaultPins
    @AppStorage(QuotaRailRing.preferenceKey) private var showsQuotaRings = QuotaRailRing.defaultShown
    @State private var showsDestinations = false
    @State private var showsViewMenu = false
    @State private var showsSkinMenu = false
    @State private var showsBotAppearanceMenu = false
    @State private var showsDensityMenu = false
    @State private var showsNotchMenu = false
    @State private var showsVoiceMenu = false
    @State private var showsStatusBarMenu = false
    @State private var showsUpdatesMenu = false
    @AppStorage(DockWorkspaceScale.preferenceKey) private var textSize = DockWorkspaceScale.defaultTextSize
    @ObservedObject private var desktopPlugins = DesktopPluginStore.shared
    @State private var dragOrder: [DockRailItem]?
    @State private var draggingItem: DockRailItem?
    @State private var dragOffset: CGFloat = 0
    @State private var dragStartIndex = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isChatsActive: Bool
    let isBotsActive: Bool
    let isGitHubActive: Bool
    let onOpenChats: () -> Void
    let onOpenBots: () -> Void
    let onOpenGlobal: (ControlTab) -> Void
    let onOpenArtifacts: () -> Void
    let onOpenGitHub: (GitHubWorkspaceSection) -> Void
    let onOpenPlugin: (String) -> Void
    let isFullscreen: Bool
    var isHermesConnected = true
    var hermesConnectionIssue: String?
    var openConnectedSession: ((SecondaryGatewayWorkspace?, HermesSession) -> Void)?
    var onReconnect: () async throws -> Void = {}
    let isDockedWindow: Bool
    let onFullscreenToggle: () -> Void
    let onOpenWindow: (() -> Void)?
    var overview: ((@escaping () -> Void) -> AnyView)?
    @State private var showingOverview = false
    @State private var overviewInMenu = false
    @State private var overviewOrigin = WorkspaceFocusReturn()

    var body: some View {
        let style = DockThemePalette(theme: dockThemeStore.selectedThemeID)
        GeometryReader { proxy in
            railContent(style: style, quotaHeight: proxy.size.height / 2)
        }
        .dockPadding(.horizontal, 7)
        .dockPadding(.top, 12)
        .dockPadding(.bottom, 8)
        .frame(width: DockWindowChrome.navigationRailWidth)
        .frame(maxHeight: .infinity)
        .dockShellChrome()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Herm navigation")
        .task { await desktopPlugins.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await desktopPlugins.refresh() }
        }
    }

    private func railContent(style: DockThemePalette, quotaHeight: CGFloat) -> some View {
        VStack(spacing: 4) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 4) {
                    VStack(spacing: 4) {
                        ChatRailButton(
                            model: model, control: controlCenter, store: workspaceStore,
                            isSelected: isChatsActive, style: style, action: onOpenChats
                        )
                    }
                    ForEach(dragOrder ?? orderedPins) { item in
                        let isDragging = draggingItem == item
                        pinnedDestination(item, style: style)
                            .dockContextMenu {
                                Button("Unpin \(title(item)) from sidebar", icon: .pushPinSlash) { togglePin(item) }
                            }
                            .offset(y: isDragging ? dragOffset : 0)
                            .dockDragLift(isDragging, scale: 1.08)
                            .simultaneousGesture(reorderGesture(for: item))
                    }
                    destination(
                        "More destinations", icon: .dotsThree,
                        isSelected: menuItems.contains { !pins.contains($0) && isSelected($0) },
                        style: style
                    ) {
                        overviewOrigin.capture()
                        overviewInMenu = false
                        showsDestinations.toggle()
                    }
                    .dockPopover(isPresented: $showsDestinations, arrowEdge: .trailing) {
                        if overviewInMenu, let overview {
                            overview { showsDestinations = false }
                                .onDisappear { overviewOrigin.restore() }
                        } else {
                            destinationMenu
                        }
                    }
                }
                .padding(.top, 6)  // room for the chat badge above its icon
            }
            // Global window chrome: applies to the whole workspace, not one chat.
            VStack(spacing: 4) {
                if showsQuotaRings {
                    QuotaRailRings(control: controlCenter, maximumListHeight: quotaHeight)
                }
                HermesConnectionButton(
                    isConnected: isHermesConnected, issue: hermesConnectionIssue,
                    primaryModel: model, installedVersion: agentUpdateService.installed?.displayVersion,
                    service: controlCenter.gatewayService, style: style, primaryControl: controlCenter,
                    openConnectedSession: openConnectedSession,
                    onReconnect: onReconnect,
                    onOpenSettings: {
                        UserDefaults.standard.set(
                            SettingsCategory.gateway.rawValue, forKey: SettingsCategory.preferenceKey)
                        onOpenGlobal(.core)
                    })
                destination(
                    "Settings and appearance", icon: .gear,
                    isSelected: navigationState.selection.isGlobalSelected(.core),
                    showsUpdateBadge: hasUpdateBadge, style: style
                ) {
                    showsViewMenu.toggle()
                }
                .dockPopover(isPresented: $showsViewMenu, arrowEdge: .trailing) { viewMenu }
            }
        }
    }

    @ViewBuilder private func pinnedDestination(_ item: DockRailItem, style: DockThemePalette) -> some View {
        let label = title(item)
        let button = destination(
            label, icon: icon(item), isSelected: isSelected(item), glyph: pluginGlyph(item, size: 17), style: style
        ) { open(item) }
        switch item {
        case .builtIn(.workspace):
            button.dockPopover(isPresented: $showingOverview, arrowEdge: .trailing) {
                if let overview {
                    overview { showingOverview = false }.onDisappear { overviewOrigin.restore() }
                }
            }
        case .builtIn(.bots):
            BotRailStatus(model: model, style: style) { button }
        case .builtIn(.github), .builtIn(.tasks), .builtIn(.kanban):
            RailActivityBadge(
                item: item, title: label, control: controlCenter, pullRequests: pullRequestCenter, style: style
            ) { button }
        default:
            button
        }
    }

    private func destination(
        _ title: String, icon: Ph, isSelected: Bool, showsUpdateBadge: Bool = false, glyph: Text? = nil,
        style: DockThemePalette, action: @escaping () -> Void
    ) -> some View {
        DockRailButton(
            title: title, icon: icon, isSelected: isSelected, showsUpdateBadge: showsUpdateBadge, glyph: glyph,
            style: style, action: action)
    }

    private var pins: Set<DockRailItem> { DockRailItem.pins(pinnedDestinations) }
    /// Pins the rail can show now; a plugin that is uninstalled keeps its pin, hidden.
    private var orderedPins: [DockRailItem] { DockRailItem.ordered(pinnedDestinations).filter(isAvailable) }
    /// Built-in destinations, then the installed Desktop plugin pages that run in Herm.
    private var menuItems: [DockRailItem] {
        DockRailDestination.allCases.filter { $0 != .bots }.map(DockRailItem.builtIn).filter(isAvailable)
            + desktopPlugins.pages.map { .plugin($0.id) }
    }

    private func isAvailable(_ item: DockRailItem) -> Bool {
        if item == .builtIn(.workspace) { return overview != nil }
        guard case .plugin(let id) = item else { return true }
        return desktopPlugins.pages.contains { $0.id == id }
    }

    private func title(_ item: DockRailItem) -> String {
        switch item {
        case .builtIn(let destination): destination.title
        case .plugin(let id): desktopPlugins.plugin(id)?.name ?? id
        }
    }

    private func icon(_ item: DockRailItem) -> Ph {
        switch item {
        case .builtIn(let destination): destination.icon
        case .plugin: .puzzlePiece
        }
    }

    /// The plugin's own sidebar icon when Herm can draw it; the puzzle `icon(item)` otherwise.
    private func pluginGlyph(_ item: DockRailItem, size: CGFloat) -> Text? {
        guard case .plugin(let id) = item else { return nil }
        return DesktopPluginIcon.glyph(desktopPlugins.plugin(id)?.codicon, size: size)
    }

    /// One rail slot: button height plus the stack spacing.
    private static let slotHeight: CGFloat = 42

    /// The lifted button follows the pointer while its neighbours spring aside.
    private func reorderGesture(for item: DockRailItem) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { value in
                var order = dragOrder ?? orderedPins
                guard let current = order.firstIndex(of: item) else { return }
                if draggingItem != item {
                    draggingItem = item
                    dragOrder = order
                    dragStartIndex = current
                }
                let target = min(
                    max(dragStartIndex + Int((value.translation.height / Self.slotHeight).rounded()), 0),
                    order.count - 1)
                if target != current {
                    order = DockRailItem.moving(item, to: target, in: order)
                    withAnimation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.16)) {
                        dragOrder = order
                    }
                }
                // Keep the button under the pointer even though its slot moved.
                dragOffset = value.translation.height - CGFloat(target - dragStartIndex) * Self.slotHeight
            }
            .onEnded { _ in
                let order = dragOrder ?? orderedPins
                withAnimation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.2)) {
                    dragOffset = 0
                    draggingItem = nil
                    pinnedDestinations = DockRailItem.raw(visible: order, keepingHiddenFrom: pinnedDestinations)
                }
                dragOrder = nil
            }
    }

    private func isSelected(_ item: DockRailItem) -> Bool {
        switch item {
        case .plugin(let id): navigationState.selection.selection == .plugin(id)
        case .builtIn(.workspace): showingOverview || (showsDestinations && overviewInMenu)
        case .builtIn(.github): isGitHubActive
        case .builtIn(.artifacts): navigationState.selection.selection == .artifacts
        case .builtIn(.bots): isBotsActive
        case .builtIn(let destination):
            destination.tab.map { navigationState.selection.isGlobalSelected($0) } ?? false
        }
    }

    private func togglePin(_ item: DockRailItem) {
        pinnedDestinations = DockRailItem.toggling(item, in: pinnedDestinations)
    }

    private func open(_ item: DockRailItem) {
        if item == .builtIn(.workspace) {
            if showsDestinations {
                overviewInMenu = true
            } else {
                overviewOrigin.capture()
                showingOverview.toggle()
            }
            return
        }
        showsDestinations = false
        switch item {
        case .plugin(let id): onOpenPlugin(id)
        case .builtIn(.github): onOpenGitHub(navigationState.selectedGitHubSection)
        case .builtIn(.artifacts): onOpenArtifacts()
        case .builtIn(.bots): onOpenBots()
        case .builtIn(let destination):
            if let tab = destination.tab { onOpenGlobal(tab) }
        }
    }

    private var hasUpdateBadge: Bool { agentUpdateService.phase == .updateAvailable || appUpdater.hasUpdate }

    /// Settings, quick controls, and window mode.
    private var viewMenu: some View {
        VStack(alignment: .leading, spacing: 2) {
            viewMenuRow("Settings", selected: navigationState.selection.isGlobalSelected(.core)) {
                showsViewMenu = false
                onOpenGlobal(.core)
            }
            viewMenuRow("Skins", selected: false, hasSubmenu: true) { showsSkinMenu.toggle() }
                .dockPopover(isPresented: $showsSkinMenu, arrowEdge: .trailing) { skinMenu }
            viewMenuRow("Density", selected: false, hasSubmenu: true) { showsDensityMenu.toggle() }
                .dockPopover(isPresented: $showsDensityMenu, arrowEdge: .trailing) { densityMenu }
            viewMenuRow("Agent appearance", selected: false, hasSubmenu: true) { showsBotAppearanceMenu.toggle() }
                .dockPopover(isPresented: $showsBotAppearanceMenu, arrowEdge: .trailing) {
                    BotAppearanceSettings().dockPadding(8).frame(width: 300)
                }
            viewMenuRow("Notch", selected: false, hasSubmenu: true) { showsNotchMenu.toggle() }
                .dockPopover(isPresented: $showsNotchMenu, arrowEdge: .trailing) { NotchQuickMenu() }
            viewMenuRow("Voice", selected: false, hasSubmenu: true) { showsVoiceMenu.toggle() }
                .dockPopover(isPresented: $showsVoiceMenu, arrowEdge: .trailing) {
                    VoiceQuickSettings(
                        recognitionStatus: (model.notchVoiceNoticeTarget ?? model).voiceMic.recognitionStatus)
                }
            viewMenuRow("Status bar", selected: false, hasSubmenu: true) { showsStatusBarMenu.toggle() }
                .dockPopover(isPresented: $showsStatusBarMenu, arrowEdge: .trailing) {
                    WorkspaceStatusBarSettings.QuickMenu()
                }
            viewMenuRow(
                "Updates", selected: false, hasSubmenu: true,
                badgeColor: hasUpdateBadge ? DockThemePalette(theme: dockThemeStore.selectedThemeID).warning : nil
            ) {
                showsUpdatesMenu.toggle()
            }
            .dockPopover(isPresented: $showsUpdatesMenu, arrowEdge: .trailing) {
                SoftwareUpdateControls(appUpdater: appUpdater, agentUpdateService: agentUpdateService, compact: true)
            }
            if let onOpenWindow {
                Color.dockBorderLight.frame(height: 0.5).dockPadding(.vertical, 4)
                viewMenuRow(isDockedWindow ? "Switch to floating" : "Switch to window", selected: false) {
                    showsViewMenu = false
                    onOpenWindow()
                }
            }
        }
        .dockPadding(6)
        .frame(width: 220)
    }

    private var skinMenu: some View {
        VStack(alignment: .trailing, spacing: 0) {
            DockSkinImportActions(store: dockThemeStore, allowsRemoval: false)
                .dockPadding(8)
            skinGrid
        }
        .frame(width: 600, height: 460)
    }

    @State private var skinQuery = ""
    @ViewBuilder private var skinGrid: some View {
        DockSearchField(placeholder: "Search themes", text: $skinQuery).dockPadding(.horizontal, 8)
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(
                    dockThemeStore.availableThemes.filter {
                        skinQuery.isEmpty || $0.title.localizedCaseInsensitiveContains(skinQuery)
                            || $0.signature.localizedCaseInsensitiveContains(skinQuery)
                    }
                ) { theme in
                    let selected = dockThemeStore.selectedThemeID == theme
                    Button {
                        withAnimation(.dockEase(duration: 0.16)) { dockThemeStore.selectedThemeID = theme }
                    } label: {
                        DockSkinGalleryCard(theme: theme, selected: selected) { EmptyView() }
                    }
                    .buttonStyle(.dockHover)
                    .help(theme.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .dockSkinContextMenu(for: theme, store: dockThemeStore)
                }
            }
            .dockPadding(8)
        }
    }

    private var densityMenu: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(
                [(DockWorkspaceScale.defaultTextSize, "Default"), (DockWorkspaceScale.compactTextSize, "Compact")],
                id: \.1
            ) { size, title in
                let selected = DockWorkspaceScale.supportedTextSize(textSize) == size
                Button {
                    textSize = size
                } label: {
                    HStack(spacing: 8) {
                        DockIcon(.check, size: 12, color: .dockPrimaryText).opacity(selected ? 1 : 0)
                        Text(title).dockFont(.body)
                        Spacer(minLength: 0)
                    }
                    .dockPadding(8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.dockHover)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .dockPadding(6)
        .frame(width: 160)
    }

    private func viewMenuRow(
        _ title: String, selected: Bool, hasSubmenu: Bool = false, badgeColor: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(title).dockFont(.body)
                Spacer(minLength: 0)
                if let badgeColor { Circle().fill(badgeColor).frame(width: 7, height: 7) }
                if hasSubmenu { DockIcon(.caretRight, size: 10, color: Color.dockMetadataText) }
            }
            .dockPadding(8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .accessibilityLabel(badgeColor == nil ? title : "\(title), update available")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var destinationMenu: some View {
        ScrollView {
            VStack(spacing: 2) {
                ForEach(menuItems) { item in
                    HStack(spacing: 4) {
                        Button {
                            open(item)
                        } label: {
                            HStack(spacing: 10) {
                                let color: Color = isSelected(item) ? .dockPrimaryText : .dockSecondaryText
                                if let glyph = pluginGlyph(item, size: 16) {
                                    glyph.foregroundStyle(color).frame(width: 16)
                                } else {
                                    DockIcon(
                                        icon(item), size: 16, weight: isSelected(item) ? .fill : .regular,
                                        color: color)
                                }
                                Text(title(item)).dockFont(.body).lineLimit(1)
                                Spacer(minLength: 8)
                                if case .plugin = item {
                                    DesktopPluginBadge()
                                }
                            }
                            .dockPadding(8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.dockHover)
                        .accessibilityAddTraits(isSelected(item) ? .isSelected : [])
                        Button {
                            togglePin(item)
                        } label: {
                            DockIcon(
                                .pushPin, size: 14, weight: pins.contains(item) ? .fill : .regular,
                                color: pins.contains(item) ? .dockPrimaryText : .dockMetadataText
                            )
                            .frame(width: 32, height: 32)
                            .accessibilityAddTraits(pins.contains(item) ? .isSelected : [])
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.dockHover)
                        .help(pins.contains(item) ? "Unpin from sidebar" : "Pin to sidebar")
                        .accessibilityLabel("\(pins.contains(item) ? "Unpin" : "Pin") \(title(item))")
                        .accessibilityValue(pins.contains(item) ? "Pinned" : "Unpinned")
                    }
                    .dockSelectionBackground(
                        DockThemeShape(cornerRadius: DockLayout.controlRadius), active: isSelected(item),
                        fill: DockThemePalette(theme: DockThemeRuntime.current).selectedFill, allowsInvert: false)
                }
            }.dockPadding(8)
        }
        .frame(width: 260, height: min(440, CGFloat(menuItems.count) * 38 + 16))
        .foregroundStyle(Color.dockPrimaryText)
        .background(Color.dockCanvas)
        .dockThemedRoot()
    }

}

/// Hermes Agent backend status (what every chat depends on), then the
/// separate local messaging gateway.
private struct HermesConnectionButton: View {
    let isConnected: Bool
    let issue: String?
    let primaryModel: DockModel
    let installedVersion: String?
    let service: HermesGatewayLifecycleModel
    let style: DockThemePalette
    let primaryControl: ControlCenterModel
    let openConnectedSession: ((SecondaryGatewayWorkspace?, HermesSession) -> Void)?
    let onReconnect: () async throws -> Void
    let onOpenSettings: () -> Void
    @ObservedObject private var gateways = GatewayWorkspaces.shared
    @ObservedObject private var networkPath = HermNetworkPath.shared
    @State private var showsActions = false
    @State private var isReconnecting = false
    @State private var reconnectFailed = false

    private var title: String {
        if isConnected { return "Connected to Hermes Agent" }
        if isReconnecting { return "Connecting to Hermes Agent…" }
        return reconnectFailed ? "Reconnect failed" : "Hermes Agent offline"
    }

    private var primaryStatus: String {
        if isConnected { return "Connected" }
        if isReconnecting { return "Reconnecting…" }
        return reconnectFailed ? "Reconnect failed" : "Offline"
    }

    private var hasOtherIssues: Bool { gateways.workspaces.contains { $0.issue != nil } }
    private var summary: String {
        let backend = hasOtherIssues ? "\(title). Another gateway needs attention." : title
        switch networkPath.status {
        case .offline: return "Network offline. " + backend
        case .constrained: return "Low Data Mode. " + backend
        case .checking, .online: return backend
        }
    }

    var body: some View {
        Button {
            showsActions.toggle()
        } label: {
            DockIcon(
                networkPath.status == .offline ? .wifiSlash : isConnected ? .plugsConnected : .plugs,
                size: 15, color: style.secondaryText
            )
            .frame(width: 38, height: 30)
            .overlay(alignment: .topTrailing) {
                Circle().fill(
                    networkPath.status == .offline || networkPath.status == .constrained || hasOtherIssues
                        ? Color.dockWarning : isConnected ? style.success : style.destructive
                )
                .frame(width: 7, height: 7)
                .dockPadding(.top, 4).dockPadding(.trailing, 7)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .help(issue.map { "\(summary) · \($0)" } ?? summary)
        .accessibilityLabel("\(summary). Connection details")
        .accessibilityIdentifier("hermes-gateway-actions")
        .onChange(of: isConnected) { _, connected in
            if connected { reconnectFailed = false }
        }
        .dockPopover(isPresented: $showsActions, arrowEdge: .trailing) {
            GatewayConnectionPopover(
                primaryModel: primaryModel, installedVersion: installedVersion, isConnected: isConnected,
                status: primaryStatus, issue: issue, networkStatus: networkPath.status,
                workspaces: gateways.workspaces, service: service,
                primaryControl: primaryControl,
                openConnectedSession: openConnectedSession.map { open in
                    { gateway, session in
                        showsActions = false
                        open(gateway, session)
                    }
                }
            ) {
                if !isConnected {
                    GatewayReconnectButton(name: primaryModel.gatewaySettings.name, pending: isReconnecting) {
                        isReconnecting = true
                        Task {
                            defer { isReconnecting = false }
                            do {
                                try await onReconnect()
                                reconnectFailed = false
                            } catch {
                                reconnectFailed = true
                            }
                        }
                    }
                }
            } onOpenSettings: {
                showsActions = false
                onOpenSettings()
            }
            .frame(width: 368)
        }
    }
}

struct GatewayConnectionPopover<Reconnect: View>: View {
    let primaryModel: DockModel
    let installedVersion: String?
    let isConnected: Bool
    let status: String
    let issue: String?
    var networkStatus: HermNetworkPath.Status = .checking
    let workspaces: [SecondaryGatewayWorkspace]
    let service: HermesGatewayLifecycleModel
    var primaryControl: ControlCenterModel?
    var openConnectedSession: ((SecondaryGatewayWorkspace?, HermesSession) -> Void)?
    @ViewBuilder let reconnect: () -> Reconnect
    let onOpenSettings: () -> Void

    /// Leaves room for the fixed header and insets on short screens.
    private var maxBodyHeight: CGFloat {
        min(520, max(160, (NSScreen.main?.visibleFrame.height ?? 720) - 120))
    }

    var body: some View {
        let settings = primaryModel.gatewaySettings
        let isLocal = primaryModel.sharesMacWorkspace
        let backendTransport =
            isLocal
            ? (primaryModel.controlRPCClient as? HermesGateway)?.endpointDescription ?? settings.connectionTransport
            : settings.connectionTransport
        let networkNotice: String? =
            switch networkStatus {
            case .offline: "Network offline"
            case .constrained: "Low Data Mode"
            case .checking, .online: nil
            }
        let transport = [networkNotice, backendTransport].compactMap { $0 }.joined(separator: " · ")
        VStack(alignment: .leading, spacing: DockSpacing.group) {
            HStack(spacing: DockSpacing.control) {
                Text("Gateway connections")
                    .dockFont(.body, weight: .semibold)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button(action: onOpenSettings) {
                    HStack(spacing: DockSpacing.micro) {
                        Text("Gateway settings")
                        DockIcon(.arrowUpRight, size: 11).accessibilityHidden(true)
                    }
                }
                .buttonStyle(.dockLink)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: DockSpacing.group) {
                    GatewayConnectionInfo(
                        name: settings.name, role: "Main", status: status,
                        tone: isConnected ? .dockSuccess : .dockWarning,
                        version: GatewayVersionDetail(
                            model: primaryModel, source: isLocal ? .installed(installedVersion) : .runtime,
                            transport: transport, isConnected: isConnected),
                        issue: isConnected ? nil : issue, action: reconnect
                    )
                    if let openConnectedSession, let primaryControl {
                        GatewayTopology(
                            primary: primaryModel, control: primaryControl, workspaces: workspaces,
                            open: openConnectedSession)
                    }
                    if !workspaces.isEmpty {
                        Divider()
                        GatewayConnectionRows(workspaces: workspaces)
                    }
                    if isLocal || workspaces.contains(where: { $0.settings.mode == .local }) {
                        VStack(alignment: .leading, spacing: DockSpacing.tight) {
                            HStack {
                                DockSectionLabel(title: "Messaging gateway")
                                    .accessibilityAddTraits(.isHeader)
                                Spacer(minLength: DockSpacing.control)
                                Text("Default profile")
                                    .dockFont(.metadata)
                                    .foregroundStyle(Color.dockSecondaryText)
                            }
                            HermesGatewaySettingsView(service: service)
                        }
                        .dockPadding(DockSpacing.group)
                        .dockWell()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: maxBodyHeight).fixedSize(horizontal: false, vertical: true)
        }
        .dockButtonSize(.inline)
        .foregroundStyle(Color.dockPrimaryText)
        .dockPadding(DockSpacing.inspectorInset)
        .background(Color.dockCanvas)
    }
}

extension GatewayConnectionSettings {
    fileprivate var connectionTransport: String {
        switch mode {
        case .local: "Local backend"
        case .remote: "Remote URL"
        case .ssh: "SSH"
        case .cloud: "Hermes Cloud"
        }
    }
}

struct GatewayConnectionRows: View {
    let workspaces: [SecondaryGatewayWorkspace]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DockSectionLabel(title: "Other gateways", count: workspaces.count)
                .accessibilityAddTraits(.isHeader)
            rows
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(workspaces) { workspace in
                GatewayConnectionRow(workspace: workspace)
            }
        }
    }
}

private struct GatewayConnectionRow: View {
    let workspace: SecondaryGatewayWorkspace

    var body: some View {
        let state = workspace.reachability
        GatewayConnectionInfo(
            name: workspace.settings.name, status: workspace.connectionStatusTitle,
            tone: state == .connected ? .dockSuccess : state == .unavailable ? .dockWarning : .dockSecondaryText,
            version: GatewayVersionDetail(
                model: workspace.model, source: .runtime, transport: workspace.settings.connectionTransport,
                isConnected: state == .connected),
            issue: workspace.issue
        ) {
            if workspace.issue != nil {
                GatewayReconnectButton(
                    name: workspace.settings.name, pending: workspace.isRefreshing, action: workspace.reconnect)
            }
        }
    }
}

private struct GatewayConnectionInfo<Action: View>: View {
    let name: String
    var role: String? = nil
    let status: String
    let tone: Color
    let version: GatewayVersionDetail
    let issue: String?
    @ViewBuilder let action: () -> Action

    var body: some View {
        VStack(alignment: .leading, spacing: DockSpacing.micro) {
            GatewayConnectionHeading(name: name, role: role, status: status, tone: tone, action: action)
            version
                .dockFont(.metadata)
                .foregroundStyle(Color.dockSecondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if let issue {
                Text(issue)
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockWarning)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

struct GatewayConnectionHeading<Action: View>: View {
    let name: String
    let role: String?
    let status: String
    let tone: Color
    @ViewBuilder let action: () -> Action

    var body: some View {
        HStack(spacing: DockSpacing.tight) {
            Text(name)
                .dockFont(.body, weight: .semibold)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(name)
            if let role {
                Text(role).lineLimit(1).dockPill().fixedSize()
            }
            Spacer(minLength: 0)
            HStack(spacing: DockSpacing.micro) {
                Circle().fill(tone).frame(width: 6, height: 6).accessibilityHidden(true)
                Text(status).lineLimit(1)
            }
            .dockStatusPill(tint: tone)
            .fixedSize()
            action().fixedSize()
        }
        .frame(minHeight: DockControlMetrics.compactHeight)
    }
}

struct GatewayReconnectButton: View {
    let name: String
    let pending: Bool
    let action: () -> Void

    var body: some View {
        DockIconButton(
            icon: .arrowsClockwise, label: pending ? "Reconnecting to \(name)" : "Reconnect \(name)",
            help: "Retry the connection to \(name)", isBusy: pending,
            hasBackground: false, size: DockLayout.iconControlSize, action: action)
    }
}
