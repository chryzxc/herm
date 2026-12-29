import SwiftUI

struct KnowledgeGraphEmpty: View {
    let failed: Bool
    let reload: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: failed ? "exclamationmark.icloud" : "point.3.connected.trianglepath.dotted")
                .font(.system(size: 42, weight: .light)).foregroundStyle(Color.dockSecondaryText)
                .accessibilityHidden(true)
            DockEmptyState(
                title: failed ? "Knowledge unavailable" : "No knowledge reported",
                detail: failed
                    ? "Check the profile connection and try again."
                    : "Refresh after this profile learns a memory or skill."
            ) {
                Button("Refresh", action: reload).buttonStyle(.dockSecondary)
            }.frame(maxWidth: 280)
        }
    }
}

struct KnowledgeGraphView: View {
    let nodes: [HermesJourneyNode]
    let profile: String
    let history: () -> Void
    let close: () -> Void
    let correction: (HermesJourneyNode) -> (() -> Void)?
    @State private var search = ""
    @State private var selection: String?
    @State private var focus: String?
    @State private var page = 0
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let matches =
            search.isEmpty
            ? nodes
            : nodes.filter { node in
                [node.label, node.category, node.kind, node.createdBy].compactMap { $0 }
                    .contains { $0.localizedCaseInsensitiveContains(search) }
            }
        let start = min(page * KnowledgeGraph.limit, max(0, matches.count - 1))
        let graph = KnowledgeGraph(
            focus == nil ? Array(matches.dropFirst(start).prefix(KnowledgeGraph.limit)) : nodes, focus: focus)
        let selected =
            graph.nodes.first { $0.id == selection } ?? graph.nodes.max { $0.neighbors.count < $1.neighbors.count }
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Knowledge graph").font(.system(size: 16, weight: .semibold))
                    Text(profile).lineLimit(1).foregroundStyle(Color.dockSecondaryText)
                }
                Spacer(minLength: 4)
                Button("History", action: history).buttonStyle(.dockSecondary)
                    .help("Browse learning history, flags and possible conflicts")
                Button("Done", action: close).buttonStyle(.dockSecondary)
            }.padding(12)
            HStack {
                DockSearchField(
                    placeholder: "Find knowledge",
                    text: Binding(
                        get: { search },
                        set: {
                            search = $0
                            focus = nil
                            page = 0
                            selection = nil
                        }))
                if focus != nil {
                    Button("All topics") {
                        focus = nil
                        page = (nodes.firstIndex { $0.id == selection } ?? 0) / KnowledgeGraph.limit
                    }.buttonStyle(.dockLink)
                    Text("\(graph.nodes.count)/\(graph.total)")
                } else if !matches.isEmpty {
                    Text("\(start + 1)–\(start + graph.nodes.count) of \(matches.count)").monospacedDigit()
                    if matches.count > KnowledgeGraph.limit {
                        DockIconButton(icon: .caretLeft, label: "Previous topics") { page -= 1 }.disabled(page == 0)
                        DockIconButton(icon: .caretRight, label: "Next topics") { page += 1 }
                            .disabled(start + graph.nodes.count >= matches.count)
                    }
                }
            }.padding(.horizontal, 12).padding(.bottom, 10)
            Divider()
            if let selected {
                GeometryReader { proxy in
                    let narrow = proxy.size.width < 650
                    let layout = narrow ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
                    layout {
                        VStack(spacing: 0) {
                            KnowledgeMapViewport(items: graph.nodes.map(\.id), selection: selected.id, select: choose) {
                                size in
                                KnowledgeNetwork(graph: graph, selected: selected, size: size, select: choose)
                            }
                            legend(graph)
                        }
                        Divider()
                        inspector(selected)
                            .frame(width: narrow ? nil : min(310, proxy.size.width * 0.32), height: narrow ? 158 : nil)
                    }
                }
            } else {
                DockEmptyState(title: "No matches", detail: "Try another topic or source.") {
                    Button("Clear search") { search = "" }.buttonStyle(.dockSecondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .font(.system(size: 12)).foregroundStyle(Color.dockPrimaryText).background(Color.dockCanvas)
    }

    private func legend(_ graph: KnowledgeGraph) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                ForEach(graph.groups.prefix(4), id: \.self) { group in
                    HStack(spacing: 4) {
                        Circle().fill(graph.tint(group)).frame(width: 8, height: 8)
                        Text(group)
                    }
                }
                if graph.groups.count > 4 { Text("+\(graph.groups.count - 4)") }
                Label("Reported link", systemImage: "line.diagonal")
            }.fixedSize()
            Text("Grouped by category or kind · Lines show reported links")
        }.font(.system(size: 11)).foregroundStyle(Color.dockSecondaryText).padding(.bottom, 8)
    }

    private func choose(_ id: String) {
        withAnimation(reduced ? nil : .dockEase(duration: 0.16)) { selection = id }
    }

    private func inspector(_ node: HermesJourneyNode) -> some View {
        let related = nodes.filter { node.neighbors.contains($0.id) }
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                KnowledgeProvenance(node: node, candidates: KnowledgeReview(nodes).candidates(node), visit: visit)
                    .buttonStyle(.dockLink)
                if let uses = node.useCount { Text("Used \(uses) times").foregroundStyle(Color.dockSecondaryText) }
                if let edit = correction(node) {
                    Button("Review correction…", action: edit).buttonStyle(.dockSecondary)
                }
                Divider()
                Text("Connections (\(related.count))").fontWeight(.semibold)
                if !related.isEmpty && focus != node.id {
                    Button("Focus on connections") { visit(node.id) }.buttonStyle(.dockSecondary)
                }
                ForEach(related) { neighbor in
                    Button {
                        visit(neighbor.id)
                    } label: {
                        Label(neighbor.label, systemImage: "arrow.turn.down.right").lineLimit(2)
                    }.buttonStyle(.dockLink).help(neighbor.label)
                }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }.id(node.id).background(Color.dockSurface)
    }

    private func visit(_ id: String) {
        search = ""
        selection = id
        focus = id
    }
}
