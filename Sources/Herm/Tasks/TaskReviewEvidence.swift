import CoreFoundation
import Foundation

struct TaskReviewRange: Equatable, Sendable {
    let base: String
    let head: String

    init?(base: String, head: String) {
        guard Self.isCommitID(base), Self.isCommitID(head), base != head else { return nil }
        self.base = base
        self.head = head
    }

    static func isCommitID(_ value: String) -> Bool {
        value.utf8.count == 40 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

/// A worker's submitted range, not a review assignment. In Hermes, a null
/// reviewer can still let the dispatcher send the task to a Bot.
struct TaskReviewEvidence: Equatable {
    let identity: KanbanTaskIdentity
    let runID: Int64
    let implementer: String
    let workerSessionCandidate: String?
    let projectID: String
    let workspacePath: String
    let range: TaskReviewRange

    static func parse(_ data: Data, task identity: KanbanTaskIdentity) -> Self? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return parse(root, task: identity)
    }

    /// Only a fresh read from an explicitly scoped board may supply this input.
    /// Do not take fallback IDs, assignee or session from the task summary.
    static func parse(_ root: [String: Any], task identity: KanbanTaskIdentity) -> Self? {
        guard let board = identity.boardSlug, !board.isEmpty,
            let task = root["task"] as? [String: Any],
            task["id"] as? String == identity.taskID, task["status"] as? String == "review",
            matches(root["board_slug"], board), matches(task["board_slug"], board),
            let project = text(task["project_id"]),
            let workspace = text(task["workspace_path"], limit: 4096), workspace.hasPrefix("/"),
            let events = root["events"] as? [[String: Any]],
            let runs = root["runs"] as? [[String: Any]],
            let submission = self.submission(events, runs: runs, taskID: identity.taskID, board: board),
            let metadata = submission.run["metadata"] as? [String: Any],
            let review = metadata["herm_review"] as? [String: Any],
            integer(review["version"]) == 1,
            let base = review["base_sha"] as? String, let head = review["head_sha"] as? String,
            let range = TaskReviewRange(base: base, head: head)
        else { return nil }
        return Self(
            identity: identity, runID: submission.id, implementer: submission.implementer,
            workerSessionCandidate: text(metadata["worker_session_id"]),
            projectID: project, workspacePath: workspace, range: range)
    }

    private static func submission(
        _ events: [[String: Any]], runs: [[String: Any]], taskID: String, board: String
    ) -> (id: Int64, implementer: String, run: [String: Any])? {
        guard let index = events.lastIndex(where: { $0["kind"] as? String == "review_requested" }),
            // Hermes ships chronological events (ID breaks timestamp ties).
            // Ignore only known non-transitions after this request.
            events.suffix(from: index + 1).allSatisfy({ $0["kind"] as? String == "commented" }),
            let id = integer(events[index]["run_id"]), id > 0,
            matches(events[index]["task_id"], taskID),
            let payload = events[index]["payload"] as? [String: Any], payload["reviewer"] is NSNull,
            let implementer = text(payload["implementer"]),
            events.prefix(index).contains(where: {
                $0["kind"] as? String == "claimed" && integer($0["run_id"]) == id && matches($0["task_id"], taskID)
            })
        else { return nil }
        let candidates = runs.filter { integer($0["id"]) == id }
        guard candidates.count == 1, let run = candidates.first,
            matches(run["task_id"], taskID), matches(run["board_slug"], board),
            run["profile"] as? String == implementer, run["status"] as? String == "review",
            run["outcome"] as? String == "review_requested",
            let started = integer(run["started_at"]), let ended = integer(run["ended_at"]), ended >= started,
            // A later reviewer/worker needs a new receipt even if the task is still in the review lane.
            runs.allSatisfy({ row in integer(row["id"]).map { $0 <= id } == true })
        else { return nil }
        return (id, implementer, run)
    }

    private static func matches(_ value: Any?, _ expected: String) -> Bool {
        value == nil || value as? String == expected
    }

    private static func integer(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int64(number.stringValue)
    }

    private static func text(_ value: Any?, limit: Int = 256) -> String? {
        guard let value = value as? String, !value.isEmpty, value.utf8.count <= limit,
            value == value.trimmingCharacters(in: .whitespacesAndNewlines),
            value.rangeOfCharacter(from: .controlCharacters) == nil
        else { return nil }
        return value
    }
}
