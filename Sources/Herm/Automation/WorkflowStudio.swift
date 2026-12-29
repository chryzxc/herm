import SwiftUI

struct StudioStep: Identifiable {
    enum Kind: String, CaseIterable {
        case instruction = "Instruction"
        case condition = "Condition"
        case parallel = "Parallel work"
        case approval = "Approval"
    }

    let id = UUID()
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

struct StudioFlow {
    var steps: [StudioStep] = []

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
            Text("Trigger: \(trigger) → Prompt").foregroundStyle(Color.dockSecondaryText)
            ForEach($flow.steps) { $step in
                Divider()
                HStack {
                    Text(step.kind.rawValue).fontWeight(.medium)
                    Spacer()
                    Button("Remove") {
                        let id = step.id
                        flow.steps.removeAll { $0.id == id }
                    }.accessibilityLabel("Remove \(step.kind.rawValue)")
                }
                TextField(step.label, text: $step.text, axis: .vertical).lineLimit(1...4)
                if step.kind == .parallel {
                    TextField("Second branch", text: $step.alternate, axis: .vertical).lineLimit(1...4)
                }
                if step.kind != .instruction {
                    Text("Draft only. The scheduler cannot enforce this step. Remove it to schedule.")
                        .foregroundStyle(Color.dockSecondaryText)
                }
            }
            HStack {
                Menu("Add step") {
                    ForEach(StudioStep.Kind.allCases, id: \.self) { kind in
                        Button(kind.rawValue) { flow.steps.append(StudioStep(kind: kind)) }
                    }
                }.fixedSize()
                Text("→ \(destination)").foregroundStyle(Color.dockSecondaryText)
            }
            if !flow.steps.isEmpty {
                Text("Instructions run as one prompt. The draft is discarded on close.")
                    .foregroundStyle(Color.dockSecondaryText)
                DisclosureGroup("Draft to copy") {
                    Text(flow.outline(trigger: trigger, prompt: prompt, destination: destination))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}
