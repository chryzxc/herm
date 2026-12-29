import Foundation

/// The owner supplies newest-first history. Never sort missing timestamps or infer a replacement selection.
struct AutomationRunTrace {
    let runs: [CronRunSummary]
    let selected: CronRunSummary?
    let failures: [CronRunSummary]
    let succeeded: Int
    var other: Int { runs.count - failures.count - succeeded }

    init(runs: [CronRunSummary], selectedID: String?) {
        self.runs = runs
        selected = runs.first { $0.id == selectedID }
        failures = runs.filter { AutomationWorkspaceRowPresentation.result(for: $0) == .failed }
        succeeded = runs.count { AutomationWorkspaceRowPresentation.result(for: $0) == .succeeded }
    }

    var nextFailure: CronRunSummary? {
        guard let index = failures.firstIndex(where: { $0.id == selected?.id }) else { return failures.first }
        guard failures.count > 1 else { return nil }
        return failures[(index + 1) % failures.count]
    }
}

enum AutomationRunEvidence: String, Identifiable {
    case started = "Started"
    case status = "Reported status"
    case error = "Run error"

    var id: Self { self }

    static func fields(for run: CronRunSummary) -> [Self] {
        run.error?.isEmpty == false ? [.started, .status, .error] : [.started, .status]
    }
}
