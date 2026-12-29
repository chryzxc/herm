import XCTest

@testable import Herm

final class SidebarReminderScheduleTests: XCTestCase {
    @MainActor func testScopedUndoAndFreshWake() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SidebarReminders(defaults: defaults)
        let a = SidebarReminders.Key(gateway: "local", scope: .init(profileID: "a", resourceID: "same"))
        let b = SidebarReminders.Key(gateway: "local", scope: .init(profileID: "b", resourceID: "same"))
        let first = Date().addingTimeInterval(600)
        let second = first.addingTimeInterval(60)
        store.snooze(a, until: first)
        store.snooze(b, until: second)
        let change = try XCTUnwrap(store.snooze(a, until: second))
        store.setUnread(true, for: [a])
        store.undo(change)
        XCTAssertEqual(store.markers[a]?.until, first)
        let old = try XCTUnwrap(store.snooze(a, until: second))
        store.snooze(a, until: second)
        store.undo(old)
        store.wakeForDecision(a, at: .distantPast, replayed: false)
        store.wakeForDecision(a, at: first, replayed: true)
        XCTAssertEqual(store.markers[a]?.until, second)
        store.wakeForDecision(a, at: first, replayed: false)
        XCTAssertNil(store.markers[a]?.until)
        XCTAssertEqual(store.markers[a]?.unread, true)
        XCTAssertEqual(store.markers[b]?.until, second)
    }

    func testTomorrowMorningAcrossDaylightSaving() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 12)))
        let wake = try XCTUnwrap(SidebarReminderSchedule.tomorrowMorning(after: now, calendar: calendar))
        let parts = calendar.dateComponents([.year, .month, .day, .hour], from: wake)
        XCTAssertEqual(parts.day, 8)
        XCTAssertEqual(parts.hour, 9)
        XCTAssertEqual(wake.timeIntervalSince(now), 20 * 60 * 60)
    }
}
