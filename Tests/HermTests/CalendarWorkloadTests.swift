import Foundation
import Testing

@testable import Herm

struct CalendarWorkloadTests {
    private let day = Date(timeIntervalSince1970: 0)
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }

    private func event(_ id: String, _ start: Int, _ end: Int) -> CalendarItem {
        CalendarItem(
            id: id, kind: .event(calendar: "Team", location: nil, attendees: [], url: nil), title: id,
            start: day.addingTimeInterval(Double(start * 3600)), end: day.addingTimeInterval(Double(end * 3600)))
    }

    @Test func clipAndCountConcurrentTimeOnlyOnce() {
        var holiday = event("holiday", 0, 24)
        holiday.isAllDay = true
        let items = [
            event("overnight", -2, 8), event("second", 6, 10), event("third", 7, 9), event("touch", 10, 12),
            holiday, CalendarItem(id: "run", kind: .automation(cronID: "run"), title: "Report", start: day),
        ]
        let load = CalendarWorkload(day: day, calendar: calendar, items: items)
        #expect(load.covered == 12 * 3600)
        #expect(load.overlap == 3 * 3600)
        #expect(items.filter { load.windows[0].includes($0) }.map(\.id) == ["overnight", "run"])
        #expect(load.windows[1].covered == 6 * 3600)
        #expect(load.windows[1].overlap == 3 * 3600)
        #expect(load.windows[1].longestGap == nil)
        #expect(items.filter { load.windows[2].includes($0) }.isEmpty)
        #expect(load.windows[2].longestGap == load.windows[2].interval)
    }

    @Test func filtersKeepGapsHonestAndDisabledCalendarsDoNotBlockTime() throws {
        var disabled = event("hidden", 6, 12)
        disabled.sourceID = "hidden"
        let items = [event("first", 6, 7), event("second", 10, 11), disabled]
        let inputs = CalendarAgenda.Inputs(
            events: items, jobs: [], tasks: [], hiddenSources: "hidden", today: day,
            range: DateInterval(start: day, duration: 7 * 86400), calendar: calendar)
        let all = try CalendarAgenda.project(.init(inputs: inputs, query: "", filter: .all), reusing: nil)
        let result = try CalendarAgenda.project(.init(inputs: inputs, query: "first", filter: .events), reusing: all)
        let window = try #require(result.workload[day]?.windows[1])
        #expect(result.visible[day]?.count == 1)
        #expect(window.covered == 7200)
        #expect(window.longestGap == DateInterval(start: day.addingTimeInterval(7 * 3600), duration: 3 * 3600))
        #expect(result.workload.count == 7)
    }

    @Test func daylightChangesKeepTheLocalNoonBoundary() throws {
        var local = calendar
        local.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        for (month, date, hours) in [(3, 8, 23), (11, 1, 25)] {
            let start = try #require(local.date(from: DateComponents(year: 2026, month: month, day: date)))
            let load = CalendarWorkload(day: start, calendar: local, items: [])
            #expect(load.windows.count == 4)
            #expect(local.component(.hour, from: load.windows[2].interval.start) == 12)
            #expect(load.windows.last?.interval.end == start.addingTimeInterval(Double(hours * 3600)))
            #expect(load.covered == 0)
        }
    }
}
