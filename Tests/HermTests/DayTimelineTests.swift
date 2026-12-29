import Foundation
import Testing

@testable import Herm

struct DayTimelineTests {
    @Test func onlyScheduleIntersectionsAndSimultaneousStartsCount() {
        let start = Date()
        let end = start.addingTimeInterval(60)
        let rows: [DayTimelineEntry] = [
            .init(id: "meeting", date: start, end: end, kind: .scheduled, title: "Event"),
            .init(id: "run", date: start.addingTimeInterval(1), kind: .projected, title: "Job"),
            .init(id: "touch", date: end, kind: .projected, title: "Next"),
            .init(id: "history", date: start, kind: .actual, title: "Failed"),
        ]
        #expect(DayTimelineEntry.conflicts(rows) == ["meeting", "run"])
    }
}
