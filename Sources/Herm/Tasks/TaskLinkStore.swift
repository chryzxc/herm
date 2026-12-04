import SwiftUI

/// Board-scoped inspection evidence for the mounted Tasks outline.
@MainActor
final class TaskLinkStore: ObservableObject {
    @Published var parentLinks: [KanbanTaskIdentity: [String]] = [:]
    @Published var failures: Set<KanbanTaskIdentity> = []
    @Published var parks: [KanbanTaskIdentity: String] = [:]
    var inFlight: Set<KanbanTaskIdentity> = []
    var mounted: [KanbanTaskIdentity: KanbanTaskSummary] = [:]
    var attempted: Set<KanbanTaskIdentity> = []
    var revision: UInt64 = 0

    func reset() {
        parentLinks = [:]
        failures = []
        parks = [:]
        inFlight = []
        mounted = [:]
        attempted = []
    }
}

/// Observes a `TaskLinkStore` for the subtree that renders it.
struct TaskLinksReader<Content: View>: View {
    @ObservedObject var store: TaskLinkStore
    @ViewBuilder let content: (TaskLinkStore) -> Content

    var body: some View { content(store) }
}
