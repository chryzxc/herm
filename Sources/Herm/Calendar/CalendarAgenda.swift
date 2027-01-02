import Foundation
import SwiftUI

/// One thing on the Calendar page. Mac events and reminders are read live from
/// EventKit and never stored; automation runs and in-progress tasks are Hermes'.
struct CalendarItem: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case event(calendar: String, location: String?, attendees: [String], url: URL?)
        case reminder(list: String)
        case automation(cronID: String)
        case task(KanbanTaskSummary)
    }

    let id: String
    let kind: Kind
    let title: String
    let start: Date
    var end: Date?
    var isAllDay = false
    var notes: String?
    /// The source calendar or list, so the page can hide it; nil for Hermes items.
    var sourceID: String?
    /// The EventKit calendar's color; nil for Hermes items.
    var color: Color?

    var kanbanTenant: String? { if case .task(let task) = kind { task.tenant } else { nil } }

    var isEvent: Bool { if case .event = kind { true } else { false } }

    /// What "Attach to chat" and "Create Kanban task" carry.
    var chatContext: ChatContext {
        if case .task(let task) = kind { return ChatContext(kanbanTask: task) }
        return ChatContext(id: "calendar:\(id)", title: title, body: chatBody)
    }

    var chatBody: String {
        var lines: [String]
        switch kind {
        case .event(let calendar, let location, let attendees, let url):
            lines = ["Calendar event: \"\(title)\"", "When: \(Self.when(self))", "Calendar: \(calendar)"]
            if let location, !location.isEmpty { lines.append("Location: \(location)") }
            if !attendees.isEmpty { lines.append("Attendees: \(attendees.joined(separator: ", "))") }
            if let url { lines.append("Link: \(url.absoluteString)") }
        case .reminder(let list):
            lines = ["Reminder: \"\(title)\"", "Due: \(Self.when(self))", "List: \(list)"]
        case .automation(let cronID):
            lines = ["Scheduled Hermes automation \"\(title)\" (\(cronID))", "Next run: \(Self.when(self))"]
        case .task(let task):
            return ChatContext(kanbanTask: task).body
        }
        if let notes = notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            lines += ["", String(notes.prefix(4_000))]
        }
        return lines.joined(separator: "\n")
    }

    static func when(_ item: CalendarItem) -> String {
        if item.isAllDay { return item.start.formatted(.dateTime.weekday(.wide).month(.wide).day()) + " (all day)" }
        let start = item.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
        guard let end = item.end, end > item.start else { return start }
        return "\(start)–\(end.formatted(.dateTime.hour().minute()))"
    }
}

enum CalendarAgenda {
    enum Filter: String, CaseIterable {
        case all = "All items"
        case events = "Events"
        case reminders = "Reminders"
        case automations = "Agent runs"
        case tasks = "Kanban"
    }

    struct Inputs: Equatable, Sendable {
        let events: [CalendarItem]
        let jobs: [CronSummary]
        let tasks: [KanbanTaskSummary]
        let hiddenSources: String
        let today: Date
        let range: DateInterval
        let calendar: Calendar
    }

    struct Request: Equatable, Sendable {
        let inputs: Inputs
        let query: String
        let filter: Filter
    }

    struct Projection: Sendable {
        let request: Request
        let full: [Date: [CalendarItem]]
        let visible: [Date: [CalendarItem]]
        let conflicts: [Date: Set<String>]
        let workload: [Date: CalendarWorkload]
    }

    static func project(_ request: Request, reusing previous: Projection?) throws -> Projection {
        try Task.checkCancellation()
        let full: [Date: [CalendarItem]]
        let conflicts: [Date: Set<String>]
        let workload: [Date: CalendarWorkload]
        let inputs = request.inputs
        if let previous, previous.request.inputs == inputs {
            full = previous.full
            conflicts = previous.conflicts
            workload = previous.workload
        } else {
            let excluded = Set(inputs.hiddenSources.split(separator: "\n").map(String.init))
            let items =
                inputs.events.filter { $0.sourceID.map { !excluded.contains($0) } ?? true }
                + automationItems(inputs.jobs)
                + taskItems(inputs.tasks, now: inputs.today, calendar: inputs.calendar)
            try Task.checkCancellation()
            full = build(items, in: inputs.range, calendar: inputs.calendar)
            conflicts = try full.mapValues {
                try Task.checkCancellation()
                return overlappingEventIDs($0)
            }
            var loads: [Date: CalendarWorkload] = [:]
            var day = inputs.range.start
            while day < inputs.range.end {
                try Task.checkCancellation()
                loads[day] = CalendarWorkload(day: day, calendar: inputs.calendar, items: full[day] ?? [])
                guard let next = inputs.calendar.dateInterval(of: .day, for: day)?.end, next > day else { break }
                day = next
            }
            workload = loads
        }

        var visible = full
        if !request.query.isEmpty || request.filter != .all {
            visible = [:]
            for (day, items) in full {
                try Task.checkCancellation()
                let matches = filtered(items, query: request.query, kind: request.filter)
                if !matches.isEmpty { visible[day] = matches }
            }
        }
        return Projection(request: request, full: full, visible: visible, conflicts: conflicts, workload: workload)
    }

    static func filtered(_ items: [CalendarItem], query: String, kind: Filter) -> [CalendarItem] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.filter { item in
            let matchesKind: Bool
            switch (kind, item.kind) {
            case (.all, _), (.events, .event), (.reminders, .reminder), (.automations, .automation), (.tasks, .task):
                matchesKind = true
            default: matchesKind = false
            }
            guard matchesKind else { return false }
            guard !query.isEmpty else { return true }
            let source: String
            switch item.kind {
            case .event(let name, let location, _, _): source = name + " " + (location ?? "")
            case .reminder(let name): source = name
            case .automation: source = "Automation"
            case .task: source = "Kanban"
            }
            return (item.title + " " + source).localizedStandardContains(query)
        }
    }

    /// Only timed events conflict; touching boundaries and all-day entries do not.
    static func overlappingEventIDs(_ items: [CalendarItem]) -> Set<String> {
        let events = items.filter { $0.isEvent && !$0.isAllDay && ($0.end ?? $0.start) > $0.start }
            .sorted { $0.start < $1.start }
        var result: Set<String> = []
        var furthest: (id: String, end: Date)?
        for event in events {
            guard let end = event.end else { continue }
            if let furthest, event.start < furthest.end {
                result.insert(event.id)
                result.insert(furthest.id)
            }
            // Any shorter event still open now already overlapped the furthest one.
            if furthest.map({ end > $0.end }) ?? true { furthest = (event.id, end) }
        }
        return result
    }

    /// Items keyed by local start-of-day. Multi-day items appear on every day
    /// they cover inside `range`; each day lists all-day items first, then by start.
    static func build(_ items: [CalendarItem], in range: DateInterval, calendar: Calendar = .current) -> [Date:
        [CalendarItem]]
    {
        var days: [Date: [CalendarItem]] = [:]
        for item in items {
            // An end exactly at midnight belongs to the day before.
            let last = item.end.map { $0 > item.start ? $0.addingTimeInterval(-1) : item.start } ?? item.start
            var day = calendar.startOfDay(for: max(item.start, range.start))
            while day < range.end, day <= last {
                days[day, default: []].append(item)
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
        }
        for key in days.keys {
            days[key]!.sort { ($0.isAllDay ? 0 : 1, $0.start, $0.title) < ($1.isAllDay ? 0 : 1, $1.start, $1.title) }
        }
        return days
    }

    /// Upcoming runs of enabled automations. A `nextRun` Hermes did not give
    /// as a timestamp is dropped rather than guessed.
    static func automationItems(_ jobs: [CronSummary]) -> [CalendarItem] {
        jobs.compactMap { job in
            guard job.enabled,
                let next = job.nextRun.flatMap({
                    ISO8601Parsing.fractionalDate($0) ?? ISO8601Parsing.date($0)
                })
            else { return nil }
            return CalendarItem(
                id: "cron:\(job.id)", kind: .automation(cronID: job.id), title: job.name, start: next, notes: job.prompt
            )
        }
    }

    static let inProgressStatuses: Set<String> = ["running", "in_progress", "claimed"]

    /// Tasks Hermes is working on right now sit on today as all-day items.
    static func taskItems(_ tasks: [KanbanTaskSummary], now: Date = .now, calendar: Calendar = .current)
        -> [CalendarItem]
    {
        tasks.filter { inProgressStatuses.contains($0.status.lowercased()) }.map { task in
            CalendarItem(
                id: "kanban:\(task.id)", kind: .task(task), title: task.title, start: calendar.startOfDay(for: now),
                isAllDay: true)
        }
    }

    /// A one-shot Hermes schedule `leadMinutes` before `start`, as an ISO 8601
    /// timestamp with offset (Hermes reads an ISO timestamp as "run once").
    /// Nil once that moment has passed.
    static func prepSchedule(before start: Date, leadMinutes: Int, now: Date = .now, timeZone: TimeZone = .current)
        -> String?
    {
        let runAt = start.addingTimeInterval(-Double(leadMinutes) * 60)
        guard runAt > now else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = timeZone
        return formatter.string(from: runAt)
    }

    /// One chat context holding a whole day, for "Plan this day".
    static func dayContext(_ day: Date, items: [CalendarItem]) -> ChatContext {
        let label = day.formatted(.dateTime.weekday(.wide).month(.wide).day())
        var lines = ["My agenda for \(label):"]
        if items.isEmpty { lines.append("Nothing scheduled.") }
        for item in items {
            let time = item.isAllDay ? "all day" : item.start.formatted(.dateTime.hour().minute())
            let kind: String
            switch item.kind {
            case .event(_, let location, _, _): kind = location.map { "event · \($0)" } ?? "event"
            case .reminder: kind = "reminder"
            case .automation: kind = "Hermes automation"
            case .task: kind = "Kanban task in progress"
            }
            lines.append("- \(time): \(item.title) (\(kind))")
        }
        let key = day.formatted(.iso8601.year().month().day())
        return ChatContext(id: "agenda:\(key)", title: "Agenda · \(label)", body: lines.joined(separator: "\n"))
    }
}
