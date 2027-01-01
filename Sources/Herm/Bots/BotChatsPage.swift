import Combine
import SwiftUI

/// One persistent conversation in Chats: an agent's main chat or a group room.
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
    static func includes(_ room: GroupRoom, profile: String?) -> Bool {
        guard let profile else { return true }
        return room.members.contains { !$0.isRemote && $0.profile == profile }
    }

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
    var style: DockThemePalette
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
    @ObservedObject var order = DockProfilePickerOrder()
    var newSession: (String) -> Void = { _ in }
    var peerOrder: (GatewayBotListSource) -> DockProfilePickerOrder = { _ in DockProfilePickerOrder() }
    var peerSession: (GatewayBotListSource, String) -> Void = { _, _ in }
    /// Whether the conversation area shows every agent as a grid; nil where no such area exists.
    var showsAgentGrid: Binding<Bool>? = nil
    var query = ""
    var profile: String?
    @State private var showBots = true
    @State private var showRooms = true

    func scoped(to profile: String?, search: String, style: DockThemePalette) -> Self {
        var result = self
        result.style = style
        result.profile = profile
        result.query = search
        return result
    }
    @State private var collapsedGatewayIDs: Set<String> = []
    @State private var isShowingNewGroupChat = false
    @State private var editingProfile: BotChatProfileTarget?
    @State private var pendingBotDeletion: BotChatProfileTarget?
    @State private var botDeletionError: String?
    @State private var roomStatus = GatewayRoomStatus.loading
    private var isGatewayConnected: Bool { roomStatus != .offline }
    @FocusState private var focusedBotID: String?
    @State private var renameRequest: String?
    @State private var roomInventoryRevision = 0

    /// The host re-renders on every DockModel publication; skip those. The
    /// observed bot, group and folder stores still drive this page's own updates.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        MainActor.assumeIsolated {
            lhs.profile == rhs.profile && lhs.query == rhs.query
                && lhs.bots === rhs.bots
                && lhs.gatewayPicker?.options == rhs.gatewayPicker?.options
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

    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        let _ = roomInventoryRevision
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = { (name: String) in needle.isEmpty || name.localizedCaseInsensitiveContains(needle) }
        let rooms = groups.rooms.filter { matches($0.name) && BotChatsOrdering.includes($0, profile: profile) }
        let botItems = order.ordered(visibleBots).filter { matches($0.name) }.map(BotChatsItem.bot)
        // Search lists only gateways with a match; "Loaded sessions" below carries the empty state.
        // ponytail: peer rosters are read on each keystroke, not observed; observe them if a late load must appear.
        let botPeers =
            isSearching ? peerGateways.filter { $0.bots.visibleBots.contains { matches($0.name) } } : peerGateways
        let roomPeers = peerGateways.filter { $0.bots.groupChats.rooms.contains { matches($0.name) } }
        VStack(spacing: DockSidebarListMetrics.rowSpacing) {
            if let profile {
                if let bot = visibleBots.first(where: { $0.id == profile }), matches(bot.name) {
                    itemRow(.bot(bot), selectedRoomID: openRoom?.id)
                }
            } else if !isSearching || !botItems.isEmpty || !botPeers.isEmpty {
                DockSectionHeader(title: "Agents", isExpanded: $showBots, style: style) {
                    addMenu
                    AgentFacesMenu(sources: [activeGateway].compactMap { $0 }, style: style)
                }
                if showBots || isSearching {
                    itemList(botItems, peers: botPeers, selectedRoomID: openRoom?.id)
                }
            }
            if isSearching, !rooms.isEmpty || !roomPeers.isEmpty {
                DockSectionHeader(title: "Group chats", isExpanded: $showRooms, style: style) {
                    if groups.isAvailable {
                        Button {
                            isShowingNewGroupChat = true
                        } label: {
                            DockIconButtonLabel(icon: .plus, hasBackground: false, size: 28, style: style)
                        }.buttonStyle(.plain).accessibilityLabel("New group chat").help("New group chat")
                    }
                }
                VStack(spacing: DockSidebarListMetrics.rowSpacing) {
                    if !rooms.isEmpty {
                        if !peerGateways.isEmpty {
                            activeGateway?.header(
                                count: roomStatus == .ready ? rooms.count : nil, isExpanded: nil, style: style)
                        }
                        roomStatus.notice(empty: false, searching: true)
                        ForEach(
                            BotChatsOrdering.items(
                                [], rooms: rooms.map { ($0, groups.lastMessages[$0.id]?.date ?? $0.updatedAt) })
                        ) { item in
                            itemRow(item, selectedRoomID: openRoom?.id)
                        }
                    }
                    ForEach(roomPeers) { gateway in
                        PeerChatRooms(
                            source: gateway, store: gateway.bots.groupChats, query: needle, style: style,
                            expansion: nil
                        ) {
                            onOpenPeerRoom(gateway, $0)
                        }
                    }
                }
                // Same inset as the Agents list above, so both sections' gateway headers line up.
                .dockPadding(.horizontal, DockSidebarListMetrics.listInset)
            }
        }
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
        .dockConfirmation(
            "Delete Agent?",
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
                    + " This also stops its running gateway and affects any active sessions for this Agent."
                    + " This cannot be undone."
            )
        }
        .dockAlert(
            "Agent Deletion Needs Attention",
            isPresented: Binding(get: { botDeletionError != nil }, set: { if !$0 { botDeletionError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(botDeletionError ?? "")
        }
        .modifier(
            GatewayRoomRefresh(
                source: activeGateway, store: groups, status: $roomStatus)
        )
        .task(id: hostVisible && isGatewayConnected ? activeGateway?.profileClient.map(ObjectIdentifier.init) : nil) {
            guard hostVisible, isGatewayConnected, activeGateway?.profileClient != nil else { return }
            await bots.loadBotDeletionCapability()
        }
        .task(id: hostVisible ? ObjectIdentifier(bots) : nil) {
            guard hostVisible else { return }
            var probe = true
            while !Task.isCancelled {
                let interval = GatewaySyncPolicy.current(local: activeGateway?.isLocal ?? true).inventoryInterval
                await bots.refreshNow(probeCapability: probe, minimumInterval: interval)
                probe = false
                do { try await Task.sleep(for: .seconds(interval), tolerance: .seconds(1)) } catch { return }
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
            botDeletionError = "Deletion is no longer available for this Agent on \(target.source.name)."
            return
        }
        if !(await owner.deleteBot(bot)) {
            botDeletionError = owner.botDeletionError ?? "The Agent could not be deleted."
        } else if owner.inventory.availability == .stale {
            botDeletionError = owner.inventory.diagnostic
        }
    }

    /// New Bot opens in the chat area; a group chat keeps its modal.
    private var addMenu: some View {
        DockMenu {
            if bots.canCreateBots {
                Button("New Agent", icon: .robot) {
                    closeRoom()
                    isCreatingBot = true
                }
            }
            if groups.isAvailable {
                Button("New Group Chat", icon: .usersThree) { isShowingNewGroupChat = true }
            }
            Button("New Folder", icon: .folderSimplePlus) { newFolder() }
        } label: {
            DockIconButtonLabel(icon: .plus, hasBackground: false, size: 28, style: style)
        }
        .fixedSize()
        .help("New agent, group chat or folder")
        .accessibilityLabel("New agent, group chat or folder")
    }

    @ViewBuilder
    private func itemList(_ items: [BotChatsItem], peers: [GatewayBotListSource], selectedRoomID: String?) -> some View
    {
        if items.isEmpty && (folders.folders.isEmpty || isSearching) && peers.isEmpty {
            Text("No matching chats")
                .dockFont(.body)
                .foregroundStyle(style.metadataText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let sections = BotChatsOrdering.sections(
                items, folders: folders.folders, botSections: folders.botSections, isSearching: isSearching)
            Group {
                LazyVStack(spacing: 12) {
                    let headerGateway = peerGateways.isEmpty ? nil : activeGateway
                    if !isSearching || !items.isEmpty {
                        VStack(spacing: DockSidebarListMetrics.rowSpacing) {
                            if let headerGateway {
                                headerGateway.header(
                                    count: items.count,
                                    isExpanded: isSearching ? nil : gatewayExpansion(headerGateway.id), style: style
                                )
                                .dockContextMenu {
                                    if !isSearching {
                                        Button("New Folder", icon: .folderSimplePlus) {
                                            collapsedGatewayIDs.remove(headerGateway.id)
                                            newFolder()
                                        }
                                    }
                                }
                            }
                            if isSearching || (headerGateway.map { !collapsedGatewayIDs.contains($0.id) } ?? true) {
                                Group {
                                    if headerGateway != nil, items.isEmpty, sections.folders.isEmpty {
                                        Text(bots.isRefreshing ? "Loading Agents…" : "No agents or group chats to show")
                                            .dockFont(.body).foregroundStyle(style.metadataText)
                                            .frame(maxWidth: .infinity, alignment: .leading).dockPadding(
                                                .horizontal, 12)
                                    }
                                    BotFolderRoster(
                                        folders: folders, gatewayID: gatewayID, visibleBots: visibleBots, style: style,
                                        sections: sections, renameRequest: $renameRequest
                                    ) { item in
                                        itemRow(item, selectedRoomID: selectedRoomID)
                                    }
                                    .id(gatewayID)
                                }
                                // Under a gateway header, its folders and rows sit inset as that gateway's contents.
                                .dockPadding(
                                    .leading, headerGateway == nil ? 0 : DockSidebarListMetrics.gatewayContentInset)
                            }
                        }
                    }
                    ForEach(peers) { gateway in
                        GatewayBotSection(
                            source: gateway, bots: gateway.bots, folders: gateway.bots.folders,
                            query: query, style: style, onOpen: { onOpenPeer(gateway, $0) },
                            order: peerOrder(gateway), newSession: { peerSession(gateway, $0) },
                            onEditProfile: editProfile, onDeleteBot: { pendingBotDeletion = $0 },
                            isExpanded: gatewayExpansion(gateway.id))
                    }
                }
                .dockPadding(.horizontal, DockSidebarListMetrics.listInset)
                .dockPadding(.vertical, 8)
            }
        }
    }

    private func gatewayExpansion(_ id: String) -> Binding<Bool> {
        Binding(
            get: { !collapsedGatewayIDs.contains(id) },
            set: { if $0 { collapsedGatewayIDs.remove(id) } else { collapsedGatewayIDs.insert(id) } })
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
                onOpen: { openRoom(room.id) }, isConnected: isGatewayConnected,
                onSplit: gatewayID == nil ? { sessionPanes.open(SessionPaneDrag(room: room)) } : nil,
                onPopOut: gatewayID == nil
                    ? { ConversationWindowStore.shared.open(SessionPaneDrag(room: room).destination) } : nil
            )
            .botRoomFolderDraggable(room, gatewayID: gatewayID)
        }
    }

    private func newFolder() {
        renameRequest = withAnimation(BotFolderMotion.spring) { folders.create() }
    }

    private func open(_ bot: BotSummary) {
        closeRoom()
        isCreatingBot = false
        bots.defaults.set(bot.id, forKey: BotChatsOrdering.lastBotKey)
        onOpen(bot)
    }

    func openRoom(_ id: String) {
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
                source: activeGateway, isScoped: profile != nil
            )
            .dockTapAction { open(bot) }
            .sessionPaneDraggable(SessionPaneDrag(bot: bot, gatewayID: gatewayID))
            .focusable()
            .focusEffectDisabled()
            .focused($focusedBotID, equals: bot.id)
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
            Button {
                newSession(bot.id)
            } label: {
                DockIconButtonLabel(icon: .plus, hasBackground: false, size: 24, style: style)
            }.buttonStyle(.plain).help("New session with \(bot.name)").accessibilityLabel(
                "New session with \(bot.name)")
            menu
        }
        .modifier(BotSidebarHighlight(fill: style.selectedFill, selected: isSelected, focused: focusedBotID == bot.id))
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
            renameRequest = $0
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
                Button("Delete Agent…", icon: .trash, role: .destructive) {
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

struct BotSidebarHighlight: ViewModifier {
    let fill: Color
    let selected: Bool
    let focused: Bool
    @State private var hovered = false

    func body(content: Content) -> some View {
        let highlighted = focused || hovered
        content
            .background(
                RoundedRectangle(cornerRadius: DockControlMetrics.cornerRadius, style: .continuous)
                    .fill(selected ? fill : highlighted ? fill.opacity(0.4) : .clear)
                    .dockHighlight(highlighted)
                    .dockHighlight(selected)
            )
            .onHover { hovered = $0 }
    }
}

struct BotChatSidebarRowLabel: View {
    @Environment(\.hidesChatPreviews) private var hidesChatPreviews
    let bot: BotSummary
    let avatar: Data?
    let style: DockThemePalette
    var showsUnread = false
    var source: GatewayBotListSource?
    var isScoped = false
    @Environment(\.sidebarPickerProfileID) private var pickerProfileID
    @State private var prompt: SidebarSessionStatus?

    private var mainChatMood: BotMood {
        guard let chat = bot.chat, let source, source.profileClient != nil else { return .idle }
        return source.bots.canonicalChatActivity.mood(for: chat, prompt: prompt)
    }

    private var promptChanges: AnyPublisher<SidebarSessionStatus?, Never> {
        guard let runtime = source?.runtime, let chat = bot.chat else {
            return Just(nil).eraseToAnyPublisher()
        }
        let key = ProfileScopedID(profileID: chat.profileID, resourceID: chat.sessionID)
        return runtime.$sessionAttention
            .map { [weak runtime] in runtime?.sidebarPrompts($0)[key] }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    @ViewBuilder private var unreadBadge: some View {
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
        }
    }

    var body: some View {
        let showsAvatar = pickerProfileID != bot.id
        HStack(spacing: 8) {
            if showsAvatar {
                BotAvatarView(bot: bot, imageData: avatar, size: 38, mood: mainChatMood)
                    .overlay(alignment: .bottomTrailing) { unreadBadge.offset(x: 5, y: 4) }
            }
            VStack(alignment: .leading, spacing: isScoped ? 6 : DockSidebarListMetrics.titleToPreview) {
                HStack(spacing: 6) {
                    Text(isScoped ? "Main chat" : bot.name)
                        .dockFont(.rowTitle)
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
                    if !showsAvatar { unreadBadge }
                    if let chat = bot.chat, let source, source.profileClient != nil {
                        if let prompt, let state = prompt.activityState {
                            DockActivityIndicator(state: state).accessibilityLabel(prompt.label)
                        } else if source.bots.canonicalChatActivity.status(for: chat) == .running {
                            DockActivityIndicator(state: .running).accessibilityLabel("Main chat running")
                        }
                    }
                    if let date = bot.chat?.lastActive {
                        Text(SidebarSessionTime.short(date))
                            .dockFont(.metadata).monospacedDigit()
                            .foregroundStyle(style.metadataText)
                            .fixedSize()
                    }
                }
                if !hidesChatPreviews {
                    Text(BotRosterPresentation.chatPreview(bot.chat?.preview))
                        .dockFont(.metadata)
                        .foregroundStyle(style.metadataText)
                        .lineLimit(isScoped ? 2 : 1)
                }
            }
        }
        .dockPadding(.leading, isScoped ? 0 : DockSidebarListMetrics.rowLeadingWithAvatar)
        .dockPadding(.trailing, isScoped ? 0 : DockSidebarListMetrics.rowTrailing)
        .dockPadding(.vertical, isScoped ? 0 : DockSidebarListMetrics.rowVertical)
        .contentShape(Rectangle())
        .onReceive(promptChanges) { prompt = $0 }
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
