import SwiftUI

enum OfficeDeskTab: String, CaseIterable {
    case work = "Work"
    case activity = "Activity"
    case crew = "Crew"
    case kanban = "Kanban"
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
    /// Kanban tasks that can be dragged onto a bot in the scene to assign them.
    var draggableTaskIDs: Set<String> = []
    /// The wall-board lane last clicked in the scene; the token repeats a click on the same lane.
    var focusLane: OfficePreviewLane? = nil
    var focusToken = 0
    let onFocus: (String) -> Void
    /// Moves the camera to a bot without leaving the desk, for replay.
    var onReplay: (String) -> Void = { _ in }

    @Namespace private var tabs
    @State private var hoveredID: String?
    @State private var replayIndex: Int?
    @State private var isReplaying = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                ForEach(OfficeDeskTab.allCases, id: \.self) { item in
                    DockTabButton(
                        title: item.rawValue, isSelected: item == tab, selectionNamespace: tabs, fillsWidth: true
                    ) { tab = item }
                }
            }
            .dockTabTrack()
            .dockPadding(.horizontal, 14)
            .dockPadding(.vertical, 10)
            Divider()
            switch tab {
            case .work: work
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
                        empty(
                            "No active work reported",
                            detail: isKanbanCurrent
                                ? "New sessions and task updates will appear here."
                                : "Live sessions can appear here even when Kanban is unavailable.",
                            icon: .tray)
                    }
                }
            }
            .dockPadding(14)
        }
    }

    private func workSection(_ title: String, agents: [OfficePreviewAgentPresentation]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).dockFont(.body, weight: .semibold)
                Spacer()
                Text(agents.count.formatted()).dockFont(.metadata, weight: .medium)
                    .foregroundStyle(Color.dockMetadataText).monospacedDigit()
                    .accessibilityLabel("\(agents.count) bots")
            }
            .dockPadding(.horizontal, 6)
            .accessibilityAddTraits(.isHeader)
            ForEach(agents) { agent in botRow(agent, showsWork: true) }
        }
    }

    private var crew: some View {
        let query = crewQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = agents.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        return VStack(alignment: .leading, spacing: 0) {
            DockSearchField(placeholder: "Find a bot", text: $crewQuery, accessibilityID: "office.crew.search")
                .dockPadding(14)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if matching.isEmpty {
                        empty(
                            query.isEmpty ? "No bots reported" : "No matching bots",
                            detail: query.isEmpty ? "Bots appear when Hermes reports the roster." : "Try another name.",
                            icon: .users)
                    }
                    ForEach(matching) { agent in botRow(agent, showsWork: false) }
                }
                .dockPadding(.horizontal, 14)
                .dockPadding(.bottom, 14)
            }
        }
    }

    private func botRow(_ agent: OfficePreviewAgentPresentation, showsWork: Bool) -> some View {
        let status = OfficeAgentStatus(agent: agent, isDataCurrent: isKanbanCurrent)
        let bot = bots.first { $0.id == agent.faceID }
        let summary = agent.liveWork == nil ? agent.taskData?.title ?? agent.mainSession?.title : agent.liveWork?.title
        let row = Button {
            onFocus(agent.id)
        } label: {
            HStack(alignment: .center, spacing: 10) {
                ZStack(alignment: .bottomTrailing) {
                    if let bot {
                        BotAvatarView(bot: bot, imageData: avatarImages[bot.id], size: 30)
                    } else {
                        DockIcon(.cpu, size: 16, color: .dockSecondaryText).frame(width: 30, height: 30)
                    }
                    DockStatusDot(tone: status.tone, size: 8)
                        .overlay(Circle().stroke(Color.dockCanvas, lineWidth: 1.5))
                }
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(agent.name).dockFont(.body, weight: .semibold).lineLimit(1)
                        Spacer(minLength: 4)
                        DockStatusPill(tone: status.tone, text: status.label, symbol: status.symbol)
                            .fixedSize()
                    }
                    if showsWork {
                        if agent.reportedWork.count > 1 {
                            let sessions = agent.reportedWork.filter { $0.sessionID != nil }.count
                            let count = agent.reportedWork.count
                            Text(sessions == count ? "\(count) active sessions" : "\(count) active items")
                                .dockFont(.metadata, weight: .medium)
                                .foregroundStyle(Color.dockSecondaryText)
                            ForEach(agent.reportedWork.prefix(2)) { item in
                                sessionPreview(item)
                            }
                        } else {
                            if let summary {
                                Text(summary).dockFont(.body).foregroundStyle(Color.dockPrimaryText)
                                    .lineLimit(2)
                            }
                            if let detail = agent.monitorDetail, detail != summary {
                                Text(detail).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                                    .lineLimit(2)
                            }
                        }
                    }
                }
            }
            .frame(minHeight: 44)
            .dockPadding(.leading, 8)
            .dockPadding(.vertical, showsWork ? 7 : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .accessibilityHint("Shows this bot's work and centers the office camera")
        let chat = HStack(alignment: showsWork ? .top : .center, spacing: DockSpacing.control) {
            row
            if let bot, let openChat = actions.openBotChat {
                DockIconButton(
                    icon: .chatCircle, label: "Chat with \(bot.name)", size: 28,
                    style: DockThemePalette(theme: DockThemeRuntime.current)
                ) { openChat(bot) }
                .dockPadding(.top, showsWork ? 8 : 0)
                .dockPadding(.trailing, 6)
            }
        }
        return Group {
            if showsWork {
                chat
                    .dockCard(padding: 0, isActive: hoveredID == agent.id)
                    .onHover { hoveredID = $0 ? agent.id : (hoveredID == agent.id ? nil : hoveredID) }
            } else {
                chat
            }
        }
    }

    private func sessionPreview(_ item: BotLiveWork) -> some View {
        let status: OfficeAgentStatus = item.status == .blocked ? .blocked : .working
        return HStack(spacing: 6) {
            Text(item.title ?? "Session details unavailable").lineLimit(1)
            Spacer(minLength: 4)
            DockStatusPill(tone: status.tone, text: status.label, symbol: status.symbol).fixedSize()
        }
        .dockFont(.metadata)
        .foregroundStyle(Color.dockSecondaryText)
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
                }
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
                Text(event.title).dockFont(.body, weight: .medium)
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
        .accessibilityElement(children: .combine)
    }

    private func empty(_ title: String, detail: String, icon: Ph) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            DockIcon(icon, size: 17, color: .dockSecondaryText)
            Text(title).dockFont(.body, weight: .semibold).foregroundStyle(Color.dockPrimaryText)
            Text(detail).dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
