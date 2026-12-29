import Foundation
import Testing

@testable import Herm

@MainActor
struct ConversationTimeMachineTests {
    @Test func playheadClampsToTheVisiblePageAndReachesTheLastMessage() {
        let page = ConversationPlayhead.page(position: 11, count: 12, columns: 5)
        #expect(page == 10..<12)
        #expect(ConversationPlayhead.index(x: -10, width: 300, range: page) == 10)
        #expect(ConversationPlayhead.index(x: 150, width: 300, range: page) == 11)
        #expect(ConversationPlayhead.index(x: 400, width: 300, range: page) == 11)
        #expect(ConversationPlayhead.index(x: 0, width: 0, range: 0..<1) == 0)
    }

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

    @Test func clipPrioritizesFailureAndLeavesFullEvidenceInTheInspector() {
        let moment = ConversationMoment(
            chat: "Review", files: ["Sources/Export.swift"],
            steps: [.init(name: "test", outcome: "Failed", failed: true), .init(name: "read", outcome: nil)])
        #expect(moment.clip(for: .tools) == "test")
        #expect(moment.text(for: .tools) == "test · Failed\nread")
        #expect(moment.clip(for: .files) == "Export.swift")
        #expect(moment.text(for: .files) == "Sources/Export.swift")
        #expect(moment.clip(for: .outputs).isEmpty)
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
