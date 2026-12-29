import SwiftUI

struct KnowledgeExplorer: View {
    let service: HermesWorkflowRPC
    @Binding var presented: Bool
    @State private var nodes: [HermesJourneyNode]?
    @State private var failed = false
    @State private var revision = 0
    @State private var target: WorkflowMemoryEntry?
    @State private var history = false
    @State private var route = KnowledgeRoute()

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
                KnowledgeGraphView(
                    nodes: nodes, profile: service.profileID ?? "Launch profile", history: { history = true },
                    close: { presented = false }, route: $route,
                    reader: { node in
                        guard let entry = service.editableMemory(node) else { return nil }
                        return { try await service.memoryDetail(entry.id) }
                    },
                    correction: { node in
                        guard let entry = service.editableMemory(node) else { return nil }
                        return { target = entry }
                    }
                )
                .dockSheet(isPresented: $history) {
                    JourneyTimeline(nodes: nodes, presented: $history, service: service) { entry in
                        history = false
                        target = entry
                    }
                }
            } else {
                VStack {
                    if nodes == nil && !failed {
                        DockLoadingIndicator("Loading knowledge…")
                    } else {
                        KnowledgeGraphEmpty(failed: failed, reload: reload)
                    }
                    Button("Done") { presented = false }.buttonStyle(.dockSecondary)
                }
            }
        }
        .frame(minWidth: 360, idealWidth: 920, minHeight: 520, idealHeight: 610)
        .background(Color.dockCanvas).foregroundStyle(Color.dockPrimaryText).dockFont(.body)
        .task(id: revision) {
            do {
                let result = try await service.learningGraph()
                if !Task.isCancelled {
                    nodes = result.map { node in
                        var safe = node
                        if let name = KnowledgeRoute.source(node), HermesDiagnosticsService.safeSummary(name) == name {
                            safe.createdBy = name
                        } else {
                            safe.createdBy = nil
                        }
                        return safe
                    }
                }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    private func reload() {
        route = KnowledgeRoute()
        failed = false
        nodes = nil
        revision += 1
    }
}
