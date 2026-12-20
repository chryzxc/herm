import Testing

@testable import Herm

struct KanbanBoardFilterTests {
    private let tasks = [
        KanbanTaskSummary(
            id: "a1", boardSlug: "operations", title: "Café rollout", status: "failed",
            detail: "Verify release notes", priority: "80", assignee: "Reviewer", currentStepKey: "prepare",
            parentCount: 2),
        KanbanTaskSummary(
            id: "b2", title: "Release review", status: "review", detail: nil, priority: "79", assignee: "  "),
        KanbanTaskSummary(
            id: "c3", title: "Archive", status: "completed", detail: nil, priority: nil, assignee: nil),
    ]

    @Test func focusUsesBoardStatusAndPriorityRules() {
        func ids(_ focus: KanbanBoardFilter.Focus) -> [String] {
            KanbanBoardFilter(focus: focus).apply(to: tasks).map(\.id)
        }
        #expect(ids(.all) == ["a1", "b2", "c3"])
        #expect(ids(.open) == ["a1", "b2"])
        #expect(ids(.attention) == ["a1", "b2"])
        #expect(ids(.high) == ["a1"])
        #expect(ids(.unassigned) == ["b2", "c3"])
        #expect(ids(.dependencies) == ["a1"])
    }

    @Test func termsCombineAcrossFieldsAndRespectFocusAndSourceOrder() {
        var filter = KanbanBoardFilter(query: "  RELEASE\n")
        #expect(filter.apply(to: tasks) == Array(tasks.prefix(2)))
        filter.focus = .unassigned
        #expect(filter.apply(to: tasks) == [tasks[1]])
        filter.query = "notes"
        #expect(filter.apply(to: tasks).isEmpty)
        filter = KanbanBoardFilter(query: "CAFE reviewer operations A1 notes")
        #expect(filter.apply(to: tasks) == [tasks[0]])
        #expect(KanbanBoardFilter(query: "   ").apply(to: tasks) == tasks)
    }

    @Test func combinedSearchUsesOriginalIDAndKeepsGatewayIdentity() {
        let combined = tasks[0].forCombinedBoard(id: "internal-route")
        let ids = [combined.id: tasks[0].id]
        let filter = KanbanBoardFilter(query: "remote prepare a1", focus: .dependencies)
        let matches = filter.apply(to: [combined], originalIDs: ids) { _ in "Remote" }
        #expect(matches == [combined])
        let hidden = KanbanBoardFilter(query: "internal-route")
        #expect(hidden.apply(to: [combined], originalIDs: ids).isEmpty)
    }
}
