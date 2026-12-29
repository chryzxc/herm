import Testing

@testable import Herm

struct KanbanBoardTraceTests {
    private func task(_ id: String, _ board: String? = "work") -> KanbanTaskSummary {
        KanbanTaskSummary(
            id: id, boardSlug: board, title: id, status: "ready", detail: nil, priority: nil, assignee: nil,
            parentCount: 2)
    }

    private var detail: KanbanTaskDetail {
        var value = KanbanTaskDetail(
            id: "draft", boardSlug: "work", title: "Draft", body: nil, status: "ready", priority: nil,
            assignee: nil, runs: [])
        value.parents = ["copy", "art", "art", "draft"]
        value.children = ["proof", "hidden"]
        return value
    }

    @Test func onlyRecordedVisibleEdgesInBoardOrder() throws {
        let tasks = [task("art"), task("draft"), task("proof"), task("copy"), task("other")]
        let trace = try #require(KanbanBoardTrace(detail: detail, selection: "draft", visible: tasks))
        #expect(trace.parents.map(\.id) == ["art", "copy"])
        #expect(trace.children.map(\.id) == ["proof"])
        #expect(trace.current.id == "draft")
        #expect(trace.hasHiddenLinks)
        #expect(trace.role(for: "other") == nil)
        #expect(trace.role(for: "art") == "Waits on")
        #expect(trace.role(for: "proof") == "Needed by")
    }

    @Test func staleSelectionUnknownBoardAndFilteredRootCannotTrace() {
        let tasks = [task("draft"), task("art")]
        #expect(KanbanBoardTrace(detail: detail, selection: "art", visible: tasks) == nil)
        #expect(KanbanBoardTrace(detail: detail, selection: nil, visible: tasks) == nil)
        for board in [nil, "", "elsewhere"] as [String?] {
            let visible = [task("draft", board), task("art")]
            #expect(KanbanBoardTrace(detail: detail, selection: "draft", visible: visible) == nil)
        }
        #expect(KanbanBoardTrace(detail: detail, selection: "draft", visible: [task("art")]) == nil)
        #expect(KanbanBoardTrace(detail: nil, selection: "draft", visible: tasks) == nil)
    }

    @Test func drillThroughReplacesRatherThanExtendsTheSelectedPath() throws {
        let tasks = [task("draft"), task("art"), task("copy"), task("proof")]
        var next = KanbanTaskDetail(
            id: "proof", boardSlug: "work", title: "Proof", body: nil, status: "ready", priority: nil,
            assignee: nil, runs: [])
        next.parents = ["draft"]
        let trace = try #require(KanbanBoardTrace(detail: next, selection: "proof", visible: tasks))
        #expect(trace.hasTargets && !trace.hasHiddenLinks)
        #expect(trace.isParent("draft") && !trace.isChild("draft"))
        #expect(trace.role(for: "art") == nil)
        #expect(trace.role(for: "copy") == nil)
        #expect(trace.children.isEmpty)
    }

    @Test func neverInferLinksFromCountsOrForeignIDs() throws {
        let tasks = [task("draft"), task("art", "elsewhere"), task("copy", nil)]
        let trace = try #require(KanbanBoardTrace(detail: detail, selection: "draft", visible: tasks))
        #expect(trace.parents.isEmpty && trace.children.isEmpty && trace.hasHiddenLinks)
        var empty = detail
        empty.parents = []
        empty.children = []
        #expect(KanbanBoardTrace(detail: empty, selection: "draft", visible: tasks) == nil)
    }
}
