import SwiftUI
import UniformTypeIdentifiers

/// Load state of the global Kanban projection behind the Tasks page.
enum TaskListLoadState: Equatable {
    case loading
    case loaded
    /// `stale` keeps the last good list on screen beneath the warning.
    case failed(message: String, stale: Bool)
}

private let taskProjectGripWidth: CGFloat = 20

struct TaskProjectDrag: Codable, Transferable {
    enum Gap: Equatable { case before, after }

    let session: UUID
    let profile: String?
    let row: TaskProjectOrder.Row
    static let typeIdentifier = "io.github.chryzxc.Herm.task-project-row"

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(
            contentType: UTType(exportedAs: typeIdentifier, conformingTo: .data),
            exporting: { try JSONEncoder().encode($0) },
            importing: { try JSONDecoder().decode(Self.self, from: $0) })
    }

    func accepts(_ source: Self) -> Bool {
        source.session == session && source.profile == profile && source.row != row
    }

    func gap(for source: Self?, in rows: [TaskProjectOrder.Row]) -> Gap? {
        guard let source, accepts(source), let from = rows.firstIndex(of: source.row),
            let to = rows.firstIndex(of: row)
        else { return nil }
        return from < to ? .after : .before
    }

    func itemProvider() -> NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: Self.typeIdentifier, visibility: .ownProcess) {
            completion in
            do { completion(try JSONEncoder().encode(self), nil) } catch { completion(nil, error) }
            return nil
        }
        return provider
    }
}

struct TaskProjectReorderRow<Content: View>: View {
    let drag: TaskProjectDrag
    let previous: TaskProjectOrder.Row?
    let next: TaskProjectOrder.Row?
    var gap: TaskProjectDrag.Gap? = nil
    var onDragStarted: (TaskProjectDrag) -> Void = { _ in }
    let move: (TaskProjectOrder.Row, TaskProjectOrder.Row) -> Bool
    @ViewBuilder let content: () -> Content
    @State private var isTargeted = false
    @State private var rowWidth: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if isTargeted && gap == .before { insertionSlot }
            row
            if isTargeted && gap == .after { insertionSlot }
        }
        .contentShape(Rectangle())
        .animation(reduceMotion ? nil : BotFolderMotion.spring, value: isTargeted)
        .onDrop(
            of: [TaskProjectDrag.typeIdentifier],
            delegate: SidebarListDropDelegate<TaskProjectDrag>(
                isTargeted: $isTargeted,
                onItem: { item, _ in
                    if drag.accepts(item) { _ = move(item.row, drag.row) }
                },
                itemType: TaskProjectDrag.typeIdentifier,
                animation: reduceMotion ? nil : BotFolderMotion.spring
            )
        )
        .contextMenu { moveActions }
    }

    private var row: some View {
        HStack(spacing: 0) {
            content()
                .accessibilityActions { moveActions }
            grip
                .modifier(DockDragCursor(isEnabled: true, isDragging: false))
                .onDrag {
                    onDragStarted(drag)
                    return drag.itemProvider()
                } preview: {
                    dragPreview
                }
                .help("Drag to reorder")
                .accessibilityHidden(true)
        }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: { width in
            if width > 0 { rowWidth = width }
        }
    }

    private var insertionSlot: some View {
        DockThemeShape(cornerRadius: DockControlMetrics.cornerRadius)
            .fill(Color.dockAccent.opacity(0.16))
            .overlay { DockIcon(.folder, size: 13, color: Color.dockMetadataText) }
            .frame(height: 28)
            .dockPadding(.vertical, 3)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(reduceMotion ? .identity : .opacity)
    }

    var dragPreview: some View {
        HStack(spacing: 0) {
            content()
            grip
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: rowWidth)
        .dockCard(padding: 0, isActive: true, isSolid: true)
        .accessibilityHidden(true)
    }

    private var grip: some View {
        DockIcon(.dotsSixVertical, size: 13, color: .dockMetadataText)
            .frame(width: taskProjectGripWidth)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
    }

    @ViewBuilder private var moveActions: some View {
        if let previous { Button("Move up") { _ = move(drag.row, previous) } }
        if let next { Button("Move down") { _ = move(drag.row, next) } }
    }
}

/// Section panel beside the plan outline. Presentation only: the host
/// supplies the snapshot, links, and actions.
struct TaskWorkspaceView: View {
    let snapshot: TaskWorkspaceSnapshot
    @Binding var scope: TaskScope
    @ObservedObject var projectOrder: TaskProjectOrder
    let projectProfile: String?
    let scopeTitle: String
    let loadState: TaskListLoadState
    let allTasks: [KanbanTaskSummary]
    let parentLinks: [KanbanTaskIdentity: [String]]
    let parkedTasks: Set<KanbanTaskIdentity>
    let bots: [BotSummary]
    let visibleBots: [BotSummary]
    let avatarImages: [String: Data]
    let selectedTaskID: KanbanTaskIdentity?
    var revealTaskID: KanbanTaskIdentity?
    var onRevealFinished: (KanbanTaskIdentity) -> Void = { _ in }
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
    var moveTargets: (KanbanTaskSummary) -> [KanbanLane] = { _ in [] }
    var onMove: (KanbanTaskSummary, KanbanLane) -> Void = { _, _ in }
    var showsTaskSources = true
    /// Items from the tools that aren't tasks yet, for the To plan row.
    var toPlanCount = 0
    /// To plan has items the person hasn't seen yet.
    var toPlanHasNew = false
    /// The To plan list; set only on To plan, which shows nothing else.
    var suggestions: AnyView?
    var gatewayBadge: GatewayPagePicker.Option?

    @State private var showsIdleProjects = false
    @State private var showsCurrentWork = false
    @State private var projectDragSession = UUID()
    @State private var draggedProject: TaskProjectDrag?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TaskScopeLayout(rail: { sectionPanel }, compactPicker: { compactScopePicker }) {
            VStack(alignment: .leading, spacing: 0) {
                if scope != .inbox, !scope.isToPlan, !showsWorkToolbar {
                    TaskViewModePicker(showsCurrentWork: $showsCurrentWork)
                        .taskViewToolbar()
                }
                outline.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: scope, initial: true) { _, newScope in
            if case .project(let id) = newScope, snapshot.idleProjects.contains(where: { $0.id == id }) {
                showsIdleProjects = true
            }
        }
        .onChange(of: revealTaskID, initial: true) { _, id in
            if id != nil { showsCurrentWork = false }
        }
    }

    private var showsWorkToolbar: Bool {
        guard showsCurrentWork, revealTaskID == nil, loadState != .loading || snapshot.allCount > 0 else {
            return false
        }
        if case .failed(_, false) = loadState { return false }
        return true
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
                                    if let gatewayBadge {
                                        GatewaySessionPill(name: gatewayBadge.name, isLocal: gatewayBadge.isLocal)
                                    }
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
                .dockPadding(.top, 16)
                .dockPadding(.bottom, 40)
                .taskReadingColumn()
            }
        } else if showsCurrentWork, revealTaskID == nil {
            TaskCurrentWorkView(
                sections: snapshot.sections, selected: selectedTaskID, showsCurrentWork: $showsCurrentWork,
                onSelect: onSelect, bots: bots, avatarImages: avatarImages, gatewayBadge: gatewayBadge,
                moveTargets: moveTargets, onMove: onMove
            )
            .id(scope)

        } else if !canCreate(nil, nil, false), !canCreate(nil, nil, true), scoped.isEmpty {
            emptyState(title: "No tasks in \(scopeTitle)", detail: "This Hermes version cannot create Kanban tasks.")
        } else {
            TaskPlanView(
                sections: TaskPlanOutline.sections(
                    tasks: scoped, allTasks: allTasks, parents: parentLinks, groupByProject: scope == .all,
                    projects: snapshot.projects,
                    projectOrder: orderedProjectRows(snapshot.activeProjects, includesNoProject: true)
                        + orderedProjectRows(snapshot.idleProjects)),
                projectNames: snapshot.projects,
                bots: bots,
                visibleBots: visibleBots,
                avatarImages: avatarImages,
                selectedTaskID: selectedTaskID,
                revealTaskID: revealTaskID,
                onRevealFinished: onRevealFinished,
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
                moveTargets: moveTargets,
                onMove: onMove,
                footer: projectToPlanLink, gatewayBadge: gatewayBadge
            )
            // Each scope keeps its own editor and folds.
            .id(scope)
            .transition(.opacity)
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
                    HStack(spacing: DockSpacing.tight) {
                        DockIcon(.arrowRight, size: 10)
                        Text("\(count) to plan from your tools")
                    }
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
        let active = orderedProjectRows(snapshot.activeProjects, includesNoProject: true)
        let quiet = orderedProjectRows(snapshot.idleProjects)
        let projects = projectsByID
        return HStack {
            DockMenu(outlined: true) {
                compactScopeRow("Needs you", target: .inbox)
                if showsTaskSources { compactScopeRow("To plan", target: .toPlan(projectID: nil)) }
                compactScopeRow("All tasks", target: .all)
                DockMenuSection("Projects") {
                    ForEach(active + quiet, id: \.self) { row in
                        switch row {
                        case .project(let id):
                            if let project = projects[id] {
                                compactScopeRow(project.name, target: .project(id))
                            }
                        case .noProject:
                            compactScopeRow("No project", target: .noProject)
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
        let active = orderedProjectRows(snapshot.activeProjects, includesNoProject: true)
        let quiet = orderedProjectRows(snapshot.idleProjects)
        let projects = projectsByID
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                scopeRow(
                    "Needs you", icon: .tray, scope: .inbox, count: inboxCount, emphasized: true,
                    tint: inboxCount > 0 ? KanbanLane.blocked.color : nil
                )
                .help("Blocked tasks and tasks in review; a Bot may be the reviewer")
                if showsTaskSources {
                    scopeRow(
                        "To plan", icon: .trayArrowDown, scope: .toPlan(projectID: nil), count: toPlanCount,
                        hasNew: toPlanHasNew
                    )
                    .help(
                        toPlanHasNew
                            ? "New suggestions to consider. Only planning creates a task."
                            : "Suggestions from your sources. Only planning creates a task.")
                }
            }
            .dockPadding(.horizontal, 8)
            .dockPadding(.vertical, 10)
            Divider().overlay(Color.dockBorderLight)
            panelLabel("Projects")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    scopeRow(
                        "All tasks", icon: .stack, scope: .all, count: snapshot.allOpenCount,
                        tint: DockCategoryTone.task.color
                    )
                    .help("Every task in Hermes Kanban")
                    .padding(.trailing, taskProjectGripWidth)
                    projectRows(active, projects: projects)
                    if !quiet.isEmpty {
                        TaskQuietProjectsToggle(count: snapshot.idleProjects.count, isExpanded: showsIdleProjects) {
                            showsIdleProjects.toggle()
                        }
                        if showsIdleProjects {
                            projectRows(quiet, projects: projects)
                        }
                    }
                }
                .dockPadding(.horizontal, 8)
                .dockPadding(.bottom, 14)
            }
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

    private var projectsByID: [String: TaskProjectEntry] {
        Dictionary(snapshot.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func orderedProjectRows(
        _ projects: [TaskProjectEntry], includesNoProject: Bool = false
    ) -> [TaskProjectOrder.Row] {
        var rows = projects.map { TaskProjectOrder.Row.project($0.id) }
        if includesNoProject { rows.append(.noProject) }
        return projectOrder.ordered(rows, profile: projectProfile)
    }

    private func projectRows(_ rows: [TaskProjectOrder.Row], projects: [String: TaskProjectEntry]) -> some View {
        ForEach(Array(rows.enumerated()), id: \.element) { index, row in
            switch row {
            case .project(let id):
                if let project = projects[id] {
                    reorderableProjectRow(index: index, rows: rows) {
                        scopeRow(
                            project.name, icon: .folder, scope: .project(id), count: project.openCount,
                            tint: TaskAccent.project(id).color
                        )
                        .help(
                            project.toPlan > 0
                                ? "\(project.path)\n\(project.toPlan) to plan from your tools" : project.path)
                    }
                }
            case .noProject:
                reorderableProjectRow(index: index, rows: rows) {
                    scopeRow("No project", icon: .folderDashed, scope: .noProject, count: snapshot.noProjectOpenCount)
                        .help("Tasks that aren't in a Hermes project")
                }
            }
        }
    }

    @ViewBuilder
    private func reorderableProjectRow(
        index: Int, rows: [TaskProjectOrder.Row], @ViewBuilder content: () -> some View
    ) -> some View {
        let rowContent = content()
        if rows.count > 1 {
            let drag = TaskProjectDrag(session: projectDragSession, profile: projectProfile, row: rows[index])
            TaskProjectReorderRow(
                drag: drag,
                previous: index > 0 ? rows[index - 1] : nil,
                next: index + 1 < rows.count ? rows[index + 1] : nil,
                gap: drag.gap(for: draggedProject, in: rows),
                onDragStarted: { draggedProject = $0 },
                move: { source, target in
                    draggedProject = nil
                    return withAnimation(reduceMotion ? nil : BotFolderMotion.spring) {
                        projectOrder.move(source, to: target, in: rows, profile: projectProfile)
                    }
                },
                content: { rowContent })
        } else {
            rowContent.padding(.trailing, taskProjectGripWidth)
        }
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

struct TaskQuietProjectsToggle: View {
    let count: Int
    let isExpanded: Bool
    let toggle: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            withAnimation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.18)) { toggle() }
        } label: {
            HStack(spacing: 10) {
                DockIcon(isExpanded ? .caretDown : .caretRight, size: 10, color: Color.dockMetadataText)
                    .frame(width: 18)
                Text(isExpanded ? "Hide quiet projects" : "\(count) quiet projects")
                Spacer(minLength: 0)
            }
            .dockFont(.metadata)
            .foregroundStyle(Color.dockMetadataText)
            .dockPadding(.horizontal, 8)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .dockPadding(.top, 4)
        .help("Projects with no open tasks")
        .accessibilityLabel(isExpanded ? "Hide quiet projects" : "Show quiet projects")
    }
}

struct TaskScopeLayout<Rail: View, CompactPicker: View, Content: View>: View {
    @ViewBuilder let rail: () -> Rail
    @ViewBuilder let compactPicker: () -> CompactPicker
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.width < 620
            let layout = compact ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            layout {
                if compact { compactPicker() } else { rail().frame(width: 204) }
                Divider().overlay(Color.dockBorderLight)
                content().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
