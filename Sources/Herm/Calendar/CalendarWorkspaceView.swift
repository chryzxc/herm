import AppKit
import SwiftUI

/// The Calendar destination: what is coming up. Mac events and reminders
/// (read-only, live from EventKit) beside Hermes' scheduled automation runs
/// and in-progress tasks, with actions that hand an item to Herm.
struct CalendarWorkspaceView: View, Equatable {
    let control: ControlCenterModel
    let inputs: Inputs
    var onOpenTask: (KanbanTaskSummary) -> Void = { _ in }
    var onOpenAutomations: () -> Void = {}
    private let themeRevision = DockThemeRuntime.revision
    @StateObject private var system: SystemCalendarService

    init(
        control: ControlCenterModel, onOpenTask: @escaping (KanbanTaskSummary) -> Void = { _ in },
        onOpenAutomations: @escaping () -> Void = {}
    ) {
        self.control = control
        self.inputs = Inputs(control: control)
        self.onOpenTask = onOpenTask
        self.onOpenAutomations = onOpenAutomations
        _system = StateObject(wrappedValue: SystemCalendarService(observesSystem: control.usesMacSources))
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.control === rhs.control && lhs.inputs == rhs.inputs && lhs.themeRevision == rhs.themeRevision
    }
    @State private var selected = Calendar.current.startOfDay(for: Date())
    @State private var selectedItemID: String?
    @State private var windowStart: Date?
    @State private var showTimeline = false
    @State private var prepItem: CalendarItem?
    @State private var actionStatus: String?
    @State private var query = ""
    @State private var itemFilter = CalendarAgenda.Filter.all
    @State private var showingDatePicker = false
    @AppStorage("dock.calendar.view") private var scopeRaw = CalendarViewScope.week.rawValue
    /// Calendar and list IDs the user hid, newline-separated. A local preference only.
    @AppStorage(SystemCalendarService.hiddenSourcesKey) private var hiddenRaw = ""
    /// Whether to read the Mac's Calendar and Reminders. Access is still asked
    /// only from an explicit tap, so on by default never prompts at launch.
    @AppStorage(SystemCalendarService.enabledKey) private var useSystem = true
    @Environment(\.chatContextRouter) private var router

    private let calendar = Calendar.current
    private var scope: CalendarViewScope { CalendarViewScope(rawValue: scopeRaw) ?? .week }
    private var scopeBinding: Binding<CalendarViewScope> { Binding(get: { scope }, set: { scopeRaw = $0.rawValue }) }
    private var hidden: Set<String> { Set(hiddenRaw.split(separator: "\n").map(String.init)) }
    private var today: Date { calendar.startOfDay(for: Date()) }

    /// Whole weeks, so the month grid's leading and trailing days are filled too.
    private var range: DateInterval {
        let unit: Calendar.Component = scope == .month ? .month : .weekOfYear
        let span = calendar.dateInterval(of: unit, for: selected) ?? DateInterval(start: selected, duration: 86_400 * 7)
        let start = calendar.dateInterval(of: .weekOfYear, for: span.start)?.start ?? span.start
        let lastDay = span.end.addingTimeInterval(-1)
        let end = calendar.dateInterval(of: .weekOfYear, for: lastDay)?.end ?? span.end
        return DateInterval(start: start, end: end)
    }

    @State private var projection: CalendarAgenda.Projection?

    private var isFiltering: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || itemFilter != .all
    }

    var body: some View {
        let range = range
        let request = CalendarAgenda.Request(
            inputs: CalendarAgenda.Inputs(
                events: control.usesMacSources && useSystem ? system.items : [], jobs: inputs.jobs, tasks: inputs.tasks,
                hiddenSources: hiddenRaw, today: today, range: range, calendar: calendar),
            query: query.trimmingCharacters(in: .whitespacesAndNewlines), filter: itemFilter)
        let displayed = projection.flatMap { previous in
            let inputs = previous.request.inputs
            return inputs.range == range && inputs.hiddenSources == hiddenRaw && (useSystem || inputs.events.isEmpty)
                ? previous : nil
        }
        let agenda = displayed?.visible ?? [:]
        VStack(alignment: .leading, spacing: 16) {
            toolbar
            searchControls
            GeometryReader { proxy in
                if proxy.size.width >= 1000 {
                    HStack(alignment: .top, spacing: 20) {
                        if scope == .agenda {
                            agendaList(agenda, loading: displayed == nil)
                        } else {
                            ScrollView {
                                calendarPane(displayed).frame(height: max(560, proxy.size.height))
                            }
                        }
                        detail(displayed).frame(width: 340)
                    }
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            if scope == .agenda {
                                agendaList(agenda, loading: displayed == nil).frame(height: 360)
                            } else {
                                calendarPane(displayed).frame(
                                    height: proxy.size.width < 560
                                        ? (scope == .month ? 440 : 490) : (scope == .month ? 600 : 540))
                            }
                            detail(displayed, stacked: true).frame(height: 380)
                        }
                    }
                }
            }
        }
        .dockPadding(.top, 4)
        .dockPadding(.bottom, 16)
        .frame(maxWidth: 1600, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: range) {
            guard control.usesMacSources else { return }
            system.setEnabled(useSystem)
            system.load(range)
        }
        .task(id: request) { await loadAgenda(request) }
        .onChange(of: useSystem) { _, enabled in if control.usesMacSources { system.setEnabled(enabled) } }
        // Access granted in System Settings shows up when Herm comes back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if control.usesMacSources { system.refresh() }
        }
        .onChange(of: scope) { _, _ in windowStart = nil }
        .onChange(of: selected) { _, day in
            if let windowStart, !calendar.isDate(windowStart, inSameDayAs: day) { self.windowStart = nil }
            if !(agenda[selected] ?? []).contains(where: { $0.id == selectedItemID }) {
                selectedItemID = nil
            }
            actionStatus = nil
        }
        .onChange(of: selectedItemID) { _, _ in actionStatus = nil }
        .dockSheet(item: $prepItem) { item in
            CalendarPrepSheet(item: item, control: control) {
                actionStatus = "Schedule confirmed by Hermes Agent. Execution is still pending."
            }
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                dateNavigation
                Spacer(minLength: 12)
                calendarControls
            }
            VStack(alignment: .leading, spacing: 12) {
                dateNavigation
                calendarControls
            }
        }
        .dockPadding(.bottom, 12)
        .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: DockLayout.hairline) }
    }

    private var dateNavigation: some View {
        let style = DockThemePalette(theme: DockThemeRuntime.current)
        return HStack(spacing: 8) {
            Button {
                showingDatePicker.toggle()
            } label: {
                HStack(spacing: 6) {
                    Text(selected.formatted(.dateTime.month(.wide).year()))
                        .dockFont(.pageTitle)
                    DockIcon(.caretDown, size: 10, color: .dockSecondaryText)
                }
            }
            .buttonStyle(.dockCompact)
            .fixedSize()
            .help("Jump to a date")
            .dockPopover(isPresented: $showingDatePicker) {
                DockDateGrid(
                    selection: Binding(
                        get: { selected },
                        set: {
                            selected = calendar.startOfDay(for: $0)
                            showingDatePicker = false
                        })
                )
                .dockPadding(16)
            }
            DockToolGroup {
                DockIconButton(icon: .caretLeft, label: "Previous \(scope == .month ? "month" : "week")", style: style)
                {
                    shift(-1)
                }
                DockIconButton(icon: .caretRight, label: "Next \(scope == .month ? "month" : "week")", style: style) {
                    shift(1)
                }
            }
            Button("Today") { selected = today }
                .buttonStyle(.dockCompact)
                .disabled(selected == today)
        }
    }

    private var calendarControls: some View {
        let style = DockThemePalette(theme: DockThemeRuntime.current)
        return HStack(spacing: 10) {
            DockTabBar(options: CalendarViewScope.allCases, selection: scopeBinding, title: \.rawValue)
            if control.usesMacSources {
                DockMenu(outlined: true) {
                    DockMenuSection("Mac") {
                        Toggle("Show Calendar & Reminders", isOn: useSystemBinding)
                    }
                    if !eventSources.isEmpty {
                        DockMenuSection("Calendars") { ForEach(eventSources) { sourceToggle($0) } }
                    }
                    if !reminderSources.isEmpty {
                        DockMenuSection("Reminders") { ForEach(reminderSources) { sourceToggle($0) } }
                    }
                } label: {
                    DockIconLabel("Calendars", icon: .funnel)
                }
                .fixedSize()
            }
            DockIconButton(icon: .arrowsClockwise, label: "Refresh calendar", hasBackground: false, style: style) {
                if control.usesMacSources { system.refresh() }
                control.refresh()
                control.refreshGlobalKanban()
            }
        }
        .fixedSize()
    }

    private var searchControls: some View {
        HStack(spacing: 10) {
            DockSearchField(
                placeholder: "Search this \(scope == .month ? "month" : "week")", text: $query,
                accessibilityDescription: "Search calendar titles, sources, and locations")
            DockMenu {
                ForEach(CalendarAgenda.Filter.allCases, id: \.self) { filter in
                    Button(filter.rawValue) { itemFilter = filter }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(itemFilter.rawValue)
                    DockIcon(.caretDown, size: 10, color: .dockSecondaryText)
                }
                .dockHoverInset()
            }
            .buttonStyle(.dockCompact)
            DockIconButton(icon: .arrowCounterClockwise, label: "Reset search and type filter", hasBackground: false) {
                query = ""
                itemFilter = .all
            }
            .disabled(!isFiltering)
        }
    }

    private func loadAgenda(_ request: CalendarAgenda.Request) async {
        let previous = projection
        if previous?.request.inputs == request.inputs, previous?.request.query != request.query {
            try? await Task.sleep(for: .milliseconds(120))
        }
        guard !Task.isCancelled else { return }
        let worker = Task.detached(priority: .userInitiated) { try CalendarAgenda.project(request, reusing: previous) }
        let result = await withTaskCancellationHandler {
            try? await worker.value
        } onCancel: {
            worker.cancel()
        }
        if let result, !Task.isCancelled { projection = result }
    }

    private func agendaList(_ agenda: [Date: [CalendarItem]], loading: Bool) -> some View {
        let emptyMessage = isFiltering ? "No matching items this week" : "Nothing scheduled this week"
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if agenda.isEmpty {
                    Text(loading ? "Loading calendar…" : emptyMessage)
                        .dockFont(.body, weight: .semibold)
                        .foregroundStyle(Color.dockSecondaryText)
                        .dockPadding(16)
                }
                ForEach(agenda.keys.sorted(), id: \.self) { day in
                    let items = agenda[day] ?? []
                    Section {
                        ForEach(items) { item in
                            agendaRow(item, day: day, last: item.id == items.last?.id)
                        }
                    } header: {
                        agendaDayHeader(day, count: items.count)
                    } footer: {
                        Color.clear.frame(height: 16).accessibilityHidden(true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func agendaRow(_ item: CalendarItem, day: Date, last: Bool) -> some View {
        agendaButton(item, day: day)
            .dockPadding(.horizontal, 12)
            .dockPadding(.bottom, last ? 12 : 0)
            .background { agendaDaySurface(day, last: last) }
    }

    private func agendaDayHeader(_ day: Date, count: Int) -> some View {
        Button {
            selected = day
        } label: {
            HStack {
                Text(day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                if day == today { Text("Today") }
                Spacer()
                Text("\(count) items")
            }
            .dockFont(.body, weight: .semibold)
        }
        .buttonStyle(.dockCompact)
        .dockPadding(12)
        .background { agendaDaySurface(day, first: true) }
    }

    @ViewBuilder
    private func agendaDaySurface(_ day: Date, first: Bool = false, last: Bool = false) -> some View {
        let radius = DockLayout.paneRadius
        let surface = UnevenRoundedRectangle(
            topLeadingRadius: first ? radius : 0,
            bottomLeadingRadius: last ? radius : 0,
            bottomTrailingRadius: last ? radius : 0,
            topTrailingRadius: first ? radius : 0
        )
        if first && day == selected {
            surface.dockSelectionFill(true, fallback: Color.dockSurface)
        } else {
            surface.fill(Color.dockSurface)
        }
    }

    private func agendaButton(_ item: CalendarItem, day: Date) -> some View {
        Button {
            selected = day
            selectedItemID = item.id
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Text(item.isAllDay ? "All day" : timeLabel(item))
                    .monospacedDigit().frame(width: 110, alignment: .leading)
                    .foregroundStyle(Color.dockSecondaryText)
                DockIcon(icon(item), size: 12, color: tint(item))
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).foregroundStyle(Color.dockPrimaryText)
                    Text(source(item)).foregroundStyle(Color.dockMetadataText)
                    KanbanTenantPill(tenant: item.kanbanTenant)
                }
                Spacer(minLength: 0)
                DockIcon(.caretRight, size: 10, color: .dockMetadataText)
            }
            .dockFont(.body)
            .multilineTextAlignment(.leading)
            .dockPadding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .help("Show this day's agenda and actions")
    }

    private var legend: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                legendLabel("Events", icon: .calendarBlank, color: DockCategoryTone.event.color)
                legendLabel("Reminders", icon: .checkCircle, color: DockCategoryTone.reminder.color)
                legendLabel("Agent runs", icon: .clockCounterClockwise, color: DockCategoryTone.automation.color)
                legendLabel("Kanban", icon: .kanban, color: DockCategoryTone.task.color)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 16) {
                    legendLabel("Events", icon: .calendarBlank, color: DockCategoryTone.event.color)
                    legendLabel("Reminders", icon: .checkCircle, color: DockCategoryTone.reminder.color)
                }
                HStack(spacing: 16) {
                    legendLabel("Agent runs", icon: .clockCounterClockwise, color: DockCategoryTone.automation.color)
                    legendLabel("Kanban", icon: .kanban, color: DockCategoryTone.task.color)
                }
            }
        }
        .help("Mac events and reminders use their calendar or list color when available.")
    }

    private func legendLabel(_ title: String, icon: Ph, color: Color) -> some View {
        HStack(spacing: 5) {
            DockIcon(icon, size: 12, color: color)
            Text(title).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
        }
        .fixedSize()
    }

    private func sourceToggle(_ source: SystemCalendarService.Source) -> some View {
        Toggle(
            source.title,
            isOn: Binding(
                get: { !hidden.contains(source.id) },
                set: { show in
                    var next = hidden
                    if show { next.remove(source.id) } else { next.insert(source.id) }
                    hiddenRaw = next.sorted().joined(separator: "\n")
                }
            ))
    }

    private var eventSources: [SystemCalendarService.Source] { system.sources.filter { !$0.isReminders } }
    private var reminderSources: [SystemCalendarService.Source] { system.sources.filter(\.isReminders) }

    /// Checked only while Mac events are actually readable. Checking it asks
    /// macOS for access right here, like Connect.
    private var useSystemBinding: Binding<Bool> {
        Binding(
            get: { useSystem && system.eventAccess == .granted },
            set: { enabled in
                useSystem = enabled
                guard enabled, !system.allGranted else { return }
                Task { await system.requestAccess() }
            })
    }

    private func shift(_ delta: Int) {
        let unit: Calendar.Component = scope == .month ? .month : .weekOfYear
        selected = calendar.date(byAdding: unit, value: delta, to: selected).map(calendar.startOfDay) ?? selected
    }

    // MARK: Grid

    private func eventNotice(_ displayed: CalendarAgenda.Projection) -> String? {
        guard control.usesMacSources else { return "Mac calendar events are unavailable on this gateway." }
        guard useSystem, system.eventAccess == .granted else {
            return "Event time unavailable. Enable Mac calendars and allow Calendar access to compare events."
        }
        guard system.loadedRange == range, displayed.request.inputs.events == system.items else {
            return "Loading calendar events…"
        }
        guard eventSources.contains(where: { !hidden.contains($0.id) }) else {
            return "No calendars enabled. Choose a source in Calendars to compare events."
        }
        return nil
    }

    @ViewBuilder
    private func calendarPane(_ displayed: CalendarAgenda.Projection?) -> some View {
        if scope == .week {
            if let displayed {
                CalendarWeekTracks(
                    projection: displayed, selected: selected, windowStart: windowStart,
                    eventNotice: eventNotice(displayed)
                ) { day, start in
                    selected = day
                    windowStart = start
                    selectedItemID = nil
                    showTimeline = false
                }
            } else {
                DockLoadingIndicator(size: 16).accessibilityLabel("Loading calendar")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                grid(displayed?.visible ?? [:])
                legend.dockPadding(.horizontal, 4)
            }
        }
    }

    private func grid(_ agenda: [Date: [CalendarItem]]) -> some View {
        let symbols = calendar.shortStandaloneWeekdaySymbols
        let ordered = Array(symbols[(calendar.firstWeekday - 1)...] + symbols[..<(calendar.firstWeekday - 1)])
        // Calendar arithmetic, not 86,400s steps, so DST weeks keep seven days.
        let count = calendar.dateComponents([.day], from: range.start, to: range.end).day ?? 0
        let days = (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: range.start) }
        let weeks = stride(from: 0, to: days.count, by: 7).map { Array(days[$0..<min($0 + 7, days.count)]) }
        let shape = DockThemeShape(cornerRadius: DockLayout.paneRadius)
        return GeometryReader { proxy in
            let rowHeight = (proxy.size.height - 34) / CGFloat(max(1, weeks.count))
            let cap = min(10, max(0, Int((rowHeight - 62) / 40)))
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(Array(ordered.enumerated()), id: \.offset) { _, symbol in
                        Text(symbol.uppercased()).frame(maxWidth: .infinity)
                    }
                }
                .dockFont(.sectionLabel)
                .tracking(0.6)
                .foregroundStyle(Color.dockMetadataText)
                .dockPadding(.vertical, 12)
                ForEach(weeks, id: \.first) { week in
                    HStack(spacing: 0) {
                        ForEach(Array(week.enumerated()), id: \.element) { column, day in
                            dayCell(day, items: agenda[day] ?? [], cap: cap, compact: proxy.size.width < 560)
                                .overlay(alignment: .leading) {
                                    if column > 0 { Color.dockBorderLight.frame(width: DockLayout.hairline) }
                                }
                        }
                    }
                    .frame(maxHeight: .infinity)
                    .overlay(alignment: .top) { Color.dockBorderLight.frame(height: DockLayout.hairline) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(shape.dockSurfaceFill(Color.dockSurface))
            .clipShape(shape)
            .overlay(shape.stroke(Color.dockBorderLight, lineWidth: DockLayout.hairline))
        }
    }

    private func dayCell(_ day: Date, items: [CalendarItem], cap: Int, compact: Bool) -> some View {
        let isToday = day == today
        let isSelected = day == selected
        let outside = scope == .month && !calendar.isDate(day, equalTo: selected, toGranularity: .month)
        return Button {
            selected = day
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("\(calendar.component(.day, from: day))")
                        .dockFont(.body, weight: isToday ? .bold : .medium).monospacedDigit()
                        .foregroundStyle(
                            isToday
                                ? Color.dockOnAccentText : (outside ? Color.dockMetadataText : Color.dockPrimaryText)
                        )
                        .frame(minWidth: 22, minHeight: 22)
                        .background { if isToday { Circle().fill(Color.dockAccent) } }
                    Spacer(minLength: 0)
                    if !items.isEmpty {
                        Text("\(items.count)")
                            .dockFont(.machineMetadata)
                            .foregroundStyle(Color.dockMetadataText)
                    }
                }
                .dockPadding(.bottom, 3)
                if compact {
                    HStack(spacing: 3) {
                        ForEach(items.prefix(3)) { item in
                            DockIcon(icon(item), size: 8, color: tint(item))
                        }
                    }
                } else {
                    ForEach(items.prefix(cap)) { chip($0) }
                    if items.count > cap {
                        Text("\(items.count - cap) more")
                            .dockFont(.metadata)
                            .foregroundStyle(Color.dockMetadataText)
                            .dockPadding(.leading, 4)
                    }
                }
            }
            .dockPadding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(
                isSelected ? Color.dockAccentMuted : (calendar.isDateInWeekend(day) ? Color.dockSurface2 : Color.clear)
            )
            .overlay(alignment: .top) {
                if isSelected { Color.dockAccent.frame(height: 2) }
            }
            .clipped()
            .opacity(outside ? 0.5 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(day.formatted(.dateTime.weekday(.wide).month().day())), \(items.count) items")
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }

    private func chip(_ item: CalendarItem) -> some View {
        let color = tint(item)
        return HStack(spacing: 5) {
            DockIcon(icon(item), size: 10, color: color)
            VStack(alignment: .leading, spacing: 0) {
                if !item.isAllDay {
                    Text(item.start.formatted(.dateTime.hour().minute()))
                        .dockFont(.metadata).monospacedDigit()
                        .foregroundStyle(Color.dockMetadataText)
                }
                Text(item.title)
                    .dockFont(.body, weight: .medium)
                    .foregroundStyle(Color.dockPrimaryText)
                    .lineLimit(1)
                KanbanTenantPill(tenant: item.kanbanTenant)
            }
        }
        .dockPadding(.vertical, 4)
        .dockPadding(.horizontal, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(color.opacity(0.08)))
    }

    // MARK: Detail

    private func detail(_ displayed: CalendarAgenda.Projection?, stacked: Bool = false) -> some View {
        let visible = displayed?.visible[selected] ?? []
        let window =
            scope == .week ? displayed?.workload[selected]?.windows.first { $0.interval.start == windowStart } : nil
        let dayItems = window.map { visible.filter($0.includes) } ?? visible
        let overlaps = displayed?.conflicts[selected] ?? []
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(selected.formatted(.dateTime.weekday(.wide)))
                        .dockFont(.body, weight: .semibold)
                        .foregroundStyle(Color.dockPrimaryText)
                    Text(selected.formatted(.dateTime.month(.wide).day()))
                        .dockFont(.body)
                        .foregroundStyle(Color.dockMetadataText)
                    Text(displayed == nil ? "Loading…" : "\(dayItems.count) \(dayItems.count == 1 ? "item" : "items")")
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockSecondaryText)
                }
                Spacer(minLength: 8)
                if let router {
                    Button("Plan in chat") {
                        guard let displayed else { return }
                        router.attach(
                            CalendarAgenda.dayContext(selected, items: displayed.full[selected] ?? []), to: nil)
                    }
                    .buttonStyle(.dockSecondary)
                    .disabled(displayed == nil)
                    .help("Start a new chat with this day's agenda attached")
                }
            }
            if let window, let displayed {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(CalendarWeekTracks.times(window.interval)).dockFont(.body, weight: .semibold)
                        if eventNotice(displayed) == nil {
                            let gap = window.longestGap.map(CalendarWeekTracks.times)
                            Text(gap.map { "Longest event gap: \($0)" } ?? "Events span this entire period")
                                .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer()
                    Button("Whole day") { windowStart = nil }.buttonStyle(.dockLink)
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if displayed != nil, window == nil {
                        DisclosureGroup("Timeline and briefing", isExpanded: $showTimeline) {
                            if showTimeline {
                                CalendarBriefing(
                                    control: control, day: selected, items: dayItems,
                                    openAutomation: onOpenAutomations
                                ) { item in
                                    selectedItemID = item.id
                                    showTimeline = false
                                }
                            }
                        }.disclosureGroupStyle(DockDisclosureGroupStyle()).dockPadding(.bottom, 8)
                    }
                    if displayed == nil {
                        DockLoadingIndicator(size: 16).accessibilityLabel("Loading calendar")
                    } else if dayItems.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            let emptyTitle = window == nil ? "Nothing scheduled" : "No timed items"
                            Text(isFiltering ? "No matching items" : emptyTitle)
                                .dockFont(.body, weight: .semibold)
                                .foregroundStyle(Color.dockPrimaryText)
                            Text(
                                window != nil
                                    ? "Choose Whole day to include all-day items and other times."
                                    : isFiltering
                                        ? "Clear filters to see the full day."
                                        : "Events, reminders, and Hermes runs for this day appear here."
                            )
                            .dockFont(.body)
                            .foregroundStyle(Color.dockMetadataText)
                        }
                        .dockPadding(.top, 4)
                    } else {
                        ForEach([true, false], id: \.self) { allDay in
                            let sectionItems = dayItems.filter { $0.isAllDay == allDay }
                            if !sectionItems.isEmpty {
                                Section {
                                    ForEach(sectionItems) { item in
                                        itemRow(item, overlaps: overlaps.contains(item.id))
                                    }
                                } header: {
                                    Text(allDay ? "All day" : "Schedule")
                                        .dockFont(.body, weight: .semibold)
                                        .foregroundStyle(Color.dockSecondaryText)
                                        .dockPadding(.top, allDay || !dayItems.contains(where: \.isAllDay) ? 0 : 16)
                                }
                            }
                        }
                    }
                    accessCard.dockPadding(.top, 16)
                }
            }
            .scrollIndicators(.hidden)
        }
        .dockPadding(stacked ? .top : .leading, 20)
        .frame(maxHeight: .infinity, alignment: .top)
        .overlay(alignment: stacked ? .top : .leading) {
            if stacked {
                Color.dockBorder.frame(height: DockLayout.paneDivider)
            } else {
                Color.dockBorder.frame(width: DockLayout.paneDivider)
            }
        }
    }

    @ViewBuilder
    private var accessCard: some View {
        if useSystem, !system.allGranted {
            // Each service is shown on its own: Reminders being allowed must not
            // hide that Calendar is not.
            VStack(alignment: .leading, spacing: 6) {
                Text("Connect your Mac calendar")
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                Text("Calendar: \(accessLabel(system.eventAccess)) · Reminders: \(accessLabel(system.reminderAccess))")
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockMetadataText)
                Text(
                    "See your events and reminders beside agent runs. Notch voice asks before adding a calendar block or reminder."
                )
                .dockFont(.body)
                .foregroundStyle(Color.dockSecondaryText)
                .fixedSize(horizontal: false, vertical: true)
                if let error = system.requestError {
                    Text(error)
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockWarning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    Button {
                        Task { await system.requestAccess() }
                    } label: {
                        DockActionLabel(
                            title: "Connect", pendingTitle: "Connecting…", isPending: system.isRequestingAccess)
                    }
                    .disabled(system.isRequestingAccess)
                    .buttonStyle(.dockPrimary)
                    Button("Not now") { useSystem = false }
                        .buttonStyle(.dockSecondary)
                        .help("Hide this. Turn it on later from the Calendars menu.")
                    Spacer(minLength: 8)
                    // Existing refusals are changed in System Settings.
                    if system.stillRefused {
                        Button("Privacy Settings") { SystemCalendarService.openPrivacySettings() }
                            .buttonStyle(.dockLink)
                            .help("Allow Herm under Calendars and Reminders in Privacy & Security.")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .dockPadding(.top, 16)
            .overlay(alignment: .top) { Color.dockBorderLight.frame(height: DockLayout.hairline) }
        }
    }

    private func accessLabel(_ access: SystemCalendarService.Access) -> String {
        switch access {
        case .granted: "allowed"
        case .notDetermined: "not connected"
        case .denied: "not allowed"
        }
    }

    private func itemRow(_ item: CalendarItem, overlaps: Bool) -> some View {
        let isSelected = item.id == selectedItemID
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                selectedItemID = isSelected ? nil : item.id
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    Text(item.isAllDay ? "All day" : item.start.formatted(.dateTime.hour().minute()))
                        .dockFont(.metadata)
                        .monospacedDigit()
                        .foregroundStyle(Color.dockSecondaryText)
                        .frame(width: 66, alignment: .leading)
                        .dockPadding(.top, 2)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.title)
                            .dockFont(.body, weight: .semibold)
                            .foregroundStyle(Color.dockPrimaryText)
                            .lineLimit(isSelected ? nil : 2)
                            .multilineTextAlignment(.leading)
                        KanbanTenantPill(tenant: item.kanbanTenant)
                        if overlaps {
                            Text("Overlaps another event")
                                .dockFont(.metadata)
                                .foregroundStyle(Color.dockWarning)
                        }
                        HStack(spacing: 5) {
                            DockIcon(icon(item), size: 11, color: tint(item))
                            Text(source(item)).lineLimit(1)
                        }
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockMetadataText)
                    }
                    Spacer(minLength: 0)
                    DockIcon(isSelected ? .caretUp : .caretDown, size: 10, color: Color.dockMetadataText)
                        .dockPadding(.top, 3)
                }
                .fixedSize(horizontal: false, vertical: true)
                .dockPadding(.vertical, 14)
                .dockPadding(.horizontal, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .accessibilityValue(isSelected ? "Expanded" : "Collapsed")
            if isSelected {
                itemPanel(item).dockPadding(.horizontal, 8).dockPadding(.bottom, 14)
            }
        }
        .background {
            DockThemeShape(cornerRadius: DockLayout.controlRadius)
                .dockSelectionFill(isSelected, fallback: isSelected ? Color.dockAccentMuted : Color.clear)
        }
        .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: DockLayout.hairline) }
    }

    private func itemPanel(_ item: CalendarItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !item.isAllDay { detailLine(.clockCounterClockwise, timeLabel(item)) }
            // A Group, so an item without details adds no empty gap.
            Group {
                if case .event(_, let location, let attendees, _) = item.kind {
                    if let location, !location.isEmpty { detailLine(.mapPin, location) }
                    if !attendees.isEmpty { detailLine(.users, attendees.joined(separator: ", ")) }
                }
                if let notes = item.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
                    Text(notes).dockFont(.body).foregroundStyle(Color.dockSecondaryText).lineLimit(4)
                }
            }
            // One row when it fits; the open link drops below otherwise.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    actions(item)
                    Spacer(minLength: 8)
                    openLink(item)
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) { actions(item) }
                    openLink(item)
                }
            }
            if let actionStatus {
                Text(actionStatus)
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockMetadataText)
                    .lineLimit(2)
            }
        }
        .dockPadding(.top, 10)
        .overlay(alignment: .top) { Color.dockBorderLight.frame(height: DockLayout.hairline) }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func actions(_ item: CalendarItem) -> some View {
        AttachToChatMenu(icon: true) { item.chatContext }
        switch item.kind {
        case .event, .reminder:
            createTaskButton(item)
            if !item.isAllDay {
                let canSchedule =
                    inputs.cronAvailable
                    && CalendarAgenda.prepSchedule(before: item.start, leadMinutes: 15) != nil
                Button(item.isEvent ? "Schedule prep…" : "Review action…") { prepItem = item }
                    .buttonStyle(.dockSecondary)
                    .disabled(!canSchedule)
                    .help(
                        inputs.cronAvailable
                            ? "Review a one-time request before scheduling it"
                            : "Automation control is unavailable through this Hermes gateway")
            }
        case .automation, .task:
            EmptyView()
        }
    }

    @ViewBuilder
    private func openLink(_ item: CalendarItem) -> some View {
        switch item.kind {
        case .event: Button("Open in Calendar") { SystemCalendarService.open(item) }.buttonStyle(.dockLink)
        case .reminder: Button("Open in Reminders") { SystemCalendarService.open(item) }.buttonStyle(.dockLink)
        case .automation: Button("Open Automations", action: onOpenAutomations).buttonStyle(.dockLink)
        case .task(let task): Button("Open task") { onOpenTask(task) }.buttonStyle(.dockLink)
        }
    }

    private func timeLabel(_ item: CalendarItem) -> String {
        if item.isAllDay { return "All day" }
        let start = item.start.formatted(.dateTime.hour().minute())
        guard let end = item.end, end > item.start else { return start }
        return "\(start)–\(end.formatted(.dateTime.hour().minute()))"
    }

    private func detailLine(_ icon: Ph, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            DockIcon(icon, size: 11, color: Color.dockMetadataText)
            Text(text).lineLimit(2)
        }
        .dockFont(.body)
        .foregroundStyle(Color.dockSecondaryText)
    }

    private func createTaskButton(_ item: CalendarItem) -> some View {
        DockAsyncButton("Create Kanban task") { await createTask(item) }
            .buttonStyle(.dockSecondary)
            .disabled(!inputs.kanbanCreateAvailable)
            .help(
                inputs.kanbanCreateAvailable
                    ? "Create a Hermes Kanban task from this item" : "Kanban is unavailable in this Hermes runtime")
    }

    private func createTask(_ item: CalendarItem) async {
        let created = await control.createKanbanTask(title: item.title, body: item.chatBody)
        actionStatus = created ? "Kanban task created." : (control.lastError ?? "Hermes did not create the task.")
    }

    private func icon(_ item: CalendarItem) -> Ph {
        switch item.kind {
        case .event: .calendarBlank
        case .reminder: .checkCircle
        case .automation: .clockCounterClockwise
        case .task: .kanban
        }
    }

    private func tint(_ item: CalendarItem) -> Color {
        switch item.kind {
        case .event: return item.color ?? DockCategoryTone.event.color
        case .reminder: return item.color ?? DockCategoryTone.reminder.color
        case .automation: return DockCategoryTone.automation.color
        case .task: return DockCategoryTone.task.color
        }
    }

    private func source(_ item: CalendarItem) -> String {
        switch item.kind {
        case .event(let calendar, _, _, _): calendar
        case .reminder(let list): list
        case .automation: "Projected run"
        case .task: "Kanban"
        }
    }
}

private enum CalendarViewScope: String, CaseIterable {
    case week = "Week"
    case month = "Month"
    case agenda = "Agenda"
}

/// One-time Hermes automation ahead of an event. Hermes reads an ISO
/// timestamp schedule as "run once".
private struct CalendarPrepSheet: View {
    let item: CalendarItem
    @ObservedObject var control: ControlCenterModel
    let onScheduled: () -> Void
    @State private var profile: String?
    @State private var bindingGeneration: UInt64
    @State private var gatewayName: String
    @State private var submitted = false
    @Environment(\.dismiss) private var dismiss
    @State private var lead = 30
    @State private var prompt: String
    @State private var isSaving = false
    @State private var error: String?

    init(item: CalendarItem, control: ControlCenterModel, onScheduled: @escaping () -> Void) {
        self.item = item
        self.control = control
        self.onScheduled = onScheduled
        _profile = State(initialValue: control.routineProfileID)
        _bindingGeneration = State(initialValue: control.clientBindingGeneration)
        _gatewayName = State(initialValue: control.dockModel?.gatewaySettings.name ?? "Current gateway")
        _prompt = State(
            initialValue: (item.isEvent
                ? "Prepare a short brief for this event. Do not contact attendees.\n\n"
                : "Prepare a draft for this reminder. Do not send it or modify the reminder.\n\n")
                + item.chatBody)
    }

    private var schedule: String? { CalendarAgenda.prepSchedule(before: item.start, leadMinutes: lead) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(
                isSaving
                    ? "Submitted · Awaiting confirmation"
                    : (submitted ? "Schedule unconfirmed" : "Draft · Schedule prep")
            )
            .dockFont(.pageTitle, weight: .semibold).foregroundStyle(Color.dockPrimaryText)
            Text("Account: \(profile ?? "Launch profile") · \(gatewayName)")
            Text("Recipients: local output only · \(TimeZone.current.identifier)")
            Text(item.start.addingTimeInterval(-Double(lead) * 60).formatted())
            Text("Hermes runs this once before \(item.title). It appears under Automations.")
                .dockFont(.body)
                .foregroundStyle(Color.dockSecondaryText)
                .fixedSize(horizontal: false, vertical: true)
            DockTabBar(options: [15, 30, 60], selection: $lead, title: { "\($0) min before" })
                .disabled(isSaving)
            TextEditor(text: $prompt)
                .disabled(isSaving)
                .dockFont(.body)
                .frame(minHeight: 160)
                .scrollContentBackground(.hidden)
                .dockPadding(6)
                .background(
                    RoundedRectangle(cornerRadius: DockLayout.controlRadius).dockSurfaceFill(
                        Color.dockControlSurface.opacity(0.6)))
            Text(error ?? (schedule == nil ? "That time has already passed. Pick a shorter lead." : " "))
                .dockFont(.metadata)
                .foregroundStyle(Color.dockWarning)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.dockSecondary)
                    .keyboardShortcut(.cancelAction)
                    .disabled(isSaving)
                Button(isSaving ? "Scheduling…" : "Schedule") { save() }
                    .buttonStyle(.dockPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(
                        schedule == nil || isSaving || submitted
                            || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .dockPadding(16)
        .frame(width: 480)
        .interactiveDismissDisabled(isSaving)
    }

    private func save() {
        guard !isSaving, !submitted, let schedule else { return }
        guard control.clientBindingGeneration == bindingGeneration, control.routineProfileID == profile else {
            error = "Destination changed. Reopen the item to review the new account."
            return
        }
        isSaving = true
        Task {
            guard control.clientBindingGeneration == bindingGeneration, control.routineProfileID == profile else {
                isSaving = false
                error = "Destination changed. Nothing was submitted."
                return
            }
            let confirmed = await control.createCron(
                name: "Prep: \(item.title)", schedule: schedule, prompt: prompt,
                configuration: CronConfigurationDraft(), profileID: profile)
            guard control.clientBindingGeneration == bindingGeneration, control.routineProfileID == profile else {
                isSaving = false
                submitted = true
                error = "Destination changed after submission. Check the original account before trying again."
                return
            }
            if confirmed {
                onScheduled()
                dismiss()
            } else {
                submitted = true
                error = (control.lastError ?? "No confirmation received.") + " Check Automations before trying again."
            }
            isSaving = false
        }
    }
}
