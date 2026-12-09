import Testing

@testable import Herm

struct OfficeBotReactionTests {
    @Test func reactsOnlyToReportedStatusChanges() {
        #expect(OfficeBotReaction.forTransition(from: nil, to: .working) == nil)
        #expect(OfficeBotReaction.forTransition(from: .working, to: .working) == nil)
        #expect(OfficeBotReaction.forTransition(from: .working, to: .stale) == nil)
        #expect(OfficeBotReaction.forTransition(from: .stale, to: .blocked) == nil)
        #expect(OfficeBotReaction.forTransition(from: .idle, to: .queued) == nil)
    }

    @Test func mapsTransitionsToReactions() {
        #expect(OfficeBotReaction.forTransition(from: .working, to: .blocked) == .alert)
        #expect(OfficeBotReaction.forTransition(from: .queued, to: .blocked) == .alert)
        #expect(OfficeBotReaction.forTransition(from: .working, to: .idle) == .celebrate)
        #expect(OfficeBotReaction.forTransition(from: .working, to: .reviewing) == .celebrate)
        #expect(OfficeBotReaction.forTransition(from: .reviewing, to: .idle) == .celebrate)
        #expect(OfficeBotReaction.forTransition(from: .blocked, to: .working) == .nod)
        #expect(OfficeBotReaction.forTransition(from: .idle, to: .working) == .nod)
    }

    @Test func blockedEyesOpenWidestAndStaleDimmest() {
        let all: [OfficeAgentStatus] = [.blocked, .working, .reviewing, .queued, .idle, .stale]
        #expect(all.map(\.eyeOpenness).max() == OfficeAgentStatus.blocked.eyeOpenness)
        #expect(all.map(\.eyeOpenness).min() == OfficeAgentStatus.stale.eyeOpenness)
    }
}
