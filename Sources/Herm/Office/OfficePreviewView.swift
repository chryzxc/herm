import SwiftUI

private enum OfficePreviewSelection: Equatable {
    case agent(String)
}

private struct OfficeProjectionInput: Equatable {
    let tasks: [KanbanTaskSummary]
    let bots: [BotSummary]
    let sessions: [OfficeMainSession]
    let liveWork: [BotLiveWork]
    let activity: BotActivityBoard
    let current: Bool
}

struct OfficePreviewView: View {
    let kanbanTasks: [KanbanTaskSummary]
    let bots: [BotSummary]
    let mainSessions: [OfficeMainSession]
    let liveWork: [BotLiveWork]
    let botActivity: BotActivityBoard
    let activityBySession: [ProfileScopedID: [LatestActivityItem]]
    let handoffTitles: [String: String]
    let recentEvents: [OfficeDeskEvent]
    let timelineSessions: Set<ProfileScopedID>
    let onOpenTimeline: (ProfileScopedID) -> Void
    let isOnline: Bool
    let onOpenSession: (String) -> Void
    let avatarImages: [String: Data]
    let canAssignTasks: Bool
    let isDataCurrent: Bool
    let onAssignTask: ((KanbanTaskSummary, String) -> Void)?
    let subtitle: String
    let onRefresh: () -> Void
    let isRefreshing: Bool
    let gatewayGroups: [OfficeGatewayGroup]
    private var agents: [OfficePreviewAgentPresentation] {
        gatewayGroups.isEmpty ? simulation.agents : gatewayGroups.flatMap(\.agents)
    }
    let gatewayPicker: GatewayPagePicker?
    let workActions: OfficeWorkActions
    /// A bot's chat shown in place of the desk, so chatting never covers the scene.
    let chats: AnyView?
    let chatPanel: AnyView?
    let closeChat: () -> Void
    @StateObject private var simulation: OfficePreviewSimulation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dockHostVisible) private var hostVisible
    @State private var selection: OfficePreviewSelection?
    @State private var cameraFocusID: String?
    @State private var cameraResetToken = 0
    @State private var wholeOffice = true
    @State private var showsAgents = true
    @State private var showsDesk = true
    @AppStorage("officeDeskWidth") private var deskWidth = 364.0
    @State private var deskResizeStart: Double?
    @State private var deskTab: OfficeDeskTab = .work
    @State private var crewQuery = ""
    @State private var eventFilter: OfficeDeskEvent.Kind?
    // Not observed here: only the hover card and the scene read it.
    @State private var music = OfficeMusicService()
    // Observed only by the minimap and toolbar; the scene publishes into it.
    @State private var control = OfficeSceneControl()
    @State private var blockedAlert: String?
    @State private var boardLane: OfficePreviewLane?
    @State private var boardLaneToken = 0

    init(
        kanbanTasks: [KanbanTaskSummary] = [], bots: [BotSummary] = [], mainSessions: [OfficeMainSession] = [],
        liveWork: [BotLiveWork] = [], botActivity: BotActivityBoard = BotActivityBoard(),
        activityBySession: [ProfileScopedID: [LatestActivityItem]] = [:], handoffTitles: [String: String] = [:],
        recentEvents: [OfficeDeskEvent] = [], timelineSessions: Set<ProfileScopedID> = [],
        onOpenTimeline: @escaping (ProfileScopedID) -> Void = { _ in }, isOnline: Bool = true,
        onOpenSession: @escaping (String) -> Void = { _ in }, avatarImages: [String: Data] = [:],
        canAssignTasks: Bool = false, isDataCurrent: Bool = true,
        subtitle: String = "Live bot assignments in a simulated 3D office", onRefresh: @escaping () -> Void = {},
        isRefreshing: Bool = false, gatewayPicker: GatewayPagePicker? = nil, gatewayGroups: [OfficeGatewayGroup] = [],
        workActions: OfficeWorkActions = OfficeWorkActions(), chats: AnyView? = nil, chatPanel: AnyView? = nil,
        closeChat: @escaping () -> Void = {},
        onAssignTask: ((KanbanTaskSummary, String) -> Void)? = nil
    ) {
        self.kanbanTasks = kanbanTasks
        self.bots = bots
        self.mainSessions = mainSessions
        self.liveWork = liveWork
        self.botActivity = botActivity
        self.activityBySession = activityBySession
        self.handoffTitles = handoffTitles
        self.recentEvents = recentEvents
        self.timelineSessions = timelineSessions
        self.onOpenTimeline = onOpenTimeline
        self.isOnline = isOnline
        self.onOpenSession = onOpenSession
        self.avatarImages = avatarImages
        self.canAssignTasks = canAssignTasks
        self.isDataCurrent = isDataCurrent
        self.subtitle = subtitle
        self.onRefresh = onRefresh
        self.isRefreshing = isRefreshing
        self.gatewayPicker = gatewayPicker
        self.gatewayGroups = gatewayGroups
        self.workActions = workActions
        self.chats = chats
        self.closeChat = closeChat
        self.chatPanel = chatPanel
        self.onAssignTask = onAssignTask
        _simulation = StateObject(
            wrappedValue: OfficePreviewSimulation(
                bots: bots, tasks: kanbanTasks, sessions: mainSessions, liveWork: liveWork, botActivity: botActivity,
                kanbanCurrent: isDataCurrent))
    }

    static func sceneVisible(host: Bool, compact: Bool, desk: Bool) -> Bool {
        host && !(compact && desk)
    }

    var body: some View {
        let projection = OfficeProjectionInput(
            tasks: kanbanTasks, bots: bots, sessions: mainSessions, liveWork: liveWork,
            activity: botActivity, current: isDataCurrent)
        let snapshot = agents
        let statuses = Dictionary(
            snapshot.map { ($0.id, OfficeAgentStatus(agent: $0, isDataCurrent: isDataCurrent)) },
            uniquingKeysWith: { first, _ in first })
        let roster = snapshot.sorted {
            let left = statuses[$0.id] ?? .idle
            let right = statuses[$1.id] ?? .idle
            return left == right
                ? $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                : left.rawValue < right.rawValue
        }
        VStack(alignment: .leading, spacing: 0) {
            DockPageHeader(
                title: "Office", subtitle: subtitle,
                onRefresh: onRefresh, isRefreshing: isRefreshing,
                sidebarCollapsed: Binding(get: { !showsDesk }, set: { showsDesk = !$0 }), windowBottomPadding: 0
            ) {
                HStack(spacing: DockSpacing.control) {
                    gatewayPicker
                    if let newTask = workActions.newTask {
                        Button(action: newTask) { DockIconLabel("New task", icon: .plus) }
                            .buttonStyle(.dockSecondary)
                            .help("Create a task in Hermes Kanban")
                    }
                }
                .dockButtonSize(.compact)
            }

            Divider()
            GeometryReader { geometry in
                let compact = geometry.size.width < 760
                let sceneVisible = Self.sceneVisible(host: hostVisible, compact: compact, desk: showsDesk)
                HStack(spacing: 0) {
                    if !compact && showsDesk {
                        Group {
                            let maxWidth = max(300, geometry.size.width * 0.7)
                            desk(compact: false, roster: roster).frame(width: min(max(deskWidth, 300), maxWidth))
                            deskResizeHandle(maxWidth: maxWidth)
                        }
                        .transition(DockMotion.reveal(from: .leading, reduceMotion: reduceMotion))
                    }
                    ZStack {
                        scene(agents: snapshot, roster: roster)
                            .environment(\.dockHostVisible, sceneVisible)
                            .task(id: sceneVisible) { if sceneVisible { await music.poll() } }
                            .opacity(compact && showsDesk ? 0 : 1)
                            .allowsHitTesting(!compact || !showsDesk)
                            .accessibilityHidden(compact && showsDesk)
                        if compact && showsDesk { desk(compact: true, roster: roster) }
                    }
                    .clipped()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: projection) { _, input in
            simulation.update(
                bots: input.bots, tasks: input.tasks, sessions: input.sessions, liveWork: input.liveWork,
                botActivity: input.activity, kanbanCurrent: input.current)
        }
        .onChange(of: statuses) { old, new in
            if case .agent(let id) = selection, new[id] == nil { selection = nil }
            guard let id = OfficeBotReaction.newlyBlocked(from: old, to: new).first else { return }
            withAnimation(reduceMotion ? nil : .default) { blockedAlert = id }
        }
    }

    private var canDropTasks: Bool { canAssignTasks && isDataCurrent && onAssignTask != nil }

    private func scene(agents: [OfficePreviewAgentPresentation], roster: [OfficePreviewAgentPresentation]) -> some View
    {
        OfficePreviewSceneView(
            agents: agents, avatarImages: avatarImages, reduceMotion: reduceMotion,
            resetToken: cameraResetToken, wholeOffice: wholeOffice, focusAgentID: cameraFocusID,
            onSelectAgent: { select($0) }, onSelectBoard: { openBoard(lane: $0) },
            onDropTask: canDropTasks ? { dropTask($0, on: $1) } : nil, control: control,
            boardLanes: simulation.board, showsAgents: showsAgents, isDataCurrent: isDataCurrent,
            selectedAgentID: selectedAgentID, palette: .current(isDark: colorScheme == .dark), music: music
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            OfficeToolbar(
                control: control, showsAgents: showsAgents, selectedAgentID: selectedAgentID,
                onToggleAgents: { showsAgents.toggle() }, onFollow: follow, onResetCamera: resetCamera
            )
            .dockPadding(.bottom, 12)
        }
        .overlay(alignment: .topTrailing) {
            OfficeMinimap(control: control).dockPadding(12)
        }
        .overlay(alignment: .topLeading) {
            if blockedAlert == nil && isOnline && showsAgents {
                OfficeWorkNavigator(
                    groups: OfficeDeskWorkGroups(agents: roster, kanbanCurrent: isDataCurrent),
                    focused: cameraFocusID, locate: fly
                ).dockPadding(12)
            }
        }
        .overlay(alignment: .top) { blockedToast }
    }

    @ViewBuilder
    private var blockedToast: some View {
        if let id = blockedAlert, let agent = agents.first(where: { $0.id == id }) {
            OfficeHUDPanel {
                HStack(spacing: 10) {
                    DockIcon(.warning, size: 15, color: OfficeAgentStatus.blocked.color)
                    Text("\(agent.displayName) is blocked")
                        .dockFont(.body, weight: .semibold)
                        .foregroundStyle(Color.dockPrimaryText)
                        .lineLimit(1)
                    Button("Show") {
                        blockedAlert = nil
                        focus(id)
                    }
                    .buttonStyle(.dockSecondary)
                    DockIconButton(
                        icon: .x, label: "Dismiss", hasBackground: false,
                        style: DockThemePalette(theme: DockThemeRuntime.current)
                    ) { blockedAlert = nil }
                }
                .dockPadding(.leading, 12)
                .dockPadding(.trailing, 6)
                .dockPadding(.vertical, 6)
                .dockButtonSize(.compact)
            }
            .fixedSize()
            .dockPadding(.top, 12)
            .transition(DockMotion.reveal(from: .top, reduceMotion: reduceMotion))
            .accessibilityElement(children: .contain)
            .task(id: id) {
                try? await Task.sleep(for: .seconds(8))
                if blockedAlert == id { withAnimation(reduceMotion ? nil : .default) { blockedAlert = nil } }
            }
        }
    }

    /// Drag to resize the desk (300pt to 70% of the window); double-click restores the default.
    private func deskResizeHandle(maxWidth: Double) -> some View {
        Color.dockBorder
            .frame(width: DockLayout.paneDivider)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .modifier(ColumnResizeCursor())
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let start = deskResizeStart ?? min(max(deskWidth, 300), maxWidth)
                                deskResizeStart = start
                                deskWidth = min(max(start + value.translation.width, 300), maxWidth)
                            }
                            .onEnded { _ in deskResizeStart = nil }
                    )
                    .onTapGesture(count: 2) { deskWidth = 364 }
                    .accessibilityLabel("Resize Office desk")
            }
    }

    private func desk(compact: Bool, roster: [OfficePreviewAgentPresentation]) -> some View {
        VStack(spacing: 0) {
            if let chatPanel {
                chatPanel
            } else if let selection {
                inspector(for: selection)
            } else {
                OfficeDeskView(
                    tab: $deskTab, crewQuery: $crewQuery, eventFilter: $eventFilter,
                    agents: roster, bots: bots, avatarImages: avatarImages, events: recentEvents,
                    lanes: simulation.board, isKanbanCurrent: isDataCurrent, isOnline: isOnline,
                    actions: workActions, chats: chats, onLane: openBoard, gatewayGroups: gatewayGroups,
                    onGateway: { gatewayPicker?.selection = $0 },
                    draggableTaskIDs: deskTab == .kanban && canDropTasks ? Set(assignableTasks.map(\.id)) : [],
                    focusLane: boardLane, focusToken: boardLaneToken, onFocus: focus,
                    onLocate: { id in
                        fly(id)
                        if compact { showsDesk = false }
                    }, onReplay: fly
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.dockCanvas)
    }

    @ViewBuilder
    private func inspector(for selection: OfficePreviewSelection) -> some View {
        switch selection {
        case .agent(let id):
            if let agent = agents.first(where: { $0.id == id }) {
                let bot = bots.first(where: { $0.id == id }) ?? gatewayGroups.lazy.compactMap { $0.bots[id] }.first
                OfficeAgentInspector(
                    agent: agent, bot: bot, avatarData: avatarImages[id],
                    status: OfficeAgentStatus(agent: agent, isDataCurrent: isDataCurrent),
                    isDataCurrent: isDataCurrent, canAssignTasks: canAssignTasks,
                    assignableTasks: assignableTasks, activityBySession: activityBySession,
                    handoffTitles: handoffTitles, timelineSessions: timelineSessions,
                    onOpenTimeline: onOpenTimeline, onOpenSession: onOpenSession,
                    onAssignTask: { onAssignTask?($0, agent.id) },
                    actions: workActions,
                    onClose: { self.selection = nil }
                )
            }
        }
    }

    private var selectedAgentID: String? {
        if case .agent(let id) = selection { return id }
        return nil
    }

    private var assignableTasks: [KanbanTaskSummary] {
        kanbanTasks.filter {
            ($0.assignee?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                && $0.boardSlug != nil && [.todo, .triage, .ready, .scheduled].contains(OfficePreviewLane($0.status))
        }
    }

    private func select(_ id: String) {
        closeChat()
        selection = .agent(id)
        showsDesk = true
    }

    private func dropTask(_ taskID: String, on botID: String) -> Bool {
        guard let task = assignableTasks.first(where: { $0.id == taskID }), bots.contains(where: { $0.id == botID })
        else { return false }
        onAssignTask?(task, botID)
        return true
    }

    private func follow() {
        if control.followID != nil {
            control.followID = nil
        } else if let id = selectedAgentID {
            focus(id)
            control.followID = id
        }
    }

    /// Replay moves the camera only, so the desk keeps its place in the timeline.
    private func fly(_ id: String) {
        control.followID = nil
        showsAgents = true
        cameraFocusID = id
        wholeOffice = false
        cameraResetToken += 1
    }

    private func openBoard(lane: OfficePreviewLane? = nil) {
        guard gatewayGroups.isEmpty else { return }
        closeChat()
        boardLane = lane
        boardLaneToken += 1
        deskTab = .kanban
        selection = nil
        showsDesk = true
    }

    private func focus(_ id: String) {
        select(id)
        fly(id)
    }

    private func resetCamera() {
        control.followID = nil
        cameraFocusID = nil
        wholeOffice = true
        cameraResetToken += 1
    }
}

// MARK: - HUD components

/// The shared floating panel treatment for everything drawn over the scene.
private struct OfficeHUDPanel<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View { content().dockHUDPanel() }
}

private struct OfficeStatusDot: View {
    let status: OfficeAgentStatus
    var size: CGFloat = 7

    var body: some View { DockStatusDot(tone: status.tone, size: size) }
}

private struct OfficeToolbar: View {
    let control: OfficeSceneControl
    let showsAgents: Bool
    let selectedAgentID: String?
    let onToggleAgents: () -> Void
    let onFollow: () -> Void
    let onResetCamera: () -> Void

    var body: some View {
        let following = control.followID != nil
        ViewThatFits(in: .horizontal) {
            tools(size: 36, following: following)
            tools(size: 28, following: following)
        }
    }

    private func tools(size: CGFloat, following: Bool) -> some View {
        DockFloatingToolbar {
            DockIconButton(
                icon: .users, label: showsAgents ? "Hide bots" : "Show bots",
                isOn: showsAgents, size: size, action: onToggleAgents)
            DockIconButton(
                icon: .crosshair, label: following ? "Stop following" : "Follow selected bot",
                isOn: following, size: size, action: onFollow
            )
            .disabled(!following && selectedAgentID == nil)
            DockToolDivider()
            DockIconButton(
                icon: .mapTrifold, label: control.showsMap ? "Hide map" : "Show map",
                isOn: control.showsMap, size: size
            ) { control.showsMap.toggle() }
            DockIconButton(
                icon: .thermometer, label: control.showsHeatmap ? "Hide activity heatmap" : "Show activity heatmap",
                isOn: control.showsHeatmap, size: size
            ) {
                control.showsHeatmap.toggle()
                if control.showsHeatmap { control.showsMap = true }
            }
            DockToolDivider()
            DockMenu {
                Button("Copy image", icon: .copy) { control.copySnapshot() }
                Button("Save image…", icon: .floppyDisk) { control.saveSnapshot() }
            } label: {
                DockIconButtonLabel(icon: .camera, size: size)
            }
            .help("Snapshot")
            .accessibilityLabel("Snapshot")
            DockIconButton(icon: .arrowCounterClockwise, label: "Reset camera", size: size, action: onResetCamera)
        }
        .fixedSize()
    }
}

/// A top-down map of the rooms, bots and camera. Clicking it moves the camera there.
private struct OfficeMinimap: View {
    let control: OfficeSceneControl
    private let width: CGFloat = 150

    var body: some View {
        let map = control.map
        let spanX = CGFloat(max(1, map.maxX - map.minX))
        let spanZ = CGFloat(max(1, map.front - map.back))
        let scale = width / spanX
        let heat = control.showsHeatmap ? OfficeRoomHeat.make(rooms: map.rooms, dots: map.dots) : []
        func point(_ world: SIMD2<Float>) -> CGPoint {
            CGPoint(x: CGFloat(world.x - map.minX) * scale, y: CGFloat(world.y - map.back) * scale)
        }
        func rect(_ room: OfficePreviewLayout.Footprint) -> Path {
            let origin = point(room.center - room.size / 2)
            return Path(
                roundedRect: CGRect(
                    origin: origin,
                    size: CGSize(width: CGFloat(room.size.x) * scale, height: CGFloat(room.size.y) * scale)),
                cornerRadius: 2)
        }
        return Group {
            if control.showsMap && !map.rooms.isEmpty {
                OfficeHUDPanel {
                    Canvas { context, _ in
                        for room in map.rooms {
                            context.fill(rect(room), with: .color(Color.dockControlSurface))
                            context.stroke(rect(room), with: .color(Color.dockBorder), lineWidth: 0.5)
                        }
                        for item in heat where map.rooms.indices.contains(item.room) {
                            context.fill(
                                rect(map.rooms[item.room]),
                                with: .color(item.status.color.opacity(min(0.6, 0.25 + 0.1 * Double(item.count)))))
                        }
                        for dot in map.dots {
                            let center = point(dot.point)
                            let quiet = dot.status == .idle || dot.status == .stale
                            let radius: CGFloat = quiet ? 2 : 4
                            let box = CGRect(
                                x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                            let mark = dot.status == .blocked ? Path(box) : Path(ellipseIn: box)
                            context.fill(mark, with: .color(quiet ? .dockMetadataText : dot.status.color))
                            context.stroke(mark, with: .color(.dockCanvas), lineWidth: 1)
                        }
                        let camera = point(map.camera)
                        context.stroke(
                            Path(ellipseIn: CGRect(x: camera.x - 6, y: camera.y - 6, width: 12, height: 12)),
                            with: .color(Color.dockAccent), lineWidth: 1.5)
                    }
                    .frame(width: width, height: spanZ * scale)
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { location in
                        control.flyTo?(
                            [map.minX + Float(location.x / scale), map.back + Float(location.y / scale)])
                    }
                    .dockPadding(8)
                }
                .help("Click to move the camera")
                .accessibilityElement()
                .accessibilityLabel("Office map, \(map.dots.count) bots")
                .accessibilityHint("Click a spot to move the camera there")
            }
        }
    }
}

// MARK: - Inspectors

struct OfficeInspectorHeader<Leading: View>: View {
    let title: String
    var subtitle: String?
    let onClose: () -> Void
    @ViewBuilder let leading: () -> Leading

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            DockIconButton(icon: .arrowLeft, label: "Back to Office desk", action: onClose)
            leading()
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .dockFont(.navigation, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                    .lineLimit(2)
                if let subtitle {
                    Text(subtitle)
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockSecondaryText)
                }
            }
            Spacer()
        }
        .dockPadding(.horizontal, 14)
        .dockPadding(.vertical, 12)
    }
}

private struct OfficeAgentInspector: View {
    let agent: OfficePreviewAgentPresentation
    let bot: BotSummary?
    let avatarData: Data?
    let status: OfficeAgentStatus
    let isDataCurrent: Bool
    let canAssignTasks: Bool
    let assignableTasks: [KanbanTaskSummary]
    let activityBySession: [ProfileScopedID: [LatestActivityItem]]
    let handoffTitles: [String: String]
    let timelineSessions: Set<ProfileScopedID>
    let onOpenTimeline: (ProfileScopedID) -> Void
    let onOpenSession: (String) -> Void
    let onAssignTask: (KanbanTaskSummary) -> Void
    let actions: OfficeWorkActions
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OfficeInspectorHeader(
                title: agent.displayName,
                subtitle: [
                    bot == nil && agent.mainSession != nil ? "Main session" : "Bot",
                    status == .stale ? "Status not current" : agent.availabilityLabel,
                ].joined(separator: " · "),
                onClose: onClose
            ) {
                ZStack(alignment: .bottomTrailing) {
                    if let bot {
                        BotAvatarView(bot: bot, imageData: avatarData, size: 34, mood: status.botMood)
                    } else {
                        DockIcon(.cpu)
                            .dockFont(size: 15)
                            .foregroundStyle(Color.dockAccent)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(Color.dockControlSurface))
                    }
                    OfficeStatusDot(status: status, size: 10)
                        .overlay(Circle().stroke(Color.dockCanvas, lineWidth: 2))
                }
            }
            Divider().overlay(Color.dockBorderLight)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let bot { OfficeBotActions(bot: bot, actions: actions).id(bot.id) }
                    if let session = agent.mainSession, bot == nil {
                        sessionContent(session)
                    } else {
                        if !agent.reportedWork.isEmpty {
                            OfficeCard(title: "Active work", count: agent.reportedWork.count) {
                                if agent.liveWork?.title == nil, status == .blocked {
                                    Text("Blocking session details unavailable.")
                                        .dockFont(.metadata)
                                        .foregroundStyle(Color.dockSecondaryText)
                                }
                                ForEach(agent.reportedWork) { work in
                                    if work.id != agent.reportedWork.first?.id { Divider() }
                                    workRow(work)
                                }
                            }
                        } else if agent.liveWork != nil {
                            OfficeCard(title: "Current work") { liveWorkContent }
                        }
                        taskContent
                    }
                }
                .dockPadding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func workRow(_ work: BotLiveWork) -> some View {
        let target = work.sessionID.map { ProfileScopedID(profileID: work.profileID, resourceID: $0) }
        let recent = target.flatMap { activityBySession[$0] } ?? []
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(work.title ?? "Activity details unavailable")
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                let state: OfficeAgentStatus = work.status == .blocked ? .blocked : .working
                DockStatusPill(tone: state.tone, text: state.label, symbol: state.symbol).fixedSize()
            }
            if let detail = work.detail {
                Text(detail)
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText)
                    .textSelection(.enabled)
            }
            if let origin = work.originSessionID {
                Label(
                    handoffTitles[origin].map { "Handed off from \($0)" } ?? "Bot handoff",
                    icon: .arrowBendUpRight
                )
                .dockFont(.metadata)
                .foregroundStyle(Color.dockSecondaryText)
            }
            ForEach(recent.prefix(3)) { activity in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(activity.activityName)
                        .foregroundStyle(Color.dockSecondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(activity.timestamp, style: .time)
                        .monospacedDigit()
                        .foregroundStyle(Color.dockMetadataText)
                }
                .dockFont(.metadata)
            }
            if let target, timelineSessions.contains(target) {
                Button {
                    onOpenTimeline(target)
                } label: {
                    Label("Open session timeline", icon: .arrowUpRight)
                }
                .buttonStyle(.dockLink)
                .accessibilityHint("Opens the conversation and its Timeline inspector")
            }
        }
    }

    @ViewBuilder
    private func sessionContent(_ session: OfficeMainSession) -> some View {
        Button {
            onOpenSession(session.id)
        } label: {
            Label("Open conversation", icon: .chats)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.dockPrimary)
        .tint(Color.dockAccent)
        OfficeCard(title: "Current work") {
            liveWorkContent
            Text(session.isCurrent ? "Current conversation" : "Background conversation")
                .dockFont(.metadata)
                .foregroundStyle(Color.dockSecondaryText)
        }
        OfficeCard(title: "Recent activity") {
            if session.activities.isEmpty {
                Text("No recent activity available.")
                    .dockFont(.body)
                    .foregroundStyle(Color.dockSecondaryText)
            }
            ForEach(session.activities) { activity in
                HStack(alignment: .firstTextBaseline) {
                    Text(activity.name)
                        .dockFont(.body)
                        .foregroundStyle(Color.dockPrimaryText)
                    Spacer(minLength: 8)
                    Text(activity.timestamp, style: .time)
                        .dockFont(.metadata).monospacedDigit()
                        .foregroundStyle(Color.dockMetadataText)
                }
            }
        }
    }

    @ViewBuilder
    private var liveWorkContent: some View {
        Text(agent.monitorTitle)
            .dockFont(.body, weight: .semibold)
            .foregroundStyle(Color.dockPrimaryText)
            .textSelection(.enabled)
        if let detail = agent.liveWork?.detail {
            Text(detail)
                .dockFont(.metadata)
                .foregroundStyle(Color.dockSecondaryText)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private var taskContent: some View {
        if let task = agent.taskData {
            OfficeCard(title: agent.liveWork == nil ? "Current task" : "Kanban task") {
                HStack(spacing: 6) {
                    DockStatusPill(
                        tone: OfficeBoardInspector.status(for: task.lane).tone, text: task.status.capitalized,
                        symbol: OfficeBoardInspector.status(for: task.lane).symbol)
                    KanbanTenantPill(tenant: task.tenant)
                    if let priority = task.priority, !priority.isEmpty {
                        TaskPriorityBars(priority: priority, showsValue: true)
                            .dockFont(.compactStatus, weight: .medium)
                    }
                }
                Text(task.title)
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if let step = task.currentStepKey ?? task.latestEventNote {
                    Label(step.replacingOccurrences(of: "_", with: " "), icon: .arrowBendUpRight)
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockSecondaryText)
                }
                if task.lane == .running, let started = task.startedAt {
                    Label {
                        Text("Running for ") + Text(started, style: .relative)
                    } icon: {
                        DockIcon(.clock)
                    }
                    .dockFont(.metadata).monospacedDigit()
                    .foregroundStyle(Color.dockSecondaryText)
                }
                if let work = agent.work, agent.liveWork == nil {
                    OfficeField(label: "Work", value: "\(work.kind.title) · \(work.evidence)")
                }
                OfficeTaskFields(task: task, showsStatus: false)
                OfficeTaskActionRow(taskID: task.id, actions: actions)
            }
        }
        // Hidden when there is nothing Hermes would let this bot take on.
        if canAssignTasks, !assignableTasks.isEmpty {
            DockMenu(outlined: true) {
                ForEach(assignableTasks) { task in Button(task.title) { onAssignTask(task) } }
            } label: {
                DockIconLabel("Assign a task", icon: .plusCircle)
            }
            .disabled(!isDataCurrent)
            .dockButtonSize(.compact)
            .help("Choose an unassigned Kanban task; confirm through Hermes.")
        }
        if agent.tasks.count > 1 {
            OfficeCard(title: "Other assigned tasks", count: agent.tasks.count - 1) {
                ForEach(Array(agent.tasks.dropFirst())) { task in
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 8) {
                            OfficeTaskFields(task: task)
                            OfficeTaskActionRow(taskID: task.id, actions: actions)
                        }
                        .dockPadding(.top, 6)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            OfficeStatusDot(status: OfficeBoardInspector.status(for: task.lane))
                            Text(task.title)
                                .dockFont(.body)
                                .foregroundStyle(Color.dockPrimaryText)
                                .lineLimit(2)
                            KanbanTenantPill(tenant: task.tenant)
                        }
                        .help(task.status.capitalized)
                    }
                    .disclosureGroupStyle(DockDisclosureGroupStyle())
                }
            }
        }
    }
}

struct OfficeBoardInspector: View {
    let lanes: [OfficePreviewBoardLane]
    let isCurrent: Bool
    var actions = OfficeWorkActions()
    var draggableTaskIDs: Set<String> = []
    var focusLane: OfficePreviewLane? = nil
    var focusToken = 0
    @State private var expandedLanes: Set<OfficePreviewLane> = [.blocked, .running]
    @State private var selectedTaskID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !isCurrent {
                Text(lanes.allSatisfy { $0.tasks.isEmpty } ? "Kanban is unavailable" : "Last reported tasks")
                    .dockFont(.body, weight: .medium)
                    .foregroundStyle(Color.dockSecondaryText)
                    .dockPadding(14)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        let populated = lanes.filter { !$0.tasks.isEmpty }.sorted { $0.lane.rank < $1.lane.rank }
                        if isCurrent && populated.isEmpty {
                            Text("No Kanban tasks reported.").dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                        }
                        ForEach(populated) { lane in laneCard(lane).id(lane.lane) }
                    }
                    .dockPadding(14)
                }
                .onChange(of: focusToken, initial: true) { _, _ in
                    guard let focusLane else { return }
                    expandedLanes.insert(focusLane)
                    proxy.scrollTo(focusLane, anchor: .top)
                }
            }
        }
    }

    private func laneCard(_ lane: OfficePreviewBoardLane) -> some View {
        let expanded = expandedLanes.contains(lane.lane)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if expanded { expandedLanes.remove(lane.lane) } else { expandedLanes.insert(lane.lane) }
            } label: {
                HStack(spacing: 8) {
                    let state = Self.status(for: lane.lane)
                    DockIcon(state.symbol, size: 14, color: state.color)
                    Text(lane.lane.rawValue.capitalized)
                        .dockFont(.body, weight: .semibold)
                        .foregroundStyle(Color.dockPrimaryText)
                    Spacer()
                    Text("\(lane.tasks.count)")
                        .monospacedDigit()
                        .dockStatusPill(tint: state.tone.pillTint)
                    DockIcon(.caretRight)
                        .dockFont(.compactStatus, weight: .semibold)
                        .foregroundStyle(Color.dockMetadataText)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .dockPadding(.horizontal, 10)
                .frame(height: 34)
                .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            if expanded {
                VStack(alignment: .leading, spacing: 6) {
                    if lane.tasks.isEmpty {
                        Text("No tasks").dockFont(.body).foregroundStyle(Color.dockMetadataText)
                    }
                    ForEach(lane.tasks) { task in
                        Divider()
                        taskRow(task)
                    }
                }
                .dockPadding([.horizontal, .bottom], 10)
            }
        }
        .dockCard(padding: 0)
    }

    private func taskRow(_ task: OfficePreviewTaskData) -> some View {
        let expanded = selectedTaskID == task.id
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                selectedTaskID = expanded ? nil : task.id
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(task.title)
                        .dockFont(.body, weight: .semibold)
                        .foregroundStyle(Color.dockPrimaryText)
                        .lineLimit(expanded ? nil : 2)
                        .multilineTextAlignment(.leading)
                    KanbanTenantPill(tenant: task.tenant)
                    HStack(spacing: 6) {
                        if let priority = task.priority, !priority.isEmpty {
                            TaskPriorityBars(priority: priority, showsValue: true)
                        }
                        Text(task.assignee.flatMap { $0.isEmpty ? nil : $0 } ?? "Unassigned")
                            .foregroundStyle(Color.dockMetadataText)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if let step = task.currentStepKey {
                            Text(step.replacingOccurrences(of: "_", with: " "))
                                .foregroundStyle(Color.dockMetadataText)
                                .lineLimit(1)
                        }
                    }
                    .dockFont(.compactStatus, weight: .medium)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .officeRowInset()
            }
            .buttonStyle(.dockHover)
            .accessibilityHint(expanded ? "Hides task details" : "Shows task details and actions")
            .officeTaskDrag(draggableTaskIDs.contains(task.id) ? task : nil)
            if expanded {
                OfficeTaskFields(task: task).dockPadding(.horizontal, DockSpacing.control)
                OfficeTaskActionRow(taskID: task.id, actions: actions).dockPadding(.horizontal, DockSpacing.control)
            }
        }
        .dockListRow(isHighlighted: expanded)
    }

    static func status(for lane: OfficePreviewLane) -> OfficeAgentStatus {
        switch lane {
        case .running: .working
        case .review: .reviewing
        case .blocked, .unknown: .blocked
        case .done: .idle
        case .triage, .todo, .ready, .scheduled: .queued
        }
    }
}

extension View {
    /// Lets an assignable task be dragged onto a bot in the scene.
    @ViewBuilder
    fileprivate func officeTaskDrag(_ task: OfficePreviewTaskData?) -> some View {
        if let task {
            draggable(OfficePreviewARView.taskDragPrefix + task.id) {
                Text(task.title).dockFont(.body, weight: .semibold).lineLimit(1).dockPadding(8).dockCard(padding: 0)
            }
            .help("Drag onto a bot in the office to assign")
        } else {
            self
        }
    }
}

private struct OfficeCard<Content: View>: View {
    let title: String
    var count: Int?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title)
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                if let count {
                    Text(count.formatted())
                        .dockFont(.metadata, weight: .medium).monospacedDigit()
                        .foregroundStyle(Color.dockMetadataText)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dockCard(padding: 12)
    }
}

/// Chat and quick message for the selected bot. Both stay hidden when the host cannot
/// reach them, so the inspector never shows a control that does nothing.
private struct OfficeBotActions: View {
    let bot: BotSummary
    let actions: OfficeWorkActions
    @State private var draft = ""
    @State private var isSending = false
    @State private var error: String?
    @State private var sentAt: Date?
    @FocusState private var isFocused: Bool
    @Environment(\.dockWorkspaceScale) private var scale

    var body: some View {
        if actions.openBotChat != nil || actions.sendToBot != nil {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: DockSpacing.control) {
                    if actions.sendToBot != nil { composer }
                    if let openChat = actions.openBotChat {
                        Button {
                            openChat(bot)
                        } label: {
                            DockIconLabel(
                                actions.sendToBot == nil ? "Chat with \(bot.name)" : "Chat", icon: .chatCircle
                            )
                            .frame(maxWidth: actions.sendToBot == nil ? .infinity : nil)
                        }
                        .buttonStyle(.dockSecondary)
                        .help("Open \(bot.name)'s chat in the side panel")
                    }
                }
                // The field takes the button's skin height, so the row reads as one control group.
                .fixedSize(horizontal: false, vertical: true)
                if let error {
                    Text(error).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).lineLimit(2)
                } else if let sentAt {
                    (Text("Sent ") + Text(sentAt, style: .relative) + Text(" ago in a new session"))
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockMetadataText)
                }
            }
            .dockButtonSize(.compact)
        }
    }

    private var canSend: Bool {
        !isSending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var composer: some View {
        HStack(spacing: 6) {
            TextField("Message \(bot.name)…", text: $draft)
                .textFieldStyle(.plain)
                .dockFont(.body)
                .focused($isFocused)
                .onSubmit(send)
                .disabled(isSending)
                .accessibilityLabel("Message \(bot.name)")
            DockIconButton(
                icon: .arrowUp, label: "Send message to \(bot.name)", isProminent: canSend, isBusy: isSending,
                size: 22, style: DockThemePalette(theme: DockThemeRuntime.current), action: send
            )
            .disabled(!canSend)
            .opacity(canSend || isSending ? 1 : 0.75)
        }
        .dockPadding(.leading, 10)
        .dockPadding(.trailing, 2)
        .frame(minHeight: DockWorkspaceScale.points(DockButtonSize.compact.height, scale: scale), maxHeight: .infinity)
        .background(DockThemeShape(cornerRadius: DockLayout.controlRadius).fill(Color.dockControlSurface))
        .overlay {
            DockThemeShape(cornerRadius: DockLayout.controlRadius)
                .stroke(isFocused ? Color.dockBorderStrong : Color.dockBorderLight, lineWidth: DockLayout.hairline)
        }
        .help("Starts a new session with this bot. Open its chat to follow the reply.")
    }

    private func send() {
        guard canSend, let sendToBot = actions.sendToBot else { return }
        isSending = true
        error = nil
        sendToBot(draft, bot) { failure in
            isSending = false
            error = failure
            if failure == nil {
                draft = ""
                sentAt = .now
            }
        }
    }
}

/// Kanban commands for one task. The host has already
/// filtered the commands by Hermes capability and routes each through its confirmation.
private struct OfficeTaskActionRow: View {
    let taskID: String
    let actions: OfficeWorkActions

    var body: some View {
        let commands = actions.taskCommands(taskID)
        if !commands.isEmpty {
            HStack(spacing: DockSpacing.control) {
                DockMenu(outlined: true) {
                    ForEach(commands) { command in
                        Button(
                            command.title, icon: command.icon, role: command.isDestructive ? .destructive : nil,
                            action: command.run
                        )
                        .disabled(command.isDisabled)
                    }
                } label: {
                    DockIconLabel("Task actions", icon: .dotsThree)
                }
                .help("Change this task through Hermes Kanban")
                Spacer(minLength: 0)
            }
            .dockButtonSize(.compact)
        }
    }
}

/// A task's description, clamped with Show more, and its reference fields behind a
/// Details disclosure so the card leads with what the task is.
private struct OfficeTaskFields: View {
    let task: OfficePreviewTaskData
    var showsStatus = true
    @State private var showsFullDetail = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let value = task.detail, !value.isEmpty {
                Text(value)
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText)
                    .lineLimit(showsFullDetail ? nil : 3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if value.count > 140 || value.contains("\n") {
                    Button(showsFullDetail ? "Show less" : "Show more") { showsFullDetail.toggle() }
                        .buttonStyle(.dockLink)
                        .dockFont(.metadata)
                }
            }
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 6) {
                    if showsStatus { OfficeField(label: "Status", value: task.status) }
                    OfficeField(label: "Task ID", value: task.id)
                    OfficeField(label: "Assignee", value: task.assignee ?? "Unassigned")
                    if let value = task.boardSlug { OfficeField(label: "Board", value: value) }
                    if let value = task.priority { OfficeField(label: "Priority", value: value) }
                    if let value = task.currentStepKey { OfficeField(label: "Reported step", value: value) }
                    if let value = task.latestEventKind { OfficeField(label: "Latest event", value: value) }
                    if let value = task.latestEventNote { OfficeField(label: "Event detail", value: value) }
                }
                .dockPadding(.top, 4)
            } label: {
                Text("Details")
                    .dockFont(.metadata, weight: .medium)
                    .foregroundStyle(Color.dockSecondaryText)
            }
            .disclosureGroupStyle(DockDisclosureGroupStyle())
        }
    }
}

private struct OfficeField: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .dockFont(.metadata)
                .foregroundStyle(Color.dockMetadataText)
                .frame(width: 88, alignment: .leading)
            Text(value)
                .dockFont(.metadata)
                .foregroundStyle(Color.dockPrimaryText)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }
}
