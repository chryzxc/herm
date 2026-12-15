import Foundation

/// A presentation timeline only. Editing, export and agent reads use the committed scene.
struct DesignReveal {
    struct Step {
        let start: TimeInterval
        let previous: DesignNode?
        func progress(at time: TimeInterval) -> CGFloat {
            let t = min(1, max(0, (time - start) / 0.38))
            return t * t * (3 - 2 * t)
        }
    }

    let revision: Int
    let steps: [String: Step]
    let end: TimeInterval

    init(from old: DesignScene?, to scene: DesignScene, continuing: DesignReveal?, now: TimeInterval) {
        revision = scene.revision
        let previous = Dictionary(uniqueKeysWithValues: (old?.nodes ?? []).map { ($0.id, $0) })
        let groups = Dictionary(grouping: scene.nodes, by: \.board)
        let changes = scene.boards.flatMap { [$0] + (groups[$0.id] ?? []) }.filter { previous[$0.id] != $0 }
        // Keep unfinished layers moving through closely spaced command writes.
        var active: [String: Step] = [:]
        for node in scene.nodes where previous[node.id] == node {
            if let step = continuing?.steps[node.id], step.progress(at: now) < 1 { active[node.id] = step }
        }
        let interval = min(0.16, 1.6 / Double(max(1, changes.count - 1)))
        let first = max(now, (active.values.map(\.start).max() ?? (now - interval)) + interval)
        for (index, node) in changes.enumerated() {
            let start = min(now + 1.8, first + interval * Double(index))
            active[node.id] = Step(start: start, previous: previous[node.id])
        }
        steps = active
        end = (active.values.map(\.start).max() ?? now) + 0.38
    }
}
