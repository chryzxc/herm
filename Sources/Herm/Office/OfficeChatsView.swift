import SwiftUI

/// Index loaded history only when Hermes publishes a new inventory. Room activity,
/// disclosures and search edits reuse the same profile-scoped rows.
struct OfficeSessionIndex {
    private(set) var byBot: [String: [HermesSession]] = [:]

    init(_ sessions: [HermesSession] = []) {
        var seen = Set<ProfileScopedID>()
        for row in SessionRecentsType.conversations.matching(sessions) {
            guard let owner = row.profileID, !row.isHidden, seen.insert(row.scopedID).inserted else { continue }
            byBot[owner, default: []].append(row)
        }
    }
}

struct OfficeChatDirectory {
    struct Entry: Identifiable {
        let bot: BotSummary
        let sessions: [HermesSession]
        var id: String { bot.id }
    }

    let entries: [Entry]
    let rooms: [GroupRoom]

    init(bots: [BotSummary], index: OfficeSessionIndex, rooms: [GroupRoom], query: String) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        func matches(_ value: String) -> Bool { term.isEmpty || value.localizedCaseInsensitiveContains(term) }
        let main = SessionSidebarBotChats(bots)
        entries = bots.compactMap { bot in
            guard !bot.isHidden else { return nil }
            let named = matches(bot.name)
            let rows = index.byBot[bot.id, default: []].filter {
                main.includes($0) && (named || matches($0.displayTitle))
            }
            return named || !rows.isEmpty ? Entry(bot: bot, sessions: rows) : nil
        }
        self.rooms = rooms.filter { room in
            matches(room.name) || room.members.contains { matches($0.displayName) }
        }
    }
}

struct OfficeChatsView: View {
    let runtime: DockModel
    @ObservedObject var bots: BotModeModel
    @ObservedObject var groups: GroupChatStore
    @Binding var query: String
    @Binding var expanded: Set<String>
    let open: (OfficeChatTarget) -> Void
    @State private var index = OfficeSessionIndex()
    @State private var historyNotice: String? = "Loading sessions…"
    @State private var loadingOlder = false
    @State private var roomStatus = GatewayRoomStatus.loading

    private func receiveHistory(_ state: HermesProjectionState<[HermesSession]>) {
        switch state {
        case .ready(let rows):
            index = OfficeSessionIndex(rows)
            historyNotice = nil
        case .empty:
            index = OfficeSessionIndex()
            historyNotice = nil
        case .stale(let rows, _):
            index = OfficeSessionIndex(rows)
            historyNotice = "Showing last reported sessions"
        case .loading:
            index = OfficeSessionIndex()
            historyNotice = "Loading sessions…"
        case .failed, .unavailable:
            index = OfficeSessionIndex()
            historyNotice = "Session history unavailable"
        }
    }

    var body: some View {
        let directory = OfficeChatDirectory(
            bots: bots.bots, index: index, rooms: groups.rooms, query: query)
        VStack(spacing: 0) {
            DockSearchField(
                placeholder: "Find a bot, group or session", text: $query, accessibilityID: "office.chats.search"
            ).dockPadding(12)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    DockSectionLabel(title: "Group chats", count: directory.rooms.count).dockPadding(.horizontal, 8)
                    roomStatus.notice(empty: directory.rooms.isEmpty, searching: !query.isEmpty)
                    ForEach(directory.rooms) { room in
                        roomRow(room)
                        Divider()
                    }
                    DockSectionLabel(title: "Bots", count: directory.entries.count).dockPadding(.horizontal, 8)
                        .dockPadding(.top, 6)
                    if !runtime.isHermesConnected {
                        notice(index.byBot.isEmpty ? "Session history unavailable" : "Showing last reported sessions")
                    } else if let historyNotice {
                        notice(historyNotice)
                    }
                    if directory.entries.isEmpty {
                        notice(query.isEmpty ? "No bots reported" : "No matching bots or loaded sessions")
                    }
                    ForEach(directory.entries) { entry in
                        botRow(entry)
                        Divider()
                    }
                    if runtime.isHermesConnected && runtime.hasOlderAllBotSessions {
                        Button("Load older sessions") {
                            loadingOlder = true
                            Task {
                                await runtime.loadOlderAllBotSessions()
                                loadingOlder = false
                            }
                        }
                        .buttonStyle(.dockLink).disabled(loadingOlder)
                    }
                }
                .dockPadding(.horizontal, 10).dockPadding(.bottom, 14)
            }
        }
        .onReceive(runtime.$allBotSessionsState, perform: receiveHistory)
        .task(id: roomStatus == .offline) {
            if runtime.isHermesConnected { runtime.loadAllBotSessions() }
        }
        .modifier(
            GatewayRoomRefresh(
                source: GatewayBotListSource(
                    gatewayID: runtime.secondaryGatewaySettings?.id, name: runtime.gatewaySettings.name,
                    isLocal: runtime.sharesMacWorkspace, bots: bots, runtime: runtime),
                store: groups, status: $roomStatus))
    }

    private func isWorking(_ session: HermesSession) -> Bool {
        guard historyNotice == nil, runtime.isHermesConnected else { return false }
        return session.isWorking
    }

    private func notice(_ text: String) -> some View {
        Text(text).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).lineLimit(2)
    }

    private func roomRow(_ room: GroupRoom) -> some View {
        Button {
            if runtime.secondaryGatewaySettings == nil,
                ConversationWindowStore.shared.focus(SessionPaneDrag(room: room).destination)
            {
                return
            }
            open(.group(room.id))
        } label: {
            HStack(spacing: 9) {
                DockIcon(.users, size: 17).frame(width: 30, height: 30).dockWell()
                VStack(alignment: .leading, spacing: 3) {
                    Text(room.name).dockFont(.body, weight: .semibold).lineLimit(1)
                    notice(room.members.map(\.displayName).joined(separator: ", "))
                }
                Spacer(minLength: 0)
                if roomStatus == .ready {
                    if groups.blockedRooms.contains(room.id) || groups.approvals[room.id]?.isEmpty == false {
                        Text("Blocked").dockPill()
                    } else if groups.roomRunStatus[room.id] == true {
                        Text("Working").dockPill()
                    }
                    if let count = groups.unreadReplyCounts[room.id], count > 0 {
                        Text("\(count)").dockPill().accessibilityLabel("\(count) unread replies")
                    }
                }
                DockIcon(.caretRight, size: 12)
            }.officeRowInset()
        }.buttonStyle(.dockHover)
    }

    @ViewBuilder private func botRow(_ entry: OfficeChatDirectory.Entry) -> some View {
        let bot = entry.bot
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let visible = searching || expanded.contains(bot.id)
        HStack(spacing: 6) {
            Button {
                if let drag = SessionPaneDrag(bot: bot, gatewayID: runtime.secondaryGatewaySettings?.id),
                    ConversationWindowStore.shared.focus(drag.destination)
                {
                    return
                }
                open(.main(bot))
            } label: {
                HStack(spacing: 9) {
                    BotAvatarView(bot: bot, imageData: bots.avatarImages[bot.id], size: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(bot.name).dockFont(.body, weight: .semibold).lineLimit(1)
                        Label("Main chat", icon: .chatCircle).dockFont(.metadata)
                            .foregroundStyle(Color.dockSecondaryText)
                    }
                    Spacer(minLength: 0)
                }.officeRowInset()
            }.buttonStyle(.dockHover)
            if !entry.sessions.isEmpty && !searching {
                Button {
                    if visible { expanded.remove(bot.id) } else { expanded.insert(bot.id) }
                } label: {
                    Label("Sessions · \(entry.sessions.count)", icon: visible ? .caretDown : .caretRight)
                }.buttonStyle(.dockSecondary)
            }
        }
        if visible {
            ForEach(entry.sessions) { session in
                let working = isWorking(session)
                Button {
                    let drag = SessionPaneDrag(session: session, gatewayID: runtime.secondaryGatewaySettings?.id)
                    if !ConversationWindowStore.shared.focus(drag.destination) { open(.session(bot, session)) }
                } label: {
                    HStack {
                        DockIcon(working ? .lightning : .chatCircle, size: 13)
                        Text(session.displayTitle).dockFont(.body).lineLimit(2)
                        Spacer(minLength: 0)
                        if working {
                            Text("Working").dockPill()
                        }
                        DockIcon(.caretRight, size: 11)
                    }.frame(minHeight: 20).officeRowInset()
                }.buttonStyle(.dockHover).dockPadding(.leading, 39)
            }
        }
    }
}
