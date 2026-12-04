import CoreFoundation
import Foundation

/// Read-only evidence from one Hermes run. Worker reports are not check results.
struct KanbanHandoff: Equatable {
    let runID: Int64
    let summary: String?
    let head: String?
    let reviewRange: TaskReviewRange?
    let reviewProjectID: String?
    let reportedTestCount: Int64?
    let checksURL: URL?

    static func parse(task: [String: Any], history: [String: Any], identity: KanbanTaskIdentity) -> Self? {
        guard let board = identity.boardSlug, !board.isEmpty, task["id"] as? String == identity.taskID,
            [task, history].allSatisfy({ matches($0["board_slug"], board) && matches($0["board"], board) }),
            let status = task["status"] as? String, ["review", "done"].contains(status),
            let events = history["events"] as? [[String: Any]],
            let runs = history["runs"] as? [[String: Any]],
            let index = events.lastIndex(where: { !isNonTransition($0["kind"] as? String) })
        else { return nil }
        let outcome = status == "review" ? "review_requested" : "completed"
        let event = events[index]
        guard event["kind"] as? String == outcome, matchesScope(event, identity: identity, board: board),
            let id = integer(event["run_id"]), id > 0,
            let run = matchingRun(runs, id: id), matchesScope(run, identity: identity, board: board),
            run["outcome"] as? String == outcome,
            let runStatus = run["status"] as? String, runStatus == status || runStatus == outcome,
            let started = integer(run["started_at"]), let ended = integer(run["ended_at"]), ended >= started
        else { return nil }
        let metadata = run["metadata"] as? [String: Any] ?? [:]
        let commit = (metadata["commit"] as? String).flatMap { TaskReviewRange.isCommitID($0) ? $0 : nil }
        let range = reviewRange(metadata)
        let head: String? = if let range, let commit, range.head != commit { nil } else { range?.head ?? commit }
        let review: TaskReviewEvidence? =
            if status == "review", let range, range.head == head {
                TaskReviewEvidence.parse(["task": task, "events": events, "runs": runs], task: identity)
            } else { nil }
        let tests = integer(metadata["tests_run"]).flatMap { $0 >= 0 ? $0 : nil }
        let summary = (run["summary"] as? String).map { HermesDiagnosticsService.safeSummary(String($0.prefix(4_000))) }
        // The completion transaction records acceptance immediately before the completed event.
        // Never scan back to an earlier successful receipt if the latest one is unusable.
        let checks =
            status == "done" && index > 0
            ? checksURL(event: events[index - 1], task: task, identity: identity, board: board, runID: id, head: head)
            : nil
        return Self(
            runID: id, summary: summary.flatMap { $0.isEmpty ? nil : $0 }, head: head,
            reviewRange: review?.range, reviewProjectID: review?.projectID, reportedTestCount: tests, checksURL: checks)
    }

    private static func matchingRun(_ runs: [[String: Any]], id: Int64) -> [String: Any]? {
        let ids = runs.compactMap { integer($0["id"]) }
        guard ids.count == runs.count, ids.max() == id, ids.filter({ $0 == id }).count == 1,
            let index = ids.firstIndex(of: id)
        else { return nil }
        return runs[index]
    }

    private static func reviewRange(_ metadata: [String: Any]) -> TaskReviewRange? {
        guard let review = metadata["herm_review"] as? [String: Any], integer(review["version"]) == 1,
            let base = review["base_sha"] as? String, let head = review["head_sha"] as? String
        else { return nil }
        return TaskReviewRange(base: base, head: head)
    }

    private static func checksURL(
        event: [String: Any], task: [String: Any], identity: KanbanTaskIdentity, board: String, runID: Int64,
        head: String?
    ) -> URL? {
        guard let head, event["kind"] as? String == "pr_acceptance", integer(event["run_id"]) == runID,
            matchesScope(event, identity: identity, board: board), let receipt = event["payload"] as? [String: Any],
            let ok = receipt["ok"] as? NSNumber, CFGetTypeID(ok) == CFBooleanGetTypeID(), ok.boolValue,
            receipt["classification"] as? String == "success", receipt["head_sha"] as? String == head,
            let checks = receipt["checks"] as? [[String: Any]], !checks.isEmpty,
            checks.allSatisfy({ $0["classification"] as? String == "success" && $0["head_sha"] as? String == head }),
            let pr = task["completion_contract"] as? String, receipt["pr_url"] as? String == pr,
            pr.range(
                of: #"\Ahttps://github\.com/[A-Za-z0-9_-]+/(?!\.{1,2}/)[A-Za-z0-9_.-]+/pull/[1-9][0-9]*\z"#,
                options: .regularExpression) != nil,
            let separator = pr.range(of: "/pull/", options: .backwards)
        else { return nil }
        return URL(string: "\(pr[..<separator.lowerBound])/commit/\(head)/checks")
    }

    private static func isNonTransition(_ kind: String?) -> Bool {
        switch kind {
        case "commented", "linked", "unlinked", "assigned", "pr_acceptance", "suspected_hallucinated_references": true
        default: false
        }
    }

    private static func matchesScope(_ row: [String: Any], identity: KanbanTaskIdentity, board: String) -> Bool {
        matches(row["task_id"], identity.taskID) && matches(row["board_slug"], board) && matches(row["board"], board)
    }

    private static func matches(_ value: Any?, _ expected: String) -> Bool {
        value == nil || value as? String == expected
    }

    private static func integer(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int64(number.stringValue)
    }
}
