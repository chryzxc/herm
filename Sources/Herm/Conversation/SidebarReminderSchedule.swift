import Foundation

enum SidebarReminderSchedule {
    static func tomorrowMorning(after now: Date, calendar: Calendar = .current) -> Date? {
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else {
            return nil
        }
        return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow)
    }

    static func label(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}
