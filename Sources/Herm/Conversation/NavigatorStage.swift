import SwiftUI

/// Keep the mounted columns in physical order. Other chats stay in recency order within each host.
struct NavigatorStage<Row: Identifiable, Tile: View>: View {
    let rows: [Row]
    let column: (Row) -> Int?
    let hostID: (Row) -> String
    let host: (Row) -> String
    var shares: [CGFloat] = []
    var cursor: Row.ID?
    @ViewBuilder let tile: (Row) -> Tile

    var body: some View {
        let stage = rows.filter { column($0) != nil }
        let history = Dictionary(grouping: rows.filter { column($0) == nil }, by: hostID)
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                contents(stage, history: history, width: geometry.size.width)
                    .onChange(of: cursor) { if let cursor { proxy.scrollTo(cursor) } }
            }
        }
    }

    private func contents(_ stage: [Row], history: [String: [Row]], width: CGFloat) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !stage.isEmpty {
                    Text("Open now").dockFont(.body, weight: .semibold)
                        .dockPadding(8).accessibilityAddTraits(.isHeader)
                    let weights = stage.map { row -> CGFloat in
                        let index = (column(row) ?? 0) - 1
                        return shares.indices.contains(index) ? shares[index] : 1
                    }
                    let widths = NavigatorLayout.thumbnailWidths(weights, width: width)
                    let columns = widths.dropLast().map { GridItem(.fixed($0), spacing: 8) } + [GridItem(.flexible())]
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(stage) { row in tile(row).id(row.id) }
                    }
                }
                ForEach(history.keys.sorted(), id: \.self) { id in
                    let group = history[id] ?? []
                    HStack {
                        Text(group.first.map(host) ?? id).dockFont(.body, weight: .semibold)
                        Text("\(group.count)").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                        Color.dockBorderLight.frame(height: 1)
                    }.dockPadding(8).accessibilityAddTraits(.isHeader)
                    ForEach(group) { row in tile(row).id(row.id) }
                }
            }
        }
    }
}
