import Foundation
import Testing

@testable import Herm

struct NavigatorLayoutTests {
    @Test func stagePreservesSharesUntilItMustStack() {
        #expect(NavigatorLayout.thumbnailWidths([0.4, 0.6], width: 808) == [320, 480])
        #expect(NavigatorLayout.thumbnailWidths([0.4, 0.6], width: 398) == [195, 195])
        #expect(NavigatorLayout.thumbnailWidths([0.4, 0.6], width: 350) == [350])
        #expect(NavigatorLayout.thumbnailWidths([0.6], width: 400) == [400])
    }

    @Test func restoreDropsMissingColumnsWithoutConfusingHosts() {
        let first = NavigatorLayout.Key(gateway: "west", profile: nil, session: "a")
        let second = NavigatorLayout.Key(gateway: "east", profile: nil, session: "a")
        let third = NavigatorLayout.Key(gateway: "west", profile: "work", session: "b")
        let layout = NavigatorLayout(
            columns: [[first], [second], [third]], selections: [first, second, third], active: 2,
            shares: [0.2, 0.4, 0.4])
        let resolved = layout.resolved(available: [second, third])
        #expect(resolved.columns == [[second], [third]])
        #expect(resolved.shares == [0.5, 0.5])
        #expect(resolved.active == 1)
        #expect(layout.resolved(available: []).columns.isEmpty)
    }

    @Test func periodsFollowCalendarDaysAndKeepOrder() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let now = Date(timeIntervalSince1970: 1_798_763_400)  // 00:30 UTC
        let hour: TimeInterval = 3600
        let dates: [Date?] = [
            now.addingTimeInterval(hour), now, now.addingTimeInterval(-hour), now.addingTimeInterval(-24 * 7 * hour),
            now.addingTimeInterval(-24 * 8 * hour), nil,
        ]
        let sections = NavigatorPeriod.sections(
            Array(dates.indices), date: { dates[$0] }, now: now, calendar: calendar)
        #expect(sections.map(\.period) == [.today, .yesterday, .week, .older])
        #expect(sections.map(\.rows) == [[0, 1], [2], [3], [4, 5]])
    }

    @Test func lockedWidthYieldsToNeighbors() {
        let wide = NavigatorLayout.fit([0.5, 0.5], width: 1000, minimum: 280, lock: (0, 420))
        #expect(wide.first == 0.42)
        let narrow = NavigatorLayout.fit(wide, width: 560, minimum: 280, lock: (0, 420))
        #expect(narrow == [0.5, 0.5])
    }
}
