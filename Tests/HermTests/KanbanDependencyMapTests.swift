import SwiftUI
import Testing

@testable import Herm

@MainActor
struct KanbanDependencyMapTests {
    private typealias Page = KanbanDependencyPage
    private let control = ControlCenterModel()

    private func task(_ id: String, board: String? = "work", title: String = "Task") -> KanbanTaskSummary {
        KanbanTaskSummary(
            id: id, boardSlug: board, title: title, status: "todo", detail: nil, priority: nil, assignee: nil)
    }

    private func detail() -> KanbanTaskDetail {
        KanbanTaskDetail(
            id: "publish", boardSlug: "work", title: "Publish", body: nil, status: "ready",
            priority: nil, assignee: nil, runs: [])
    }

    @Test func directionAndIdentitySurviveDuplicatesAndARefreshThatShrinksThePage() {
        let parents = Page(.parent, ids: ["a", "a", "b"], page: -1)
        let children = Page(.child, ids: ["b", "c", "a"], page: .max)
        #expect(parents.page == 0)
        #expect(parents.links == [.init(direction: .parent, id: "a")])
        #expect(children.page == 1)
        #expect(children.links == [.init(direction: .child, id: "a")])
        #expect(Set(parents.links + children.links).count == 2)
        let updated = Page(.child, ids: ["c"], page: children.page)
        #expect(updated.page == 0)
        #expect(updated.links.map(\.id) == ["c"])
        #expect(Page(.child, ids: [], page: .max).links.isEmpty)
    }

    @Test func denseGraphRetainsOnlyBothVisibleSlicesAndSupportsTheLastPage() {
        let ids = (0..<20_001).map { "task-\($0)" }
        let parents = Page(.parent, ids: ids, page: 9_999)
        let children = Page(.child, ids: ids, page: 0)
        let visible = (parents.links + children.links).map(\.id)
        #expect(visible == ["task-19998", "task-19999", "task-0", "task-1"])
        let last = Page(.parent, ids: ids, page: parents.lastPage)
        #expect(last.links.map(\.id) == ["task-20000"])
        let lookup = Page.Lookup(boardSlug: "work", scope: .init(control), ids: visible)
        let matches = lookup.resolve(board: ids.map { task($0) }, aggregate: [])
        #expect(Set(matches.keys) == Set(visible))
    }

    @Test func onlyMatchingBoardsCanOpenAndCurrentBoardWinsOverAggregate() {
        let current = [task("a", board: "other"), task("a", title: "Current"), task("b", board: nil)]
        let all = [task("a", title: "Aggregate"), task("b"), task("c", board: "other")]
        let lookup = Page.Lookup(boardSlug: "work", scope: .init(control), ids: ["a", "b", "c"])
        let targets = lookup.resolve(board: current, aggregate: all)
        #expect(targets["a"]?.task.title == "Current")
        #expect(targets["a"]?.inBoard == true)
        #expect(targets["b"]?.inBoard == false)
        #expect(targets["c"] == nil)
        #expect(lookup.resolve(board: [], aggregate: all)["a"]?.task.title == "Aggregate")
        for slug in [nil, ""] as [String?] {
            let unscoped = Page.Lookup(boardSlug: slug, scope: .init(control), ids: ["a"])
            #expect(unscoped.resolve(board: [task("a", board: slug)], aggregate: all).isEmpty)
        }
    }

    @Test func linkedDetailHasPriorityAndResultsBelongToDownstreamLinks() {
        var detail = detail()
        detail.linkedTasks["a"] = .init(title: "Review", status: "done", result: "Published")
        let lookup = Page.Lookup(boardSlug: "work", scope: .init(control), ids: ["a", "b"])
        let targets = lookup.resolve(board: [task("a"), task("b")], aggregate: [])
        let child = Page.Card(.init(direction: .child, id: "a"), detail: detail, targets: targets)
        #expect(child.title == "Review")
        #expect(child.status == "done")
        #expect(child.result == "Published")
        #expect(child.target?.task.id == "a")
        let parent = Page.Card(.init(direction: .parent, id: "a"), detail: detail, targets: [:])
        #expect(parent.title == "Review")
        #expect(parent.result == nil)
        #expect(parent.target == nil)
        let fallback = Page.Card(.init(direction: .child, id: "b"), detail: detail, targets: targets)
        #expect(fallback.title == "Task")
        #expect(fallback.status == "todo")
        let unknown = Page.Card(.init(direction: .child, id: "c"), detail: detail, targets: targets)
        #expect(unknown.title == "c")
        #expect(unknown.status == nil)
        #expect(unknown.target == nil)
        #expect(KanbanBoardPresentation.knownLane(for: "custom") == nil)
        #expect(KanbanBoardPresentation.knownLane(for: "running") == .running)
    }

    @Test func selectedTaskPreviewsItsRecordedEventAndKeepsTheRunResultInOverview() {
        var detail = detail()
        detail.events = [.init(id: "1", kind: "blocked", note: "initial_status", runID: nil, createdAt: nil)]
        detail.result = "Earlier report"
        let center = Page.Card(current: detail)
        #expect(center.link == .init(direction: .current, id: "publish"))
        #expect(center.activity == "This task was created in Blocked.")
        #expect(center.result == nil)
        #expect(center.target == nil)
        detail.events = [
            .init(id: "2", kind: "failed", note: "See https://example.invalid", runID: nil, createdAt: nil)
        ]
        #expect(Page.Card(current: detail).activity == "See ••••")
    }

    @Test func lookupsDistinguishGatewayProfileBindingAndReplacedInventoriesWithIdenticalCounts() {
        let other = ControlCenterModel()
        other.kanbanTasks = [task("a")]
        control.kanbanTasks = [task("a")]
        let first = Page.Scope(control)
        #expect(first != Page.Scope(other))
        control.kanbanTasks = [task("b")]
        let second = Page.Scope(control)
        #expect(first != second)
        control.globalKanbanTasks = [task("c")]
        let third = Page.Scope(control)
        #expect(second != third)
        control.clientBindingGeneration &+= 1
        let rebound = Page.Scope(control)
        #expect(third != rebound)
        control.projectProfileID = "profile-two"
        #expect(rebound != Page.Scope(control))
    }

    @Test func compactAndWideMapsStayBoundedWhenLinkCountsGrow() {
        func height(count: Int, width: CGFloat) -> CGFloat {
            var detail = detail()
            detail.parents = (0..<count).map { "parent-\($0)" }
            detail.children = (0..<count).map { "child-\($0)" }
            let map = KanbanDependencyMap(detail: detail, scope: .init(control), board: [], aggregate: []) { _ in }
            return NSHostingView(rootView: map.frame(width: width)).fittingSize.height
        }
        let stacked = height(count: 4, width: 240)
        let compact = height(count: 4, width: 420)
        let wide = height(count: 4, width: 660)
        #expect(wide > 0 && wide < compact && compact < stacked)
        #expect(abs(stacked - height(count: 10_000, width: 240)) < 1)
        #expect(abs(compact - height(count: 10_000, width: 420)) < 1)
        #expect(abs(wide - height(count: 10_000, width: 660)) < 1)
        // At intermediate widths, longer page counts can push one complete
        // pager to a second line. Link count cannot grow the graph itself.
        let intermediate = height(count: 10_000, width: 300)
        #expect(intermediate == compact || intermediate == stacked)
    }
}
