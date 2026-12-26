import Foundation
import Testing

@testable import Herm

struct KanbanInspectorPresentationTests {
    @Test func leadTimeRequiresOrderedRecordedDates() {
        let start = Date(timeIntervalSince1970: 100)
        let end = start.addingTimeInterval(5400)
        #expect(KanbanInspectorPresentation.leadTime(created: start, completed: end) == .seconds(5400))
        #expect(KanbanInspectorPresentation.leadTime(created: end, completed: start) == nil)
        #expect(KanbanInspectorPresentation.leadTime(created: nil, completed: end) == nil)
        #expect(KanbanInspectorPresentation.leadTime(created: start, completed: nil) == nil)
    }

    @Test func inspectorExplainsTheInitialBlockedMarkerWithoutRewritingHumanText() {
        #expect(
            KanbanInspectorPresentation.readableEventNote("initial_status", kind: "blocked")
                == "This task was created in Blocked.")
        #expect(KanbanInspectorPresentation.readableEventNote("initial_status", kind: "commented") == "initial_status")
        #expect(KanbanInspectorPresentation.readableEventNote("Needs approval", kind: "blocked") == "Needs approval")
    }

    @Test func inspectorPreviewsLongOrMultilineText() {
        #expect(!KanbanInspectorPresentation.usesTextPreview("A short note", limit: 40))
        #expect(KanbanInspectorPresentation.usesTextPreview("one\ntwo\nthree\nfour\nfive", limit: 40))
        #expect(KanbanInspectorPresentation.usesTextPreview(String(repeating: "a", count: 41), limit: 40))
    }

    @Test func blockedWorkOffersRetrySeparatelyFromPreparation() {
        #expect(KanbanInspectorPresentation.nextStep(lane: .blocked, hasAssignee: true) == nil)
        #expect(KanbanInspectorPresentation.statusActions(for: .blocked) == [.unblock, .archive])
        #expect(KanbanInspectorPresentation.recovery(for: .blocked, isParked: false) == .retry)
        #expect(KanbanInspectorPresentation.recovery(for: .blocked, isParked: true) == nil)
    }

    @Test func triageAndTodoOfferReadyWithoutUnblocking() {
        for lane in [KanbanLane.triage, .todo] {
            #expect(KanbanInspectorPresentation.recovery(for: lane, isParked: false) == .moveToReady)
            #expect(KanbanInspectorPresentation.recovery(for: lane, isParked: true) == nil)
            #expect(!KanbanInspectorPresentation.statusActions(for: lane).contains(.unblock))
        }
        #expect(!KanbanInspectorPresentation.mutationKinds(lane: .triage, hasAssignee: true).contains(.promote))
        #expect(KanbanInspectorPresentation.recovery(for: .running, isParked: false) == nil)
    }

    @Test func waitingWorkWithoutAnOwnerOffersAssign() {
        #expect(KanbanInspectorPresentation.nextStep(lane: .ready, hasAssignee: false) == .assign)
        #expect(KanbanInspectorPresentation.nextStep(lane: .ready, hasAssignee: true) == nil)
        #expect(KanbanInspectorPresentation.nextStep(lane: .done, hasAssignee: false) == nil)
    }

    @Test func todoExplainsDependencyDemotionButNotASupersededHold() {
        let hold = KanbanEventSummary(
            id: "1", kind: "dependency_wait", note: "parent_reopened", runID: nil, createdAt: nil)
        var task = KanbanTaskDetail(
            id: "child", title: "Child", body: nil, status: "todo", priority: nil, assignee: nil, runs: [])
        task.events = [hold]
        #expect(task.blockExplanation?.reason == "A prerequisite was reopened, so Hermes moved this task to Todo.")
        task.events.append(.init(id: "2", kind: "status", note: nil, runID: nil, createdAt: nil))
        #expect(task.blockExplanation == nil)
    }

    @Test func triageKeepsTheReasonForARepeatedBlock() {
        var task = KanbanTaskDetail(
            id: "task", title: "Task", body: nil, status: "triage", priority: nil, assignee: nil, runs: [])
        task.events = [
            .init(id: "1", kind: "block_loop_detected", note: "Missing input", runID: nil, createdAt: nil),
            .init(id: "2", kind: "assigned", note: nil, runID: nil, createdAt: nil),
        ]
        #expect(task.blockExplanation?.kind == "block_loop_detected")
        #expect(task.blockExplanation?.reason == "Missing input")
    }

    @Test func runningWorkOffersCompleteAndReclaim() {
        #expect(KanbanInspectorPresentation.nextStep(lane: .running, hasAssignee: true) == .complete)
        #expect(KanbanInspectorPresentation.mutationKinds(lane: .running, hasAssignee: true).contains(.reclaim))
    }

    @Test func ownerEditIsAssignOnceThenReassign() {
        #expect(KanbanInspectorPresentation.mutationKinds(lane: .todo, hasAssignee: false).contains(.assign))
        #expect(!KanbanInspectorPresentation.mutationKinds(lane: .todo, hasAssignee: false).contains(.reassign))
        #expect(KanbanInspectorPresentation.mutationKinds(lane: .todo, hasAssignee: true).contains(.reassign))
        #expect(KanbanInspectorPresentation.mutationKinds(lane: .done, hasAssignee: true) == [.comment])
    }

    @Test func manualMovesExcludeTheCurrentLane() {
        #expect(KanbanInspectorPresentation.moveTargets(from: "todo") == [.triage, .ready])
        #expect(KanbanInspectorPresentation.moveTargets(from: "ready") == [.triage, .todo])
    }

    @Test func workspaceLabelNeverInventsAPath() {
        #expect(KanbanInspectorPresentation.workspaceLabel(kind: "worktree", path: "/a/b") == "worktree · /a/b")
        #expect(KanbanInspectorPresentation.workspaceLabel(kind: nil, path: "/a/b") == "/a/b")
        #expect(KanbanInspectorPresentation.workspaceLabel(kind: "scratch", path: nil) == "scratch")
        #expect(KanbanInspectorPresentation.workspaceLabel(kind: nil, path: nil) == nil)
        #expect(KanbanInspectorPresentation.shortPath("/Users/x/proj-tree/") == "proj-tree")
    }

    @MainActor @Test func kanbanHelpProbeSplitsIntoPerCommandResults() {
        let probe: [String: Any] = [
            "code": 0,
            "stdout": """
            @@KANBAN show 0 task_id --json @@END
            @@KANBAN archive 2 @@END
            @@KANBAN create 0 title --json @@END
            @@KANBAN create 0 title @@END
            @@KANBAN root 0 --board-extra @@END
            @@KANBAN unblock 0 task_id --reason
            """,
        ]
        let parsed = HermesCapabilityService.parseKanbanHelp(probe)
        #expect(parsed["show"]?["code"] as? Int == 0)
        #expect(parsed["show"]?["helpTokens"] as? Set<String> == ["task_id", "--json"])
        #expect(parsed["archive"] == nil)
        #expect(parsed["create"] == nil)
        #expect(parsed["root"] == nil)
        #expect(parsed["unblock"] == nil)
        #expect(parsed["comment"] == nil)
        #expect(HermesCapabilityService.parseKanbanHelp(["code": 1, "stdout": "@@KANBAN show 0"]).isEmpty)
    }
}
