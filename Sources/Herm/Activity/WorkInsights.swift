import SwiftUI

struct HeatmapDayDetail: View {
    @ObservedObject var control: ControlCenterModel
    let day: Date
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(day.formatted(date: .long, time: .omitted)).fontWeight(.semibold)
                Spacer()
                Button("Close", action: close).buttonStyle(.dockSecondary)
            }
            Text("Work by activity date. Spend uses session start, so these records may differ.")
                .foregroundStyle(Color.dockSecondaryText)
            if let state = control.projectionRefreshStates["work.calendar"], let error = state.error {
                Text(error).foregroundStyle(Color.dockWarning)
            }
            if let index = control.workCalendar, Calendar.current.isDate(index.month, equalTo: day, toGranularity: .month) {
                let work = index.day(day) ?? WorkDay()
                if work.activityCount == 0 && work.pullRequests.isEmpty { Text("No matching work reported.") }
                ForEach(work.sessions, id: \.projectConversationID) { session in
                    Button(session.title.isEmpty ? "Open chat" : session.title) {
                        control.openLatestActivitySession(session)
                    }.buttonStyle(.dockLink)
                }
                ForEach(work.doneTasks, id: \.taskIdentity) { task in Text("Completed · \(task.title)") }
                ForEach(work.commits) { commit in Text("\(commit.repo) · \(commit.subject)") }
                ForEach(work.pullRequests) { request in Text("Merged · \(request.title)") }
                ForEach(work.cronRuns) { run in
                    Text("\(control.cronJobs.first { $0.id == run.jobID }?.name ?? run.jobID ?? "Run") · \(run.status)")
                }
            } else if control.projectionRefreshStates["work.calendar"]?.isRefreshing == true {
                Text("Reading work…")
            } else { Text("Day details unavailable.") }
        }.dockFont(.body)
            .task(id: day) { control.refreshWorkCalendar(month: day, repoPaths: control.workCalendarRepoPaths) }
    }
}

struct WorkInsights: View {
    let control: ControlCenterModel
    let range: WorkRange
    let select: (Date) -> Void
    @State private var expanded = false
    @State private var projectID: String?

    var body: some View {
        DisclosureGroup("Project trends", isExpanded: $expanded) {
            if expanded {
                let projects = control.projects.filter(\.isRenderableProject)
                let project = projects.first { $0.id == projectID }
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Project", selection: $projectID) {
                        Text("All projects").tag(String?.none)
                        ForEach(projects) { Text($0.name).tag(Optional($0.id)) }
                    }
                    if projectID != nil && project == nil {
                        Text("Project no longer available.")
                    } else {
                        Text("\(control.dockModel?.gatewaySettings.name ?? "Current gateway") · Loaded dates only")
                        Text(project == nil ? "Usage is reported by day. Missing readings are unknown."
                             : "Only linked chats and completed tasks. Token usage isn’t attributed to projects.")
                            .foregroundStyle(Color.dockMetadataText)
                        let sessions = range.sessions.filter { session in
                            guard let project else { return true }
                            guard session.profileID == control.projectProfileID else { return false }
                            return project.sessionIDs.contains(session.id) || control.projectIDBySessionID[session.id] == project.id
                        }
                        let tasks = range.tasks.filter { project == nil || $0.projectID == project?.id }
                        let chats = counts(sessions.compactMap(\.updatedAt))
                        let done = counts(tasks.compactMap(\.completedAt))
                        ForEach(range.points) { point in
                            let usage = control.workCalendar?.day(point.date)?.usage
                            let tokens = usage.map { "\($0.inputTokens + $0.outputTokens) tokens" } ?? "Usage unknown"
                            HStack {
                                Button(point.date.formatted(date: .abbreviated, time: .omitted)) { select(point.date) }
                                    .buttonStyle(.dockLink)
                                Spacer()
                                Text("\(chats[point.date, default: 0]) chats · \(done[point.date, default: 0]) tasks done")
                                if project == nil { Text(tokens) }
                            }.monospacedDigit()
                        }
                    }
                }.dockPadding(.top, 8)
            }
        }.disclosureGroupStyle(DockDisclosureGroupStyle()).dockFont(.body)
    }

    private func counts(_ dates: [Date]) -> [Date: Int] {
        Dictionary(grouping: dates) { Calendar.current.startOfDay(for: $0) }.mapValues(\.count)
    }
}
