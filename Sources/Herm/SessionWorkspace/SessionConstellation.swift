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

        var origin: Origin {
            if let parent, !parent.isEmpty, parent != id { return .worker(parent) }
            if let call, !call.isEmpty { return .call(call) }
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

    let nodes: [Node]
    let handoffs: [SessionHandoff]
    let select: (String) -> Void
    @State private var folded = Set<Origin>()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Agent network").fontWeight(.semibold)
            if !handoffs.isEmpty {
                Text("Recent handoffs").foregroundStyle(Color.dockSecondaryText)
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
            ForEach(Self.groups(nodes)) { cluster in
                Divider()
                DisclosureGroup(
                    isExpanded: Binding(
                        get: { !folded.contains(cluster.id) },
                        set: { if $0 { folded.remove(cluster.id) } else { folded.insert(cluster.id) } }
                    )
                ) {
                    ForEach(cluster.nodes) { node in
                        let prefix = cluster.source.map { "From \($0) to " } ?? ""
                        Button {
                            select(node.id)
                        } label: {
                            HStack(spacing: 8) {
                                if cluster.source != nil { Text("↳").accessibilityHidden(true) }
                                Text(node.title).lineLimit(2)
                                Spacer(minLength: 4)
                                Text(node.status).foregroundStyle(Color.dockSecondaryText)
                            }
                            .frame(minHeight: 28).contentShape(Rectangle())
                        }
                        .help("Inspect \(node.title) (\(node.id))")
                        .accessibilityLabel("\(prefix)\(node.title), \(node.status)")
                    }
                } label: {
                    Text("\(cluster.source ?? "No reported parent") (\(cluster.nodes.count))")
                        .fontWeight(.medium).lineLimit(2).help(cluster.source ?? "No reported parent")
                }
            }
        }
        .transaction { if reduceMotion { $0.animation = nil } }
    }

    @ViewBuilder private func endpoint(_ id: String) -> some View {
        if let node = nodes.first(where: { $0.id == id }) {
            Button {
                select(id)
            } label: {
                Text(node.title).underline().lineLimit(2)
            }
            .help("Inspect \(node.title) (\(id))")
        } else {
            Text(id).lineLimit(2)
        }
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
            LabeledContent(title, value: status).fontWeight(.semibold)
            if assignment != title, !assignment.isEmpty { Text(assignment).lineLimit(5) }
            if let detail, detail != assignment { Text(detail).lineLimit(6) }
            if !metrics.isEmpty { Text(metrics).foregroundStyle(Color.dockSecondaryText) }
        }
        .textSelection(.enabled)
    }
}
