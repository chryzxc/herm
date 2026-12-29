import Foundation
import Testing

@testable import Herm

struct KnowledgeGraphTests {
    @Test func boundedNeighborhoodAndStableLayout() {
        let rows = (0..<100).map { ["id": "n\($0)", "category": "group\($0 % 3)"] }
        let edges = (0..<99).map { ["source": "n99", "target": "n\($0)"] }
        let nodes = HermesJourneyNode.parse(["nodes": rows, "edges": edges], profile: nil)
        let graph = KnowledgeGraph(nodes, focus: "n99")
        #expect(graph.nodes.count == KnowledgeGraph.limit)
        #expect(graph.nodes.first?.id == "n99")
        #expect(graph.points.first?.x == 0.5)
        #expect(graph.points.first?.y == 0.5)
        #expect(graph.links.count == graph.nodes.count - 1)
        #expect(graph.points == KnowledgeGraph(nodes, focus: "n99").points)
        #expect(graph.points.allSatisfy { (0...1).contains($0.x) && (0...1).contains($0.y) })
    }

    @Test func groupingIsNotEvidence() {
        let rows = [["id": "one", "category": "Research"], ["id": "two", "category": "Research"]]
        let nodes = HermesJourneyNode.parse(["nodes": rows], profile: nil)
        #expect(KnowledgeGraph(nodes, focus: nil).links.isEmpty)
        #expect(KnowledgeGraph(nodes, focus: "one").nodes.map(\.id) == ["one"])
        #expect(KnowledgeGraph([], focus: nil).points.isEmpty)
    }

    @Test func categoryAttractsAcrossKindsWithFallback() {
        let rows = [
            ["id": "a", "category": " Notes ", "kind": "fact"],
            ["id": "b", "category": "Notes", "kind": "memory"],
            ["id": "c", "category": " ", "kind": "skill"],
        ]
        let graph = KnowledgeGraph(HermesJourneyNode.parse(["nodes": rows], profile: nil), focus: nil)
        #expect(graph.groups == ["Notes", "skill"])
        let xs = graph.points.map(\.x)
        #expect(abs(xs[0] - xs[1]) < abs(xs[0] - xs[2]))
    }
}
