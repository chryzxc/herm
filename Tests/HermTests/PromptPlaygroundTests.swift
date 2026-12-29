import Foundation
import Testing

@testable import Herm

struct PromptPlaygroundTests {
    @Test func onlyAdjacentTextTurnsArePaired() {
        let user = ChatMessage(role: .user, text: "Compare")
        let answer = ChatMessage(role: .hermes, text: "Result", modelName: "A")
        let error = ChatMessage(role: .hermes, text: "Failed", isError: true)
        let handoff = ChatMessage(role: .hermes, text: "Reply", isBotHandoffReply: true)
        #expect(PromptRun.recorded([user, error, answer, user, handoff]).isEmpty)
        #expect(PromptRun.recorded([user, answer]).map(\.id) == [answer.id])
    }

    @Test func contextCanReplaceASlotOrAppend() {
        let template = PromptTemplateText(id: UUID(), name: "Outline", text: "Outline {{context}}")
        #expect(template.preview(context: "Route") == "Outline Route")
        let plain = PromptTemplateText(id: UUID(), name: "Outline", text: "Outline")
        #expect(plain.preview(context: "Route") == "Outline\n\nRoute")
    }

    @Test func compareByExactTextAndRecordedModel() {
        let first = PromptRun(id: UUID(), model: "A", input: "Ask", output: "First")
        let second = PromptRun(id: UUID(), model: "B", input: "Ask again", output: "Second")
        let runs = [first, second]
        #expect(PromptRun.matches(runs, input: "Ask", model: "").map(\.id) == [first.id])
        #expect(PromptRun.matches(runs, input: "Ask", model: "B").isEmpty)
        #expect(PromptRun.matches(runs, input: nil, model: "B").map(\.id) == [second.id])
    }
}
