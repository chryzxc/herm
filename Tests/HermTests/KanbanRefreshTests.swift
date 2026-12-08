import Foundation
import Testing

@testable import Herm

@MainActor
struct KanbanRefreshTests {
    @Test(arguments: [false, true])
    func taskInspectorLoadsBlockReasonAndHistoryFromItsBoard(scoped: Bool) async throws {
        let client = SuspendedKanbanClient()
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.selectedKanbanBoardSlug = "other"
        let task = scopedTask("work")
        client.detailReply = [
            "task": ["id": task.id, "board_slug": "work", "status": "blocked"],
            "links": ["parents": ["parent"], "children": ["child"]],
            "events": [
                ["id": 1, "kind": "blocked", "payload": ["reason": "Waiting for project approval"]],
                ["id": 2, "kind": "worker_result"],
            ],
            "comments": [["id": 3, "author": "maintainer", "body": "Review requested"]],
            "runs": [["id": 4, "status": "blocked"]],
        ]
        control.loadKanbanTask(task, scoped: scoped)
        try await waitUntil { control.loadingKanbanDetailTaskID == nil }
        let detail = try #require(control.kanbanDetail)
        #expect(control.kanbanDetailError == nil)
        #expect(detail.hasActivityHistory)
        #expect(control.canRunKanbanMutation(.comment, task: task, scoped: scoped))
        #expect(detail.blockExplanation?.reason == "Waiting for project approval")
        #expect(detail.events.map(\.kind) == ["blocked", "worker_result"])
        #expect(detail.comments.map(\.body) == ["Review requested"])
        #expect(detail.runs.map(\.id) == ["4"])
        #expect(detail.parents == ["parent"])
        #expect(detail.children == ["child"])
        #expect(client.paths.contains("/api/plugins/kanban/tasks/scoped?board=work"))
        #expect(!client.commands.contains { $0.contains("'show'") })
    }

    @Test func partialDetailDoesNotPretendToHaveEmptyActivity() async throws {
        let client = SuspendedKanbanClient()
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        let task = scopedTask("work")
        client.detailReply = ["task": ["id": task.id, "status": "triage"], "comments": [[String: Any]]()]
        control.loadKanbanTask(task, scoped: true)
        try await waitUntil { control.loadingKanbanDetailTaskID == nil }
        let detail = try #require(control.kanbanDetail)
        #expect(detail.status == "triage")
        #expect(!detail.hasActivityHistory)
        #expect(control.canRunKanbanMutation(.comment, task: task, scoped: true))
        #expect(!control.canRunKanbanMutation(.comment, task: scopedTask("other"), scoped: true))
    }

    @Test func cardDetailKeepsDiagnosticsDependenciesAndRunContext() throws {
        let task = scopedTask("work")
        let detail = try #require(
            ControlCenterModel.parseKanbanTaskDetail(
                #"""
                {
                  "task":{"id":"scoped","status":"triage","latest_summary":"Need a decision",
                    "consecutive_failures":2,"max_retries":3,"current_run_started_at":100,
                    "last_heartbeat_at":101,
                    "diagnostics":[{"title":"Repeated blocker","severity":"error","detail":"Record a decision",
                      "run_id":7,"actions":[{"kind":"comment"},{"kind":"cli_hint","payload":{"command":"ignored"}}]}]},
                  "links":{"parents":["parent"],"children":["child"]},
                  "link_tasks":[{"id":"parent","title":"Approve scope","status":"blocked"},
                                {"id":"unrelated","title":"Ignore","status":"ready"}],
                  "child_results":[{"id":"child","title":"Publish","status":"todo","latest_summary":"Draft prepared"}],
                  "events":[{"id":1,"kind":"status","run_id":7,
                      "payload":"{\"previous_status\":\"ready\",\"status\":\"triage\",\"reason\":\"Manual move\"}"},
                    {"id":2,"kind":"block_loop_detected","payload":{"kind":"needs_input","reason":"Who may edit?"}}],
                  "comments":[],
                  "attachments":[{"id":4,"task_id":"scoped","filename":"report.md"},
                                 {"id":5,"task_id":"other","filename":"ignore.md"}]
                }
                """#, fallback: task, boardSlug: "work"))
        #expect(detail.latestSummary == "Need a decision")
        #expect(detail.needsHumanInput)
        #expect(detail.diagnostics.first?.runID == "7")
        #expect(detail.diagnostics.first?.suggestsComment == true)
        #expect(detail.linkedTasks["parent"]?.title == "Approve scope")
        #expect(detail.linkedTasks["child"]?.result == "Draft prepared")
        #expect(detail.linkedTasks["unrelated"] == nil)
        #expect(detail.attachments?.map(\.name) == ["report.md"])
        #expect(detail.currentRunStartedAt == Date(timeIntervalSince1970: 100))
        #expect(detail.lastHeartbeatAt == Date(timeIntervalSince1970: 101))
        #expect(detail.consecutiveFailures == 2)
        #expect(detail.maxRetries == 3)
        #expect(detail.hasEvents && detail.hasComments && !detail.hasRuns)
        let event = try #require(detail.events.first)
        #expect(event.note == "Manual move")
        #expect(KanbanInspectorPresentation.eventContext(event) == ["Ready → Triage", "Run 7"])
    }

    @Test func confirmationScopeRejectsReplacementAndContextChanges() {
        let first = ControlCenterModel()
        let replacement = ControlCenterModel()
        let scope = KanbanConfirmationScope(
            model: ObjectIdentifier(first), binding: 1, profile: "p", surface: .tasks, board: "work")
        #expect(
            scope
                != KanbanConfirmationScope(
                    model: ObjectIdentifier(replacement), binding: 1, profile: "p", surface: .tasks, board: "work"))
        #expect(
            scope
                != KanbanConfirmationScope(
                    model: ObjectIdentifier(first), binding: 2, profile: "p", surface: .tasks, board: "work"))
        #expect(
            scope
                != KanbanConfirmationScope(
                    model: ObjectIdentifier(first), binding: 1, profile: "p", surface: .kanban, board: "work"))
        #expect(
            scope
                != KanbanConfirmationScope(
                    model: ObjectIdentifier(first), binding: 1, profile: "p", surface: .tasks, board: "other"))
        #expect(
            scope
                != KanbanConfirmationScope(
                    model: ObjectIdentifier(first), binding: 1, profile: "p", surface: .tasks, board: "work",
                    combined: true))
        #expect(
            KanbanSurfaceIdentity(model: ObjectIdentifier(first), combined: false)
                != KanbanSurfaceIdentity(model: ObjectIdentifier(first), combined: true))
    }

    @Test func unknownParkTransitionsFailClosed() {
        let key = KanbanTaskIdentity(boardSlug: "work", taskID: "scoped")
        let cases: [[[String: Any]]] = [
            [], [["id": 1, "kind": "commented"]], [["id": 1, "kind": "blocked", "payload": [:]]],
            [
                ["id": 1, "kind": "blocked", "payload": ["reason": "needs information"]],
                ["id": 2, "kind": "unknown_transition"],
            ],
        ]
        for events in cases {
            let row: [String: Any] = [
                "task": ["id": "scoped", "status": "blocked", "assignee": NSNull()],
                "links": ["parents": [String]()], "events": events,
            ]
            #expect(ControlCenterModel.tasksDetailEvidence(row, for: key)?.parkEvidenceAvailable == false)
        }
    }
    @Test func cliOnlyReleasePinsTheSameBoardAndRejectsUnknownRoute() async throws {
        let client = SuspendedKanbanClient()
        client.showReply =
            #"{"task":{"id":"scoped","status":"blocked","assignee":null},"parents":[],"events":[{"kind":"blocked","payload":"{\"reason\":\"needs information\"}"}]}"#
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        setCapabilities(["kanban.boardArgument", "kanban.unblock", "kanban.promote"], on: control)
        let unknown = KanbanTaskSummary(
            id: "scoped", boardSlug: nil, title: "Work", status: "blocked", detail: nil, priority: nil, assignee: nil)
        #expect(!control.canMutateKanbanTask(.unblock, task: unknown))
        #expect(!control.canRunKanbanMutation(.promote, task: unknown, scoped: false))
        control.updateKanbanTask(unknown, action: .unblock)
        control.mutateKanban(.init(task: unknown, kind: .promote, value: "reason", reclaimFirst: false))
        try await waitUntil { !control.isActionPending(control.kanbanWriteID(unknown)) }
        #expect(client.commands.isEmpty)
        let task = scopedTask("work")
        #expect(control.canMutateKanbanTask(.unblock, task: task))
        #expect(control.canRunKanbanMutation(.promote, task: task, scoped: false))
        client.detailReply = [:]
        control.updateKanbanTask(task, action: .unblock)
        try await waitUntil { !control.isActionPending(control.kanbanWriteID(task)) }
        control.mutateKanban(.init(task: task, kind: .promote, value: "reason", reclaimFirst: false))
        try await waitUntil { !control.isActionPending(control.kanbanWriteID(task)) }
        let commands = client.commands.filter {
            $0.contains("'show'") || $0.contains("'unblock'") || $0.contains("'promote'")
        }
        #expect(commands.allSatisfy { $0.contains("'--board' 'work'") })
        #expect(commands.filter { $0.contains("'unblock'") }.count == 1)
        #expect(commands.filter { $0.contains("'promote'") }.count == 1)
        let unblock = try #require(commands.firstIndex { $0.contains("'unblock'") })
        let promote = try #require(commands.firstIndex { $0.contains("'promote'") })
        try #require(unblock < promote)
        #expect(commands.prefix(upTo: unblock).contains { $0.contains("'show'") })
        #expect(commands[(unblock + 1)..<promote].contains { $0.contains("'show'") })
    }

    @Test func releaseRequiresBoardAndCLIBoardCapability() async throws {
        let client = SuspendedKanbanClient()
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        setCapabilities(["kanban.unblock", "kanban.promote"], on: control)
        for board in [nil, "", "work"] as [String?] {
            let task = KanbanTaskSummary(
                id: "scoped", boardSlug: board, title: "Work", status: "blocked", detail: nil, priority: nil,
                assignee: nil)
            #expect(!control.canMutateKanbanTask(.unblock, task: task))
            #expect(!control.canRunKanbanMutation(.promote, task: task, scoped: false))
            control.updateKanbanTask(task, action: .unblock)
            control.mutateKanban(.init(task: task, kind: .promote, value: "reason", reclaimFirst: false))
        }
        #expect(client.commands.isEmpty)
    }

    @Test func staleLaneAndMalformedParkEvidenceCannotRelease() async throws {
        let client = SuspendedKanbanClient()
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        setCapabilities(["kanban.boardArgument", "kanban.unblock", "kanban.promote"], on: control)
        var task = scopedTask("work")
        task.status = "todo"
        client.detailReply = [
            "task": [
                "id": task.id, "status": "blocked", "created_by": ControlCenterModel.tasksCreator,
                "assignee": NSNull(),
            ],
            "links": ["parents": [String]()],
            "events": [
                [
                    "id": 1, "kind": "blocked",
                    "payload": ["reason": "initial_status", "status": "blocked", "actor": "Herm Tasks"],
                ]
            ],
        ]
        control.updateKanbanTask(task, action: .unblock, scoped: true)
        try await waitUntil { !control.isActionPending(control.kanbanWriteID(task)) }
        #expect(client.paths.count == 1)
        #expect(!client.commands.contains { $0.contains("'unblock'") })
        client.detailReply = [
            "task": ["id": task.id, "status": "blocked", "assignee": NSNull()],
            "links": ["parents": [String]()], "events": [["id": 1, "kind": "blocked", "payload": "invalid"]],
        ]
        control.mutateKanban(.init(task: task, kind: .promote, value: "reason", reclaimFirst: false), scoped: true)
        try await waitUntil { !control.isActionPending(control.kanbanWriteID(task)) }
        #expect(client.paths.count == 2)
        #expect(!client.commands.contains { $0.contains("'promote'") })
    }
    @Test func tasksScopedInspectorUsesOnlyTheRequestedBoardAndRejectsMismatchedEvidence() async throws {
        let client = SuspendedKanbanClient()
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.selectedKanbanBoardSlug = "other"
        let task = scopedTask("work")
        client.detailReply = [
            "task": ["id": task.id, "board_slug": "work", "status": "blocked", "body": "Scoped body"],
            "links": ["parents": ["root"]],
        ]
        control.loadKanbanTask(task, scoped: true)
        try await waitUntil { control.loadingKanbanDetailTaskID == nil }
        #expect(client.paths == ["/api/plugins/kanban/tasks/scoped?board=work"])
        #expect(client.commands.isEmpty)
        #expect(control.kanbanDetail?.body == "Scoped body")
        #expect(control.kanbanDetail?.parents == ["root"])
        #expect(control.kanbanDetailError == nil)

        control.loadKanbanTask(scopedTask("other"), scoped: true)
        try await waitUntil { control.loadingKanbanDetailTaskID == nil }
        #expect(client.paths.last == "/api/plugins/kanban/tasks/scoped?board=other")
        #expect(client.commands.isEmpty)
        #expect(control.kanbanDetail?.boardSlug == "other")
        #expect(control.kanbanDetail?.body != "Scoped body")
        #expect(control.kanbanDetailError != nil)
    }

    @Test func tasksExplicitStartRetriesPartialFailureWithoutReassigningAndProjectsScopedPending() async throws {
        let client = SuspendedKanbanClient()
        client.holdInventory = false
        client.laterInventory = ["work"]
        client.holdDetails = true
        client.parkedStart = true
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        let task = scopedTask("work")
        setCapabilities(["kanban.assign", "kanban.unblock", "kanban.complete"], on: control)
        #expect(!control.canMutateKanbanTask(.complete, task: task, scoped: true))
        setCapabilities(["kanban.assign", "kanban.unblock", "kanban.complete", "kanban.boardArgument"], on: control)
        #expect(control.canMutateKanbanTask(.complete, task: task, scoped: true))
        control.taskLinks.parks[task.taskIdentity] = "blocked:1"
        control.startTasksPark(task, with: "worker")
        let pending = control.kanbanBoardPendingActionIDs(for: [task])
        #expect(pending.contains("kanban.complete:scoped"))
        #expect(pending.contains("kanban.reassign:scoped"))
        #expect(control.kanbanBoardPendingActionIDs(for: [scopedTask("other")]).isEmpty)
        control.updateKanbanTask(task, action: .complete, scoped: true)
        client.holdDetails = false
        try await waitUntil { !control.isActionPending(control.kanbanWriteID(task)) }
        #expect(control.lastError == "Refresh the task before trying Start again.")
        #expect(DockActionErrorCenter.shared.current?.title == "Assigned but not started")
        #expect(client.owner == "worker")
        #expect(control.kanbanBoardPendingActionIDs(for: [task]).isEmpty)
        control.startTasksPark(task, with: "worker")
        try await waitUntil { !control.isActionPending(control.kanbanWriteID(task)) }
        #expect(client.commands.filter { $0.contains("'assign'") }.count == 1)
        #expect(client.commands.filter { $0.contains("'unblock'") }.count == 2)
        #expect(!client.commands.contains { $0.contains("'complete'") || $0.contains("'reassign'") })
    }

    @Test func taskCreationBecomesAvailableWhenTheGatewayVerifiesTheSafeCreateOptions() {
        let control = ControlCenterModel(rpc: HermesControlRPC(client: SuspendedKanbanClient()))
        #expect(control.taskCreationBlocker(needsBody: true, projectID: nil)?.contains("isn’t verified yet") == true)
        let common = ["kanban.create", "kanban.boardArgument", "kanban.create.idempotency", "kanban.create.body"]
        setCapabilities(common, on: control)
        #expect(!control.canCreateTasks(body: "Source", projectID: nil, assigned: false))
        #expect(
            control.taskCreationBlocker(needsBody: true, projectID: nil)?.contains("without starting a Bot") == true)
        setCapabilities(common + ["kanban.create.park"], on: control)
        #expect(control.canCreateTasks(body: "Source", projectID: nil, assigned: false))
        #expect(!control.canCreateTasks(body: "Source", projectID: "project", assigned: false))
    }

    @Test func pendingCreateAndUnresolvedParkRejectOtherWrites() async throws {
        let client = SuspendedKanbanClient()
        client.holdCreate = true
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        setCapabilities(
            [
                "kanban.create", "kanban.boardArgument", "kanban.create.idempotency", "kanban.create.park",
                "kanban.reassign.reclaim", "kanban.assign", "kanban.unblock",
            ], on: control)
        let first = Task {
            await control.createProjectTask(title: "First", body: "", projectID: nil, idempotencyKey: "first")
        }
        try await waitUntil { client.commands.contains { $0.contains("'create'") } }
        #expect(!control.canCreateTasks(projectID: nil, assigned: false))
        let second = await control.createProjectTask(
            title: "Second", body: "", projectID: nil, idempotencyKey: "second")
        #expect(second == .rejected)
        #expect(control.lastError != nil)
        let task = scopedTask("work")
        #expect(!control.canAssignKanbanTask(task, scoped: true))
        #expect(control.canAssignKanbanTask(task))
        control.taskLinks.parks[task.taskIdentity] = "blocked:1"
        control.taskLinks.failures.insert(task.taskIdentity)
        #expect(!control.canAssignKanbanTask(task, scoped: true))
        control.assignKanbanTask(task, to: "worker", scoped: true)
        #expect(!client.commands.contains { $0.contains("'reassign'") })
        control.taskLinks.failures.remove(task.taskIdentity)
        #expect(control.canAssignKanbanTask(task, scoped: true))
        client.holdCreate = false
        _ = await first.value
    }

    @Test func incompleteParkEvidenceCannotAuthorizeScopedBotWrites() async throws {
        let client = SuspendedKanbanClient()
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        setCapabilities(["kanban.boardArgument", "kanban.reassign.reclaim"], on: control)
        let task = scopedTask("work")
        let rows: [[String: Any]] = [
            ["task": ["id": task.id, "status": "blocked", "assignee": NSNull()], "links": ["parents": [String]()]],
            [
                "task": ["id": task.id, "status": "blocked", "assignee": 42],
                "links": ["parents": [String]()], "events": [[String: Any]](),
            ],
        ]
        for row in rows {
            client.detailReply = row
            control.demandTasksDetail(task, mounted: true)
            try await waitUntil { control.taskLinks.inFlight.isEmpty }
            #expect(!control.canAssignKanbanTask(task, scoped: true))
            control.assignKanbanTask(task, to: "worker", scoped: true)
            #expect(!client.commands.contains { $0.contains("'reassign'") })
            control.demandTasksDetail(task, mounted: false)
            control.refreshTasksDetailDemand()
        }
        client.detailReply = [
            "task": ["id": task.id, "status": "blocked", "assignee": NSNull()],
            "links": ["parents": [String]()],
            "events": [["id": 1, "kind": "blocked", "payload": ["reason": "needs information"]]],
        ]
        control.demandTasksDetail(task, mounted: true)
        try await waitUntil { control.taskLinks.inFlight.isEmpty }
        #expect(control.canAssignKanbanTask(task, scoped: true))
        control.assignKanbanTask(task, to: "worker", scoped: true)
        try await waitUntil { client.commands.contains { $0.contains("'reassign'") } }
    }

    @Test(arguments: [false, true])
    func recoveredSourcePlanReturnsTheActualReceipt(assigned: Bool) async {
        let client = SuspendedKanbanClient()
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        setCapabilities(
            [
                "kanban.create", "kanban.boardArgument", "kanban.create.idempotency", "kanban.create.park",
                "kanban.create.assignee",
            ], on: control)
        let bot = assigned ? "worker" : nil
        let initial = await control.createProjectTask(
            title: "Work", body: "", projectID: nil, assignee: bot, idempotencyKey: "same-key")
        #expect(initial == .uncertain)
        client.createReply = #"{"id":"t_42","status":"review","board_slug":"default"}"#
        let recovered = await control.createProjectTask(
            title: "Work", body: "", projectID: nil, assignee: bot, idempotencyKey: "same-key")
        #expect(recovered == .confirmed(.init(id: "t_42", status: "review", board: "default")))
        let creates = client.commands.filter { $0.contains("'create'") }
        #expect(creates.count == 2 && creates.first == creates.last)
    }

    @Test(arguments: [true, false])
    func truncatedCreateReceiptIsRecoveredOnlyByItsWriteKey(matchingKey: Bool) async {
        let client = SuspendedKanbanClient()
        client.holdInventory = false
        client.createReply = #"an incomplete description", "status": "blocked"}"#
        client.createdBoardRows = [
            ["id": "other", "title": "Work", "status": "blocked", "idempotency_key": "another-key"],
            [
                "id": "t_confirmed", "title": "Work", "status": "blocked",
                "idempotency_key": matchingKey ? "same-key" : "different-key",
            ],
        ]
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        setCapabilities(
            ["kanban.create", "kanban.boardArgument", "kanban.create.idempotency", "kanban.create.park"], on: control)
        let outcome = await control.createProjectTask(
            title: "Work", body: "", projectID: nil, idempotencyKey: "same-key")

        #expect(
            outcome
                == (matchingKey
                    ? .confirmed(.init(id: "t_confirmed", status: "blocked", board: "default")) : .uncertain))
        #expect(client.commands.filter { $0.contains("'create'") }.count == 1)
        #expect(client.paths.contains("/api/plugins/kanban/board?board=default&include_archived=false"))
    }

    @Test func tasksCreateReusesKeyAfterUncertainReplyAndDropsTheReboundCompletion() async throws {
        let client = SuspendedKanbanClient()
        client.holdInventory = false
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        setCapabilities(
            ["kanban.create", "kanban.boardArgument", "kanban.create.idempotency", "kanban.create.park"], on: control)
        var retry = TaskCreateRetry()
        let key = retry.key(for: ["Work", nil])
        let initial = await control.createProjectTask(title: "Work", body: "", projectID: nil, idempotencyKey: key)
        #expect(initial == .uncertain)
        client.holdCreate = true
        let nextKey = retry.key(for: ["Work", nil])
        let submit = Task {
            await control.createProjectTask(title: "Work", body: "", projectID: nil, idempotencyKey: nextKey)
        }
        try await waitUntil { client.commands.filter { $0.contains("'create'") }.count == 2 }
        let creates = client.commands.filter { $0.contains("'create'") }
        #expect(creates.count == 2 && creates.first == creates.last)
        control.clientBindingGeneration += 1
        client.holdCreate = false
        #expect(await submit.value == .uncertain)
    }

    @Test func aQueuedSourcePlanCannotWriteAfterRebinding() async {
        let client = SuspendedKanbanClient()
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        setCapabilities(
            ["kanban.create", "kanban.boardArgument", "kanban.create.idempotency", "kanban.create.park"], on: control)
        let binding = control.clientBindingGeneration
        control.clientBindingGeneration += 1
        let result = await control.createProjectTask(
            title: "Work", body: "", projectID: nil, idempotencyKey: "source", expectedBinding: binding)
        #expect(result == .rejected)
        #expect(!client.commands.contains { $0.contains("'create'") })
    }

    @Test func inspectorDetailPreservesOriginalSourceNoteBytes() throws {
        let task = scopedTask("work")
        let url = "https://github.com/acme/tools/issues/42"
        let link = try #require(TaskSourceTracking.Link(url: url, itemID: 637))
        let exact = "GitHub source: closed\n\(link.header)\nGitHub updated: 2026-01-01T00:00:00Z"
        let comments = [
            ["author": " \(TaskSourceTracking.author)", "body": exact],
            ["author": TaskSourceTracking.author, "body": "\(exact)\n"],
            ["author": TaskSourceTracking.author, "body": exact],
        ]
        let detail = try #require(
            ControlCenterModel.parseKanbanTaskDetail(
                ["task": ["id": task.id], "comments": comments], fallback: task, boardSlug: "work"))
        let notes = detail.comments.filter {
            $0.author == TaskSourceTracking.author && link.observation(from: $0.body) != nil
        }
        #expect(notes.map(\.id) == ["comment-2"])
    }

    private func scopedTask(_ board: String) -> KanbanTaskSummary {
        KanbanTaskSummary(
            id: "scoped", boardSlug: board, title: "Work", status: "blocked", detail: nil, priority: nil, assignee: nil)
    }

    private func setCapabilities(_ ids: [String], on control: ControlCenterModel) {
        control.capabilities = ids.map {
            CapabilityState(id: $0, title: $0, detail: "Available", isAvailable: true, recovery: nil)
        }
    }

    @Test func tasksDetailDemandSkipsKnownRootsAndLimitsMountedReads() async throws {
        let client = SuspendedKanbanClient()
        client.holdDetails = true
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        func row(_ id: String, parents: Int? = nil) -> KanbanTaskSummary {
            KanbanTaskSummary(
                id: id, boardSlug: "work", title: id, status: "todo", detail: nil, priority: nil,
                assignee: nil, parentCount: parents)
        }
        let root = row("root", parents: 0)
        control.demandTasksDetail(root, mounted: true)
        #expect(control.taskLinks.parentLinks[root.taskIdentity] == [])
        for index in 0..<6 { control.demandTasksDetail(row("t_\(index)"), mounted: true) }
        try await waitUntil { client.paths.count == 4 }
        control.demandTasksDetail(row("t_5"), mounted: false)
        client.holdDetails = false
        try await waitUntil { control.taskLinks.inFlight.isEmpty }
        #expect(client.paths.count == 5)
        #expect(!client.paths.contains("/api/plugins/kanban/tasks/t_5?board=work"))
        #expect(control.taskLinks.parentLinks[row("t_4").taskIdentity] == ["root"])
    }

    @Test(arguments: [false, true])
    func navigationDuringRefreshLoadsTheLatestBoard(firstReadFails: Bool) async throws {
        let client = SuspendedKanbanClient()
        client.failFirstRead = firstReadFails
        client.inventories = [["old"]]
        client.laterInventory = ["old", "other", "latest"]
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.refreshVisibleKanban()
        try await waitUntil { client.inventoryStarted }

        for board in ["other", "latest"] {
            control.revealKanbanTask(
                KanbanTaskSummary(
                    id: "ready-task", boardSlug: board, title: "Work", status: "ready",
                    detail: nil, priority: nil, assignee: nil
                ))
        }
        client.holdInventory = false
        try await waitUntil { !control.isKanbanRefreshPending }

        #expect(control.selectedKanbanBoardSlug == "latest")
        #expect(control.kanbanTasks.map(\.boardSlug) == ["latest", "latest"])
        #expect(client.paths.contains("/api/plugins/kanban/board?board=latest&include_archived=false"))
        #expect(!client.paths.contains("/api/plugins/kanban/board?board=other&include_archived=false"))
        #expect(control.pendingActionIDs.isEmpty)
    }

    @Test func filterChangesDuringRefreshKeepOnlyTheLatestRequest() async throws {
        let client = SuspendedKanbanClient()
        // Two aggregate passes read inventory; the later board-inventory refresh finds the
        // dashboard API unavailable, so only the coalesced filter reads reach a board.
        client.inventories = [["old"], ["old"]]
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.refreshVisibleKanban(filter: KanbanListFilter(status: "done"))
        try await waitUntil { client.inventoryStarted }

        control.refreshVisibleKanban(filter: KanbanListFilter(status: "blocked"))
        control.refreshVisibleKanban(filter: KanbanListFilter(status: "ready"))
        client.holdInventory = false
        try await waitUntil { !control.isKanbanRefreshPending }

        #expect(control.kanbanFilter.status == "ready")
        #expect(control.kanbanTasks.map(\.id) == ["ready-task"])
        #expect(client.paths.filter { $0.contains("/board?") }.count == 2)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Kanban request did not settle")
    }
}

@MainActor
private final class SuspendedKanbanClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var paths: [String] = []
    var inventoryStarted = false
    var holdInventory = true
    var holdDetails = false
    var failFirstRead = false
    var commands: [String] = []
    var detailReply: [String: Any]?
    var parkedStart = false
    var owner: String?
    var unblockAttempts = 0
    var holdCreate = false
    var createReply: String?
    var createdBoardRows: [[String: Any]]?
    var showReply: String?
    /// Inventory responses in request order; `laterInventory` answers the rest, or nil
    /// reports the dashboard API unavailable.
    var inventories: [[String]] = []
    var laterInventory: [String]?
    private var inventoryReads = 0

    func connect() async throws {}
    func close() {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        if let command = params["command"] as? String {
            commands.append(command)
            if command.contains("'show'"), let showReply { return ["code": 0, "stdout": showReply] }
            if command.contains("'assign'") { owner = "worker" }
            if command.contains("'unblock'") {
                unblockAttempts += 1
                return ["code": unblockAttempts == 1 ? 1 : 0, "stdout": ""]
            }
            if command.contains("'create'"), holdCreate {
                while holdCreate { try await Task.sleep(for: .milliseconds(5)) }
                return ["code": 0, "stdout": #"{"id":"scoped","board_slug":"default"}"#]
            }
            if command.contains("'create'"), let createReply {
                return ["code": 0, "stdout": createReply]
            }
        }
        return ["code": 0, "stdout": "[]"]
    }

    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        paths.append(path)
        if path.hasPrefix("/api/plugins/kanban/tasks/"),
            let id = path.split(separator: "/").last?.split(separator: "?").first
        {
            while holdDetails { try await Task.sleep(for: .milliseconds(5)) }
            if let detailReply { return detailReply }
            if parkedStart {
                return [
                    "task": [
                        "id": String(id), "status": "blocked", "created_by": ControlCenterModel.tasksCreator,
                        "assignee": owner.map { $0 as Any } ?? NSNull(),
                    ],
                    "links": ["parents": [String]()],
                    "events": [
                        [
                            "id": 1, "kind": "blocked",
                            "payload": ["reason": "initial_status", "status": "blocked", "actor": "Herm Tasks"],
                        ]
                    ],
                ]
            }
            return ["task": ["id": String(id), "status": "todo"], "links": ["parents": ["root"]]]
        }
        if path == "/api/plugins/kanban/boards" {
            inventoryStarted = true
            let read = inventoryReads
            inventoryReads += 1
            while holdInventory { try await Task.sleep(for: .milliseconds(5)) }
            if failFirstRead {
                failFirstRead = false
                throw URLError(.cannotConnectToHost)
            }
            guard let boards = read < inventories.count ? inventories[read] : laterInventory else {
                throw URLError(.resourceUnavailable)
            }
            return ["boards": boards.map { ["slug": $0, "archived": false] }]
        }
        if let createdBoardRows, path == "/api/plugins/kanban/board?board=default&include_archived=false" {
            return ["columns": [["tasks": createdBoardRows]]]
        }
        return [
            "columns": [
                [
                    "tasks": [
                        ["id": "ready-task", "title": "Ready", "status": "ready"],
                        ["id": "done-task", "title": "Done", "status": "done"],
                    ]
                ]
            ]
        ]
    }
}
