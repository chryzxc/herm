import Combine
import SwiftUI

enum GatewayTaskScope: Equatable {
    case all
    case inbox
    case gateway(String)
    case project(gatewayID: String, projectID: String)

    var gatewayID: String? {
        switch self {
        case .gateway(let id), .project(let id, _): id
        case .all, .inbox: nil
        }
    }

    var projectID: String? {
        guard case .project(_, let id) = self else { return nil }
        return id
    }

    func includes(_ row: GatewayTaskOverview.Row) -> Bool {
        if let gatewayID, row.source.id != gatewayID { return false }
        return projectID == nil || row.original.projectID == projectID
    }
}

/// Combined task actions use the owning gateway without changing the page's scope.
struct GatewayTaskOverview: View {
    let sources: [GatewayReportSource]
    let rosterSources: [BotRosterSource]
    let picker: GatewayPagePicker?
    let onOpen: (GatewayReportSource, KanbanTaskSummary) -> Void
    let onNavigate: (GatewayReportSource, TaskScope) -> Void
    var inspector: ((Row, KanbanTaskSummary, @escaping () -> Void) -> AnyView)? = nil
    @Environment(\.dockHostVisible) private var hostVisible
    @State private var projections: [ObjectIdentifier: Projection] = [:]
    @State private var inventory = TaskWorkspaceProjectionCache<[InventoryInput], Inventory>()
    @State private var scope: GatewayTaskScope = .all
    @State private var selectedRow: Row?
    @State private var newTask: NewTask?

    private struct NewTask: Identifiable {
        let id: String
        let gatewayName: String
        let destination: TaskComposerDestination
        let projects: [TaskProjectEntry]
        let projectID: String?
    }

    struct Row: Identifiable {
        let source: GatewayReportSource
        let original: KanbanTaskSummary
        let gateway: GatewayPagePicker.Option
        let binding: UInt64
        var bot: BotSummary?
        var avatarImage: Data?
        var roster: BotModeModel?
        var id: String { scopedID }

        @MainActor init(source: GatewayReportSource, task: KanbanTaskSummary) {
            self.source = source
            original = task
            gateway = source.option
            binding = source.control.clientBindingGeneration
        }

        var scopedID: String {
            // Length-prefix arbitrary IDs before combining with an opaque board/task identity.
            "\(source.id.utf8.count):\(source.id)\(original.boardSlug?.utf8.count ?? -1):\(original.boardSlug ?? "")\(original.id)"
        }

        @MainActor func currentTask() -> KanbanTaskSummary? {
            guard binding == source.control.clientBindingGeneration else { return nil }
            return source.control.globalKanbanTasks.first { $0.taskIdentity == original.taskIdentity }
        }

        @MainActor var moveTargets: [KanbanLane] {
            guard let task = currentTask() else { return [] }
            return source.control.kanbanTaskMoveTargets(task, scope: .aggregate)
        }

        @MainActor func move(to lane: KanbanLane) {
            let control = source.control
            guard let task = currentTask(), control.kanbanTaskMoveTargets(task, scope: .aggregate).contains(lane)
            else { return }
            control.moveKanbanTask(task, to: lane, scope: .aggregate)
        }
    }

    private struct Projection: Equatable {
        let binding: UInt64
        let tasks: [KanbanTaskSummary]
        let projects: [ProjectSummary]
        let state: ProjectionRefreshState?
    }

    private struct InventoryInput: Equatable {
        let control: ObjectIdentifier
        let gateway: GatewayPagePicker.Option
        let binding: UInt64
        let tasks: [KanbanTaskSummary]
        let projects: [ProjectSummary]
        let roster: ObjectIdentifier?
        let bots: [BotSummary]
        let avatars: [String: Data]
    }

    private struct Inventory {
        let rows: [String: Row]
        let snapshot: TaskWorkspaceSnapshot
        let groups: [GatewayTaskSidebar.Group]
    }

    var body: some View {
        let owners = sources.map { source in
            let key = ObjectIdentifier(source.control)
            let binding = source.control.clientBindingGeneration
            let projection =
                projections[key].flatMap { $0.binding == binding ? $0 : nil }
                ?? Projection(binding: binding, tasks: [], projects: source.control.projects, state: nil)
            return (source, projection)
        }
        let rosters = owners.map { source, _ in rosterSources.first { $0.id == source.id }?.bots }
        let inputs = zip(owners, rosters).map { owner, roster in
            let (source, projection) = owner
            return InventoryInput(
                control: ObjectIdentifier(source.control), gateway: source.option, binding: projection.binding,
                tasks: projection.tasks, projects: projection.projects, roster: roster.map(ObjectIdentifier.init),
                bots: roster?.bots ?? [], avatars: roster?.avatarImages ?? [:])
        }
        let current = inventory.resolve(inputs) { inputs in
            let rows = inputs.indices.flatMap { index in
                let input = inputs[index]
                let source = owners[index].0
                let lookup = KanbanBoardPresentation.makeSnapshot(tasks: [], bots: input.bots)
                return input.tasks.map { task in
                    var row = Row(source: source, task: task)
                    row.roster = rosters[index]
                    row.bot = lookup.bot(for: task.assignee)
                    if let bot = row.bot { row.avatarImage = input.avatars[bot.id] }
                    return row
                }
            }
            let byID = Dictionary(rows.map { ($0.scopedID, $0) }, uniquingKeysWith: { first, _ in first })
            let snapshot = TaskWorkspacePresentation.make(
                tasks: byID.values.map { $0.original.forCombinedBoard(id: $0.scopedID) }, projects: [], scope: .all)
            let groups = owners.map { source, projection in
                GatewayTaskSidebar.Group(source: source, tasks: projection.tasks, projects: projection.projects)
            }
            return Inventory(rows: byID, snapshot: snapshot, groups: groups)
        }
        let byID = current.rows
        let snapshot = current.snapshot
        let scopedOwners = owners.filter { source, _ in
            guard let gatewayID = scope.gatewayID else { return true }
            return source.id == gatewayID
        }
        let failures = scopedOwners.filter { _, projection in
            guard let state = projection.state else { return false }
            return state.error != nil || (state.lastSuccess == nil && !state.isRefreshing)
        }.map { $0.0.name }
        let pending = scopedOwners.contains { $0.1.state == nil || $0.1.state?.isRefreshing == true }
        let groups = current.groups
        let attention = snapshot.sections.filter { $0.lane == .blocked || $0.lane == .review }.map { section in
            TaskStatusSection(
                lane: section.lane,
                tasks: section.tasks.filter { task in
                    byID[task.id].map { !$0.source.control.isTasksPark($0.original) } ?? false
                })
        }
        let attentionCount = attention.reduce(0) { $0 + $1.tasks.count }
        let sections =
            switch scope {
            case .all: snapshot.sections
            case .inbox: attention
            case .gateway, .project:
                snapshot.sections.map { section in
                    TaskStatusSection(
                        lane: section.lane,
                        tasks: section.tasks.filter { byID[$0.id].map(scope.includes) ?? false })
                }
            }
        let scopedGroup = groups.first { $0.id == scope.gatewayID }
        let title =
            scopedGroup.map { group in
                scope.projectID == nil ? group.source.name : group.projectTitle(for: scope)
            } ?? (scope == .inbox ? "Needs you" : "Tasks")
        let visibleCount = sections.reduce(0) { $0 + $1.tasks.count }
        let openCount = sections.filter { $0.lane != .done }.reduce(0) { $0 + $1.tasks.count }
        let countLabel =
            scopedGroup.map { scope.projectID == nil ? "\(openCount) open" : "\($0.source.name) · \(openCount) open" }
            ?? (scope == .inbox ? "\(attentionCount) needing attention" : "\(openCount) open across gateways")
        let sidebar = GatewayTaskSidebar(
            groups: groups, scope: $scope, scopeTitle: scope == .all ? "All tasks" : title,
            attentionCount: attentionCount, openCount: snapshot.openCount, onNavigate: onNavigate)
        return VStack(spacing: 0) {
            DockPageHeader(
                title: title,
                subtitle: failures.isEmpty
                    ? (pending && visibleCount == 0 ? "Loading tasks…" : countLabel)
                    : "Couldn’t refresh \(failures.joined(separator: ", "))",
                onRefresh: { refresh(trigger: .user) },
                isRefreshing: pending,
                trailing: {
                    HStack(spacing: DockSpacing.control) {
                        picker
                        if let scopedGroup {
                            Button {
                                openNewTask(in: scopedGroup, projectID: scope.projectID)
                            } label: {
                                DockIconLabel("New task", icon: .plus)
                            }
                            .buttonStyle(.dockPrimary)
                        } else if !groups.isEmpty {
                            DockMenu(primary: true) {
                                ForEach(groups) { group in
                                    Button(group.source.name) { openNewTask(in: group, projectID: nil) }
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    DockIconLabel("New task", icon: .plus)
                                    DockIcon(.caretDown, size: 8)
                                }
                            }
                            .help("Choose the gateway for the new task")
                        }
                    }
                    .dockButtonSize(.compact)
                }
            )
            TaskScopeLayout(rail: { sidebar }, compactPicker: { sidebar.compactPicker }) {
                if visibleCount == 0 && pending {
                    DockLoadingState(title: "Loading tasks…", detail: "Checking the connected gateways.")
                } else if visibleCount == 0 && !failures.isEmpty {
                    DockEmptyState(
                        title: "Some gateways are unavailable",
                        detail: "Refresh or choose an available gateway.",
                        icon: .listChecks
                    )
                    .dockPadding(.horizontal, DockSpacing.page)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if scope == .inbox && attentionCount == 0 {
                    DockEmptyState(
                        title: "Nothing blocked or in review",
                        detail: "Tasks in these Kanban states appear here.",
                        icon: .tray
                    )
                    .dockPadding(.horizontal, DockSpacing.page)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    TaskCurrentWorkView(
                        sections: sections, selected: nil,
                        showsCurrentWork: .constant(true),
                        onSelect: { task in
                            guard let row = byID[task.id], let current = row.currentTask() else { return }
                            if inspector != nil { selectedRow = row } else { onOpen(row.source, current) }
                        },
                        gatewayRows: byID
                    )
                }
            }
        }
        .dockSheet(item: $selectedRow) { row in
            if let inspector {
                inspector(row, row.original) { selectedRow = nil }
            }
        }
        .dockSheet(item: $newTask) { request in
            GatewayTaskComposer(
                destination: request.destination, projects: request.projects, projectID: request.projectID,
                gatewayName: request.gatewayName)
        }
        .onChange(of: sources.map(\.id)) { _, ids in
            if let gatewayID = scope.gatewayID, !ids.contains(gatewayID) { scope = .all }
        }
        .onReceive(
            Publishers.MergeMany(
                sources.map { source in
                    Publishers.CombineLatest3(
                        source.control.$globalKanbanTasks,
                        source.control.$projects,
                        source.control.$projectionRefreshStates.map { $0["kanban.global"] }.removeDuplicates()
                    )
                    .map { tasks, projects, state in
                        (
                            ObjectIdentifier(source.control),
                            Projection(
                                binding: source.control.clientBindingGeneration, tasks: tasks, projects: projects,
                                state: state)
                        )
                    }
                })
        ) { key, projection in
            if projections[key] != projection { projections[key] = projection }
        }
        .task(id: hostVisible ? sources.map { ObjectIdentifier($0.control) } : []) {
            guard hostVisible else { return }
            await withTaskGroup(of: Void.self) { group in
                for source in sources where source.control.refreshState(for: "projects")?.lastSuccess == nil {
                    let control = source.control
                    group.addTask { await control.refreshEventActivity() }
                }
            }
        }
        .task(id: hostVisible ? sources.map { ObjectIdentifier($0.control) } : []) {
            guard hostVisible else { return }
            while !Task.isCancelled {
                refresh(trigger: .background)
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
    }

    private func refresh(trigger: ControlCenterModel.KanbanRefreshTrigger) {
        for source in sources { source.control.refreshGlobalKanban(trigger: trigger) }
    }

    private func openNewTask(in group: GatewayTaskSidebar.Group, projectID: String?) {
        newTask = NewTask(
            id: group.id, gatewayName: group.source.name, destination: .init(control: group.source.control),
            projects: group.activeProjects + group.quietProjects, projectID: projectID)
    }
}

struct GatewayTaskSidebar: View {
    struct Group: Identifiable {
        let source: GatewayReportSource
        let activeProjects: [TaskProjectEntry]
        let quietProjects: [TaskProjectEntry]
        var id: String { source.id }

        init(source: GatewayReportSource, tasks: [KanbanTaskSummary], projects: [ProjectSummary]) {
            self.source = source
            let snapshot = TaskWorkspacePresentation.make(tasks: tasks, projects: projects, scope: .all)
            activeProjects = snapshot.activeProjects
            quietProjects = snapshot.idleProjects
        }

        func projectTitle(for scope: GatewayTaskScope) -> String {
            guard case .project(_, let projectID) = scope else { return "Project" }
            return (activeProjects + quietProjects).first { $0.id == projectID }?.name ?? "Project"
        }
    }

    let groups: [Group]
    @Binding var scope: GatewayTaskScope
    let scopeTitle: String
    let attentionCount: Int
    let openCount: Int
    let onNavigate: (GatewayReportSource, TaskScope) -> Void
    @State private var showsToPlan = false
    @State private var expandedQuietGateways: Set<String> = []
    private var style: DockThemePalette { DockThemePalette(theme: DockThemeRuntime.current) }
    var suggestionGroups: [Group] { groups.filter { $0.source.control.usesMacSources } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                scopeRow(
                    "Needs you", icon: .tray, selected: scope == .inbox, count: attentionCount,
                    tint: attentionCount > 0 ? KanbanLane.blocked.color : nil
                ) { scope = .inbox }
                if !suggestionGroups.isEmpty {
                    scopeRow("To plan", icon: .trayArrowDown) { showsToPlan.toggle() }
                        .overlay(alignment: .trailing) {
                            DockIcon(.caretDown, size: 10, color: Color.dockMetadataText)
                                .dockPadding(.trailing, 10)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                        .dockPopover(isPresented: $showsToPlan, arrowEdge: .bottom) {
                            DockMenuPanel(content: toPlanChoices)
                        }
                        .help("Choose a gateway’s suggestions")
                }
            }
            .dockPadding(.horizontal, 8)
            .dockPadding(.vertical, 10)
            Divider().overlay(Color.dockBorderLight)
            DockSectionLabel(title: "Projects")
                .dockPadding(.horizontal, 10)
                .dockPadding(.top, 18)
                .dockPadding(.bottom, 6)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    scopeRow(
                        "All tasks", icon: .stack, selected: scope == .all, count: openCount,
                        tint: DockCategoryTone.task.color
                    ) { scope = .all }
                    ForEach(groups) { group in
                        let target = GatewayTaskScope.gateway(group.id)
                        scopeRow(group.source.name, icon: group.source.option.icon, selected: scope == target) {
                            scope = target
                        }
                        .help("Show tasks from \(group.source.name) in All gateways")
                        VStack(alignment: .leading, spacing: 2) {
                            projectRows(group.activeProjects, source: group.source)
                            if !group.quietProjects.isEmpty {
                                let expanded = expandedQuietGateways.contains(group.id)
                                TaskQuietProjectsToggle(count: group.quietProjects.count, isExpanded: expanded) {
                                    if expanded {
                                        expandedQuietGateways.remove(group.id)
                                    } else {
                                        expandedQuietGateways.insert(group.id)
                                    }
                                }
                                .accessibilityHint(group.source.name)
                                if expanded { projectRows(group.quietProjects, source: group.source) }
                            }
                        }
                        .dockPadding(.leading, 12)
                    }
                }
                .dockPadding(.horizontal, 8)
                .dockPadding(.bottom, 14)
            }
            .scrollIndicators(.hidden)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Task scopes")
        .onChange(of: scope, initial: true) { _, scope in
            guard case .project(let gatewayID, let projectID) = scope,
                let group = groups.first(where: { $0.id == gatewayID }),
                group.quietProjects.contains(where: { $0.id == projectID })
            else { return }
            expandedQuietGateways.insert(gatewayID)
        }
    }

    var compactPicker: some View {
        HStack {
            DockMenu(outlined: true) {
                Button("Needs you") { scope = .inbox }
                if !suggestionGroups.isEmpty {
                    DockMenu("To plan", icon: .trayArrowDown) { toPlanChoices }
                }
                Button("All tasks") { scope = .all }
                ForEach(groups) { group in
                    DockMenu(group.source.name, icon: group.source.option.icon) {
                        Button("All tasks") { scope = .gateway(group.id) }
                        projectChoices(group.activeProjects, source: group.source)
                        if !group.quietProjects.isEmpty {
                            DockMenu("Quiet projects") { projectChoices(group.quietProjects, source: group.source) }
                        }
                    }
                }
            } label: {
                HStack(spacing: DockSpacing.tight) {
                    DockIcon(.caretDown, size: 10)
                    Text(scopeTitle).lineLimit(1)
                }
            }
            .accessibilityLabel("Task scope")
            .accessibilityValue(scopeTitle)
            Spacer(minLength: 0)
        }
        .dockPadding(.horizontal, 16)
        .dockPadding(.vertical, 8)
    }

    private func projectRows(_ projects: [TaskProjectEntry], source: GatewayReportSource) -> some View {
        ForEach(projects) { project in
            let target = GatewayTaskScope.project(gatewayID: source.id, projectID: project.id)
            scopeRow(
                project.name, icon: .folder, selected: scope == target, count: project.openCount,
                tint: TaskAccent.project(project.id).color
            ) { scope = target }
            .help(project.path)
            .accessibilityValue(project.openCount == 1 ? "1 open task" : "\(project.openCount) open tasks")
        }
    }

    private func projectChoices(_ projects: [TaskProjectEntry], source: GatewayReportSource) -> some View {
        ForEach(projects) { project in
            Button {
                scope = .project(gatewayID: source.id, projectID: project.id)
            } label: {
                DockIconLabel(project.name, icon: .folder, iconColor: TaskAccent.project(project.id).color)
            }
            .help(project.path)
        }
    }

    private var toPlanChoices: some View {
        ForEach(suggestionGroups) { group in
            Button(group.source.name, icon: group.source.option.icon) {
                showsToPlan = false
                onNavigate(group.source, .toPlan(projectID: nil))
            }
        }
    }

    private func scopeRow(
        _ title: String, icon: Ph, selected: Bool = false, count: Int = 0, tint: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        DockNavRow(title: title, icon: icon, isSelected: selected, iconTint: tint, style: style, action: action)
            .overlay(alignment: .trailing) {
                if count > 0 {
                    Text(count, format: .number)
                        .dockFont(.compactStatus)
                        .foregroundStyle(Color.dockMetadataText)
                        .dockPadding(.trailing, 10)
                        .allowsHitTesting(false)
                }
            }
    }
}

/// A gateway's bot inventory for assigning tasks.
struct BotRosterSource: Identifiable {
    let option: GatewayPagePicker.Option
    let runtime: DockModel

    var id: String { option.id ?? "" }
    @MainActor var bots: BotModeModel { runtime.botMode }
}
