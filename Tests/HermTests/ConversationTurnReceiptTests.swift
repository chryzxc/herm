import Foundation
import Testing

@testable import Herm

@MainActor
struct ConversationTurnReceiptTests {
    @Test func absentDataLeavesNoDisclosure() {
        let message = ChatMessage(role: .hermes, text: "Answer")
        #expect(ConversationTurnReceipt(message, changes: []).facts.isEmpty)
    }

    @Test func preservesZeroSkipsThinkingAndUsesReportedFile() {
        let thought = ActiveToolCall(
            id: "thinking", name: ActiveToolCall.thinkingName, input: "", context: "", startedAt: Date(),
            result: nil, isComplete: true)
        let message = ChatMessage(role: .hermes, text: "Answer", modelName: "local", tokenCount: 0, activity: [thought])
        let receipt = ConversationTurnReceipt(message, changes: [.init(path: "App.swift", previews: [])])
        #expect(receipt.facts.map(\.value) == ["local", "App.swift", "0 tokens"])
    }
}
