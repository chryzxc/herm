import Foundation
import Testing

@testable import Herm

struct ProjectRoadmapTests {
    private let map = SpecMap(
        title: "Guide",
        lanes: [
            SpecMapLane(
                id: "s", title: "Steps",
                nodes: ["A", "B", "C"].map {
                    SpecMapNode(id: $0, title: $0, line: 1)
                })
        ], edges: [SpecMapEdge(source: "A", target: "B", kind: .dependency)])

    @Test func linksCheckDocumentAndDraftTogether() {
        var draft = RoadmapDraft()
        #expect(draft.issue(from: "B", to: "B", in: map) != nil)
        #expect(draft.issue(from: "A", to: "B", in: map) != nil)
        #expect(draft.issue(from: "A", to: "missing", in: map) != nil)
        let added = draft.add(from: "B", to: "C", in: map)
        #expect(added)
        let cycle = draft.add(from: "C", to: "A", in: map)
        #expect(!cycle)
        draft.undoLink()
        let afterUndo = draft.add(from: "C", to: "A", in: map)
        #expect(afterUndo)
        #expect(map.edges.count == 1)
    }

    @Test func scheduleKeepsUndatedTasksInSourceOrder() {
        var draft = RoadmapDraft()
        draft.dates["C"] = .now
        #expect(draft.scheduled(map).map(\.id) == ["C", "A", "B"])
    }
}
