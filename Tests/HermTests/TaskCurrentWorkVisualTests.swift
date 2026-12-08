import AppKit
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct TaskCurrentWorkVisualTests {
    @Test func renderAllGatewaysTaskSidebarAtWideAndCompactWidths() async throws {
        guard let path = ProcessInfo.processInfo.environment["TASK_CURRENT_WORK_SNAPSHOT_DIR"] else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let local = GatewayReportSource(id: "mac", name: "Macbook", control: ControlCenterModel())
        let remote = GatewayReportSource(id: "linux", name: "Home Linux", control: ControlCenterModel())
        local.control.projects = [
            .init(
                id: "p_roadmap", name: "/workspace/roadmap", repoCount: 1, sessionCount: 0, sessionIDs: [],
                preview: nil, isActive: true),
            .init(
                id: "p_archive", name: "/workspace/archive", repoCount: 1, sessionCount: 0, sessionIDs: [],
                preview: nil, isActive: true),
        ]
        local.control.globalKanbanTasks = [task("a", "Review the roadmap", projectID: "p_roadmap")]
        local.control.projectionRefreshStates["kanban.global"] =
            .init(lastSuccess: .now, error: nil, isStale: false, isRefreshing: false)
        remote.control.projectionRefreshStates["kanban.global"] =
            .init(lastSuccess: nil, error: "Couldn’t connect", isStale: false, isRefreshing: false)
        let view = GatewayTaskOverview(
            sources: [local, remote], rosterSources: [],
            picker: .init(options: [.all, local.option, remote.option], selection: .constant(nil)),
            onOpen: { _, _ in }, onNavigate: { _, _ in }
        )
        .environment(\.dockHostVisible, false)
        for width: CGFloat in [1000, 390] {
            try await render(
                view, width: width, height: 440, scale: 1, scheme: .dark,
                to: directory.appendingPathComponent("tasks-gateways-sidebar-\(Int(width)).png"))
        }
    }

    @Test func combinedProjectGroupsUseGatewayLocalCountsAndDisambiguatedNames() {
        let local = GatewayReportSource(id: "mac", name: "Macbook", control: ControlCenterModel())
        let remote = GatewayReportSource(id: "linux", name: "Home Linux", control: ControlCenterModel())
        let projects: [ProjectSummary] = [
            .init(
                id: "local", name: "/personal/tools", repoCount: 1, sessionCount: 0, sessionIDs: [], preview: nil,
                isActive: true),
            .init(
                id: "remote", name: "/work/tools", repoCount: 1, sessionCount: 0, sessionIDs: [], preview: nil,
                isActive: true),
        ]
        let localGroup = GatewayTaskSidebar.Group(
            source: local,
            tasks: [task("a", "Open", projectID: "local"), task("b", "Done", lane: .done, projectID: "remote")],
            projects: projects)
        let remoteGroup = GatewayTaskSidebar.Group(
            source: remote, tasks: [task("a", "Remote open", projectID: "remote")], projects: projects)

        #expect(localGroup.activeProjects.map(\.name) == ["personal/tools"])
        #expect(localGroup.activeProjects.map(\.openCount) == [1])
        #expect(localGroup.quietProjects.map(\.name) == ["work/tools"])
        #expect(remoteGroup.activeProjects.map(\.id) == ["remote"])
        #expect(remoteGroup.quietProjects.map(\.id) == ["local"])
    }

    @Test func renderTaskNavigationGlyphsAtWideAndCompactWidths() async throws {
        guard let path = ProcessInfo.processInfo.environment["TASK_CURRENT_WORK_SNAPSHOT_DIR"] else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let project = ProjectSummary(
            id: "p_fixture", name: "/workspace/fixture", repoCount: 1, sessionCount: 0, sessionIDs: [],
            preview: nil, isActive: true)
        let scope = TaskScope.project(project.id)
        let snapshot = TaskWorkspacePresentation.make(
            tasks: [], projects: [project], scope: scope, toPlan: [project.id: 199])
        let suite = "TaskNavigationGlyphs.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let view = TaskWorkspaceView(
            snapshot: snapshot, scope: .constant(scope), projectOrder: TaskProjectOrder(defaults: defaults),
            projectProfile: nil, scopeTitle: "fixture", loadState: .loaded, allTasks: [],
            parentLinks: [:], parkedTasks: [], bots: [], visibleBots: [], avatarImages: [:], selectedTaskID: nil,
            canCreate: { _, _, _ in true }, canAssign: { _ in false }, canStart: { _ in false },
            canComplete: { _ in false }, isPending: { _ in false }, onSelect: { _ in }, onAssign: { _, _ in },
            onCreate: { _, _, _, _, _ in false }, onDemand: { _, _ in }, toPlanCount: 199)
        for width: CGFloat in [820, 390] {
            try await render(
                view, width: width, height: 420, scale: 1, scheme: .dark,
                to: directory.appendingPathComponent("task-navigation-\(Int(width)).png"))
        }
    }

    @Test func renderTaskProjectDragPreview() async throws {
        guard let path = ProcessInfo.processInfo.environment["TASK_CURRENT_WORK_SNAPSHOT_DIR"] else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let row = TaskProjectReorderRow(
            drag: .init(session: UUID(), profile: nil, row: .project("work")), previous: nil, next: .noProject,
            move: { _, _ in true },
            content: {
                DockNavRow(
                    title: "Contributor guides", icon: .folder, isSelected: false,
                    style: DockThemePalette(theme: DockThemeRuntime.current), action: {})
            })
        try await render(
            row.dragPreview.frame(width: 188), width: 204, height: 60, scale: 1, scheme: .dark,
            to: directory.appendingPathComponent("task-project-drag.png"))
    }

    @Test func combinedTasksKeepDuplicateCardsRoutedToTheirOriginalGateway() {
        let local = GatewayReportSource(id: "local", name: "Mac", control: ControlCenterModel())
        let remote = GatewayReportSource(id: "remote", name: "Remote", control: ControlCenterModel())
        let card = task("same", "Check the sync", projectID: "shared")
        let localRow = GatewayTaskOverview.Row(source: local, task: card)
        let remoteRow = GatewayTaskOverview.Row(source: remote, task: card)
        let project = GatewayTaskScope.project(gatewayID: remote.id, projectID: "shared")
        let otherProjectRow = GatewayTaskOverview.Row(
            source: remote, task: task("other", "Check another project", projectID: "other"))
        #expect(project.includes(remoteRow))
        #expect(!project.includes(localRow))
        #expect(!project.includes(otherProjectRow))
        let gateway = GatewayTaskScope.gateway(remote.id)
        #expect(gateway.includes(remoteRow))
        #expect(gateway.includes(otherProjectRow))
        #expect(!gateway.includes(localRow))
        #expect(gateway.projectID == nil)
        #expect(localRow.scopedID != remoteRow.scopedID)
        #expect(remoteRow.original.taskIdentity == card.taskIdentity)
        #expect(remoteRow.source.control === remote.control)
        #expect(remoteRow.gateway.name == "Remote")
        local.control.globalKanbanTasks = [task("same", "Mac task", projectID: "shared")]
        remote.control.globalKanbanTasks = [task("same", "Remote task", projectID: "shared")]
        #expect(localRow.currentTask()?.title == "Mac task")
        #expect(remoteRow.currentTask()?.title == "Remote task")
        remote.control.clientBindingGeneration += 1
        #expect(remoteRow.currentTask() == nil)
        #expect(localRow.currentTask()?.title == "Mac task")
    }

    @Test func renderWideAndCompactLists() async throws {
        guard let path = ProcessInfo.processInfo.environment["TASK_CURRENT_WORK_SNAPSHOT_DIR"] else { return }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let app = NSApplication.shared
        let originalAppearance = app.appearance
        let originalTheme = DockThemeRuntime.current
        defer {
            app.appearance = originalAppearance
            DockThemeRuntime.current = originalTheme
            DockThemeRuntime.revision &+= 1
        }
        let suite = "TaskCurrentWorkVisualTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let active = KanbanTaskSummary(
            id: "t_running", title: "Verify the weekly sync before enabling it for the team",
            status: "running", detail: nil, priority: "1", assignee: "build-agent",
            currentStepKey: "Validate changes",
            latestEventNote: "The initial checks passed. Reviewing the final report.",
            latestEventAt: Date(timeIntervalSince1970: 1_795_000_000))
        let sections: [TaskStatusSection] = [
            .init(
                lane: .triage,
                tasks: [
                    task("t_long", "Review ownership and regression coverage for the new workspace setup"),
                    task("t_short", "Update the contributor guide", owner: "documentation"),
                ]),
            .init(lane: .running, tasks: [active]),
            .init(lane: .blocked, tasks: [task("t_blocked", "Confirm the expected review path", lane: .blocked)]),
            .init(lane: .done, tasks: [task("t_done", "Write the first draft", lane: .done)]),
        ]
        let cases: [(DockThemeID, ColorScheme, CGFloat, CGFloat)] = [
            (.notebook, .light, 1150, 1),
            (.notebook, .light, 360, 1),
            (.glass, .dark, 760, 1),
            (.mono, .dark, 390, 1.35),
            (.clean, .light, 680, 1),
        ]
        let buildBot = BotSummary(
            id: "build-agent", name: "Build Agent", title: nil, description: nil, model: nil,
            isActive: true, chat: nil, avatarURL: nil, preview: nil, lastActive: nil, isHidden: false,
            hasAvatar: false, isDefault: false)
        for (theme, scheme, width, scale) in cases {
            DockThemeRuntime.current = theme
            DockThemeRuntime.revision &+= 1
            app.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let currentWork = TaskCurrentWorkView(
                sections: sections, selected: active.taskIdentity, showsCurrentWork: .constant(true),
                onSelect: { _ in },
                bots: [buildBot]
            )
            .defaultAppStorage(defaults)
            let name = "\(theme.rawValue)-\(Int(width))"
            try await render(
                currentWork, width: width, height: 500, scale: scale, scheme: scheme,
                to: directory.appendingPathComponent("\(name).png"))
            if theme == .notebook {
                let outlineToolbar = TaskViewModePicker(showsCurrentWork: .constant(false)).taskViewToolbar()
                try await render(
                    outlineToolbar, width: width, height: 70, scale: scale, scheme: scheme,
                    to: directory.appendingPathComponent("outline-\(name).png"))
                let gateway = GatewayReportSource(id: "remote", name: "Remote", control: ControlCenterModel())
                var row = GatewayTaskOverview.Row(source: gateway, task: active)
                row.bot = buildBot
                let combined = TaskCurrentWorkView(
                    sections: [.init(lane: .running, tasks: [active.forCombinedBoard(id: row.scopedID)])],
                    selected: nil, showsCurrentWork: .constant(true), onSelect: { _ in },
                    gatewayRows: [row.scopedID: row])
                try await render(
                    combined, width: width, height: 240, scale: scale, scheme: scheme,
                    to: directory.appendingPathComponent("gateways-\(name).png"))
                let sourceTask = KanbanTaskSummary(
                    id: "import", title: "Review the release checklist", status: "todo",
                    detail: "Source: https://github.com/example/fixture/issues/1", priority: "1", assignee: nil)
                let sourceRow = TaskPlanLineRow(
                    line: .init(task: sourceTask, lane: .todo, depth: 0, otherOpenParents: 0),
                    isHeading: false, progress: nil, isCollapsed: false, projectName: nil, bot: nil,
                    avatarImage: nil, assignableBots: [], isParked: false, isSelected: true, canAddAfter: false,
                    onSelect: { _ in }, onAssign: { _, _ in }, onComplete: nil, onToggle: {}, onAddAfter: {},
                    gatewayBadge: .init(id: "mac", name: "Macbook", isLocal: true)
                )
                .frame(maxHeight: .infinity, alignment: .top)
                try await render(
                    sourceRow, width: width, height: 70, scale: scale, scheme: scheme,
                    to: directory.appendingPathComponent("source-mark-\(name).png"))
            }
        }
    }

    private func render(
        _ content: some View, width: CGFloat, height: CGFloat, scale: CGFloat, scheme: ColorScheme, to path: URL
    ) async throws {
        let host = NSHostingView(
            rootView:
                content
                .frame(width: width, height: height, alignment: .topLeading)
                .background(Color.dockCanvas)
                .dockThemedRoot()
                .environment(\.colorScheme, scheme)
                .environment(\.dockWorkspaceScale, scale))
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        for _ in 0..<3 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
        }
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: path)
    }

    private func task(
        _ id: String, _ title: String, lane: KanbanLane = .triage, owner: String? = nil, projectID: String? = nil
    ) -> KanbanTaskSummary {
        KanbanTaskSummary(
            id: id, title: title, status: lane.status, detail: nil, priority: nil, assignee: owner,
            projectID: projectID)
    }
}
