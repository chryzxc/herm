import Testing

@testable import Herm

struct MixedAgentRunsTests {
    @MainActor @Test func interleavedRunsShareLiveWorkOnlyWithinTheirGateway() {
        let groupings = MixedAgentGroupings()
        let first = groupings.work(for: "local:")
        #expect(first !== groupings.work(for: "remote:"))
        #expect(first === groupings.work(for: "local:"))
    }

    @Test func splitsConsecutiveGatewaysAndLeadsEachOnce() {
        let runs = MixedAgentRuns.split(
            [("a:", "bot:1"), ("a:", "bot:2"), ("b:", "room:x"), ("a:", "folder:f")], prefixes: ["a:", "b:", "c:"])
        #expect(runs.map(\.prefix) == ["a:", "b:", "a:", "c:"])
        #expect(runs.map(\.ids) == [["bot:1", "bot:2"], ["room:x"], ["folder:f"], []])
        #expect(runs.map(\.isLead) == [true, true, false, true])
    }
}
