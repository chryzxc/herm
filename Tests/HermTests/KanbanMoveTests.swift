import Foundation
import Testing

@testable import Herm

@MainActor
struct KanbanMoveTests {
    @Test func newTaskKeepsItsGatewayAndRejectsAChangedProfileOrBinding() {
        let mac = ControlCenterModel()
        let remote = ControlCenterModel()
        remote.projectProfileID = "work"
        let destination = TaskComposerDestination(control: remote)
        #expect(destination.control === remote)
        #expect(destination.isCurrent)
        mac.clientBindingGeneration += 1
        #expect(destination.isCurrent)
        remote.projectProfileID = "different"
        #expect(!destination.isCurrent)
        remote.projectProfileID = "work"
        remote.clientBindingGeneration += 1
        #expect(!destination.isCurrent)
    }

    @Test func loadedHTTPBoardEnablesMovesWithoutCLICapabilities() async throws {
        let client = KanbanMoveClient()
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        #expect(!control.canMoveKanbanTasks)
        control.refreshGlobalKanban()
        try await settle(control)
        #expect(!control.capabilityAvailable("kanban"))
        #expect(control.canMoveKanbanTasks)
        #expect(!control.canMutateKanbanTask(.complete))
        #expect(!control.canRunKanbanMutation(.assign))
        let task = try #require(control.kanbanTasks.first)
        #expect(KanbanBoardView.hasBoardRoute(task, selectedBoardSlug: control.selectedKanbanBoardSlug))

        control.moveKanbanTask(task, to: .ready)
        control.moveKanbanTask(task, to: .triage)
        #expect(control.kanbanTasks.first?.status == "todo")
        try await settle(control)
        #expect(client.writes == 1)
        #expect(client.detailPaths == ["/api/plugins/kanban/tasks/task?board=main"])
        #expect(client.lastPath == "/api/plugins/kanban/tasks/task?board=main")
        #expect(control.kanbanTasks.first?.status == "ready")
    }

    @Test func rejectedMovePreservesCardAndReportsFailure() async throws {
        let client = KanbanMoveClient()
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.refreshGlobalKanban()
        try await settle(control)
        let task = try #require(control.kanbanTasks.first)
        client.rejectMove = true
        control.moveKanbanTask(task, to: .ready)
        try await settle(control)
        #expect(control.kanbanTasks.first?.status == "todo")
        #expect(control.lastError != nil)

        client.failRead = true
        control.refreshVisibleKanban()
        try await settle(control)
        #expect(!control.canMoveKanbanTasks)
    }

    @Test(arguments: [true, false])
    func workerResultAfterBlockingPreservesTheReleaseDecision(parked: Bool) async throws {
        let client = KanbanMoveClient()
        client.status = "blocked"
        let creator = parked ? ControlCenterModel.tasksCreator : "default"
        client.detailReply = [
            "task": ["id": "task", "status": "blocked", "created_by": creator, "assignee": "rook"],
            "links": ["parents": [String]()],
            "events": [
                [
                    "id": 1, "kind": "blocked",
                    "payload": [
                        "reason": parked ? "initial_status" : "worker paused",
                        "status": "blocked", "actor": creator,
                    ],
                ],
                ["id": 2, "kind": "worker_result", "payload": ["exit_code": 1]],
            ],
        ]
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.refreshGlobalKanban()
        try await settle(control)
        let task = try #require(control.kanbanTasks.first)
        control.moveKanbanTask(task, to: .todo)
        try await settle(control)
        #expect(client.detailPaths == ["/api/plugins/kanban/tasks/task?board=main"])
        #expect(client.writes == (parked ? 0 : 1))
        #expect(client.status == (parked ? "blocked" : "todo"))
        if parked {
            #expect(control.lastError == "This task is parked and can’t be moved from Kanban.")
        }
    }

    @Test func remoteRetryBreakerBlockCanResumeReviewThroughReady() async throws {
        let client = KanbanMoveClient()
        client.status = "blocked"
        client.moveResultStatus = "review"
        client.detailReply = [
            "task": ["id": "task", "status": "blocked", "assignee": "reviewer"],
            "links": ["parents": [String]()],
            "events": [
                ["id": 1, "kind": "gave_up", "payload": ["failures": 3, "retry_status": "review"]],
                ["id": 2, "kind": "worker_result", "payload": ["exit_code": 1]],
            ],
        ]
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.refreshGlobalKanban()
        try await settle(control)
        let task = try #require(control.kanbanTasks.first)
        #expect(!control.capabilityAvailable("kanban.boardArgument"))
        #expect(!control.kanbanTaskMoveTargets(task, scope: .visible).contains(.review))

        control.moveKanbanTask(task, to: .ready)
        try await settle(control)
        #expect(client.requestedStatus == "ready")
        #expect(client.writes == 1)
        #expect(control.kanbanTasks.first?.status == "review")
        #expect(control.lastError == nil)
    }

    @Test(arguments: [false, true])
    func blockedMoveReportsMissingHistoryOrDetailReadFailure(readFailed: Bool) async throws {
        let client = KanbanMoveClient()
        client.status = "blocked"
        client.failDetail = readFailed
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.refreshGlobalKanban()
        try await settle(control)
        let task = try #require(control.kanbanTasks.first)

        control.moveKanbanTask(task, to: .ready)
        try await settle(control)
        #expect(client.writes == 0)
        let message = try #require(control.lastError)
        if readFailed {
            #expect(message == "Couldn’t load task details from Hermes. Hermes returned HTTP status 403.")
        } else {
            #expect(message.contains("Hermes didn’t provide enough task history"))
        }
        #expect(!message.contains("Start"))
    }

    @Test func unchangedBoardRecoversMovesWithoutOpeningCardAndAggregateFailureDoesNotDisableThem() async throws {
        let client = KanbanMoveClient()
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.selectedKanbanBoardSlug = "main"
        control.refreshVisibleKanban(trigger: .background)
        try await settle(control)
        let tasks = control.kanbanTasks
        #expect(!tasks.isEmpty)
        #expect(control.canMoveKanbanTasks)

        control.beginProjectionRefresh("kanban.board")
        #expect(control.canMoveKanbanTasks)
        client.failRead = true
        control.refreshVisibleKanban()
        try await settle(control)
        #expect(!control.canMoveKanbanTasks)

        client.failRead = false
        control.refreshVisibleKanban(trigger: .background)
        try await settle(control)
        #expect(control.kanbanTasks == tasks)
        #expect(control.canMoveKanbanTasks)
        #expect(control.refreshState(for: "kanban.board")?.isRefreshing == false)

        client.failRead = true
        control.refreshGlobalKanban()
        try await settle(control)
        #expect(control.refreshState(for: "kanban.global")?.error != nil)
        #expect(control.canMoveKanbanTasks)
        #expect(client.detailPaths.isEmpty)
    }

    @Test func combinedMoveUsesTheOriginalBoardWithoutOpeningTheCard() async throws {
        let client = KanbanMoveClient()
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.selectedKanbanBoardSlug = "unrelated"
        control.refreshGlobalKanban(trigger: .background)
        try await settle(control)
        #expect(!control.canMoveKanbanTasks)
        let task = try #require(control.globalKanbanTasks.first)
        #expect(GatewayKanbanBoard.canMove(task, ready: true))
        #expect(!GatewayKanbanBoard.canMove(task, ready: false))

        control.moveKanbanTask(task.forCombinedBoard(id: "gateway:main:task"), to: .ready, scope: .aggregate)
        #expect(client.writes == 0)
        let source = GatewayReportSource(id: "mac", name: "Macbook", control: control)
        let row = GatewayTaskOverview.Row(source: source, task: task)
        #expect(row.moveTargets.contains(.ready))
        #expect(!row.moveTargets.contains(.running))
        row.move(to: .ready)
        try await settle(control)
        #expect(client.writes == 1)
        #expect(client.lastPath == "/api/plugins/kanban/tasks/task?board=main")

        control.clientBindingGeneration += 1
        #expect(row.moveTargets.isEmpty)
        row.move(to: .todo)
        #expect(client.writes == 1)
    }

    @Test(arguments: [true, false])
    func deletingUsesTheTaskBoardAndWaitsForAConfirmedReceipt(validReceipt: Bool) async throws {
        let client = KanbanMoveClient()
        client.confirmDelete = validReceipt
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.selectedKanbanBoardSlug = "unrelated"
        control.refreshGlobalKanban(trigger: .background)
        try await settle(control)
        let task = try #require(control.globalKanbanTasks.first)
        let withoutBoard = KanbanTaskSummary(
            id: task.id, title: task.title, status: task.status, detail: nil, priority: nil, assignee: nil)
        #expect(!control.canMutateKanbanTask(.delete, task: withoutBoard, scoped: true))
        #expect(control.canMutateKanbanTask(.delete, task: task, scoped: true))

        control.updateKanbanTask(task, action: .delete, scoped: true)
        control.updateKanbanTask(task, action: .delete, scoped: true)
        #expect(control.globalKanbanTasks.contains { $0.taskIdentity == task.taskIdentity })
        try await settle(control)
        #expect(client.writes == 1)
        #expect(client.lastPath == "/api/plugins/kanban/tasks/task?board=main")
        #expect(client.lastMethod == "DELETE")
        #expect(control.globalKanbanTasks.isEmpty == validReceipt)
        #expect((control.lastError != nil) == !validReceipt)
    }

    @Test func combinedCardOffersDeleteAndConfirmationStaysOnTheOriginalGateway() async throws {
        let client = KanbanMoveClient()
        let owner = ControlCenterModel(rpc: HermesControlRPC(client: client))
        let other = ControlCenterModel(rpc: HermesControlRPC(client: KanbanMoveClient()))
        owner.refreshGlobalKanban(trigger: .background)
        other.refreshGlobalKanban(trigger: .background)
        try await settle(owner)
        try await settle(other)
        let source = GatewayReportSource(id: "mac", name: "Mac", control: owner)
        let second = GatewayReportSource(id: "remote", name: "Remote", control: other)
        let task = try #require(owner.globalKanbanTasks.first)
        let combined = task.forCombinedBoard(id: GatewayKanbanBoard.scopedID(source: source, task: task))
        let board = KanbanBoardView(
            tasks: [combined], bots: [], visibleBots: [], avatarImages: [:], selectedTaskID: nil,
            actions: .init(details: true), pendingActionIDs: [], loadingDetailTaskID: nil,
            onSelect: { _ in }, onAction: { _, _ in }, onDrop: { _, _ in }, onAssign: { _, _ in },
            verifiedTaskRoutes: [combined.id])
        #expect(board.cardActions(for: combined).delete)
        #expect(!board.cardActions(for: task).delete)

        let confirmation = GatewayKanbanBoard.DeleteRequest(source: source, task: task)
        #expect(confirmation.destination(in: [second, source]) === owner)
        #expect(confirmation.destination(in: [.init(id: source.id, name: source.name, control: other)]) == nil)
        confirmation.destination(in: [second, source])?.updateKanbanTask(task, action: .delete, scoped: true)
        try await settle(owner)
        #expect(client.writes == 1)
        #expect(client.lastPath == "/api/plugins/kanban/tasks/task?board=main")
        #expect(other.globalKanbanTasks.count == 1)
        owner.clientBindingGeneration += 1
        #expect(confirmation.destination(in: [source]) == nil)
    }

    @Test func editingRequiresTheCurrentHTTPBoardAndRefreshesConfirmedContent() async throws {
        let client = KanbanMoveClient()
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        let identity = KanbanTaskIdentity(boardSlug: "main", taskID: "task")
        let binding = control.clientBindingGeneration
        let original = KanbanTaskContent(title: "Work", body: "", priority: 0)
        var edited = original
        edited.title = "Revised"
        #expect(await control.editKanbanTask(identity, binding: binding, content: edited, original: original) != nil)
        control.refreshGlobalKanban()
        try await settle(control)
        let staleResult = await control.editKanbanTask(
            identity, binding: binding + 1, content: edited, original: original)
        #expect(staleResult != nil)
        #expect(client.writes == 0)
        #expect(await control.editKanbanTask(identity, binding: binding, content: edited, original: original) == nil)
        try await settle(control)
        #expect(client.writes == 1)
        #expect(control.kanbanTasks.first?.title == "Revised")
        #expect(control.kanbanTasks.first?.status == "todo")
    }

    @Test func ambiguousBoardCannotMoveWithoutCLICapability() async throws {
        let client = KanbanMoveClient()
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.refreshGlobalKanban()
        try await settle(control)
        control.selectedKanbanBoardSlug = nil
        let task = KanbanTaskSummary(
            id: "task", boardSlug: nil, title: "Work", status: "todo", detail: nil, priority: nil, assignee: nil)
        #expect(!KanbanBoardView.hasBoardRoute(task, selectedBoardSlug: nil))
        #expect(!KanbanBoardView.hasBoardRoute(task, selectedBoardSlug: ""))
        #expect(KanbanBoardView.hasBoardRoute(task, selectedBoardSlug: "main"))
        control.moveKanbanTask(task, to: .ready)
        try await settle(control)
        #expect(client.writes == 0)
        #expect(control.lastError != nil)
    }

    private func settle(_ control: ControlCenterModel) async throws {
        for _ in 0..<200 {
            try await Task.sleep(for: .milliseconds(10))
            if control.pendingActionIDs.isEmpty && !control.hasKanbanReadInFlight { return }
        }
        Issue.record("Kanban operations did not settle")
    }
}

@MainActor
private final class KanbanMoveClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var status = "todo"
    var title = "Work"
    var rejectMove = false
    var failRead = false
    var writes = 0
    var lastPath: String?
    var lastMethod: String?
    var confirmDelete = true
    var deleted = false
    var detailPaths: [String] = []
    var detailReply: [String: Any]?
    var failDetail = false
    var requestedStatus: String?
    var moveResultStatus: String?

    func connect() async throws {}
    func close() {}

    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        if failRead { throw URLError(.cannotConnectToHost) }
        if path == "/api/plugins/kanban/boards" {
            return ["boards": [["slug": "main", "name": "Main", "is_current": true]]]
        }
        if path.hasPrefix("/api/plugins/kanban/tasks/") {
            detailPaths.append(path)
            if failDetail { throw HermesGateway.GatewayError.httpError(403) }
            return detailReply ?? ["task": task, "links": ["parents": [String]()]]
        }
        return ["columns": [["tasks": deleted ? [] : [task]]]]
    }

    func sendHTTP(_ method: String, path: String, body: [String: Any]) async throws -> [String: Any] {
        writes += 1
        lastPath = path
        lastMethod = method
        if method == "DELETE" {
            deleted = confirmDelete
            return ["deleted": true, "task_id": confirmDelete ? "task" : "other-task"]
        }
        if rejectMove { throw URLError(.cannotConnectToHost) }
        requestedStatus = body["status"] as? String
        status = moveResultStatus ?? requestedStatus ?? status
        title = body["title"] as? String ?? title
        return ["task": task]
    }

    private var task: [String: Any] {
        ["id": "task", "title": title, "status": status, "body": NSNull(), "priority": 0]
    }

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        ["code": 0, "stdout": "[]"]
    }
}
