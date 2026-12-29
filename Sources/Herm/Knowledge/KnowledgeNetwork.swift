import SwiftUI

extension KnowledgeGraph {
    func tint(_ group: String) -> Color {
        let index = groups.firstIndex(of: group) ?? 0
        return [Color.dockReviewFill, Color.dockMergedFill, Color.dockInfoFill, Color.dockSecondaryText][min(index, 3)]
    }
}

struct KnowledgeNetwork: View {
    let graph: KnowledgeGraph
    let selected: HermesJourneyNode
    let size: CGSize
    let select: (String) -> Void
    @State private var hovered: String?

    var body: some View {
        let points = graph.points.map {
            CGPoint(x: 58 + $0.x * max(1, size.width - 116), y: 32 + $0.y * max(1, size.height - 72))
        }
        let captions = labels(points)
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                for (a, b) in graph.links {
                    let active = graph.nodes[a].id == selected.id || graph.nodes[b].id == selected.id
                    var line = Path()
                    line.move(to: points[a])
                    line.addLine(to: points[b])
                    context.stroke(
                        line, with: .color(active ? Color.dockAccent : Color.dockSecondaryText.opacity(0.32)),
                        lineWidth: active ? 1.8 : 0.8)
                }
            }.allowsHitTesting(false).accessibilityHidden(true)
            ForEach(graph.nodes.indices, id: \.self) { i in
                let node = graph.nodes[i]
                let active = node.id == selected.id
                let color = graph.tint(KnowledgeGraph.group(node))
                Button {
                    select(node.id)
                } label: {
                    ZStack {
                        Circle().fill(color.opacity(active ? 0.22 : 0.09)).frame(width: 44, height: 44)
                        Circle().fill(color).frame(width: active ? 18 : 12, height: active ? 18 : 12)
                        if active || hovered == node.id {
                            Circle().stroke(Color.dockPrimaryText, lineWidth: active ? 2 : 1).frame(
                                width: 26, height: 26)
                        }
                    }.frame(width: 28, height: 28).contentShape(Circle())
                }
                .buttonStyle(.dockHover).help(node.label)
                .onHover { inside in hovered = inside ? node.id : nil }
                .accessibilityLabel("\(node.label), \(KnowledgeGraph.group(node)), \(node.neighbors.count) connections")
                .accessibilityAddTraits(active ? .isSelected : [])
                .position(points[i])
                if let label = captions[i] {
                    Text(node.label).font(.system(size: 11, weight: active ? .semibold : .regular))
                        .lineLimit(1).frame(maxWidth: label.width).background(Color.dockCanvas.opacity(0.92))
                        .position(x: label.midX, y: label.midY).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
        }
    }

    /// Reserve the selection first. Dense clusters keep their hit targets even when a caption won't fit.
    private func labels(_ points: [CGPoint]) -> [Int: CGRect] {
        var occupied = points.map { CGRect(x: $0.x - 12, y: $0.y - 12, width: 24, height: 24) }
        var result: [Int: CGRect] = [:]
        let order = points.indices.sorted { priority($0) > priority($1) }
        for i in order {
            let point = points[i]
            let width: CGFloat = graph.nodes[i].id == selected.id ? 110 : 94
            for offset in [CGFloat(24), -24] {
                let rect = CGRect(x: point.x - width / 2, y: point.y + offset - 8, width: width, height: 16)
                guard !occupied.contains(where: { $0.intersects(rect) }) else { continue }
                result[i] = rect
                occupied.append(rect)
                break
            }
        }
        return result
    }

    private func priority(_ i: Int) -> Int {
        let id = graph.nodes[i].id
        if id == selected.id { return 3 }
        if id == hovered { return 2 }
        return selected.neighbors.contains(id) ? 1 : 0
    }
}
