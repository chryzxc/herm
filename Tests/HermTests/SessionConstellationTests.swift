import Testing

@testable import Herm

@MainActor
struct SessionConstellationTests {
    @Test func terminalAndBlockedStatesAreNotSuccess() {
        typealias Group = SessionSubagentJournalProjection.Group
        var worker = HermesSubagent(id: "a", goal: "Check", status: "blocked")
        #expect(Group(worker) == .blocked)
        #expect(Group(worker, connected: false) == .notCurrent)
        worker.status = "cancelled"
        #expect(Group(worker) == .cancelled)
        worker.status = "interrupted"
        #expect(Group(worker) == .interrupted)
        worker.status = "failed"
        #expect(Group(worker) == .failed)
        worker.status = "complete"
        #expect(Group(worker) == .finished)
    }

    @Test func groupsRequireReportedLinks() {
        let nodes = [
            SessionConstellation.Node(id: "a", title: "Check", status: "Waiting", parent: "p", call: "1"),
            SessionConstellation.Node(id: "b", title: "Check", status: "Failed", parent: "p", call: "2"),
            SessionConstellation.Node(id: "c", title: "Check", status: "Finished", parent: nil, call: "p"),
            SessionConstellation.Node(id: "d", title: "Check", status: "Running", parent: "d", call: nil),
        ]
        #expect(SessionConstellation.groups(nodes).map { $0.nodes.map(\.id) } == [["a", "b"], ["c"], ["d"]])
        #expect(SessionConstellation.groups(nodes).last?.source == nil)
    }
}
