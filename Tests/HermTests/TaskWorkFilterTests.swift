import Foundation
import Testing
@testable import Herm

struct TaskWorkFilterTests {
    @Test func savedCriteriaFollowCurrentTaskFields() throws {
        let pin = TaskWorkFilter(query: "  TaSk-7 ", owner: "Forge", status: "Review", priority: "2").normalized
        let restored = try JSONDecoder().decode(TaskWorkFilter.self, from: JSONEncoder().encode(pin))
        #expect(restored == pin)
        #expect(restored.matches(title: "Fix row", id: "task-72", assignee: "Forge", lane: "Review", rank: "2"))
        #expect(!restored.matches(title: "Fix row", id: "task-72", assignee: "Forge", lane: "Done", rank: "2"))
        #expect(!restored.matches(title: "Fix row", id: "task-72", assignee: "Forge", lane: "Review", rank: nil))
    }

    @Test func searchTitleAndUnassigned() {
        let filter = TaskWorkFilter(query: "row", unassigned: true)
        #expect(filter.matches(title: "Fix ROW", id: "a", assignee: nil, lane: "Todo", rank: nil))
        #expect(!filter.matches(title: "Fix ROW", id: "a", assignee: "Forge", lane: "Todo", rank: nil))
    }
}
