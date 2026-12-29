import Foundation
import Testing

@testable import Herm

@MainActor
struct SidebarDigestInteractionTests {
    @Test func keyboardMovesRespectVisibleOrderAndBoundaries() {
        typealias Move = SidebarMoveCommands<SessionRailSection>
        let order: [SessionRailSection] = [.unread, .archived]
        #expect(Move.neighbor(of: .unread, in: order, down: true) == .archived)
        #expect(Move.neighbor(of: .archived, in: order, down: false) == .unread)
        #expect(Move.neighbor(of: .unread, in: order, down: false) == nil)
        #expect(Move.neighbor(of: .archived, in: order, down: true) == nil)
        #expect(Move.neighbor(of: .running, in: order, down: true) == nil)
    }

    @Test func dragMarkerIsClearedOnRemountAndGapHasStableTarget() {
        let rows = SidebarDropRows<String>()
        let first = SidebarDropRows<String>.Row()
        let second = SidebarDropRows<String>.Row()
        let frame = CGRect(x: 0, y: 0, width: 120, height: 44)
        rows.report(first, id: "a", frame: frame)
        rows.mark("a", after: true)
        rows.remove(first, id: "a")
        rows.report(first, id: "a", frame: frame)
        #expect(first.after == nil)
        rows.report(second, id: "b", frame: frame.offsetBy(dx: 0, dy: 48))
        #expect(rows.hit(46)?.id == "b")
    }

    @Test func removingSavedReferenceDoesNotAcknowledgeLiveNoticeOrNewArrival() {
        let policy = HermInterruptionCoordinator()
        policy.start(minutes: nil)
        let first = HermNotice(
            kind: .completion, source: .session, profileID: "author", sourceID: "notes", eventID: "one")
        let next = HermNotice(
            kind: .completion, source: .session, profileID: "author", sourceID: "notes", eventID: "two")
        policy.recordCompletion(first)
        policy.presentedUpdate(first)
        policy.recordCompletion(next)
        policy.end()
        policy.removeFromDigest(first)
        policy.removeFromDigest(first)
        #expect(policy.latestUpdate == first)
        #expect(policy.entries == [next])
        #expect(policy.pendingDigest)
        policy.removeFromDigest(next)
        #expect(!policy.pendingDigest)
    }

    @Test func reviewingLastEntryCancelsOnlyAnEmptyAnnouncement() {
        let policy = HermInterruptionCoordinator()
        policy.start(minutes: nil)
        let first = HermNotice(
            kind: .completion, source: .session, profileID: "author", sourceID: "notes", eventID: "one")
        var other = first
        other.gatewayID = "other"
        policy.recordCompletion(first)
        policy.recordCompletion(other)
        policy.end()
        policy.review(first.id)
        #expect(policy.entries == [other])
        #expect(policy.pendingDigest)
        policy.review(other.id)
        #expect(!policy.pendingDigest)
        policy.consumeDigestAnnouncement()
        #expect(policy.digestPresentationRevision == 0)
    }

    @Test func overflowStillHasAnAnnouncement() {
        let policy = HermInterruptionCoordinator()
        policy.start(minutes: nil)
        for index in 0...50 {
            _ = policy.admit(
                HermNotice(
                    kind: .information, source: .activity, profileID: nil, sourceID: "feed", eventID: String(index)),
                channel: .record)
        }
        policy.end()
        for entry in policy.entries { policy.review(entry.id) }
        #expect(policy.overflow == 1)
        #expect(policy.pendingDigest)
    }
}
