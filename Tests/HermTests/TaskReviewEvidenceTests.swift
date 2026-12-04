import Foundation
import Testing

@testable import Herm

struct TaskReviewEvidenceTests {
    private let identity = KanbanTaskIdentity(boardSlug: "review-fixture", taskID: "t_fixture")
    private let base = "816e01c74d030f02f4fa979ae9dfe026da30d307"
    private let head = "82d9702469d9533e916a8ee1b5f3763c59eb2f27"

    /// Shape captured from Hermes `kanban show --json` after a real isolated request.
    private func fixture(reviewer: String = "null", claimed: Bool = true, after: String = "") -> Data {
        let claim = claimed ? #"{"kind":"claimed","run_id":2,"created_at":1795582043},"# : ""
        let json = """
            {
              "task": {"id":"t_fixture", "status":"review", "project_id":"p_fixture",
                       "workspace_path":"/fixture/repo", "session_id":"creator-not-worker"},
              "events": [\(claim)
                {"kind":"review_requested", "run_id":2, "created_at":1795582045,
                 "payload":{"implementer":"forge", "reviewer":\(reviewer)}}\(after)],
              "runs": [{"id":2, "profile":"forge", "status":"review", "outcome":"review_requested",
                        "started_at":1795582043, "ended_at":1795582045,
                        "metadata":{"worker_session_id":"worker-not-creator", "herm_review":{
                            "version":1, "base_sha":"\(base)", "head_sha":"\(head)"}}}]
            }
            """
        return Data(json.utf8)
    }

    @Test func bindsTheExactClosedRunWithoutCallingUnassignedAHumanRequest() throws {
        let request = try #require(TaskReviewEvidence.parse(fixture(), task: identity))
        #expect(request.runID == 2)
        #expect(request.implementer == "forge")
        #expect(request.workerSessionCandidate == "worker-not-creator")
        #expect(request.range == TaskReviewRange(base: base, head: head))
        #expect(request.identity == identity)
    }

    @Test func rejectsAssignedReviewersSynthesizedRunsAndLaterWork() {
        let inputs = [
            fixture(reviewer: "\"sentry\""),
            fixture(claimed: false),
            fixture(after: #",{"kind":"changes_requested","run_id":3,"created_at":1795582045}"#),
            fixture(after: #",{"kind":"claimed","run_id":3,"created_at":1795582045}"#),
        ]
        for data in inputs { #expect(TaskReviewEvidence.parse(data, task: identity) == nil) }
    }

    @Test func rejectsWrongTaskBoardInvalidRunAndMalformedRevision() {
        let raw = String(decoding: fixture(), as: UTF8.self)
        let broken = [
            raw.replacingOccurrences(of: "\"id\":\"t_fixture\"", with: "\"id\":\"t_another\""),
            raw.replacingOccurrences(of: "\"status\":\"review\"", with: "\"status\":\"ready\""),
            raw.replacingOccurrences(of: "\"id\":2", with: "\"id\":999"),
            raw.replacingOccurrences(of: "\"run_id\":2", with: "\"run_id\":true"),
            raw.replacingOccurrences(of: "\"reviewer\":null", with: "\"other\":null"),
            raw.replacingOccurrences(
                of: "\"id\":\"t_fixture\"", with: "\"id\":\"t_fixture\",\"board_slug\":\"elsewhere\""),
            raw.replacingOccurrences(of: base, with: "HEAD"),
        ]
        for input in broken { #expect(TaskReviewEvidence.parse(Data(input.utf8), task: identity) == nil) }
        #expect(TaskReviewEvidence.parse(fixture(), task: .init(boardSlug: nil, taskID: identity.taskID)) == nil)
    }
}
