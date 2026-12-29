import Testing

@testable import Herm

@MainActor
struct AutomationRunTraceTests {
    private func run(_ id: String, _ status: String, error: String? = nil) -> CronRunSummary {
        CronRunSummary(id: id, status: status, jobID: "daily", source: nil, claimedAt: nil, error: error)
    }

    @Test func keepsFeedOrderAndFindsOlderFailuresOutsideRecentStrip() {
        let recent = (1...21).map { run(String($0), "ok") }
        let runs = [run("new", "failed")] + recent + [run("old", "finished", error: "Timeout")]
        let trace = AutomationRunTrace(runs: runs, selectedID: "new")
        #expect(trace.selected?.id == "new")
        #expect(trace.failures.map(\.id) == ["new", "old"])
        #expect(trace.nextFailure?.id == "old")
        #expect(AutomationRunTrace(runs: runs, selectedID: "old").nextFailure?.id == "new")
        #expect(AutomationRunTrace(runs: runs, selectedID: nil).nextFailure?.id == "new")
    }

    @Test func refreshNeverSubstitutesTheNewestRun() {
        let current = run("same", "failed", error: "Read failed")
        let runs = [run("new", "running"), current]
        #expect(AutomationRunTrace(runs: runs, selectedID: "same").selected == current)
        #expect(AutomationRunTrace(runs: runs, selectedID: "gone").selected == nil)
        #expect(AutomationRunTrace(runs: runs, selectedID: "same").nextFailure == nil)
        #expect(AutomationRunTrace(runs: [], selectedID: nil).nextFailure == nil)
    }

    @Test func keepsMissingEvidenceDistinctFromSuccess() {
        let runs = [run("a", "finished"), run("b", "claimed"), run("c", "completed")]
        let trace = AutomationRunTrace(runs: runs, selectedID: nil)
        #expect(trace.succeeded == 1)
        #expect(trace.other == 2)
        #expect(trace.nextFailure == nil)
        #expect(AutomationRunEvidence.fields(for: runs[0]) == [.started, .status])
        #expect(AutomationRunEvidence.fields(for: run("d", "failed", error: "Timeout")) == [.started, .status, .error])
    }
}
