import Foundation
import Testing

@testable import Herm

struct TaskWorkspacePresentationTests {
    @MainActor
    @Test func taskPageReusesLargeInventoryUntilAProjectionInputChanges() {
        let tasks = (0..<1_200).map { index in
            task("fixture-\(index)", status: index.isMultiple(of: 2) ? "done" : "working", project: "fixture-project")
        }
        let projects = [project("fixture-project", "/workspace/fixture-project")]
        let source = TaskSourceItem(
            kind: .github, repository: "example/fixture", number: 1, isPullRequest: false,
            title: "Review the fixture", body: "", url: URL(string: "https://github.com/example/fixture/issues/1")!,
            updatedAt: nil, reason: .assigned, labels: [])
        let cache = TaskWorkspaceProjectionCache<TaskWorkspacePresentation.Inputs, TaskWorkspacePresentation.Page>()
        var builds = 0
        func page(_ scope: TaskScope, _ place: TaskSuggestionPlace?, hidden: String = "", tasks: [KanbanTaskSummary])
            -> TaskWorkspacePresentation.Page
        {
            cache.resolve(
                .init(
                    tasks: tasks, projects: projects, scope: scope, sourceBatches: [[source]],
                    projectByRepository: [source.repository: "fixture-project"],
                    hiddenSuggestions: hidden, suggestionPlace: place)
            ) { input in
                builds += 1
                return TaskWorkspacePresentation.page(input)
            }
        }

        let all = page(.all, nil, tasks: tasks)
        #expect(all.snapshot.visibleCount == 1_200)
        #expect(all.snapshot.allOpenCount == 600)
        #expect(all.snapshot.projects.first?.toPlan == 1)
        #expect(page(.all, nil, tasks: tasks).toPlanIDs == [source.id])
        #expect(builds == 1)

        let planned = page(.toPlan(projectID: "fixture-project"), .project("fixture-project"), tasks: tasks)
        #expect(planned.snapshot.visibleCount == 0)
        #expect(planned.suggestions.visible == [source])
        let hidden = TaskSuggestionMemory.hiding("", source)
        let hiddenPage = page(
            .toPlan(projectID: "fixture-project"), .project("fixture-project"), hidden: hidden, tasks: tasks)
        #expect(hiddenPage.suggestions.hidden == [source])
        #expect(hiddenPage.toPlanIDs.isEmpty)

        var updated = tasks
        updated[0].status = "blocked"
        #expect(page(.all, nil, tasks: updated).snapshot.inboxCount == 1)
        #expect(builds == 4)
    }

    @Test func currentWorkFoldsDoneOnlyAlongsideUnfilteredOpenWorkByDefault() {
        #expect(
            TaskWorkspacePresentation.isWorkSectionFolded(.done, override: nil, hasOpenMatches: true, isFiltered: false)
        )
        #expect(
            !TaskWorkspacePresentation.isWorkSectionFolded(
                .done, override: nil, hasOpenMatches: false, isFiltered: false))
        #expect(
            !TaskWorkspacePresentation.isWorkSectionFolded(.done, override: nil, hasOpenMatches: true, isFiltered: true)
        )
        #expect(
            !TaskWorkspacePresentation.isWorkSectionFolded(
                .done, override: false, hasOpenMatches: true, isFiltered: false))
        #expect(
            TaskWorkspacePresentation.isWorkSectionFolded(
                .blocked, override: true, hasOpenMatches: true, isFiltered: false))
    }

    @Test func taskControlsGuardPendingCapabilitiesAndParkOwner() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let plan = try String(
            contentsOf: root.appendingPathComponent("Sources/Herm/Tasks/TaskPlanView.swift"), encoding: .utf8)
        let inspectorPath = "Sources/Herm/ControlCenter/WorkspaceActivitySidebar+KanbanInspector.swift"
        let inspector = try String(
            contentsOf: root.appendingPathComponent(inspectorPath), encoding: .utf8)
        let sidebar = try String(
            contentsOf: root.appendingPathComponent("Sources/Herm/ControlCenter/WorkspaceActivitySidebar+Tasks.swift"),
            encoding: .utf8)
        #expect(plan.contains("if line.isDone {"))
        #expect(plan.contains("task: task, bots: assignableBots, isParked: isParked, showsGuidance: true"))
        let options = try #require(plan.range(of: "struct TaskAssignmentOptions: View"))
        let assignmentOptions = plan[options.upperBound...]
        #expect(assignmentOptions.contains("if bots.isEmpty {"))
        #expect(assignmentOptions.contains("if !bots.isEmpty, !isParked, let assignee = task.assignee"))
        #expect(plan.contains("assignableBots: !isPending(line.task)"))
        #expect(plan.contains("parkedTasks.contains(line.id) ? canStart(line.task) : canAssign(line.task)"))
        #expect(plan.contains("line.task.assignee == nil || $0.id == line.task.assignee"))
        let ownerCheck = "botMode.visibleBots.contains(where: { task.assignee == nil || $0.id == task.assignee })"
        #expect(inspector.contains(ownerCheck))
        #expect(inspector.contains(".disabled(pending)"))
        let planWiring = sidebar.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let entryGuard = [
            "guard let renderedScope, taskSources.scope == renderedScope, renderedScope == taskSourceScope,",
            "currentSourceItems.contains(item), taskSources.planning.insert(item.id).inserted else { return }",
        ].joined(separator: " ")
        let queuedGuard = [
            "guard renderedScope == taskSourceScope, taskSources.scope == renderedScope,",
            "generation == taskSources.generation, currentSourceItems.contains(item),",
            "intent.item.githubItemID == item.githubItemID,",
            "sourcePlanDestinationAvailable(intent, scope: renderedScope) else { return }",
        ].joined(separator: " ")
        #expect(planWiring.contains(entryGuard))
        #expect(planWiring.contains(queuedGuard))
    }

    private func task(
        _ id: String, status: String, project: String? = nil, priority: String? = nil, created: Double = 0,
        completed: Double? = nil
    ) -> KanbanTaskSummary {
        KanbanTaskSummary(
            id: id, title: id, status: status, detail: nil, priority: priority, assignee: nil,
            completedAt: completed.map { Date(timeIntervalSince1970: $0) }, projectID: project,
            createdAt: Date(timeIntervalSince1970: created))
    }

    private func project(_ id: String, _ path: String) -> ProjectSummary {
        ProjectSummary(
            id: id, name: path, repoCount: 1, sessionCount: 0, sessionIDs: [], preview: nil, isActive: false)
    }

    @Test func tasksCreateRequiresCompleteAcknowledgmentAndRetainsRetryKey() {
        let receipt = #"{"id":"t_1","status":"running","board_slug":"work"}"#
        #expect(ControlCenterModel.tasksCreateAcknowledged(receipt, board: "work"))
        #expect(!ControlCenterModel.tasksCreateAcknowledged(receipt, board: "default"))
        #expect(!ControlCenterModel.tasksCreateAcknowledged(String(receipt.dropLast()), board: "work"))
        var retry = TaskCreateRetry()
        let original = retry.key(for: ["Title", "work"])
        #expect(retry.key(for: ["Title", "work"]) == original)
        #expect(retry.key(for: ["Edited", "work"]) != original)
    }

    @MainActor @Test func tasksExplicitStartRequiresEvidenceOfTheCurrentPark() {
        let key = KanbanTaskIdentity(boardSlug: "work", taskID: "t_2")
        var response: [String: Any] = [
            "task": ["id": "t_2", "status": "scheduled", "assignee": NSNull()],
            "links": ["parents": [String]()],
        ]
        #expect(ControlCenterModel.tasksDetailEvidence(response, for: key)?.parkEpisode == nil)
        response["events"] = [
            ["id": 1, "kind": "scheduled", "payload": ["reason": ControlCenterModel.parkedTaskReason]],
            ["id": 2, "kind": "assigned"],
        ]
        #expect(ControlCenterModel.tasksDetailEvidence(response, for: key)?.parkEpisode == "scheduled:1")
    }

    @Test func parsesProjectCreationAndParentsFromBoardRows() {
        let row: [String: Any] = [
            "id": "t_1", "title": "Wire it", "status": "todo", "project_id": "p_c998bd92",
            "created_at": 1_794_763_923, "link_counts": ["parents": 2, "children": 0],
        ]
        let parsed = ControlCenterModel.parseKanbanTaskSummary(row, boardSlug: "default")
        #expect(parsed?.projectID == "p_c998bd92")
        #expect(parsed?.createdAt == Date(timeIntervalSince1970: 1_794_763_923))
        #expect(parsed?.parentCount == 2)

        let bare = ControlCenterModel.parseKanbanTaskSummary(
            ["id": "t_2", "title": "Bare", "project_id": ""], boardSlug: nil)
        #expect(bare?.projectID == nil)
        #expect(bare?.createdAt == nil)
        #expect(bare?.parentCount == 0)
    }

    @MainActor
    @Test func tenantSurvivesKanbanProjections() throws {
        let row: [String: Any] = ["id": "t_1", "title": "Work", "tenant": " platform "]
        let task = try #require(ControlCenterModel.parseKanbanTaskSummary(row, boardSlug: "default"))
        #expect(task.tenant == "platform")
        #expect(task.forCombinedBoard(id: "gateway:t_1").tenant == "platform")
        #expect(ControlCenterModel.fallbackKanbanTaskDetail(task).tenant == "platform")
        let envelope = ["task": row]
        let data = try JSONSerialization.data(withJSONObject: envelope)
        #expect(ControlCenterModel.parseKanbanTaskSummary(String(decoding: data, as: UTF8.self))?.tenant == "platform")
        #expect(
            ControlCenterModel.parseKanbanTaskDetail(envelope, fallback: task, boardSlug: "default")?.tenant
                == "platform")
        for value in [NSNull() as Any, " ", 42] {
            var missing = row
            missing["tenant"] = value
            #expect(ControlCenterModel.parseKanbanTaskSummary(missing, boardSlug: nil)?.tenant == nil)
            #expect(ControlCenterModel.parseKanbanTaskDetail(missing, fallback: task, boardSlug: nil)?.tenant == nil)
        }
    }

    @Test func sectionsFollowTrackerOrderAndStayVisibleWhenEmpty() {
        let snapshot = TaskWorkspacePresentation.make(
            tasks: [task("a", status: "done"), task("b", status: "running"), task("c", status: "triage")],
            projects: [], scope: .all)
        #expect(
            snapshot.sections.map(\.lane) == [.triage, .todo, .ready, .running, .blocked, .review, .scheduled, .done])
        #expect(snapshot.sections.first { $0.lane == .running }?.title == "In progress")
        #expect(snapshot.sections.first { $0.lane == .review }?.title == "In review")
        #expect(snapshot.sections.first { $0.lane == .todo }?.tasks.isEmpty == true)
        #expect(snapshot.visibleCount == 3)
    }

    @Test func scopesFilterByProjectInboxAndNoProject() {
        let tasks = [
            task("herm-todo", status: "todo", project: "p_herm"),
            task("herm-review", status: "review", project: "p_herm"),
            task("loose-blocked", status: "blocked"),
            task("other-profile", status: "todo", project: "p_elsewhere"),
            task("old", status: "archived", project: "p_herm"),
        ]
        let projects = [project("p_herm", "/Users/me/Projects/herm"), project("p_cpipe", "/Users/me/Projects/cpipe")]

        let herm = TaskWorkspacePresentation.make(tasks: tasks, projects: projects, scope: .project("p_herm"))
        #expect(Set(herm.sections.flatMap(\.tasks).map(\.id)) == ["herm-todo", "herm-review"])

        let inbox = TaskWorkspacePresentation.make(tasks: tasks, projects: projects, scope: .inbox)
        #expect(Set(inbox.sections.flatMap(\.tasks).map(\.id)) == ["herm-review", "loose-blocked"])

        let loose = TaskWorkspacePresentation.make(tasks: tasks, projects: projects, scope: .noProject)
        #expect(loose.sections.flatMap(\.tasks).map(\.id) == ["loose-blocked"])

        let all = TaskWorkspacePresentation.make(tasks: tasks, projects: projects, scope: .all)
        #expect(all.allCount == 4)
        #expect(all.inboxCount == 2)
        #expect(all.noProjectCount == 1)
        #expect(all.allOpenCount == 4)
        #expect(all.noProjectOpenCount == 1)
        #expect(all.projects.map(\.name) == ["herm", "cpipe"])
        #expect(all.projects.map(\.count) == [2, 0])
    }

    @Test func attentionSubtitleCountsOnlyVisibleWorkWithoutAssumingWhoReviewsIt() {
        let parked = task("parked", status: "blocked")
        let tasks = [parked, task("blocked", status: "blocked"), task("review", status: "review")]
        let snapshot = TaskWorkspacePresentation.make(tasks: tasks, projects: [], scope: .inbox)
        #expect(snapshot.attentionTasks(excluding: [parked.taskIdentity]).map(\.id) == ["blocked", "review"])
        #expect(
            TaskWorkspacePresentation.listSubtitle(
                snapshot, scope: .inbox, loadState: .loaded,
                parked: [
                    parked.taskIdentity
                ]) == "1 blocked, 1 in review")
    }

    @Test func refreshFailureDoesNotLookLikeLoadingOrAnEmptyQueue() {
        let empty = TaskWorkspacePresentation.make(tasks: [], projects: [], scope: .inbox)
        let expected: [(TaskListLoadState, String)] = [
            (.loading, "Loading tasks…"),
            (.loaded, "Nothing blocked or in review"),
            (.failed(message: "Offline", stale: false), "Tasks unavailable"),
            (.failed(message: "Offline", stale: true), "Showing last loaded tasks"),
        ]
        for (state, subtitle) in expected {
            #expect(
                TaskWorkspacePresentation.listSubtitle(empty, scope: .inbox, loadState: state, parked: []) == subtitle)
        }
    }

    @Test func doneIsNewestFirstAndQueuesArePriorityFirst() {
        let snapshot = TaskWorkspacePresentation.make(
            tasks: [
                task("done-old", status: "done", completed: 10),
                task("done-new", status: "done", completed: 20),
                task("low", status: "todo", priority: "10", created: 5),
                task("high", status: "todo", priority: "90", created: 1),
                task("high-newer", status: "todo", priority: "90", created: 3),
            ], projects: [], scope: .all)
        #expect(snapshot.sections.first { $0.lane == .done }?.tasks.map(\.id) == ["done-new", "done-old"])
        #expect(snapshot.sections.first { $0.lane == .todo }?.tasks.map(\.id) == ["high-newer", "high", "low"])
    }

    @Test func duplicateFolderNamesGainTheirParentFolder() {
        let projects = [
            project("p_a", "/Users/me/Projects/iboard-lokal"),
            project("p_b", "/Users/me/Work/iboard-lokal"),
            project("p_c", "/Users/me/Projects/herm"),
            project("p_d", "ClimateRX"),
        ]
        let names = TaskWorkspacePresentation.make(tasks: [], projects: projects, scope: .all).projects.map(\.name)
        #expect(names.sorted() == ["ClimateRX", "Projects/iboard-lokal", "Work/iboard-lokal", "herm"].sorted())
        #expect(TaskWorkspacePresentation.title(for: .project("p_b"), projects: projects) == "Work/iboard-lokal")
    }

    @Test func activeProjectsLeadAndIdleProjectsFollowByName() {
        let projects = [
            project("p_z", "/x/zeta"), project("p_a", "/x/alpha"), project("p_m", "/x/mid"), project("p_b", "/x/beta"),
        ]
        let tasks = [
            task("1", status: "todo", project: "p_m"), task("2", status: "done", project: "p_z"),
            task("3", status: "review", project: "p_z"), task("4", status: "running", project: "p_z"),
        ]
        let snapshot = TaskWorkspacePresentation.make(tasks: tasks, projects: projects, scope: .all)
        #expect(snapshot.activeProjects.map(\.name) == ["zeta", "mid"])
        #expect(snapshot.idleProjects.map(\.name) == ["alpha", "beta"])
        #expect(snapshot.projects.first { $0.id == "p_z" }?.openCount == 2)
    }

    @Test func priorityBucketsIntoThreeBars() {
        #expect(TaskWorkspacePresentation.priorityLevel(nil) == 0)
        #expect(TaskWorkspacePresentation.priorityLevel("-1") == 0)
        #expect(TaskWorkspacePresentation.priorityLevel("0") == 0)
        #expect(TaskWorkspacePresentation.priorityLevel("2") == 1)
        #expect(TaskWorkspacePresentation.priorityLevel("39") == 1)
        #expect(TaskWorkspacePresentation.priorityLevel("40") == 2)
        #expect(TaskWorkspacePresentation.priorityLevel("79") == 2)
        #expect(TaskWorkspacePresentation.priorityLevel("80") == 3)
        #expect(TaskWorkspacePresentation.priorityLevel("high") == 0)
    }

    @Test func scopeTitlesNameTheProject() {
        let projects = [project("p_herm", "/Users/me/Projects/herm"), project("p_x", "ClimateRX")]
        #expect(TaskWorkspacePresentation.title(for: .inbox, projects: projects) == "Needs you")
        #expect(TaskWorkspacePresentation.title(for: .toPlan(projectID: nil), projects: projects) == "To plan")
        #expect(TaskWorkspacePresentation.title(for: .all, projects: projects) == "All tasks")
        #expect(TaskWorkspacePresentation.title(for: .noProject, projects: projects) == "No project")
        #expect(TaskWorkspacePresentation.title(for: .project("p_herm"), projects: projects) == "herm")
        #expect(TaskWorkspacePresentation.title(for: .project("p_x"), projects: projects) == "ClimateRX")
        #expect(TaskWorkspacePresentation.title(for: .project("p_gone"), projects: projects) == "Project")
    }
}
