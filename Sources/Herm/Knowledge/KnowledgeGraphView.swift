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
    @Binding var route: KnowledgeRoute
    @State private var mapReset = 0
    @State private var graphLayout = KnowledgeGraph.LayoutCache()
    let reader: (HermesJourneyNode) -> (@MainActor () async throws -> String)?
    let correction: (HermesJourneyNode) -> (() -> Void)?

    private var focus: String? {
        if case .neighbors(let id) = route.current.scope { return id }
        return nil
    }

    var body: some View {
        let graph = KnowledgeGraph(route.matches(nodes), focus: focus, page: route.current.page, layout: graphLayout)
        let selected =
            graph.nodes.first { $0.id == route.current.selection }
            ?? graph.nodes.max { $0.neighbors.count < $1.neighbors.count }
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Knowledge graph").dockFont(.pageTitle)
                    Text(profile).lineLimit(1).foregroundStyle(Color.dockSecondaryText)
                }
                Spacer(minLength: 4)
                Button("History", action: history).buttonStyle(.dockSecondary)
                    .help("Browse learning history, flags and possible conflicts")
                Button("Done", action: close).buttonStyle(.dockSecondary)
            }.dockPadding(12)
            navigation(graph).dockPadding(.horizontal, 12).dockPadding(.bottom, 10)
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
                            }.id(mapReset)
                            legend(graph)
                        }
                        Divider()
                        inspector(selected, graph: graph)
                            .frame(width: narrow ? nil : min(310, proxy.size.width * 0.36), height: narrow ? 188 : nil)
                    }
                }
            } else {
                DockEmptyState(title: "No matches", detail: "Try another topic or source.") {
                    Button("Clear search") { route.search("") }.buttonStyle(.dockSecondary)
                }.dockPadding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .dockFont(.body).foregroundStyle(Color.dockPrimaryText).background(Color.dockCanvas)
    }

    private func navigation(_ graph: KnowledgeGraph) -> some View {
        let page = route.current.page
        let stride = KnowledgeGraph.limit - (focus == nil ? 0 : 1)
        let count = graph.total - (focus == nil ? 0 : 1)
        return HStack(spacing: 8) {
            if route.canGoBack {
                DockIconButton(icon: .caretLeft, label: "Back to previous view") { route.back() }
                if case .source(let name) = route.current.scope {
                    Text("Source: \(name)").lineLimit(1).help(name)
                } else if let center = graph.nodes.first {
                    Text("Focus: \(center.label)").lineLimit(1)
                }
                Spacer(minLength: 0)
            } else {
                DockSearchField(
                    placeholder: "Find knowledge",
                    text: Binding(get: { route.current.query }, set: { route.search($0) }))
            }
            if count > stride {
                DockIconButton(icon: .caretLeft, label: "Previous topics") { turn(page - 1) }.disabled(page == 0)
                let end = min(count, (page + 1) * stride)
                Text("\(page * stride + 1)–\(end) of \(count)").monospacedDigit().fixedSize()
                DockIconButton(icon: .caretRight, label: "Next topics") { turn(page + 1) }
                    .disabled((page + 1) * stride >= count)
            } else if graph.total > 0 {
                Text(graph.total == 1 ? "1 topic" : "\(graph.total) topics").monospacedDigit().fixedSize()
            }
            if route.canGoBack {
                Button("All topics") {
                    let id = route.current.selection
                    route.search("")
                    route.current.selection = id
                    route.current.page = (nodes.firstIndex { $0.id == id } ?? 0) / KnowledgeGraph.limit
                }.buttonStyle(.dockLink).fixedSize()
            }
        }
    }

    private func turn(_ page: Int) {
        route.current.page = page
        route.current.selection = focus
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
        route.current.selection = id
    }

    private func inspector(_ node: HermesJourneyNode, graph: KnowledgeGraph) -> some View {
        let related = nodes.filter { node.neighbors.contains($0.id) }
        let inSource = route.current.scope == .source(node.createdBy ?? "")
        let openSource: (String) -> Void = { route.showSource($0, for: node.id, in: nodes) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                KnowledgeProvenance(
                    node: node, candidates: KnowledgeReview(nodes).candidates(node),
                    showSource: inSource ? nil : openSource, visit: visit
                ).buttonStyle(.dockLink)
                if let uses = node.useCount { Text("Uses: \(uses)").foregroundStyle(Color.dockSecondaryText) }
                if let read = reader(node) { KnowledgeMemoryReader(read: read) }
                if let edit = correction(node) {
                    Button("Review correction…", action: edit).buttonStyle(.dockSecondary)
                }
                if case .source = route.current.scope {
                    Divider()
                    Text("Source history").dockFont(.body, weight: .semibold)
                    KnowledgeHistoryRows(graph: graph, selected: node.id) { id in
                        mapReset += 1
                        choose(id)
                    }
                }
                Divider()
                Text("Connections (\(related.count))").fontWeight(.semibold)
                if related.isEmpty {
                    Text("No links reported.").foregroundStyle(Color.dockSecondaryText)
                }
                if !related.isEmpty && focus != node.id {
                    Button("Focus on connections") { visit(node.id) }.buttonStyle(.dockSecondary)
                }
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(related) { neighbor in
                        Button {
                            visit(neighbor.id)
                        } label: {
                            Label(neighbor.label, systemImage: "arrow.turn.down.right").lineLimit(2)
                        }.buttonStyle(.dockLink).help(neighbor.label)
                    }
                }
            }.dockPadding(14).frame(maxWidth: .infinity, alignment: .leading)
        }.id(node.id).background(Color.dockSurface)
    }

    private func visit(_ id: String) {
        route.visit(.neighbors(id), selecting: id)
    }
}

private struct KnowledgeHistoryRows: View {
    let graph: KnowledgeGraph
    let selected: String
    let choose: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(graph.nodes) { item in
                let active = item.id == selected
                HStack(spacing: 8) {
                    Rectangle().fill(Color.dockBorder).frame(width: 1)
                        .overlay {
                            Circle().fill(graph.tint(KnowledgeGraph.group(item))).frame(width: 8, height: 8)
                            if active { Circle().stroke(Color.dockPrimaryText).frame(width: 14, height: 14) }
                        }.frame(width: 16).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.date?.formatted(date: .abbreviated, time: .shortened) ?? "No date")
                            .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                        if active {
                            Text(item.label).dockFont(.body, weight: .semibold).accessibilityAddTraits(.isSelected)
                        } else {
                            Button {
                                choose(item.id)
                            } label: {
                                Text(item.label).lineLimit(2)
                            }.buttonStyle(.dockLink)
                        }
                    }.dockPadding(.vertical, 6)
                }.fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
