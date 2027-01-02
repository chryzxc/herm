import AppKit
import SwiftUI

/// Resolve the live task on the owning gateway, even if the list changed while the menu was open.
private struct GatewayTaskMoveOptions: View {
    let row: GatewayTaskOverview.Row
    @ObservedObject var control: ControlCenterModel

    var body: some View {
        TaskLinksReader(store: control.taskLinks) { _ in
            TaskMoveOptions(targets: row.moveTargets, onMove: row.move)
        }
    }
}

/// Only the open owner menu observes its gateway and roster.
private struct GatewayTaskOwnerOptions: View {
    let row: GatewayTaskOverview.Row
    @ObservedObject var control: ControlCenterModel
    @ObservedObject var roster: BotModeModel
    @ObservedObject private var links: TaskLinkStore

    init(row: GatewayTaskOverview.Row, control: ControlCenterModel, roster: BotModeModel) {
        self.row = row
        self.control = control
        self.roster = roster
        _links = ObservedObject(wrappedValue: control.taskLinks)
    }

    var body: some View {
        Group {
            if let task = row.currentTask() {
                let parked = control.isTasksPark(task)
                let canAssign =
                    !control.isActionPending(control.kanbanWriteID(task))
                    && (parked ? control.canStartTasksPark(task) : control.canAssignKanbanTask(task, scoped: true))
                let bots =
                    canAssign
                    ? roster.visibleBots.filter { !parked || task.assignee == nil || $0.id == task.assignee } : []
                TaskAssignmentOptions(task: task, bots: bots, isParked: parked, showsGuidance: true) { _, bot in
                    guard let current = row.currentTask(), control.isTasksPark(current) == parked else { return }
                    if parked, let bot {
                        control.startTasksPark(current, with: bot)
                    } else {
                        control.assignKanbanTask(current, to: bot, scoped: true)
                    }
                }
            } else {
                TaskAssignmentOptions(task: row.original, bots: [], isParked: false, showsGuidance: true) { _, _ in }
            }
        }
        .onAppear {
            control.refreshTaskCreationCapabilities()
            if let task = row.currentTask(), ControlCenterModel.tasksParkCandidate(task) {
                control.demandTasksDetail(task, mounted: true)
            }
        }
        .onDisappear {
            if row.binding == control.clientBindingGeneration {
                control.demandTasksDetail(row.original, mounted: false)
            }
        }
    }
}

struct TaskViewModePicker: View {
    @Binding var showsCurrentWork: Bool

    var body: some View {
        DockSegmentedPicker(
            selection: $showsCurrentWork, options: [(false, "Plan outline"), (true, "Current work")]
        )
        .accessibilityLabel("Task view")
        .fixedSize()
    }
}

struct TaskCurrentWorkView: View {
    let sections: [TaskStatusSection]
    let selected: KanbanTaskIdentity?
    @Binding var showsCurrentWork: Bool
    let onSelect: (KanbanTaskSummary) -> Void
    var bots: [BotSummary] = []
    var avatarImages: [String: Data] = [:]
    var gatewayRows: [String: GatewayTaskOverview.Row]? = nil
    var gatewayBadge: GatewayPagePicker.Option?
    var moveTargets: ((KanbanTaskSummary) -> [KanbanLane])? = nil
    var onMove: (KanbanTaskSummary, KanbanLane) -> Void = { _, _ in }
    @State private var foldOverrides: [KanbanLane: Bool] = [:]
    @State private var filter = TaskWorkFilter()
    @AppStorage("herm.tasks.currentWork.filterPins.v1") private var pinData = Data()
    @Environment(\.dockWorkspaceScale) private var scale
    @DockChromeTheme private var theme

    private var ownerWidth: CGFloat { 112 * scale }
    private var updatedWidth: CGFloat { 124 * scale }
    private var showsTaskActions: Bool { gatewayRows != nil || moveTargets != nil }

    private var pins: [TaskWorkFilter] {
        (try? JSONDecoder().decode([TaskWorkFilter].self, from: pinData)) ?? []
    }

    private var scopedSections: [TaskStatusSection] {
        let criteria = filter.statusScope
        return sections.compactMap { section in
            let tasks = section.tasks.filter {
                criteria.matches(
                    title: $0.title, id: gatewayRows?[$0.id]?.original.id ?? $0.id, assignee: $0.assignee,
                    lane: section.lane.rawValue, rank: $0.priority)
            }
            return tasks.isEmpty ? nil : TaskStatusSection(lane: section.lane, tasks: tasks)
        }
    }

    private func toolbar(inline: Bool, owners: KanbanBoardPresentation.Snapshot) -> some View {
        let tasks = sections.flatMap(\.tasks)
        let criteria = filter.normalized
        let layout =
            inline
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
        return VStack(alignment: .leading, spacing: 8) {
            layout {
                if gatewayRows == nil { TaskViewModePicker(showsCurrentWork: $showsCurrentWork) }
                if inline { Spacer(minLength: 0) }
                HStack(spacing: 8) {
                    DockSearchField(
                        placeholder: "Search tasks", text: $filter.query,
                        accessibilityDescription: "Search task titles or IDs"
                    )
                    .frame(maxWidth: inline ? 284 * scale : .infinity)
                    filterMenus(tasks: tasks, owners: owners)
                }
            }
            if criteria != TaskWorkFilter() {
                HStack {
                    Text(verbatim: criteria.label).lineLimit(1).help(criteria.label)
                        .foregroundStyle(Color.dockSecondaryText)
                    Spacer(minLength: 0)
                    let pinned = pins.contains(criteria)
                    Button(pinned ? "Unpin" : "Pin view") {
                        let updated = pinned ? pins.filter { $0 != criteria } : pins + [criteria]
                        if let data = try? JSONEncoder().encode(updated) { pinData = data }
                    }.buttonStyle(.dockLink)
                    Button("Clear") { filter = TaskWorkFilter() }.buttonStyle(.dockLink)
                }.dockFont(.metadata)
            }
        }
        .taskViewToolbar()
    }

    @ViewBuilder private func filterMenus(
        tasks: [KanbanTaskSummary], owners: KanbanBoardPresentation.Snapshot
    ) -> some View {
        DockMenu(outlined: true) {
            DockMenu("Owner", icon: .userCircle) {
                Button("Any owner") {
                    filter.owner = nil
                    filter.unassigned = false
                }
                Button("Unassigned") {
                    filter.owner = nil
                    filter.unassigned = true
                }
                ForEach(Set(tasks.compactMap(\.assignee)).sorted(), id: \.self) { owner in
                    Button {
                        filter.owner = owner
                        filter.unassigned = false
                    } label: {
                        ownerLabel(owner, bot: owners.bot(for: owner))
                    }
                }
            }
            DockMenu("Status", icon: .listChecks) {
                Button("Any status") { filter.status = nil }
                ForEach(KanbanLane.allCases) { lane in
                    Button(TaskWorkspacePresentation.title(for: lane)) { filter.status = lane.rawValue }
                }
            }
            DockMenu("Priority", icon: .flag) {
                Button("Any priority") { filter.priority = nil }
                ForEach(Set(tasks.compactMap(\.priority)).sorted(), id: \.self) { rank in
                    Button(rank) { filter.priority = rank }
                }
            }
            DockMenu("Sort by creation date", icon: .calendarBlank) {
                DockMenuChoices(selection: $filter.creationOrder) {
                    DockMenuOption("Default order", value: TaskWorkFilter.CreationOrder?.none)
                    ForEach(TaskWorkFilter.CreationOrder.allCases, id: \.self) { order in
                        DockMenuOption(order.label, value: Optional(order))
                    }
                }
            }
        } label: {
            DockIconLabel("Filter", icon: .funnel)
        }
        .fixedSize()
        if !pins.isEmpty {
            DockMenu(outlined: true) {
                ForEach(pins, id: \.self) { pin in
                    Button(pin.label) { filter = pin }
                }
            } label: {
                HStack(spacing: DockSpacing.tight) {
                    DockIcon(.caretDown, size: 10)
                    Text("Pinned")
                }
            }
            .fixedSize()
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 540 * scale
            let showUpdated = sections.contains { $0.tasks.contains { $0.latestEventAt != nil } }
            let owners = KanbanBoardPresentation.makeSnapshot(tasks: [], bots: bots)
            VStack(spacing: 0) {
                toolbar(inline: geometry.size.width >= 620 * scale, owners: owners)
                Divider().overlay(Color.dockBorderLight)
                resultList(wide: wide, showUpdated: showUpdated, owners: owners)
            }
        }
    }

    private func resultList(wide: Bool, showUpdated: Bool, owners: KanbanBoardPresentation.Snapshot) -> some View {
        let scope = scopedSections
        let matches = scope.compactMap { section -> TaskStatusSection? in
            guard filter.status == nil || filter.status == section.lane.rawValue else { return nil }
            return TaskStatusSection(lane: section.lane, tasks: filter.ordered(section.tasks))
        }
        let isFiltered = filter.normalized.hasFilters
        let hasOpenMatches = matches.contains { $0.lane != .done }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if scope.count > 1 || (!scope.isEmpty && filter.status != nil) {
                    TaskStatusBreakdown(sections: scope, filter: $filter) { foldOverrides[$0] = false }
                        .dockPadding(.horizontal, 8)
                        .dockPadding(.bottom, 8)
                }
                if matches.isEmpty {
                    emptyState(isFiltered: isFiltered)
                        .dockPadding(.vertical, 24)
                        .dockPadding(.horizontal, 8)
                } else {
                    if wide { columnHeader(showUpdated: showUpdated) }
                    ForEach(matches) { section in
                        let isFolded = TaskWorkspacePresentation.isWorkSectionFolded(
                            section.lane, override: foldOverrides[section.lane],
                            hasOpenMatches: hasOpenMatches, isFiltered: isFiltered)
                        sectionHeading(section, isFolded: isFolded)
                        if !isFolded {
                            ForEach(section.tasks, id: \.taskIdentity) { task in
                                taskRow(
                                    task, lane: section.lane, wide: wide, showUpdated: showUpdated,
                                    bot: gatewayRows?[task.id]?.bot ?? owners.bot(for: task.assignee))
                            }
                        }
                    }
                }
            }
            .dockPadding(.top, 8)
            .dockPadding(.bottom, 20)
            .taskReadingColumn()
        }
    }

    @ViewBuilder private func emptyState(isFiltered: Bool) -> some View {
        if isFiltered {
            DockEmptyState(
                title: "No matching tasks", detail: "Try a different search or clear the filters.",
                icon: .magnifyingGlass
            ) {
                Button("Clear filters") { filter = TaskWorkFilter() }.buttonStyle(.dockLink)
            }
        } else {
            DockEmptyState(
                title: "No tasks in this scope",
                detail: gatewayRows == nil
                    ? "Create a task or choose another project." : "Choose a gateway to create a task.",
                icon: .listChecks)
        }
    }

    private func columnHeader(showUpdated: Bool) -> some View {
        HStack(spacing: 12) {
            Text("Task").dockPadding(.leading, DockSpacing.control).frame(maxWidth: .infinity, alignment: .leading)
            Text("Owner").dockPadding(.leading, DockSpacing.control).frame(width: ownerWidth, alignment: .leading)
            if showUpdated { Text("Updated").frame(width: updatedWidth, alignment: .trailing) }
            if showsTaskActions { Color.clear.frame(width: 22).accessibilityHidden(true) }
        }
        .dockFont(.metadata)
        .foregroundStyle(Color.dockMetadataText)
        .dockPadding(.horizontal, 8)
        .dockPadding(.vertical, 6)
        .accessibilityHidden(true)
    }

    private func sectionHeading(_ section: TaskStatusSection, isFolded: Bool) -> some View {
        Button {
            foldOverrides[section.lane] = !isFolded
        } label: {
            HStack(spacing: 8) {
                DockIcon(isFolded ? .caretRight : .caretDown, size: 10, color: .dockMetadataText)
                    .frame(width: 12)
                    .accessibilityHidden(true)
                DockIcon(section.lane.icon, size: 14, color: section.lane.color)
                    .accessibilityHidden(true)
                Text(section.title)
                    .dockStatusPill(tint: section.lane.tone.pillTint)
                Text("\(section.tasks.count)")
                    .dockFont(.compactStatus, weight: .semibold)
                    .monospacedDigit()
                    .foregroundStyle(Color.dockMetadataText)
                Spacer(minLength: 0)
            }
            .dockPadding(.horizontal, 8)
            .frame(minHeight: DockControlMetrics.denseRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(isFolded ? "Collapsed" : "Expanded")
        .overlay(alignment: .bottom) { Divider().overlay(Color.dockBorderLight) }
        .dockPadding(.top, 8)
    }

    private func taskRow(
        _ task: KanbanTaskSummary, lane: KanbanLane, wide: Bool, showUpdated: Bool, bot: BotSummary?
    ) -> some View {
        let isSelected = selected == task.taskIdentity
        let shape = DockThemeShape(cornerRadius: DockControlMetrics.cornerRadius)
        return Group {
            let layout =
                wide
                ? AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 12))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            layout {
                Button {
                    onSelect(task)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: task.title)
                            .dockFont(.body, weight: .medium)
                            .foregroundStyle(Color.dockPrimaryText)
                            .lineLimit(2)
                        KanbanTenantPill(tenant: task.tenant)
                        activity(task, lane: lane)
                        if let option = gatewayRows?[task.id]?.gateway ?? gatewayBadge {
                            GatewaySessionPill(name: option.name, isLocal: option.isLocal)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .dockHoverInset()
                }
                .buttonStyle(.dockHover)
                if wide {
                    owner(task, bot: bot).frame(width: ownerWidth, alignment: .leading)
                    if showUpdated {
                        updated(task).frame(width: updatedWidth, alignment: .trailing)
                    }
                    taskActions(task)
                } else {
                    HStack(spacing: 8) {
                        owner(task, bot: bot)
                        Spacer(minLength: 4)
                        updated(task)
                        taskActions(task)
                    }
                }
            }
            .dockPadding(.horizontal, 8)
            .dockPadding(.vertical, 6)
            .frame(minHeight: DockControlMetrics.denseRowHeight)
            .contentShape(Rectangle())
        }
        .dockSelectionBackground(
            shape, active: isSelected, fill: DockThemePalette(theme: theme).selectedFill, allowsInvert: false,
            theme: theme
        )
        .overlay {
            if isSelected {
                shape.stroke(Color.dockBorder, lineWidth: 1).allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            if !isSelected { Divider().overlay(Color.dockBorderLight).allowsHitTesting(false) }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(gatewayRows?[task.id]?.original.id ?? task.id)
        .dockContextMenu { taskActionOptions(task) }
    }

    @ViewBuilder private func taskActions(_ task: KanbanTaskSummary) -> some View {
        if showsTaskActions {
            DockMenu {
                taskActionOptions(task)
            } label: {
                DockIcon(.dotsThree, size: 15, color: .dockSecondaryText)
                    .frame(width: 22)
            }
            .help("Task actions")
            .accessibilityLabel("Actions for \(task.title)")
        }
    }

    @ViewBuilder private func taskActionOptions(_ task: KanbanTaskSummary) -> some View {
        Button("Details", icon: .fileText) { onSelect(task) }
        KanbanSendToChatMenu(
            task: task, originalID: gatewayRows?[task.id]?.original.id,
            gateway: gatewayRows?[task.id]?.gateway ?? gatewayBadge)
        if let row = gatewayRows?[task.id] {
            GatewayTaskMoveOptions(row: row, control: row.source.control)
        } else if let moveTargets {
            TaskMoveOptions(targets: moveTargets(task)) { onMove(task, $0) }
        }
        Divider()
        Button("Copy task ID", icon: .copy) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(gatewayRows?[task.id]?.original.id ?? task.id, forType: .string)
        }
    }

    @ViewBuilder private func owner(_ task: KanbanTaskSummary, bot: BotSummary?) -> some View {
        let label = ownerLabel(task.assignee ?? "Unassigned", bot: bot, image: gatewayRows?[task.id]?.avatarImage)
            .dockFont(.metadata)
            .foregroundStyle(task.assignee == nil ? Color.dockMetadataText : Color.dockSecondaryText)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Owner: \(bot?.name ?? task.assignee ?? "Unassigned")")
        if let row = gatewayRows?[task.id], let roster = row.roster,
            KanbanBoardPresentation.lane(for: task.status) != .done
        {
            DockMenu {
                GatewayTaskOwnerOptions(row: row, control: row.source.control, roster: roster)
            } label: {
                HStack(spacing: 4) {
                    label
                    DockIcon(.caretDown, size: 8, color: .dockMetadataText).accessibilityHidden(true)
                }
                .dockHoverInset()
            }
            .help(task.assignee == nil ? "Assign a Bot" : "Reassign this task")
        } else {
            label.dockPadding(.leading, DockSpacing.control)
        }
    }

    private func ownerLabel(_ fallback: String, bot: BotSummary?, image: Data? = nil) -> some View {
        HStack(spacing: DockSpacing.tight) {
            if let bot {
                BotAvatarView(bot: bot, imageData: image ?? avatarImages[bot.id], size: 16, animated: false)
                    .accessibilityHidden(true)
            }
            Text(verbatim: bot?.name ?? fallback).lineLimit(1)
        }
    }

    @ViewBuilder private func updated(_ task: KanbanTaskSummary) -> some View {
        if let date = task.latestEventAt {
            Text(date, format: .dateTime.month(.abbreviated).day().hour().minute())
                .dockFont(.metadata)
                .foregroundStyle(Color.dockMetadataText)
                .lineLimit(1)
                .accessibilityLabel(Text("Updated \(date, format: .dateTime.month().day().hour().minute())"))
        } else {
            Color.clear.frame(height: 0).accessibilityHidden(true)
        }
    }

    @ViewBuilder private func activity(_ task: KanbanTaskSummary, lane: KanbanLane) -> some View {
        if lane == .running, let step = task.currentStepKey, !step.isEmpty {
            activityLine("Step: \(HermesDiagnosticsService.safeSummary(step))")
        }
        if let note = task.latestEventNote, !note.isEmpty {
            activityLine(HermesDiagnosticsService.safeSummary(note))
        } else if let kind = task.latestEventKind, !kind.isEmpty {
            activityLine(HermesDiagnosticsService.safeSummary(kind))
        }
    }

    private func activityLine(_ text: String) -> some View {
        Text(verbatim: text)
            .dockFont(.metadata)
            .foregroundStyle(Color.dockSecondaryText)
            .lineLimit(1)
    }
}

private struct TaskStatusBreakdown: View {
    let sections: [TaskStatusSection]
    @Binding var filter: TaskWorkFilter
    let reveal: (KanbanLane) -> Void

    var body: some View {
        let total = sections.reduce(0) { $0 + $1.tasks.count }
        VStack(alignment: .leading, spacing: 4) {
            GeometryReader { geometry in
                let width = max(0, geometry.size.width - CGFloat(sections.count - 1) * 2)
                HStack(spacing: 2) {
                    ForEach(sections) { section in
                        Rectangle().fill(section.lane.color)
                            .opacity(filter.status == nil || filter.status == section.lane.rawValue ? 1 : 0.35)
                            .frame(width: width * CGFloat(section.tasks.count) / CGFloat(max(1, total)))
                    }
                }
            }.frame(height: 6).accessibilityHidden(true)
            DockChipFlow(spacing: 6) {
                ForEach(sections) { section in
                    let selected = filter.status == section.lane.rawValue
                    Button {
                        if !selected { reveal(section.lane) }
                        filter.toggleStatus(section.lane.rawValue)
                    } label: {
                        HStack(spacing: 4) {
                            DockIcon(section.lane.icon, size: 13, color: section.lane.color)
                            Text(section.title).fontWeight(selected ? .semibold : .regular)
                            Text(section.tasks.count.formatted()).monospacedDigit().fontWeight(.semibold)
                        }.dockFont(.body).fixedSize().frame(minHeight: 24)
                            .dockPadding(.horizontal, DockSpacing.control)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.dockHover)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .help(selected ? "Show all statuses" : "Only show \(section.title)")
                }
            }
        }
    }
}

extension View {
    func taskViewToolbar() -> some View {
        dockButtonSize(.compact)
            .dockPadding(.vertical, 10)
            .taskReadingColumn()
    }

    func taskReadingColumn() -> some View {
        frame(maxWidth: TaskPlanView.columnMaxWidth, alignment: .leading)
            .dockPadding(.horizontal, 16)
            .frame(maxWidth: .infinity)
    }
}
