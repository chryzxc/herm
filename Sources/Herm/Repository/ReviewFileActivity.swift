import SwiftUI

struct ReviewFileActivity: View {
    let model: DockModel
    let root: String
    let path: String
    @State private var event: AgentActivity?
    @State private var expanded = false
    @State private var edits: [ActiveToolCall] = []

    var body: some View {
        let all = model.sessionAgents + model.activeSubagents
        let workers = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ids = ReportedFileActivity.contributors(
            to: path, root: root,
            reports: all.map {
                ReportedFileActivity(worker: $0.id, paths: $0.filesWritten)
            }
        ).union(edits.compactMap(\.agentID))
        DisclosureGroup("Reported file activity · \(ids.count) workers", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 6) {
                Text("File reports only. Line authorship and manual edits are unknown.").dockFont(.metadata)
                ForEach(edits) { call in
                    DisclosureGroup(
                        "\(call.name) · \(call.agentID.flatMap { workers[$0]?.name } ?? call.agentID ?? "Unknown worker")"
                    ) {
                        Text("Tool event: " + call.id).textSelection(.enabled)
                        if let preview = call.diffPreview {
                            Text(preview).font(.body.monospaced()).textSelection(.enabled)
                        }
                    }
                }
                ForEach(ids.sorted(), id: \.self) { id in
                    let worker = workers[id]
                    Text(worker?.name ?? id).dockFont(.body, weight: .semibold)
                    let events = model.agentActivities.filter { activity in
                        activity.toolName != nil
                            && (activity.agentID == id
                                || (worker?.spawnCallID != nil && activity.traceCallID == worker?.spawnCallID))
                    }
                    if events.isEmpty && !edits.contains(where: { $0.agentID == id }) {
                        Text("Tool events unavailable").dockFont(.metadata)
                    }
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
            .task(id: expanded) {
                guard expanded else { return }
                let calls = Array((model.messages.suffix(80).flatMap(\.activity) + model.activeToolCalls).suffix(200))
                let matches = await Task.detached(priority: .utility) { [root, path] in
                    var seen = Set<String>()
                    return calls.filter { call in
                        guard call.isComplete, !call.didFail, call.diffPreview != nil, seen.insert(call.id).inserted
                        else { return false }
                        return ConversationChangeSummary.files(in: [call]).contains {
                            $0.path == path || $0.path == root + "/" + path
                        }
                    }
                }.value
                if !Task.isCancelled { edits = matches }
            }
    }
}
