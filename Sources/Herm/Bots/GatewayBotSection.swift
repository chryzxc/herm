import Combine
import SwiftUI

struct GatewayBotListSource: Identifiable, Equatable {
    let gatewayID: String?
    let name: String
    let isLocal: Bool
    let bots: BotModeModel
    var runtime: DockModel?

    var id: String { gatewayID ?? "" }

    @MainActor func header(count: Int, isExpanded: Binding<Bool>?, style: DockThemePalette) -> some View {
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

/// The rest of the enabled rosters stay visible while the main part of Bots
/// edits the selected gateway's folders and group chats.
struct GatewayBotSection: View {
    let source: GatewayBotListSource
    @ObservedObject var bots: BotModeModel
    @ObservedObject var folders: BotFolderStore
    let query: String
    let style: DockThemePalette
    let onOpen: (BotSummary) -> Void
    var onOpenRoom: (String) -> Void = { _ in }
    let onEditProfile: (BotChatProfileTarget) -> Void
    let onDeleteBot: (BotChatProfileTarget) -> Void
    @Environment(\.dockHostVisible) private var hostVisible
    @State private var isConnected = true
    @State private var roomRevision = 0
    @State private var renameRequest: String?
    @State private var hoveredBotID: String?
    @FocusState private var focusedBotID: String?
    @Binding var isExpanded: Bool

    private var groups: GroupChatStore { bots.groupChats }

    var body: some View {
        let _ = roomRevision
        let visible = bots.visibleBots
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = { (name: String) in needle.isEmpty || name.localizedCaseInsensitiveContains(needle) }
        // Rooms ride along so group chats, and folders that hold only rooms, show on every gateway.
        let items = BotChatsOrdering.items(
            visible.filter { matches($0.name) },
            rooms: groups.rooms.filter { matches($0.name) }.map {
                ($0, groups.lastMessages[$0.id]?.date ?? $0.updatedAt)
            })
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
                await bots.refreshNow(probeCapability: true, minimumInterval: 10)
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
            }
        }
        .task(id: hostVisible && isConnected) {
            guard hostVisible, isConnected else { return }
            while !Task.isCancelled {
                await groups.refreshRooms()
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
            }
        }
        .onReceive(groups.sidebarInventoryChanges) { _ in roomRevision &+= 1 }
        .onChange(of: bots.bots, initial: true) { _, roster in folders.sync(roster, model: bots) }
        .onReceive(source.connectionChanges) {
            isConnected = $0
            if !$0 { groups.invalidateConnection() }
        }
        .task(id: hostVisible && isConnected ? source.profileClient.map(ObjectIdentifier.init) : nil) {
            guard hostVisible, isConnected, source.profileClient != nil else { return }
            await bots.loadBotDeletionCapability()
        }
    }

    private func emptyLabel(isSearching: Bool) -> String {
        if bots.isRefreshing { return "Loading Bots…" }
        if bots.inventory.availability != .ready { return bots.inventory.diagnostic }
        return isSearching ? "No matching chats" : "No bots or group chats to show"
    }

    @ViewBuilder private func botRow(_ item: BotChatsItem) -> some View {
        if case .room(let room, let date) = item {
            GroupChatSidebarRow(
                room: room, store: groups, botMode: bots, style: style, isSelected: false, date: date,
                onOpen: { onOpenRoom(room.id) }, isConnected: isConnected
            )
            .botRoomFolderDraggable(room, gatewayID: source.gatewayID)
        } else if case .bot(let bot) = item {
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
                menu
            }
            .background(
                RoundedRectangle(cornerRadius: DockControlMetrics.cornerRadius, style: .continuous)
                    .fill(hoveredBotID == bot.id || focusedBotID == bot.id ? style.selectedFill.opacity(0.4) : .clear)
            )
            .onHover { hoveredBotID = $0 ? bot.id : (hoveredBotID == bot.id ? nil : hoveredBotID) }
            .dockContextMenu { menu.actions }
            .environment(\.botActivityPresentation, bots.activityPresentation)
        }
    }
}
