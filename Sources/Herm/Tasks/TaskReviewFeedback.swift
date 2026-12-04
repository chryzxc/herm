import Foundation

@MainActor
enum TaskReviewFeedback {
    static func verifiedSession(row: [String: Any], evidence: TaskReviewEvidence) -> HermesSession? {
        guard let id = evidence.workerSessionCandidate, row["id"] as? String == id,
            row["profile"] as? String == evidence.implementer,
            let cwd = row["cwd"] as? String, cwd.hasPrefix("/"),
            canonical(cwd) == canonical(evidence.workspacePath)
        else { return nil }
        return DockModel.parseSession(row, profileID: evidence.implementer)
    }

    static func open(
        _ route: TaskReviewRoute, staging feedback: String?, model: DockModel, control: ControlCenterModel
    ) async -> String? {
        // Worker-writable metadata is not a server-authoritative run/session association.
        return nil
    }

    private static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }
}
