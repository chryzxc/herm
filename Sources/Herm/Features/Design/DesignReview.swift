import Foundation

/// The most recent pair of observed agent revisions, scoped to this canvas.
struct DesignReview {
    struct Change: Identifiable {
        let node: DesignNode
        let detail: String
        let removed: Bool
        var id: String { node.id }
        var name: String { String((node.text ?? node.kind.title).prefix(38)) }
    }

    let from: Int
    let to: Int
    let changes: [Change]

    init(before: DesignScene, after: DesignScene) {
        from = before.revision
        to = after.revision
        let old = Dictionary(uniqueKeysWithValues: before.nodes.map { ($0.id, $0) })
        let current = Set(after.nodes.map(\.id))
        var result: [Change] = []
        for node in after.nodes {
            guard let previous = old[node.id] else {
                result.append(Change(node: node, detail: "Added", removed: false))
                continue
            }
            guard previous != node else { continue }
            var fields: [String] = []
            if previous.frame.origin != node.frame.origin || previous.board != node.board { fields.append("Moved") }
            if previous.frame.size != node.frame.size { fields.append("Resized") }
            if previous.text != node.text { fields.append("Text") }
            if previous.fill != node.fill { fields.append("Color") }
            if previous.font != node.font || previous.size != node.size || previous.bold != node.bold {
                fields.append("Typography")
            }
            if previous.radius != node.radius { fields.append("Corners") }
            result.append(
                Change(node: node, detail: fields.isEmpty ? "Edited" : fields.joined(separator: ", "), removed: false))
        }
        for node in before.nodes where !current.contains(node.id) {
            result.append(Change(node: node, detail: "Removed", removed: true))
        }
        changes = result
    }

    var summary: String {
        let rows = changes.prefix(40).map { "\($0.detail) [\($0.id)] on [\($0.node.board ?? $0.id)]" }
        let suffix = changes.count > rows.count ? "\nPlus \(changes.count - rows.count) more changes." : ""
        return "Canvas changes from revision \(from) to \(to)\n" + rows.joined(separator: "\n") + suffix
    }
}

struct DesignPin {
    let boardID: String
    let location: CGPoint
    let revision: Int

    init?(world: CGPoint, scene: DesignScene) {
        guard let board = scene.boards.last(where: { $0.frame.contains(world) }) else { return nil }
        boardID = board.id
        location = CGPoint(x: world.x - board.x, y: world.y - board.y)
        revision = scene.revision
    }
}
