import SwiftUI

struct KnowledgeReview {
    private var groups: [String: [HermesJourneyNode]] = [:]
    private var keys: [String: String] = [:]

    init(_ nodes: [HermesJourneyNode]) {
        var values: [String: Set<String>] = [:]
        for node in nodes where ["memory", "fact", "decision"].contains(node.kind) {
            let pair = node.label.lowercased().split(maxSplits: 1, omittingEmptySubsequences: false) {
                $0 == ":" || $0 == "="
            }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard pair.count == 2, !pair[0].isEmpty, !pair[1].isEmpty, !pair[1].hasPrefix("//") else { continue }
            let key = (node.category ?? "") + "\n" + pair[0]
            groups[key, default: []].append(node)
            values[key, default: []].insert(pair[1])
            keys[node.id] = key
        }
        groups = groups.filter { (values[$0.key]?.count ?? 0) > 1 }
    }

    func candidates(_ node: HermesJourneyNode) -> [HermesJourneyNode] {
        guard let key = keys[node.id] else { return [] }
        return groups[key] ?? []
    }
}

struct KnowledgeProvenance: View {
    let node: HermesJourneyNode
    let candidates: [HermesJourneyNode]
    var showSource: ((String) -> Void)?
    let visit: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(node.label).dockFont(.body, weight: .semibold).textSelection(.enabled)
            Text(
                [node.kind, node.category, node.date?.formatted()]
                    .compactMap { $0 }.joined(separator: " · ")
            ).foregroundStyle(Color.dockSecondaryText)
            if let name = KnowledgeRoute.source(node) {
                if let showSource {
                    Button("Source: \(name)") { showSource(name) }
                        .buttonStyle(.dockLink).accessibilityHint("Show history from this source")
                } else {
                    Text("Source: \(name)").foregroundStyle(Color.dockSecondaryText)
                }
            } else {
                Text("Unknown source").foregroundStyle(Color.dockSecondaryText)
            }
            if !candidates.isEmpty {
                Label("Possible conflict · same key, different values", systemImage: "exclamationmark.triangle")
                ForEach(candidates.filter { $0.id != node.id }) { other in
                    Button {
                        visit(other.id)
                    } label: {
                        Label(other.label, systemImage: "arrow.up.left")
                    }
                }
            }
        }
    }
}
