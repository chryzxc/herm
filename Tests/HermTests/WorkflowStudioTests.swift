import Testing

@testable import Herm

struct WorkflowStudioTests {
    @Test func unsupportedStepsNeverBecomeInstructions() {
        for kind in [StudioStep.Kind.approval, .condition, .parallel] {
            let flow = StudioFlow(steps: [StudioStep(kind: kind, text: "Review")])
            #expect(flow.request("Inspect") == nil)
            #expect(flow.outline(trigger: "Daily", prompt: "Inspect", destination: "Local").contains("Review"))
        }
    }

    @Test func instructionsPreserveOrderAndRejectBlankSteps() {
        var flow = StudioFlow()
        #expect(flow.request("Read") == "Read")
        flow.steps.append(StudioStep(kind: .instruction, text: "Write"))
        #expect(flow.request("Read") == "Read\n\nWrite")
        flow.steps.append(StudioStep(kind: .instruction, text: " \n"))
        #expect(flow.request("Read") == nil)
    }
}
