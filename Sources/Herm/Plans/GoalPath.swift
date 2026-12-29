import SwiftUI

/// A document's stated hierarchy, not an inferred dependency or a saved goal.
struct GoalPathItem: Identifiable, Equatable {
    let id: String
    let title: String
    let parentID: String?
}

enum GoalPath {
    static func ancestors(of id: String, in nodes: [GoalPathItem]) -> [GoalPathItem] {
        let lookup = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard let start = lookup[id] else { return [] }
        var seen: Set<String> = [id]
        var result: [GoalPathItem] = []
        var parent = start.parentID
        while let next = parent {
            guard seen.insert(next).inserted, let node = lookup[next] else { return [] }
            result.append(node)
            parent = node.parentID
        }
        return result.reversed()
    }
}

/// The source document's parent chain; selecting a parent uses the map's own navigation.
struct GoalPathView: View {
    let goal: String
    let phase: String?
    let ancestors: [GoalPathItem]
    let select: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Purpose").font(.caption).foregroundStyle(Color.dockSecondaryText)
            Text(goal).font(.caption).foregroundStyle(Color.dockSecondaryText).textSelection(.enabled)
            if let phase, phase != goal {
                Text(phase).font(.caption).foregroundStyle(Color.dockSecondaryText).textSelection(.enabled)
            }
            ForEach(ancestors) { ancestor in
                Button(ancestor.title) { select(ancestor.id) }
                    .font(.caption)
                    .accessibilityHint("Select this parent in the plan")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
