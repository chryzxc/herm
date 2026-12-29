import SwiftUI

struct SkillTree: View {
    @ObservedObject var model: WorkflowIntegrationModel
    let root: String
    @State private var trace = SkillTrace()
    @State private var inspectedTools: [WorkflowToolset]?
    @State private var toolsFailed = false

    private var inventory: SkillInventory {
        let skillsCurrent = model.loadedSections.contains(.skills) && !model.staleSections.contains(.skills)
        let toolsLoaded = model.loadedSections.contains(.tools)
        let stale = model.staleSections.contains(.tools)
        return SkillInventory(
            skills: skillsCurrent ? model.skills : nil,
            toolsets: stale ? nil : (toolsLoaded ? model.toolsets : inspectedTools),
            checkingTools: !toolsLoaded && !stale && !toolsFailed)
    }

    var body: some View {
        let step = trace.steps.last
        let preview = step == nil ? model.preview : step?.preview
        let requirements = SkillRequirement.parse(preview ?? "")
        let needsTools = requirements.contains { $0.kind == .tool || $0.kind == .toolset }
        VStack(alignment: .leading, spacing: 8) {
            SkillBranches(root: root, requirements: requirements, inventory: inventory, trace: $trace)
            if let step, let preview {
                DisclosureGroup("Inspect \(step.item.name) instructions") { Text(preview).textSelection(.enabled) }
                    .id(step.item.name)
            }
        }
        .task(id: step?.item.name) {
            guard let step, step.preview == nil, !step.failed else { return }
            let scope = model.service
            let result = try? await scope.inspectSkill(step.item.name)
            guard !Task.isCancelled, scope === model.service, trace.steps.last?.item == step.item else { return }
            trace.steps[trace.steps.count - 1] = SkillTrace.Step(
                item: step.item, preview: result, failed: result == nil)
        }
        .task(id: needsTools) {
            guard needsTools, inventory.checkingTools, inspectedTools == nil else { return }
            let scope = model.service
            let result = try? await scope.toolsets()
            guard !Task.isCancelled, scope === model.service else { return }
            inspectedTools = result
            toolsFailed = result == nil
        }
    }
}
