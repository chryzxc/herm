import SwiftUI

enum AtlasPage: String, CaseIterable {
    case map = "Map"
    case shelf = "Shelf"
    case research = "Sources"
    case compare = "Compare"
}

struct AtlasHeader: View {
    @Binding var page: AtlasPage
    @Binding var project: String
    let projects: [String]
    let count: Int
    let clear: () -> Void
    let draft: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                DockTabBar(options: AtlasPage.allCases, selection: $page, title: { $0.rawValue })
                library.frame(width: 190)
                Spacer(minLength: 4)
                actions
            }
            HStack {
                Picker("Page", selection: $page) {
                    ForEach(AtlasPage.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().frame(width: 98)
                Spacer(minLength: 4)
                Menu("Board") {
                    library
                    actions
                }.fixedSize()
            }
        }.padding(.horizontal, 12).padding(.bottom, 8)
    }

    private var library: some View {
        Picker("Library", selection: $project) {
            Text("All projects").tag("")
            ForEach(projects, id: \.self) { Text($0).tag($0) }
        }
    }

    @ViewBuilder private var actions: some View {
        Button("Clear selection (\(count))", action: clear).buttonStyle(.dockSecondary).disabled(count == 0)
        Button("New draft", action: draft).buttonStyle(.dockPrimary).disabled(count == 0)
    }
}

struct AtlasSelection: View {
    @Binding var board: ArtifactAtlas
    let card: ArtifactAtlas.Card
    let preview: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(card.kind.rawValue).foregroundStyle(Color.dockSecondaryText)
                Spacer()
                Button("Preview", action: preview).buttonStyle(.dockSecondary)
            }
            Text(card.title).font(.system(size: 13, weight: .semibold)).lineLimit(3)
            if !card.excerpt.isEmpty {
                Text(String(card.excerpt.prefix(500))).lineLimit(5).textSelection(.enabled)
                    .foregroundStyle(Color.dockSecondaryText)
            }
            ForEach(board.edges.filter { $0.to == card.id && $0.relation.recorded }) { edge in
                if let parent = board.card(edge.from) {
                    Label("\(edge.relation.rawValue) · \(parent.title)", systemImage: "arrow.turn.down.right")
                        .lineLimit(2)
                    if !edge.detail.isEmpty { Text(edge.detail).foregroundStyle(Color.dockSecondaryText) }
                }
            }
            AtlasAnnotation(board: $board, card: card)
        }.font(.system(size: 12)).foregroundStyle(Color.dockPrimaryText)
    }
}
