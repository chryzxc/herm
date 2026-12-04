import SwiftUI

struct TaskReviewEntry: View {
    let identity: KanbanTaskIdentity
    let runID: Int64
    let range: TaskReviewRange
    let control: ControlCenterModel
    let scope: TaskReviewReadScope
    let open: (TaskReviewRoute) -> Void
    @State private var request: ReadKey?
    @State private var failedRead: ReadKey?

    private struct ReadKey: Equatable {
        let identity: KanbanTaskIdentity
        let runID: Int64
        let range: TaskReviewRange
        let scope: TaskReviewReadScope
    }

    var body: some View {
        let key = ReadKey(identity: identity, runID: runID, range: range, scope: scope)
        let pending = request == key
        VStack(alignment: .leading, spacing: 4) {
            Button(pending ? "Checking revision…" : "Open Review") {
                failedRead = nil
                request = key
            }
            .buttonStyle(.dockPrimary)
            .disabled(pending)
            if failedRead == key {
                Text("This submission couldn't be confirmed. Check task details and try again.")
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText)
            }
        }
        .onChange(of: key) { _, _ in request = nil }
        .task(id: pending ? key : nil) {
            guard pending else { return }
            let route = await control.taskReviewRoute(key.identity)
            guard !Task.isCancelled, request == key else { return }
            request = nil
            guard let route, route.evidence.runID == key.runID, route.evidence.range == key.range,
                control.isTaskReviewScopeCurrent(route)
            else {
                failedRead = key
                return
            }
            open(route)
        }
    }
}
