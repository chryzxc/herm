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
                library
                Spacer(minLength: 4)
                actions
            }
            HStack {
                DockOptionPicker(
                    selection: $page, options: AtlasPage.allCases.map { (value: $0, title: $0.rawValue) }
                ).accessibilityLabel("Page")
                Spacer(minLength: 4)
                DockMenu(outlined: true) {
                    DockMenuSection("Library") {
                        DockMenuChoices(selection: $project) {
                            ForEach(libraries, id: \.value) { DockMenuOption($0.title, value: $0.value) }
                        }
                    }
                    Divider()
                    Button("Clear selection (\(count))", action: clear).disabled(count == 0)
                    Button("New draft", action: draft).disabled(count == 0)
                } label: {
                    DockMenuLabel("Board")
                }.fixedSize()
            }
        }.padding(.horizontal, 12).padding(.bottom, 8)
    }

    private var libraries: [(value: String, title: String)] {
        [(value: "", title: "All projects")] + projects.map { (value: $0, title: $0) }
    }

    private var library: some View {
        DockOptionPicker(selection: $project, options: libraries, maxTitleWidth: 150).accessibilityLabel("Library")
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
