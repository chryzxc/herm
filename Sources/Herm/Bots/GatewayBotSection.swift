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
            if isExpanded || !needle.isEmpty {
                if items.isEmpty {
                    Text(emptyLabel(isSearching: !needle.isEmpty))
                        .dockFont(.body).foregroundStyle(style.metadataText)
                        .frame(maxWidth: .infinity, alignment: .leading).dockPadding(.horizontal, 12)
                } else {
                    // Inset under the header so the gateway's folders and rows read as its contents.
                    VStack(spacing: DockSidebarListMetrics.rowSpacing) {
                        ForEach(sections.folders) { folder in
                            DisclosureGroup(
                                isExpanded: Binding(
                                    get: { !folder.folder.isCollapsed },
                                    set: { expanded in
                                        if expanded == folder.folder.isCollapsed {
                                            folders.toggleCollapsed(folder.folder.id)
                                        }
                                    })
                            ) {
                                ForEach(folder.items) { item in botRow(item) }
                                if folder.items.isEmpty {
                                    Text("No chats in this folder")
                                        .dockFont(.body).foregroundStyle(style.metadataText)
                                        .frame(maxWidth: .infinity, alignment: .leading).dockPadding(.horizontal, 12)
                                }
                            } label: {
                                DockIconLabel(folder.folder.name, icon: .folderSimple)
                                    .dockFont(.navigation).foregroundStyle(style.secondaryText)
                            }
                            .disclosureGroupStyle(DockDisclosureGroupStyle())
                        }
                        ForEach(sections.loose) { item in botRow(item) }
                    }
                    .dockPadding(.leading, DockSidebarListMetrics.gatewayContentInset)
                }
            }
        }
        .task(id: hostVisible) {
            guard hostVisible else { return }
            await bots.refreshNow(probeCapability: true, minimumInterval: 10)
            await groups.refreshRooms()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                await bots.refreshNow(probeCapability: true, minimumInterval: 10)
                await groups.refreshRooms()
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
        return isSearching ? "No matching bots" : "No Bots"
    }

    @ViewBuilder private func botRow(_ item: BotChatsItem) -> some View {
        if case .room(let room, let date) = item {
            GroupChatSidebarRow(
                room: room, store: groups, botMode: bots, style: style, isSelected: false, date: date,
                onOpen: { onOpenRoom(room.id) }, isConnected: isConnected, onOpenRoom: onOpenRoom)
        } else if case .bot(let bot) = item {
            let menu = BotChatRowMenu(
                source: source, bot: bot, style: style, onEdit: onEditProfile, onDelete: onDeleteBot,
                chatActions: { EmptyView() })
            HStack(spacing: 0) {
                Button {
                    onOpen(bot)
                } label: {
                    BotChatSidebarRowLabel(
                        bot: bot, avatar: bots.avatarImages[bot.id], style: style, showsUnread: true, source: source)
                }
                .buttonStyle(.dockHover)
                .accessibilityHint("Open the main chat on \(source.name)")
                menu
            }
            .dockContextMenu { menu.actions }
            .environment(\.botActivityPresentation, bots.activityPresentation)
        }
    }
}
