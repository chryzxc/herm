import Testing

@testable import Herm

struct WorkflowStudioTests {
    @Test func portsKeepIdentityAndReorderTheActualRequest() {
        let first = StudioStep(kind: .instruction, text: "Compare")
        let last = StudioStep(kind: .instruction, text: "Read")
        var flow = StudioFlow(steps: [first, last])
        flow.move(last.id, after: nil)
        #expect(flow.request("Start") == "Start\n\nRead\n\nCompare")
        flow.move(last.id, after: first.id)
        flow.move(first.id, after: first.id)
        #expect(flow.steps.map(\.id) == [first.id, last.id])
        let branch = StudioStep(kind: .condition, text: "Closed", alternate: "Notify the editor")
        flow.insert(branch, after: first.id)
        #expect(flow.steps.map(\.id) == [first.id, branch.id, last.id])
        #expect(flow.request("Start") == nil)
        let outline = flow.outline(trigger: "Daily", prompt: "Start", destination: "Local")
        #expect(outline.contains("Otherwise: Notify the editor"))
        flow.steps.removeAll { $0.id == branch.id }
        flow.move(first.id, after: branch.id)
        #expect(flow.request("Start") == "Start\n\nCompare\n\nRead")
    }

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
