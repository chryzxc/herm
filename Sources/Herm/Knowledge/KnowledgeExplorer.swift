import SwiftUI

struct KnowledgeExplorer: View {
    let service: HermesWorkflowRPC
    @Binding var presented: Bool
    @State private var nodes: [HermesJourneyNode]?
    @State private var failed = false
    @State private var revision = 0
    @State private var target: WorkflowMemoryEntry?

    var body: some View {
        Group {
            if let target {
                VStack(alignment: .leading) {
                    Button("Back to knowledge") { self.target = nil }.buttonStyle(.dockLink)
                    MemoryCorrectionView(service: service, target: target) {
                        self.target = nil
                        reload()
                    }
                }.dockPadding(20)
            } else if let nodes, !nodes.isEmpty {
                JourneyTimeline(nodes: nodes, presented: $presented, service: service, edit: { target = $0 })
            } else {
                VStack {
                    if nodes == nil && !failed {
                        DockLoadingIndicator("Loading knowledge…")
                    } else {
                        Text(
                            failed
                                ? "Knowledge unavailable for this profile." : "No knowledge reported for this profile.")
                        Button("Refresh") { reload() }.buttonStyle(.dockSecondary)
                    }
                    Button("Done") { presented = false }.buttonStyle(.dockSecondary)
                }
            }
        }
        .frame(width: 760, height: 520)
        .task(id: revision) {
            do {
                let result = try await service.learningGraph()
                if !Task.isCancelled { nodes = result }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private func reload() {
        failed = false
        nodes = nil
        revision += 1
    }
}
