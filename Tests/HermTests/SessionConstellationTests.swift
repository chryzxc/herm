import Foundation
import Testing

@testable import Herm

@MainActor
struct SessionConstellationTests {
    @Test func handoffNeedsAnOutcomeAndDistinctEndpoints() {
        let id = UUID()
        #expect(SessionHandoff(id: id, source: "a", destination: "b", confirmed: false) == nil)
        #expect(SessionHandoff(id: id, source: nil, destination: "b", confirmed: true) == nil)
        #expect(SessionHandoff(id: id, source: "a", destination: "a", confirmed: true) == nil)
        #expect(SessionHandoff(id: id, source: "a", destination: "b", confirmed: true)?.id == id)
    }

    @Test func reportedCancellationSurvivesProjectionAndLateProgress() {
        for raw in ["cancelled", "canceled"] {
            let status = DockModel.agentStatus(current: "running", eventType: "subagent.status", reportedStatus: raw)
            #expect(status == "cancelled")
            #expect(DockModel.isTerminalAgentStatus(status))
            #expect(DockModel.agentStatus(current: status, eventType: "subagent.progress") == status)
            #expect(DockModel.agentStatus(current: "running", eventType: "subagent.\(raw)") == status)
            #expect(AgentActivityPresentation.phase(for: "subagent.\(raw)") == .cancelled)
        }
    }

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
        let groups = SessionConstellation.groups(nodes)
        #expect(SessionConstellation.visibleIDs(groups, folded: [.worker("p")]) == ["c", "d"])
        #expect(SessionConstellation.visibleIDs(groups, folded: [.unlinked, .call("p")]) == ["a", "b"])
        #expect(SessionConstellation.Node(id: "a", title: "A", status: "", parent: "  ", call: "").origin == .unlinked)
    }
}
