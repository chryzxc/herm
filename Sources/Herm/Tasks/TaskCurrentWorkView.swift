import SwiftUI

struct TaskCurrentWorkView: View {
    let sections: [TaskStatusSection]
    let selected: KanbanTaskIdentity?
    let onSelect: (KanbanTaskSummary) -> Void
    @State private var folded: Set<KanbanLane> = []
    @State private var filter = TaskWorkFilter()
    @AppStorage("herm.tasks.currentWork.filterPins.v1") private var pinData = Data()

    private var pins: [TaskWorkFilter] {
        (try? JSONDecoder().decode([TaskWorkFilter].self, from: pinData)) ?? []
    }

    private var matchingSections: [TaskStatusSection] {
        let criteria = filter.normalized
        return sections.compactMap { section in
            let tasks = section.tasks.filter {
                criteria.matches(
                    title: $0.title, id: $0.id, assignee: $0.assignee, lane: section.lane.rawValue, rank: $0.priority)
            }
            return tasks.isEmpty ? nil : TaskStatusSection(lane: section.lane, tasks: tasks)
        }
    }

    private var filterBar: some View {
        let tasks = sections.flatMap(\.tasks)
        let criteria = filter.normalized
        return VStack(alignment: .leading, spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    DockSearchField(placeholder: "Search title or ID", text: $filter.query)
                    filterMenus(tasks: tasks)
                }
                VStack(alignment: .leading, spacing: 8) {
                    DockSearchField(placeholder: "Search title or ID", text: $filter.query)
                    HStack(spacing: 8) { filterMenus(tasks: tasks) }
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
        .dockButtonSize(.compact)
        .dockPadding(10)
        .background(Color.dockCanvas)
    }

    @ViewBuilder private func filterMenus(tasks: [KanbanTaskSummary]) -> some View {
        DockMenu(outlined: true) {
            DockMenu("Owner") {
                Button("Any owner") {
                    filter.owner = nil
                    filter.unassigned = false
                }
                Button("Unassigned") {
                    filter.owner = nil
                    filter.unassigned = true
                }
                ForEach(Set(tasks.compactMap(\.assignee)).sorted(), id: \.self) { owner in
                    Button(owner) {
                        filter.owner = owner
                        filter.unassigned = false
                    }
                }
            }
            DockMenu("Status") {
                Button("Any status") { filter.status = nil }
                ForEach(KanbanLane.allCases) { lane in
                    Button(TaskWorkspacePresentation.title(for: lane)) { filter.status = lane.rawValue }
                }
            }
            DockMenu("Priority") {
                Button("Any priority") { filter.priority = nil }
                ForEach(Set(tasks.compactMap(\.priority)).sorted(), id: \.self) { rank in
                    Button(rank) { filter.priority = rank }
                }
            }
        } label: {
            DockIconLabel("Filter", icon: .caretDown)
        }
        .fixedSize()
        if !pins.isEmpty {
            DockMenu(outlined: true) {
                ForEach(pins, id: \.self) { pin in
                    Button(pin.label) { filter = pin }
                }
            } label: {
                DockIconLabel("Pinned", icon: .caretDown)
            }
            .fixedSize()
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 580
            VStack(spacing: 0) {
                filterBar
                Divider()
                resultList(wide: wide)
            }
        }
    }

    private func resultList(wide: Bool) -> some View {
        let matches = matchingSections
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if matches.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(filter.normalized == TaskWorkFilter() ? "No tasks in this scope" : "No matching tasks")
                            .dockFont(.body, weight: .semibold).foregroundStyle(Color.dockPrimaryText)
                        if filter.normalized != TaskWorkFilter() {
                            Button("Clear filters") { filter = TaskWorkFilter() }.buttonStyle(.dockLink)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).dockPadding(.vertical, 12)
                }
                ForEach(matches) { section in
                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            if !folded.insert(section.lane).inserted { folded.remove(section.lane) }
                        } label: {
                            HStack(spacing: 6) {
                                DockIcon(
                                    folded.contains(section.lane) ? .caretRight : .caretDown, size: 10,
                                    color: Color.dockMetadataText
                                )
                                .frame(width: 12)
                                Circle().fill(section.lane.color).frame(width: 7, height: 7)
                                Text(section.title).dockFont(.body, weight: .semibold)
                                Text("\(section.tasks.count)").monospacedDigit().foregroundStyle(
                                    Color.dockSecondaryText)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.dockHover)
                        .accessibilityValue(folded.contains(section.lane) ? "Collapsed" : "Expanded")
                        if !folded.contains(section.lane) {
                            if wide {
                                HStack(spacing: 8) {
                                    Text("Task").frame(maxWidth: .infinity, alignment: .leading)
                                    Text("Owner").frame(width: 100, alignment: .leading)
                                    Text("Latest update").frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                            }
                            ForEach(section.tasks, id: \.taskIdentity) { task in
                                Divider()
                                Button {
                                    onSelect(task)
                                } label: {
                                    let layout =
                                        wide
                                        ? AnyLayout(HStackLayout(alignment: .top, spacing: 8))
                                        : AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                                    layout {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(verbatim: task.title).dockFont(.body, weight: .medium)
                                            Text(verbatim: task.id).dockFont(.metadata).foregroundStyle(
                                                Color.dockSecondaryText)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        Text(verbatim: task.assignee ?? "Unassigned").dockFont(.metadata)
                                            .frame(width: wide ? 100 : nil, alignment: .leading)
                                        update(task, lane: section.lane)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .lineLimit(2).dockPadding(.horizontal, 8).dockPadding(.vertical, 8)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.dockHover)
                                .dockSelectionBackground(
                                    RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous),
                                    active: selected == task.taskIdentity,
                                    fill: DockThemePalette(theme: DockThemeRuntime.current).selectedFill,
                                    allowsInvert: false
                                )
                                .accessibilityAddTraits(selected == task.taskIdentity ? .isSelected : [])
                            }
                        }
                    }
                    .dockPadding(.vertical, 6)
                }
            }
            .frame(maxWidth: TaskPlanView.columnMaxWidth, alignment: .leading)
            .dockPadding(16)
            .frame(maxWidth: .infinity)
        }
    }

    private func update(_ task: KanbanTaskSummary, lane: KanbanLane) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if lane == .running, let step = task.currentStepKey, !step.isEmpty {
                Text("Step: \(HermesDiagnosticsService.safeSummary(step))")
            }
            if let note = task.latestEventNote, !note.isEmpty {
                Text(verbatim: HermesDiagnosticsService.safeSummary(note))
            } else if let kind = task.latestEventKind, !kind.isEmpty {
                Text(verbatim: HermesDiagnosticsService.safeSummary(kind))
            } else if task.latestEventAt == nil, lane != .running || (task.currentStepKey ?? "").isEmpty {
                Text("—").accessibilityLabel("No update reported")
            }
            if let date = task.latestEventAt {
                Text(date, format: .dateTime.month(.abbreviated).day().hour().minute())
                    .foregroundStyle(Color.dockSecondaryText)
            }
        }
        .dockFont(.metadata)
    }
}
