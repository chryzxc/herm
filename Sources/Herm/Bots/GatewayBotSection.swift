import Combine
import SwiftUI

struct GatewayBotListSource: Identifiable, Equatable {
    let gatewayID: String?
    let name: String
    let isLocal: Bool
    let bots: BotModeModel
    var runtime: DockModel?

    var id: String { gatewayID ?? "" }

    @MainActor func header(count: Int?, isExpanded: Binding<Bool>?, style: DockThemePalette) -> some View {
        DockSectionHeader(
            title: name, count: count, isExpanded: isExpanded, style: style, icon: isLocal ? .desktop : .globe
        )
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.gatewayID == rhs.gatewayID && lhs.name == rhs.name && lhs.isLocal == rhs.isLocal && lhs.bots === rhs.bots
            && lhs.runtime === rhs.runtime
    }

    @MainActor var connectionChanges: AnyPublisher<Bool, Never> {
        runtime?.$isHermesConnected.removeDuplicates().receive(on: RunLoop.main).eraseToAnyPublisher()
            ?? Just(true).eraseToAnyPublisher()
    }

    @MainActor var profileClient: HermesRPCClientProtocol? {
        guard runtime?.isHermesConnected != false, runtime?.hasShutDown != true, bots.inventory.availability == .ready
        else { return nil }
        return bots.integrationClient
    }

    static func peers(_ sources: [Self], excluding selection: String?) -> [Self] {
        sources.filter { $0.gatewayID != selection }
    }
}

enum GatewayRoomStatus {
    case loading, ready, unavailable, offline

    /// `gateway` names the source when no section header above does.
    @MainActor @ViewBuilder func notice(empty: Bool, searching: Bool, gateway: String? = nil) -> some View {
        let message: String? =
            switch self {
            case .offline, .unavailable: empty ? "Group chats unavailable" : "Showing saved group chats"
            case .loading: empty ? "Loading group chats…" : nil
            case .ready: empty ? (searching ? "No matching groups" : "No group chats") : nil
            }
        if let message {
            ChatSidebarNotice(text: gateway.map { "\($0): \(message)" } ?? message, loading: self == .loading)
                .foregroundStyle(Color.dockSecondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .dockPadding(.leading, DockSidebarListMetrics.gatewayContentInset)
        }
    }
}

/// Refresh each gateway independently, including when the agent list is not mounted.
struct GatewayRoomRefresh: ViewModifier {
    let source: GatewayBotListSource?
    let store: GroupChatStore
    @Binding var status: GatewayRoomStatus
    @Environment(\.dockHostVisible) private var hostVisible

    func body(content: Content) -> some View {
        content
            .onReceive(source?.connectionChanges ?? Just(true).eraseToAnyPublisher()) { online in
                if !online && status != .offline {
                    status = .offline
                    store.invalidateConnection()
                } else if online && status == .offline {
                    status = .loading
                }
            }
            .task(id: hostVisible && status != .offline ? ObjectIdentifier(store) : nil) {
                guard hostVisible, status != .offline, source?.runtime?.isHermesConnected != false else { return }
                status = .loading
                while !Task.isCancelled {
                    let refreshed = await store.refreshRooms()
                    guard !Task.isCancelled, status != .offline else { return }
                    status = refreshed ? .ready : .unavailable
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                }
            }
    }
}

struct PeerChatRooms: View {
    let source: GatewayBotListSource
    let store: GroupChatStore
    let query: String
    let style: DockThemePalette
    let expansion: Binding<Bool>?
    let open: (String) -> Void
    @State private var revision = 0
    @State private var status = GatewayRoomStatus.loading

    var body: some View {
        let _ = revision
        let rooms = store.rooms.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        VStack(spacing: DockSidebarListMetrics.rowSpacing) {
            source.header(count: status == .ready ? rooms.count : nil, isExpanded: expansion, style: style)
            if expansion?.wrappedValue != false {
                status.notice(empty: rooms.isEmpty, searching: !query.isEmpty)
                ForEach(rooms) { room in
                    GroupChatSidebarRow(
                        room: room, store: store, botMode: source.bots, style: style,
                        isSelected: false, date: store.lastMessages[room.id]?.date ?? room.updatedAt,
                        onOpen: { open(room.id) }, isConnected: status != .offline)
                }
            }
        }
        .onReceive(store.sidebarInventoryChanges) { _ in revision &+= 1 }
        .modifier(GatewayRoomRefresh(source: source, store: store, status: $status))
    }
}

struct GatewayBotSection: View {
    let source: GatewayBotListSource
    @ObservedObject var bots: BotModeModel
    @ObservedObject var folders: BotFolderStore
    let query: String
    let style: DockThemePalette
    let onOpen: (BotSummary) -> Void
    @ObservedObject var order: DockProfilePickerOrder
    let newSession: (String) -> Void
    let onEditProfile: (BotChatProfileTarget) -> Void
    let onDeleteBot: (BotChatProfileTarget) -> Void
    @Environment(\.dockHostVisible) private var hostVisible
    @State private var isConnected = true
    @State private var renameRequest: String?
    @FocusState private var focusedBotID: String?
    @Binding var isExpanded: Bool

    var body: some View {
        let visible = bots.visibleBots
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = { (name: String) in needle.isEmpty || name.localizedCaseInsensitiveContains(needle) }
        let items = order.ordered(visible).filter { matches($0.name) }.map(BotChatsItem.bot)
        let sections = BotChatsOrdering.sections(
            items, folders: folders.folders, botSections: folders.botSections, isSearching: !needle.isEmpty)
        VStack(spacing: DockSidebarListMetrics.rowSpacing) {
            source.header(count: items.count, isExpanded: needle.isEmpty ? $isExpanded : nil, style: style)
                .dockContextMenu {
                    if needle.isEmpty {
                        Button("New Folder", icon: .folderSimplePlus) {
                            isExpanded = true
                            renameRequest = withAnimation(BotFolderMotion.spring) { folders.create() }
                        }
                    }
                }
            if isExpanded || !needle.isEmpty {
                Group {
                    if items.isEmpty, sections.folders.isEmpty || bots.inventory.availability != .ready {
                        Text(emptyLabel(isSearching: !needle.isEmpty))
                            .dockFont(.body).foregroundStyle(style.metadataText)
                            .frame(maxWidth: .infinity, alignment: .leading).dockPadding(.horizontal, 12)
                    }
                    if !items.isEmpty || !sections.folders.isEmpty {
                        BotFolderRoster(
                            folders: folders, gatewayID: source.gatewayID, visibleBots: visible, style: style,
                            sections: sections, renameRequest: $renameRequest, row: botRow)
                    }
                }
                .dockPadding(.leading, DockSidebarListMetrics.gatewayContentInset)
            }
        }
        .task(id: hostVisible) {
            guard hostVisible else { return }
            while !Task.isCancelled {
                let interval = GatewaySyncPolicy.current(local: source.isLocal).inventoryInterval
                await bots.refreshNow(probeCapability: true, minimumInterval: interval)
                do { try await Task.sleep(for: .seconds(interval), tolerance: .seconds(1)) } catch { return }
            }
        }
        .onChange(of: bots.bots, initial: true) { _, roster in folders.sync(roster, model: bots) }
        .onReceive(source.connectionChanges) { isConnected = $0 }
        .task(id: hostVisible && isConnected ? source.profileClient.map(ObjectIdentifier.init) : nil) {
            guard hostVisible, isConnected, source.profileClient != nil else { return }
            await bots.loadBotDeletionCapability()
        }
    }

    private func emptyLabel(isSearching: Bool) -> String {
        if bots.isRefreshing { return "Loading Agents…" }
        if bots.inventory.availability != .ready { return bots.inventory.diagnostic }
        return isSearching ? "No matching chats" : "No agents or group chats to show"
    }

    @ViewBuilder private func botRow(_ item: BotChatsItem) -> some View {
        if case .bot(let bot) = item {
            let menu = BotChatRowMenu(
                source: source, bot: bot, style: style, onEdit: onEditProfile, onDelete: onDeleteBot,
                chatActions: {
                    BotFolderMoveMenu(itemID: item.id, folders: folders) { renameRequest = $0 }
                    Divider()
                })
            HStack(spacing: 0) {
                BotChatSidebarRowLabel(
                    bot: bot, avatar: bots.avatarImages[bot.id], style: style, showsUnread: true, source: source
                )
                .dockTapAction { onOpen(bot) }
                .sessionPaneDraggable(SessionPaneDrag(bot: bot, gatewayID: source.gatewayID))
                .focusable()
                .focusEffectDisabled()
                .focused($focusedBotID, equals: bot.id)
                .onKeyPress(.return) {
                    onOpen(bot)
                    return .handled
                }
                .onKeyPress(.space) {
                    onOpen(bot)
                    return .handled
                }
                .accessibilityAction { onOpen(bot) }
                .accessibilityElement(children: .combine)
                .accessibilityHint("Open the main chat on \(source.name)")
                Button {
                    newSession(bot.id)
                } label: {
                    DockIconButtonLabel(icon: .plus, hasBackground: false, size: 24, style: style)
                }.buttonStyle(.plain).help("New session with \(bot.name)").accessibilityLabel(
                    "New session with \(bot.name)")
                menu
            }
            .modifier(BotSidebarHighlight(fill: style.selectedFill, selected: false, focused: focusedBotID == bot.id))
            .dockContextMenu { menu.actions }
            .environment(\.botActivityPresentation, bots.activityPresentation)
        }
    }
}
