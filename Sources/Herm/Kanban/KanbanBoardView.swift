import AppKit
import Combine
import SwiftUI

#if DEBUG
    @MainActor
    final class KanbanCardEvaluations {
        var counts: [String: Int] = [:]
    }

    private struct KanbanCardEvaluationsKey: EnvironmentKey {
        static let defaultValue: KanbanCardEvaluations? = nil
    }

    extension EnvironmentValues {
        var kanbanCardEvaluations: KanbanCardEvaluations? {
            get { self[KanbanCardEvaluationsKey.self] }
            set { self[KanbanCardEvaluationsKey.self] = newValue }
        }
    }
#endif

/// Card actions the adapter currently supports. Values, not the model, so the
/// board can skip re-rendering when unrelated control-center state publishes.
struct KanbanCardActionAvailability: Equatable {
    var details = true
    var edit = false
    var complete = false
    var block = false
    var unblock = false
    var archive = false
    var delete = false
    /// Triage/Todo/Ready lane drops.
    var move = false
    /// One-step assign/reassign to a bot profile.
    var assign = false

    func destinations(for status: String) -> [KanbanLane] {
        KanbanLane.allCases.filter { lane in
            switch KanbanBoardPresentation.dropOutcome(taskStatus: status, target: lane) {
            case .move: return move
            case .confirm(.complete): return complete
            case .confirm(.block): return block
            default: return false
            }
        }
    }
}

/// The Kanban lanes and cards. The board takes plain values and is compared
/// with `.equatable()`, so streaming, polling, and hover elsewhere in the
/// workspace do not re-evaluate hundreds of cards. Each lane scrolls
/// vertically on its own; the board scrolls horizontally.
struct KanbanBoardView: View, Equatable {
    static let laneWidth: CGFloat = 272
    static let railWidth: CGFloat = 48

    let tasks: [KanbanTaskSummary]
    let bots: [BotSummary]
    let visibleBots: [BotSummary]
    let avatarImages: [String: Data]
    let selectedTaskID: String?
    var selectedBoardSlug: String? = nil
    var isLoadingBoard = false
    var unblockTaskIDs: Set<String> = []
    let actions: KanbanCardActionAvailability
    /// Pending per-task Kanban action IDs (`kanban.<action>:<task>`).
    let pendingActionIDs: Set<String>
    let loadingDetailTaskID: String?
    let onSelect: (KanbanTaskSummary) -> Void
    let onAction: (KanbanTaskSummary, KanbanTaskAction) -> Void
    let onDrop: @MainActor (KanbanTaskSummary, KanbanLane) -> Void
    /// `nil` unassigns.
    let onAssign: (KanbanTaskSummary, String?) -> Void
    var onEdit: (KanbanTaskSummary) -> Void = { _ in }
    var gateways: [String: GatewayPagePicker.Option] = [:]
    var originalTaskIDs: [String: String] = [:]
    var verifiedTaskRoutes: Set<String> = []

    @MainActor private final class BoardCache {
        var inputs: ([KanbanTaskSummary], [BotSummary], [BotSummary])?
        var snapshot: KanbanBoardPresentation.Snapshot?

        func resolve(_ tasks: [KanbanTaskSummary], _ bots: [BotSummary], _ visible: [BotSummary])
            -> KanbanBoardPresentation.Snapshot
        {
            if let inputs, let snapshot, inputs == (tasks, bots, visible) { return snapshot }
            let value = KanbanBoardPresentation.makeSnapshot(tasks: tasks, bots: bots, visibleBots: visible)
            inputs = (tasks, bots, visible)
            snapshot = value
            return value
        }
    }
    @State private var filter = KanbanBoardFilter()
    @State private var layout = KanbanLayout.board
    @State private var boardCache = BoardCache()
    @State private var expansion = KanbanLaneExpansionState()
    @State private var drag = KanbanDragController()
    @Environment(\.chatContextRouter) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func == (lhs: KanbanBoardView, rhs: KanbanBoardView) -> Bool {
        lhs.selectedTaskID == rhs.selectedTaskID
            && lhs.selectedBoardSlug == rhs.selectedBoardSlug
            && lhs.isLoadingBoard == rhs.isLoadingBoard
            && lhs.unblockTaskIDs == rhs.unblockTaskIDs
            && lhs.loadingDetailTaskID == rhs.loadingDetailTaskID
            && lhs.actions == rhs.actions
            && lhs.pendingActionIDs == rhs.pendingActionIDs
            && lhs.tasks == rhs.tasks
            && lhs.bots == rhs.bots
            && lhs.visibleBots == rhs.visibleBots
            && lhs.avatarImages == rhs.avatarImages
            && lhs.gateways == rhs.gateways
            && lhs.originalTaskIDs == rhs.originalTaskIDs
            && lhs.verifiedTaskRoutes == rhs.verifiedTaskRoutes
    }

    // The host scopes the router to this workspace. Secondary routers have no
    // primary control; resolve only by model identity, never by slug or task ID.
    private var traceControl: ControlCenterModel? {
        guard selectedTaskID != nil, layout == .board, gateways.isEmpty, let router else { return nil }
        if let control = router.control { return control }
        guard let model = router.workspaceModel else { return nil }
        return GatewayWorkspaces.shared.workspaces.first { $0.model === model }?.control
    }

    var body: some View {
        let visible = filter.apply(to: tasks, originalIDs: originalTaskIDs) { gateways[$0]?.name }
        let snapshot = boardCache.resolve(visible, bots, visibleBots)
        return VStack(spacing: 10) {
            KanbanBoardTools(filter: $filter, layout: $layout, shown: visible.count, total: tasks.count)
            TimelineView(.periodic(from: .now, by: 60)) { context in
                if isLoadingBoard {
                    DockLoadingState(title: "Loading board…", detail: "Reading Kanban tasks from Hermes.")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if visible.isEmpty && filter != KanbanBoardFilter() {
                    DockEmptyState(
                        title: "No matching tasks", detail: "Try another search or focus.", icon: .magnifyingGlass
                    ) {
                        Button("Reset search and focus") { filter = KanbanBoardFilter() }
                            .buttonStyle(.dockLink)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if layout == .list {
                    taskList(visible, snapshot: snapshot, now: context.date)
                } else {
                    ScrollViewReader { proxy in
                        KanbanTraceReader(control: traceControl, selection: selectedTaskID, visible: visible) { trace in
                            if let trace {
                                KanbanTraceBar(trace: trace) { task in
                                    expansion.expand(KanbanBoardPresentation.lane(for: task.status), hasTasks: true)
                                    onSelect(task)
                                }
                            }
                            lanes(snapshot, now: context.date, trace: trace)
                                .onChange(of: selectedTaskID) { _, id in
                                    guard let id, let task = visible.first(where: { $0.id == id }) else { return }
                                    // The lane and its lazy rows scroll on independent axes.
                                    proxy.scrollTo(KanbanBoardPresentation.lane(for: task.status))
                                    proxy.scrollTo(id)
                                }
                        }
                    }
                }
            }
        }
        .onChange(of: selectedBoardSlug) { filter = KanbanBoardFilter() }
        .onAppear { syncDrag(visible) }
        .onChange(of: visible) { _, tasks in
            syncDrag(tasks)
            // Hermes answered: the card is in its new lane, or the move failed.
            if let placement = drag.placement,
                tasks.contains(where: {
                    $0.id == placement.taskID && KanbanBoardPresentation.lane(for: $0.status) == placement.lane
                }) || !drag.isPending(placement.taskID)
            {
                withAnimation(motion) { drag.placement = nil }
            }
        }
        .onChange(of: pendingActionIDs) {
            syncDrag(visible)
            guard let placement = drag.placement, !drag.isPending(placement.taskID) else { return }
            // A failed move may not change the board, so do not wait for a refresh forever.
            Task {
                try? await Task.sleep(for: .seconds(2))
                if drag.placement == placement { withAnimation(motion) { drag.placement = nil } }
            }
        }
        .onChange(of: verifiedTaskRoutes) { syncDrag(visible) }
        .onChange(of: reduceMotion) { syncDrag(visible) }
    }

    private func taskList(
        _ tasks: [KanbanTaskSummary], snapshot: KanbanBoardPresentation.Snapshot, now: Date
    ) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(tasks) { task in
                    card(
                        task, lane: KanbanBoardPresentation.lane(for: task.status),
                        snapshot: snapshot, now: now, draggable: false)
                    Divider()
                }
            }
        }
        .overlay {
            if tasks.isEmpty { DockEmptyState(title: "No tasks to show", icon: .listChecks) }
        }
    }

    private func lanes(_ base: KanbanBoardPresentation.Snapshot, now: Date, trace: KanbanBoardTrace?) -> some View {
        var snapshot = base
        if let placement = drag.placement {
            snapshot = snapshot.placing(placement.taskID, in: placement.lane, at: placement.index)
        }
        return ScrollView(.horizontal, showsIndicators: true) {
            HStack(alignment: .top, spacing: 10) {
                ForEach(KanbanLane.allCases) { lane in
                    let laneTasks = snapshot.tasks(in: lane)
                    Group {
                        if expansion.isExpanded(lane, hasTasks: !laneTasks.isEmpty) {
                            expandedLane(lane, tasks: laneTasks, snapshot: snapshot, now: now, trace: trace)
                        } else {
                            KanbanLaneRail(lane: lane, count: laneTasks.count, isDropTarget: drag.target == lane) {
                                expansion.expand(lane, hasTasks: !laneTasks.isEmpty)
                            }
                        }
                    }
                    .id(lane)
                    .animation(motion, value: drag.target == lane)
                    .onGeometryChange(for: CGRect.self) {
                        $0.frame(in: .named(KanbanDragController.space))
                    } action: { [drag] in
                        drag.laneFrames[lane] = $0
                    }
                }
            }
            .padding(.top, trace?.hasTargets == true ? KanbanTraceWires.headerSpace : 0)
            .padding(.horizontal, trace?.hasTargets == true ? 5 : 0)
            .overlayPreferenceValue(KanbanTraceAnchors.self) { anchors in
                if let trace, trace.hasTargets, drag.session == nil, drag.placement == nil {
                    KanbanTraceWires(trace: trace, anchors: anchors)
                }
            }
            .dockPadding(.bottom, 8)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .overlay(alignment: .topLeading) {
            if let session = drag.session {
                KanbanDragGhost(controller: drag, session: session) {
                    card(
                        session.task, lane: session.source, snapshot: snapshot, now: now, draggable: false)
                }
                .id(session.task.id)
            }
        }
        .coordinateSpace(name: KanbanDragController.space)
    }

    private var motion: Animation? {
        reduceMotion || !DockThemeStyle.current.animates ? nil : .dockEase(duration: 0.22)
    }

    private func syncDrag(_ tasks: [KanbanTaskSummary]) {
        drag.tasks = tasks
        drag.pendingActionIDs = pendingActionIDs
        drag.motion = motion
        drag.drop = onDrop
    }

    private func card(
        _ task: KanbanTaskSummary,
        lane: KanbanLane,
        snapshot: KanbanBoardPresentation.Snapshot,
        now: Date,
        draggable: Bool,
        isLifted: Bool = false
    ) -> some View {
        KanbanTaskCard(
            task: task,
            lane: lane,
            bot: snapshot.visibleBot(for: task.assignee),
            avatarData: snapshot.visibleBot(for: task.assignee).flatMap { avatarImages[$0.id] },
            isSelected: selectedTaskID == task.id,
            activityLabel: (task.latestEventAt ?? task.startedAt).map {
                KanbanBoardPresentation.compactAge(since: $0, now: now)
            } ?? "No activity",
            actions: cardActions(for: task),
            pendingActionIDs: pendingActionIDs.filter { $0.hasSuffix(":\(task.id)") },
            isLoadingDetail: loadingDetailTaskID == task.id,
            assignableBots: bots,
            isLifted: isLifted, isList: layout == .list,
            drag: draggable ? drag : nil,
            onSelect: onSelect,
            onAction: onAction,
            onMove: onDrop,
            onAssign: onAssign, onEdit: onEdit, gateway: gateways[task.id], originalID: originalTaskIDs[task.id]
        )
        .equatable()
    }

    private func expandedLane(
        _ lane: KanbanLane,
        tasks laneTasks: [KanbanTaskSummary],
        snapshot: KanbanBoardPresentation.Snapshot,
        now: Date,
        trace: KanbanBoardTrace?
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                DockStatusIcon(state: lane.statusIconState, size: 13, animates: false)
                Text(lane.rawValue)
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                    .lineLimit(1)
                Text("\(laneTasks.count)").dockStatusPill(tint: lane.tone.pillTint)
                Spacer(minLength: 4)
                Button {
                    expansion.collapse(lane, hasTasks: !laneTasks.isEmpty)
                } label: {
                    DockIcon(.caretLeft)
                        .dockFont(.compactStatus, weight: .bold)
                        .foregroundStyle(Color.dockMetadataText)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.dockHover)
                .help("Collapse \(lane.rawValue) lane")
                .accessibilityLabel("Collapse \(lane.rawValue) lane")
            }
            .dockPadding(.leading, 10)
            .dockPadding(.trailing, 4)
            .frame(height: 36)
            Rectangle().fill(lane.color.opacity(0.45)).frame(height: 1)

            let gapHeight = drag.target == lane ? drag.session?.size.height : nil
            if laneTasks.isEmpty && gapHeight == nil {
                VStack(alignment: .leading, spacing: 4) {
                    Text(lane.emptyTitle)
                        .dockFont(.body, weight: .semibold)
                        .foregroundStyle(Color.dockSecondaryText)
                    Text(lane.emptyDetail)
                        .dockFont(.body)
                        .foregroundStyle(Color.dockMetadataText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .dockPadding(12)
                Spacer(minLength: 0)
            } else {
                let rows = KanbanLaneRow.rows(laneTasks, gapHeight: gapHeight, at: drag.insertion)
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: KanbanDragController.cardSpacing) {
                        ForEach(rows) { row in
                            Group {
                                switch row {
                                case .card(let task):
                                    let role = trace?.role(for: task.id)
                                    sourceAwareCard(task, lane: lane, snapshot: snapshot, now: now)
                                        .anchorPreference(key: KanbanTraceAnchors.self, value: .bounds) { bounds in
                                            role != nil || task.id == trace?.current.id ? [task.id: bounds] : [:]
                                        }
                                        .accessibilityValue(role.map { "Selected task: \($0) this card" } ?? "")
                                case .gap(let height): KanbanDropSlot(height: height, tint: lane.color)
                                }
                            }
                            .onGeometryChange(for: CGRect.self) {
                                $0.frame(in: .named(KanbanDragController.space))
                            } action: { [drag] in
                                drag.rowFrames[row.id] = $0
                            }
                        }
                    }
                    .animation(motion, value: rows.map(\.id))
                    .dockPadding(8)
                }
            }
        }
        .frame(width: Self.laneWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(lane.color.opacity(drag.target == lane ? 0.10 : 0))
        .clipShape(RoundedRectangle(cornerRadius: DockLayout.paneRadius, style: .continuous))
        .contentShape(Rectangle())
        .dockWell(
            .sunken, radius: DockLayout.paneRadius, role: .pane,
            stroke: drag.target == lane ? lane.color.opacity(0.7) : nil)
    }

    /// Keep the gesture's source at its original size so the lazy stack doesn't evict it mid-drag.
    private func sourceAwareCard(
        _ task: KanbanTaskSummary, lane: KanbanLane, snapshot: KanbanBoardPresentation.Snapshot, now: Date
    ) -> some View {
        let isLifted = drag.session?.task.id == task.id
        return card(
            task, lane: lane, snapshot: snapshot, now: now,
            draggable: Self.hasBoardRoute(task, selectedBoardSlug: selectedBoardSlug), isLifted: isLifted)
    }

    func cardActions(for task: KanbanTaskSummary) -> KanbanCardActionAvailability {
        var value = actions
        let hasRoute = Self.hasBoardRoute(task, selectedBoardSlug: selectedBoardSlug)
        let verified = verifiedTaskRoutes.contains(task.id)
        value.edit = value.edit && hasRoute
        value.delete = (value.delete || verified) && hasRoute
        value.move = value.move || verified
        value.unblock = value.unblock && unblockTaskIDs.contains(task.id)
        return value
    }

    static func hasBoardRoute(_ task: KanbanTaskSummary, selectedBoardSlug: String?) -> Bool {
        guard let board = task.boardSlug ?? selectedBoardSlug else { return false }
        return !board.isEmpty
    }
}

private enum KanbanLaneRow: Identifiable {
    case card(KanbanTaskSummary)
    case gap(CGFloat)

    var id: String {
        switch self {
        case .card(let task): task.id
        case .gap: KanbanDragController.gapID
        }
    }

    static func rows(_ tasks: [KanbanTaskSummary], gapHeight: CGFloat?, at index: Int) -> [KanbanLaneRow] {
        var rows = tasks.map(KanbanLaneRow.card)
        if let gapHeight { rows.insert(.gap(gapHeight), at: min(max(index, 0), rows.count)) }
        return rows
    }
}

/// A collapsed lane: a narrow full-height rail with the name stacked one
/// letter per line so the whole board stays in one scan line.
private struct KanbanLaneRail: View {
    let lane: KanbanLane
    let count: Int
    let isDropTarget: Bool
    let onExpand: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onExpand) {
            VStack(spacing: 8) {
                DockStatusIcon(state: lane.statusIconState, size: 13, animates: false)
                    .frame(height: 20)
                Text("\(count)")
                    .dockFont(.compactStatus, weight: .semibold, design: .monospaced)
                    .foregroundStyle(count > 0 ? lane.color : Color.dockMetadataText)
                Text(lane.rawValue)
                    .dockFont(.metadata, weight: .semibold)
                    .foregroundStyle(isHovered ? Color.dockPrimaryText : Color.dockSecondaryText)
                    .fixedSize()
                    .rotationEffect(.degrees(-90))
                    .frame(width: KanbanBoardView.railWidth, height: 90)
                DockIcon(.caretRight)
                    .dockFont(.metadata, weight: .bold)
                    .foregroundStyle(Color.dockMetadataText)
                Spacer(minLength: 0)
            }
            .dockPadding(.top, 8)
            .frame(width: KanbanBoardView.railWidth)
            .frame(maxHeight: .infinity, alignment: .top)
            .background(railBackground)
            .clipShape(RoundedRectangle(cornerRadius: DockLayout.paneRadius, style: .continuous))
            .overlay {
                if isDropTarget {
                    RoundedRectangle(cornerRadius: DockLayout.paneRadius, style: .continuous)
                        .stroke(lane.color.opacity(0.7), lineWidth: 1)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: DockLayout.paneRadius, style: .continuous))
        }
        .buttonStyle(.dockHover)
        .onHover { isHovered = $0 }
        .help("Expand \(lane.rawValue) lane")
        .accessibilityLabel("Expand \(lane.rawValue) lane, \(count) tasks")
    }

    private var railBackground: Color {
        if isDropTarget { return lane.color.opacity(0.10) }
        return isHovered ? Color.dockSurface2.opacity(0.7) : Color.dockSurface.opacity(0.20)
    }
}

private struct KanbanTaskCard: View, Equatable {
    let task: KanbanTaskSummary
    let lane: KanbanLane
    let bot: BotSummary?
    let avatarData: Data?
    let isSelected: Bool
    let activityLabel: String
    let actions: KanbanCardActionAvailability
    let pendingActionIDs: Set<String>
    let isLoadingDetail: Bool
    let assignableBots: [BotSummary]
    let isLifted: Bool
    let isList: Bool
    /// The board's drag controller; `nil` for the lifted copy, which is not interactive.
    let drag: KanbanDragController?
    let onSelect: (KanbanTaskSummary) -> Void
    let onAction: (KanbanTaskSummary, KanbanTaskAction) -> Void
    let onMove: @MainActor (KanbanTaskSummary, KanbanLane) -> Void
    let onAssign: (KanbanTaskSummary, String?) -> Void
    let onEdit: (KanbanTaskSummary) -> Void

    var gateway: GatewayPagePicker.Option?
    var originalID: String?

    // Hover is local so it re-renders one card, not the board.
    @State private var isHovered = false
    @State private var hasHovered = false
    @GestureState private var isDragging = false
    @FocusState private var hasKeyboardFocus: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    #if DEBUG
        @Environment(\.kanbanCardEvaluations) private var evaluations
    #endif

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.isSelected == rhs.isSelected
            && lhs.isLoadingDetail == rhs.isLoadingDetail
            && lhs.isLifted == rhs.isLifted
            && lhs.isList == rhs.isList
            && lhs.drag === rhs.drag
            && lhs.activityLabel == rhs.activityLabel
            && lhs.actions == rhs.actions
            && lhs.pendingActionIDs == rhs.pendingActionIDs
            && lhs.gateway == rhs.gateway
            && lhs.originalID == rhs.originalID
            && lhs.task == rhs.task
            && lhs.lane == rhs.lane
            && lhs.bot == rhs.bot
            && lhs.avatarData == rhs.avatarData
            && lhs.assignableBots == rhs.assignableBots
    }

    var body: some View {
        #if DEBUG
            let _ = evaluations.map { $0.counts[task.id, default: 0] += 1 }
        #endif
        let destinations = actions.destinations(for: task.status)
        let isDraggable = drag != nil && !destinations.isEmpty && !isMutationPending
        Group {
            if isList { listRow } else { boardCard }
        }
        .opacity(isLifted ? 0 : 1)
        .overlay {
            if isLifted {
                KanbanDropSlot(height: nil, tint: lane.color).allowsHitTesting(false)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: DockLayout.paneRadius, style: .continuous))
        .dockHoverable()
        .dockTapAction { onSelect(task) }
        .focusable(!isLifted)
        .focusEffectDisabled()
        .focused($hasKeyboardFocus)
        .overlay {
            if hasKeyboardFocus && !isLifted {
                RoundedRectangle(cornerRadius: DockLayout.paneRadius, style: .continuous)
                    .strokeBorder(Color.dockAccent, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .onKeyPress(keys: [.space, .return], phases: .down) { _ in
            onSelect(task)
            return .handled
        }
        .gesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .named(KanbanDragController.space))
                .updating($isDragging) { _, active, _ in active = true }
                .onChanged { [drag] in
                    drag?.dragChanged(
                        task: task, lane: lane, start: $0.startLocation, location: $0.location,
                        destinations: destinations)
                }
                .onEnded { [drag] _ in drag?.dragEnded(taskID: task.id) },
            including: isDraggable ? .all : .subviews
        )
        .onChange(of: isDragging) { _, active in
            if !active { cancelInterruptedDrag() }
        }
        .onDisappear(perform: cancelInterruptedDrag)
        // Attached after the tap/drag gestures so they cannot swallow the
        // click, and kept in the tree once hovered so losing hover while the
        // menu is open does not tear it down. Until then a static label stands
        // in, so scrolling never mounts a popover anchor per card.
        .overlay(alignment: .topTrailing) {
            Group {
                if hasHovered || voiceOverEnabled {
                    DockMenu {
                        actionMenu
                    } label: {
                        menuLabel
                    }
                    // `.borderlessButton` drops custom labels on macOS, leaving only the indicator.
                    .buttonStyle(.dockHover)
                    .disabled(isMutationPending)
                    .help("More Kanban actions")
                    .accessibilityLabel("More actions for \(task.title)")
                } else {
                    menuLabel.opacity(isMutationPending ? 0.4 : 1).accessibilityHidden(true)
                }
            }
            .fixedSize()
            .dockPadding(.top, 6)
            .dockPadding(.trailing, 6)
            .opacity(isLifted ? 0 : 1)
        }
        .onHover {
            isHovered = $0
            if $0 { hasHovered = true }
        }
        .modifier(
            DockDragCursor(
                isEnabled: isDraggable,
                isDragging: false
            )
        )
        .dockContextMenu { actionMenu }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityLabel(
            [task.title, lane.rawValue, task.tenant.map { "Tenant: \($0)" }].compactMap { $0 }.joined(separator: ", ")
        )
        .accessibilityAction { onSelect(task) }
    }

    private var listRow: some View {
        HStack(spacing: 10) {
            HStack(spacing: 5) {
                DockStatusIcon(state: lane.statusIconState, size: 13, animates: false)
                Text(lane.rawValue).foregroundStyle(lane.color)
            }
            .frame(width: 86, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(task.title)
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                HStack(spacing: 6) {
                    if let gateway {
                        GatewaySessionPill(name: gateway.name, isLocal: gateway.isLocal)
                    }
                    KanbanTenantPill(tenant: task.tenant)
                    Text(originalID ?? task.id).truncationMode(.middle)
                    if task.parentCount > 0 {
                        DockIconLabel("\(task.parentCount)", icon: .link)
                            .help("Depends on \(task.parentCount) tasks")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Group {
                if let priority = nonEmpty(task.priority) {
                    TaskPriorityBars(priority: priority, showsValue: true)
                } else {
                    Text("—").accessibilityLabel("No priority")
                }
            }
            .frame(width: 54, alignment: .leading)
            Group {
                if let assignee = nonEmpty(task.assignee) {
                    assigneeLabel(assignee)
                } else {
                    Text("Unassigned")
                }
            }
            .frame(width: 100, alignment: .leading)
            Text(activityLabel).frame(width: 70, alignment: .trailing)
        }
        .lineLimit(1)
        .dockFont(.metadata)
        .foregroundStyle(Color.dockMetadataText)
        .dockPadding(.trailing, 28)
        .dockListRow(isHighlighted: isSelected || isHovered)
    }

    private var boardCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(task.title)
                .dockFont(.body, weight: .semibold)
                .foregroundStyle(Color.dockPrimaryText)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .dockPadding(.trailing, 24)

            if let gateway {
                GatewaySessionPill(name: gateway.name, isLocal: gateway.isLocal)
            }

            KanbanTenantPill(tenant: task.tenant)

            // Format only mounted cards, and only the head of the body: two lines
            // never show more, and old boards can carry very large task bodies.
            let head = task.detail.map { String($0.prefix(600)) }
            if let summary = KanbanBoardPresentation.cardDetail(head) ?? nonEmpty(head) {
                Text(summary)
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 6) {
                if let priority = nonEmpty(task.priority) {
                    TaskPriorityBars(priority: priority, showsValue: true)
                }
                if let assignee = nonEmpty(task.assignee) {
                    assigneeLabel(assignee)
                } else {
                    Text("Unassigned")
                        .foregroundStyle(Color.dockMetadataText)
                }
                Spacer(minLength: 6)
                Text(activityLabel)
                    .foregroundStyle(Color.dockMetadataText)
                    .layoutPriority(1)
            }
            .dockFont(.compactStatus, weight: .medium)
            .lineLimit(1)
        }
        .dockPadding(.horizontal, 10)
        .dockPadding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dockCard(padding: 0, isActive: isHovered)
        .overlay {
            if isSelected {
                DockThemeShape(cornerRadius: DockLayout.paneRadius, role: .pane)
                    .stroke(Color.dockAccent.opacity(0.7), lineWidth: 1)
            }
        }
    }

    private var menuLabel: some View {
        Group {
            if isMutationPending {
                DockLoadingIndicator().controlSize(.mini)
            } else {
                Ph.dotsThree.image(size: 14, color: NSColor(Color.dockSecondaryText))
            }
        }
        .frame(width: 28, height: 22)
        .background(
            RoundedRectangle(cornerRadius: DockLayout.controlRadius - 2, style: .continuous).dockSurfaceFill(
                Color.dockSurface2.opacity(0.9))
        )
        .contentShape(Rectangle())
    }

    private func cancelInterruptedDrag() {
        guard let drag, let session = drag.session, session.task.id == task.id, session.source == lane else { return }
        // Gesture state also resets on a normal release. Give onEnded first claim to settle it.
        Task { @MainActor in drag.cancelDrag(session.id) }
    }

    private var isMutationPending: Bool { pendingActionIDs.contains { $0.hasSuffix(":\(task.id)") } }
    private var isAssignPending: Bool { pendingActionIDs.contains("kanban.reassign:\(task.id)") }

    private func assigneeLabel(_ assignee: String) -> some View {
        HStack(spacing: 4) {
            if let bot {
                BotAvatarView(bot: bot, imageData: avatarData, size: 14)
            } else {
                KanbanAssigneeInitialAvatar(assignee: assignee, size: 14)
            }
            Text(assignee)
                .foregroundStyle(Color.dockSecondaryText)
                .truncationMode(.tail)
        }
    }

    @ViewBuilder
    private var actionMenu: some View {
        if actions.details {
            Button("Details", icon: .fileText) { onSelect(task) }
                .disabled(isLoadingDetail)
        }
        Button("Copy task ID", icon: .copy) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(originalID ?? task.id, forType: .string)
        }
        if actions.edit {
            Button("Edit task…", icon: .pencilSimple) { onEdit(task) }
                .disabled(isMutationPending)
        }
        KanbanSendToChatMenu(task: task, originalID: originalID, gateway: gateway)
        let destinations = actions.destinations(for: task.status)
        if !destinations.isEmpty {
            DockMenu("Move to", icon: .arrowRight) {
                ForEach(destinations) { destination in
                    Button(destination.rawValue) { onMove(task, destination) }
                }
            }
            .disabled(isMutationPending)
        }
        if lane == .blocked, actions.unblock {
            actionButton("Retry task", icon: .arrowUUpLeft, action: .unblock)
        } else {
            if actions.complete { actionButton("Done", icon: .check, action: .complete) }
            if actions.block { actionButton("Block", icon: .pause, action: .block) }
        }
        if actions.archive { actionButton("Archive", icon: .archive, action: .archive) }
        if actions.assign, !assignableBots.isEmpty {
            Divider()
            DockMenu("Assign to", icon: .userCircle) {
                ForEach(assignableBots) { bot in
                    Button {
                        onAssign(task, bot.id)
                    } label: {
                        HStack(spacing: 8) {
                            BotMenuAvatar(bot: bot)
                            Text(bot.name)
                            if isAssigned(to: bot) { DockIcon(.check, size: 12, color: Color.dockPrimaryText) }
                        }
                    }
                    .disabled(isAssigned(to: bot))
                }
                if nonEmpty(task.assignee) != nil {
                    Divider()
                    Button("Unassign", icon: .userMinus) { onAssign(task, nil) }
                }
            }
            .disabled(isAssignPending)
        }
        if actions.delete {
            Divider()
            Button("Delete task…", icon: .trash, role: .destructive) { onAction(task, .delete) }
                .disabled(isMutationPending)
        }
    }

    private func isAssigned(to bot: BotSummary) -> Bool {
        task.assignee?.caseInsensitiveCompare(bot.id) == .orderedSame
    }

    private func actionButton(_ title: String, icon: Ph, action: KanbanTaskAction) -> some View {
        Button(title, icon: icon) { onAction(task, action) }
            .disabled(pendingActionIDs.contains("kanban.\(action.rawValue):\(task.id)"))
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}

/// Uses the standard macOS grab cursors without leaving an entry on the
/// cursor stack when a card becomes disabled or leaves the view hierarchy.
struct DockDragCursor: ViewModifier {
    let isEnabled: Bool
    let isDragging: Bool

    @State private var isHovering = false
    @State private var hasPushedCursor = false

    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                isHovering = hovering
                refreshCursor()
            }
            .onChange(of: isDragging) { _, _ in refreshCursor() }
            .onChange(of: isEnabled) { _, _ in refreshCursor() }
            .onDisappear { removeCursor() }
    }

    private func refreshCursor() {
        removeCursor()
        guard isEnabled, isHovering else { return }
        (isDragging ? NSCursor.closedHand : NSCursor.openHand).push()
        hasPushedCursor = true
    }

    private func removeCursor() {
        guard hasPushedCursor else { return }
        NSCursor.pop()
        hasPushedCursor = false
    }
}

/// Initial-letter avatar for assignees without a Bot profile.
struct KanbanAssigneeInitialAvatar: View {
    let assignee: String
    var size: CGFloat = 30

    var body: some View {
        let color = DockAccentColor.identity(for: assignee).color
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(color.opacity(0.14))
            Text(String(assignee.prefix(1)).uppercased())
                .dockFont(size: size * 0.4, weight: .bold)
                .foregroundStyle(color)
        }
        .frame(width: size, height: size)
    }
}

/// A single set of lanes across gateways. Writes use the original task and gateway, not the combined row ID.
struct GatewayKanbanBoard: View {
    let sources: [GatewayReportSource]
    let onOpen: (GatewayReportSource, KanbanTaskSummary) -> Void
    @State private var boards: [String: GatewayBoard] = [:]
    @State private var isConfirmingDelete = false
    @State private var pendingDelete: DeleteRequest?

    struct DeleteRequest {
        let task: KanbanTaskSummary
        private let gatewayID: String
        private let owner: ObjectIdentifier
        private let binding: UInt64

        @MainActor init(source: GatewayReportSource, task: KanbanTaskSummary) {
            self.task = task
            gatewayID = source.id
            owner = ObjectIdentifier(source.control)
            binding = source.control.clientBindingGeneration
        }

        @MainActor func destination(in sources: [GatewayReportSource]) -> ControlCenterModel? {
            guard let model = sources.first(where: { $0.id == gatewayID })?.control,
                ObjectIdentifier(model) == owner, model.clientBindingGeneration == binding,
                model.canMutateKanbanTask(.delete, task: task, scoped: true),
                model.globalKanbanTasks.contains(where: { $0.taskIdentity == task.taskIdentity })
            else { return nil }
            return model
        }
    }

    private struct GatewayBoard: Equatable {
        let tasks: [KanbanTaskSummary]
        let moveReady: Bool
        let pending: Set<String>
    }

    static func scopedID(source: GatewayReportSource, task: KanbanTaskSummary) -> String {
        source.id + ":" + (task.boardSlug ?? "") + ":" + task.id
    }

    var body: some View {
        let rows = sources.flatMap { source in
            (boards[source.id]?.tasks ?? source.control.globalKanbanTasks).map { (source, $0) }
        }
        let routes = Dictionary(
            rows.map { (Self.scopedID(source: $0.0, task: $0.1), $0) },
            uniquingKeysWith: { first, _ in first })
        let tasks = routes.map { id, row in row.1.forCombinedBoard(id: id) }.sorted {
            let left = $0.latestEventAt ?? $0.startedAt ?? .distantPast
            let right = $1.latestEventAt ?? $1.startedAt ?? .distantPast
            return left == right ? $0.id < $1.id : left > right
        }
        let verified = Set(
            routes.compactMap { id, route in
                let (source, task) = route
                guard Self.canMove(task, ready: boards[source.id]?.moveReady == true) else { return nil as String? }
                return id
            })
        let pending = Set(
            routes.compactMap { id, route in
                let (source, task) = route
                return boards[source.id]?.pending.contains(source.control.kanbanWriteID(task)) == true
                    ? "kanban.move:\(id)" : nil
            })
        KanbanBoardView(
            tasks: tasks, bots: [], visibleBots: [], avatarImages: [:], selectedTaskID: nil,
            actions: .init(details: true), pendingActionIDs: pending, loadingDetailTaskID: nil,
            onSelect: { task in
                if let (source, original) = routes[task.id] { onOpen(source, original) }
            },
            onAction: { task, action in
                guard action == .delete, let (source, original) = routes[task.id],
                    source.control.canMutateKanbanTask(.delete, task: original, scoped: true)
                else { return }
                pendingDelete = DeleteRequest(source: source, task: original)
                isConfirmingDelete = true
            },
            onDrop: { task, lane in
                guard let (source, original) = routes[task.id] else { return }
                source.control.moveKanbanTask(original, to: lane, scope: .aggregate)
            },
            onAssign: { _, _ in },
            gateways: routes.mapValues { $0.0.option }, originalTaskIDs: routes.mapValues { $0.1.id },
            verifiedTaskRoutes: verified
        )
        .equatable()
        .dockConfirmation("Delete this Kanban task?", isPresented: $isConfirmingDelete, presenting: pendingDelete) {
            request in
            Button("Delete task", role: .destructive) {
                request.destination(in: sources)?.updateKanbanTask(request.task, action: .delete, scoped: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text(KanbanTaskAction.deleteWarning(for: request.task.title))
        }
        .onReceive(
            Publishers.MergeMany(
                sources.map { source in
                    Publishers.CombineLatest3(
                        source.control.$globalKanbanTasks,
                        source.control.$projectionRefreshStates.map {
                            ControlCenterModel.kanbanMoveReady($0["kanban.global"])
                        }.removeDuplicates(),
                        source.control.$pendingActionIDs
                    ).map { tasks, ready, pending in
                        (source.id, GatewayBoard(tasks: tasks, moveReady: ready, pending: pending))
                    }
                })
        ) { id, board in
            if boards[id] != board { boards[id] = board }
        }
    }

    static func canMove(_ task: KanbanTaskSummary, ready: Bool) -> Bool {
        ready && KanbanBoardView.hasBoardRoute(task, selectedBoardSlug: nil)
    }
}
