import AppKit
import Combine
import SwiftUI

/// Work Activity follows its own projections so unrelated workspace updates cannot invalidate its scroll content.
@MainActor
final class WorkActivityPresentation: ObservableObject {
    struct Snapshot: Equatable {
        let index: WorkCalendarIndex?
        let refreshState: ProjectionRefreshState?
        let jobNames: [String: String]
    }

    @Published private(set) var snapshot: Snapshot
    private var subscriptions: Set<AnyCancellable> = []

    init(control: ControlCenterModel) {
        snapshot = Snapshot(
            index: control.workCalendar, refreshState: control.refreshState(for: "work.calendar"),
            jobNames: Self.names(control.cronJobs))
        Publishers.CombineLatest3(
            control.$workCalendar,
            control.$projectionRefreshStates.map { $0["work.calendar"] }.removeDuplicates(),
            control.$cronJobs.map(Self.names).removeDuplicates()
        )
        .dropFirst()
        .debounce(for: .milliseconds(1), scheduler: DispatchQueue.main)
        .sink { [weak self, weak control] index, _, names in
            guard let self, let control else { return }
            let next = Snapshot(index: index, refreshState: control.refreshState(for: "work.calendar"), jobNames: names)
            if next != snapshot { snapshot = next }
        }
        .store(in: &subscriptions)

        // These inputs can change together. Rebuild once, after the published values have all landed.
        Publishers.Merge3(
            control.$globalKanbanTasks.removeDuplicates().dropFirst().map { _ in () },
            control.$cronRuns.removeDuplicates().dropFirst().map { _ in () },
            control.$projects.removeDuplicates().dropFirst().map { _ in () }
        )
        .debounce(for: .milliseconds(1), scheduler: DispatchQueue.main)
        .sink { [weak control] in control?.rebuildWorkCalendar() }
        .store(in: &subscriptions)
    }

    private static func names(_ jobs: [CronSummary]) -> [String: String] {
        Dictionary(jobs.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }
}

/// The Activity page's Work tab: per-day features shipped, sessions,
/// automation runs, and spend, read from Hermes plus local git.
struct WorkActivityView: View, Equatable {
    let control: ControlCenterModel
    let repoPaths: [String]
    let botsByID: [String: BotSummary]
    let avatarImages: [String: Data]
    let onOpenTask: (KanbanTaskSummary) -> Void
    private let themeRevision = DockThemeRuntime.revision
    @StateObject private var presentation: WorkActivityPresentation
    @State private var month = Date()
    @State private var selected = Calendar.current.startOfDay(for: Date())
    /// What the detail area summarizes: the selected day, its week, or the whole month.
    @AppStorage("dock.calendar.scope") private var scopeRaw = CalendarScope.day.rawValue
    @FocusState private var gridFocused: Bool
    @State private var selectedActivity = WorkRange()
    @State private var projectedSelection: Selection?

    init(
        control: ControlCenterModel, repoPaths: [String], botsByID: [String: BotSummary] = [:],
        avatarImages: [String: Data] = [:], onOpenTask: @escaping (KanbanTaskSummary) -> Void = { _ in }
    ) {
        self.control = control
        self.repoPaths = repoPaths
        self.botsByID = botsByID
        self.avatarImages = avatarImages
        self.onOpenTask = onOpenTask
        _presentation = StateObject(wrappedValue: WorkActivityPresentation(control: control))
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.control === rhs.control && lhs.repoPaths == rhs.repoPaths && lhs.botsByID == rhs.botsByID
            && lhs.avatarImages == rhs.avatarImages && lhs.themeRevision == rhs.themeRevision
    }

    private struct Selection: Equatable {
        let index: WorkCalendarIndex?
        let date: Date
        let scope: CalendarScope
    }

    private var selection: Selection { Selection(index: loadedIndex, date: selected, scope: scope) }
    private var activity: WorkRange { projectedSelection == selection ? selectedActivity : WorkRange() }

    private let calendar = Calendar.current
    private var jobNames: [String: String] { presentation.snapshot.jobNames }
    private var scope: CalendarScope { CalendarScope(rawValue: scopeRaw) ?? .day }
    private var scopeBinding: Binding<CalendarScope> { Binding(get: { scope }, set: { scopeRaw = $0.rawValue }) }
    /// The selected day's week, clamped to the loaded month by `WorkCalendarIndex.range`.
    private var weekBounds: (start: Date, end: Date) {
        let start = calendar.dateInterval(of: .weekOfYear, for: selected)?.start ?? selected
        return (start, calendar.date(byAdding: .day, value: 6, to: start) ?? start)
    }
    private var refreshState: ProjectionRefreshState? { presentation.snapshot.refreshState }
    /// The published index can briefly belong to the previous month while a new one loads.
    private var loadedIndex: WorkCalendarIndex? {
        guard let index = presentation.snapshot.index,
            calendar.isDate(index.month, equalTo: month, toGranularity: .month)
        else { return nil }
        return index
    }
    /// Once anything has loaded, stepping into another month keeps the grid on
    /// screen with empty cells instead of swapping the page for a spinner.
    private var index: WorkCalendarIndex? {
        loadedIndex
            ?? presentation.snapshot.index.map { _ in
                WorkCalendarIndex.build(month: month, sessions: [], tasks: [], commits: [], runs: [], usage: [])
            }
    }

    var body: some View {
        let _ = HermPerformanceRecorder.countBody("WorkActivityView")
        VStack(alignment: .leading, spacing: 16) {
            toolbar
            if let index {
                // Wide windows split into calendar | detail; narrow ones stack them.
                GeometryReader { proxy in
                    if proxy.size.width >= 1100 {
                        HStack(alignment: .top, spacing: 16) {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 16) {
                                    gridCard(index, wide: true)
                                    summaryCard
                                }
                                .dockPadding(.bottom, 16)
                                .dockPadding(.trailing, 16)
                            }
                            .scrollIndicators(.hidden)
                            .clipped()
                            .frame(width: min(560, proxy.size.width * 0.45))
                            detail(index)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 16) {
                            if scope != .month { gridCard(index, wide: false) }
                            detail(index, narrow: true)
                        }
                    }
                }
            } else if refreshState?.isRefreshing != true, let error = refreshState?.error {
                unavailable(error)
                    .frame(minHeight: 320)
            } else {
                // Also covers the beat before the first fetch is even marked refreshing.
                DockLoadingState(
                    title: "Loading \(month.formatted(.dateTime.month(.wide).year()))…",
                    detail: "Reading sessions, Kanban, automations, and your repositories.",
                    minHeight: 320
                )
            }
        }
        // Centered like the other monitoring pages, so wide windows don't stretch the cells.
        .frame(maxWidth: 1480, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // Reuse one projection for summary and details until their inputs change.
        .onChange(of: selection, initial: true) { _, selection in
            projectedSelection = selection
            guard let index = selection.index else {
                selectedActivity = WorkRange()
                return
            }
            switch selection.scope {
            case .day: selectedActivity = index.range(from: selected, to: selected)
            case .week: selectedActivity = index.range(from: weekBounds.start, to: weekBounds.end)
            case .month: selectedActivity = index.range(from: index.month, to: .distantFuture)
            }
        }
    }

    private func gridCard(_ index: WorkCalendarIndex, wide: Bool) -> some View {
        CalendarGridCard(
            index: index,
            month: month,
            selected: selected,
            today: calendar.startOfDay(for: Date()),
            showsMonth: scope == .month || (wide && scope == .day),
            marksSelection: scope == .day,
            scopeWeek: scope == .week ? weekBounds.start...weekBounds.end : nil,
            onSelect: { date in
                scopeRaw = CalendarScope.day.rawValue
                select(date)
            },
            onMove: { _ = moveSelection($0) }
        )
        .equatable()
        .focusable(scope == .day)
        .focused($gridFocused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { scope == .day ? moveSelection(-1) : .ignored }
        .onKeyPress(.rightArrow) { scope == .day ? moveSelection(1) : .ignored }
        .onKeyPress(.upArrow) { scope == .day ? moveSelection(-7) : .ignored }
        .onKeyPress(.downArrow) { scope == .day ? moveSelection(7) : .ignored }
    }

    /// The only scrolling region beside the wide-layout calendar; each scope starts at the top.
    @ViewBuilder
    private func detail(_ index: WorkCalendarIndex, narrow: Bool = false) -> some View {
        if loadedIndex == nil {
            if refreshState?.isRefreshing != true, let error = refreshState?.error {
                unavailable(error)
            } else {
                DockLoadingState(title: "Loading activity…")
            }
        } else {
            HoverPausingScrollView {
                VStack(spacing: 16) {
                    if narrow && scope == .month { gridCard(index, wide: false) }
                    WorkInsights(control: control, range: activity) { date in
                        scopeRaw = CalendarScope.day.rawValue
                        select(date)
                    }
                    switch scope {
                    case .day:
                        CalendarDayPane(
                            date: selected,
                            day: index.day(selected) ?? WorkDay(),
                            usualActivity: index.usualActivity(excluding: selected...selected),
                            activity: activity,
                            jobNames: jobNames,
                            botsByID: botsByID,
                            avatarImages: avatarImages,
                            onOpenTask: onOpenTask,
                            onOpenSession: { [control] in control.openLatestActivitySession($0) }
                        )
                        .equatable()
                    case .week:
                        let bounds = weekBounds
                        rangePane(
                            activity,
                            title: (bounds.start..<bounds.end).formatted(.interval.month(.abbreviated).day()))
                    case .month:
                        rangePane(
                            activity,
                            title: month.formatted(.dateTime.month(.wide).year()))
                    }
                    if narrow { summaryCard }
                }
                .dockPadding(.bottom, 16)
                .dockPadding(.trailing, 16)
            }
            .scrollIndicators(.hidden)
            .id(scope == .day ? selected : (scope == .week ? weekBounds.start : month))
            .frame(maxHeight: .infinity)
        }
    }

    private var summaryCard: some View {
        return WorkActivitySummaryView(
            input: loadedIndex == nil || refreshState?.isStale == true
                ? nil : WorkActivitySummaryInput(range: activity, scope: scope.title))
    }

    private func rangePane(_ range: WorkRange, title: String) -> some View {
        CalendarRangePane(
            title: title, range: range, jobNames: jobNames, botsByID: botsByID, avatarImages: avatarImages,
            onOpenDay: {
                select($0)
                scopeRaw = CalendarScope.day.rawValue
            },
            onOpenTask: onOpenTask,
            onOpenSession: { [control] in control.openLatestActivitySession($0) }
        )
        .equatable()
    }

    // MARK: Toolbar

    private func unavailable(_ message: String) -> some View {
        DockEmptyState(title: "Activity unavailable", detail: message, icon: .warning) {
            Button("Retry", action: refresh).buttonStyle(.dockSecondary)
        }
        .frame(maxWidth: 360)
        .dockPadding(DockSpacing.section)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func refresh() {
        control.refreshGlobalKanban()
        control.refreshCronRuns()
        control.refreshWorkCalendar(month: month, repoPaths: repoPaths, force: true)
    }

    private var toolbar: some View {
        let style = DockThemePalette(theme: DockThemeRuntime.current)
        return HStack(spacing: 10) {
            DockToolGroup {
                DockIconButton(icon: .caretLeft, label: "Previous \(scope.rawValue)", style: style) { shift(-1) }
                DockIconButton(icon: .caretRight, label: "Next \(scope.rawValue)", style: style) { shift(1) }
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(month.formatted(.dateTime.month(.wide)))
                    .dockFont(.metric, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                Text(month.formatted(.dateTime.year()))
                    .dockFont(.metric, weight: .regular)
                    .foregroundStyle(Color.dockMetadataText)
            }
            .dockPadding(.leading, 4)
            if !calendar.isDate(month, equalTo: Date(), toGranularity: .month)
                || selected != calendar.startOfDay(for: Date())
            {
                Button("Today") { load(Date(), select: calendar.startOfDay(for: Date())) }
                    .buttonStyle(.dockSecondary)
            }

            Spacer(minLength: 8)
            DockTabBar(options: CalendarScope.allCases, selection: scopeBinding, title: \.title)
            if let error = refreshState?.error {
                Text(refreshState?.isStale == true ? "Showing last successful activity" : "Activity unavailable")
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockWarning)
                    .help(error)
            } else if let lastSuccess = refreshState?.lastSuccess {
                Text("Updated \(lastSuccess, format: .dateTime.hour().minute())")
                    .dockFont(.machineMetadata)
                    .foregroundStyle(refreshState?.isStale == true ? Color.dockWarning : Color.dockMetadataText)
                    .lineLimit(1)
            }
            DockIconButton(
                icon: .arrowsClockwise,
                label: refreshState?.isRefreshing == true ? "Refreshing calendar" : "Refresh calendar",
                isBusy: refreshState?.isRefreshing == true, hasBackground: false,
                style: style
            ) { refresh() }
        }
        .frame(minHeight: DockControlMetrics.hitTarget)
        .dockPadding(.bottom, 16)
        .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: DockLayout.hairline) }
    }

    private func shift(_ delta: Int) {
        switch scope {
        case .day: _ = moveSelection(delta)
        case .week: _ = moveSelection(7 * delta)
        case .month:
            let target = calendar.date(byAdding: .month, value: delta, to: month) ?? month
            load(target, select: calendar.dateInterval(of: .month, for: target)?.start ?? target)
        }
    }

    private func load(_ target: Date, select day: Date) {
        month = target
        selected = day
        control.refreshWorkCalendar(month: target, repoPaths: repoPaths)
    }

    // MARK: Navigation

    private func select(_ date: Date) {
        selected = date
        gridFocused = true
    }

    private func moveSelection(_ days: Int) -> KeyPress.Result {
        guard let target = calendar.date(byAdding: .day, value: days, to: selected) else { return .ignored }
        if calendar.isDate(target, equalTo: month, toGranularity: .month) {
            selected = target
        } else {
            load(target, select: target)
        }
        return .handled
    }
}

/// Category colors remain consistent across the calendar, charts, and rows.
private enum CalendarInk {
    static var shipped: Color { .dockReview }
    static var sessions: Color { .dockInfo }
    static var automation: Color { .dockMerged }
    static var failed: Color { .dockWarning }
    static var shippedFill: Color { .dockReviewFill }
    static var sessionsFill: Color { .dockInfoFill }
    static var automationFill: Color { .dockMergedFill }
    static var failedFill: Color { .dockWarningFill }
}

/// Hairline-divided rows inside one card, so lists read as one unit of content.
private struct CalendarDivided<Item: Identifiable, Row: View>: View {
    let items: ArraySlice<Item>
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 0) {
                    if item.id != items.first?.id { Color.dockBorderLight.frame(height: DockLayout.hairline) }
                    row(item)
                }
            }
        }
    }
}

/// The Activity page's tabs: Work is the day-by-day calendar, Spend the token and cost report.
enum ActivityTab: String, CaseIterable {
    case work = "Work"
    case spend = "Spend"
}

private enum CalendarScope: String, CaseIterable {
    case day, week, month
    var title: String { rawValue.capitalized }
}

/// The week strip or month grid. Equatable so model churn that leaves the
/// month alone never re-lays out the cells.
private struct CalendarGridCard: View, Equatable {
    private let themeRevision = DockThemeRuntime.revision
    let index: WorkCalendarIndex
    let month: Date
    let selected: Date
    let today: Date
    let showsMonth: Bool
    /// Only the Day scope picks a single day.
    var marksSelection = true
    /// The selected week, tinted when the Week scope is active.
    var scopeWeek: ClosedRange<Date>?
    let onSelect: (Date) -> Void
    let onMove: (Int) -> Void

    private var calendar: Calendar { .current }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.themeRevision == rhs.themeRevision && lhs.month == rhs.month && lhs.selected == rhs.selected
            && lhs.today == rhs.today
            && lhs.showsMonth == rhs.showsMonth && lhs.marksSelection == rhs.marksSelection
            && lhs.scopeWeek == rhs.scopeWeek
            && lhs.index == rhs.index
    }

    /// Calendar rows: leading/trailing blanks are nil, so every row has 7 slots.
    private var weeks: [[Date?]] {
        guard let interval = calendar.dateInterval(of: .month, for: month),
            let count = calendar.range(of: .day, in: .month, for: month)?.count
        else { return [] }
        let lead = (calendar.component(.weekday, from: interval.start) - calendar.firstWeekday + 7) % 7
        var slots: [Date?] =
            Array(repeating: nil, count: lead)
            + (0..<count).map { calendar.date(byAdding: .day, value: $0, to: interval.start) }
        slots += Array(repeating: nil, count: (7 - slots.count % 7) % 7)
        return stride(from: 0, to: slots.count, by: 7).map { Array(slots[$0..<$0 + 7]) }
    }

    var body: some View {
        let symbols = calendar.shortStandaloneWeekdaySymbols
        let ordered = Array(symbols[(calendar.firstWeekday - 1)...] + symbols[..<(calendar.firstWeekday - 1)])
        let all = weeks
        let rows = showsMonth ? all : all.filter { $0.contains(selected) }
        let total: ([Date?]) -> Int = { $0.compactMap { $0.flatMap(index.day)?.shippedCount }.reduce(0, +) }
        let weekTotals = rows.map(total)
        let maxWeek = max(1, all.map(total).max() ?? 1)
        return VStack(alignment: .leading, spacing: 10) {
            DockSectionLabel(title: "\(month.formatted(.dateTime.month(.wide))) overview")
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                monthStat("Shipped", index.shippedCount, CalendarInk.shipped)
                monthStat("Sessions", index.sessionCount, CalendarInk.sessions)
                monthStat("Active days", index.activeDays, Color.dockSecondaryText)
                Spacer(minLength: 0)
            }
            .dockPadding(.bottom, 6)
            if let date = index.busiestDay, let day = index.day(date), day.activityCount > 0 {
                Button(
                    "Busiest day: \(date.formatted(.dateTime.month(.abbreviated).day())) (\(day.activityCount) events)"
                ) {
                    onSelect(date)
                }
                .buttonStyle(.dockLink)
                .help("Open the day with the most recorded sessions, tasks, commits, and automation runs this month")
            }
            HStack(spacing: 6) {
                ForEach(Array(ordered.enumerated()), id: \.offset) { _, symbol in
                    Text(symbol.uppercased()).frame(maxWidth: .infinity)
                }
                Text("WEEK").frame(width: 44)
            }
            .dockFont(.sectionLabel)
            .tracking(0.6)
            .foregroundStyle(Color.dockMetadataText)

            ForEach(Array(rows.enumerated()), id: \.offset) { row, week in
                HStack(spacing: 6) {
                    ForEach(Array(week.enumerated()), id: \.offset) { _, date in
                        if let date {
                            let cell = CalendarDayCell(
                                date: date,
                                dayNumber: calendar.component(.day, from: date),
                                day: index.day(date),
                                isSelected: marksSelection && date == selected,
                                isInScope: scopeWeek?.contains(date) ?? false,
                                isToday: date == today,
                                isFuture: date > today
                            )
                            .equatable()
                            cell.dockHoverable().dockTapAction { onSelect(date) }
                                .accessibilityHint("Open day details")
                        } else {
                            Color.clear.frame(maxWidth: .infinity, minHeight: 56)
                        }
                    }
                    weekTotal(weekTotals[row], max: maxWeek)
                }
            }
            Color.dockBorderLight.frame(height: DockLayout.hairline).dockPadding(.top, 4)
            footer
        }
        .dockPadding(14)
        // Keep the strip at its natural height; the day detail below gets the rest.
        .fixedSize(horizontal: false, vertical: true)
        .dockCard(padding: 0)
    }

    private func monthStat(_ title: String, _ count: Int, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(count.formatted()).dockFont(.metric).foregroundStyle(tint)
            Text(title).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
        }
        .accessibilityElement(children: .combine)
    }

    private func weekTotal(_ total: Int, max: Int) -> some View {
        VStack(spacing: 4) {
            Text(total > 0 ? "\(total)" : "·")
                .dockFont(.machineMetadata, weight: .semibold)
                .foregroundStyle(total > 0 ? Color.dockPrimaryText : Color.dockMetadataText)
            Capsule().fill(Color.dockPrimaryText.opacity(0.06))
                .frame(height: 4)
                .overlay(alignment: .leading) {
                    GeometryReader { proxy in
                        Capsule().fill(CalendarInk.shippedFill).frame(
                            width: proxy.size.width * CGFloat(total) / CGFloat(max))
                    }
                }
                .dockPadding(.horizontal, 6)
        }
        .frame(width: 44, height: 56)
        .help("\(total) shipped this week")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(total) shipped this week")
    }

    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                legend
                Spacer(minLength: 8)
                weekNavigation
            }
            VStack(alignment: .leading, spacing: 8) {
                weekNavigation
                DockChipFlow(spacing: 12) { legend }
            }
        }
        .dockFont(.metadata)
        .foregroundStyle(Color.dockMetadataText)
    }

    @ViewBuilder private var legend: some View {
        // Only the kinds of work this month actually has.
        let days = index.days.values
        if days.contains(where: { $0.shippedCount > 0 }) { legendSwatch(CalendarInk.shippedFill, "Shipped") }
        if index.sessionCount > 0 { legendSwatch(CalendarInk.sessionsFill, "Sessions") }
        if index.runCount > 0 { legendSwatch(CalendarInk.automationFill, "Automation") }
        if days.contains(where: \.hasFailedRun) { legendSwatch(CalendarInk.failedFill, "Failed run") }
    }

    @ViewBuilder private var weekNavigation: some View {
        if !showsMonth {
            HStack(spacing: 2) {
                stepButton(.caretLeft, "Previous week") { onMove(-7) }
                Text(weekRange)
                    .dockFont(.machineMetadata)
                    .foregroundStyle(Color.dockPrimaryText)
                    .frame(minWidth: 96)
                stepButton(.caretRight, "Next week") { onMove(7) }
            }
            .dockPadding(2)
            .dockWell(.sunken)
        }
    }

    private func stepButton(_ icon: Ph, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            DockIcon(icon)
                .foregroundStyle(Color.dockAccent)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.dockPress)
        .help(label)
        .accessibilityLabel(label)
    }

    /// "Sep 28 – Oct 4" for the week holding the selected day.
    private var weekRange: String {
        guard let week = calendar.dateInterval(of: .weekOfYear, for: selected),
            let last = calendar.date(byAdding: .day, value: 6, to: week.start)
        else { return "" }
        return (week.start..<last).formatted(.interval.month(.abbreviated).day())
    }

    private func legendSwatch(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 5) {
            Capsule().fill(color).frame(width: 12, height: 4)
            Text(label)
        }
    }
}

/// A week's or month's totals and records, with the same detail sections as Day.
private struct CalendarRangePane: View, Equatable {
    private let themeRevision = DockThemeRuntime.revision
    let title: String
    let range: WorkRange
    let jobNames: [String: String]
    let botsByID: [String: BotSummary]
    let avatarImages: [String: Data]
    let onOpenDay: (Date) -> Void
    let onOpenTask: (KanbanTaskSummary) -> Void
    let onOpenSession: (SessionSummary) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.themeRevision == rhs.themeRevision && lhs.title == rhs.title && lhs.range == rhs.range
            && lhs.jobNames == rhs.jobNames
            && lhs.botsByID == rhs.botsByID && lhs.avatarImages == rhs.avatarImages
    }

    private enum Rhythm: String, CaseIterable {
        case days = "Daily"
        case hours = "Hourly"
    }
    @State private var rhythm = Rhythm.days

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if range.isEmpty {
                Text("Nothing was recorded for \(title).")
                    .dockFont(.body).foregroundStyle(Color.dockMetadataText)
                    .frame(maxWidth: .infinity, minHeight: 80)
                    .dockCard(padding: 0)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        DockSectionLabel(title: title)
                        Spacer(minLength: 8)
                        DockTabBar(options: Rhythm.allCases, selection: $rhythm, title: \.rawValue)
                    }
                    if rhythm == .days {
                        CalendarDayBars(points: range.points, onOpenDay: onOpenDay)
                    } else {
                        CalendarHourlyRhythm(hours: range.hours)
                    }
                    Text(periodStats)
                        .dockFont(.metadata).monospacedDigit().foregroundStyle(Color.dockSecondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .dockCard(padding: 14)
                CalendarActivityDetails(
                    activity: range, showsDates: true, jobNames: jobNames, botsByID: botsByID,
                    avatarImages: avatarImages, onOpenTask: onOpenTask, onOpenSession: onOpenSession
                )
                if range.weekdayMeans.contains(where: { $0 > 0 }) { weekdayPattern }
                if !range.assignees.isEmpty {
                    CalendarLeaderboard(title: "Assignees", rows: range.assignees, unit: "tasks") { id in
                        BotChip(id: id, botsByID: botsByID, avatarImages: avatarImages)
                    }
                }
            }
        }
    }

    /// Mean activity per weekday, so the habit (not one big day) shows.
    private var weekdayPattern: some View {
        let means = range.weekdayMeans
        let peak = max(0.0001, means.max() ?? 0)
        let calendar = Calendar.current
        // Monday first, to match how a work week reads.
        let order = (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 }
        return VStack(alignment: .leading, spacing: 8) {
            DockSectionLabel(title: "Usual weekdays")
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(order, id: \.self) { weekday in
                    let ratio = means[weekday] / peak
                    VStack(spacing: 5) {
                        UnevenRoundedRectangle(
                            topLeadingRadius: 3, bottomLeadingRadius: 1, bottomTrailingRadius: 1, topTrailingRadius: 3,
                            style: .continuous
                        )
                        .fill(CalendarInk.sessionsFill.opacity(ratio == 1 ? 1 : 0.35 + 0.5 * ratio))
                        .frame(height: means[weekday] > 0 ? max(4, 40 * ratio) : 2)
                        .frame(maxHeight: 40, alignment: .bottom)
                        Text(calendar.shortWeekdaySymbols[weekday])
                            .dockFont(.compactStatus)
                            .foregroundStyle(Color.dockMetadataText)
                    }
                    .frame(maxWidth: .infinity)
                    .help(
                        "\(calendar.weekdaySymbols[weekday]) · \(means[weekday].formatted(.number.precision(.fractionLength(1)))) per day"
                    )
                }
            }
        }
        .dockPadding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dockCard(padding: 0)
    }

    private var periodStats: String {
        var stats = [
            range.activeDays == 1 ? "1 active day" : "\(range.activeDays) active days",
            range.activeHours == 1 ? "1 hour with events" : "\(range.activeHours) hours with events",
        ]
        if let change = range.vsUsual {
            stats.append("\(change.formatted(.number.sign(strategy: .always())))% events per active day vs usual")
        }
        if range.longestStretch > 1 { stats.append("\(range.longestStretch) consecutive hours in a day") }
        if range.streak > 0 { stats.append("\(range.streak)-day streak") }
        if range.cost > 0 {
            stats.append("\(UsageWorkspaceView.cost(range.cost)) estimated")
            if range.shippedItems > 0 {
                stats.append("\(UsageWorkspaceView.cost(range.cost / Double(range.shippedItems))) per shipped item")
            }
        } else if range.tokens > 0 {
            stats.append("\(UsageWorkspaceView.tokens(range.tokens)) tokens")
        }
        return stats.joined(separator: "  ·  ")
    }
}

/// One stacked bar per day (shipped, sessions, automation); clicking a bar opens that day.
private struct CalendarDayBars: View {
    let points: [WorkRange.Point]
    let onOpenDay: (Date) -> Void

    var body: some View {
        let peak = max(1, points.map(\.total).max() ?? 1)
        let calendar = Calendar.current
        let dense = points.count > 10
        VStack(alignment: .leading, spacing: 8) {
            DockSectionLabel(title: "Activity by day")
            HStack(alignment: .bottom, spacing: dense ? 3 : 8) {
                ForEach(points) { point in
                    let day = calendar.component(.day, from: point.date)
                    Button {
                        onOpenDay(point.date)
                    } label: {
                        VStack(spacing: 5) {
                            VStack(spacing: 1) {
                                segment(
                                    point.runs, peak: peak,
                                    color: point.hasFailure ? CalendarInk.failedFill : CalendarInk.automationFill)
                                segment(point.sessions, peak: peak, color: CalendarInk.sessionsFill)
                                segment(point.shipped, peak: peak, color: CalendarInk.shippedFill)
                                if point.total == 0 {
                                    Capsule().fill(Color.dockPrimaryText.opacity(0.06)).frame(height: 2)
                                }
                            }
                            .frame(height: 64, alignment: .bottom)
                            .clipShape(
                                UnevenRoundedRectangle(
                                    topLeadingRadius: 3, bottomLeadingRadius: 1, bottomTrailingRadius: 1,
                                    topTrailingRadius: 3, style: .continuous))
                            Text(
                                dense
                                    ? (day == 1 || day % 5 == 0 ? "\(day)" : " ")
                                    : "\(point.date.formatted(.dateTime.weekday(.narrow))) \(day)"
                            )
                            .dockFont(.compactStatus)
                            .foregroundStyle(Color.dockMetadataText)
                            .fixedSize()
                            .frame(maxWidth: .infinity)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.dockHover)
                    .help(
                        "\(point.date.formatted(.dateTime.month(.abbreviated).day())) · \(point.shipped) shipped · \(point.sessions) sessions · \(point.runs) runs"
                    )
                    .accessibilityLabel(
                        "\(point.date.formatted(.dateTime.month().day())), \(point.total) items. Opens the day."
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func segment(_ value: Int, peak: Int, color: Color) -> some View {
        if value > 0 { color.frame(height: max(3, 64 * CGFloat(value) / CGFloat(peak))) }
    }
}

private struct CalendarRepoLabel: View {
    let id: String
    var body: some View {
        HStack(spacing: 4) {
            DockIcon(.gitBranch).dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
            Text(id).dockFont(.machineMetadata, weight: .medium).foregroundStyle(Color.dockSecondaryText).lineLimit(1)
        }
    }
}

/// Ranked rows with a shipped-work meter. Carded when it stands alone, bare inside another card.
private struct CalendarLeaderboard<Label: View>: View {
    let title: String?
    let rows: [WorkCount]
    let unit: String
    var carded = true
    @ViewBuilder let label: (String) -> Label

    var body: some View {
        let top = max(1, rows.first?.count ?? 1)
        let content = VStack(alignment: .leading, spacing: 8) {
            if let title { DockSectionLabel(title: title, count: rows.count) }
            ForEach(rows) { row in
                HStack(spacing: 10) {
                    label(row.id).frame(width: 110, alignment: .leading)
                    Capsule().fill(Color.dockPrimaryText.opacity(0.06))
                        .frame(height: 6)
                        .overlay(alignment: .leading) {
                            GeometryReader { proxy in
                                Capsule().fill(CalendarInk.shippedFill).frame(
                                    width: proxy.size.width * CGFloat(row.count) / CGFloat(top))
                            }
                        }
                    Text("\(row.count)")
                        .dockFont(.machineMetadata)
                        .foregroundStyle(Color.dockPrimaryText)
                        .frame(width: 36, alignment: .trailing)
                }
                .help("\(row.count) \(unit)")
            }
        }
        if carded {
            content.dockPadding(14).frame(maxWidth: .infinity, alignment: .topLeading).dockCard(padding: 0)
        } else {
            content
        }
    }
}

/// The selected day: header, hourly rhythm, then shipped and worked-on columns.
private struct CalendarDayPane: View, Equatable {
    private let themeRevision = DockThemeRuntime.revision
    let date: Date
    let day: WorkDay
    /// Mean activity on the month's other active days, for the comparison chip.
    var usualActivity: Double?
    let activity: WorkRange
    let jobNames: [String: String]
    let botsByID: [String: BotSummary]
    let avatarImages: [String: Data]
    let onOpenTask: (KanbanTaskSummary) -> Void
    let onOpenSession: (SessionSummary) -> Void
    @State private var copied = false

    private var calendar: Calendar { .current }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.themeRevision == rhs.themeRevision && lhs.date == rhs.date && lhs.day == rhs.day
            && lhs.usualActivity == rhs.usualActivity
            && lhs.activity == rhs.activity && lhs.jobNames == rhs.jobNames
            && lhs.botsByID == rhs.botsByID && lhs.avatarImages == rhs.avatarImages
    }

    var body: some View {
        VStack(spacing: 12) {
            header
            CalendarActivityDetails(
                activity: activity, jobNames: jobNames, botsByID: botsByID, avatarImages: avatarImages,
                onOpenTask: onOpenTask, onOpenSession: onOpenSession
            )
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                dateBadge
                VStack(alignment: .leading, spacing: 3) {
                    Text(date.formatted(.dateTime.weekday(.wide)))
                        .dockFont(.pageTitle)
                        .foregroundStyle(Color.dockPrimaryText)
                    Text(subtitle)
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockMetadataText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(
                        WorkCalendarIndex.standupMarkdown(for: date, day: day), forType: .string)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy standup", icon: copied ? .check : .copy)
                }
                .buttonStyle(.dockSecondary)
                .disabled(day.isEmpty)
            }
            if day.isEmpty {
                HStack(spacing: 8) {
                    DockIcon(.calendarBlank).dockFont(.conversation).foregroundStyle(Color.dockMetadataText)
                    Text(
                        date > calendar.startOfDay(for: Date())
                            ? "Nothing yet. This day is still ahead." : "A quiet day. Nothing was recorded."
                    )
                    .dockFont(.body)
                    .foregroundStyle(Color.dockMetadataText)
                }
                .frame(maxWidth: .infinity, minHeight: 56)
            } else {
                CalendarHourlyRhythm(hours: day.hours)
                insights
                if !day.assignees.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(day.assignees) { count in
                                HStack(spacing: 3) {
                                    BotChip(id: count.id, botsByID: botsByID, avatarImages: avatarImages)
                                    Text("×\(count.count)").dockFont(.machineMetadata).foregroundStyle(
                                        Color.dockMetadataText)
                                }
                            }
                        }
                    }
                }
            }
        }
        .dockPadding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dockCard(padding: 0)
    }

    private var dateBadge: some View {
        let shape = DockThemeShape(cornerRadius: DockLayout.controlRadius, role: .control)
        return VStack(spacing: 1) {
            Text(date.formatted(.dateTime.month(.abbreviated)).uppercased())
                .dockFont(.compactStatus)
                .tracking(0.6)
                .foregroundStyle(Color.dockAccent)
            Text("\(calendar.component(.day, from: date))")
                .dockFont(.metric)
                .foregroundStyle(Color.dockPrimaryText)
        }
        .frame(width: 48, height: 52)
        .background(shape.fill(Color.dockPrimaryText.opacity(0.04)))
        .overlay(shape.stroke(Color.dockBorderLight, lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(date.formatted(.dateTime.weekday(.wide).month(.wide).day()))
    }

    private var subtitle: String {
        var parts: [String] = []
        if !day.pullRequests.isEmpty {
            parts.append(day.pullRequests.count == 1 ? "1 PR merged" : "\(day.pullRequests.count) PRs merged")
        }
        if !day.doneTasks.isEmpty {
            parts.append(day.doneTasks.count == 1 ? "1 task done" : "\(day.doneTasks.count) tasks done")
        }
        if !day.commits.isEmpty { parts.append(day.commits.count == 1 ? "1 commit" : "\(day.commits.count) commits") }
        if !day.sessions.isEmpty {
            parts.append(day.sessions.count == 1 ? "1 session" : "\(day.sessions.count) sessions")
        }
        if !day.cronRuns.isEmpty {
            parts.append(day.cronRuns.count == 1 ? "1 automation run" : "\(day.cronRuns.count) automation runs")
        }
        if parts.isEmpty, day.usage != nil { parts.append("Usage recorded") }
        if let first = day.firstAt, let last = day.lastAt, last > first {
            let span = Duration.seconds(last.timeIntervalSince(first)).formatted(
                .units(allowed: [.hours, .minutes], width: .narrow))
            parts.append(
                "\(first.formatted(.dateTime.hour().minute()))–\(last.formatted(.dateTime.hour().minute())) (\(span))")
        }
        return parts.isEmpty ? "No activity" : parts.joined(separator: " · ")
    }

    /// Derived stats, each shown only when there is something to say.
    @ViewBuilder
    private var insights: some View {
        let change = Double(day.activityCount).percentChange(from: usualActivity)
        let perItem = day.cost > 0 && day.shippedItems > 0 ? day.cost / Double(day.shippedItems) : nil
        if day.activeHours > 0 || change != nil || perItem != nil || day.usage != nil {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 150), alignment: .leading)], alignment: .leading, spacing: 12
            ) {
                if day.activeHours > 0 {
                    calendarStat(
                        day.activeHours == 1 ? "1 hour with events" : "\(day.activeHours) hours with events",
                        day.longestStretch > 1 ? "\(day.longestStretch) consecutive hours" : "recorded timestamps")
                }
                if let change { calendarStat("\(change > 0 ? "↑" : "↓") \(abs(change))%", "vs your usual day") }
                if let perItem { calendarStat(UsageWorkspaceView.cost(perItem), "cost per item shipped") }
            }
        }
    }
}

/// The same records, repository counts, and actions in Day, Week, and Month.
private struct CalendarActivityDetails: View {
    let activity: WorkRange
    var showsDates = false
    let jobNames: [String: String]
    let botsByID: [String: BotSummary]
    let avatarImages: [String: Data]
    let onOpenTask: (KanbanTaskSummary) -> Void
    let onOpenSession: (SessionSummary) -> Void
    @State private var expanded: Set<String> = []
    private let rowCap = 8

    @State private var filter = WorkRecordFilter()

    var body: some View {
        let records = filter.records(in: activity, jobNames: jobNames)
        LazyVStack(spacing: 12) {
            if !activity.isEmpty {
                if activity.hasRecords {
                    WorkActivityBreakdown(activity: activity, filter: $filter)
                    if !records.hasRecords {
                        DockEmptyState(title: "No matching records", icon: .magnifyingGlass) {
                            Button("Clear filters") { filter = WorkRecordFilter() }.buttonStyle(.dockLink)
                        }
                        .frame(maxWidth: .infinity, minHeight: 60)
                    }
                    if records.hasShippedRecords {
                        shippedColumn(records)
                    }
                    if !records.sessions.isEmpty || !records.runs.isEmpty { workedColumn(records) }
                }
                WorkActivityUsageView(activity: activity).dockCard(padding: 14)
            }
        }
        .onChange(of: filter) { expanded.removeAll() }
    }

    private func timestamp(_ date: Date) -> String {
        showsDates
            ? date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
            : date.formatted(.dateTime.hour().minute())
    }

    // MARK: Columns

    @ViewBuilder
    private func shippedColumn(_ activity: WorkRange) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if !activity.pullRequests.isEmpty {
                section("Pull requests merged", count: activity.pullRequests.count) {
                    CalendarLeaderboard(
                        title: nil, rows: activity.pullRequestsByRepository, unit: "PRs merged", carded: false
                    ) { CalendarRepoLabel(id: $0) }
                    .dockPadding(.vertical, 4)
                    capped("prs", activity.pullRequests) { pr in
                        Button {
                            if let url = pr.url { NSWorkspace.shared.open(url) }
                        } label: {
                            row(
                                icon: .gitPullRequest, tint: .dockMerged, title: pr.title,
                                meta: "\(pr.repo) #\(pr.number) · \(timestamp(pr.mergedAt))",
                                trailingIcon: .arrowUpRight)
                        }
                        .buttonStyle(CalendarRowButtonStyle())
                        .help("Open on GitHub")
                    }
                }
            }
            if !activity.tasks.isEmpty {
                section("Tasks done", count: activity.tasks.count) {
                    capped("tasks", activity.tasks) { taskRow($0) }
                }
            }
            if !activity.commits.isEmpty {
                section("Commits", count: activity.commits.count) {
                    CalendarLeaderboard(title: nil, rows: activity.repos, unit: "commits", carded: false) {
                        CalendarRepoLabel(id: $0)
                    }
                    .dockPadding(.vertical, 4)
                    capped("commits", activity.commits) { commit in
                        WorkCommitRow(commit: commit, timestamp: timestamp(commit.date), tint: CalendarInk.shipped)
                    }
                }
            }
        }
        .dockPadding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dockCard(padding: 0)
    }

    @ViewBuilder
    private func workedColumn(_ activity: WorkRange) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if !activity.sessions.isEmpty {
                section("Sessions", count: activity.sessions.count) {
                    capped("sessions", activity.sessions) { session in
                        Button {
                            onOpenSession(session)
                        } label: {
                            row(
                                icon: .chats, tint: CalendarInk.sessions, title: session.title,
                                meta: session.updatedAt.map { timestamp($0) }, trailingIcon: .arrowUpRight)
                        }
                        .buttonStyle(CalendarRowButtonStyle())
                        .help("Open conversation")
                    }
                }
            }
            if !activity.runs.isEmpty {
                section("Automations", count: activity.runs.count) {
                    capped("jobs", automationJobs(activity.runs)) { job in
                        row(
                            icon: job.failed > 0 ? .warningCircle : .clockCounterClockwise,
                            tint: job.failed > 0 ? CalendarInk.failed : CalendarInk.automation,
                            title: jobNames[job.id] ?? job.id,
                            meta: [
                                job.runs == 1 ? "1 run" : "\(job.runs) runs",
                                job.failed > 0 ? "\(job.failed) failed" : nil,
                                job.last.map { "last \(timestamp($0))" },
                            ]
                            .compactMap { $0 }.joined(separator: " · "),
                            metaTint: job.failed > 0 ? .dockWarning : .dockMetadataText)
                    }
                }
            }
        }
        .dockPadding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dockCard(padding: 0)
    }

    private struct AutomationJob: Identifiable {
        let id: String
        var runs = 0
        var failed = 0
        var last: Date?
    }

    /// One row per job: hourly jobs otherwise repeat the same name dozens of times.
    private func automationJobs(_ runs: [CronRunSummary]) -> [AutomationJob] {
        var byJob: [String: AutomationJob] = [:]
        for run in runs {
            let id = run.jobID ?? run.id
            var job = byJob[id] ?? AutomationJob(id: id)
            job.runs += 1
            if run.isFailure { job.failed += 1 }
            if let date = run.claimedDate, date > (job.last ?? .distantPast) { job.last = date }
            byJob[id] = job
        }
        return byJob.values.sorted { ($0.failed, $0.runs, $0.id) > ($1.failed, $1.runs, $1.id) }
    }

    /// First `rowCap` rows, with a toggle for the rest.
    @ViewBuilder
    private func capped<Item: Identifiable, Row: View>(
        _ key: String, _ items: [Item], @ViewBuilder row: @escaping (Item) -> Row
    ) -> some View {
        let open = expanded.contains(key)
        CalendarDivided(items: open ? items[...] : items.prefix(rowCap), row: row)
        if items.count > rowCap {
            Button(open ? "Show less" : "Show \(items.count - rowCap) more") {
                if open { expanded.remove(key) } else { expanded.insert(key) }
            }
            .buttonStyle(.dockCompact)
            .dockFont(.control)
            .foregroundStyle(Color.dockAccent)
            .dockPadding(.top, 6)
        }
    }

    // MARK: Rows

    private func taskRow(_ task: KanbanTaskSummary) -> some View {
        Button {
            onOpenTask(task)
        } label: {
            HStack(spacing: 8) {
                DockIcon(.checkCircle, size: 13, weight: .fill, color: DockStatusTone.complete.color)
                Text(task.title)
                    .dockFont(.rowTitle)
                    .foregroundStyle(Color.dockPrimaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                KanbanTenantPill(tenant: task.tenant)
                if let bot = task.assignee, !bot.isEmpty {
                    BotChip(id: bot, botsByID: botsByID, avatarImages: avatarImages)
                }
                if let finished = task.completedAt {
                    Text(timestamp(finished))
                        .dockFont(.machineMetadata)
                        .foregroundStyle(Color.dockMetadataText)
                }
            }
            .dockPadding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(CalendarRowButtonStyle())
        .help("Open in Kanban")
    }

    private func section<Content: View>(_ title: String, count: Int?, @ViewBuilder content: () -> Content) -> some View
    {
        VStack(alignment: .leading, spacing: 6) {
            DockSectionLabel(title: title, count: count)
            content()
        }
    }

    private func row(
        icon: Ph, tint: Color, title: String, meta: String?, metaTint: Color = .dockMetadataText,
        trailingIcon: Ph? = nil
    ) -> some View {
        HStack(spacing: 8) {
            DockIcon(icon).dockFont(.body).foregroundStyle(tint).frame(width: 14)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).dockFont(.rowTitle).foregroundStyle(Color.dockPrimaryText).lineLimit(2)
                if let meta {
                    Text(meta).dockFont(.metadata).foregroundStyle(metaTint).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            if let trailingIcon {
                DockIcon(trailingIcon).dockFont(.compactStatus, weight: .regular).foregroundStyle(
                    Color.dockMetadataText)
            }
        }
        .dockPadding(.vertical, 5)
        .contentShape(Rectangle())
    }
}

private struct CalendarHourlyRhythm: View {
    let hours: [Int]

    /// When work happened: one bar per hour of the day, with the peak called out.
    var body: some View {
        let peak = max(1, hours.max() ?? 1)
        let peakHour = hours.firstIndex(of: peak) ?? 0
        let ticks: [Int: Alignment] = [0: .leading, 6: .leading, 12: .leading, 18: .leading, 23: .trailing]
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                DockSectionLabel(title: "Activity by hour")
                Spacer(minLength: 8)
                if hours[peakHour] > 0 {
                    Text("Peak \(Self.hourLabel(peakHour)) · \(peak) events")
                        .dockFont(.machineMetadata)
                        .foregroundStyle(Color.dockMetadataText)
                }
            }
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(0..<24, id: \.self) { hour in
                    let count = hours[hour]
                    let ratio = Double(count) / Double(peak)
                    VStack(spacing: 5) {
                        UnevenRoundedRectangle(
                            topLeadingRadius: 3, bottomLeadingRadius: 1, bottomTrailingRadius: 1, topTrailingRadius: 3,
                            style: .continuous
                        )
                        .fill(
                            count == 0
                                ? Color.dockPrimaryText.opacity(0.06)
                                : CalendarInk.sessionsFill.opacity(hour == peakHour ? 1 : 0.35 + 0.5 * ratio)
                        )
                        .frame(height: count > 0 ? max(5, 44 * CGFloat(ratio)) : 2)
                        .frame(maxHeight: 44, alignment: .bottom)
                        // Ticks overflow their column so "12p" stays one line without widening the bar.
                        Text(ticks[hour] != nil ? Self.hourLabel(hour) : " ")
                            .dockFont(.compactStatus)
                            .foregroundStyle(Color.dockMetadataText)
                            .fixedSize()
                            .frame(maxWidth: .infinity, alignment: ticks[hour] ?? .leading)
                    }
                    .help("\(Self.hourLabel(hour)) · \(count) events")
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            hours.contains(where: { $0 > 0 })
                ? "Activity by hour. Peak at \(Self.hourLabel(peakHour)) with \(peak) events."
                : "Activity by hour. No recorded events.")
    }

    private static func hourLabel(_ hour: Int) -> String {
        let h = hour % 12 == 0 ? 12 : hour % 12
        return "\(h) \(hour < 12 ? "AM" : "PM")"
    }
}

@MainActor
private func calendarStat(_ value: String, _ label: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
        Text(value).dockFont(.machineMetadata, weight: .semibold).foregroundStyle(Color.dockPrimaryText)
        Text(label).dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
    }
}

/// Hover highlight for clickable detail rows.
private struct CalendarRowButtonStyle: ButtonStyle {
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = DockThemeShape(cornerRadius: DockLayout.controlRadius - 2, role: .control)
        return configuration.label
            .dockPadding(.horizontal, 6)
            .background(
                shape.fill(Color.dockPrimaryText.opacity(configuration.isPressed ? 0.08 : isHovering ? 0.05 : 0))
            )
            .dockPadding(.horizontal, -6)
            .onHover { isHovering = $0 }
    }
}

/// Equatable so a cell only redraws when its own day changes.
private struct CalendarDayCell: View, Equatable {
    private let themeRevision = DockThemeRuntime.revision
    let date: Date
    let dayNumber: Int
    let day: WorkDay?
    let isSelected: Bool
    let isInScope: Bool
    let isToday: Bool
    let isFuture: Bool
    @State private var isHovering = false
    @State private var showsPreview = false

    // Explicit because the @State properties above are not Equatable.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.themeRevision == rhs.themeRevision && lhs.date == rhs.date && lhs.day == rhs.day
            && lhs.isSelected == rhs.isSelected && lhs.isInScope == rhs.isInScope
            && lhs.isToday == rhs.isToday && lhs.isFuture == rhs.isFuture
    }

    var body: some View {
        let heat = Double(day?.heat ?? 0)
        let shipped = day?.shippedCount ?? 0
        let shape = DockThemeShape(cornerRadius: DockLayout.controlRadius, role: .control)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 0) {
                Text("\(dayNumber)")
                    .dockFont(.body, weight: isToday ? .bold : .medium).monospacedDigit()
                    .foregroundStyle(
                        isToday ? Color.dockOnAccentText : isFuture ? Color.dockMetadataText : Color.dockPrimaryText
                    )
                    .frame(width: isToday ? 24 : nil, height: 24)
                    .background { if isToday { Circle().fill(Color.dockAccent) } }
                if day?.hasFailedRun == true {
                    Circle().fill(CalendarInk.failedFill).frame(width: 5, height: 5).dockPadding(.leading, 4)
                }
                Spacer(minLength: 2)
            }
            Spacer(minLength: 0)
            if let day, day.activityCount > 0 { mixBar(day) }
        }
        .dockPadding(7)
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .topLeading)
        .background(shape.fill(CalendarInk.shippedFill.opacity(heat > 0 ? 0.035 + heat * 0.035 : 0)))
        .background(shape.fill(Color.dockAccent.opacity(isToday || isInScope ? 0.1 : 0)))
        .overlay(
            shape.stroke(
                isToday || isSelected
                    ? Color.dockAccent : isInScope ? Color.dockAccent.opacity(0.4) : Color.dockBorderLight,
                lineWidth: isToday ? 2.5 : isSelected ? 1.5 : 1)
        )
        .opacity(isFuture ? 0.55 : 1)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        // Debounced so sweeping across the grid opens nothing; the popover body is only built when shown.
        .task(id: isHovering) {
            guard isHovering, day?.isEmpty == false else {
                showsPreview = false
                return
            }
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { showsPreview = true }
        }
        .dockPopover(isPresented: $showsPreview, arrowEdge: .bottom) {
            if let day { CalendarDayPreview(date: date, day: day) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(isToday ? "Today, " : "")Day \(dayNumber), \(shipped) shipped, \(day?.sessions.count ?? 0) sessions, \(day?.cronRuns.count ?? 0) runs\(day?.hasFailedRun == true ? ", includes failures" : "")"
        )
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Proportions of shipped / sessions / automation for the day.
    private func mixBar(_ day: WorkDay) -> some View {
        let parts: [(Int, Color)] = [
            (day.doneTasks.count + day.commits.count, CalendarInk.shippedFill),
            (day.sessions.count, CalendarInk.sessionsFill),
            (day.cronRuns.count, day.hasFailedRun ? CalendarInk.failedFill : CalendarInk.automationFill),
        ].filter { $0.0 > 0 }
        let total = CGFloat(parts.reduce(0) { $0 + $1.0 })
        return GeometryReader { proxy in
            HStack(spacing: 1) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                    part.1.frame(width: max(2, (proxy.size.width - CGFloat(parts.count - 1)) * CGFloat(part.0) / total))
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 4)
    }
}

/// Quick look at one day's figures. Zero rows are left out, so it fits any kind of work.
private struct CalendarDayPreview: View {
    let date: Date
    let day: WorkDay

    var body: some View {
        let failed = day.cronRuns.filter(\.isFailure).count
        let rows: [(Ph, String, Int)] = [
            (.gitPullRequest, "PRs merged", day.pullRequests.count),
            (.checkCircle, "Tasks done", day.doneTasks.count),
            (.gitCommit, "Commits", day.commits.count),
            (.chatCircle, "Sessions", day.sessions.count),
            (.clockCounterClockwise, "Automations", day.cronRuns.count),
        ].filter { $0.2 > 0 }
        VStack(alignment: .leading, spacing: 8) {
            Text(date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                .dockFont(.rowTitle)
                .foregroundStyle(Color.dockPrimaryText)
            VStack(spacing: 5) {
                ForEach(rows, id: \.1) { icon, label, value in
                    HStack(spacing: 8) {
                        DockIcon(icon).dockFont(.metadata).foregroundStyle(Color.dockMetadataText).frame(width: 14)
                        Text(label).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                        Spacer(minLength: 12)
                        Text("\(value)").dockFont(.machineMetadata, weight: .semibold).foregroundStyle(
                            Color.dockPrimaryText)
                    }
                }
                if failed > 0 {
                    HStack {
                        Text("\(failed) failed").dockFont(.metadata).foregroundStyle(Color.dockWarning)
                        Spacer()
                    }
                }
            }
            if let first = day.firstAt, let last = day.lastAt, last > first {
                Text("\(first.formatted(.dateTime.hour().minute()))–\(last.formatted(.dateTime.hour().minute()))")
                    .dockFont(.machineMetadata)
                    .foregroundStyle(Color.dockMetadataText)
            }
            if let usage = day.usage, usage.inputTokens + usage.outputTokens > 0 {
                Text(
                    "\(UsageWorkspaceView.tokens(usage.inputTokens + usage.outputTokens)) tokens"
                        + (usage.estimatedCost > 0 ? " · \(UsageWorkspaceView.cost(usage.estimatedCost))" : "")
                )
                .dockFont(.machineMetadata)
                .foregroundStyle(Color.dockMetadataText)
            }
        }
        .dockPadding(12)
        .frame(width: 210, alignment: .leading)
    }
}
