import Foundation

struct TaskReviewRoute: Equatable {
    let evidence: TaskReviewEvidence
    let binding: UInt64
    let profileGeneration: UUID
    let profileID: String
    let projectPath: String
}

struct TaskReviewReadScope: Equatable {
    let binding: UInt64
    let profileGeneration: UUID
    let profileID: String?
    let projectPathsByID: [String: String]
}

extension ControlCenterModel {
    var taskReviewReadScope: TaskReviewReadScope {
        TaskReviewReadScope(
            binding: clientBindingGeneration, profileGeneration: taskReviewProfileGeneration,
            profileID: projectProfileID,
            projectPathsByID: Dictionary(
                projects.filter { $0.isRenderableProject && $0.name.hasPrefix("/") }.map { ($0.id, $0.name) },
                uniquingKeysWith: { _, _ in "" }
            ).filter { !$0.value.isEmpty })
    }

    /// This action consumes the same scoped, read-only detail endpoint as Tasks.
    /// A task summary, guessed ref, or synthetic run ID cannot open a review.
    func taskReviewRoute(_ identity: KanbanTaskIdentity) async -> TaskReviewRoute? {
        let scope = taskReviewReadScope
        guard let cli, let dockModel, dockModel.gateway?.isLocal == true,
            let profileID = scope.profileID, !projectProfileScopeUnavailable,
            let response = try? await cli.tasksDetail(identity), !Task.isCancelled,
            taskReviewReadScope == scope,
            dockModel.gateway?.isLocal == true,
            let evidence = TaskReviewEvidence.parse(response, task: identity),
            let path = scope.projectPathsByID[evidence.projectID]
        else { return nil }
        return TaskReviewRoute(
            evidence: evidence, binding: scope.binding, profileGeneration: scope.profileGeneration,
            profileID: profileID, projectPath: path)
    }

    func isTaskReviewScopeCurrent(_ route: TaskReviewRoute) -> Bool {
        route.binding == clientBindingGeneration && route.profileID == projectProfileID
            && route.profileGeneration == taskReviewProfileGeneration
            && dockModel?.gateway?.isLocal == true && !projectProfileScopeUnavailable
            && taskReviewReadScope.projectPathsByID[route.evidence.projectID] == route.projectPath
    }

    func isTaskReviewCurrent(_ route: TaskReviewRoute) async -> Bool {
        guard isTaskReviewScopeCurrent(route) else { return false }
        return await taskReviewRoute(route.evidence.identity) == route
    }
}
