import Foundation
import Testing
@testable import Herm

struct SidebarInboxTests {
    @Test func nextDecisionUsesOnlyLiveScopedDestinations() {
        let owner = ProfileScopedID(profileID: "sample", resourceID: "session")
        let a = GatewaySessionReference(gatewayID: "first", session: owner)
        let b = GatewaySessionReference(gatewayID: "second", session: owner)
        #expect(SidebarDecisionOrder.next(in: [a, b], after: a) == b)
        #expect(SidebarDecisionOrder.next(in: [a, b], after: b) == a)
        #expect(SidebarDecisionOrder.next(in: [b], after: a) == b)
        #expect(SidebarDecisionOrder.next(in: [a], after: a) == nil)
        #expect(SidebarDecisionOrder.next(in: [], after: b) == nil)
    }

    @Test func doneRequiresReadIdleHistoryAndDropsFreshActivity() {
        let seen = Date()
        func includes(_ updated: Date, idle: Bool = true, unread: Bool = false, snoozed: Bool = false) -> Bool {
            SidebarDoneFilter.includes(messages: 3, updated: updated, seen: seen, idle: idle, unread: unread, snoozed: snoozed)
        }
        #expect(includes(seen))
        #expect(!includes(seen.addingTimeInterval(1)))
        #expect(!includes(seen, idle: false))
        #expect(!includes(seen, unread: true))
        #expect(!includes(seen, snoozed: true))
    }

    @MainActor @Test func previewHasNoSyntheticContent() {
        #expect(SidebarResultPreview().lines.isEmpty)
        #expect(SidebarResultPreview(reason: "Which version?", artifact: "Notes.pdf").lines == ["Which version?", "Notes.pdf"])
    }
}
