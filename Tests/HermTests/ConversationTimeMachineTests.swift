import Foundation
import Testing

@testable import Herm

@MainActor
struct ConversationTimeMachineTests {
    @Test func momentsAreScopedToLoadedFinishedRows() {
        let ask = ChatMessage(role: .user, text: "Check the layout")
        let live = ChatMessage(role: .hermes, text: "Working")
        let history = ConversationHistoryReview(
            owner: "session", messages: [ask, live], streamingID: live.id)
        #expect(history.frames.map(\.id) == [ask.id])
        let moment = history.frames[0].read()
        #expect(moment.chat == "Check the layout")
        #expect(moment.outputs.isEmpty && moment.steps.isEmpty && moment.files.isEmpty)
    }

    @Test func failureUsesOnlyPriorReportedEdgesAndNeverIncludesRiskyOutput() {
        var call = ActiveToolCall(
            id: "a", name: "delegate_task", input: "", context: "", startedAt: Date(), isComplete: true)
        call.startedSubagentIDs = ["child"]
        var failed = ActiveToolCall(
            id: "b", name: "terminal", input: "", context: "", startedAt: Date(), result: "raw output",
            isComplete: true, agentID: "child")
        failed.traceOutcome = "Failed"
        failed.outputRisk = ToolOutputRisk(payload: ["risk": "high"])
        failed.resultNote = "restricted output"
        let message = ChatMessage(role: .hermes, text: "Stopped", activity: [call, failed])
        let moment = ConversationHistoryReview(owner: "s", messages: [message], streamingID: nil).frames[0].read()
        #expect(moment.steps[1].failed)
        #expect(moment.steps[1].reason == nil)
        #expect(moment.launch(before: 1) == 0)
        #expect(moment.launch(before: 0) == nil)
    }
}
