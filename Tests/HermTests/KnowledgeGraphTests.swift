import Foundation
import Testing

@testable import Herm

struct KnowledgeGraphTests {
    @Test func layoutReuseTracksVisibleNodesAndFocusWithoutFreezingTotal() {
        let cache = KnowledgeGraph.LayoutCache()
        let rows = (0...KnowledgeGraph.limit).map { ["id": "n\($0)", "category": "Notes"] }
        let nodes = HermesJourneyNode.parse(["nodes": rows], profile: nil)
        let first = KnowledgeGraph(Array(nodes.dropLast()), focus: nil, layout: cache)
        let next = KnowledgeGraph(nodes, focus: nil, layout: cache)
        #expect(next.points == first.points)
        #expect(next.total == first.total + 1)
        let page = KnowledgeGraph(nodes, focus: nil, page: 1, layout: cache)
        #expect(page.nodes.count == 1 && page.points.count == 1)

        let pair = Array(rows.prefix(2))
        let linked = HermesJourneyNode.parse(
            ["nodes": pair, "edges": [["source": "n0", "target": "n1"]]], profile: nil)
        let unlinked = KnowledgeGraph(Array(nodes.prefix(2)), focus: nil, layout: cache)
        let connected = KnowledgeGraph(linked, focus: nil, layout: cache)
        #expect(unlinked.links.isEmpty && connected.links.count == 1)
        let centered = KnowledgeGraph(linked, focus: "n0", layout: cache)
        #expect(centered.points == KnowledgeGraph(linked, focus: "n0").points)
        #expect(centered.points != connected.points)
    }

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
