import SwiftUI

enum OfficeDeskTab: String, CaseIterable {
    case work = "Work"
    case chats = "Chats"
    case crew = "Crew"
    case kanban = "Kanban"
    case activity = "Activity"

    var icon: Ph {
        switch self {
        case .work: .lightning
        case .chats: .chats
        case .crew: .users
        case .kanban: .kanban
        case .activity: .pulse
        }
    }
}

struct OfficeDeskView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var tab: OfficeDeskTab
    @Binding var crewQuery: String
    @Binding var eventFilter: OfficeDeskEvent.Kind?
    let agents: [OfficePreviewAgentPresentation]
    let bots: [BotSummary]
    let avatarImages: [String: Data]
    let events: [OfficeDeskEvent]
    let lanes: [OfficePreviewBoardLane]
    let isKanbanCurrent: Bool
    let isOnline: Bool
    var actions = OfficeWorkActions()
    var chats: AnyView?
    var onLane: (OfficePreviewLane) -> Void = { _ in }
    var gatewayGroups: [OfficeGatewayGroup] = []
    var onGateway: (String) -> Void = { _ in }
    /// Kanban tasks that can be dragged onto a bot in the scene to assign them.
    var draggableTaskIDs: Set<String> = []
    /// The wall-board lane last clicked in the scene; the token repeats a click on the same lane.
    var focusLane: OfficePreviewLane? = nil
    var focusToken = 0
    let onFocus: (String) -> Void
    /// Moves the camera to a bot without leaving the desk, for replay.
    var onLocate: (String) -> Void = { _ in }
    var onReplay: (String) -> Void = { _ in }

    @Namespace private var tabs
    @State private var activeOnly = false
    @State private var expandedIdle: Set<String> = []
    @State private var replayIndex: Int?
    @State private var isReplaying = false

    var body: some View {
        if gatewayGroups.isEmpty { tabsView } else { gatewayRoster }
    }

    private var gatewayRoster: some View {
        let query = crewQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = gatewayGroups.compactMap { $0.filtered(query: query, activeOnly: false) }
        let working = gatewayGroups.compactMap { $0.filtered(query: query, activeOnly: true) }
        let groups = activeOnly ? working : all
        let total = all.reduce(0) { $0 + $1.agents.count }
        let activeCount = working.reduce(0) { $0 + $1.agents.count }
        return VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach([false, true], id: \.self) { active in
                    DockTabButton(
                        title: active ? "Active work · \(activeCount)" : "All agents · \(total)",
                        icon: active ? .lightning : .users, isSelected: active == activeOnly,
                        selectionNamespace: tabs, fillsWidth: true
                    ) { activeOnly = active }
                }
            }
            .dockTabTrack()
            .dockPadding([.top, .horizontal], 10)
            DockSearchField(
                placeholder: "Find a bot, gateway or task", text: $crewQuery, accessibilityID: "office.all.search"
            )
            .dockPadding(10)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if groups.isEmpty {
                        empty(
                            activeOnly ? "No matching work" : "No matching bots",
                            detail: "Try a different bot, gateway or task.", icon: .users)
                    }
                    ForEach(groups) { group in
                        gatewaySection(group, searching: !query.isEmpty)
                    }
                }
                .dockPadding(.horizontal, 10)
                .dockPadding(.bottom, 12)
            }
        }
    }

    private func gatewaySection(_ group: OfficeGatewayGroup, searching: Bool) -> some View {
        let idle = group.agents.filter { OfficeAgentStatus(agent: $0, isDataCurrent: true) == .idle }
        let expanded = searching || idle.count <= 4 || expandedIdle.contains(group.id)
        return VStack(alignment: .leading, spacing: 0) {
            DockSectionHeader(
                title: group.name, count: group.agents.count,
                style: DockThemePalette(theme: DockThemeRuntime.current), isContentHeader: true, icon: group.icon
            ) {
                DockIconButton(icon: .arrowUpRight, label: "Open \(group.name) office", size: 28) {
                    onGateway(group.id)
                }
            }
            .dockPadding(.horizontal, 4)
            .dockPadding(.vertical, 6)
            if let notice = group.notice ?? (group.agents.isEmpty ? "No agents reported" : nil) {
                Text(notice).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).dockPadding(.horizontal, 6)
            }
            ForEach(group.agents) { agent in
                let status = OfficeAgentStatus(agent: agent, isDataCurrent: true)
                if status != .idle {
                    botRow(agent, showsWork: status != .stale, group: group)
                }
            }
            if !idle.isEmpty {
                if !searching && idle.count > 4 {
                    Button {
                        if expanded { expandedIdle.remove(group.id) } else { expandedIdle.insert(group.id) }
                    } label: {
                        HStack(spacing: 6) {
                            DockIcon(expanded ? .caretDown : .caretRight, size: 11)
                            Text("Idle · \(idle.count)").dockFont(.metadata, weight: .semibold)
                            Spacer()
                            if !expanded {
                                HStack(spacing: -3) {
                                    ForEach(idle.prefix(5)) { agent in
                                        if let bot = group.bots[agent.id] {
                                            BotAvatarView(
                                                bot: bot, imageData: avatarImages[agent.id], size: 21, mood: .idle)
                                        }
                                    }
                                }.accessibilityHidden(true)
                            }
                        }
                        .frame(minHeight: 22)
                        .officeRowInset()
                    }
                    .buttonStyle(.dockHover)
                    .dockListRow()
                    .accessibilityLabel("\(expanded ? "Hide" : "Show") \(idle.count) idle bots on \(group.name)")
                }
                if searching || idle.count <= 4 {
                    Text("Idle · \(idle.count)").dockFont(.metadata, weight: .semibold)
                        .foregroundStyle(Color.dockSecondaryText).dockPadding(.horizontal, 10).dockPadding(.top, 8)
                }
                if expanded {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 144), spacing: 4)], spacing: 0) {
                        ForEach(idle) { agent in
                            idleBot(agent, group: group)
                        }
                    }
                }
            }
        }
        .dockPadding(.top, 6)
    }

    private func idleBot(_ agent: OfficePreviewAgentPresentation, group: OfficeGatewayGroup) -> some View {
        HStack(spacing: 3) {
            Button {
                onFocus(agent.id)
            } label: {
                HStack(spacing: 6) {
                    if let bot = group.bots[agent.id] {
                        BotAvatarView(bot: bot, imageData: avatarImages[agent.id], size: 24, mood: .idle)
                    }
                    Text(agent.name).dockFont(.body).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .officeRowInset()
            }
            .buttonStyle(.dockHover)
            .help("\(agent.displayName) · Idle")
            .accessibilityLabel("\(agent.displayName), idle")
            DockIconButton(icon: .crosshair, label: "Locate \(agent.displayName)", size: 26) { onLocate(agent.id) }
        }
        .dockListRow()
    }

    private var tabsView: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                ForEach(OfficeDeskTab.allCases.filter { $0 != .chats || chats != nil }, id: \.self) { item in
                    DockTabSegment(
                        isSelected: item == tab, selectionNamespace: tabs, fillsWidth: true,
                        height: 46, inset: 2, action: { tab = item }
                    ) {
                        VStack(spacing: 3) {
                            DockIcon(item.icon, size: 15).accessibilityHidden(true)
                            Text(item.rawValue).lineLimit(1).minimumScaleFactor(0.85)
                        }
                    }
                }
            }
            .dockTabTrack()
            .dockPadding(10)
            Divider()
            switch tab {
            case .work: work
            case .chats: chats
            case .activity: activity
            case .crew: crew
            case .kanban:
                OfficeBoardInspector(
                    lanes: lanes, isCurrent: isKanbanCurrent, actions: actions, draggableTaskIDs: draggableTaskIDs,
                    focusLane: focusLane, focusToken: focusToken)
            }
        }
    }

    private var work: some View {
        let groups = OfficeDeskWorkGroups(agents: agents, kanbanCurrent: isKanbanCurrent)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if !isOnline {
                    empty("Hermes is offline", detail: "Reconnect to see who is working now.", icon: .wifiSlash)
                } else {
                    if !groups.attention.isEmpty {
                        workSection("Needs attention", agents: groups.attention)
                    }
                    if !groups.working.isEmpty {
                        workSection("Working now", agents: groups.working)
                    }
                    if !groups.board.isEmpty {
                        workSection("Review and queue", agents: groups.board)
                    }
                    if groups.isEmpty {
                        DockEmptyState(
                            title: "No active work reported", detail: "Find a bot or start a chat from Crew.",
                            icon: .tray
                        ) {
                            Button("Browse crew", icon: .users) { tab = .crew }.buttonStyle(.dockSecondary)
                        }
                    }
                    workUpdates
                }
            }
            .dockPadding(14)
        }
    }

    @ViewBuilder private var workUpdates: some View {
        let queue = lanes.filter { !$0.tasks.isEmpty && $0.lane != .done }
            .sorted { $0.lane.rank < $1.lane.rank }
        if isKanbanCurrent && !queue.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                DockSectionLabel(title: "Open tasks", count: queue.reduce(0) { $0 + $1.tasks.count })
                ForEach(queue) { lane in
                    Divider()
                    Button {
                        onLane(lane.lane)
                    } label: {
                        let state = OfficeBoardInspector.status(for: lane.lane)
                        HStack(spacing: 8) {
                            DockIcon(state.symbol, size: 14, color: state.color)
                            Text(lane.lane.rawValue.capitalized).dockFont(.body)
                            Spacer()
                            Text("\(lane.tasks.count)").monospacedDigit().dockPill(tint: state.tone.pillTint)
                            DockIcon(.caretRight, size: 12, color: .dockMetadataText)
                        }
                        .frame(minHeight: 22).officeRowInset()
                    }
                    .buttonStyle(.dockHover)
                }
            }
        }
        if !events.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    DockSectionLabel(title: "Recent activity")
                    Spacer()
                    Button("View all") {
                        eventFilter = nil
                        tab = .activity
                    }.buttonStyle(.dockLink)
                }
                ForEach(events.prefix(3)) { event in
                    Divider()
                    eventRow(event)
                }
            }
        }
    }

    private func workSection(_ title: String, agents: [OfficePreviewAgentPresentation]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            let status = agents.first.map { OfficeAgentStatus(agent: $0, isDataCurrent: isKanbanCurrent) }
            DockSectionHeader(
                title: title, count: agents.count, style: DockThemePalette(theme: DockThemeRuntime.current),
                isContentHeader: true, icon: status?.symbol, tint: status?.color ?? .dockSecondaryText
            ) { EmptyView() }
            ForEach(agents) { agent in botRow(agent, showsWork: true) }
        }
    }

    private var crew: some View {
        let query = crewQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = agents.filter { $0.matchesOfficeQuery(query) }
        return VStack(alignment: .leading, spacing: 0) {
            DockSearchField(placeholder: "Find a bot or task", text: $crewQuery, accessibilityID: "office.crew.search")
                .dockPadding(14)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if matching.isEmpty {
                        empty(
                            query.isEmpty ? "No agents reported" : "No matching bots",
                            detail: query.isEmpty ? "Bots appear when Hermes reports the roster." : "Try another name.",
                            icon: .users)
                    }
                    ForEach(matching) { agent in
                        botRow(agent, showsWork: false)
                    }
                }
                .dockPadding(.horizontal, 14)
                .dockPadding(.bottom, 14)
            }
        }
    }

    private func botRow(_ agent: OfficePreviewAgentPresentation, showsWork: Bool, group: OfficeGatewayGroup? = nil)
        -> some View
    {
        let status = OfficeAgentStatus(agent: agent, isDataCurrent: isKanbanCurrent)
        let bot = group?.bots[agent.id] ?? bots.first { $0.id == agent.faceID }
        let active = status != .idle && status != .stale
        let row = HStack(alignment: active ? .top : .center, spacing: 4) {
            Button {
                onFocus(agent.id)
            } label: {
                HStack(alignment: .top, spacing: 9) {
                    ZStack(alignment: .bottomTrailing) {
                        if let bot {
                            BotAvatarView(
                                bot: bot, imageData: avatarImages[group == nil ? bot.id : agent.id], size: 32,
                                mood: status.botMood)
                        } else {
                            DockIcon(.cpu, size: 16, color: .dockSecondaryText).frame(width: 32, height: 32)
                        }
                        DockStatusDot(tone: status.tone, size: 8)
                            .overlay(Circle().stroke(Color.dockCanvas, lineWidth: 1.5))
                    }
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(agent.name).dockFont(.body, weight: .semibold).lineLimit(1)
                            Spacer(minLength: 0)
                            DockStatusPill(tone: status.tone, text: status.label, symbol: status.symbol).fixedSize()
                        }
                        if active {
                            if showsWork && agent.reportedWork.count > 1 {
                                ForEach(agent.reportedWork) { item in
                                    Divider()
                                    sessionPreview(
                                        item, mixed: agent.reportedWork.contains { $0.status != item.status })
                                }
                            } else {
                                workText(agent.workHeadline, detail: showsWork ? agent.monitorDetail : nil)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .multilineTextAlignment(.leading)
                .officeRowInset()
            }
            .buttonStyle(.dockHover)
            .accessibilityHint("Shows bot details and centers the office camera")
            VStack(spacing: 2) {
                DockIconButton(icon: .crosshair, label: "Locate \(agent.name) in Office", size: 28) {
                    onLocate(agent.id)
                }
                if let bot, let openChat = actions.openBotChat {
                    DockIconButton(icon: .chatCircle, label: "Chat with \(bot.name)", size: 28) { openChat(bot) }
                }
            }
        }
        .dockPadding(group == nil && showsWork ? 8 : 0)
        return Group {
            if showsWork && group == nil {
                row.dockSignageCard(tone: status.tone)
            } else {
                row.dockListRow()
            }
        }
    }

    private func sessionPreview(_ item: BotLiveWork, mixed: Bool) -> some View {
        let status: OfficeAgentStatus = item.status == .blocked ? .blocked : .working
        return VStack(alignment: .leading, spacing: 3) {
            if mixed {
                Label(status.label, icon: status.symbol).dockFont(.metadata).foregroundStyle(status.color)
            }
            workText(item.title ?? item.detail ?? "Session details unavailable", detail: item.detail)
        }
    }

    private func workText(_ title: String, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).dockFont(.body).foregroundStyle(Color.dockPrimaryText).lineLimit(2).help(title)
            if let detail, !detail.isEmpty, detail != title {
                Label(detail, icon: .arrowBendUpRight).dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText).lineLimit(2).help(detail)
            }
        }
    }

    private var visibleEvents: [OfficeDeskEvent] { events.filter { eventFilter == nil || $0.kind == eventFilter } }

    /// Recorded events, oldest first, so replay walks forward in time.
    private var replayEvents: [OfficeDeskEvent] { visibleEvents.reversed() }

    private var replayedEventID: String? {
        replayIndex.flatMap { replayEvents.indices.contains($0) ? replayEvents[$0].id : nil }
    }

    private func replay(step: Int) {
        let order = replayEvents
        guard !order.isEmpty else { return }
        let next = min(max((replayIndex ?? -1) + step, 0), order.count - 1)
        replayIndex = next
        if let id = order[next].agentID, agents.contains(where: { $0.id == id }) { onReplay(id) }
    }

    private var replayBar: some View {
        let count = replayEvents.count
        let style = DockThemePalette(theme: DockThemeRuntime.current)
        return HStack(spacing: 4) {
            DockToolGroup {
                DockIconButton(icon: .skipBack, label: "Previous event", style: style) {
                    isReplaying = false
                    replay(step: -1)
                }
                .disabled(count == 0 || (replayIndex ?? 0) == 0)
                DockIconButton(
                    icon: isReplaying ? .pause : .play, label: isReplaying ? "Pause replay" : "Replay recent activity",
                    style: style
                ) {
                    if !isReplaying, replayIndex == count - 1 { replayIndex = nil }
                    isReplaying.toggle()
                }
                .disabled(count == 0)
                DockIconButton(icon: .skipForward, label: "Next event", style: style) {
                    isReplaying = false
                    replay(step: 1)
                }
                .disabled(count == 0 || replayIndex == count - 1)
            }
            Text(replayIndex.map { "Event \($0 + 1) of \(count)" } ?? "Replay recorded events")
                .dockFont(.metadata)
                .foregroundStyle(Color.dockSecondaryText)
                .monospacedDigit()
                .dockPadding(.leading, 4)
            Spacer()
        }
        .dockPadding(.horizontal, 14)
        .dockPadding(.bottom, 8)
        .task(id: isReplaying) {
            guard isReplaying else { return }
            while !Task.isCancelled {
                replay(step: 1)
                if replayIndex == replayEvents.count - 1 { break }
                try? await Task.sleep(for: .seconds(2.5))
            }
            isReplaying = false
        }
        .onChange(of: eventFilter) { _, _ in
            isReplaying = false
            replayIndex = nil
        }
    }

    private var activity: some View {
        let visible = visibleEvents
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(isOnline ? "Recent activity" : "Last reported · offline")
                    .dockFont(.body, weight: .semibold)
                Spacer()
                DockMenu {
                    Button("All events") { eventFilter = nil }
                    ForEach(OfficeDeskEvent.Kind.allCases, id: \.self) { kind in
                        Button(kind.filterTitle) { eventFilter = kind }
                    }
                } label: {
                    Label(eventFilter?.filterTitle ?? "All events", icon: .funnel)
                        .dockHoverInset()
                }
                .dockEdgeAligned()
            }
            .dockPadding(14)
            replayBar
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if visible.isEmpty {
                            empty(
                                "No events to show",
                                detail: "Reported session steps, handoffs, and Kanban changes appear here.",
                                icon: .clockCounterClockwise)
                        }
                        ForEach(visible) { event in
                            eventRow(event).id(event.id)
                            Divider().dockPadding(.leading, 34)
                        }
                    }
                    .dockPadding(.horizontal, 14)
                    .dockPadding(.bottom, 14)
                }
                .onChange(of: replayedEventID) { _, id in
                    if let id {
                        withAnimation(DockMotion.scroll(reduceMotion: reduceMotion)) {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private func eventRow(_ event: OfficeDeskEvent) -> some View {
        HStack(alignment: .top, spacing: 9) {
            DockIcon(event.kind.icon, size: 14, color: event.id == replayedEventID ? .dockAccent : .dockSecondaryText)
                .frame(width: 25, height: 23)
                .dockWell()
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                if let id = event.agentID, let bot = agents.first(where: { $0.id == id }) {
                    Button {
                        onLocate(id)
                    } label: {
                        Label(bot.name, icon: .crosshair)
                    }
                    .buttonStyle(.dockLink)
                    .help("Locate this bot in Office")
                }
                Text(event.title).dockFont(.body, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText).lineLimit(3)
                Text(event.context).dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText).lineLimit(2)
            }
            Spacer(minLength: 4)
            Text(event.timestamp, format: .relative(presentation: .numeric)).dockFont(.metadata)
                .foregroundStyle(Color.dockMetadataText).monospacedDigit().fixedSize()
                .help(event.timestamp.formatted(date: .abbreviated, time: .shortened))
        }
        .dockPadding(.vertical, 9)
        .dockListRow(isHighlighted: event.id == replayedEventID)
        .accessibilityElement(children: .contain)
    }

    private func empty(_ title: String, detail: String, icon: Ph) -> some View {
        DockEmptyState(title: title, detail: detail, icon: icon) { EmptyView() }
            .dockPadding(12)
    }
}

extension OfficeDeskEvent.Kind {
    fileprivate var icon: Ph {
        switch self {
        case .step: .pulse
        case .handoff: .arrowBendUpRight
        case .kanban: .kanban
        }
    }
}
