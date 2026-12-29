import SwiftUI

struct ReviewFileActivity: View {
    let model: DockModel
    let root: String
    let path: String
    @State private var event: AgentActivity?

    var body: some View {
        let workers = model.sessionAgents + model.activeSubagents.filter { active in
            !model.sessionAgents.contains { $0.id == active.id }
        }
        let ids = ReportedFileActivity.contributors(to: path, root: root, reports: workers.map {
            ReportedFileActivity(worker: $0.id, paths: $0.filesWritten)
        })
        DisclosureGroup("Reported file activity · \(ids.count) workers") {
            VStack(alignment: .leading, spacing: 6) {
                Text("File reports only. Line authorship and manual edits are unknown.").dockFont(.metadata)
                ForEach(workers.filter { ids.contains($0.id) }) { worker in
                    Text(worker.name ?? worker.id).dockFont(.body, weight: .semibold)
                    let events = model.agentActivities.filter { activity in
                        activity.toolName != nil && (activity.agentID == worker.id ||
                            (worker.spawnCallID != nil && activity.traceCallID == worker.spawnCallID))
                    }
                    if events.isEmpty { Text("Tool events unavailable").dockFont(.metadata) }
                    ForEach(events) { activity in
                        Button("Inspect worker event · \(activity.toolName ?? activity.kind)") { event = activity }
                            .buttonStyle(.dockLink)
                    }
                }
                if let event {
                    Divider()
                    Text(event.toolName ?? event.kind).dockFont(.body, weight: .semibold)
                    Text(event.text).textSelection(.enabled)
                    if let diff = event.diffPreview { Text(diff).font(.body.monospaced()).textSelection(.enabled) }
                    Button("Close event") { self.event = nil }.buttonStyle(.dockSecondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.dockFont(.body)
    }
}
