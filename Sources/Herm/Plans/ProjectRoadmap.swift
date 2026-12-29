import SwiftUI

struct RoadmapDraft {
    private(set) var links: [SpecMapEdge] = []
    var dates: [String: Date] = [:]

    func issue(from source: String, to target: String, in map: SpecMap) -> String? {
        guard map.node(source) != nil, map.node(target) != nil else { return "Choose two existing tasks." }
        guard source != target else { return "A task cannot depend on itself." }
        guard !map.ordered.contains(where: { !$0.unresolved.isEmpty }) else {
            return "Resolve missing references in the document before proposing links."
        }
        let edges = map.edges.filter { $0.kind == .dependency } + links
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
    @State private var predecessor = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("View", selection: $layout) {
                ForEach(Layout.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            if let node = selected.flatMap({ map.node($0) }) ?? map.ordered.first {
                Text(node.title).fontWeight(.semibold).textSelection(.enabled)
                if layout == .graph { editor(node) }
                if layout == .schedule { dateEditor(node) }
                Divider()
                ScrollView {
                    RoadmapRows(map: map, draft: draft, layout: layout, selected: node.id) { selected = $0 }
                        .padding(4)
                }
            }
        }
    }

    private func editor(_ node: SpecMapNode) -> some View {
        let issue = draft.issue(from: predecessor, to: node.id, in: map)
        return VStack(alignment: .leading) {
            HStack {
                Picker("Depends on", selection: $predecessor) {
                    Text("Choose a task").tag("")
                    ForEach(map.ordered) { task in Text("\(task.title) [\(task.id)]").tag(task.id) }
                }
                Button("Propose link") {
                    if draft.add(from: predecessor, to: node.id, in: map) { predecessor = "" }
                }.disabled(issue != nil)
                Button("Undo link") { draft.undoLink() }.disabled(draft.links.isEmpty)
            }
            if let issue, !predecessor.isEmpty { Text(issue).foregroundStyle(Color.dockSecondaryText) }
        }
    }

    private func dateEditor(_ node: SpecMapNode) -> some View {
        HStack {
            if draft.dates[node.id] == nil {
                Button("Schedule for today") { draft.dates[node.id] = .now }
            } else {
                DatePicker(
                    "Proposed date",
                    selection: Binding(get: { draft.dates[node.id] ?? .now }, set: { draft.dates[node.id] = $0 }),
                    displayedComponents: .date)
                Button("Clear date") { draft.dates[node.id] = nil }
            }
        }
    }
}

struct RoadmapRows: View {
    let map: SpecMap
    let draft: RoadmapDraft
    let layout: ProjectRoadmap.Layout
    let selected: String
    let select: (String) -> Void

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            switch layout {
            case .graph:
                let links = Dictionary(grouping: draft.links, by: \.target)
                ForEach(map.ordered) { node in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading) {
                            let sources = map.sources(of: node.id)
                            let proposed = links[node.id, default: []].compactMap { map.node($0.source) }
                            if sources.isEmpty && proposed.isEmpty && node.unresolved.isEmpty {
                                Text("No prerequisite").foregroundStyle(Color.dockSecondaryText)
                            }
                            ForEach(sources) { task($0) }
                            ForEach(proposed) { item in
                                HStack {
                                    Text("Proposed")
                                    task(item)
                                }
                            }
                            if !node.unresolved.isEmpty { Text("Missing: " + node.unresolved.joined(separator: ", ")) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        Text("→").accessibilityLabel("required by")
                        task(node).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Divider()
                }
            case .schedule:
                ForEach(draft.scheduled(map)) { node in
                    HStack {
                        Text(draft.dates[node.id]?.formatted(date: .abbreviated, time: .omitted) ?? "Unscheduled")
                            .frame(width: 130, alignment: .leading)
                        task(node)
                    }
                }
            case .board:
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
            case .milestones:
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
            Text((node.id == selected ? "✓ " : "") + node.title).multilineTextAlignment(.leading)
        }
        .accessibilityAddTraits(node.id == selected ? .isSelected : [])
        .help("\(node.title) [\(node.id)]")
    }
}
