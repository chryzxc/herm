import SwiftUI

enum SessionOverviewSection: String, CaseIterable {
    case attention, tasks, plans, processes, subagents, checkpoints, outputs, context, pins, workspace, changes,
        pullRequests

    var title: String {
        switch self {
        case .attention: "Needs attention"
        case .tasks: "Tasks"
        case .plans: "Plans"
        case .processes: "Background processes"
        case .subagents: "Subagents"
        case .checkpoints: "Checkpoints"
        case .outputs: "Outputs"
        case .context: "Context files"
        case .pins: "Pinned items"
        case .workspace: "Workspace"
        case .changes: "Changes"
        case .pullRequests: "Pull requests"
        }
    }

    static func move(_ section: Self, by offset: Int, in order: inout [Self]) {
        guard section != .attention, let index = order.firstIndex(of: section),
            order.dropFirst().indices.contains(index + offset)
        else { return }
        order.swapAt(index, index + offset)
    }

    static func order(saved: String, summary: SessionRailSummary) -> [Self] {
        var preferred = saved.split(separator: ",").compactMap { Self(rawValue: String($0)) }
        if preferred.isEmpty {
            if summary.plan?.inProgress != nil { preferred.append(.tasks) }
            if summary.runningSubagentCount > 0 { preferred.append(.subagents) }
        }
        var seen = Set<Self>()
        return ([.attention] + preferred + allCases).filter { seen.insert($0).inserted }
    }
}

struct SessionRailOrderEditor: View {
    @Binding var order: [SessionOverviewSection]
    let reset: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Applies to all chats on this Mac. Needs attention always stays first.")
                .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
            ForEach(order.dropFirst(), id: \.self) { section in
                HStack(spacing: 6) {
                    Text(section.title).dockFont(.body)
                    Spacer(minLength: 0)
                    DockToolGroup {
                        DockIconButton(icon: .arrowUp, label: "Move \(section.title) up") {
                            SessionOverviewSection.move(section, by: -1, in: &order)
                        }
                        .disabled(section == order.dropFirst().first)
                        DockIconButton(icon: .arrowDown, label: "Move \(section.title) down") {
                            SessionOverviewSection.move(section, by: 1, in: &order)
                        }
                        .disabled(section == order.last)
                    }
                }
            }
            Button("Restore automatic order", action: reset).buttonStyle(.dockLink)
        }
    }
}
