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
    let onEditProfile: (BotChatProfileTarget) -> Void
    let onDeleteBot: (BotChatProfileTarget) -> Void
    @Environment(\.dockHostVisible) private var hostVisible
    @State private var isConnected = true
    @Binding var isExpanded: Bool

    var body: some View {
        let visible = bots.visibleBots
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = BotChatsOrdering.items(
            visible.filter { needle.isEmpty || $0.name.localizedCaseInsensitiveContains(needle) }, rooms: [])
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
                        } label: {
                            DockIconLabel(folder.folder.name, icon: .folderSimple)
                                .dockFont(.navigation).foregroundStyle(style.secondaryText)
                        }
                        .disclosureGroupStyle(DockDisclosureGroupStyle())
                    }
                    ForEach(sections.loose) { item in botRow(item) }
                }
            }
        }
        .task(id: hostVisible) {
            guard hostVisible else { return }
            await bots.refreshNow(probeCapability: true, minimumInterval: 10)
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                await bots.refreshNow(probeCapability: true, minimumInterval: 10)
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
        if bots.isRefreshing { return "Loading Bots…" }
        if bots.inventory.availability != .ready { return bots.inventory.diagnostic }
        return isSearching ? "No matching bots" : "No Bots"
    }

    @ViewBuilder private func botRow(_ item: BotChatsItem) -> some View {
        if case .bot(let bot) = item {
            let menu = BotChatRowMenu(
                source: source, bot: bot, style: style, onEdit: onEditProfile, onDelete: onDeleteBot,
                chatActions: { EmptyView() })
            HStack(spacing: 0) {
                Button {
                    onOpen(bot)
                } label: {
                    BotChatSidebarRowLabel(bot: bot, avatar: bots.avatarImages[bot.id], style: style)
                }
                .buttonStyle(.dockHover)
                .accessibilityLabel("\(bot.name), \(source.name)")
                menu
            }
            .dockContextMenu { menu.actions }
            .environment(\.botActivityPresentation, bots.activityPresentation)
        }
    }
}
