import Foundation
import Testing

@testable import Herm

@MainActor
struct CalendarAgendaTests {
    @Test func calendarViewIgnoresForeignSessionPublications() {
        let control = ControlCenterModel()
        let before = CalendarWorkspaceView(control: control)
        control.activeSessions = [SessionSummary(id: "other", title: "Other", state: "running", preview: nil)]
        #expect(before == CalendarWorkspaceView(control: control))
        #expect(before != CalendarWorkspaceView(control: ControlCenterModel()))
        control.cronJobs = [CronSummary(id: "job", name: "Job", schedule: "daily", enabled: true, nextRun: nil)]
        #expect(before != CalendarWorkspaceView(control: control))
        let withJob = CalendarWorkspaceView(control: control)
        control.globalKanbanTasks = [
            KanbanTaskSummary(
                id: "task", title: "Task", status: "open", detail: nil,
                priority: nil, assignee: nil)
        ]
        #expect(withJob != CalendarWorkspaceView(control: control))
        let withTask = CalendarWorkspaceView(control: control)
        control.capabilities = [
            CapabilityState(id: "kanban.create", title: "Create", detail: "", isAvailable: true, recovery: nil)
        ]
        #expect(withTask != CalendarWorkspaceView(control: control))
    }

    @Test func calendarTracksCronListingFallback() {
        let client = HermesOfflineFixtureRPCClient(scenario: .successAfterMutation)
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client), capabilities: [])
        let before = CalendarWorkspaceView(control: control)
        #expect(!control.cronControlAvailable)
        control.projectionRefreshStates["cron.jobs"] = ProjectionRefreshState(
            lastSuccess: Date(), error: nil, isStale: false, isRefreshing: false)
        #expect(control.cronControlAvailable)
        #expect(before != CalendarWorkspaceView(control: control))
    }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Manila")!
        return calendar
    }

    private func date(_ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute))!
    }

    private var week: DateInterval { DateInterval(start: date(19, 0), end: date(26, 0)) }

    private func event(_ id: String, start: Date, end: Date? = nil, allDay: Bool = false, location: String? = nil)
        -> CalendarItem
    {
        CalendarItem(
            id: "event:\(id)", kind: .event(calendar: "Work", location: location, attendees: [], url: nil),
            title: id, start: start, end: end, isAllDay: allDay)
    }

    @Test func bucketsByLocalDayWithAllDayFirst() {
        let agenda = CalendarAgenda.build(
            [
                event("standup", start: date(20, 9), end: date(20, 9, 15)),
                event("offsite", start: date(20, 0), end: date(21, 0), allDay: true),
                event("late", start: date(20, 23, 30), end: date(21, 0)),
            ], in: week, calendar: calendar)

        #expect(agenda[date(20, 0)]?.map(\.id) == ["event:offsite", "event:standup", "event:late"])
        // Ending exactly at midnight does not spill into the next day.
        #expect(agenda[date(21, 0)] == nil)
    }

    @Test func multiDayEventsCoverEveryDayInsideTheRange() {
        let agenda = CalendarAgenda.build(
            [event("trip", start: date(17, 0), end: date(21, 0), allDay: true)], in: week, calendar: calendar)
        #expect(agenda.keys.sorted() == [date(19, 0), date(20, 0)])
    }

    @Test func filteringPreservesTheFullDayAndItsConflicts() throws {
        let day = date(20, 0)
        let events = [
            event("standup", start: date(20, 9), end: date(20, 10)),
            event("planning", start: date(20, 9, 30), end: date(20, 11)),
        ]
        let inputs = CalendarAgenda.Inputs(
            events: events, jobs: [], tasks: [], hiddenSources: "", today: day, range: week, calendar: calendar)
        let unfiltered = try CalendarAgenda.project(.init(inputs: inputs, query: "", filter: .all), reusing: nil)
        let filtered = try CalendarAgenda.project(
            .init(inputs: inputs, query: "planning", filter: .events), reusing: unfiltered)

        #expect(filtered.visible[day]?.map(\.id) == ["event:planning"])
        #expect(filtered.full[day] == events)
        #expect(filtered.conflicts[day] == ["event:standup", "event:planning"])
    }

    @Test func automationsWithoutATimestampAreDroppedNotGuessed() {
        let jobs = [
            CronSummary(id: "a", name: "Digest", schedule: "0 9 * * *", enabled: true, nextRun: "2026-10-21T01:00:00Z"),
            CronSummary(
                id: "b", name: "Paused", schedule: "0 9 * * *", enabled: false, nextRun: "2026-10-21T01:00:00Z"),
            CronSummary(id: "c", name: "Odd", schedule: "every 2h", enabled: true, nextRun: "soon"),
        ]
        #expect(CalendarAgenda.automationItems(jobs).map(\.id) == ["cron:a"])
    }

    @Test func onlyInProgressTasksSitOnToday() {
        let tasks = [
            KanbanTaskSummary(id: "1", title: "Running", status: "running", detail: nil, priority: nil, assignee: nil),
            KanbanTaskSummary(id: "2", title: "Done", status: "done", detail: nil, priority: nil, assignee: nil),
        ]
        let items = CalendarAgenda.taskItems(tasks, now: date(20, 15), calendar: calendar)
        #expect(items.map(\.id) == ["kanban:1"])
        #expect(items.first?.start == date(20, 0))
        #expect(items.first?.isAllDay == true)
    }

    @Test func prepScheduleIsAnISOTimestampBeforeTheEventOrNilOncePassed() {
        let zone = TimeZone(identifier: "Asia/Manila")!
        #expect(
            CalendarAgenda.prepSchedule(before: date(20, 10), leadMinutes: 30, now: date(20, 8), timeZone: zone)
                == "2026-10-20T09:30:00+08:00")
        #expect(
            CalendarAgenda.prepSchedule(before: date(20, 10), leadMinutes: 30, now: date(20, 9, 45), timeZone: zone)
                == nil)
    }

    @Test func chatBodyCarriesOnlyTheFieldsPresent() {
        let bare = event("Review", start: date(20, 10), end: date(20, 11))
        #expect(bare.chatBody.contains("Calendar event: \"Review\""))
        #expect(!bare.chatBody.contains("Location:"))
        let placed = event("Review", start: date(20, 10), end: date(20, 11), location: "Room 4")
        #expect(placed.chatBody.contains("Location: Room 4"))
        #expect(placed.chatContext.id == "calendar:event:Review")
    }

    @Test func dayContextListsTheAgendaUnderAStableID() {
        let context = CalendarAgenda.dayContext(date(20, 0), items: [event("Standup", start: date(20, 9))])
        #expect(context.id.hasPrefix("agenda:2026-10-"))
        #expect(context.body.contains("Standup (event)"))
    }
    @Test func searchMatchesTitlesSourcesAndLocationsAndCombinesWithKind() {
        let meeting = event("Review", start: date(20, 10), location: "Room 4")
        let reminder = CalendarItem(
            id: "reminder", kind: .reminder(list: "Personal"), title: "Review notes", start: date(20))
        let items = [meeting, reminder]
        #expect(CalendarAgenda.filtered(items, query: "  review  ", kind: .all).count == 2)
        #expect(CalendarAgenda.filtered(items, query: "ROOM 4", kind: .events).map(\.id) == [meeting.id])
        #expect(CalendarAgenda.filtered(items, query: "work", kind: .all).map(\.id) == [meeting.id])
        #expect(CalendarAgenda.filtered(items, query: "review", kind: .reminders).map(\.id) == [reminder.id])
        #expect(CalendarAgenda.filtered(items, query: "missing", kind: .all).isEmpty)
        #expect(CalendarAgenda.filtered(items, query: " ", kind: .all) == items)
    }

    @Test func overlapsExcludeAllDayRemindersMissingEndsAndTouchingBoundaries() {
        let items = [
            event("a", start: date(20, 9), end: date(20, 11)),
            event("b", start: date(20, 10), end: date(20, 12)),
            event("adjacent", start: date(20, 12), end: date(20, 13)),
            event("all day", start: date(20, 0), end: date(21, 0), allDay: true),
            event("unknown end", start: date(20, 10)),
            event("invalid end", start: date(20, 10), end: date(20, 9)),
            CalendarItem(
                id: "reminder", kind: .reminder(list: "Work"), title: "Due", start: date(20, 10), end: date(20, 11)),
        ]
        #expect(CalendarAgenda.overlappingEventIDs(items) == ["event:a", "event:b"])
    }

    @Test func overlapsIncludeNestedAndOvernightEvents() {
        let items = [
            event("overnight", start: date(19, 23), end: date(20, 10)),
            event("nested", start: date(20, 8), end: date(20, 9)),
            event("later", start: date(20, 9), end: date(20, 11)),
        ]
        #expect(CalendarAgenda.overlappingEventIDs(items) == Set(items.map(\.id)))
    }

    @Test func overlapsFollowLongestEndAcrossDenseGroups() {
        let first = event("first", start: date(20, 8), end: date(20, 9))
        let long = event("long", start: date(20, 8), end: date(20, 11))
        let nested = event("nested", start: date(20, 10), end: date(20, 10, 30))
        let isolated = event("isolated", start: date(20, 11), end: date(20, 12))
        let next = event("next", start: date(20, 14), end: date(20, 15))
        let overlap = event("overlap", start: date(20, 14, 30), end: date(20, 16))
        #expect(
            CalendarAgenda.overlappingEventIDs([overlap, nested, first, isolated, next, long])
                == Set([first, long, nested, next, overlap].map(\.id)))
    }

}
