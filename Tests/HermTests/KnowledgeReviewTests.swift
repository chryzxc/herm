import Testing

@testable import Herm

struct KnowledgeReviewTests {
    @Test func scopeAndConflict() {
        let graph: [String: Any] = [
            "nodes": [
                ["id": "a", "kind": "memory", "label": "Room: east"],
                ["id": "b", "kind": "fact", "label": "room = West", "profile": "demo"],
                ["id": "c", "kind": "memory", "label": "room: north", "profile": "other"],
            ],
            "edges": [["source": "a", "target": "c"], ["source": "a", "target": "b"]],
        ]
        let nodes = HermesJourneyNode.parse(graph, profile: "demo")
        #expect(nodes.map(\.id) == ["a", "b"])
        #expect(nodes.first?.neighbors == ["b"])
        #expect(KnowledgeReview(nodes).candidates(nodes[0]).count == 2)
        #expect(KnowledgeReview([nodes[0]]).candidates(nodes[0]).isEmpty)
    }
}
