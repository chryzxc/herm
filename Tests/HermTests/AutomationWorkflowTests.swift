import Testing

@testable import Herm

struct AutomationWorkflowTests {
    @Test func branchesRequireSourceEvidenceAndBothPaths() {
        let source = "Collect data. If empty, stop. Otherwise publish."
        let plan = AutomationWorkflow(actions: ["Collect data"], condition: "If empty", yes: "stop", no: "publish")
        #expect(plan.isGrounded(in: source))
        #expect(!plan.isGrounded(in: "Collect data. If empty, stop."))
        #expect(!AutomationWorkflow(actions: [], condition: "If empty", yes: "stop", no: "").isGrounded(in: source))
    }

    @Test func avoidsDrawingConditionalStepsTwice() {
        let source = "Read files. If empty, stop. Otherwise save."
        let draft = AutomationWorkflow(
            actions: ["Read files", "If empty", "stop", "Otherwise save"], condition: "If empty", yes: "stop",
            no: "save")
        #expect(draft.validated(in: source)?.actions == ["Read files"])
        #expect(draft.validated(in: "Read files. If empty, stop.") == nil)
    }

    @Test func rejectsInventedRepeatedOrEmptySteps() {
        for steps in [["Send mail"], ["Collect", "Collect"], [" "], []] {
            #expect(!AutomationWorkflow(actions: steps).isGrounded(in: "Collect data"))
        }
        #expect(AutomationWorkflow(actions: ["Collect", "Publish"]).isGrounded(in: "Collect then Publish"))
    }
}
