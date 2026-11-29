import Testing

@testable import Herm

struct GatewayReplayHistoryTests {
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
