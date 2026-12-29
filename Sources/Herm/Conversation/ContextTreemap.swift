import SwiftUI

struct ContextContribution: Identifiable, Equatable {
    let id: String
    let label: String
    let tokens: Int
    let source: String

    static func tiles(_ values: [Self], in bounds: CGRect) -> [CGRect] {
        var remainder = bounds
        var total = values.reduce(0.0) { $0 + Double(max(0, $1.tokens)) }
        return values.map { item in
            let weight = Double(max(0, item.tokens))
            guard total > 0 else { return .zero }
            let horizontal = remainder.width >= remainder.height
            let length = horizontal ? remainder.width : remainder.height
            let split = remainder.divided(
                atDistance: length * weight / total, from: horizontal ? .minXEdge : .minYEdge)
            remainder = split.remainder
            total -= weight
            return split.slice
        }
    }
}

struct ContextTreemap: View {
    let contributions: [ContextContribution]
    let tint: (Int) -> Color
    @State private var selection: String?

    var body: some View {
        let items = contributions.filter { $0.tokens > 0 }.sorted { $0.tokens > $1.tokens }
        if let selected = items.first(where: { $0.id == selection }) ?? items.first {
            VStack(alignment: .leading, spacing: 6) {
                Text("Estimated contributors").fontWeight(.semibold)
                GeometryReader { proxy in
                    let tiles = ContextContribution.tiles(items, in: CGRect(origin: .zero, size: proxy.size))
                    ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                        let rect = tiles[index].insetBy(dx: 1, dy: 1)
                        if rect.width > 2, rect.height > 2, !rect.isNull {
                            Button {
                                selection = item.id
                            } label: {
                                Rectangle().fill(tint(index).opacity(item.id == selected.id ? 0.4 : 0.16))
                                    .overlay {
                                        if rect.width > 46, rect.height > 24 {
                                            Text(item.label).lineLimit(1).padding(.horizontal, 4)
                                        }
                                    }
                                    .frame(width: rect.width, height: rect.height)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("\(item.label), estimated \(item.tokens) tokens")
                            .position(x: rect.midX, y: rect.midY)
                        }
                    }
                }.frame(height: 116)
                Picker("Source", selection: Binding(get: { selected.id }, set: { selection = $0 })) {
                    ForEach(items) { Text("\($0.label) · \($0.tokens) tokens").tag($0.id) }
                }
                Text(selected.source).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
