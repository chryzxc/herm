import Testing

@testable import Herm

struct KanbanInspectorPresentationTests {
    @Test func blockedWorkOffersUnblockFirst() {
        #expect(KanbanInspectorPresentation.nextStep(lane: .blocked, hasAssignee: true) == .unblock)
        #expect(KanbanInspectorPresentation.statusActions(for: .blocked) == [.unblock, .archive])
    }

    @Test func waitingWorkWithoutAnOwnerOffersAssign() {
        #expect(KanbanInspectorPresentation.nextStep(lane: .ready, hasAssignee: false) == .assign)
        #expect(KanbanInspectorPresentation.nextStep(lane: .ready, hasAssignee: true) == nil)
        #expect(KanbanInspectorPresentation.nextStep(lane: .done, hasAssignee: false) == nil)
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
