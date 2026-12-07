import Foundation
import Testing

@testable import Herm

@MainActor
struct TaskPlanOutlineTests {
    @Test func confirmationRevealsOnlyTheExactBoardRowAfterItLoads() {
        let task = KanbanTaskSummary(
            id: "same", boardSlug: "work", title: "Imported task", status: "done", detail: nil,
            priority: nil, assignee: nil)
        let other = KanbanTaskSummary(
            id: "same", boardSlug: "other", title: "Other board", status: "todo", detail: nil,
            priority: nil, assignee: nil)
        func sections(_ tasks: [KanbanTaskSummary]) -> [TaskPlanSection] {
            TaskPlanOutline.sections(tasks: tasks, allTasks: tasks, parents: [:], groupByProject: false, projects: [])
        }
        #expect(TaskPlanOutline.revealTarget(task.taskIdentity, in: sections([other])) == nil)
        let target = TaskPlanOutline.revealTarget(task.taskIdentity, in: sections([other, task]))
        #expect(target?.row == task.taskIdentity)
        #expect(target?.finishedSection == "scope")
    }

    private func key(_ id: String) -> KanbanTaskIdentity { KanbanTaskIdentity(boardSlug: nil, taskID: id) }

    private func task(
        _ id: String, status: String = "todo", project: String? = nil, created: Double = 0, completed: Double? = nil
    ) -> KanbanTaskSummary {
        KanbanTaskSummary(
            id: id, title: id, status: status, detail: nil, priority: nil, assignee: nil,
            completedAt: completed.map { Date(timeIntervalSince1970: $0) }, projectID: project,
            createdAt: Date(timeIntervalSince1970: created))
    }

    @Test func childrenNestUnderTheTaskTheyWaitOn() {
        let tasks = [
            task("plan", status: "done", created: 1), task("build", created: 2), task("ship", created: 3),
            task("docs", created: 4), task("solo", created: 5),
        ]
        let parents = [key("build"): ["plan"], key("ship"): ["build"], key("docs"): ["plan"]]
        let (open, finished) = TaskPlanOutline.chains(tasks: tasks, allTasks: tasks, parents: parents)
        #expect(open.map(\.id.taskID) == ["plan", "solo"])
        #expect(open[0].lines.map(\.id.taskID) == ["plan", "build", "ship", "docs"])
        #expect(open[0].lines.map(\.depth) == [0, 1, 2, 1])
        #expect(open[0].doneCount == 1)
        #expect(finished.isEmpty)
    }

    @Test func aTaskWithSeveralParentsNestsUnderTheOldestAndCountsTheRest() {
        let tasks = [
            task("a", created: 1), task("b", status: "done", created: 2), task("c", created: 3), task("d", created: 4),
        ]
        let (open, _) = TaskPlanOutline.chains(tasks: tasks, allTasks: tasks, parents: [key("d"): ["c", "a", "b"]])
        #expect(open.first { $0.id == key("a") }?.lines.map(\.id.taskID) == ["a", "d"])
        // c is unfinished and not the drawn parent; b is done.
        #expect(open.flatMap(\.lines).first { $0.id == key("d") }?.otherOpenParents == 1)
    }

    @Test func parentsOutsideTheScopeLeaveTheTaskAtTheTop() {
        let outside = task("elsewhere", project: "p_other")
        let mine = task("mine", project: "p_herm")
        let (open, _) = TaskPlanOutline.chains(
            tasks: [mine], allTasks: [outside, mine], parents: [key("mine"): ["elsewhere"]])
        #expect(open.map(\.id.taskID) == ["mine"])
        #expect(open[0].head.depth == 0)
        #expect(open[0].head.otherOpenParents == 1)
    }

    @Test func finishedChainsFoldAwayNewestFirst() {
        let tasks = [
            task("old", status: "done", created: 1, completed: 10),
            task("new", status: "done", created: 2, completed: 20), task("open", created: 3),
        ]
        let (open, finished) = TaskPlanOutline.chains(tasks: tasks, allTasks: tasks, parents: [:])
        #expect(open.map(\.id.taskID) == ["open"])
        #expect(finished.map(\.id.taskID) == ["new", "old"])
    }

    @Test func allTasksGroupsByProjectBusiestFirstWithNoProjectLast() {
        let tasks = [task("x", project: "p_a"), task("y", project: "p_b"), task("z", project: "p_b"), task("loose")]
        let projects = [
            TaskProjectEntry(id: "p_a", name: "alpha", path: "/alpha", count: 1, openCount: 1),
            TaskProjectEntry(id: "p_b", name: "beta", path: "/beta", count: 2, openCount: 2),
        ]
        let sections = TaskPlanOutline.sections(
            tasks: tasks, allTasks: tasks, parents: [:], groupByProject: true, projects: projects)
        #expect(sections.map(\.title) == ["beta", "alpha", "No project"])
        let reordered = TaskPlanOutline.sections(
            tasks: tasks, allTasks: tasks, parents: [:], groupByProject: true, projects: projects,
            projectOrder: [.noProject, .project("p_a"), .project("p_b")])
        #expect(reordered.map(\.title) == ["No project", "alpha", "beta"])
    }

    @Test func newLinesAttachToTheNearestLineOneLevelUp() {
        let tasks = [task("a", created: 1), task("b", created: 2), task("c", created: 3)]
        let (open, _) = TaskPlanOutline.chains(
            tasks: tasks, allTasks: tasks, parents: [key("b"): ["a"], key("c"): ["b"]])
        let lines = open[0].lines
        #expect(TaskPlanOutline.maxDepthForNewLine(after: lines) == 3)
        #expect(TaskPlanOutline.parentForNewLine(after: lines, depth: 0) == nil)
        #expect(TaskPlanOutline.parentForNewLine(after: lines, depth: 1)?.id == key("a"))
        #expect(TaskPlanOutline.parentForNewLine(after: lines, depth: 3)?.id == key("c"))
    }

    @Test func inlineBotPickerOnlyCompletesTheTrailingMention() throws {
        for (draft, expected) in [("@", "@"), ("Fix login @Ne", "@Ne")] {
            let range = try #require(TaskPlanOutline.draftMention(in: draft))
            #expect(String(draft[range]) == expected)
        }
        #expect(TaskPlanOutline.draftMention(in: "Email name@example.com") == nil)
        #expect(TaskPlanOutline.draftMention(in: "Fix login @nexus ") == nil)
    }

    @Test func draftAssigneeIsAKnownBotMention() {
        let known = TaskPlanOutline.parseDraft("Fix login @Forge now", botIDs: ["forge"])
        #expect(known.title == "Fix login now")
        #expect(known.assignee == "forge")
        let unknown = TaskPlanOutline.parseDraft("Email @someone", botIDs: ["forge"])
        #expect(unknown.title == "Email @someone")
        #expect(unknown.assignee == nil)
    }

    @Test func parentIDsComeFromKanbanShowOutput() {
        let output = #"{"task": {"id": "t_2", "title": "B"}, "parents": ["t_1"], "children": []}"#
        #expect(ControlCenterModel.kanbanParentIDs(fromShowOutput: output) == ["t_1"])
        #expect(ControlCenterModel.kanbanParentIDs(fromShowOutput: "not json") == nil)
    }
}
