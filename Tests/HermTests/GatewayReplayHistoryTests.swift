import Testing

@testable import Herm

struct GatewayReplayHistoryTests {
    @Test func nativeProfilesKeepIndependentCursorsAndFenceStaleRecovery() throws {
        var history = ScopedGatewayReplayHistory()
        let first = ScopedGatewayReplayHistory.Origin(
            profileID: "first", instanceID: "owner", authorityEpoch: 3, parentGeneration: 1, generation: 1)
        let sibling = ScopedGatewayReplayHistory.Origin(
            profileID: "second", instanceID: "owner", authorityEpoch: 7, parentGeneration: 1, generation: 1)
        history.admit(first)
        history.admit(sibling)
        #expect(history.accept(4, sessionID: "same", origin: first, epoch: "first-epoch") == 0)
        #expect(history.accept(4, sessionID: "same", origin: sibling, epoch: "second-epoch") == 0)
        let recovery = try #require(history.checkpoint(sessionID: "same", origin: sibling))
        #expect(history.accept(6, sessionID: "same", origin: sibling, epoch: "second-epoch") == 4)
        let committedOld = history.commit(recovery, epoch: "second-epoch", sequence: 5)
        #expect(!committedOld)
        let fresh = try #require(history.checkpoint(sessionID: "same", origin: sibling))
        let committedFresh = history.commit(fresh, epoch: "second-epoch", sequence: 8)
        #expect(committedFresh)
        #expect(history.highest(sessionID: "same", origin: first) == 4)
        #expect(history.highest(sessionID: "same", origin: sibling) == 8)
        let stale = try #require(history.checkpoint(sessionID: "same", origin: sibling))
        let redial = ScopedGatewayReplayHistory.Origin(
            profileID: "second", instanceID: "owner", authorityEpoch: 8, parentGeneration: 1, generation: 2)
        history.admit(redial)
        history.admit(sibling)
        let committedStale = history.commit(stale, epoch: "second-epoch", sequence: 9)
        #expect(!committedStale)
        #expect(history.accept(9, sessionID: "same", origin: sibling, epoch: "second-epoch") == nil)
        #expect(history.accept(1, sessionID: "same", origin: redial, epoch: "new-epoch") == 0)
        history.retire(sibling)
        #expect(history.highest(sessionID: "same", origin: redial) == 1)
        history.retire(redial)
        history.admit(sibling)
        history.admit(redial)
        #expect(history.accept(2, sessionID: "same", origin: redial, epoch: "new-epoch") == nil)
    }

    @Test func keepsRecentAndProtectedSessionsAcrossAThousandInactiveSessions() {
        var history = GatewayReplayHistory()
        let protected: Set = ["selected", "working", "reconnecting"]
        for id in protected {
            let accepted = history.accept(9, for: id)
            #expect(accepted == 0)
        }
        for index in 0..<1_000 {
            let id = "inactive-\(index)"
            let accepted = history.accept(1, for: id)
            #expect(accepted == 0)
            history.trimInactive(isProtected: protected.contains)
        }
        #expect(history.count == GatewayReplayHistory.inactiveLimit + protected.count)
        #expect(history.highest(for: "inactive-0") == nil)
        #expect(history.highest(for: "inactive-999") == 1)
        for id in protected { #expect(history.highest(for: id) == 9) }
        history.trimInactive { _ in false }
        #expect(history.count == GatewayReplayHistory.inactiveLimit)
        #expect(history.highest(for: "reconnecting") == nil)
    }

    @Test func acceptsAReplayedGapOnceEvenAfterTheLiveWindowHasAdvanced() {
        var history = GatewayReplayHistory()
        for sequence in 1...1_500 where sequence != 200 && sequence != 1_490 {
            let accepted = history.accept(sequence, for: "live")
            #expect(accepted == sequence - ([201, 1_491].contains(sequence) ? 2 : 1))
        }
        let oldReplay = history.accept(200, for: "live")
        let recentReplay = history.accept(1_490, for: "live")
        let oldDuplicate = history.accept(200, for: "live")
        let recentDuplicate = history.accept(1_490, for: "live")
        #expect(oldReplay == 1_500)
        #expect(recentReplay == 1_500)
        #expect(oldDuplicate == nil)
        #expect(recentDuplicate == nil)
        #expect(history.highest(for: "live") == 1_500)

        let info = history.acceptSessionInfo(1_490, for: "live")
        let staleInfo = history.acceptSessionInfo(1_489, for: "live")
        let newInfo = history.acceptSessionInfo(1_500, for: "live")
        #expect(info)
        #expect(!staleInfo)
        #expect(newInfo)
    }

    @Test func remembersTheDelayedFrameThatTriggersCompaction() {
        var history = GatewayReplayHistory()
        for sequence in 1...1_025 where sequence != 200 {
            _ = history.accept(sequence, for: "live")
        }
        let delayed = history.accept(200, for: "live")
        let duplicate = history.accept(200, for: "live")
        #expect(delayed == 1_025)
        #expect(duplicate == nil)
    }
}
