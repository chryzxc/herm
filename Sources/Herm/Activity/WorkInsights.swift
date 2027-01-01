import Combine
import SwiftUI

struct HeatmapDayDetail: View {
    let control: ControlCenterModel
    @State private var presentationRevision = 0
    let day: Date
    let close: () -> Void

    var body: some View {
        let _ = presentationRevision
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
            if let index = control.workCalendar,
                Calendar.current.isDate(index.month, equalTo: day, toGranularity: .month)
            {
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
            } else {
                Text("Day details unavailable.")
            }
        }.dockFont(.body)
            .onReceive(
                Publishers.MergeMany(
                    DockModel.changed(control.$workCalendar), DockModel.changed(control.$cronJobs),
                    control.$projectionRefreshStates.map { $0["work.calendar"] }.removeDuplicates().dropFirst()
                        .map { _ in () }.eraseToAnyPublisher()
                )
            ) { presentationRevision &+= 1 }
            .task(id: day) { control.refreshWorkCalendar(month: day, repoPaths: control.workCalendarRepoPaths) }
    }
}

struct WorkInsights: View {
    let control: ControlCenterModel
    let range: WorkRange
    let select: (Date) -> Void
    @State private var expanded = false
    @State private var projectID: String?
    @State private var presentationRevision = 0

    var body: some View {
        DisclosureGroup("Project trends", isExpanded: $expanded) {
            if expanded {
                let _ = presentationRevision
                trends
                    .onReceive(
                        Publishers.MergeMany(
                            DockModel.changed(control.$projects), DockModel.changed(control.$projectProfileID),
                            DockModel.changed(control.$projectIDBySessionID), DockModel.changed(control.$workCalendar)
                        )
                    ) { presentationRevision &+= 1 }
            }
        }.disclosureGroupStyle(DockDisclosureGroupStyle(indentsContent: false)).dockFont(.body)
    }

    private var trends: some View {
        let projects = control.projects.filter(\.isRenderableProject)
        let project = projects.first { $0.id == projectID }
        let titles = Self.shortNames(projects.map(\.name))
        return VStack(alignment: .leading, spacing: DockSpacing.control) {
            HStack(spacing: DockSpacing.group) {
                DockMenuPicker(
                    title: project.flatMap { titles[$0.name] } ?? (projectID == nil ? "All projects" : "Unavailable"),
                    selection: $projectID, leading: AnyView(DockIcon(.folder, size: 14, color: .dockSecondaryText)),
                    maxTitleWidth: 220
                ) {
                    DockMenuOption("All projects", value: String?.none)
                    ForEach(projects) { item in
                        let title = titles[item.name] ?? item.name
                        DockMenuOption(title, value: Optional(item.id), detail: title == item.name ? nil : item.name)
                    }
                }
                .accessibilityLabel("Project").help(project?.name ?? "Choose a project")
                Spacer(minLength: 0)
                Text("\(control.dockModel?.gatewaySettings.name ?? "Current gateway") · Loaded dates only")
                    .dockFont(.metadata).foregroundStyle(Color.dockMetadataText).lineLimit(1)
            }
            if projectID != nil && project == nil {
                Text("Project no longer available.").foregroundStyle(Color.dockSecondaryText)
            } else {
                days(project)
                Text(
                    project == nil
                        ? "Usage is reported by day. Missing readings are unknown."
                        : "Only linked chats and completed tasks. Token usage isn’t attributed to projects."
                )
                .dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                .fixedSize(horizontal: false, vertical: true)
            }
        }.dockPadding(.top, DockSpacing.control)
    }

    private func days(_ project: ProjectSummary?) -> some View {
        let sessions = range.sessions.filter { session in
            guard let project else { return true }
            guard session.profileID == control.projectProfileID else { return false }
            return project.sessionIDs.contains(session.id)
                || control.projectIDBySessionID[session.id] == project.id
        }
        let chats = counts(sessions.compactMap(\.updatedAt))
        let done = counts(
            range.tasks.filter { project == nil || $0.projectID == project?.id }.compactMap(\.completedAt))
        let peak = range.points.map { chats[$0.date, default: 0] + done[$0.date, default: 0] }.max() ?? 0
        return VStack(spacing: 0) {
            ForEach(range.points) { point in
                let usage = control.workCalendar?.day(point.date)?.usage
                WorkInsightDay(
                    date: point.date, chats: chats[point.date, default: 0], done: done[point.date, default: 0],
                    peak: peak,
                    usage: project == nil
                        ? usage.map {
                            "\(($0.inputTokens + $0.outputTokens).formatted(.number.notation(.compactName))) tokens"
                        }
                            ?? "Usage unknown" : nil
                ) { select(point.date) }
            }
        }
    }

    private func counts(_ dates: [Date]) -> [Date: Int] {
        Dictionary(grouping: dates) { Calendar.current.startOfDay(for: $0) }.mapValues(\.count)
    }

    /// Names a project by its folder when Hermes reports a full path. Folders that share a name keep their parent.
    nonisolated static func shortNames(_ names: [String]) -> [String: String] {
        func tail(_ name: String, _ count: Int) -> String {
            guard name.hasPrefix("/") || name.hasPrefix("~") else { return name }
            let parts = name.split(separator: "/").suffix(count)
            return parts.isEmpty ? name : parts.joined(separator: "/")
        }
        let unique = Set(names)
        let uses = Dictionary(grouping: unique) { tail($0, 1) }.mapValues(\.count)
        let parents = Dictionary(grouping: unique) { tail($0, 2) }.mapValues(\.count)
        return Dictionary(
            uniqueKeysWithValues: unique.map { name in
                let short = tail(name, 1)
                if uses[short] == 1 { return (name, short) }
                let longer = tail(name, 2)
                return (name, parents[longer] == 1 ? longer : name)
            })
    }
}

/// One day: how much happened, against the busiest day shown. Selecting it opens that day.
private struct WorkInsightDay: View {
    let date: Date
    let chats: Int
    let done: Int
    let peak: Int
    let usage: String?
    let open: () -> Void

    private var summary: String {
        if chats + done == 0 { return "No activity" }
        return "\(chats) \(chats == 1 ? "chat" : "chats") · \(done) done"
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: DockSpacing.group) {
                Text(date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                    .frame(width: 92, alignment: .leading)
                DockProgressBar(fraction: peak > 0 ? Double(chats + done) / Double(peak) : 0, tint: .dockAccent)
                    .accessibilityHidden(true)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(summary)
                        .foregroundStyle(chats + done == 0 ? Color.dockMetadataText : Color.dockPrimaryText)
                    if let usage { Text(usage).dockFont(.metadata).foregroundStyle(Color.dockMetadataText) }
                }
                .frame(width: 128, alignment: .trailing)
                DockIcon(.caretRight, size: 10, color: .dockMetadataText)
            }
            .lineLimit(1).monospacedDigit()
            .dockHoverInset()
        }
        .buttonStyle(.dockHover)
        .dockEdgeAligned()
        .help("Open this day")
        .accessibilityElement(children: .combine)
        .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: DockLayout.hairline) }
    }
}
