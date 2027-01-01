import SwiftUI

struct StudioStep: Identifiable, Codable, Equatable {
    enum Kind: String, CaseIterable, Codable {
        case instruction = "Instruction"
        case condition = "Condition"
        case parallel = "Parallel work"
        case approval = "Approval"
    }

    private(set) var id = UUID()
    var assignee = ""
    var alternateAssignee = ""
    let kind: Kind
    var text = ""
    var alternate = ""

    var label: String {
        switch kind {
        case .instruction: "Next instruction"
        case .condition: "Continue only if"
        case .parallel: "First branch"
        case .approval: "Who must approve before continuing?"
        }
    }
}

struct StudioFlow: Codable, Equatable {
    var steps: [StudioStep] = []

    // Ports belong to their predecessor. The prompt owns the first port.
    mutating func insert(_ step: StudioStep, after anchor: UUID?) {
        guard !steps.contains(where: { $0.id == step.id }) else { return }
        guard let anchor else {
            steps.insert(step, at: 0)
            return
        }
        guard let index = steps.firstIndex(where: { $0.id == anchor }) else { return }
        steps.insert(step, at: index + 1)
    }

    mutating func move(_ id: UUID, after anchor: UUID?) {
        guard id != anchor, let index = steps.firstIndex(where: { $0.id == id }),
            anchor == nil || steps.contains(where: { $0.id == anchor })
        else { return }
        let step = steps.remove(at: index)
        insert(step, after: anchor)
    }

    // Cron accepts a single request. Never turn execution guarantees into prompt text.
    func request(_ prompt: String) -> String? {
        let parts = [prompt] + steps.map(\.text)
        guard steps.allSatisfy({ $0.kind == .instruction }),
            parts.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { return nil }
        return parts.joined(separator: "\n\n")
    }

    func outline(trigger: String, prompt: String, destination: String) -> String {
        var lines = ["Workflow draft — not scheduled", "Trigger: \(trigger)", "Request: \(prompt)"]
        for step in steps {
            lines.append("\(step.label): \(step.text)")
            if step.kind == .parallel { lines.append("In parallel: \(step.alternate)") }
            if step.kind == .condition {
                lines.append("Otherwise: " + (step.alternate.isEmpty ? "Stop" : step.alternate))
            }
        }
        lines.append("Deliver to: \(destination)")
        return lines.joined(separator: "\n")
    }
}

struct WorkflowStudio: View {
    @Binding var flow: StudioFlow
    let trigger: String
    let prompt: String
    let destination: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Workflow studio").fontWeight(.semibold).accessibilityAddTraits(.isHeader)
            if flow.steps.contains(where: { $0.kind != .instruction }) {
                Text("Draft only. Remove conditions, parallel work and approvals to schedule this prompt.")
                    .foregroundStyle(Color.dockWarning)
            }
            WorkflowNodes(flow: $flow, trigger: trigger, prompt: prompt, destination: destination)
            if !flow.steps.isEmpty {
                Text("Instructions run as one prompt. The draft is discarded on close.")
                    .foregroundStyle(Color.dockSecondaryText)
                DisclosureGroup("Draft to copy") {
                    Text(flow.outline(trigger: trigger, prompt: prompt, destination: destination))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }.font(.system(size: 12)).foregroundStyle(Color.dockPrimaryText)
    }
}
