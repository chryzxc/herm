import Foundation
import Testing

@testable import Herm

struct TaskWorkFilterTests {
    @Test func statusBreakdownPreservesOtherCriteria() {
        var filter = TaskWorkFilter(
            query: "  abc ", owner: "Rook", status: "Review", priority: "2", creationOrder: .oldestFirst)
        let scope = filter.statusScope
        #expect(scope == TaskWorkFilter(query: "abc", owner: "Rook", priority: "2", creationOrder: .oldestFirst))
        filter.toggleStatus("Blocked")
        #expect(filter.status == "Blocked")
        filter.toggleStatus("Blocked")
        #expect(filter.normalized == scope)
    }

    @Test func savedCriteriaFollowCurrentTaskFields() throws {
        let pin = TaskWorkFilter(query: "  TaSk-7 ", owner: "Rook", status: "Review", priority: "2").normalized
        let restored = try JSONDecoder().decode(TaskWorkFilter.self, from: JSONEncoder().encode(pin))
        #expect(restored == pin)
        #expect(restored.matches(title: "Fix row", id: "task-72", assignee: "Rook", lane: "Review", rank: "2"))
        #expect(!restored.matches(title: "Fix row", id: "task-72", assignee: "Rook", lane: "Done", rank: "2"))
        #expect(!restored.matches(title: "Fix row", id: "task-72", assignee: "Rook", lane: "Review", rank: nil))
    }

    @Test func searchTitleAndUnassigned() {
        let filter = TaskWorkFilter(query: "row", unassigned: true)
        #expect(filter.matches(title: "Fix ROW", id: "a", assignee: nil, lane: "Todo", rank: nil))
        #expect(!filter.matches(title: "Fix ROW", id: "a", assignee: "Rook", lane: "Todo", rank: nil))
    }

    @Test func creationDateSortUsesGatewayTimestampsAndKeepsUndatedTasksLast() {
        let old = Date(timeIntervalSince1970: 10)
        let new = Date(timeIntervalSince1970: 20)
        let inputs: [(String, Date?)] = [("unknown", nil), ("older", old), ("newer", new), ("tie", old)]
        let tasks = inputs.map { id, date in
            KanbanTaskSummary(
                id: id, title: id, status: "todo", detail: nil, priority: nil, assignee: nil,
                latestEventAt: new, createdAt: date
            ).forCombinedBoard(id: "gateway:\(id)")
        }
        let newest = TaskWorkFilter(creationOrder: .newestFirst)
        let oldest = TaskWorkFilter(creationOrder: .oldestFirst)
        #expect(
            newest.ordered(tasks).map(\.id) == ["gateway:newer", "gateway:older", "gateway:tie", "gateway:unknown"])
        #expect(
            oldest.ordered(tasks).map(\.id) == ["gateway:older", "gateway:tie", "gateway:newer", "gateway:unknown"])
        #expect(TaskWorkFilter().ordered(tasks) == tasks)
        #expect(!newest.hasFilters)
    }

    @Test func creationOrderPersistsAndExistingPinsUseDefaultOrder() throws {
        let pin = TaskWorkFilter(query: "task", creationOrder: .oldestFirst)
        let restored = try JSONDecoder().decode(TaskWorkFilter.self, from: JSONEncoder().encode(pin))
        #expect(restored == pin)
        let legacy = try JSONDecoder().decode(
            TaskWorkFilter.self, from: Data(#"{"query":"task","unassigned":false}"#.utf8))
        #expect(legacy == TaskWorkFilter(query: "task"))
    }
}
