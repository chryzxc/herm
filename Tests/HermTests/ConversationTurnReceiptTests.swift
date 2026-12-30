import Foundation
import Testing

@testable import Herm

@MainActor
struct ConversationTurnReceiptTests {
    @Test func absentDataLeavesNoDisclosure() {
        let message = ChatMessage(role: .hermes, text: "Answer")
        #expect(ConversationTurnReceipt(message, changes: []).facts.isEmpty)
    }

    @Test func metadataAndToolStepsDoNotRepeatBelowTheReply() {
        let receipt = ConversationTurnReceipt(duration: "44.4s", tools: ["execute_code", "read_file"], tokens: 0)
        #expect(!receipt.showsSummary)
        #expect(ConversationTurnReceipt(tests: "Passed").showsSummary)
    }

    @Test func preservesZeroSkipsThinkingAndUsesReportedFile() {
        let thought = ActiveToolCall(
            id: "thinking", name: ActiveToolCall.thinkingName, input: "", context: "", startedAt: Date(),
            result: nil, isComplete: true)
        let message = ChatMessage(role: .hermes, text: "Answer", modelName: "local", tokenCount: 0, activity: [thought])
        let receipt = ConversationTurnReceipt(message, changes: [.init(path: "App.swift", previews: [])])
        #expect(receipt.showsSummary)
        #expect(receipt.facts.map(\.value) == ["local", "App.swift", "0 tokens"])
    }
}
