import Foundation
import Testing

@testable import Herm

struct SidebarInboxTests {
    @Test func highestProjectReasonRevealsMatchingChildBeforePagination() {
        let rows = ["failure", "question", "approval"].map {
            HermesSession(
                id: $0, profileID: "sample", title: "Same", preview: "", startedAt: nil, messageCount: 1, source: "cli")
        }
        let lead = SessionAttentionPolicy.projectLead(rows) {
            $0.id == "failure" ? .failed : $0.id == "approval" ? .needsApproval : .needsClarification
        }
        #expect(lead?.reason == SidebarSessionStatus.needsApproval.label)
        #expect(
            SessionAttentionPolicy.revealing(lead?.index, in: rows).map(\.id) == ["approval", "failure", "question"])
        #expect(SessionAttentionPolicy.projectLead(rows, status: { _ in .none }) == nil)
    }

    @MainActor @Test func stacksKeepGatewayAndProfileOwnershipWhenOneItemIsReviewed() {
        let coordinator = HermInterruptionCoordinator()
        coordinator.start()
        for (event, gateway, profile) in [("1", "a", "p"), ("2", "b", "p"), ("3", "a", "q"), ("4", "a", "p")] {
            coordinator.recordCompletion(
                HermNotice(
                    kind: .completion, source: .session, profileID: profile,
                    sourceID: "same", eventID: event, gatewayID: gateway))
        }
        let stacks = EdgeDigestStack.grouped(coordinator.entries)
        #expect(stacks.map { $0.entries.map(\.eventID) } == [["4", "1"], ["3"], ["2"]])
        if let latest = stacks.first?.latest { coordinator.review(latest.id) }
        #expect(coordinator.entries.map(\.eventID) == ["1", "2", "3"])
        coordinator.end()
    }

    @Test func nextDecisionUsesOnlyLiveScopedDestinations() {
        let owner = ProfileScopedID(profileID: "sample", resourceID: "session")
        let a = GatewaySessionReference(gatewayID: "first", session: owner)
        let b = GatewaySessionReference(gatewayID: "second", session: owner)
        #expect(SidebarDecisionOrder.next(in: [a, b], after: a) == b)
        #expect(SidebarDecisionOrder.next(in: [a, b], after: b) == a)
        #expect(SidebarDecisionOrder.next(in: [b], after: a) == nil)
        #expect(SidebarDecisionOrder.next(in: [a, b], after: nil) == a)
        #expect(SidebarDecisionOrder.next(in: [a], after: a) == nil)
        #expect(SidebarDecisionOrder.next(in: [], after: b) == nil)
    }

    @Test func doneRequiresReadIdleHistoryAndDropsFreshActivity() {
        let seen = Date()
        func includes(_ updated: Date, idle: Bool = true, unread: Bool = false, snoozed: Bool = false) -> Bool {
            SidebarDoneFilter.includes(
                messages: 3, updated: updated, seen: seen, idle: idle, unread: unread, snoozed: snoozed)
        }
        #expect(includes(seen))
        #expect(!includes(seen.addingTimeInterval(1)))
        #expect(!includes(seen, idle: false))
        #expect(!includes(seen, unread: true))
        #expect(!includes(seen, snoozed: true))
    }

    @MainActor @Test func previewHasNoSyntheticContent() {
        #expect(SidebarResultPreview().lines.isEmpty)
        #expect(
            SidebarResultPreview(reason: "Which version?", artifact: "Notes.pdf").lines == [
                "Which version?", "Notes.pdf",
            ])
    }
}
