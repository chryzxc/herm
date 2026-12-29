import Foundation
import Testing

@testable import Herm

struct SessionFailurePathTests {
    @Test func ignoresCyclesAmbiguityAndOtherParents() {
        let events = [
            SessionFailurePath.Event(id: "tool", parent: "worker", title: "Write", failed: true),
            SessionFailurePath.Event(id: "worker", parent: "tool", title: "Check", failed: false),
            SessionFailurePath.Event(id: "other", parent: "other", title: "Read", failed: true),
        ]
        let path = SessionFailurePath(id: "tool", events: events)
        #expect(path?.chain.map(\.id) == ["tool", "worker"])
        #expect(path?.priorFailure == nil)
        #expect(SessionFailurePath(id: "worker", events: events) == nil)
        #expect(SessionFailurePath(id: "tool", events: events + [events[0]]) == nil)
    }
}
