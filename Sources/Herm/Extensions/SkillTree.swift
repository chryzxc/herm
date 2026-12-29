import SwiftUI

struct SkillTree: View {
    @ObservedObject var model: WorkflowIntegrationModel
    let root: String
    @State private var path: [String] = []
    @State private var preview: String?
    @State private var inventory: [WorkflowToolset]?
    @State private var loading = false

    private var requirements: [SkillRequirement] {
        SkillRequirement.parse((path.isEmpty ? model.preview : preview) ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Prerequisites").dockFont(.body, weight: .semibold)
            if !path.isEmpty {
                Button("Back to \(path.dropLast().last ?? root)") { path.removeLast() }.buttonStyle(.dockLink)
                Text(([root] + path).joined(separator: " → "))
            }
            if loading || model.inspecting {
                DockLoadingIndicator("Inspecting requirements…")
            } else if requirements.isEmpty {
                Text("No structured requirements in the available preview. Other dependencies may apply.")
                    .foregroundStyle(Color.dockSecondaryText)
            } else {
                ForEach(requirements) { item in
                    SkillBranch(requirement: item, status: status(item), inspect: action(item)).buttonStyle(.dockLink)
                }
            }
            if let preview, !path.isEmpty {
                DisclosureGroup("Inspect instructions") { Text(preview).textSelection(.enabled) }
            }
        }
        .task(id: path) {
            preview = nil
            guard let id = path.last else {
                loading = false
                return
            }
            loading = true
            let result = try? await model.service.inspectSkill(id)
            guard !Task.isCancelled else { return }
            preview = result
            loading = false
        }
        .task(id: requirements) {
            guard inventory == nil, requirements.contains(where: { $0.kind == .tool || $0.kind == .toolset }) else {
                return
            }
            let result = try? await model.service.toolsets()
            if !Task.isCancelled { inventory = result }
        }
    }

    private func action(_ item: SkillRequirement) -> (() -> Void)? {
        guard item.kind == .skill, item.name != root, !path.contains(item.name) else { return nil }
        return { path.append(item.name) }
    }

    private func status(_ item: SkillRequirement) -> String {
        switch item.kind {
        case .skill:
            guard model.loadedSections.contains(.skills), !model.staleSections.contains(.skills) else {
                return "Inventory unavailable"
            }
            guard let skill = model.skills.first(where: { $0.id == item.name }) else { return "Not installed" }
            return skill.enabled ? "Installed" : "Installed, disabled"
        case .tool, .toolset:
            guard let inventory else { return "Inventory unavailable" }
            let matches = inventory.filter { item.kind == .tool ? $0.tools.contains(item.name) : $0.id == item.name }
            guard !matches.isEmpty else { return "Not listed" }
            if matches.contains(where: { $0.enabled && $0.configured }) { return "Enabled" }
            return matches.contains(where: \.enabled) ? "Needs setup" : "Disabled"
        case .binary: return "Installation unknown"
        }
    }
}
