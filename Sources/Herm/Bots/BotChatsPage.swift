import Combine
import SwiftUI

/// One row on the Bots page: a bot's main chat or a group room.
enum BotChatsItem: Identifiable {
    case bot(BotSummary)
    case room(GroupRoom, Date)

    var id: String {
        switch self {
        case .bot(let bot): "bot:\(bot.id)"
        case .room(let room, _): "room:\(room.id)"
        }
    }

    var date: Date? {
        switch self {
        case .bot(let bot): bot.chat?.lastActive
        case .room(_, let date): date
        }
    }
}

/// Pure choices behind the Bots page, kept out of the view for tests.
enum BotChatsOrdering {
    static let lastBotKey = "herm.bots.lastMainChatBot"
    /// Set while a group room is the open chat; opening a bot clears it.
    static let lastRoomKey = "herm.bots.lastGroupRoom"

    /// Bots and rooms in one inbox, newest activity first. Undated rows keep
    /// their given order after the dated ones.
    static func items(_ bots: [BotSummary], rooms: [(GroupRoom, Date)]) -> [BotChatsItem] {
        (bots.map(BotChatsItem.bot) + rooms.map(BotChatsItem.room))
            .enumerated()
            .sorted { lhs, rhs in
                let lhsDate = lhs.element.date ?? .distantPast
                let rhsDate = rhs.element.date ?? .distantPast
                if lhsDate != rhsDate { return lhsDate > rhsDate }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    /// The bot whose main chat the page opens on: the open one, else the one
    /// last opened here, else the default bot. nil keeps the open chat.
    static func initialBot(_ bots: [BotSummary], activeID: String?, lastID: String?) -> BotSummary? {
        guard !bots.contains(where: { $0.id == activeID }) else { return nil }
        return bots.first { $0.id == lastID } ?? bots.first(where: \.isDefault) ?? bots.first
    }
}

/// The Bots page's left panel: every bot's main chat and every group room in
/// one list, grouped into folders (Hermes Agent Desktop's bot sections). The chat, toolbar and workspace beside
/// it are the Sessions layout's.
struct BotChatsPage: View, Equatable {
    @Environment(\.dockHostVisible) private var hostVisible
    @ObservedObject var bots: BotModeModel
    let groups: GroupChatStore
    let activeBotID: String?
    let style: DockThemePalette
    let usesWindowChrome: Bool
    @Binding var openRoomID: String
    @Binding var isCreatingBot: Bool
    @Binding var isCollapsed: Bool
    let onOpen: (BotSummary) -> Void
    @ObservedObject var sessionPanes: SessionPaneStore
    @ObservedObject var folders: BotFolderStore
    var gatewayPicker: GatewayPagePicker?
    var activeGateway: GatewayBotListSource?
    private var gatewayID: String? { activeGateway?.gatewayID }
    var peerGateways: [GatewayBotListSource] = []
    var groupPeerGateways: [GatewayBotListSource] = []
    var showsActiveGateway = true
    var onOpenPeer: (GatewayBotListSource, BotSummary) -> Void = { _, _ in }
    var onOpenPeerRoom: (GatewayBotListSource, String) -> Void = { _, _ in }
    @State private var query = ""
    @State private var collapsedGatewayIDs: Set<String> = []
    @State private var isShowingNewGroupChat = false
    @State private var editingProfile: BotChatProfileTarget?
    @State private var pendingBotDeletion: BotChatProfileTarget?
    @State private var botDeletionError: String?
    @State private var faceReplacement:
        (source: GatewayBotListSource, client: HermesRPCClientProtocol, includeAccessories: Bool)?
    @State private var includesFaceAccessories = true
    @State private var isGeneratingFaces = false
    @State private var faceGenerationResult: String?
    @State private var isGatewayConnected = true
    @State private var hoveredBotID: String?
    @State private var hoveredFolderID: String?
    /// The folder header (by id) or "loose" area a drag is over.
    @State private var dropTarget: String?
    /// The folder a dragged folder is hovering; it opens a gap so the dragged one lands there.
    @State private var folderGapID: String?
    /// A dragged folder is over the area below the folders, so it would land last.
    @State private var endGap = false
    /// The row that just landed in a folder, flashed once so the eye follows it.
    @State private var landedItemID: String?
    /// Per-folder drop count: each drop replays the folder's squash-and-bounce.
    @State private var folderDrops: [String: Int] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var renamingFolderID: String?
    @State private var folderName = ""
    @FocusState private var isRenameFocused: Bool
    @State private var renameClickMonitor: Any?
    @State private var roomInventoryRevision = 0

    /// The host re-renders on every DockModel publication; skip those. The
    /// observed bot, group and folder stores still drive this page's own updates.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        MainActor.assumeIsolated {
            lhs.bots === rhs.bots && lhs.gatewayPicker?.options == rhs.gatewayPicker?.options
                && lhs.activeGateway == rhs.activeGateway && lhs.peerGateways == rhs.peerGateways
                && lhs.groupPeerGateways == rhs.groupPeerGateways
                && lhs.showsActiveGateway == rhs.showsActiveGateway
                && lhs.activeBotID == rhs.activeBotID && lhs.style.theme == rhs.style.theme
                && lhs.usesWindowChrome == rhs.usesWindowChrome && lhs.openRoomID == rhs.openRoomID
                && lhs.isCollapsed == rhs.isCollapsed && lhs.isCreatingBot == rhs.isCreatingBot
        }
    }

    private var visibleBots: [BotSummary] { bots.bots.filter { !$0.isHidden } }

    /// Only a room Hermes still lists; a stale id falls back to the bot chat.
    private var openRoom: GroupRoom? { groups.rooms.first { $0.id == openRoomID } }

    private func activity(_ room: GroupRoom) -> Date { groups.lastMessages[room.id]?.date ?? room.updatedAt }

    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Search only narrows the list; the open chat stays put.
    private var listedItems: [BotChatsItem] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        let matches = { (name: String) in needle.isEmpty || name.localizedCaseInsensitiveContains(needle) }
        return BotChatsOrdering.items(
            visibleBots.filter { matches($0.name) },
            rooms: groups.rooms.filter { matches($0.name) }.map { ($0, activity($0)) })
    }

    var body: some View {
        let _ = roomInventoryRevision
        VStack(spacing: 0) {
            // Same strip as the Sessions list: the sidebar toggle beside the traffic lights.
            HStack(spacing: 0) {
                DockTitleLeadingControls(showsBadge: usesWindowChrome) {
                    DockSidebarToggle(isCollapsed: $isCollapsed)
                }
                Spacer(minLength: 0)
                    .frame(maxHeight: .infinity)
                    .background { if usesWindowChrome { TitlebarDoubleClickArea() } }
            }
            .dockPadding(.leading, usesWindowChrome ? DockWindowChrome.sidebarToggleLeading : 6)
            .dockPadding(.trailing, 8)
            .frame(height: usesWindowChrome ? DockWindowChrome.titleRowHeight : 44)
            if let gatewayPicker {
                GatewaySidebarScopeBar(picker: gatewayPicker, style: style)
                    .dockPadding(.top, 8)
            }
            HStack(spacing: 6) {
                searchField
                addMenu
                sidebarMenu
            }
            .dockPadding(.horizontal, 12)
            .dockPadding(.top, 14)
            .dockPadding(.bottom, 8)
            botList
        }
        .dockShellPane()
        .environment(\.botActivityPresentation, bots.activityPresentation)
        .onReceive(groups.sidebarInventoryChanges) { _ in roomInventoryRevision &+= 1 }
        .dockSheet(isPresented: $isShowingNewGroupChat) {
            NewGroupChatSheet(
                store: groups, botMode: bots, bots: visibleBots, ownerName: activeGateway?.name,
                peerGateways: groupPeerGateways, onCreated: openRoom
            )
            .id(ObjectIdentifier(groups))
        }
        .dockSheet(item: $editingProfile) { target in
            BotProfileEditorSheet(model: target.source.bots, bot: target.bot) {
                Task {
                    await target.source.bots.refreshNow(force: true)
                    await target.source.bots.loadAvatars()
                    await target.source.bots.loadRuntimeConfigs(force: true)
                }
            }
        }
        .onChange(of: visibleProfileClients) {
            if let editingProfile, !owns(editingProfile) { self.editingProfile = nil }
        }
        .confirmationDialog(
            "Delete Bot?",
            isPresented: Binding(get: { pendingBotDeletion != nil }, set: { if !$0 { pendingBotDeletion = nil } }),
            presenting: pendingBotDeletion
        ) { target in
            Button("Delete \(target.bot.name)", role: .destructive) {
                pendingBotDeletion = nil
                Task { await deleteBot(target) }
            }
            Button("Cancel", role: .cancel) { pendingBotDeletion = nil }
        } message: { target in
            Text(
                "Permanently delete \(target.bot.name) (@\(target.bot.id)) on \(target.source.name)"
                    + " and all its settings, credentials, memories, sessions, skills, and routines?"
                    + " This also stops its running gateway and affects any active sessions for this Bot."
                    + " This cannot be undone."
            )
        }
        .alert(
            "Bot Deletion Needs Attention",
            isPresented: Binding(get: { botDeletionError != nil }, set: { if !$0 { botDeletionError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(botDeletionError ?? "")
        }
        .onReceive(activeGateway?.connectionChanges ?? Just(true).eraseToAnyPublisher()) {
            isGatewayConnected = $0
            if !$0 { groups.invalidateConnection() }
        }
        .task(id: hostVisible && isGatewayConnected ? activeGateway?.profileClient.map(ObjectIdentifier.init) : nil) {
            guard hostVisible, isGatewayConnected, activeGateway?.profileClient != nil else { return }
            await bots.loadBotDeletionCapability()
        }
        .task(id: hostVisible ? ObjectIdentifier(groups) : nil) {
            // ponytail: 15s room-list poll for unread dots and previews; Hermes has no room push events.
            guard hostVisible else { return }
            while !Task.isCancelled {
                await groups.refreshRooms()
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .task(id: visibleBots.map(\.id)) {
            // Waits for the roster: an empty list opens nothing.
            if showsActiveGateway, !isCreatingBot, openRoomID.isEmpty,
                let bot = BotChatsOrdering.initialBot(
                    visibleBots, activeID: activeBotID,
                    lastID: bots.defaults.string(forKey: BotChatsOrdering.lastBotKey))
            {
                open(bot)
            }
        }
        .task(id: hostVisible ? ObjectIdentifier(bots) : nil) {
            // ponytail: 10s roster poll while the page is on screen, as on the Sessions rail; Hermes has
            // no roster push event. Share recent inventory with the other Bot surfaces.
            guard hostVisible else { return }
            await bots.refreshNow(probeCapability: true, minimumInterval: 10)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { return }
                await bots.refreshNow(minimumInterval: 10)
            }
        }
        // Coming back from another client (e.g. Hermes Agent Desktop) shows its changes at once.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard hostVisible else { return }
            Task { await bots.refreshNow() }
        }
        // Bot folder membership is read from the roster's profile metadata.
        .onChange(of: bots.bots, initial: true) { _, roster in folders.sync(roster, model: bots) }
    }

    private var displayedGateways: [GatewayBotListSource] {
        [activeGateway].compactMap { $0 } + peerGateways
    }

    private var visibleProfileClients: [ObjectIdentifier?] {
        displayedGateways.map { $0.profileClient.map(ObjectIdentifier.init) }
    }

    private func owns(_ target: BotChatProfileTarget) -> Bool {
        displayedGateways.contains(where: target.isOwned(by:))
    }

    private func editProfile(_ target: BotChatProfileTarget) {
        guard owns(target), target.source.bots.botsByID[target.bot.id] != nil else { return }
        editingProfile = target
    }

    private func deleteBot(_ target: BotChatProfileTarget) async {
        let owner = target.source.bots
        guard owns(target), let bot = owner.botsByID[target.bot.id], owner.canDeleteBot(bot) else {
            botDeletionError = "Deletion is no longer available for this Bot on \(target.source.name)."
            return
        }
        if !(await owner.deleteBot(bot)) {
            botDeletionError = owner.botDeletionError ?? "The Bot could not be deleted."
        } else if owner.inventory.availability == .stale {
            botDeletionError = owner.inventory.diagnostic
        }
    }

    /// New Bot opens in the chat area; a group chat keeps its modal.
    private var addMenu: some View {
        DockMenu {
            if bots.canCreateBots {
                Button("New Bot", icon: .robot) {
                    closeRoom()
                    isCreatingBot = true
                }
            }
            if groups.isAvailable {
                Button("New Group Chat", icon: .usersThree) { isShowingNewGroupChat = true }
            }
            Button("New Folder", icon: .folderSimplePlus) { newFolder() }
        } label: {
            DockIconButtonLabel(icon: .plus, size: 28, style: style)
        }
        .fixedSize()
        .help("New bot, group chat or folder")
        .accessibilityLabel("New bot, group chat or folder")
    }

    private var sidebarMenu: some View {
        DockMenu {
            DockMenu("Generate Herm Faces", icon: .smiley) {
                if let source = activeGateway, let client = source.profileClient {
                    DockMenuSection(source.name) {
                        Toggle("Include Accessories", isOn: $includesFaceAccessories)
                            .dockMenuKeepOpen()
                        Divider()
                        Button("Fill Missing", icon: .userCirclePlus) {
                            generateFaces(
                                on: source, client: client, all: false, includeAccessories: includesFaceAccessories)
                        }
                        .disabled(!bots.bots.contains { !$0.hasAvatar && !$0.hasCustomAvatar })
                        Button("Regenerate All…", icon: .arrowsClockwise) {
                            faceReplacement = (source, client, includesFaceAccessories)
                        }
                    }
                }
            }
            .disabled(activeGateway?.profileClient == nil || bots.bots.isEmpty)
        } label: {
            DockIconButtonLabel(icon: .dotsThreeVertical, isBusy: isGeneratingFaces, size: 28, style: style)
        }
        .fixedSize()
        .disabled(isGeneratingFaces)
        .help("More Bots actions")
        .accessibilityLabel("More Bots actions")
        .confirmationDialog(
            "Regenerate all Herm faces?",
            isPresented: Binding(get: { faceReplacement != nil }, set: { if !$0 { faceReplacement = nil } }),
            presenting: faceReplacement
        ) { target in
            Button("Regenerate All", role: .destructive) {
                generateFaces(
                    on: target.source, client: target.client, all: true, includeAccessories: target.includeAccessories)
            }
            Button("Cancel", role: .cancel) { faceReplacement = nil }
        } message: { target in
            let message = "Replace all bot avatars on \(target.source.name) with Herm faces, including uploaded images?"
            Text(
                message
                    + (target.includeAccessories
                        ? " Bots without a saved choice will get an accessory."
                        : " Accessories will be removed from their live faces too.")
            )
        }
        .alert(
            "Generate Herm Faces",
            isPresented: Binding(
                get: { faceGenerationResult != nil }, set: { if !$0 { faceGenerationResult = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(faceGenerationResult ?? "")
        }
    }

    private func generateFaces(
        on source: GatewayBotListSource, client: HermesRPCClientProtocol, all: Bool, includeAccessories: Bool
    ) {
        guard !isGeneratingFaces else { return }
        guard activeGateway == source, source.profileClient === client else {
            faceGenerationResult = "Herm face generation is no longer available on \(source.name)."
            return
        }
        isGeneratingFaces = true
        Task {
            let result = HermesDiagnosticsService.safeSummary(
                await source.bots.populateAvatars(all: all, includeAccessories: includeAccessories))
            faceGenerationResult = "\(source.name) · \(result)"
            isGeneratingFaces = false
        }
    }

    @ViewBuilder
    private var botList: some View {
        if visibleBots.isEmpty && groups.rooms.isEmpty && peerGateways.isEmpty {
            if bots.isRefreshing {
                DockLoadingState(title: "Loading Bots…")
            } else {
                VStack(spacing: 4) {
                    Text("No Bots")
                        .dockFont(.body, weight: .semibold)
                        .foregroundStyle(style.primaryText)
                    Text(bots.canCreateBots ? "Create one with the + button." : bots.inventory.diagnostic)
                        .dockFont(.body)
                        .foregroundStyle(style.metadataText)
                }
                .dockPadding(.horizontal, DockSpacing.group)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            itemList(listedItems, selectedRoomID: openRoom?.id)
        }
    }

    @ViewBuilder
    private func itemList(_ items: [BotChatsItem], selectedRoomID: String?) -> some View {
        if items.isEmpty && peerGateways.isEmpty {
            Text("No matching chats")
                .dockFont(.body)
                .foregroundStyle(style.metadataText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let sections = BotChatsOrdering.sections(
                items, folders: folders.folders, botSections: folders.botSections, isSearching: isSearching)
            // Rows sliding under a still pointer otherwise flip every row's hover (and the
            // page-level hoveredBotID, which rebuilds the whole list) on each scroll frame.
            HoverPausingScrollView {
                // Sections sit apart so a folder's last row never reads as part of the next group.
                LazyVStack(spacing: 12) {
                    let headerGateway = peerGateways.isEmpty ? nil : activeGateway
                    VStack(spacing: DockSidebarListMetrics.rowSpacing) {
                        if let headerGateway {
                            headerGateway.header(
                                count: items.count,
                                isExpanded: isSearching ? nil : gatewayExpansion(headerGateway.id), style: style)
                        }
                        if isSearching || (headerGateway.map { !collapsedGatewayIDs.contains($0.id) } ?? true) {
                            Group {
                                if headerGateway != nil, items.isEmpty {
                                    Text(bots.isRefreshing ? "Loading Bots…" : "No bots or group chats to show")
                                        .dockFont(.body).foregroundStyle(style.metadataText)
                                        .frame(maxWidth: .infinity, alignment: .leading).dockPadding(.horizontal, 12)
                                }
                                activeRoster(sections, selectedRoomID: selectedRoomID)
                            }
                            // Under a gateway header, its folders and rows sit inset as that gateway's contents.
                            .dockPadding(
                                .leading, headerGateway == nil ? 0 : DockSidebarListMetrics.gatewayContentInset)
                        }
                    }
                    ForEach(peerGateways) { gateway in
                        GatewayBotSection(
                            source: gateway, bots: gateway.bots, folders: gateway.bots.folders,
                            query: query, style: style, onOpen: { onOpenPeer(gateway, $0) },
                            onOpenRoom: { onOpenPeerRoom(gateway, $0) },
                            onEditProfile: editProfile, onDeleteBot: { pendingBotDeletion = $0 },
                            isExpanded: gatewayExpansion(gateway.id))
                    }
                }
                .animation(BotFolderMotion.spring, value: folders.folders)
                .dockPadding(.horizontal, DockSidebarListMetrics.listInset)
                .dockPadding(.vertical, 8)
            }
            .task(id: dropTarget) { await springLoadTargetFolder() }
            .onChange(of: renamingFolderID) { _, id in
                // A click on a non-focusable area never blurs the field, so end the edit ourselves.
                if let monitor = renameClickMonitor { NSEvent.removeMonitor(monitor) }
                renameClickMonitor = nil
                guard id != nil else { return }
                renameClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
                    let hit = event.window?.contentView?.hitTest(event.locationInWindow)
                    if !(hit is NSTextView || hit is NSTextField) { Task { @MainActor in commitRename() } }
                    return event
                }
            }
        }
    }

    private func gatewayExpansion(_ id: String) -> Binding<Bool> {
        Binding(
            get: { !collapsedGatewayIDs.contains(id) },
            set: { if $0 { collapsedGatewayIDs.remove(id) } else { collapsedGatewayIDs.insert(id) } })
    }

    private func activeRoster(
        _ sections: (folders: [BotFolderSection], loose: [BotChatsItem]), selectedRoomID: String?
    ) -> some View {
        LazyVStack(spacing: 12) {
            ForEach(sections.folders) { section in
                folderSection(section, selectedRoomID: selectedRoomID)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            LazyVStack(spacing: DockSidebarListMetrics.rowSpacing) {
                if endGap {
                    RoundedRectangle(cornerRadius: DockControlMetrics.cornerRadius, style: .continuous)
                        .fill(style.selectedFill)
                        .overlay { Ph.folderSimple.image(size: 14, color: NSColor(Color.dockMetadataText)) }
                        .frame(height: 28)
                        .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .top)))
                }
                // Unfiled rows get their own header once folders exist.
                if !sections.folders.isEmpty, !sections.loose.isEmpty {
                    sectionHeader("Other")
                }
                ForEach(sections.loose) { item in
                    itemCell(item, selectedRoomID: selectedRoomID)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                // Room to drop below the last row: back to the top level, or a folder to the end.
                Color.clear.frame(height: folders.folders.isEmpty ? 0 : 44)
            }
            .background {
                RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous)
                    .fill(dropTarget == "loose" && !endGap ? style.selectedFill.opacity(0.4) : .clear)
            }
            .onDrop(
                of: [
                    SessionPaneDrag.pasteboardType.rawValue, BotRoomFolderDrag.pasteboardType,
                    BotFolderDrag.pasteboardType.rawValue,
                ],
                delegate: SidebarListDropDelegate(
                    isTargeted: dropBinding("loose"),
                    onItem: { item, _ in moveItem(item, to: nil) },
                    additionalItemTypes: [BotRoomFolderDrag.pasteboardType],
                    onFolder: { folders.moveFolder($0.folderID, before: nil) },
                    onFolderHover: { endGap = $0 }))
        }
    }

    private func itemCell(_ item: BotChatsItem, selectedRoomID: String?) -> some View {
        itemRow(item, selectedRoomID: selectedRoomID)
            .background {
                if landedItemID == item.id {
                    RoundedRectangle(cornerRadius: DockControlMetrics.cornerRadius, style: .continuous)
                        .fill(style.selectedFill)
                        .transition(.opacity)
                }
            }
    }

    @ViewBuilder
    private func itemRow(_ item: BotChatsItem, selectedRoomID: String?) -> some View {
        switch item {
        case .bot(let bot):
            // Bots shown in split columns are on screen too, so they highlight.
            row(
                bot,
                isSelected: !isCreatingBot && selectedRoomID == nil && bot.id == activeBotID
                    || bot.chat.map { sessionPanes.shownSessionIDs.contains($0.sessionID) } == true)
        case .room(let room, let date):
            GroupChatSidebarRow(
                room: room, store: groups, botMode: bots, style: style,
                isSelected: room.id == selectedRoomID
                    || sessionPanes.shownSessionIDs.contains(QuickDestination.groupRoomTabID(room.id)),
                date: date,
                onOpen: { openRoom(room.id) }, isConnected: isGatewayConnected, onOpenRoom: openRoom,
                onSplit: gatewayID == nil ? { sessionPanes.open(SessionPaneDrag(room: room)) } : nil,
                onPopOut: gatewayID == nil
                    ? { ConversationWindowStore.shared.open(SessionPaneDrag(room: room).destination) } : nil
            )
            .botRoomFolderDraggable(room, gatewayID: gatewayID)
        }
    }

    /// Flat like a Finder sidebar group: a header row aligned with the bot rows and
    /// indented children. Only a drag over it paints a fill.
    private func folderSection(_ section: BotFolderSection, selectedRoomID: String?) -> some View {
        let folder = section.folder
        let hasGap = folderGapID == folder.id
        let isTarget = dropTarget == folder.id && !hasGap
        return LazyVStack(spacing: DockSidebarListMetrics.rowSpacing) {
            folderHeader(folder, count: section.items.count)
            if !folder.isCollapsed {
                ForEach(section.items) { item in
                    itemCell(item, selectedRoomID: selectedRoomID)
                        // Lands by growing out of the header rather than sliding in.
                        .transition(
                            .asymmetric(
                                insertion: .scale(scale: 0.6, anchor: .topLeading).combined(with: .opacity),
                                removal: .opacity.combined(with: .scale(scale: 0.9, anchor: .topLeading))))
                }
                if section.items.isEmpty, isTarget {
                    Text("Drop to add")
                        .dockFont(.metadata)
                        .foregroundStyle(style.metadataText)
                        .frame(maxWidth: .infinity, minHeight: 28)
                        .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
                }
            }
        }
        .background {
            RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous)
                .fill(isTarget ? style.selectedFill.opacity(0.45) : .clear)
        }
        .scaleEffect(isTarget && !reduceMotion ? 1.02 : 1)
        .animation(BotFolderMotion.hover, value: isTarget)
        // A dragged folder pushes this one down and leaves a slot marked by an accent bar.
        .dockPadding(.top, hasGap ? 34 : 0)
        .overlay(alignment: .top) {
            if hasGap {
                RoundedRectangle(cornerRadius: DockControlMetrics.cornerRadius, style: .continuous)
                    .fill(style.selectedFill)
                    .overlay { Ph.folderSimple.image(size: 14, color: NSColor(Color.dockMetadataText)) }
                    .frame(height: 28)
                    .transition(.opacity.combined(with: .scale(scale: 0.8, anchor: .bottom)))
            }
        }
        .animation(reduceMotion ? nil : BotFolderMotion.spring, value: hasGap)
        // A drop squashes the folder and lets it bounce back, as if it swallowed the row.
        .keyframeAnimator(initialValue: CGFloat(1), trigger: folderDrops[folder.id] ?? 0) { content, scale in
            content.scaleEffect(x: 1 + (1 - scale) * 0.4, y: scale, anchor: .top)
        } keyframes: { _ in
            SpringKeyframe(0.94, duration: 0.1, spring: .snappy)
            SpringKeyframe(1.03, duration: 0.16, spring: .bouncy)
            SpringKeyframe(1, duration: 0.3, spring: .smooth)
        }
        .onDrop(
            of: [
                SessionPaneDrag.pasteboardType.rawValue, BotRoomFolderDrag.pasteboardType,
                BotFolderDrag.pasteboardType.rawValue,
            ],
            delegate: SidebarListDropDelegate(
                isTargeted: dropBinding(folder.id),
                onItem: { item, _ in moveItem(item, to: folder.id) },
                additionalItemTypes: [BotRoomFolderDrag.pasteboardType],
                onFolder: { folders.moveFolder($0.folderID, before: folder.id) },
                onFolderHover: { folderGapID = $0 ? folder.id : (folderGapID == folder.id ? nil : folderGapID) }))
    }

    private func sectionHeader(_ title: String) -> some View {
        HStack {
            Text(title)
                .dockFont(.metadata, weight: .semibold)
                .foregroundStyle(style.secondaryText)
            Spacer(minLength: 0)
        }
        .frame(height: 24)
        .dockPadding(.horizontal, 8)
        .dockPadding(.top, 4)
        .accessibilityAddTraits(.isHeader)
    }

    /// A section header like a sidebar group: the name on the left, a folder mark
    /// on the right (open while expanded) that the more menu replaces on hover.
    private func folderHeader(_ folder: BotFolder, count: Int) -> some View {
        HStack(spacing: 6) {
            Button {
                withAnimation(reduceMotion ? nil : BotFolderMotion.spring) { folders.toggleCollapsed(folder.id) }
            } label: {
                DockIcon(folder.isCollapsed ? .caretRight : .caretDown, size: 10, color: style.metadataText)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .help(folder.isCollapsed ? "Expand folder" : "Collapse folder")
            .accessibilityLabel("\(folder.isCollapsed ? "Expand" : "Collapse") \(folder.name)")
            if renamingFolderID == folder.id {
                TextField("Folder name", text: $folderName)
                    .textFieldStyle(.plain)
                    .dockFont(.metadata, weight: .semibold)
                    .focused($isRenameFocused)
                    .onSubmit(commitRename)
                    .onExitCommand { renamingFolderID = nil }
                    .onChange(of: isRenameFocused) { _, focused in if !focused { commitRename() } }
            } else {
                Text(folder.name)
                    .dockFont(.metadata, weight: .semibold)
                    .foregroundStyle(style.secondaryText)
                    .lineLimit(1)
                if folder.isCollapsed, count > 0 {
                    Text("\(count)")
                        .dockFont(.metadata).monospacedDigit()
                        .foregroundStyle(style.metadataText)
                        .contentTransition(.numericText(value: Double(count)))
                        .animation(BotFolderMotion.spring, value: count)
                }
            }
            Spacer(minLength: 4)
            // The menu stays mounted (just hidden) so its popover survives the pointer leaving the header.
            let showsMenu = hoveredFolderID == folder.id && renamingFolderID != folder.id
            ZStack {
                // Under a drag the folder opens and hops up to take the row.
                let isTarget = dropTarget == folder.id && !reduceMotion
                (isTarget || !folder.isCollapsed ? Ph.folderOpen : Ph.folderSimple)
                    .image(size: 14, color: NSColor(isTarget ? Color.dockPrimaryText : Color.dockMetadataText))
                    .scaleEffect(isTarget ? 1.25 : 1)
                    .rotationEffect(.degrees(isTarget ? -10 : 0))
                    .offset(y: isTarget ? -2 : 0)
                    .animation(BotFolderMotion.hover, value: isTarget)
                    .frame(width: 20, height: 20)
                    .opacity(showsMenu ? 0 : 1)
                DockMenu {
                    folderActions(folder)
                } label: {
                    Ph.dotsThree.image(size: 13, color: NSColor(Color.dockSecondaryText))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .fixedSize()
                .help("More folder actions")
                .accessibilityLabel("More actions for \(folder.name)")
                .opacity(showsMenu ? 1 : 0)
                .allowsHitTesting(showsMenu)
            }
        }
        .frame(height: 24)
        .dockPadding(.horizontal, 8)
        .dockPadding(.top, 4)
        .contentShape(Rectangle())
        .onHover { hoveredFolderID = $0 ? folder.id : (hoveredFolderID == folder.id ? nil : hoveredFolderID) }
        .dockTapAction {
            guard renamingFolderID != folder.id else { return }
            withAnimation(reduceMotion ? nil : BotFolderMotion.spring) { folders.toggleCollapsed(folder.id) }
        }
        .draggable(BotFolderDrag(folderID: folder.id)) {
            SidebarReorderDragPreview(title: folder.name, icon: .folderSimple)
        }
        .modifier(DockDragCursor(isEnabled: renamingFolderID != folder.id, isDragging: false))
        .dockContextMenu { folderActions(folder) }
    }

    @ViewBuilder
    private func folderActions(_ folder: BotFolder) -> some View {
        Button("Rename…", icon: .pencilSimple) { startRename(folder) }
        Button("New Folder", icon: .folderSimplePlus) { newFolder() }
        Divider()
        Button("Delete Folder", icon: .trash, role: .destructive) {
            withAnimation(BotFolderMotion.spring) { folders.delete(folder.id) }
        }
    }

    private func dropBinding(_ key: String) -> Binding<Bool> {
        Binding(
            get: { dropTarget == key },
            set: { dropTarget = $0 ? key : (dropTarget == key ? nil : dropTarget) })
    }

    private func moveItem(_ drag: BotFolderRowDrop, to folderID: String?) {
        guard let id = drag.move(in: folders, to: folderID, gatewayID: gatewayID, bots: visibleBots) else { return }
        if folderID != nil { HermHaptics.perform(.alignment) }
        guard !reduceMotion else { return }
        if let folderID { folderDrops[folderID, default: 0] += 1 }
        landedItemID = id
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            withAnimation(.easeOut(duration: 0.6)) { if landedItemID == id { landedItemID = nil } }
        }
    }

    /// Hovering a drag over a collapsed folder opens it after a beat, like Finder.
    private func springLoadTargetFolder() async {
        guard let key = dropTarget,
            let folder = folders.folders.first(where: { $0.id == key }), folder.isCollapsed
        else { return }
        try? await Task.sleep(for: BotFolderMotion.springLoadDelay)
        guard !Task.isCancelled, dropTarget == key else { return }
        withAnimation(BotFolderMotion.spring) { folders.toggleCollapsed(folder.id) }
    }

    private func newFolder(containing itemID: String? = nil) {
        var id = ""
        withAnimation(BotFolderMotion.spring) { id = folders.create(containing: itemID) }
        startRename(id: id, name: "New Folder")
    }

    private func startRename(_ folder: BotFolder) { startRename(id: folder.id, name: folder.name) }

    private func startRename(id: String, name: String) {
        folderName = name
        renamingFolderID = id
        isRenameFocused = true
    }

    private func commitRename() {
        guard let id = renamingFolderID else { return }
        folders.rename(id, to: folderName)
        renamingFolderID = nil
    }

    private var searchField: some View {
        DockSearchField(placeholder: "Search Bots and groups", text: $query)
    }

    private func open(_ bot: BotSummary) {
        closeRoom()
        isCreatingBot = false
        bots.defaults.set(bot.id, forKey: BotChatsOrdering.lastBotKey)
        onOpen(bot)
    }

    private func openRoom(_ id: String) {
        // A detached room lives in its window; bring that forward instead.
        if ConversationWindowStore.shared.focus(sessionID: QuickDestination.groupRoomTabID(id)) { return }
        isCreatingBot = false
        openRoomID = id
    }

    private func closeRoom() { openRoomID = "" }

    /// A tap gesture, not a Button: a Button's mouse tracking swallows the split-view drag.
    private func row(_ bot: BotSummary, isSelected: Bool) -> some View {
        let menu = BotChatRowMenu(
            source: activeGateway, bot: bot, style: style,
            onEdit: editProfile, onDelete: { pendingBotDeletion = $0 },
            chatActions: { chatActions(for: bot, isSelected: isSelected) })
        return HStack(spacing: 0) {
            BotChatSidebarRowLabel(
                bot: bot, avatar: bots.avatarImages[bot.id], style: style, showsUnread: !isSelected,
                source: activeGateway
            )
            .dockTapAction { open(bot) }
            .sessionPaneDraggable(SessionPaneDrag(bot: bot, gatewayID: gatewayID))
            .focusable()
            .onKeyPress(.return) {
                open(bot)
                return .handled
            }
            .onKeyPress(.space) {
                open(bot)
                return .handled
            }
            .accessibilityAction { open(bot) }
            .accessibilityElement(children: .combine)
            .accessibilityHint("Open the main chat")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            menu
        }
        .background(
            RoundedRectangle(cornerRadius: DockControlMetrics.cornerRadius, style: .continuous)
                .fill(
                    isSelected
                        ? style.selectedFill : hoveredBotID == bot.id ? style.selectedFill.opacity(0.4) : .clear)
        )
        .onHover { hoveredBotID = $0 ? bot.id : (hoveredBotID == bot.id ? nil : hoveredBotID) }
        .dockContextMenu { menu.actions }
    }

    @ViewBuilder private func chatActions(for bot: BotSummary, isSelected: Bool) -> some View {
        let drag = SessionPaneDrag(bot: bot, gatewayID: gatewayID)
        Button("Open in Split View", icon: .columnsPlusRight) {
            if let drag { sessionPanes.open(drag) }
        }
        .disabled(isSelected || drag == nil)
        Button("Pop Out Conversation", icon: .arrowSquareOut) {
            if let drag {
                ConversationWindowStore.shared.open(drag.destination)
            }
        }
        .disabled(drag == nil)
        BotFolderMoveMenu(itemID: BotChatsItem.bot(bot).id, folders: folders) {
            startRename(id: $0, name: "New Folder")
        }
        Divider()
    }
}

/// Keep matching profile IDs on different gateways distinct throughout an edit or deletion.
struct BotChatProfileTarget: Identifiable {
    let source: GatewayBotListSource
    let bot: BotSummary
    let client: HermesRPCClientProtocol

    var id: String { "\(source.id):\(bot.id)" }

    @MainActor func isOwned(by current: GatewayBotListSource) -> Bool {
        current.id == source.id && current.bots === source.bots && current.profileClient === client
    }
}

struct BotChatRowMenu<ChatActions: View>: View {
    let source: GatewayBotListSource?
    let bot: BotSummary
    let style: DockThemePalette
    let onEdit: (BotChatProfileTarget) -> Void
    let onDelete: (BotChatProfileTarget) -> Void
    @ViewBuilder let chatActions: () -> ChatActions

    private var actionLabel: String {
        let label = "More actions for \(bot.name)"
        return source.map { "\(label) on \($0.name)" } ?? label
    }

    @ViewBuilder var actions: some View {
        chatActions()
        if let source {
            let target = source.profileClient.map { BotChatProfileTarget(source: source, bot: bot, client: $0) }
            Button("Edit Profile…", icon: .gear) {
                if let target { onEdit(target) }
            }
            .disabled(target == nil || source.bots.deletingBotID == bot.id)
            if !bot.isDefault && bot.id.lowercased() != "default" {
                Button("Delete Bot…", icon: .trash, role: .destructive) {
                    if let target { onDelete(target) }
                }
                .disabled(target == nil || !source.bots.canDeleteBot(bot))
            }
        }
    }

    var body: some View {
        DockMenu {
            actions
        } label: {
            DockIconButtonLabel(
                icon: .dotsThreeVertical, isBusy: source?.bots.deletingBotID == bot.id,
                hasBackground: false, size: 24, style: style)
        }
        .fixedSize()
        .dockPadding(.trailing, 6)
        .help(actionLabel)
        .accessibilityLabel(actionLabel)
    }
}

struct BotChatSidebarRowLabel: View {
    let bot: BotSummary
    let avatar: Data?
    let style: DockThemePalette
    var showsUnread = false
    var source: GatewayBotListSource?

    var body: some View {
        HStack(spacing: 8) {
            BotAvatarView(bot: bot, imageData: avatar, size: 38)
                .overlay(alignment: .bottomTrailing) {
                    if showsUnread, let source, let runtime = source.runtime, source.profileClient != nil,
                        let session = bot.chat?.unreadSession(title: bot.name)
                    {
                        SessionUnreadReplyBadge(session: session, seenStore: runtime.sidebarSessionSeenStore)
                            .environment(
                                \.sessionUnreadReplies,
                                SessionUnreadReplyContext(replies: runtime.sessionUnreadReplies, profileID: bot.id)
                            )
                            .id(
                                "\(ObjectIdentifier(runtime)):\(runtime.botSelectionConnectionEpoch):\(bot.id):\(session.id)"
                            )
                            .onAppear {
                                if let updatedAt = session.lastUpdatedAt {
                                    runtime.sidebarSessionSeenStore.baselineCanonicalChat(
                                        profileID: session.profileID ?? bot.id, sessionID: session.id,
                                        updatedAt: updatedAt)
                                }
                            }
                            .offset(x: 5, y: 4)
                    }
                }
            VStack(alignment: .leading, spacing: DockSidebarListMetrics.titleToPreview) {
                HStack(spacing: 6) {
                    Text(bot.name)
                        .dockFont(.navigation)
                        .foregroundStyle(style.primaryText)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if let role = bot.title?.trimmingCharacters(in: .whitespacesAndNewlines), !role.isEmpty {
                        Text(role)
                            .foregroundStyle(style.secondaryText)
                            .lineLimit(1)
                            .dockPill(compact: true)
                    }
                    Spacer(minLength: 4)
                    if let chat = bot.chat, let source, source.profileClient != nil,
                        let status = source.bots.canonicalChatActivity.status(for: chat)
                    {
                        DockActivityIndicator(state: status == .running ? .running : .done)
                            .accessibilityLabel(status == .running ? "Main chat running" : "Main chat finished")
                    }
                    if let date = bot.chat?.lastActive {
                        Text(SidebarSessionTime.short(date))
                            .dockFont(.metadata).monospacedDigit()
                            .foregroundStyle(style.metadataText)
                            .fixedSize()
                    }
                }
                Text(BotRosterPresentation.chatPreview(bot.chat?.preview))
                    .dockFont(.body)
                    .foregroundStyle(style.metadataText)
                    .lineLimit(1)
            }
        }
        .dockPadding(.leading, DockSidebarListMetrics.rowLeadingWithAvatar)
        .dockPadding(.trailing, DockSidebarListMetrics.rowTrailing)
        .dockPadding(.vertical, DockSidebarListMetrics.rowVertical)
        .contentShape(Rectangle())
    }
}

extension BotChatReference {
    /// The main chat as a session, so the Sessions list's unread-reply count applies.
    func unreadSession(title: String) -> HermesSession {
        HermesSession(
            id: sessionID, profileID: profileID, title: title, preview: preview ?? "", startedAt: lastActive,
            updatedAt: lastActive, messageCount: 0, source: "hermes-bot")
    }
}
