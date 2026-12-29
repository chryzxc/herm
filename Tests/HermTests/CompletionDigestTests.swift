import Testing

@testable import Herm

@MainActor struct CompletionDigestTests {
    @Test func laterKeepsTheOriginalNoticeAndIgnoresReplacements() {
        let coordinator = HermInterruptionCoordinator()
        let first = HermNotice(kind: .quota, source: .quota, profileID: nil, sourceID: "provider", eventID: "one")
        let second = HermNotice(kind: .completion, source: .routine, profileID: nil, sourceID: "job", eventID: "two")
        coordinator.presentedUpdate(first)
        coordinator.presentedUpdate(second)
        coordinator.deferUpdate(first)
        #expect(coordinator.entries.isEmpty)
        coordinator.deferUpdate(second)
        #expect(coordinator.entries == [second])
    }

    @Test func isolatesEventsAndDoesNotDeferApprovals() {
        let coordinator = HermInterruptionCoordinator()
        coordinator.toggleCompletionDigest()
        for gateway in ["one", "two"] {
            for source in ["session", "alias"] {
                let event = HermNotice(
                    kind: .completion, source: .session, profileID: nil, sourceID: source,
                    eventID: "run", gatewayID: gateway)
                #expect(!coordinator.admit(event, channel: .notch))
            }
        }
        #expect(coordinator.entries.map(\.gatewayID) == ["one", "two"])
        let approval = HermNotice(
            kind: .approval, source: .session, profileID: nil, sourceID: "session", eventID: "run")
        #expect(coordinator.admit(approval, channel: .system))
    }
}
