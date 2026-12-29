import SwiftUI

struct RoadmapDraft {
    private(set) var links: [SpecMapEdge] = []
    var dates: [String: Date] = [:]

    func dependencies(in map: SpecMap) -> [SpecMapEdge] {
        map.edges.filter { $0.kind == .dependency } + links
    }

    func reversed(_ edge: SpecMapEdge) -> Bool {
        guard let start = dates[edge.source], let end = dates[edge.target] else { return false }
        return Calendar.current.compare(start, to: end, toGranularity: .day) == .orderedDescending
    }

    func issue(from source: String, to target: String, in map: SpecMap) -> String? {
        guard map.node(source) != nil, map.node(target) != nil else { return "Choose two existing tasks." }
        guard source != target else { return "A task cannot depend on itself." }
        guard !map.ordered.contains(where: { !$0.unresolved.isEmpty }) else {
            return "Resolve missing references in the document before proposing links."
        }
        let edges = dependencies(in: map)
        guard !edges.contains(where: { $0.source == source && $0.target == target }) else {
            return "This dependency already exists."
        }
        let outgoing = Dictionary(grouping: edges, by: \.source)
        var pending = [target]
        var seen = Set<String>()
        while let next = pending.popLast() {
            if next == source { return "This dependency would create a cycle." }
            guard seen.insert(next).inserted else { continue }
            pending += outgoing[next, default: []].map(\.target)
        }
        return nil
    }

    mutating func add(from source: String, to target: String, in map: SpecMap) -> Bool {
        guard issue(from: source, to: target, in: map) == nil else { return false }
        links.append(SpecMapEdge(source: source, target: target, kind: .dependency))
        return true
    }

    mutating func undoLink() { _ = links.popLast() }

    func scheduled(_ map: SpecMap) -> [SpecMapNode] {
        map.ordered.sorted { (dates[$0.id] ?? .distantFuture) < (dates[$1.id] ?? .distantFuture) }
    }

    func proposal(_ map: SpecMap) -> String {
        var lines = links.compactMap { edge -> String? in
            guard let from = map.node(edge.source), let to = map.node(edge.target) else { return nil }
            return "\(to.title) [\(to.id)] depends on \(from.title) [\(from.id)]"
        }
        for task in scheduled(map) {
            if let date = dates[task.id] {
                lines.append("\(task.title) [\(task.id)]: \(date.formatted(date: .abbreviated, time: .omitted))")
            }
        }
        return lines.joined(separator: "\n")
    }
}

struct ProjectRoadmap: View {
    enum Layout: String, CaseIterable {
        case graph = "Dependencies"
        case schedule = "Schedule"
        case board = "Board"
        case milestones = "Milestones"
    }

    let map: SpecMap
    @Binding var selected: String?
    @Binding var draft: RoadmapDraft
    @State var layout = Layout.graph
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                navigation.pickerStyle(.segmented).fixedSize(horizontal: true, vertical: false)
                navigation.pickerStyle(.menu)
            }
            if let node = selected.flatMap({ map.node($0) }) ?? map.ordered.first {
                if layout == .graph || layout == .schedule {
                    RoadmapTrace(map: map, draft: $draft, selected: node, timeline: layout == .schedule) {
                        selected = $0
                    }
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            RoadmapRows(map: map, draft: draft, layout: layout, selected: node.id) { selected = $0 }
                        }.onChange(of: layout, initial: true) { proxy.scrollTo(node.id) }
                    }
                    Divider()
                    Text(node.title).fontWeight(.semibold).textSelection(.enabled).lineLimit(2)
                }
            } else {
                VStack(spacing: 6) {
                    DockIcon(.treeStructure, size: 32, color: Color.dockSecondaryText)
                    Text("No tasks in this plan").fontWeight(.semibold)
                    Text("Return to the map and add a checklist to the source document.")
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .font(.system(size: 12)).foregroundStyle(Color.dockPrimaryText)
        .animation(DockMotion.animation(reduceMotion: reduceMotion), value: layout)
    }

    private var navigation: some View {
        Picker("Roadmap view", selection: $layout) {
            ForEach(Layout.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.labelsHidden()
    }
}

private struct RoadmapRows: View {
    let map: SpecMap
    let draft: RoadmapDraft
    let layout: ProjectRoadmap.Layout
    let selected: String
    let select: (String) -> Void

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            if layout == .board {
                let groups = Dictionary(grouping: map.ordered) { status($0.status) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 175), alignment: .topLeading)], alignment: .leading) {
                    ForEach(groups.keys.sorted(), id: \.self) { name in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(name).fontWeight(.semibold)
                            Divider()
                            ForEach(groups[name, default: []]) { task($0) }
                        }
                    }
                }
            } else {
                ForEach(map.lanes) { lane in
                    Text(lane.title).fontWeight(.semibold)
                    ForEach(lane.allNodes) { task($0) }
                    Divider()
                }
            }
        }
    }

    private func status(_ value: SpecMapStatus?) -> String {
        switch value {
        case .todo: "To do"
        case .inProgress: "In progress"
        case .blocked: "Blocked"
        case .done: "Done"
        case nil: "No stated status"
        }
    }

    private func task(_ node: SpecMapNode) -> some View {
        Button {
            select(node.id)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text((node.id == selected ? "✓ " : "") + node.title).multilineTextAlignment(.leading)
                if let date = draft.dates[node.id] {
                    Text(date, format: .dateTime.month().day().year()).foregroundStyle(Color.dockSecondaryText)
                }
            }.dockListRow(isHighlighted: node.id == selected)
        }
        .buttonStyle(.dockHover).id(node.id)
        .accessibilityAddTraits(node.id == selected ? .isSelected : [])
        .help("\(node.title) [\(node.id)]")
    }
}
