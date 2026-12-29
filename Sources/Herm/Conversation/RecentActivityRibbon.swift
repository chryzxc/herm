import SwiftUI

struct RecentActivityRibbon: View {
    struct Step: Equatable {
        let name: String
        let failed: Bool
        let running: Bool
    }

    let steps: [Step]

    static func labels(_ steps: [Step]) -> [String] {
        var groups: [(step: Step, count: Int)] = []
        for step in steps {
            if !step.failed, !step.running, groups.last?.step == step {
                groups[groups.count - 1].count += 1
            } else {
                groups.append((step, 1))
            }
        }
        return groups.enumerated().compactMap { index, group in
            let step = group.step
            guard step.failed || step.running || index >= groups.count - 3 || group.count > 1 else { return nil }
            if step.failed { return "\(step.name) failed" }
            if step.running { return "\(step.name) running" }
            return group.count == 1 ? step.name : "\(step.name) ×\(group.count) completed"
        }
    }

    var body: some View {
        Text(verbatim: Self.labels(steps).joined(separator: "  →  "))
            .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
    }
}
