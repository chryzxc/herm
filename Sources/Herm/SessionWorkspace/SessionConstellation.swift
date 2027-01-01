import SwiftUI

struct SessionHandoff: Identifiable {
    let id: UUID
    let source: String
    let destination: String

    init?(id: UUID, source: String?, destination: String?, confirmed: Bool) {
        guard confirmed, let source, let destination, source != destination,
            !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !destination.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        self.id = id
        self.source = source
        self.destination = destination
    }
}

/// One hop at a time: cycles, missing parents and duplicate display names are harmless.
struct SessionConstellation: View {
    struct Node: Identifiable {
        let id: String
        let title: String
        let status: String
        let parent: String?
        let call: String?
        var live = false
        var detail: String?
        var tint = Color.dockSecondaryText

        var origin: Origin {
            if let parent, !parent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, parent != id {
                return .worker(parent)
            }
            if let call, !call.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .call(call) }
            return .unlinked
        }
    }

    enum Origin: Hashable {
        case worker(String)
        case call(String)
        case unlinked
    }

    struct Cluster: Identifiable {
        let id: Origin
        let source: String?
        let nodes: [Node]
    }

    static func groups(_ nodes: [Node]) -> [Cluster] {
        let names = Dictionary(nodes.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        let buckets = Dictionary(grouping: nodes, by: \.origin)
        var seen = Set<Origin>()
        return nodes.compactMap { node in
            let key = node.origin
            guard seen.insert(key).inserted, let children = buckets[key] else { return nil }
            let source: String? =
                switch key {
                case .worker(let id): names[id] ?? "Worker \(id)"
                case .call(let id): "Call \(id)"
                case .unlinked: nil
                }
            return Cluster(id: key, source: source, nodes: children)
        }
    }

    static func visibleIDs(_ groups: [Cluster], folded: Set<Origin>) -> [String] {
        groups.filter { !folded.contains($0.id) }.flatMap { $0.nodes.map(\.id) }
    }

    let nodes: [Node]
    let handoffs: [SessionHandoff]
    let selection: String
    let avatar: (String, CGFloat) -> AnyView
    let select: (String) -> Void
    @State private var folded = Set<Origin>()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let clusters = Self.groups(nodes)
        let order = Self.visibleIDs(clusters, folded: folded)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(clusters) { cluster in
                header(cluster)
                if !folded.contains(cluster.id) {
                    ForEach(cluster.nodes) { node in
                        branch(node, in: cluster).id(node.id)
                    }
                }
            }
            if !handoffs.isEmpty {
                Text("Recent handoffs").dockFont(.body, weight: .semibold).dockPadding(.vertical, 10)
                ForEach(handoffs) { handoff in
                    HStack(spacing: 8) {
                        endpoint(handoff.source)
                        SessionHandoffArrow()
                        endpoint(handoff.destination)
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("From \(handoff.source) to \(handoff.destination)")
                }
            }
        }
        .onChange(of: selection) { _, id in
            if let node = nodes.first(where: { $0.id == id }) { folded.remove(node.origin) }
        }
        .onMoveCommand { direction in
            guard direction == .up || direction == .down, !order.isEmpty else { return }
            let step = direction == .up ? -1 : 1
            let next = (order.firstIndex(of: selection) ?? (step > 0 ? -1 : order.count)) + step
            if order.indices.contains(next) { select(order[next]) }
        }
        .transaction { if reduceMotion { $0.animation = nil } }
    }

    private func header(_ cluster: Cluster) -> some View {
        let collapsed = folded.contains(cluster.id)
        let title = cluster.source ?? "No reported parent"
        let live = cluster.nodes.filter(\.live).count
        return Button {
            withAnimation(DockMotion.animation(reduceMotion: reduceMotion)) {
                if collapsed { folded.remove(cluster.id) } else { folded.insert(cluster.id) }
            }
        } label: {
            HStack(spacing: 6) {
                Group {
                    if case .worker(let id) = cluster.id, nodes.contains(where: { $0.id == id }) {
                        avatar(id, 24)
                    } else {
                        DockIcon(cluster.source == nil ? .usersThree : .gitBranch, size: 15, color: .dockSecondaryText)
                    }
                }.frame(width: 28)
                Text(verbatim: title).dockFont(.body, weight: .semibold).lineLimit(1).truncationMode(.middle)
                Text("\(cluster.nodes.count)").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                Spacer(minLength: 0)
                if collapsed {
                    HStack(spacing: -4) {
                        ForEach(cluster.nodes.prefix(3)) { node in avatar(node.id, 18) }
                    }
                    if live > 0 { Text("\(live) running").dockFont(.metadata).foregroundStyle(Color.dockInfo) }
                }
                DockIcon(collapsed ? .caretRight : .caretDown, size: 12, color: .dockSecondaryText)
            }
            .frame(minHeight: 38).contentShape(Rectangle())
        }
        .buttonStyle(.dockHover).help(title)
        .accessibilityLabel("\(title), \(cluster.nodes.count) workers, \(live) running")
        .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
    }

    private func branch(_ node: Node, in cluster: Cluster) -> some View {
        let selected = node.id == selection
        let prefix = cluster.source.map { "From \($0) to " } ?? ""
        return Button {
            select(node.id)
        } label: {
            HStack(spacing: 0) {
                if cluster.source != nil {
                    SessionBranchPath(last: node.id == cluster.nodes.last?.id, live: node.live, selected: selected)
                        .frame(width: 34)
                }
                HStack(spacing: 10) {
                    avatar(node.id, 32)
                        .overlay {
                            if selected { Circle().stroke(Color.dockAccent, lineWidth: 2).padding(-3) }
                        }
                    VStack(alignment: .leading, spacing: 3) {
                        ViewThatFits(in: .horizontal) {
                            HStack {
                                Text(verbatim: node.title).fontWeight(.semibold)
                                Spacer(minLength: 4)
                                Text(node.status).dockFont(.metadata).foregroundStyle(node.tint)
                            }.lineLimit(1)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: node.title).fontWeight(.semibold).lineLimit(1)
                                Text(node.status).dockFont(.metadata).foregroundStyle(node.tint)
                            }
                        }
                        if let detail = node.detail {
                            Text(verbatim: detail).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                                .lineLimit(selected ? 2 : 1).fixedSize(horizontal: false, vertical: true)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.dockListRow(isHighlighted: selected)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.dockHover).help("Inspect \(node.title) (\(node.id))")
        .accessibilityLabel("\(prefix)\(node.title), \(node.status)")
        .accessibilityValue(node.detail ?? "").accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private func endpoint(_ id: String) -> some View {
        if let node = nodes.first(where: { $0.id == id }) {
            Button {
                folded.remove(node.origin)
                select(id)
            } label: {
                HStack(spacing: 5) {
                    avatar(id, 20)
                    Text(node.title).lineLimit(2)
                    DockIcon(.caretRight, size: 10, color: .dockSecondaryText).accessibilityHidden(true)
                }
            }
            .buttonStyle(.dockHover)
            .help("Inspect \(node.title) (\(id))")
        } else {
            Text(id).lineLimit(2)
        }
    }
}

private struct SessionBranchPath: View {
    let last: Bool
    let live: Bool
    let selected: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let animate = live && DockMotion.isEnabled(reduceMotion: reduceMotion)
        GeometryReader { bounds in
            let mid = bounds.size.height / 2
            let path = Path { trace in
                trace.move(to: CGPoint(x: 14, y: 0))
                trace.addQuadCurve(to: CGPoint(x: 34, y: mid), control: CGPoint(x: 14, y: mid))
            }
            if !last {
                Color.dockBorder.frame(width: 1).offset(x: 14)
            }
            path.stroke(live ? Color.dockInfo : selected ? Color.dockAccent : Color.dockBorder, lineWidth: 1.5)
            if animate {
                DockMotionTimeline(rate: 15) { context in
                    let phase = (context.date.timeIntervalSinceReferenceDate / 1.6).truncatingRemainder(dividingBy: 1)
                    path.trim(from: phase * 0.82, to: phase * 0.82 + 0.18)
                        .stroke(Color.dockInfo, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                }
            }
        }.accessibilityHidden(true)
    }
}

private struct SessionHandoffArrow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived = false

    var body: some View {
        Text("→").accessibilityHidden(true)
            .offset(x: reduceMotion || arrived ? 0 : -6)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeOut(duration: 0.2)) { arrived = true }
            }
    }
}

struct SessionWorkerPeek: View {
    let title: String
    let status: String
    let assignment: String
    let detail: String?
    let metrics: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DockLabeledRow(title, value: status).fontWeight(.semibold)
            if assignment != title, !assignment.isEmpty { Text(assignment).lineLimit(5) }
            if let detail, detail != assignment { Text(detail).lineLimit(6) }
            if !metrics.isEmpty { Text(metrics).foregroundStyle(Color.dockSecondaryText) }
        }
        .textSelection(.enabled)
    }
}
