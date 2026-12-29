import Foundation
import Testing

@testable import Herm

@MainActor
struct ConversationExecutionGroupTests {
    @Test func preservesTraceOrderAndBreaksAtActionableRows() {
        let segments = (0..<10).map { index in
            var call = ActiveToolCall(
                id: String(index), name: "read_file", input: "", context: "", startedAt: .now,
                isComplete: index != 8)
            if index == 2 { call.traceOutcome = "Failed" }
            if index == 6 { call.diffPreview = "+line" }
            return TurnActivitySegment(calls: [call], records: [])
        }
        let groups = ConversationExecutionGroup.make(segments, workerIDs: ["5"])
        let expected = [["0", "1"], ["2"], ["3", "4"], ["5"], ["6"], ["7"], ["8"], ["9"]]
        #expect(groups.map { $0.steps.map(\.id) } == expected)
        #expect(ConversationExecutionGroup.make([], workerIDs: []).isEmpty)
    }

    @Test func selectionPreservesExactUnicodeAndRejectsStaleRanges() {
        let text = "A🙂 B"
        #expect(TranscriptSelection.excerpt(text, range: NSRange(location: 1, length: 3)) == "🙂 ")
        let invalid = [
            NSRange(location: 1, length: 1), NSRange(location: 3, length: 1), NSRange(location: 4, length: 2),
        ]
        for range in invalid {
            #expect(TranscriptSelection.excerpt(text, range: range) == nil)
        }
    }
}
