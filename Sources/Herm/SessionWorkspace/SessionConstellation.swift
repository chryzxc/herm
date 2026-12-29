import SwiftUI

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
        case worker(String), call(String), unlinked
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
            let source: String? = switch key {
            case .worker(let id): names[id] ?? "Worker \(id)"
            case .call(let id): "Call \(id)"
            case .unlinked: nil
            }
            return Cluster(id: key, source: source, nodes: children)
        }
    }

    let nodes: [Node]
    let select: (String) -> Void
    @State private var folded = Set<Origin>()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Agent network").fontWeight(.semibold)
            ForEach(Self.groups(nodes)) { cluster in
                Divider()
                DisclosureGroup(isExpanded: Binding(
                    get: { !folded.contains(cluster.id) },
                    set: { if $0 { folded.remove(cluster.id) } else { folded.insert(cluster.id) } }
                )) {
                    ForEach(cluster.nodes) { node in
                        Button { select(node.id) } label: {
                            HStack(spacing: 8) {
                                if cluster.source != nil { SessionHandoffArrow() }
                                Text(node.title).lineLimit(2)
                                Spacer(minLength: 4)
                                Text(node.status).foregroundStyle(.secondary)
                            }
                            .frame(minHeight: 28).contentShape(Rectangle())
                        }
                        .help("Inspect \(node.title) (\(node.id))")
                        .accessibilityLabel("\(cluster.source.map { "From \($0) to " } ?? "")\(node.title), \(node.status)")
                    }
                } label: {
                    Text("\(cluster.source ?? "No reported parent") (\(cluster.nodes.count))")
                        .fontWeight(.medium).lineLimit(2).help(cluster.source ?? "No reported parent")
                }
            }
        }
        .transaction { if reduceMotion { $0.animation = nil } }
    }
}

private struct SessionHandoffArrow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived = false

    var body: some View {
        Text("↳").accessibilityHidden(true)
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
            if !metrics.isEmpty { Text(metrics).foregroundStyle(.secondary) }
        }
        .textSelection(.enabled)
    }
}
