import SwiftUI

struct PlanBranch: Identifiable {
    let id = UUID()
    var title = ""
    var assumption = ""
    var cost = ""
    var risk = ""
    var tasks = ""

    var steps: [String] {
        tasks.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

struct BranchPlan {
    var goal = ""
    var branches = [PlanBranch()]
    var decision = false
    var choice: UUID?
    var expanded: UUID?

    var markdown: String? {
        let names = branches.map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        guard !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            !names.contains(""), Set(names).count == branches.count
        else { return nil }
        var lines = ["# \(goal)"]
        var milestones = branches
        if decision {
            guard branches.count >= 2, let selected = branches.first(where: { $0.id == choice }) else { return nil }
            lines.append("Chosen: \(selected.title)")
            for branch in branches {
                lines.append("\n**\(branch.title)**")
                lines.append("Assumptions: \(branch.assumption)  \nCost: \(branch.cost)  \nRisks: \(branch.risk)")
            }
            milestones = [selected]
        }
        guard !milestones.isEmpty, milestones.allSatisfy({ !$0.steps.isEmpty }) else { return nil }
        for branch in milestones {
            lines.append("\n## \(branch.title)")
            lines += branch.steps.map { "- [ ] \($0)" }
        }
        return lines.joined(separator: "\n")
    }
}

struct BranchPlanEditor: View {
    @Binding var plan: BranchPlan

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField(plan.decision ? "Decision to make" : "Goal", text: $plan.goal)
            ForEach($plan.branches) { $branch in
                Divider()
                HStack {
                    TextField(plan.decision ? "Alternative" : "Milestone", text: $branch.title)
                    if plan.decision {
                        Button(plan.choice == branch.id ? "Chosen" : "Choose") { plan.choice = branch.id }
                            .disabled(plan.choice == branch.id)
                            .accessibilityLabel("Choose \(branch.title)")
                    }
                    if plan.branches.count > (plan.decision ? 2 : 1) {
                        Button("Remove") {
                            let id = branch.id
                            if plan.choice == id { plan.choice = nil }
                            if plan.expanded == id { plan.expanded = nil }
                            plan.branches.removeAll { $0.id == id }
                        }.accessibilityLabel("Remove \(branch.title)")
                    }
                }
                if plan.decision {
                    LabeledContent("Assumptions") { TextField("What must hold?", text: $branch.assumption) }
                    LabeledContent("Cost") { TextField("Time or budget", text: $branch.cost) }
                    LabeledContent("Risks") { TextField("What could go wrong?", text: $branch.risk) }
                    if plan.choice == branch.id { tasks($branch) }
                } else {
                    DisclosureGroup(
                        "Tasks (\(branch.steps.count))",
                        isExpanded: Binding(
                            get: { plan.expanded == branch.id },
                            set: { plan.expanded = $0 ? branch.id : nil })
                    ) { tasks($branch) }
                }
            }
            Button(plan.decision ? "Add alternative" : "Add milestone") {
                let branch = PlanBranch()
                plan.branches.append(branch)
                plan.expanded = branch.id
            }
            if let text = plan.markdown {
                Divider()
                Text("Draft plan").fontWeight(.semibold)
                Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(
                    plan.decision
                        ? "Name the decision and distinct alternatives. Choose one and add its tasks."
                        : "Name the goal and each distinct milestone. Add a task to each milestone."
                )
                .foregroundStyle(Color.dockSecondaryText)
            }
        }
    }

    private func tasks(_ branch: Binding<PlanBranch>) -> some View {
        VStack(alignment: .leading) {
            Text("\(plan.goal) › \(branch.wrappedValue.title)").foregroundStyle(Color.dockSecondaryText)
            TextField("Tasks, one per line", text: branch.tasks, axis: .vertical).lineLimit(2...8)
        }
    }
}
