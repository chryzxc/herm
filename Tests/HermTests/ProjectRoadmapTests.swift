import Foundation
import Testing

@testable import Herm

struct ProjectRoadmapTests {
    private let map = SpecMap(
        title: "Guide",
        lanes: [
            SpecMapLane(
                id: "s", title: "Steps",
                nodes: ["A", "B", "C"].map {
                    SpecMapNode(id: $0, title: $0, line: 1)
                })
        ], edges: [SpecMapEdge(source: "A", target: "B", kind: .dependency)])

    @Test func linksCheckDocumentAndDraftTogether() {
        var draft = RoadmapDraft()
        #expect(draft.issue(from: "B", to: "B", in: map) != nil)
        #expect(draft.issue(from: "A", to: "B", in: map) != nil)
        #expect(draft.issue(from: "A", to: "missing", in: map) != nil)
        let added = draft.add(from: "B", to: "C", in: map)
        #expect(added)
        let cycle = draft.add(from: "C", to: "A", in: map)
        #expect(!cycle)
        draft.undoLink()
        let afterUndo = draft.add(from: "C", to: "A", in: map)
        #expect(afterUndo)
        #expect(map.edges.count == 1)
    }

    @Test func scheduleKeepsUndatedTasksInSourceOrder() {
        var draft = RoadmapDraft()
        draft.dates["C"] = .now
        #expect(draft.scheduled(map).map(\.id) == ["C", "A", "B"])
    }

    @Test func unresolvedReferencesBlockProposalsWithoutChangingExistingDates() {
        var lanes = map.lanes
        lanes[0].nodes[0].unresolved = ["T99"]
        let broken = SpecMap(title: map.title, lanes: lanes, edges: map.edges)
        var draft = RoadmapDraft()
        draft.dates["B"] = .now
        let before = draft.proposal(broken)
        let linked = draft.add(from: "B", to: "C", in: broken)
        #expect(!linked)
        #expect(draft.links.isEmpty)
        #expect(draft.proposal(broken) == before)
        #expect(before.contains("B [B]:"))
    }

    @Test func bothViewsTraceOnlyDependenciesAndFlagInvertedDays() {
        var draft = RoadmapDraft()
        let plan = SpecMap(
            title: map.title, lanes: map.lanes,
            edges: map.edges + [.init(source: "A", target: "C", kind: .sequence)])
        let added = draft.add(from: "B", to: "C", in: plan)
        #expect(added)
        let edges = draft.dependencies(in: plan)
        #expect(edges == map.edges + draft.links)
        let day = Calendar.current.startOfDay(for: Date.now)
        draft.dates["C"] = day
        draft.dates["B"] = day.addingTimeInterval(300)
        #expect(!draft.reversed(edges[1]))
        draft.dates["B"] = Calendar.current.date(byAdding: .day, value: 1, to: day)
        #expect(draft.reversed(edges[1]))
        #expect(!draft.reversed(edges[0]))
        draft.undoLink()
        #expect(draft.dependencies(in: plan) == map.edges)
        #expect(draft.dates["C"] == day)
    }

    @Test func timelineUsesLocalCalendarDaysAndCancelsOutsideRow() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let center = try #require(calendar.date(from: DateComponents(year: 2027, month: 3, day: 14, hour: 12)))
        let days = RoadmapWindow(center: center, count: 3, calendar: calendar)
        #expect(days.dates.map { calendar.component(.day, from: $0) } == [13, 14, 15])
        #expect(days.dates.allSatisfy { calendar.component(.hour, from: $0) == 0 })
        #expect(days.day(at: 0, width: 120) == days.dates.first)
        #expect(days.day(at: 40, width: 120) == calendar.startOfDay(for: center))
        #expect(days.day(at: 119, width: 120) == days.dates.last)
        #expect(days.day(at: 120, width: 120) == nil)
        #expect(days.day(at: -1, width: 120) == nil)
    }
}
