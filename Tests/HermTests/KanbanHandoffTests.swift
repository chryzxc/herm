import Foundation
import Testing

@testable import Herm

@MainActor
struct KanbanHandoffTests {
    private let task = KanbanTaskSummary(
        id: "t_handoff", boardSlug: "fixture", title: "Fixture", status: "review", detail: nil,
        priority: nil, assignee: nil)
    private let head = "82d9702469d9533e916a8ee1b5f3763c59eb2f27"
    private let oldHead = "816e01c74d030f02f4fa979ae9dfe026da30d307"
    private let pr = "https://github.com/example/project/pull/24"

    @Test func usesTheSubmittedRunAndNeverPromotesWorkerProseToVerification() throws {
        let handoff = try #require(detail(status: "review").handoff)
        #expect(handoff.runID == 2)
        #expect(handoff.summary == "Focused tests passed; full flow not exercised.")
        #expect(handoff.head == head)
        #expect(handoff.reportedTestCount == 4)
        #expect(handoff.checksURL == nil)
    }

    @Test func linksOnlyRecordedPassingChecksForTheCompletionRunAndRevision() throws {
        let good = try #require(
            detail(status: "done", receipts: [receipt(head)], trailing: [["kind": "suspected_hallucinated_references"]])
                .handoff)
        #expect(good.checksURL?.absoluteString == "https://github.com/example/project/commit/\(head)/checks")
        for event in [
            receipt(oldHead), receipt(head, runID: 1), receipt(head, checkHead: oldHead),
            receipt(head, url: "https://other.example/example/project/pull/24"),
            receipt(head, succeeded: false),
        ] {
            let handoff = try #require(detail(status: "done", receipts: [event]).handoff)
            #expect(handoff.checksURL == nil)
        }
        let superseded = try #require(detail(status: "done", receipts: [receipt(head), receipt(oldHead)]).handoff)
        #expect(superseded.checksURL == nil)
    }

    @Test func onlyOffersLocalReviewForAReviewableSubmission() throws {
        let range = try #require(TaskReviewRange(base: oldHead, head: head))
        let review: [String: Any] = ["version": 1, "base_sha": oldHead, "head_sha": head]
        let unassigned = try #require(detail(status: "review", metadata: ["herm_review": review]).handoff)
        #expect(unassigned.reviewRange == range)
        #expect(unassigned.reviewProjectID == "project-fixture")
        let assigned = try #require(
            detail(status: "review", reviewer: "reviewer", metadata: ["herm_review": review]).handoff)
        #expect(assigned.head == head)
        #expect(assigned.reviewRange == nil)
        let conflicting = try #require(
            detail(status: "done", receipts: [receipt(head)], metadata: ["herm_review": review, "commit": oldHead])
                .handoff)
        #expect(conflicting.head == nil)
        #expect(conflicting.checksURL == nil)
    }

    @Test func doesNotBorrowAnEarlierHandoffAfterReworkOrManualApproval() throws {
        #expect(try detail(status: "review", trailing: [["kind": "changes_requested", "run_id": 2]]).handoff == nil)
        #expect(try detail(status: "review", extraRuns: [["id": 3, "status": "running"]]).handoff == nil)
        let approved = try #require(detail(status: "done", manualApproval: true).handoff)
        #expect(approved.runID == 3)
        #expect(approved.head == nil)
        #expect(approved.reportedTestCount == nil)
        #expect(approved.checksURL == nil)
    }

    @Test func rejectsWrongScopeAndMalformedRunIdentity() throws {
        #expect(try detail(status: "review", board: "other").handoff == nil)
        #expect(try detail(status: "review", taskID: "t_other").handoff == nil)
        #expect(try detail(status: "review", runID: true, eventRunID: 1).handoff == nil)
        #expect(try detail(status: "review", extraRuns: [["id": 2, "status": "review"]]).handoff == nil)
    }

    private func receipt(
        _ sha: String, runID: Int = 2, checkHead: String? = nil, url: String? = nil, succeeded: Bool = true
    ) -> [String: Any] {
        [
            "kind": "pr_acceptance", "run_id": runID,
            "payload": [
                "ok": succeeded, "classification": succeeded ? "success" : "failure", "head_sha": sha,
                "pr_url": url ?? pr,
                "checks": [["name": "Focused tests", "head_sha": checkHead ?? sha, "classification": "success"]],
            ],
        ]
    }

    // Canonical show envelope: ordered lifecycle events and their closed run rows.
    private func detail(
        status: String, receipts: [[String: Any]] = [], trailing: [[String: Any]] = [["kind": "commented"]],
        extraRuns: [[String: Any]] = [], manualApproval: Bool = false, board: String = "fixture",
        taskID: String = "t_handoff", runID: Any = 2, eventRunID: Int = 2, reviewer: String? = nil,
        metadata: [String: Any]? = nil
    ) throws -> KanbanTaskDetail {
        let review = status == "review" || manualApproval
        let outcome = review ? "review_requested" : "completed"
        var events: [[String: Any]] = [["kind": "claimed", "run_id": eventRunID]] + receipts
        events.append([
            "kind": outcome, "run_id": eventRunID,
            "payload": ["implementer": "forge", "reviewer": reviewer as Any? ?? NSNull()],
        ])
        var runs: [[String: Any]] = [
            [
                "id": runID, "profile": "forge", "status": review ? "review" : "done", "outcome": outcome,
                "summary": "Focused tests passed; full flow not exercised.", "started_at": 100, "ended_at": 110,
                "metadata": metadata ?? ["commit": head, "tests_run": 4],
            ]
        ]
        if manualApproval {
            events.append(["kind": "completed", "run_id": 3])
            runs.append([
                "id": 3, "status": "completed", "outcome": "completed", "started_at": 120, "ended_at": 120,
                "summary": "Review approved without additional evidence.",
            ])
        }
        let envelope: [String: Any] = [
            "board_slug": board,
            "task": [
                "id": taskID, "status": status, "completion_contract": pr, "project_id": "project-fixture",
                "workspace_path": "/fixture/worktree",
            ],
            "latest_summary": "Summary from another attempt",
            "events": events + trailing,
            "runs": runs + extraRuns,
        ]
        let data = try JSONSerialization.data(withJSONObject: envelope)
        return try #require(
            ControlCenterModel.parseKanbanTaskDetail(String(decoding: data, as: UTF8.self), fallback: task))
    }
}
