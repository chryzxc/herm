import Testing

@testable import Herm

struct GoalPathTests {
    @Test func pathUsesDocumentParentsInRootFirstOrder() {
        let items = [
            GoalPathItem(id: "one", title: "Milestone", parentID: nil),
            GoalPathItem(id: "two", title: "Work", parentID: "one"),
            GoalPathItem(id: "three", title: "Task", parentID: "two"),
        ]
        #expect(GoalPath.ancestors(of: "three", in: items).map(\.id) == ["one", "two"])
        #expect(GoalPath.ancestors(of: "one", in: items).isEmpty)
        #expect(GoalPath.ancestors(of: "missing", in: items).isEmpty)
    }

    @Test func brokenAndCyclicPathsAreNotPresentedAsComplete() {
        let broken = [GoalPathItem(id: "a", title: "A", parentID: "missing")]
        let cycle = [
            GoalPathItem(id: "a", title: "A", parentID: "b"),
            GoalPathItem(id: "b", title: "B", parentID: "a"),
        ]
        #expect(GoalPath.ancestors(of: "a", in: broken).isEmpty)
        #expect(GoalPath.ancestors(of: "a", in: cycle).isEmpty)
    }
}
