import Foundation
import Testing

@testable import Herm

struct KnowledgeRouteTests {
    @Test func sourceHistoryRequiresExactAttributionAndDoesNotCreateEdges() {
        let rows: [[String: Any]] = [
            ["id": "a", "createdBy": "Field notes"],
            ["id": "b", "createdBy": "Field notes", "timestamp": 10],
            ["id": "c", "createdBy": "Field notes", "timestamp": 20],
            ["id": "d", "createdBy": "Field notes archive"],
            ["id": "e", "createdBy": "Field notes", "profile": "other"],
            ["id": "f", "label": "Field notes"],
            ["id": "g", "createdBy": "/private/path"],
        ]
        let nodes = HermesJourneyNode.parse(["nodes": rows], profile: "sample")
        var route = KnowledgeRoute()
        route.visit(.source("Field notes"), selecting: "a")
        let matches = route.matches(nodes)
        #expect(matches.map(\.id) == ["c", "b", "a"])
        #expect(KnowledgeGraph(matches, focus: nil).links.isEmpty)
        #expect(nodes.suffix(2).compactMap(KnowledgeRoute.source).isEmpty)
    }

    @Test func backRestoresSearchPageAndSelectionAcrossHops() {
        var route = KnowledgeRoute()
        route.search("notes")
        route.current.page = 2
        route.current.selection = "a"
        route.visit(.source("Field notes"), selecting: "a")
        route.current.selection = "b"
        route.visit(.neighbors("b"), selecting: "b")
        route.back()
        #expect(route.current.scope == .source("Field notes"))
        #expect(route.current.selection == "b")
        route.back()
        #expect(route.current.query == "notes")
        #expect(route.current.page == 2)
        #expect(route.current.selection == "a")
        #expect(!route.canGoBack)
    }

    @Test func sourceOpensOnThePageContainingTheSelectedEntry() {
        let rows = (0...40).map { ["id": "n\($0)", "createdBy": "Survey"] }
        let nodes = HermesJourneyNode.parse(["nodes": rows], profile: nil)
        var route = KnowledgeRoute()
        route.showSource("Survey", for: "n39", in: nodes)
        let graph = KnowledgeGraph(route.matches(nodes), focus: nil, page: route.current.page)
        #expect(graph.nodes.contains { $0.id == route.current.selection })
        #expect(graph.total == nodes.count)
    }

    @Test func pagingKeepsHubAndReachesEveryNeighborOnce() {
        let rows = (0...70).map { ["id": "n\($0)"] }
        let edges = (1...70).map { ["source": "n0", "target": "n\($0)"] }
        let nodes = HermesJourneyNode.parse(["nodes": rows, "edges": edges], profile: nil)
        let pages = (0...2).map { KnowledgeGraph(nodes, focus: "n0", page: $0) }
        for graph in pages {
            #expect(graph.nodes.first?.id == "n0")
            #expect(graph.total == nodes.count)
            #expect(graph.nodes.count <= KnowledgeGraph.limit)
            #expect(graph.links.count == graph.nodes.count - 1)
        }
        #expect(pages.flatMap { $0.nodes.dropFirst() } == Array(nodes.dropFirst()))
    }
}
