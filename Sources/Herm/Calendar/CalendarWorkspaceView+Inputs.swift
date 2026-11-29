import Foundation

extension CalendarWorkspaceView {
    struct Inputs: Equatable {
        let jobs: [CronSummary]
        let tasks: [KanbanTaskSummary]
        let cronAvailable: Bool
        let kanbanCreateAvailable: Bool

        @MainActor init(control: ControlCenterModel) {
            jobs = control.cronJobs
            tasks = control.globalKanbanTasks
            cronAvailable = control.cronControlAvailable
            kanbanCreateAvailable = control.capabilityAvailable("kanban.create")
        }
    }
}
