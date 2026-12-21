import SwiftUI

/// Mirrors the session row: stacked member avatars, title with its last
/// activity time, and the newest message underneath.
struct GroupChatSidebarRow: View {
    @FocusState private var rowFocused: Bool
    let room: GroupRoom
    let store: GroupChatStore
    @ObservedObject var botMode: BotModeModel
    let style: DockThemePalette
    let isSelected: Bool
    let date: Date
    let onOpen: () -> Void
    var isConnected = true
    /// Opens the room in a split column, or in its own floating window; nil hides the action.
    var onSplit: (() -> Void)?
    var onPopOut: (() -> Void)?
    @State private var isHovered = false
    @State private var isEditing = false
    @State private var isConfirmingDisband = false
    @State private var roomRevision = 0

    private var isWorking: Bool { isConnected && store.roomRunStatus[room.id] == true }
    private var unreadCount: Int { isSelected || !isConnected ? 0 : store.unreadReplyCounts[room.id] ?? 0 }
    private var isUnread: Bool { unreadCount > 0 }
    private var activity: DockActivityState? {
        guard isConnected else { return nil }
        if !(store.approvals[room.id] ?? []).isEmpty { return .approval }
        return isWorking ? .running : nil
    }

    var body: some View {
        let _ = roomRevision
        HStack(alignment: .center, spacing: 8) {
            avatars
            VStack(alignment: .leading, spacing: DockSidebarListMetrics.titleToPreview) {
                HStack(spacing: 6) {
                    Text(room.name)
                        .underline(rowFocused)
                        .dockFont(.navigation, weight: isSelected || isUnread ? .medium : .regular)
                        .foregroundStyle(
                            style.sessionTitleColor(selected: isSelected || rowFocused || isHovered, unread: isUnread)
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if store.pendingRooms.contains(room.id) {
                        DockLoadingIndicator().controlSize(.mini).accessibilityLabel("Updating group")
                    }
                    if unreadCount > 0 {
                        UnreadCountPill(label: "\(unreadCount)")
                            .accessibilityLabel("\(unreadCount) unread replies")
                    } else if !isSelected && store.isUnread(room)
                        && (!isConnected || store.unreadReplyCounts[room.id] == nil)
                    {
                        Text("?").dockFont(.metadata).foregroundStyle(style.metadataText)
                            .help("Unread count unavailable")
                            .accessibilityLabel("Unread count unavailable")
                    }
                    if let activity {
                        DockActivityIndicator(state: activity)
                            .accessibilityLabel(activity == .approval ? "Approval required" : "Running")
                    }
                    Group {
                        if activity == nil {
                            Text(SidebarSessionTime.short(date))
                                .dockFont(.metadata)
                                .monospacedDigit()
                                .foregroundStyle(style.metadataText)
                                .lineLimit(1)
                                .fixedSize()
                                .opacity(isHovered ? 0 : 1)
                        } else {
                            Color.clear.frame(width: 24)
                        }
                    }
                    .frame(minWidth: 24, alignment: .trailing)
                    .overlay(alignment: .trailing) {
                        if isHovered {
                            DockMenu {
                                actions
                            } label: {
                                Ph.dotsThree.image(size: 13, color: NSColor(Color.dockSecondaryText))
                                    .frame(width: 24, height: 24)
                                    .contentShape(Rectangle())
                            }
                            .fixedSize()
                            .help("More group actions")
                            .accessibilityLabel("More actions for \(room.name)")
                            .transition(.opacity)
                        }
                    }
                    .dockHighlight(isHovered)
                }
                .frame(height: 24)
                Text(
                    (store.lastMessages[room.id]?.delivery.label.map { $0 + " · " } ?? "")
                        + (store.lastMessages[room.id]?.text
                            ?? room.members.map { "@\($0.handle)" }.joined(separator: " "))
                )
                .dockFont(.body)
                .foregroundStyle(style.metadataText)
                .lineLimit(1)
                .truncationMode(.tail)
            }
        }
        .dockPadding(.leading, DockSidebarListMetrics.rowLeadingWithAvatar)
        .dockPadding(.trailing, DockSidebarListMetrics.sessionInset)
        .dockPadding(.vertical, DockSidebarListMetrics.rowVertical)
        .background(
            RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous)
                .dockSelectionFill(
                    isSelected,
                    fallback: isSelected ? style.selectedFill : isHovered ? style.selectedFill.opacity(0.4) : .clear
                )
                .dockHighlight(isHovered)
        )
        .contentShape(RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous))
        .dockHoverable()
        .focusable()
        .focusEffectDisabled()
        .focused($rowFocused)
        .onKeyPress(.return) {
            onOpen()
            return .handled
        }
        .onKeyPress(.space) {
            onOpen()
            return .handled
        }
        .onReceive(store.sidebarRowChanges(room.id)) { _ in roomRevision &+= 1 }
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .dockTapAction(perform: onOpen)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .overlay { DockRowContextMenu(hovering: isHovered) { actions } }
        .sheet(isPresented: $isEditing) {
            EditGroupChatSheet(store: store, botMode: botMode, room: room)
        }
        .confirmationDialog("Disband \(room.name)?", isPresented: $isConfirmingDisband) {
            Button("Disband", role: .destructive) { Task { await store.disband(room.id) } }
        } message: {
            Text("This stops any running turns and permanently removes the room.")
        }
    }

    /// Hermes rooms support rename, stop and disband; there is no archive.
    @ViewBuilder
    private var actions: some View {
        if let onSplit {
            Button("Open in Split View", icon: .columnsPlusRight, action: onSplit).disabled(isSelected)
        }
        if let onPopOut {
            Button("Pop Out Conversation", icon: .arrowSquareOut, action: onPopOut)
        }
        if onSplit != nil || onPopOut != nil { Divider() }
        Button("Edit Group…", icon: .pencilSimple) { isEditing = true }
        if isWorking {
            Button("Stop All Turns", icon: .stop) { Task { await store.stop(room.id) } }
        }
        if store.isUnread(room) {
            Button("Mark as Read", icon: .checks) { store.markSeen(room.id, through: room.latestSeq) }
        }
        Button("Copy Room ID", icon: .copy) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(room.id, forType: .string)
        }
        BotFolderMoveMenu(itemID: BotChatsItem.room(room, date).id, folders: botMode.folders)
        Divider()
        Button("Disband…", icon: .trash, role: .destructive) { isConfirmingDisband = true }
    }

    /// Up to three avatars; each names its member on hover.
    /// A fixed 42pt tile (the bot row's avatar size): up to four faces in a 2×2 grid, the last slot turning into "+N".
    private var avatars: some View {
        let slots = room.members.count > 4 ? 3 : 4
        let shown = Array(room.members.prefix(slots))
        let extra = room.members.count - shown.count
        // The open room knows who is replying; others fall back to the room's working flag.
        // Activity freezes when the room closes, so it only narrows a room that is still working.
        let replying = store.replyingMemberIDs(in: room.id)
        let tile = RoundedRectangle(cornerRadius: 16 * 0.28, style: .continuous)
        return GroupAvatarLayout {
            ForEach(shown, id: \.memberID) { member in
                Group {
                    if !member.isRemote, let bot = botMode.botsByID[member.profile] {
                        BotAvatarView(
                            bot: bot, imageData: botMode.avatarImages[bot.id], size: 16,
                            orbits: isWorking && (replying.isEmpty || replying.contains(member.memberID)))
                    } else {
                        Text(member.displayName.prefix(1).uppercased())
                            .dockFont(.metadata, weight: .semibold)
                            .foregroundStyle(Color.dockSecondaryText)
                            .frame(width: 16, height: 16)
                            .background(tile.fill(Color.dockSurface2))
                    }
                }
                .help("\(member.displayName) · @\(member.handle)")
            }
            if extra > 0 {
                Text("+\(extra)")
                    .dockFont(.metadata, weight: .semibold)
                    .foregroundStyle(Color.dockSecondaryText)
                    .frame(width: 16, height: 16)
                    .background(tile.fill(Color.dockSurface2))
                    .help(room.members.dropFirst(slots).map(\.displayName).joined(separator: ", "))
            }
        }
        .frame(width: 42, height: 42)
    }
}

/// A fixed two-by-two tile never needs a second lazy viewport inside the list.
private struct GroupAvatarLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: 34, height: subviews.count > 2 ? 34 : 16)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, view) in subviews.enumerated() {
            view.place(
                at: CGPoint(x: bounds.minX + CGFloat(index % 2) * 18, y: bounds.minY + CGFloat(index / 2) * 18),
                anchor: .topLeading, proposal: ProposedViewSize(width: 16, height: 16))
        }
    }
}

/// A long title must never move neighboring tabs or their close targets on hover.
struct GroupThreadChip: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    let title: String
    let isSelected: Bool
    /// Members replying or queued in this thread.
    var faces: [GroupRoom.Member] = []
    var unread = false
    var bot: (GroupRoom.Member) -> (BotSummary?, Data?) = { _ in (nil, nil) }
    let onClose: (() -> Void)?
    let onSelect: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            Button(action: onSelect) {
                // Measure the widest title style once per layout. Presence shares
                // this slot, so replies cannot displace the close button.
                Text(title)
                    .dockFont(.body, weight: .semibold)
                    .lineLimit(1)
                    .frame(minWidth: 80, maxWidth: 110)
                    .hidden()
                    .overlay(alignment: .leading) {
                        HStack(spacing: 5) {
                            Text(title)
                                .dockFont(.body, weight: isSelected || unread ? .semibold : .regular)
                                .lineLimit(1)
                            if !faces.isEmpty {
                                HStack(spacing: -3) {
                                    ForEach(faces.prefix(3), id: \.memberID) { member in
                                        let (bot, image) = bot(member)
                                        GroupMemberFace(
                                            member: member, bot: bot, imageData: image, size: 14, mood: .thinking
                                        )
                                        .transition(.scale(scale: 0.88).combined(with: .opacity))
                                    }
                                }
                                .fixedSize()
                            } else if unread {
                                Circle().fill(DockAccentColor.unreadBadgeFill).frame(width: 6, height: 6)
                                    .accessibilityLabel("Unread")
                                    .transition(.opacity)
                            }
                        }
                        .animation(DockMotion.animation(reduceMotion: reduceMotion), value: faces.map(\.memberID))
                        .animation(DockMotion.animation(reduceMotion: reduceMotion), value: unread)
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .help(title)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            if let onClose {
                DockTabCloseButton(title: title, compact: true, action: onClose)
            }
        }
        .dockPadding(.horizontal, 10)
        .frame(minHeight: 26)
        .dockWorkspaceTab(selected: isSelected, hovered: hovered)
        .onHover { hovered = $0 }
    }
}

/// The bot checklist for a group's members, shared by New Group Chat and Edit Group.
struct GroupMemberPicker: View {
    let bots: [BotSummary]
    let avatarImages: [String: Data]
    @Binding var selected: Set<String>
    /// Seats taken outside this list, e.g. bots from another Mac.
    var extraCount = 0

    var body: some View {
        GroupMemberList {
            GroupMemberRows(bots: bots, avatarImages: avatarImages, selected: $selected, limitReached: limitReached)
        }
    }

    private var limitReached: Bool { selected.count + extraCount >= GroupChatStore.memberLimits.upperBound }
}

private struct GroupMemberList<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        Text("Members (\(GroupChatStore.memberLimits.lowerBound)–\(GroupChatStore.memberLimits.upperBound))")
            .dockFont(.body, weight: .semibold)
            .foregroundStyle(Color.dockPrimaryText)
        ScrollView {
            VStack(alignment: .leading, spacing: 6, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 220)
    }
}

private struct GroupMemberRows: View {
    let bots: [BotSummary]
    let avatarImages: [String: Data]
    @Binding var selected: Set<String>
    let limitReached: Bool

    var body: some View {
        ForEach(bots) { bot in
            Toggle(
                isOn: Binding(
                    get: { selected.contains(bot.id) },
                    set: { if $0 { selected.insert(bot.id) } else { selected.remove(bot.id) } }
                )
            ) {
                HStack(spacing: 8) {
                    BotAvatarView(bot: bot, imageData: avatarImages[bot.id], size: 22, animated: false)
                    Text(bot.name) + Text("  @\(bot.id)").foregroundColor(Color.dockMetadataText)
                }
            }
            .toggleStyle(.dockCheckbox)
            .disabled(!selected.contains(bot.id) && limitReached)
        }
    }
}

private struct GroupPeerMemberRows: View {
    let gateway: GatewayBotListSource
    @ObservedObject var bots: BotModeModel
    @Binding var selected: Set<GroupPeerHosting.Selection.ID>
    let limitReached: Bool

    private var profileSelection: Binding<Set<String>> {
        Binding(
            get: { Set(selected.filter { $0.gateway == gateway.id }.map(\.profile)) },
            set: { profiles in
                selected = Set(selected.filter { $0.gateway != gateway.id })
                selected.formUnion(profiles.map { .init(gateway: gateway.id, profile: $0) })
            })
    }

    var body: some View {
        DockSectionLabel(title: gateway.name)
        if bots.visibleBots.isEmpty {
            Text(bots.isRefreshing ? "Loading agents…" : "No agents available")
                .dockFont(.metadata)
                .foregroundStyle(Color.dockSecondaryText)
        } else {
            GroupMemberRows(
                bots: bots.visibleBots, avatarImages: bots.avatarImages, selected: profileSelection,
                limitReached: limitReached)
        }
    }
}

/// Edits the existing room using the roster revision shown when the sheet opened.
struct EditGroupChatSheet: View {
    @ObservedObject var store: GroupChatStore
    @ObservedObject var botMode: BotModeModel
    @Environment(\.dismiss) private var dismiss
    @State private var originalRoom: GroupRoom
    @State private var name: String
    @State private var selected: Set<String>
    @State private var isSaving = false

    init(store: GroupChatStore, botMode: BotModeModel, room: GroupRoom) {
        self.store = store
        self.botMode = botMode
        _originalRoom = State(initialValue: room)
        _name = State(initialValue: room.name)
        _selected = State(initialValue: Set(room.members.filter { !$0.isRemote }.map(\.profile)))
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var localMembers: Set<String> { Set(originalRoom.members.filter { !$0.isRemote }.map(\.profile)) }
    private var membersChanged: Bool { selected != localMembers }
    private var rosterRestriction: String? {
        if originalRoom.members.contains(where: \.isRemote) {
            return "Members of groups linked to another gateway are read-only."
        }
        if !store.supportsMemberEditing || originalRoom.revision == nil {
            return "This gateway doesn’t support editing group members."
        }
        if store.workingRooms.contains(originalRoom.id) {
            return "Wait for the group to finish working before editing its members."
        }
        return nil
    }

    private var bots: [BotSummary] {
        botMode.inventory.bots.filter {
            localMembers.contains($0.id) || (!$0.isHidden && (store.seatableProfiles?.contains($0.id) ?? true))
        }
    }

    private var canSave: Bool {
        guard !trimmedName.isEmpty, !isSaving, !store.pendingRooms.contains(originalRoom.id) else { return false }
        if membersChanged {
            return rosterRestriction == nil && GroupChatStore.memberLimits.contains(selected.count)
        }
        return trimmedName != originalRoom.name
    }

    var body: some View {
        DockModal(title: "Edit Group", subtitle: originalRoom.name, width: 440) {
            VStack(alignment: .leading, spacing: 14) {
                labeledField("Name") { DockTextField("Group name", text: $name).textFieldStyle(.dockGlass) }
                GroupMemberPicker(bots: bots, avatarImages: botMode.avatarImages, selected: $selected)
                    .disabled(rosterRestriction != nil)
                if let rosterRestriction { ModalNote(text: rosterRestriction, icon: .info) }
            }
            .disabled(isSaving)
            if let message = store.errorMessage { ModalNote(text: message, icon: .warning, tone: .dockDestructive) }
        } footer: {
            modalActions(
                primaryTitle: "Save", pendingTitle: "Saving…", isDisabled: !canSave, isPending: isSaving,
                onCancel: { dismiss() }, onPrimary: save)
        }
    }

    private func save() {
        guard canSave else { return }
        let newName = trimmedName
        let shouldRename = newName != originalRoom.name
        isSaving = true
        Task {
            defer { isSaving = false }
            if membersChanged {
                guard let edited = await store.updateMembers(of: originalRoom, selected: selected, bots: bots) else {
                    return
                }
                originalRoom = edited
            }
            if shouldRename {
                guard await store.rename(originalRoom.id, to: newName) else { return }
            }
            dismiss()
        }
    }
}

struct NewGroupChatSheet: View {
    @ObservedObject var store: GroupChatStore
    @ObservedObject var botMode: BotModeModel
    let bots: [BotSummary]
    let ownerName: String?
    let peerGateways: [GatewayBotListSource]
    let onCreated: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var mode = Mode.create
    @State private var name = ""
    @State private var selected: Set<String> = []
    @State private var selectedPeers: Set<GroupPeerHosting.Selection.ID> = []
    @State private var checked: Check?
    @State private var checkError: String?
    @State private var missingAPIServerGatewayID: String?
    @State private var apiServerSetup: GatewayAPIServerTarget?
    @State private var creationError: String?
    @State private var checkAttempt = 0
    @State private var isCreating = false
    @State private var pendingSetup: GroupRoomSetup?
    /// Fixed when the sheet opens: invites from other machines are scoped to it.
    @State private var roomID = UUID().uuidString.lowercased()
    @State private var remote: [RemoteDraft] = []

    enum Mode { case create, share }

    private struct Check: Equatable {
        let local: Set<String>
        let peers: Set<GroupPeerHosting.Selection.ID>
        let attempt: Int
    }

    /// A remote seat: the request code goes out, the other machine's invite comes back.
    struct RemoteDraft: Identifiable {
        let id = "peer-" + UUID().uuidString.prefix(8).lowercased()
        var handle = ""
        var reply = ""
        var invite: RemoteMemberInvite? {
            RoomLinkCode.decode(RemoteMemberInvite.self, from: reply).flatMap { $0.memberID == id ? $0 : nil }
        }
    }

    private var chosen: [BotSummary] { bots.filter { selected.contains($0.id) } }
    private var peers: [GroupPeerHosting.Selection] {
        peerGateways.flatMap { gateway in
            gateway.bots.visibleBots.map { GroupPeerHosting.Selection(source: gateway, bot: $0) }
                .filter { selectedPeers.contains($0.id) }
        }
    }
    private var memberCount: Int { chosen.count + selectedPeers.count + remote.count }
    private var check: Check { Check(local: selected, peers: Set(peers.map(\.id)), attempt: checkAttempt) }
    private var peerSelectionIssue: String? {
        guard !selectedPeers.isEmpty else { return nil }
        if peers.count != selectedPeers.count {
            return "A selected agent is unavailable. Check its gateway or clear the remote selection."
        }
        if chosen.isEmpty {
            return
                "Pick an agent from \(ownerName ?? "the room’s gateway"), or switch to another gateway to host the group."
        }
        return nil
    }

    private var canCreate: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty && GroupChatStore.memberLimits.contains(memberCount)
            && remote.allSatisfy { $0.invite != nil } && (remote.isEmpty || store.canHostRoomLink)
            && (selectedPeers.isEmpty || (peerSelectionIssue == nil && checked == check && checkError == nil))
            && !isCreating
    }

    var body: some View {
        DockModal(
            title: mode == .create ? "New Group Chat" : "Share an Agent",
            subtitle: mode == .create
                ? "Bring several Agents into one conversation."
                : "Answer a request from another gateway with one of your agents.",
            width: 440
        ) {
            if store.isRoomLinkEnabled {
                DockSegmentedPicker(
                    selection: $mode, options: [(Mode.create, "Create a group"), (Mode.share, "Join another gateway")]
                )
                .disabled(isCreating || pendingSetup != nil)
            }
            if mode == .create {
                createForm.disabled(isCreating || pendingSetup != nil)
            } else {
                ShareBotForm(store: store, bots: bots)
            }
            if let setup = pendingSetup {
                ModalNote(
                    text: store.canRetryRoomSetup(setup)
                        ? setup.note
                        : "The group was created on the previous connection. Setup can’t be retried from this connection.",
                    icon: .warning, tone: .dockDestructive)
            } else if let message = creationError ?? store.errorMessage {
                ModalNote(text: message, icon: .warning, tone: .dockDestructive)
            }
        } footer: {
            if mode == .create {
                modalActions(
                    primaryTitle: pendingSetup == nil ? "Create" : "Retry Setup",
                    pendingTitle: pendingSetup == nil ? "Creating…" : "Retrying…",
                    isDisabled: pendingSetup.map { !store.canRetryRoomSetup($0) || isCreating } ?? !canCreate,
                    isPending: isCreating,
                    onCancel: { dismiss() }, onPrimary: create
                )
                .disabled(isCreating)
            } else {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(
                    DockModalButtonStyle(isPrimary: true))
            }
        }
        .interactiveDismissDisabled(isCreating)
        .dockSheet(item: $apiServerSetup, onDismiss: { checkAttempt += 1 }) {
            GatewayAPIServerSetupSheet(target: $0)
        }
        .task(id: peerGateways.map(\.id)) {
            for gateway in peerGateways where !Task.isCancelled {
                await gateway.bots.refreshNow(probeCapability: true)
            }
        }
        .task(id: check) { await checkSelection() }
    }

    private func create() {
        guard !isCreating, pendingSetup.map({ store.canRetryRoomSetup($0) }) ?? canCreate else { return }
        isCreating = true
        creationError = nil
        Task {
            defer { isCreating = false }
            let outcome: GroupRoomCreationOutcome
            if let pendingSetup {
                outcome = await store.retryRoomSetup(pendingSetup)
            } else {
                do {
                    outcome = try await GroupPeerHosting.createRoom(
                        owner: store, ownerName: ownerName ?? "This gateway",
                        name: name.trimmingCharacters(in: .whitespaces), roomID: roomID, local: chosen,
                        peers: peers, manual: remote.compactMap(\.invite))
                } catch {
                    creationError = HermesDiagnosticsService.safeSummary(error.localizedDescription)
                    return
                }
            }
            switch outcome {
            case .notCreated: break
            case .partial(let setup): pendingSetup = setup
            case .complete(let created):
                onCreated(created)
                dismiss()
            }
        }
    }

    private func checkSelection() async {
        let requested = check
        checked = nil
        checkError = nil
        missingAPIServerGatewayID = nil
        guard peerSelectionIssue == nil, !requested.peers.isEmpty else { return }
        do {
            _ = try await GroupPeerHosting.check(
                owner: store, name: ownerName ?? "This gateway", local: chosen, peers: peers)
        } catch {
            guard !Task.isCancelled, requested == check else { return }
            checkError = HermesDiagnosticsService.safeSummary(error.localizedDescription)
            missingAPIServerGatewayID = (error as? GroupPeerHosting.APIServerRequired)?.gatewayID
        }
        guard !Task.isCancelled, requested == check else { return }
        checked = requested
    }

    private var apiServerTarget: GatewayAPIServerTarget? {
        guard let missingAPIServerGatewayID,
            let source = peers.first(where: { $0.source.id == missingAPIServerGatewayID })?.source,
            let client = source.bots.integrationClient
        else { return nil }
        return GatewayAPIServerTarget(
            name: source.name, client: client,
            isCurrent: {
                guard source.bots.integrationClient === client else { return false }
                guard let id = source.gatewayID else { return true }
                return GatewayWorkspaces.shared.workspace(id)?.bots === source.bots
            })
    }

    private var createForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            labeledField("Name") { DockTextField("Group name", text: $name).textFieldStyle(.dockGlass) }
            if peerGateways.isEmpty {
                GroupMemberPicker(
                    bots: bots, avatarImages: botMode.avatarImages, selected: $selected, extraCount: remote.count)
            } else {
                Text("Agents from other gateways need RoomLink. Herm checks their availability when selected.")
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText)
                GroupMemberList {
                    DockSectionLabel(title: "\(ownerName ?? "This gateway") · Room owner")
                    GroupMemberRows(
                        bots: bots, avatarImages: botMode.avatarImages, selected: $selected,
                        limitReached: memberCount >= GroupChatStore.memberLimits.upperBound)
                    ForEach(peerGateways) { gateway in
                        GroupPeerMemberRows(
                            gateway: gateway, bots: gateway.bots, selected: $selectedPeers,
                            limitReached: memberCount >= GroupChatStore.memberLimits.upperBound)
                    }
                }
                if let peerSelectionIssue {
                    ModalNote(text: peerSelectionIssue, icon: .info)
                    Button("Clear remote selection") { selectedPeers = [] }.buttonStyle(.dockSecondary)
                } else if !selectedPeers.isEmpty, checked != check {
                    Text("Checking RoomLink…").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                } else if let checkError {
                    ModalNote(text: checkError, icon: .warning)
                    DockChipFlow(spacing: DockSpacing.control) {
                        if let target = apiServerTarget, target.isCurrent() {
                            Button("Configure API server…") { apiServerSetup = target }
                                .buttonStyle(.dockSecondary)
                                .accessibilityLabel("Configure API server on \(target.name)")
                        }
                        Button("Retry check") { checkAttempt += 1 }.buttonStyle(.dockSecondary)
                    }
                }
            }
            if store.canHostRoomLink, let installID = store.installID {
                ForEach($remote) { $seat in remoteSeat($seat, installID: installID) }
                Button {
                    remote.append(RemoteDraft())
                } label: {
                    DockIconLabel("Add an agent by invite code", icon: .plugsConnected)
                }
                .buttonStyle(.dockCompact)
                .disabled(memberCount >= GroupChatStore.memberLimits.upperBound)
            }
        }
    }

    private func remoteSeat(_ seat: Binding<RemoteDraft>, installID: String) -> some View {
        let handle = seat.wrappedValue.handle.trimmingCharacters(in: .whitespaces).lowercased()
        let request = RoomLinkCode.encode(
            RemoteMemberRequest(
                roomID: roomID, homeInstallID: installID,
                memberID: seat.wrappedValue.id, handle: handle))
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                DockTextField("Handle, e.g. kite", text: seat.handle).textFieldStyle(.dockGlass)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(request, forType: .string)
                } label: {
                    DockIconLabel("Copy request", icon: .copy)
                }
                .disabled(handle.isEmpty)
                Button {
                    remote.removeAll { $0.id == seat.wrappedValue.id }
                } label: {
                    DockIcon(.x)
                }
                .buttonStyle(.dockHover)
                .accessibilityLabel(handle.isEmpty ? "Remove remote seat" : "Remove remote seat for \(handle)")
                .help("Remove this seat from the group draft")
            }
            DockTextField("Paste the invite from the other Mac", text: seat.reply).textFieldStyle(.dockGlass)
            if !seat.wrappedValue.reply.isEmpty, seat.wrappedValue.invite == nil {
                Text("That invite isn't for this seat.").dockFont(.metadata).foregroundStyle(Color.dockWarning)
            } else if let invite = seat.wrappedValue.invite {
                Text("\(invite.displayName) joins as @\(invite.handle)").dockFont(.metadata).foregroundStyle(
                    Color.dockMetadataText)
            }
        }
        .dockPadding(10)
        .dockWell(radius: 8)
    }
}

/// Target side of RoomLink: answer another Mac's request code with an invite
/// for one of this machine's bots.
private struct ShareBotForm: View {
    @ObservedObject var store: GroupChatStore
    let bots: [BotSummary]
    @State private var requestCode = ""
    @State private var botID: String?
    @State private var invite: String?
    @State private var isWorking = false

    private var request: RemoteMemberRequest? { RoomLinkCode.decode(RemoteMemberRequest.self, from: requestCode) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(
                "Paste the request from the gateway that’s creating the group, pick an agent to share, then send the invite back."
            )
            .dockFont(.metadata)
            .foregroundStyle(Color.dockMetadataText)
            .fixedSize(horizontal: false, vertical: true)
            DockTextField("Request code", text: $requestCode).textFieldStyle(.dockGlass)
            DockMenuPicker("Agent", title: bots.first { $0.id == botID }?.name ?? "Choose…", selection: $botID) {
                DockMenuOption("Choose…", value: String?.none)
                ForEach(bots) { DockMenuOption($0.name, value: Optional($0.id)) }
            }
            Button(isWorking ? "Creating invite…" : "Create invite") {
                guard let request, let bot = bots.first(where: { $0.id == botID }) else { return }
                isWorking = true
                Task {
                    invite = await store.invite(request, bot: bot)
                    isWorking = false
                }
            }
            .disabled(request == nil || botID == nil || isWorking)
            if let invite {
                HStack {
                    Text(invite).dockFont(.machineMetadata).lineLimit(2).truncationMode(.middle)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(invite, forType: .string)
                    } label: {
                        DockIconLabel("Copy invite", icon: .copy)
                    }
                }
            }
        }
    }
}

struct GroupChatView: View {
    private struct PollScope: Equatable {
        let store: ObjectIdentifier
        let roomID: String
    }

    @Environment(\.dockHostVisible) private var hostVisible
    @ObservedObject var store: GroupChatStore
    @ObservedObject var botMode: BotModeModel
    let roomID: String
    /// Wraps the room's name and actions in the app's conversation toolbar.
    /// The same reading and composer widths as the normal conversation.
    var metrics = ConversationWorkspaceMetrics.resolve(isFullscreen: true)
    var quotaControl: ControlCenterModel?
    var gatewaySharesMacFiles = false
    let toolbar: (AnyView, AnyView) -> AnyView
    let onDisbanded: () -> Void
    /// Opens a member bot's own chat from its hover card.
    var onOpenBot: ((BotSummary) -> Void)? = nil
    /// Detaches the room into its own floating window; nil (inside that window) hides it.
    var onPopOut: (() -> Void)?
    @Environment(\.dockWorkspaceScale) private var workspaceScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var voiceOutput = VoiceOutput()
    @State private var speakingEventID: String?
    @AppStorage(ComposerTypingSettings.followUpSuggestionsKey) private var followUpSuggestionsEnabled = true
    @State private var followUp: ComposerFollowUp?
    private var draft: String {
        get { store.composerDrafts[roomID]?.text ?? "" }
        nonmutating set { store.setDraftText(newValue, in: roomID) }
    }
    private var replyQuote: ReplyQuote? {
        get { store.composerDrafts[roomID]?.quote }
        nonmutating set { store.composerDrafts[roomID, default: GroupComposerDraft()].quote = newValue }
    }
    @State private var mentionIndex = 0
    @State private var dismissedMentionToken: String?
    // Not @State: the editor consumes it during a view update, where a state write is dropped and the caret keeps snapping back.
    private final class CaretBox { var value: Int? }
    private let pendingCaretBox = CaretBox()
    private var pendingCaret: Int? {
        get { pendingCaretBox.value }
        nonmutating set { pendingCaretBox.value = newValue }
    }
    @State private var editorHeight = ComposerLayout.minHeight
    @State private var isEditorFocused = true
    @State private var isEditing = false
    @State private var isConfirmingDisband = false
    @State private var thread = GroupChatStore.mainThreadID
    @State private var newThreads: [String] = []
    /// Threads hidden from the bar; their messages stay in the room. Cleared when the room changes.
    @State private var closedThreads: Set<String> = []
    @State private var showingInsertPopover = false
    private var attachments: [GroupRoomAttachment] {
        get { store.composerDrafts[roomID]?.attachments ?? [] }
        nonmutating set { store.composerDrafts[roomID, default: GroupComposerDraft()].attachments = newValue }
    }
    private var uploadingCount: Int { store.composerDrafts[roomID]?.uploadingCount ?? 0 }
    @State private var showingFilePicker = false
    @State private var attachmentPicker: AttachmentPopoverFilePicker = .files
    @State private var previewImage: ChatImagePreview?
    /// The reply that just landed: its row smiles and its header face hops.
    @State private var landedEventID: String?
    @State private var landedMemberID: String?
    @State private var bounces: [String: Int] = [:]
    /// The newest seq this view has seen, per room, to tell new rows from a first load.
    @State private var seqMark: (room: String, seq: Int)?
    /// The newest member reply seen in each thread; newer ones mark the chip unread.
    @State private var threadSeen: [String: Int] = [:]
    @State private var scrollTarget: String?
    @State private var scrollController = ConversationScrollController()
    @State private var scrollPresentation = ConversationScrollPresentationState()
    /// Rows already on screen, so only a single landing reply animates in.
    @State private var settledEventCount = 0
    @State private var highlightedEventID: String?

    private var room: GroupRoom? { store.rooms.first { $0.id == roomID } }
    private var allEvents: [GroupRoomEvent] { store.events[roomID] ?? [] }
    private var roomHistory: GroupRoomTranscript { store.transcript(in: roomID) }
    private var selectedHistory: GroupRoomTranscript.Selection { roomHistory.selection(thread) }
    private var events: [GroupRoomEvent] { selectedHistory.events }
    private var displayRows: [GroupRoomEvent] { store.transcriptRows(in: roomID, thread: thread) }

    /// Threads in first-seen order; Hermes has no thread names, so each is titled by its first message.
    private var threads: [(id: String, title: String)] {
        roomHistory.threads(
            adding: newThreads + (store.outgoingMessages[roomID] ?? []).compactMap(\.event.threadID),
            hiding: closedThreads)
    }
    /// Threads newest-activity first, each labelled with its title and last activity (✓ marks the open one).
    private var recentThreads: [(id: String, label: String)] {
        var rows: [(id: String, label: String, last: Date)] = []
        for item in threads {
            let last = roomHistory.lastActivity[item.id]
            let when = last.map { " · " + $0.formatted(.relative(presentation: .named)) } ?? ""
            rows.append((item.id, (item.id == thread ? "✓ " : "") + item.title + when, last ?? .distantPast))
        }
        return rows.sorted { $0.last > $1.last }.map { ($0.id, $0.label) }
    }
    private var isWorking: Bool { store.workingRooms.contains(roomID) }

    /// Members replying in the selected thread right now.
    private var thinkingMembers: [GroupRoom.Member] {
        let ids =
            store.memberActivity[roomID].map {
                GroupReplying.memberIDs(activity: $0, events: [], thread: thread, isWorking: isWorking)
            } ?? (isWorking ? selectedHistory.openTurnMembers : [])
        return ids.compactMap { room?.member($0) }
    }

    private var driver: GroupRoomDriverInfo? { store.driverInfo[roomID] }
    private var roomSignals: [GroupRoomSignal] { store.signals[roomID] ?? [] }

    private var presence: [String: (presence: GroupMemberPresence, threadID: String?)] {
        GroupPresence.members(
            room?.members ?? [], activity: store.memberActivity[roomID], approvals: store.approvals[roomID] ?? [],
            driver: driver, stalled: store.stalledMembers[roomID] ?? [])
    }

    private func botInfo(_ member: GroupRoom.Member) -> (BotSummary?, Data?) {
        let bot = member.isRemote ? nil : botMode.botsByID[member.profile]
        return (bot, bot.flatMap { botMode.avatarImages[$0.id] })
    }

    /// A member's live state, naming its thread when that isn't the open one.
    private func stateLabels(
        _ presence: [String: (presence: GroupMemberPresence, threadID: String?)]
    ) -> [String: String] {
        var titles: [String: String]?
        return presence.compactMapValues { entry in
            let place = entry.threadID ?? GroupChatStore.mainThreadID
            guard place != thread else { return entry.presence.label(threadTitle: nil) }
            if titles == nil {
                titles = Dictionary(threads.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
            }
            return entry.presence.label(threadTitle: titles?[place].map { String($0.prefix(40)) })
        }
    }

    private func lastReply(of memberID: String) -> GroupRoomEvent? {
        roomHistory.lastReplies[memberID]
    }

    /// Newest member reply per thread.
    private var latestReplySeq: [String: Int] { roomHistory.latestReplySeq }

    private func insertMention(_ handle: String) {
        let separator = draft.isEmpty || draft.hasSuffix(" ") || draft.hasSuffix("\n") ? "" : " "
        draft += separator + "@\(handle) "
        pendingCaret = (draft as NSString).length
        isEditorFocused = true
    }

    /// Opens a row's thread and scrolls it into view with a brief highlight.
    private func jump(to eventID: String) {
        guard let event = allEvents.first(where: { $0.id == eventID }) else { return }
        let target = event.threadID ?? GroupChatStore.mainThreadID
        closedThreads.remove(target)
        thread = target
        scrollPresentation.isAtBottom = false
        scrollTarget = eventID
    }

    /// A banner click asked for a row; honored once it has loaded.
    private func honorFocusRequest() {
        guard let eventID = store.focusRequests[roomID], allEvents.contains(where: { $0.id == eventID }) else { return }
        _ = store.consumeFocus(roomID)
        jump(to: eventID)
    }

    /// A new member reply lands: smile on its row, hop its header face.
    private func noteNewRows() {
        // Not loaded yet: the first page is history, not news.
        guard store.events[roomID] != nil else { return }
        let newest = allEvents.last?.seq ?? 0
        defer {
            seqMark = (roomID, newest)
            threadSeen[thread] = latestReplySeq[thread] ?? threadSeen[thread]
        }
        guard let mark = seqMark, mark.room == roomID else {
            threadSeen = latestReplySeq
            return
        }
        guard newest > mark.seq else { return }
        let arrivals = allEvents.reversed().prefix { $0.seq > mark.seq }
        if !scrollPresentation.isAtBottom {
            scrollPresentation.unseenMessageCount += arrivals.count {
                guard case .member = $0.kind else { return false }
                return ($0.threadID ?? GroupChatStore.mainThreadID) == thread
                    && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
        guard
            let landed = arrivals.first(where: { if case .member = $0.kind { true } else { false } }),
            case .member(let memberID) = landed.kind
        else { return }
        landedEventID = landed.id
        landedMemberID = memberID
        bounces[memberID, default: 0] += 1
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            if landedEventID == landed.id {
                landedEventID = nil
                landedMemberID = nil
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if threads.count > 1 || !newThreads.isEmpty { threadBar }
            transcript
            ForEach(store.approvals[roomID] ?? [], id: \.requestID) { approval in
                approvalBanner(approval)
            }
            ForEach(store.retries[roomID] ?? [], id: \.self) { action in
                banner(
                    icon: .warning,
                    text:
                        "A member's turn was interrupted and its result is unknown. Retrying may repeat work it already did."
                ) {
                    DockAsyncButton("Retry") { await store.retry(action, in: roomID) }
                        .buttonStyle(.dockPrimary)
                }
            }
            if store.blockedRooms.contains(roomID), (store.retries[roomID] ?? []).isEmpty {
                banner(icon: .pause, text: "The room is paused while Hermes settles a stopped or interrupted turn.") {
                    EmptyView()
                }
            }
            composer
        }
        .background(Color.dockCanvas)
        .onChange(of: roomID) {
            thread = GroupChatStore.mainThreadID
            newThreads = []
            closedThreads = []
            landedEventID = nil
            landedMemberID = nil
        }
        .onChange(of: allEvents.last?.seq, initial: true) {
            noteNewRows()
            honorFocusRequest()
        }
        .onChange(of: allEvents.first?.seq) { honorFocusRequest() }
        .onChange(of: thread) { threadSeen[thread] = latestReplySeq[thread] ?? threadSeen[thread] }
        .onChange(of: store.focusRequests[roomID], initial: true) { honorFocusRequest() }
        .onChange(of: store.events[roomID] == nil) { noteNewRows() }
        .onChange(of: room == nil) { _, gone in if gone, store.isAvailable { onDisbanded() } }
        .task(id: hostVisible ? PollScope(store: ObjectIdentifier(store), roomID: roomID) : nil) {
            guard hostVisible else { return }
            await store.watchRoom(roomID)
        }
        .dockSheet(item: $previewImage) { ChatImagePreviewModal(image: $0.image) }
        .sheet(isPresented: $isEditing) {
            if let room { EditGroupChatSheet(store: store, botMode: botMode, room: room) }
        }
        .confirmationDialog("Disband \(room?.name ?? "this group")?", isPresented: $isConfirmingDisband) {
            Button("Disband", role: .destructive) {
                Task {
                    await store.disband(roomID)
                    if store.rooms.contains(where: { $0.id == roomID }) == false { onDisbanded() }
                }
            }
        } message: {
            Text("This stops any running turns and permanently removes the room.")
        }
    }

    private var header: some View {
        toolbar(AnyView(headerIdentity), AnyView(headerActions))
    }

    /// The room's name with its members, where a bot chat shows the bot.
    private var headerIdentity: some View {
        HStack(spacing: 8) {
            memberAvatars
            Text(room?.name ?? "Group Chat")
                .dockFont(.navigation, weight: .semibold)
                .foregroundStyle(Color.dockPrimaryText)
                .lineLimit(1)
                .layoutPriority(1)
            ViewThatFits(in: .horizontal) {
                Text(headerSubtitle).fixedSize(horizontal: true, vertical: false)
                if !thinkingMembers.isEmpty {
                    Text("Replying").fixedSize(horizontal: true, vertical: false)
                }
                Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            }
            .dockFont(.metadata)
            .foregroundStyle(Color.dockMetadataText)
            .lineLimit(1)
            if store.pendingRooms.contains(roomID) {
                DockLoadingIndicator().controlSize(.mini).accessibilityLabel("Updating group")
            }
        }
        .dockPadding(.horizontal, 8)
    }

    private var headerActions: some View {
        HStack(spacing: 4) {
            DockMenu {
                Button("New thread", icon: .plus) { startThread() }
                if threads.count > 1 {
                    DockMenu("Recent threads", icon: .chats) {
                        ForEach(recentThreads, id: \.id) { item in
                            Button {
                                thread = item.id
                            } label: {
                                Label(item.label, icon: .chatCircle)
                            }
                        }
                    }
                }
                if let onPopOut { Button("Pop out conversation", icon: .arrowSquareOut, action: onPopOut) }
                Button("Edit Group…", icon: .pencilSimple) { isEditing = true }
                Button("Disband…", icon: .trash, role: .destructive) { isConfirmingDisband = true }
            } label: {
                DockIcon(.dotsThree, size: DockLayout.toolbarIconSize, color: Color.dockSecondaryText)
                    .frame(width: DockLayout.iconControlSize, height: DockLayout.iconControlSize)
                    .contentShape(Rectangle())
            }
            .fixedSize()
            .help("Group actions")
        }
    }

    private var headerSubtitle: String {
        guard let room else { return "" }
        guard store.isAvailable else { return "Group driver unavailable" }
        let thinking = thinkingMembers.map(\.displayName)
        if !thinking.isEmpty {
            return
                "\(ListFormatter.localizedString(byJoining: thinking)) \(thinking.count == 1 ? "is" : "are") replying"
        }
        return "\(room.members.count) members"
    }

    /// Spaced member faces beside the title. Each shows what its member is doing
    /// anywhere in the room, perks up when a draft would reach it, hops when its
    /// reply lands, and dozes once the room has been quiet a while.
    private var memberAvatars: some View {
        // A minute tick is enough to fall asleep on time; faces animate on their own clocks.
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let presence = self.presence
            let labels = stateLabels(presence)
            let members = room?.members ?? []
            let attentive = GroupMentionTargets.attentive(draft: draft, members: members, driver: driver)
            let dozing = GroupRoomQuiet.isDozing(
                lastActivity: allEvents.last?.createdAt, working: isWorking, draft: draft, now: context.date)
            HStack(spacing: DockSpacing.micro) {
                ForEach(members, id: \.memberID) { member in
                    let (bot, image) = botInfo(member)
                    let live = presence[member.memberID]?.presence ?? .idle
                    let mood: BotMood? =
                        if live.isActive {
                            live.mood
                        } else if landedMemberID == member.memberID {
                            .happy
                        } else if attentive.contains(member.memberID) {
                            .listening
                        } else if live == .offline {
                            .offline
                        } else if dozing {
                            .sleepy
                        } else {
                            nil
                        }
                    GroupHeaderFace(
                        member: member, bot: bot, imageData: image, mood: mood, bounce: bounces[member.memberID] ?? 0,
                        state: labels[member.memberID], lastReply: lastReply(of: member.memberID),
                        onMention: { insertMention(member.handle) },
                        onMessage: bot.flatMap { bot in
                            guard let onOpenBot, !member.isRemote else { return nil }
                            return { onOpenBot(bot) }
                        },
                        onJump: jump(to:))
                }
            }
            .animation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.3), value: attentive)
        }
    }

    private var threadBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                let working = GroupPresence.threads(activity: store.memberActivity[roomID])
                let latest = latestReplySeq
                ForEach(threads, id: \.id) { item in
                    GroupThreadChip(
                        title: item.title, isSelected: item.id == thread,
                        faces: item.id == thread ? [] : (working[item.id] ?? []).compactMap { room?.member($0) },
                        unread: item.id != thread && (latest[item.id] ?? 0) > (threadSeen[item.id] ?? 0),
                        bot: botInfo,
                        onClose: item.id == GroupChatStore.mainThreadID ? nil : { closeThread(item.id) }
                    ) { thread = item.id }
                }
                Button {
                    startThread()
                } label: {
                    DockIcon(.plus, size: 12, color: Color.dockSecondaryText).frame(width: 24, height: 24)
                }
                .buttonStyle(.dockHover)
                .help("New thread — members only see messages in the same thread")
            }
            .dockPadding(.horizontal, 20)
            .dockPadding(.vertical, 8)
        }
        .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: DockLayout.hairline) }
    }

    private func closeThread(_ id: String) {
        closedThreads.insert(id)
        newThreads.removeAll { $0 == id }
        if thread == id { thread = GroupChatStore.mainThreadID }
    }

    private func startThread() {
        let id = "t-" + UUID().uuidString.prefix(8).lowercased()
        newThreads.append(id)
        thread = id
        isEditorFocused = true
    }

    private var transcript: some View {
        let rows = displayRows
        let requestedEvent = scrollTarget
        return ScrollViewReader { proxy in
            ScrollView {
                // Keep each event and its receipts together as one lazy row. The stable
                // tail anchor below remains reachable before older Markdown is measured.
                LazyVStack(alignment: .leading, spacing: 14) {
                    if rows.isEmpty, store.events[roomID] != nil {
                        GroupWelcome(members: room?.members ?? [], bot: botInfo, onMention: insertMention)
                    }
                    if (store.earliestLoadedSeq[roomID] ?? 0) > 0 {
                        DockAsyncButton("Load earlier messages") { await store.loadEarlier(roomID) }
                            .buttonStyle(.dockCompact)
                            .dockFont(.metadata)
                            .foregroundStyle(Color.dockAccent)
                            .frame(maxWidth: .infinity)
                    }
                    let history = selectedHistory
                    let replying = Set(thinkingMembers.map(\.memberID))
                    ForEach(rows) { event in
                        VStack(alignment: .leading, spacing: 8) {
                            row(event)
                            if let seen = history.receipts[event.id]?.compactMap({
                                replying.contains($0) ? nil : room?.member($0)
                            }), !seen.isEmpty {
                                GroupReadReceiptRow(members: seen, bot: botInfo)
                            }
                            ForEach(history.footers[event.id] ?? [], id: \.discussionID) { summary in
                                roundFooter(summary)
                            }
                        }
                        .background {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.dockAccentMuted)
                                .dockPadding(-6)
                                .opacity(highlightedEventID == event.id ? 1 : 0)
                                .dockHighlight(highlightedEventID == event.id)
                        }
                        .transition(DockMotion.reveal(from: .bottom, reduceMotion: reduceMotion))
                        .id(event.id)
                    }
                    replyStage
                    // Include the bottom inset in the tail anchor.
                    Color.clear.frame(height: 1).dockPadding(.bottom, 12).id("bottom")
                }
                .dockPadding(.horizontal, metrics.contentInset)
                .dockPadding(.top, 12)
                .frame(maxWidth: metrics.readingWidth)
                .frame(maxWidth: .infinity)
                .background {
                    ConversationScrollEventObserver(
                        controller: scrollController,
                        onScroll: { geometry, delta in
                            if delta > 0, geometry.distanceToBottom <= ConversationScrollMetrics.pastEndTolerance {
                                scrollPresentation.updatePosition(geometry, isLiveTail: true)
                            }
                        },
                        onScrollSettled: { scrollPresentation.updatePosition($0, isLiveTail: true) },
                        onScrollAwayFromBottom: { scrollPresentation.isAtBottom = false },
                        onContentResize: {
                            DispatchQueue.main.async {
                                if scrollPresentation.isAtBottom, scrollTarget == nil,
                                    let geometry = scrollController.geometry, geometry.distanceToBottom > 0.5
                                {
                                    scrollController.scrollToBottom()
                                }
                            }
                        }
                    )
                }
            }
            .defaultScrollAnchor(.bottom)
            .animation(
                DockMotion.animation(reduceMotion: reduceMotion, duration: 0.25),
                // A room's history loads in bulk; animating it would leave the
                // scroll short of the bottom while rows are still moving.
                value: rows.count == settledEventCount + 1 ? rows.last?.id : nil
            )
            .onChange(of: rows.count, initial: true) {
                // The first clip measurement can precede the initial history page.
                let opening = settledEventCount == 0 && !rows.isEmpty
                settledEventCount = rows.count
                guard scrollTarget == nil else { return }
                if opening { scrollPresentation.reset() }
                if scrollPresentation.isAtBottom { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: [roomID, thread]) {
                scrollPresentation.reset()
                if scrollTarget == nil {
                    proxy.scrollTo("bottom", anchor: .bottom)
                } else {
                    scrollPresentation.isAtBottom = false
                }
            }
            .task(id: requestedEvent) {
                guard let target = requestedEvent else { return }
                // Let the new thread or prepended page commit before resolving its lazy row.
                do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                guard scrollTarget == target else { return }
                proxy.scrollTo(target, anchor: .center)
                highlightedEventID = target
                scrollTarget = nil
            }
            .task(id: highlightedEventID) {
                guard let highlightedEventID else { return }
                do { try await Task.sleep(for: .seconds(1.4)) } catch { return }
                if self.highlightedEventID == highlightedEventID { self.highlightedEventID = nil }
            }
            .overlay(alignment: .bottom) {
                ConversationLatestMessageControl(
                    presentation: scrollPresentation, isWorking: !thinkingMembers.isEmpty
                ) {
                    scrollTarget = nil
                    scrollPresentation.reset()
                    withAnimation(DockMotion.scroll(reduceMotion: reduceMotion)) {
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ event: GroupRoomEvent) -> some View {
        switch event.kind {
        case .user:
            let generation = store.bindingGeneration
            HStack {
                Spacer(minLength: 40)
                let split = ReplyQuote.split(GenerativeUIIntegration.displayUserText(event.text))
                // Loaded images sit above the bubble like the main chat; the rest stay named rows.
                let loadedImages = store.attachmentImages[roomID] ?? [:]
                let images = event.attachments.compactMap { loadedImages[$0.id] }
                let files = event.attachments.filter { loadedImages[$0.id] == nil }
                VStack(alignment: .trailing, spacing: 4) {
                    UserMessageImages(
                        images: images,
                        cacheKey: { "group:\(event.id):\($0):\(images.count)" },
                        onPreview: { previewImage = ChatImagePreview(image: $0) }
                    )
                    if !event.text.isEmpty || !files.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            DockChipFlow(spacing: 6, hugsContent: true) {
                                ForEach(files) { file in
                                    UserMessageAttachmentRow(
                                        name: file.name, url: store.localAttachmentURLs[roomID + ":" + file.id])
                                }
                            }
                            if let quote = split?.quote { ReplyQuoteChip(quote: quote, showsAuthor: false) }
                            // Same type as the main chat's bubble, so it follows the text-size setting.
                            if !event.text.isEmpty {
                                let body = split?.body ?? GenerativeUIIntegration.displayUserText(event.text)
                                Text.withFileIcons(
                                    AttributedString(body),
                                    iconSize: DockWorkspaceScale.points(13, scale: workspaceScale)
                                )
                                .dockFont(.conversation)
                                .textSelection(.enabled)
                            }
                        }
                        .userMessageBubble()
                    }
                    HStack(spacing: 0) {
                        Text(
                            store.outgoingDelivery(for: event.id, in: roomID)?.label
                                ?? event.createdAt.formatted(date: .abbreviated, time: .shortened)
                        )
                        .dockFont(.machineMetadata)
                        .foregroundStyle(
                            store.outgoingDelivery(for: event.id, in: roomID) == .failed
                                ? Color.dockDestructive : Color.dockMetadataText)
                        DockCopyButton(
                            GenerativeUIIntegration.displayUserText(event.text), accessibilityLabel: "Copy message",
                            presentation: .icon, iconSize: 12
                        )
                        .buttonStyle(MessageActionButtonStyle(width: 28))
                    }
                    .dockPadding(.horizontal, 4)
                }
                .frame(maxWidth: metrics.userMessageWidthFraction * metrics.readingWidth, alignment: .trailing)
                .task(
                    id: hostVisible && store.events[roomID] != nil && !event.attachments.isEmpty
                        ? "\(generation):\(roomID):\(event.id):\(store.outgoingDelivery(for: event.id, in: roomID) != nil)"
                        : nil
                ) {
                    guard hostVisible, store.events[roomID] != nil, !event.attachments.isEmpty,
                        store.outgoingDelivery(for: event.id, in: roomID) == nil
                    else { return }
                    await store.loadImages(event.attachments, event: event.id, in: roomID, generation: generation)
                }
            }
        case .member(let memberID):
            let member = room?.member(memberID)
            HStack(alignment: .top, spacing: 10) {
                avatar(for: member, mood: landedEventID == event.id ? .done : nil)
                    .scaleEffect(
                        landedEventID == event.id && DockMotion.isEnabled(reduceMotion: reduceMotion) ? 1.08 : 1
                    )
                    .animation(.spring(duration: 0.35, bounce: 0.45), value: landedEventID == event.id)
                VStack(alignment: .leading, spacing: 4) {
                    Text(member?.displayName ?? memberID)
                        .dockFont(.body, weight: .semibold)
                        .foregroundStyle(Color.dockSecondaryText)
                    let turn = store.turn(for: event, in: roomID)
                    let tools = turn?.tools ?? []
                    if !tools.isEmpty {
                        TurnActivityView(
                            activity: tools, runningSince: nil, duration: selectedHistory.durations[event.id])
                    }
                    let deliveryTools = turn?.matchesDelivery(event.text) == true ? tools : []
                    ConversationReplyBody(
                        segments: ChatMediaSegment.prepared(
                            cacheKey: "room:\(roomID):\(event.seq):\(event.id)", text: event.text,
                            activity: deliveryTools
                        ),
                        changes: ConversationChangeSummary.files(in: deliveryTools),
                        onImagePreview: { previewImage = ChatImagePreview(image: $0) }
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.chatSharesMacFiles, gatewaySharesMacFiles && member?.isRemote == false)
                    .environment(\.sessionPreviewWorkspace, nil)
                    replyActions(for: event, author: member?.displayName ?? memberID)
                }
            }
        case .failed(let memberID):
            HStack(spacing: 8) {
                if let member = memberID.flatMap({ room?.member($0) }) {
                    let (bot, image) = botInfo(member)
                    GroupMemberFace(member: member, bot: bot, imageData: image, size: 20, mood: .failed)
                } else {
                    DockIcon(.warning, size: 14, color: Color.dockWarning)
                }
                Text("\(memberID.flatMap { room?.member($0)?.displayName } ?? "A member"): \(event.text)")
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockWarning)
            }
        case .notice:
            Text(event.text)
                .dockFont(.metadata)
                .foregroundStyle(Color.dockMetadataText)
                .frame(maxWidth: .infinity)
        case .started:
            EmptyView()
        }
    }

    /// Copy / read aloud / timestamp under a member reply, matching the single-chat row.
    private func replyActions(for event: GroupRoomEvent, author: String) -> some View {
        let isSpeaking = voiceOutput.isSpeaking && speakingEventID == event.id
        return HStack(spacing: 0) {
            DockCopyButton(
                GenerativeUIIntegration.plainText(event.text), accessibilityLabel: "Copy message", presentation: .icon,
                iconSize: 12
            )
            .buttonStyle(MessageActionButtonStyle(width: 28))
            Button {
                if isSpeaking {
                    voiceOutput.stop()
                } else {
                    speakingEventID = event.id
                    voiceOutput.speak(messageID: UUID(), text: event.text)
                }
            } label: {
                DockIcon(
                    isSpeaking ? .stop : .speakerHigh, size: 12, color: isSpeaking ? .dockAccent : .dockSecondaryText)
            }
            .buttonStyle(MessageActionButtonStyle(width: 28))
            .help(isSpeaking ? "Stop reading aloud" : "Read message aloud")
            .accessibilityLabel(isSpeaking ? "Stop reading aloud" : "Read message aloud")
            .dockToggleIndicator(isSpeaking)
            Button {
                replyQuote = ReplyQuote(author: author, text: event.text)
                isEditorFocused = true
            } label: {
                DockIcon(.arrowBendUpLeft, size: 12, color: .dockSecondaryText)
            }
            .buttonStyle(MessageActionButtonStyle(width: 28))
            .help("Reply to this message").accessibilityLabel("Reply to this message")
            Rectangle().fill(Color.dockBorderLight).frame(width: 1, height: 12).dockPadding(.horizontal, 6)
            Text(event.createdAt.formatted(date: .abbreviated, time: .shortened))
                .dockFont(.machineMetadata)
                .foregroundStyle(Color.dockMetadataText)
        }
    }

    private func canContinue(_ summary: GroupRoundSummary) -> Bool {
        store.supportsContinue
            && summary.canContinue(signals: roomSignals, events: allEvents, maxContinues: driver?.maxContinues)
    }

    private func roundFooter(_ summary: GroupRoundSummary) -> some View {
        GroupRoundFooter(
            summary: summary, passed: summary.passed.compactMap { room?.member($0) }, bot: botInfo,
            onContinue: canContinue(summary) && !isWorking
                ? { await store.continueDiscussion(summary.discussionID, in: roomID) } : nil)
    }

    /// Who is answering in this thread: live faces, what they are doing, and who goes next.
    @ViewBuilder
    private var replyStage: some View {
        let activity = store.memberActivity[roomID]
        let stalled = store.stalledMembers[roomID] ?? []
        let waiting = Set((store.approvals[roomID] ?? []).map(\.memberID))
        let writing = thinkingMembers
        let writingIDs = Set(writing.map(\.memberID))
        let queued = GroupPresence.queued(activity: activity, thread: thread)
            .filter { !writingIDs.contains($0) }.compactMap { room?.member($0) }
        if !writing.isEmpty || !queued.isEmpty {
            let rows = activity ?? []
            let faces = writing.map { member in
                let row = rows.first { $0.memberID == member.memberID && $0.isReplying }
                let mood: BotMood =
                    waiting.contains(member.memberID)
                    ? .approval
                    : stalled.contains(member.memberID) ? .sleepy : row?.tool == nil ? .thinking : .tool
                return GroupReplyStage.Face(member: member, mood: mood)
            }
            let quiet = writing.filter { stalled.contains($0.memberID) }
            GroupReplyStage(
                replying: faces,
                queued: queued.map { GroupReplyStage.Face(member: $0, mood: .queued) },
                title: GroupReplying.stageTitle(
                    replying: writing.map(\.displayName), stalled: quiet.map(\.displayName),
                    queued: queued.map(\.displayName)),
                detail: stageDetail(writing: writing, rows: rows, stalled: !quiet.isEmpty),
                onStop: quiet.isEmpty ? nil : { await store.stop(roomID) },
                bot: botInfo,
                onTapFace: { id in if let reply = lastReply(of: id) { jump(to: reply.id) } }
            )
            .transition(.opacity.combined(with: .offset(y: 6)))
        }
    }

    /// "↳ replying to Ada · Using terminal · Round 2 of 3", or the lead's handoff.
    private func stageDetail(writing: [GroupRoom.Member], rows: [GroupMemberActivity], stalled: Bool) -> String? {
        if stalled { return "No progress for \(Int(GroupMemberActivity.stallInterval / 60)) minutes" }
        var parts: [String] = []
        let names: (String) -> String = { room?.member($0)?.displayName ?? $0 }
        let live = writing.compactMap { member in rows.first { $0.memberID == member.memberID && $0.isReplying } }
        let round = live.compactMap(\.roundIndex).max()
        if let first = live.first,
            let target = GroupReacting.target(of: first.memberID, round: first.roundIndex, events: events)
        {
            parts.append("↳ replying to \(names(target))")
        } else if let handoff = GroupHandoff.line(signals: roomSignals, events: events, thread: thread, names: names) {
            parts.append(handoff.text)
        }
        if live.count == 1, let tool = live[0].tool { parts.append("Using \(tool)") }
        if let round, round > 0, let cap = driver?.maxRounds, cap > 1 {
            parts.append("Round \(min(round + 1, cap)) of \(cap)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func banner<Actions: View>(icon: Ph, text: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 10) {
            DockIcon(icon).foregroundStyle(Color.dockWarning)
            Text(text).dockFont(.metadata)
            Spacer()
            actions()
        }
        .dockPadding(12)
        .dockWell(radius: 10)
        .dockPadding(.horizontal, metrics.composerInset)
        .dockPadding(.top, 8)
        .frame(maxWidth: metrics.composerMaxWidth)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func avatar(for member: GroupRoom.Member?, size: CGFloat = 32, mood: BotMood? = nil) -> some View {
        if let member, let bot = botInfo(member).0 {
            BotAvatarView(bot: bot, imageData: botMode.avatarImages[bot.id], size: size, mood: mood, orbits: false)
        } else {
            let side = DockWorkspaceScale.points(size, scale: workspaceScale)
            Circle().fill(Color.dockSurface4).frame(width: side, height: side)
        }
    }

    private func approvalBanner(_ approval: GroupRoomApproval) -> some View {
        HStack(spacing: 10) {
            Text("\(room?.member(approval.memberID)?.displayName ?? approval.memberID) wants to run:")
                .dockFont(.metadata, weight: .semibold)
            Text(approval.summary)
                .dockFont(.machineMetadata)
                .lineLimit(2)
            Spacer()
            Button("Deny") { Task { await store.respond(to: approval, in: roomID, approve: false) } }
                .disabled(store.pendingRooms.contains(roomID))
            Button {
                Task { await store.respond(to: approval, in: roomID, approve: true) }
            } label: {
                DockActionLabel(
                    title: "Allow once", pendingTitle: "Responding…", isPending: store.pendingRooms.contains(roomID))
            }
            .disabled(store.pendingRooms.contains(roomID))
            .buttonStyle(.dockPrimary)
        }
        .dockPadding(12)
        .dockWell(radius: 10)
        .dockPadding(.horizontal, metrics.composerInset)
        .dockPadding(.top, 8)
        .frame(maxWidth: metrics.composerMaxWidth)
        .frame(maxWidth: .infinity)
    }

    private var mentionToken: String? { ComposerMentionPresentation.activeToken(in: draft) }

    /// Room members (plus @all) matching the trailing `@token`, by handle or name.
    private var mentionItems: [ComposerCompletionItem] {
        guard let token = mentionToken, token != dismissedMentionToken, let room else { return [] }
        let query = token.dropFirst().lowercased()
        let presence = self.presence
        let labels = stateLabels(presence)
        let rows =
            room.members.map { member in
                let live = presence[member.memberID]?.presence ?? .idle
                return ComposerCompletionItem(
                    text: "@\(member.handle)", display: "@\(member.handle)",
                    meta: labels[member.memberID] ?? memberDescription(member), group: "Members",
                    bot: botInfo(member).0, mood: live == .idle ? nil : live.mood)
            } + [ComposerCompletionItem(text: "@all", display: "@all", meta: "Everyone", group: "Members")]
        guard !query.isEmpty else { return rows }
        let names = Dictionary(
            room.members.map { ("@\($0.handle)", $0.displayName.lowercased()) }, uniquingKeysWith: { first, _ in first }
        )
        return rows.filter {
            $0.text.dropFirst().lowercased().hasPrefix(query) || names[$0.text]?.hasPrefix(query) == true
        }
    }

    /// The bot's description (what it does), like the main composer; the handle already names it.
    private func memberDescription(_ member: GroupRoom.Member) -> String {
        let bot = member.isRemote ? nil : botMode.botsByID[member.profile]
        let text = bot?.description?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text! : member.isRemote ? "On another gateway" : bot?.title ?? ""
    }

    private func acceptMention(_ item: ComposerCompletionItem) {
        guard let token = mentionToken else { return }
        draft = String(draft.dropLast(token.count)) + item.text + " "
        pendingCaret = (draft as NSString).length
    }

    /// The popover owns ↑↓, ↩/⇥ and esc while it shows rows.
    private func handleMentionKey(_ key: ComposerCompletionKey) -> Bool {
        let items = mentionItems
        guard !items.isEmpty else { return false }
        switch key {
        case .up: mentionIndex = (mentionIndex - 1 + items.count) % items.count
        case .down: mentionIndex = (mentionIndex + 1) % items.count
        case .escape: dismissedMentionToken = mentionToken
        case .tab, .enter: acceptMention(items[min(mentionIndex, items.count - 1)])
        }
        return true
    }

    private var canSend: Bool {
        store.isAvailable && uploadingCount == 0
            && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }

    private var followUpRequest: ComposerFollowUp.Request? {
        guard followUpSuggestionsEnabled, hostVisible, store.isAvailable, draft.isEmpty,
            replyQuote == nil, attachments.isEmpty, uploadingCount == 0, !isWorking,
            !store.pendingRooms.contains(roomID), !store.sendingRooms.contains(roomID),
            store.composerDrafts[roomID]?.submitting != true, store.roomRunStatus[roomID] != true,
            store.approvals[roomID]?.isEmpty != false,
            let context = ComposerFollowUp.groupContext(in: events, thread: thread)
        else { return nil }
        return .init(
            owner: .group(
                store: ObjectIdentifier(store), generation: store.bindingGeneration, room: roomID, thread: thread),
            context: context)
    }

    private var composer: some View {
        let request = followUpRequest
        let suggestion = followUp?.request == request ? followUp : nil
        let items = mentionItems
        return VStack(spacing: 6) {
            if let token = mentionToken, !items.isEmpty {
                ComposerCompletionPopover(
                    trigger: .mention(token),
                    items: items,
                    selectedIndex: min(mentionIndex, items.count - 1),
                    avatarImages: botMode.avatarImages,
                    onSelect: acceptMention
                )
            }
            // The main chat's editor, card, tray and column; rooms have no model or voice controls.
            VStack(spacing: 0) {
                if let quote = replyQuote {
                    ReplyQuoteChip(quote: quote) { replyQuote = nil }
                        .dockPadding(.horizontal, 12)
                        .dockPadding(.vertical, 6)
                }
                VStack(spacing: 6) {
                    ZStack(alignment: .topLeading) {
                        ComposerInputEditor(
                            text: Binding(get: { draft }, set: { draft = $0 }),
                            isFocused: isEditorFocused,
                            onSubmit: send,
                            onCompletionKey: handleMentionKey,
                            onFollowUpSuggestion: {
                                guard let suggestion, suggestion.request == followUpRequest else { return nil }
                                return suggestion.text
                            },
                            // Dropped or pasted file URLs upload like the picker's.
                            onDropFiles: { urls in
                                if store.supportsAttachments {
                                    upload(urls)
                                } else {
                                    store.errorMessage = "This gateway does not support group file attachments."
                                }
                            },
                            onPaste: {
                                GroupChatAttachmentUpload.paste(
                                    from: .general, supportsAttachments: store.supportsAttachments,
                                    upload: { upload([$0]) }, report: { store.errorMessage = $0 })
                            },
                            onFocusChanged: { isEditorFocused = $0 },
                            onCaretMoved: { _, _ in },
                            takePendingCaret: {
                                defer { pendingCaret = nil }
                                return pendingCaret
                            },
                            onTextChanged: { _, _ in mentionIndex = 0 },
                            onTextReplaced: { _, _ in
                                store.composerDrafts[roomID, default: GroupComposerDraft()].textRevision = UUID()
                            },
                            onContentHeightChanged: { editorHeight = ComposerLayout.height(for: $0) }
                        )
                        .frame(height: draft.isEmpty ? ComposerLayout.minHeight : editorHeight)
                        .frame(maxWidth: .infinity)
                        if draft.isEmpty {
                            ComposerFollowUpPlaceholder(
                                placeholder: "Message the group — @ to mention a member", suggestion: suggestion?.text
                            )
                            .dockPadding(.leading, 16)
                            .allowsHitTesting(false)
                        }
                    }
                    .dockPadding(.top, 4)
                    .frame(maxWidth: .infinity)
                    .clipped()
                    if !attachments.isEmpty || uploadingCount > 0 {
                        attachmentChips
                    }
                    composerControls
                        .composerToolbarInsets()
                }
                .composerCard(isFocused: isEditorFocused)
            }
            .composerTray()
            ComposerFolderBarSlot()
        }
        .composerColumn(metrics)
        .task(id: request) {
            guard let request, followUp?.request != request else { return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, followUpRequest == request,
                let text = await OnDeviceAssist.suggestFollowUp(request.context),
                !Task.isCancelled, followUpRequest == request,
                store.followUpHistory.shouldOffer(text, for: request)
            else { return }
            followUp = .init(request: request, text: text)
        }
        .fileImporter(
            isPresented: $showingFilePicker,
            allowedContentTypes: attachmentPicker.allowedContentTypes,
            allowsMultipleSelection: true
        ) { result in
            Self.handleAttachmentSelection(result, upload: upload) { store.errorMessage = $0 }
        }
    }

    static func handleAttachmentSelection(
        _ result: Result<[URL], Error>, upload: ([URL]) -> Void, report: (String?) -> Void
    ) {
        switch result {
        case .success(let urls): upload(urls)
        case .failure(let error): report(AttachmentPopoverPresentation.importerErrorMessage(error))
        }
    }

    private var attachmentChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(attachments) { file in
                    HStack(spacing: 7) {
                        DockIcon(file.kind == "image" ? .image : .fileText)
                            .foregroundStyle(Color.dockAccent)
                        Text(file.name)
                            .dockFont(.metadata, weight: .medium)
                            .foregroundStyle(Color.dockPrimaryText)
                            .lineLimit(1)
                        Button {
                            attachments.removeAll { $0.id == file.id }
                        } label: {
                            DockIcon(.x)
                                .dockFont(.compactStatus, weight: .bold)
                                .foregroundStyle(Color.dockSecondaryText)
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.dockHover)
                        .help("Remove \(file.name)")
                        .accessibilityLabel("Remove \(file.name)")
                    }
                    .dockPadding(.horizontal, 8)
                    .dockPadding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous)
                            .dockSurfaceFill(Color.dockSurface)
                    )
                }
                if uploadingCount > 0 { DockLoadingIndicator().controlSize(.small).help("Uploading") }
            }
        }
    }

    private func upload(_ urls: [URL]) {
        upload(urls.map { .file($0) })
    }

    private func upload(_ sources: [GroupChatAttachmentUpload.Source]) {
        isEditorFocused = true
        for source in sources {
            store.composerDrafts[roomID, default: GroupComposerDraft()].uploadingCount += 1
            let generation = store.bindingGeneration
            Task {
                defer {
                    if generation == store.bindingGeneration {
                        store.composerDrafts[roomID, default: GroupComposerDraft()].uploadingCount -= 1
                    }
                }
                do {
                    let attachment = try await store.uploadAttachment(source, to: roomID)
                    guard generation == store.bindingGeneration else { return }
                    attachments.append(attachment)
                } catch {
                    guard generation == store.bindingGeneration else { return }
                    store.errorMessage =
                        "Couldn't attach \(source.name): \(HermesDiagnosticsService.safeSummary(error.localizedDescription))"
                }
            }
        }
    }

    private var composerControls: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(alignment: .center, spacing: 6) { insertControls }
            Spacer()
            if let quotaControl {
                ChatQuotaChip(control: quotaControl, openQuota: ConversationWindowStore.shared.showQuota)
            }
            sendButton
        }
    }

    private var insertControls: some View {
        Group {
            Button {
                showingInsertPopover = true
            } label: {
                ComposerControlLabel(icon: .plus)
            }
            .buttonStyle(.dockHover)
            .help(store.supportsAttachments ? "Attach files or insert a snippet" : "Insert a snippet")
            .accessibilityLabel(store.supportsAttachments ? "Attach files or insert a snippet" : "Insert a snippet")
            .dockPopover(isPresented: $showingInsertPopover, arrowEdge: .bottom) {
                AttachmentPopover(
                    pasteImageAvailable: false,
                    onSelect: { action in
                        showingInsertPopover = false
                        attachmentPicker = action == .images ? .images : .files
                        showingFilePicker = true
                    },
                    onSelectSnippet: {
                        draft = AttachmentPopoverPresentation.insertingSnippet($0, into: draft)
                        showingInsertPopover = false
                    },
                    actions: store.supportsAttachments ? [.files, .images, .promptSnippets] : [.promptSnippets],
                    fileActionTitle: "Attach File"
                )
            }
            Button {
                draft += (draft.isEmpty || draft.hasSuffix(" ") ? "@" : " @")
                pendingCaret = (draft as NSString).length
                isEditorFocused = true
            } label: {
                ComposerControlLabel(icon: .at)
            }
            .buttonStyle(.dockHover)
            .help("Mention a member")
        }
    }

    private var sendButton: some View {
        let canStop = store.isAvailable && (isWorking || store.sendingRooms.contains(roomID))
        return Button(action: canStop ? { Task { await store.stop(roomID) } } : send) {
            ComposerSubmitLabel(isEnabled: !canStop && canSend, isFullscreen: metrics == .resolve(isFullscreen: true)) {
                if store.pendingRooms.contains(roomID) && !canStop {
                    DockLoadingIndicator().controlSize(.small)
                } else if canStop {
                    DockIcon(.stop, weight: .fill)
                        .dockFont(.compactStatus, weight: .bold)
                        .foregroundStyle(Color.dockDestructive)
                } else {
                    DockIcon(.arrowUp)
                        .dockFont(.body, weight: .semibold)
                        .foregroundStyle(canSend ? Color.dockOnAccentText : Color.dockSecondaryText.opacity(0.5))
                }
            }
        }
        .buttonStyle(.dockHover)
        .frame(width: 32, height: 32)
        .disabled(
            !canStop
                && (store.pendingRooms.contains(roomID) || store.composerDrafts[roomID]?.submitting == true || !canSend)
        )
        .help(canStop ? "Stop the room" : "Send")
    }

    private func send() {
        guard canSend else { return }
        store.submitDraft(in: roomID, thread: thread)
    }
}
