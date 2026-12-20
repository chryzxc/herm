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

    @Test func readsListsAndProseInSourceOrder() {
        for request in ["1. Fetch notes\n2. Publish", "- Fetch notes\n- Publish", "Fetch notes then Publish"] {
            let plan = AutomationWorkflow.instructionPlan(request)
            #expect(plan?.actions == ["Fetch notes", "Publish"])
            #expect(plan?.fromInstructions == true)
        }
    }

    @Test func readsOnlyExplicitTerminalBranches() {
        let plan = AutomationWorkflow.instructionPlan("Read files. If empty, stop. Otherwise save.")
        #expect(plan?.actions == ["Read files"])
        #expect(plan?.condition == "If empty")
        #expect(plan?.yes == "stop")
        #expect(plan?.no == "save.")
        for request in [
            "If empty, stop. Save.", "If empty, stop. Otherwise save. Notify me.", "Run this:\n```\na; b\n```",
        ] {
            #expect(AutomationWorkflow.instructionPlan(request)?.actions == [request])
        }
        #expect(AutomationWorkflow.instructionPlan("  \n") == nil)
    }

    @Test func longRequestsKeepInstructionsBeyondModelLimit() async {
        let first = String(repeating: "a", count: 6001)
        let plan = await AutomationWorkflow.interpret("1. " + first + "\n2. Archive")
        #expect(plan?.actions == [first, "Archive"])
        #expect(plan?.fromInstructions == true)
    }
}
