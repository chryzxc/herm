import SwiftUI

/// Load state of the global Kanban projection behind the Tasks page.
enum TaskListLoadState: Equatable {
    case loading
    case loaded
    /// `stale` keeps the last good list on screen beneath the warning.
    case failed(message: String, stale: Bool)
}

/// Section panel beside the plan outline. Presentation only: the host
/// supplies the snapshot, links, and actions.
struct TaskWorkspaceView: View {
    let snapshot: TaskWorkspaceSnapshot
    @Binding var scope: TaskScope
    let scopeTitle: String
    let loadState: TaskListLoadState
    let allTasks: [KanbanTaskSummary]
    let parentLinks: [KanbanTaskIdentity: [String]]
    let parkedTasks: Set<KanbanTaskIdentity>
    let bots: [BotSummary]
    let visibleBots: [BotSummary]
    let avatarImages: [String: Data]
    let selectedTaskID: KanbanTaskIdentity?
    let canCreate: (String?, KanbanTaskIdentity?, Bool) -> Bool
    let canAssign: (KanbanTaskSummary) -> Bool
    let canStart: (KanbanTaskSummary) -> Bool
    let canComplete: (KanbanTaskSummary) -> Bool
    let isPending: (KanbanTaskSummary) -> Bool
    let onSelect: (KanbanTaskSummary) -> Void
    let onAssign: (KanbanTaskSummary, String?) -> Void
    var onComplete: ((KanbanTaskSummary) -> Void)?
    let onCreate: (String, String?, KanbanTaskIdentity?, String?, String) async -> Bool
    let onDemand: (KanbanTaskSummary, Bool) -> Void
    /// Items from the tools that aren't tasks yet, for the To plan row.
    var toPlanCount = 0
    /// To plan has items the person hasn't seen yet.
    var toPlanHasNew = false
    /// The To plan list; set only on To plan, which shows nothing else.
    var suggestions: AnyView?

    @State private var showsIdleProjects = false
    @State private var showsCurrentWork = false

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 620
            let layout = compact ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            layout {
                if compact {
                    compactScopePicker
                } else {
                    sectionPanel.frame(width: 204)
                }
                Divider().overlay(Color.dockBorderLight)
                VStack(alignment: .leading, spacing: 0) {
                    if scope != .inbox, !scope.isToPlan {
                        DockSegmentedPicker(
                            selection: $showsCurrentWork,
                            options: [(false, "Plan outline"), (true, "Current work")]
                        )
                        .accessibilityLabel("Task view")
                        .fixedSize()
                        .dockPadding(.horizontal, 16)
                        .dockPadding(.vertical, 8)
                    }
                    outline.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .onChange(of: scope) { _, newScope in
            if case .project(let id) = newScope, snapshot.idleProjects.contains(where: { $0.id == id }) {
                showsIdleProjects = true
            }
        }
    }

    @ViewBuilder private var outline: some View {
        let scoped =
            scope == .inbox
            ? snapshot.attentionTasks(excluding: parkedTasks) : snapshot.sections.flatMap(\.tasks)
        if scope.isToPlan {
            suggestions
        } else if loadState == .loading, snapshot.allCount == 0 {
            DockLoadingState(title: "Loading tasks…", detail: "Reading Kanban tasks from Hermes.")
        } else if case .failed(let message, false) = loadState {
            emptyState(title: "Tasks unavailable", detail: message + " Use Refresh to try again.")
        } else if scope == .inbox, scoped.isEmpty {
            if case .failed = loadState {
                emptyState(title: "Showing last loaded tasks", detail: "No blocked or review tasks in that list.")
            } else {
                emptyState(title: "Nothing blocked or in review", detail: "Tasks in these Kanban states appear here.")
            }
        } else if scope == .inbox {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(snapshot.sections.filter { $0.lane == .blocked || $0.lane == .review }) { section in
                        let visible = section.tasks.filter { !parkedTasks.contains($0.taskIdentity) }
                        if !visible.isEmpty {
                            HStack(spacing: 8) {
                                Text(section.title).dockFont(.body, weight: .semibold)
                                Text("\(visible.count)").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                            }.accessibilityAddTraits(.isHeader)
                        }
                        ForEach(visible, id: \.taskIdentity) { task in
                            let blocked = KanbanBoardPresentation.lane(for: task.status) == .blocked
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(alignment: .top, spacing: 8) {
                                    DockIcon(section.lane.icon, size: 14, color: section.lane.color)
                                    Text(task.title)
                                        .dockFont(.body, weight: .semibold)
                                        .foregroundStyle(Color.dockPrimaryText)
                                    Spacer(minLength: 0)
                                }
                                if let note = task.latestEventNote, !note.isEmpty {
                                    Text(verbatim: HermesDiagnosticsService.safeSummary(note))
                                        .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).lineLimit(2)
                                }
                                let label = blocked ? "Open blocker" : "Open review details"
                                Button(label) { onSelect(task) }
                                    .buttonStyle(.dockLink)
                                    .accessibilityLabel("\(label): \(task.title)")
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .dockCard(padding: 12, isActive: selectedTaskID == task.taskIdentity)
                        }
                    }
                }
                .frame(maxWidth: TaskPlanView.columnMaxWidth, alignment: .leading)
                .dockPadding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if showsCurrentWork {
            TaskCurrentWorkView(sections: snapshot.sections, selected: selectedTaskID, onSelect: onSelect)
                .id(scope)

        } else if !canCreate(nil, nil, false), !canCreate(nil, nil, true), scoped.isEmpty {
            emptyState(title: "No tasks in \(scopeTitle)", detail: "This Hermes version cannot create Kanban tasks.")
        } else {
            TaskPlanView(
                sections: TaskPlanOutline.sections(
                    tasks: scoped, allTasks: allTasks, parents: parentLinks, groupByProject: scope == .all,
                    projects: snapshot.projects),
                projectNames: snapshot.projects,
                bots: bots,
                visibleBots: visibleBots,
                avatarImages: avatarImages,
                selectedTaskID: selectedTaskID,
                parkedTasks: parkedTasks,
                canCreate: canCreate,
                canAssign: canAssign,
                canStart: canStart,
                canComplete: canComplete,
                isPending: isPending,
                allowsWriting: scope != .inbox,
                showsProjectTags: scope == .inbox,
                onSelect: onSelect,
                onAssign: onAssign,
                onComplete: onComplete,
                onCreate: onCreate,
                onDemand: onDemand,
                footer: projectToPlanLink
            )
            // Each scope keeps its own editor and folds.
            .id(scope)
        }
    }

    /// A project's items that aren't tasks yet live in To plan; the project page links there.
    private var projectToPlanLink: AnyView? {
        if case .project(let id) = scope, let count = snapshot.projects.first(where: { $0.id == id })?.toPlan,
            count > 0
        {
            AnyView(
                Button {
                    withAnimation(.dockEase(duration: 0.18)) { scope = .toPlan(projectID: id) }
                } label: {
                    DockIconLabel("\(count) to plan from your tools", icon: .arrowRight)
                }
                .buttonStyle(.dockLink)
                .dockFont(.metadata)
                .dockPadding(.top, 24)
                .help("Open this project's unplanned suggestions")
            )
        } else {
            nil
        }
    }

    private func emptyState(title: String, detail: String) -> some View {
        VStack(spacing: 6) {
            Text(title)
                .dockFont(.body, weight: .semibold)
                .foregroundStyle(Color.dockPrimaryText)
            Text(detail)
                .dockFont(.body)
                .foregroundStyle(Color.dockSecondaryText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: 360)
        .dockPadding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Section panel

    private var inboxCount: Int {
        let parkedInInbox = allTasks.count {
            parkedTasks.contains($0.taskIdentity) && TaskWorkspacePresentation.includes($0, in: .inbox)
        }
        return max(0, snapshot.inboxCount - parkedInInbox)
    }

    private var compactScopePicker: some View {
        HStack {
            DockMenu(outlined: true) {
                compactScopeRow("Needs you", target: .inbox)
                compactScopeRow("To plan", target: .toPlan(projectID: nil))
                compactScopeRow("All tasks", target: .all)
                DockMenuSection("Projects") {
                    ForEach(snapshot.activeProjects + snapshot.idleProjects) { project in
                        compactScopeRow(project.name, target: .project(project.id))
                    }
                    compactScopeRow("No project", target: .noProject)
                }
            } label: {
                DockIconLabel(scopeTitle, icon: .caretDown)
                    .lineLimit(1)
            }
            .accessibilityLabel("Task scope")
            .accessibilityValue(scopeTitle)
            Spacer(minLength: 0)
            if scope != .inbox {
                Button {
                    scope = .inbox
                } label: {
                    DockIconLabel("Needs you", icon: .tray)
                }
                .buttonStyle(.dockSecondary)
            }
        }
        .dockButtonSize(.compact)
        .dockPadding(.horizontal, 16)
        .dockPadding(.vertical, 8)
    }

    private func compactScopeRow(_ title: String, target: TaskScope) -> some View {
        DockMenuCheckRow(title: title, isSelected: scope == target || (target.isToPlan && scope.isToPlan)) {
            scope = target
        }
    }

    private var sectionPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            panelLabel("Projects")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    scopeRow(
                        "All tasks", icon: .stack, scope: .all, count: snapshot.allOpenCount,
                        tint: DockCategoryTone.task.color
                    )
                    .help("Every task in Hermes Kanban")
                    ForEach(snapshot.activeProjects) { project in
                        projectRow(project)
                    }
                    scopeRow("No project", icon: .folderDashed, scope: .noProject, count: snapshot.noProjectOpenCount)
                        .help("Tasks that aren't in a Hermes project")
                    if !snapshot.idleProjects.isEmpty {
                        idleProjectsToggle
                        if showsIdleProjects {
                            ForEach(snapshot.idleProjects) { project in
                                projectRow(project)
                            }
                        }
                    }
                }
                .dockPadding(.horizontal, 8)
                .dockPadding(.bottom, 14)
            }
            Divider().overlay(Color.dockBorderLight)
            VStack(alignment: .leading, spacing: 2) {
                scopeRow(
                    "Needs you", icon: .tray, scope: .inbox, count: inboxCount, emphasized: true,
                    tint: inboxCount > 0 ? KanbanLane.blocked.color : nil
                )
                .help("Blocked tasks and tasks in review; a Bot may be the reviewer")
                scopeRow(
                    "To plan", icon: .trayArrowDown, scope: .toPlan(projectID: nil), count: toPlanCount,
                    hasNew: toPlanHasNew
                )
                .help(
                    toPlanHasNew
                        ? "New suggestions to consider. Only Plan creates a task."
                        : "Suggestions from your sources. Only Plan creates a task.")

            }
            .dockPadding(.horizontal, 8)
            .dockPadding(.vertical, 10)
        }
        .scrollIndicators(.hidden)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Task scopes")
    }

    private func panelLabel(_ title: String) -> some View {
        DockSectionLabel(title: title)
            .dockPadding(.horizontal, 10)
            .dockPadding(.top, 18)
            .dockPadding(.bottom, 6)
    }

    private func projectRow(_ project: TaskProjectEntry) -> some View {
        scopeRow(
            project.name, icon: .folder, scope: .project(project.id), count: project.openCount,
            tint: TaskAccent.project(project.id).color
        )
        .help(project.toPlan > 0 ? "\(project.path)\n\(project.toPlan) to plan from your tools" : project.path)
    }

    private var idleProjectsToggle: some View {
        Button {
            withAnimation(.dockEase(duration: 0.18)) { showsIdleProjects.toggle() }
        } label: {
            HStack(spacing: 8) {
                DockIcon(showsIdleProjects ? .caretDown : .caretRight, size: 10, color: Color.dockMetadataText)
                    .frame(width: 16)
                Text(showsIdleProjects ? "Hide quiet projects" : "\(snapshot.idleProjects.count) quiet projects")
                Spacer(minLength: 0)
            }
            .dockFont(.metadata)
            .foregroundStyle(Color.dockMetadataText)
            .dockPadding(.horizontal, 10)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .dockPadding(.top, 4)
        .help("Projects with no open tasks")
        .accessibilityLabel(showsIdleProjects ? "Hide quiet projects" : "Show quiet projects")
    }

    private func scopeRow(
        _ title: String, icon: Ph, scope target: TaskScope, count: Int, emphasized: Bool = false,
        tint: Color? = nil, hasNew: Bool = false
    ) -> some View {
        DockNavRow(
            // To plan stays selected while it's filtered to one project.
            title: title, icon: icon, isSelected: scope == target || (target.isToPlan && scope.isToPlan),
            iconTint: tint,
            style: DockThemePalette(theme: DockThemeRuntime.current)
        ) {
            withAnimation(.dockEase(duration: 0.18)) { scope = target }
        }
        .overlay(alignment: .trailing) {
            HStack(spacing: 6) {
                // New suggestions are a dot, never part of the count: the number only ever means
                // tasks that need the person.
                if hasNew {
                    Circle().fill(Color.dockAccent).frame(width: 6, height: 6)
                }
                if count > 0 {
                    Text("\(count)")
                        .dockFont(.compactStatus, weight: emphasized ? .semibold : .regular)
                        .foregroundStyle(emphasized ? (tint ?? Color.dockPrimaryText) : Color.dockMetadataText)
                }
            }
            .dockPadding(.trailing, 10)
            .allowsHitTesting(false)
        }
        .accessibilityValue(
            (target.isToPlan
                ? (count == 1 ? "1 suggestion" : "\(count) suggestions")
                : (count == 1 ? "1 open task" : "\(count) open tasks")) + (hasNew ? ", new suggestions" : ""))
    }
}
