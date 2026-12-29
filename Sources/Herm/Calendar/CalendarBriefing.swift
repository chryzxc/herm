import Combine
import SwiftUI

struct CalendarBriefing: View {
    let control: ControlCenterModel
    @State private var presentationRevision = 0
    let day: Date
    let items: [CalendarItem]
    let openAutomation: () -> Void
    let select: (CalendarItem) -> Void
    @State private var morning = false

    var body: some View {
        let _ = presentationRevision
        let today = Calendar.current.isDateInToday(day)
        let briefing = morning && today
        let rows = entries(briefing: briefing, now: Date())
        VStack(alignment: .leading, spacing: 8) {
            if today { Toggle("Morning briefing", isOn: $morning) }
            Text(
                briefing
                    ? "From 18:00 yesterday through 09:00 today, pending decisions and what’s next."
                    : "Local time · Next scheduled starts and recorded claims. Run durations aren’t reported."
            )
            .foregroundStyle(Color.dockSecondaryText)
            if !control.cronHistoryAvailable {
                Text("Run history unavailable.")
            } else {
                Text("Recent run history only.").foregroundStyle(Color.dockSecondaryText)
            }
            if rows.isEmpty { Text("No timed items reported.") }
            DayTimeline(entries: rows, accent: .dockAccent, warning: .dockWarning)
                .buttonStyle(.dockLink)
        }.dockFont(.body).dockPadding(.vertical, 8)
            .onReceive(
                Publishers.MergeMany(
                    DockModel.changed(control.$cronHistoryAvailable), DockModel.changed(control.$cronRuns),
                    DockModel.changed(control.$cronJobs), DockModel.changed(control.$attention),
                    DockModel.changed(control.$projectSessions), DockModel.changed(control.$activeSessions)
                )
            ) { presentationRevision &+= 1 }
            .onAppear { if !control.cronHistoryAvailable { control.refreshCronRuns() } }
    }

    private func entries(briefing: Bool, now: Date) -> [DayTimelineEntry] {
        let calendar = Calendar.current
        let night = calendar.date(byAdding: .hour, value: -6, to: day) ?? day
        let cutoff = min(now, calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? now)
        var rows: [DayTimelineEntry] = []
        for item in items where !item.isAllDay && (!briefing || (item.end ?? item.start) >= now) {
            var kind = DayTimelineEntry.Kind.scheduled
            if case .automation = item.kind { kind = .projected }
            rows.append(
                .init(id: item.id, date: max(day, item.start), end: item.end, kind: kind, title: item.title) {
                    if case .automation(let id) = item.kind { openJob(id) } else { select(item) }
                })
        }
        if control.cronHistoryAvailable {
            for run in control.cronRuns {
                guard let date = run.claimedDate,
                    briefing ? date >= night && date <= cutoff : calendar.isDate(date, inSameDayAs: day)
                else { continue }
                let job = control.cronJobs.first { $0.id == run.jobID }
                let prefix = date < day ? "Yesterday · " : ""
                var entry = DayTimelineEntry(
                    id: "run:" + run.id, date: date, kind: .actual,
                    title: "\(prefix)\(job?.name ?? run.jobID ?? "Run") · \(run.status)")
                if let job { entry.open = { openJob(job.id) } }
                rows.append(entry)
            }
        }
        for item in control.attention
        where item.state == .open && (item.kind == .approval || item.kind == .clarification) {
            guard briefing || calendar.isDate(item.createdAt, inSameDayAs: day) else { continue }
            let prefix =
                briefing && item.createdAt < day
                ? item.createdAt.formatted(date: .abbreviated, time: .omitted) + " · " : ""
            var entry = DayTimelineEntry(
                id: "decision:" + item.id, date: item.createdAt, kind: .decision, title: prefix + item.title)
            if let id = item.reference.sessionID, let session = control.sessionSummary(for: id) {
                entry.open = { control.openLatestActivitySession(session) }
            }
            rows.append(entry)
        }
        return rows
    }

    private func openJob(_ id: String) {
        guard let reference = control.routineReferences.first(where: { $0.job.id == id }) else { return }
        control.requestAutomation(reference)
        openAutomation()
    }
}
