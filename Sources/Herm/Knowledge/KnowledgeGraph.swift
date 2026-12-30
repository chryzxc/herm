import CoreGraphics
import Foundation

/// Visit-local only. Returning restores the query, page and selection, never a memory body.
struct KnowledgeRoute {
    enum Scope: Equatable {
        case topics
        case source(String)
        case neighbors(String)
    }

    struct Location {
        var scope: Scope = .topics
        var query = ""
        var selection: String?
        var page = 0
    }

    var current = Location()
    private var trail: [Location] = []
    var canGoBack: Bool { !trail.isEmpty }

    static func source(_ node: HermesJourneyNode) -> String? {
        guard let name = node.createdBy?.trimmingCharacters(in: .whitespacesAndNewlines),
            !name.isEmpty, name.count <= 120,
            name.allSatisfy({ $0.isLetter || $0.isNumber || " ._-".contains($0) })
        else { return nil }
        return name
    }

    func matches(_ nodes: [HermesJourneyNode]) -> [HermesJourneyNode] {
        switch current.scope {
        case .source(let name):
            return nodes.filter { Self.source($0) == name }.sorted {
                ($0.date ?? .distantPast) > ($1.date ?? .distantPast)
            }
        case .neighbors:
            return nodes
        case .topics:
            guard !current.query.isEmpty else { return nodes }
            return nodes.filter { node in
                [node.label, node.category, node.kind, Self.source(node)].compactMap { $0 }
                    .contains { $0.localizedCaseInsensitiveContains(current.query) }
            }
        }
    }

    mutating func search(_ query: String) {
        trail.removeAll()
        current = Location(query: query)
    }

    mutating func visit(_ scope: Scope, selecting id: String) {
        if trail.count == 64 { trail.removeFirst() }
        trail.append(current)
        current = Location(scope: scope, selection: id)
    }

    mutating func showSource(_ name: String, for id: String, in nodes: [HermesJourneyNode]) {
        visit(.source(name), selecting: id)
        let index = matches(nodes).firstIndex { $0.id == id } ?? 0
        current.page = index / KnowledgeGraph.limit
    }

    mutating func back() {
        if let previous = trail.popLast() { current = previous }
    }
}

/// Category (or kind when uncategorized) attracts nodes, but only RPC edges create links.
struct KnowledgeGraph {
    static let limit = 32
    let nodes: [HermesJourneyNode]
    let links: [(Int, Int)]
    let points: [CGPoint]
    let groups: [String]
    let total: Int

    static func group(_ node: HermesJourneyNode) -> String {
        let category = node.category?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return category.isEmpty ? node.kind : category
    }

    /// One visible page per open graph. Selection and inspector changes do not alter its geometry.
    final class LayoutCache {
        fileprivate var latest: (centered: Bool, graph: KnowledgeGraph)?
    }

    init(_ source: [HermesJourneyNode], focus: String?, page: Int = 0, layout: LayoutCache? = nil) {
        let center = focus.flatMap { id in source.first { $0.id == id } }
        let candidates: [HermesJourneyNode]
        if let center {
            let related = source.filter { center.neighbors.contains($0.id) }
            total = related.count + 1
            candidates = [center] + related.dropFirst(page * (Self.limit - 1)).prefix(Self.limit - 1)
        } else {
            total = source.count
            candidates = Array(source.dropFirst(page * Self.limit).prefix(Self.limit))
        }
        let visible = candidates
        nodes = visible
        if let previous = layout?.latest, previous.centered == (center != nil), previous.graph.nodes == visible {
            links = previous.graph.links
            points = previous.graph.points
            groups = previous.graph.groups
            return
        }
        var edges: [(Int, Int)] = []
        for i in visible.indices {
            for j in visible.indices where j > i && visible[i].neighbors.contains(visible[j].id) {
                edges.append((i, j))
            }
        }
        links = edges
        let keys = visible.map(Self.group)
        let unique = Set(keys).sorted()
        groups = unique
        let anchors = keys.enumerated().map { index, key -> CGPoint in
            guard unique.count > 1, !(center != nil && index == 0) else { return CGPoint(x: 0.5, y: 0.5) }
            let angle = CGFloat(unique.firstIndex(of: key) ?? 0) * 2 * .pi / CGFloat(unique.count)
            return CGPoint(x: 0.5 - cos(angle) * 0.32, y: 0.5 - sin(angle) * 0.32)
        }
        points = Self.settle(anchors, edges, centered: center != nil)
        layout?.latest = (center != nil, self)
    }

    /// Fixed iteration budget; no timer, random seed, or simulation during pan/zoom.
    private static func settle(_ anchors: [CGPoint], _ links: [(Int, Int)], centered: Bool) -> [CGPoint] {
        guard anchors.count > 1 else { return anchors }
        var positions = anchors.enumerated().map { i, anchor in
            let angle = CGFloat(i) * 2.4
            return CGPoint(x: anchor.x + cos(angle) * 0.12, y: anchor.y + sin(angle) * 0.12)
        }
        var velocity = Array(repeating: CGPoint.zero, count: anchors.count)
        for _ in 0..<52 {
            func pair(_ i: Int, _ j: Int, spring: Bool) {
                let dx = positions[i].x - positions[j].x
                let dy = positions[i].y - positions[j].y
                let d = max(0.001, hypot(dx, dy))
                let force = spring ? (0.24 - d) * 0.035 : min(0.05, 0.00036 / (d * d)) + max(0, 0.17 - d) * 0.5
                let x = dx / d * force
                let y = dy / d * force
                velocity[i].x += x
                velocity[i].y += y
                velocity[j].x -= x
                velocity[j].y -= y
            }
            for i in positions.indices {
                for j in positions.indices where i < j { pair(i, j, spring: false) }
            }
            for (i, j) in links { pair(i, j, spring: true) }
            for i in positions.indices {
                if centered && i == 0 {
                    positions[i] = anchors[i]
                    continue
                }
                velocity[i].x = (velocity[i].x + (anchors[i].x - positions[i].x) * 0.09) * 0.61
                velocity[i].y = (velocity[i].y + (anchors[i].y - positions[i].y) * 0.09) * 0.61
                positions[i].x = min(1, max(0, positions[i].x + velocity[i].x))
                positions[i].y = min(1, max(0, positions[i].y + velocity[i].y))
            }
        }
        // Expand sparse arrangements without magnifying nearly flat axes or moving a focused hub.
        guard !centered else { return positions }
        let xs = positions.map(\.x)
        let ys = positions.map(\.y)
        let low = CGPoint(x: xs.min() ?? 0, y: ys.min() ?? 0)
        let high = CGPoint(x: xs.max() ?? 1, y: ys.max() ?? 1)
        func fit(_ value: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat {
            0.5 + (value - (a + b) / 2) * 0.92 / max(0.36, b - a)
        }
        return positions.map { CGPoint(x: fit($0.x, low.x, high.x), y: fit($0.y, low.y, high.y)) }
    }
}
