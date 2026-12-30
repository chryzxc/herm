import Charts
import Combine
import SwiftUI

/// Each report follows its own gateway, including secondary gateways in the combined view.
struct UsageWorkspaceReport: View {
    let control: ControlCenterModel
    let availableWidth: CGFloat
    @State private var revision = 0

    var body: some View {
        let _ = revision
        UsageWorkspaceView(control: control, availableWidth: availableWidth)
            .equatable()
            .onReceive(control.usagePresentationChanges) { revision &+= 1 }
    }
}

struct UsageWorkspaceHost: View {
    let control: ControlCenterModel

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                UsageWorkspaceReport(control: control, availableWidth: min(1280, geometry.size.width - 32))
                    .id(ObjectIdentifier(control))
                    .frame(maxWidth: 1280, alignment: .topLeading)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .dockPadding(.horizontal, 16)
                    .dockPadding(.bottom, 16)
            }
            .clipped()
        }
    }
}

/// The Activity page's Spend tab: what Hermes has spent, read from its
/// `/api/analytics/usage` report. The Dock only draws; every figure is Hermes'.
struct UsageWorkspaceView: View, Equatable {
    @State private var selectedDay: Date?
    let control: ControlCenterModel
    let inputs: Inputs
    var availableWidth: CGFloat = 640
    private let themeRevision = DockThemeRuntime.revision

    init(control: ControlCenterModel, availableWidth: CGFloat = 640, inputs: Inputs? = nil) {
        self.control = control
        self.availableWidth = availableWidth
        self.inputs = inputs ?? Inputs(control: control)
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.control === rhs.control && lhs.inputs == rhs.inputs && lhs.availableWidth == rhs.availableWidth
            && lhs.themeRevision == rhs.themeRevision
    }

    static let reportDays = 30

    private var refreshState: ProjectionRefreshState? { inputs.usageRefresh }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            toolbar
            yearActivity

            if let report = inputs.report {
                UsageReportContent(
                    report: report, isWide: availableWidth >= 804,
                    providersRefreshing: inputs.providersRefresh?.isRefreshing == true
                )
                .equatable()
            } else if refreshState?.isRefreshing == true {
                message(
                    title: "Reading Hermes usage…", detail: "Hermes is totalling tokens and cost for the past 30 days.")
            } else if refreshState?.error != nil {
                message(title: "Usage unavailable", detail: "Refresh to try loading the past 30 days again.")
            } else {
                message(
                    title: "No usage report yet",
                    detail: "Usage comes from the Hermes web server. Start Hermes and refresh.")
            }

            if let usage = inputs.session { sessionSection(usage) }

            if let state = refreshState, !state.isRefreshing, let error = state.error {
                Text(state.isStale ? "Showing last successful data. \(error)" : error)
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockWarning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .dockPadding(.top, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { control.refreshSpend() }
    }

    private var yearActivity: some View {
        let state = inputs.yearRefresh
        return VStack(alignment: .leading, spacing: 8) {
            if let daily = inputs.year {
                UsageHeatmap(daily: daily) { selectedDay = $0 }.equatable()
                if let selectedDay {
                    HeatmapDayDetail(control: control, day: selectedDay) { self.selectedDay = nil }
                }
            } else {
                message(
                    title: state?.isRefreshing == true
                        ? "Reading yearly activity…"
                        : (state == nil && refreshState?.isRefreshing == true
                            ? "Yearly activity queued" : "Yearly activity unavailable"),
                    detail: "The heatmap loads after the 30-day spend report."
                )
            }
            if state?.isRefreshing != true, let error = state?.error {
                Text(state?.isStale == true ? "Showing last successful activity. \(error)" : error)
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockWarning)
            }
        }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        UsageToolbar(inputs: inputs, refresh: { control.refreshSpend(force: true) })
            .frame(minHeight: DockControlMetrics.hitTarget)
            .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: DockLayout.hairline) }
    }

    // MARK: Current session

    private func sessionSection(_ usage: SessionUsageSummary) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                DockSectionLabel(title: "Current session")
                Spacer()
                if let model = usage.model {
                    Text(model)
                        .dockFont(.machineMetadata)
                        .foregroundStyle(Color.dockMetadataText)
                }
            }
            if let percent = usage.contextPercent {
                HStack {
                    Text("Context window")
                        .dockFont(.body)
                        .foregroundStyle(Color.dockSecondaryText)
                    Spacer()
                    Text(
                        [usage.contextUsed.map(Self.tokens), usage.contextMax.map(Self.tokens)].compactMap { $0 }
                            .joined(separator: " / ") + " · " + Self.percent(percent)
                    )
                    .dockFont(.machineMetadata)
                    .foregroundStyle(Color.dockPrimaryText)
                }
                meter(percent / 100, tint: percent >= 80 ? .dockWarningFill : .dockAccent)
            }
            Text(
                "\(Self.tokens(usage.totalTokens)) tokens · \(Self.tokens(usage.inputTokens)) in · \(Self.tokens(usage.outputTokens)) out · \(usage.calls) calls"
            )
            .dockFont(.metadata)
            .foregroundStyle(Color.dockMetadataText)
        }
        .dockCard(padding: 14)
    }

    // MARK: Pieces

    private func meter(_ fraction: Double, tint: Color = .dockAccent) -> some View {
        DockProgressBar(fraction: fraction, tint: tint, minFill: 2)
    }

    private func message(title: String, detail: String) -> some View {
        DockEmptyState(title: title, detail: detail)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
    }

    static func tokens(_ value: Int) -> String {
        value.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)))
    }

    nonisolated static func cost(_ value: Double) -> String {
        // A literal "$": the USD currency style prints "US$" outside the US locale.
        "$" + value.formatted(.number.precision(.fractionLength(2)))
    }

    static func percent(_ value: Double) -> String {
        "\(value.formatted(.number.precision(.fractionLength(value < 10 ? 1 : 0))))%"
    }

    static func taskLabel(_ task: String) -> String {
        task.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

/// Only analytics inputs cross this boundary; unrelated control-center publications cannot rebuild charts.
struct UsageReportContent: View, Equatable {
    private let themeRevision = DockThemeRuntime.revision
    let report: TokenUsageReport
    let isWide: Bool
    var providersRefreshing = false
    private enum Detail: String, CaseIterable {
        case trends = "Cost & tokens"
        case models = "Models"
        case tools = "Tools & skills"
    }
    @State private var detail = Detail.trends
    @State private var ranking = UsageModelRanking.tokens
    @State private var modelQuery = ""
    @State private var expandedModels: Set<String> = []
    @State private var grouping: UsageCostGrouping = .models
    @State private var interval: ClosedRange<Date>?
    @State private var expandedShares: Set<String> = []

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.themeRevision == rhs.themeRevision && lhs.report == rhs.report && lhs.isWide == rhs.isWide
            && lhs.providersRefreshing == rhs.providersRefreshing
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 16) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    DockSectionLabel(title: "Past 30 days")
                    Spacer(minLength: 8)
                    DockTabBar(options: Detail.allCases, selection: $detail, title: \.rawValue)
                }
                DockOptionPicker(selection: $detail, options: Detail.allCases.map { ($0, $0.rawValue) })
                    .accessibilityLabel("30-day report")
                    .accessibilityValue(detail.rawValue)
            }
            switch detail {
            case .trends:
                let usage = UsageInterval(report.daily, selection: interval)
                spendOverview(report, usage: usage)
                UsageDailyInsights(usage: usage, selection: $interval)
                if grouping == .providers, let providers = report.costRankedProviders, providers.count > 1 {
                    UsageProviderComparison(providers: providers, days: report.days, stacked: !isWide)
                }
                UsageSpendTotals(report: report, isWide: isWide)
            case .models:
                modelsSection(report)
                if !report.tasks.isEmpty { tasksSection(report) }
            case .tools:
                let layout =
                    isWide
                    ? AnyLayout(HStackLayout(alignment: .top, spacing: 16))
                    : AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                layout {
                    shareSection(
                        title: "Tools", detail: "\(report.tools.reduce(0) { $0 + $1.count }.formatted()) calls",
                        rows: report.tools, tint: .dockInfo)
                    shareSection(
                        title: "Skills",
                        detail: "\(report.skillLoads.formatted()) loads · \(report.distinctSkills) distinct",
                        rows: report.skills, tint: .dockMerged)
                }
            }
        }
    }

    /// Align sub-rows with the model name past the disclosure icon.
    private let modelInset: CGFloat = 18

    // MARK: Spend overview

    private func spendOverview(_ report: TokenUsageReport, usage: UsageInterval) -> some View {
        let layout =
            isWide
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 28))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 24))
        return layout {
            UsageSpendSummary(report: report, grouping: $grouping, providersRefreshing: providersRefreshing)
                .frame(width: isWide ? 280 : nil)
            DailyUsageChart(daily: usage.days, interval: usage.selection, select: { interval = $0 }).equatable()
        }
        .dockPadding(18)
        .dockCard(padding: 0)
    }

    // MARK: Models & tasks

    private func rankedValue(_ model: TokenUsageReport.Model) -> String {
        switch ranking {
        case .tokens: UsageWorkspaceView.tokens(model.totalTokens)
        case .cost: model.estimatedCost > 0 ? UsageWorkspaceView.cost(model.estimatedCost) : "No per-token cost"
        case .calls: model.apiCalls.formatted()
        case .sessions: model.sessions.formatted()
        }
    }

    private func modelsSection(_ report: TokenUsageReport) -> some View {
        let models = ranking.rows(report.models, query: modelQuery)
        let peak = models.first.map(ranking.value) ?? 0
        let layout =
            isWide ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
        return LazyVStack(alignment: .leading, spacing: 12) {
            layout {
                DockSearchField(placeholder: "Search models or providers", text: $modelQuery)
                DockTabBar(options: UsageModelRanking.allCases, selection: $ranking, title: \.rawValue)
            }
            DockSectionLabel(title: "Models by \(ranking.rawValue.lowercased())", count: models.count)
            if models.isEmpty {
                Text(report.models.isEmpty ? "No models reported" : "No matching models")
                    .dockFont(.body).foregroundStyle(Color.dockMetadataText)
            }
            ForEach(models) { model in
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        if expandedModels.contains(model.id) {
                            expandedModels.remove(model.id)
                        } else {
                            expandedModels.insert(model.id)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            DockIcon(expandedModels.contains(model.id) ? .caretDown : .caretRight)
                                .dockFont(.metadata, weight: .semibold)
                                .foregroundStyle(Color.dockMetadataText)
                                .frame(width: 10)
                                .opacity(model.tasks.isEmpty ? 0 : 1)
                            Text(model.model)
                                .dockFont(.rowTitle)
                                .foregroundStyle(Color.dockPrimaryText)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text(rankedValue(model))
                                .fixedSize()
                                .dockFont(.machineMetadata)
                                .foregroundStyle(Color.dockPrimaryText)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.dockHover)
                    .disabled(model.tasks.isEmpty)

                    ForEach(model.providers, id: \.self) { provider in
                        ProviderLabel(provider)
                            .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .dockPadding(.leading, modelInset)
                    }
                    meter(
                        peak > 0 ? ranking.value(model) / peak : 0,
                        tint: ranking == .cost ? .dockReviewFill : .dockInfoFill
                    )
                    .dockPadding(.leading, modelInset)

                    Text(
                        "\(UsageWorkspaceView.tokens(model.inputTokens)) in · \(UsageWorkspaceView.tokens(model.outputTokens)) out · \(model.sessions) sessions · \(model.apiCalls.formatted()) calls · \(model.estimatedCost > 0 ? UsageWorkspaceView.cost(model.estimatedCost) : "no per-token cost")"
                    )
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockMetadataText)
                    .fixedSize(horizontal: false, vertical: true)
                    .dockPadding(.leading, modelInset)

                    if expandedModels.contains(model.id) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(model.tasks) { task in
                                taskLine(task)
                            }
                        }
                        .dockPadding(.leading, modelInset)
                        .dockPadding(.top, 2)
                    }
                }
                .dockPadding(.vertical, 4)
            }
        }
        .dockCard(padding: 14)
    }

    private func tasksSection(_ report: TokenUsageReport) -> some View {
        let maxTokens = max(1, report.tasks.map(\.totalTokens).max() ?? 1)
        return LazyVStack(alignment: .leading, spacing: 10) {
            HStack {
                DockSectionLabel(title: "Background work", count: report.tasks.count)
                Spacer()
                Text(
                    "\(UsageWorkspaceView.tokens(report.auxInputTokens + report.auxOutputTokens)) tokens · \(UsageWorkspaceView.cost(report.auxCost))"
                )
                .dockFont(.machineMetadata)
                .foregroundStyle(Color.dockMetadataText)
            }
            ForEach(report.tasks) { task in
                VStack(alignment: .leading, spacing: 4) {
                    taskLine(task)
                    meter(Double(task.totalTokens) / Double(maxTokens), tint: .dockMergedFill)
                }
            }
        }
        .dockCard(padding: 14)
    }

    private func taskLine(_ task: TokenUsageReport.Task) -> some View {
        HStack(spacing: 8) {
            Text(UsageWorkspaceView.taskLabel(task.task))
                .dockFont(.body)
                .foregroundStyle(Color.dockSecondaryText)
            Spacer(minLength: 8)
            Text(
                "\(UsageWorkspaceView.tokens(task.inputTokens)) in · \(UsageWorkspaceView.tokens(task.outputTokens)) out · \(task.apiCalls.formatted()) calls\(task.estimatedCost > 0 ? " · " + UsageWorkspaceView.cost(task.estimatedCost) : "")"
            )
            .dockFont(.machineMetadata)
            .foregroundStyle(Color.dockMetadataText)
            .lineLimit(1)
        }
    }

    // MARK: Tools & skills

    private func shareSection(title: String, detail: String, rows: [TokenUsageReport.Share], tint: Color) -> some View {
        let top = expandedShares.contains(title) ? rows : Array(rows.prefix(10))
        let maxShare = max(0.01, top.map(\.percentage).max() ?? 1)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                DockSectionLabel(title: title, count: rows.count)
                Spacer()
                Text(detail)
                    .dockFont(.machineMetadata)
                    .foregroundStyle(Color.dockMetadataText)
            }
            if top.isEmpty {
                Text("None in this range.")
                    .dockFont(.body)
                    .foregroundStyle(Color.dockSecondaryText)
            }
            ForEach(top) { row in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(row.name)
                            .dockFont(.body)
                            .foregroundStyle(Color.dockSecondaryText)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text("\(row.count.formatted()) · \(UsageWorkspaceView.percent(row.percentage))")
                            .dockFont(.machineMetadata)
                            .foregroundStyle(Color.dockMetadataText)
                    }
                    meter(row.percentage / maxShare, tint: tint)
                }
            }
            if rows.count > 10 {
                Button(expandedShares.contains(title) ? "Show less" : "Show all \(rows.count)") {
                    if expandedShares.contains(title) {
                        expandedShares.remove(title)
                    } else {
                        expandedShares.insert(title)
                    }
                }
                .buttonStyle(.dockCompact)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dockCard(padding: 14)
    }

    private func meter(_ fraction: Double, tint: Color) -> some View {
        DockProgressBar(fraction: fraction, tint: tint)
    }
}

/// Its own view so hover selection redraws only the chart, and SwiftUI skips
/// it entirely when unrelated control-center state changes.
private struct DailyUsageChart: View, Equatable {
    private let themeRevision = DockThemeRuntime.revision
    let daily: [TokenUsageReport.Day]
    let interval: ClosedRange<Date>?
    let select: (ClosedRange<Date>) -> Void
    @State private var metric: DailyMetric = .cost
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedDay: Date?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.themeRevision == rhs.themeRevision && lhs.daily == rhs.daily && lhs.interval == rhs.interval
    }

    enum DailyMetric: String, CaseIterable, Identifiable {
        case tokens = "Tokens"
        case cache = "Cache reads"
        case cost = "Cost"
        case calls = "API calls"
        var id: String { rawValue }
    }

    var body: some View {
        let selected = selectedDay.flatMap { day in daily.first { Calendar.current.isDate($0.day, inSameDayAs: day) } }
        return VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    DockSectionLabel(title: "Daily \(metric.rawValue.lowercased())")
                    Spacer()
                    DockTabBar(options: DailyMetric.allCases, selection: $metric, title: \.rawValue)
                }
                HStack {
                    DockSectionLabel(title: "Daily usage")
                    Spacer()
                    DockOptionPicker(selection: $metric, options: DailyMetric.allCases.map { ($0, $0.rawValue) })
                        .accessibilityLabel("Daily metric")
                        .accessibilityValue(metric.rawValue)
                }
            }

            if daily.isEmpty {
                Text("No daily usage reported. Refresh to check again.")
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockMetadataText)
            } else {
                Chart {
                    if let interval {
                        RuleMark(x: .value("Start", interval.lowerBound, unit: .day))
                            .foregroundStyle(Color.dockPrimaryText)
                        if interval.lowerBound != interval.upperBound {
                            RuleMark(x: .value("End", interval.upperBound, unit: .day))
                                .foregroundStyle(Color.dockPrimaryText)
                        }
                    }
                    ForEach(daily) { day in
                        let emphasis = interval?.contains(day.day) == false ? 0.4 : 1.0
                        switch metric {
                        case .tokens:
                            BarMark(x: .value("Day", day.day, unit: .day), y: .value("Tokens", day.inputTokens))
                                .foregroundStyle(by: .value("Kind", "Input"))
                                .opacity(emphasis)
                            BarMark(x: .value("Day", day.day, unit: .day), y: .value("Tokens", day.outputTokens))
                                .foregroundStyle(by: .value("Kind", "Output"))
                                .opacity(emphasis)
                        case .cache:
                            BarMark(
                                x: .value("Day", day.day, unit: .day), y: .value("Cache reads", day.cacheReadTokens)
                            )
                            .foregroundStyle(Color.dockMergedFill).opacity(emphasis)
                        case .cost:
                            BarMark(
                                x: .value("Day", day.day, unit: .day), y: .value("Estimated USD", day.estimatedCost)
                            )
                            .foregroundStyle(Color.dockReviewFill).opacity(emphasis)
                        case .calls:
                            BarMark(x: .value("Day", day.day, unit: .day), y: .value("API calls", day.apiCalls))
                                .foregroundStyle(Color.dockInfoFill).opacity(emphasis)
                        }
                    }
                    ForEach(daily) { day in
                        PointMark(x: .value("Day", day.day, unit: .day), y: .value("Reported", 0))
                            .symbolSize(interval?.contains(day.day) == true ? 32 : 9)
                            .foregroundStyle(Color.dockPrimaryText)
                            .accessibilityHidden(true)
                    }
                    if let selected {
                        RuleMark(x: .value("Day", selected.day, unit: .day))
                            .foregroundStyle(Color.dockBorderStrong)
                            .annotation(
                                position: .top, spacing: 4,
                                overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))
                            ) {
                                dayTooltip(selected)
                            }
                    }
                }
                .chartForegroundStyleScale([
                    "Input": Color.dockInfoFill,
                    "Output": Color.dockReviewFill.opacity(
                        DockThemeRuntime.current == .mono || DockThemeRuntime.current == .eInk ? 0.4 : 1),
                ])
                .chartLegend(metric == .tokens ? .visible : .hidden)
                .usageDayAxis(daily)
                .chartYAxis {
                    AxisMarks { value in
                        AxisGridLine().foregroundStyle(Color.dockBorderLight)
                        AxisValueLabel {
                            if let number = value.as(Double.self) {
                                Text(
                                    metric == .cost
                                        ? UsageWorkspaceView.cost(number) : UsageWorkspaceView.tokens(Int(number))
                                )
                                .dockFont(.machineMetadata)
                            }
                        }
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        Rectangle().fill(.clear).contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0).onChanged { drag in
                                    guard let frame = proxy.plotFrame, geometry[frame].contains(drag.startLocation),
                                        let start: Date = proxy.value(atX: drag.startLocation.x - geometry[frame].minX),
                                        let end: Date = proxy.value(atX: drag.location.x - geometry[frame].minX)
                                    else { return }
                                    let a = Calendar.current.startOfDay(for: start)
                                    let b = Calendar.current.startOfDay(for: end)
                                    if let range = UsageInterval.range(from: a, to: b, in: daily), range != interval {
                                        select(range)
                                    }
                                }
                            )
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let location):
                                    if let frame = proxy.plotFrame {
                                        let x = location.x - geometry[frame].origin.x
                                        let date = proxy.value(atX: x, as: Date.self)
                                        selectedDay = date.map { Calendar.current.startOfDay(for: $0) }
                                    }
                                case .ended:
                                    selectedDay = nil
                                }
                            }
                    }
                }
                .frame(height: 240)
                .dockPadding(.top, 28)
                .animation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.16), value: metric)

                Text("Select a day or drag across days. Dots mark reported session start days, including zero values.")
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockMetadataText)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 336, alignment: .topLeading)
    }

    private func dayTooltip(_ day: TokenUsageReport.Day) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(day.day, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                .dockFont(.metadata, weight: .semibold)
                .foregroundStyle(Color.dockPrimaryText)
            Group {
                Text(
                    "\(UsageWorkspaceView.tokens(day.inputTokens)) in · \(UsageWorkspaceView.tokens(day.outputTokens)) out"
                )
                Text(
                    "\(UsageWorkspaceView.tokens(day.cacheReadTokens)) cache · \(UsageWorkspaceView.tokens(day.reasoningTokens)) reasoning"
                )
                Text("\(day.sessions) sessions · \(day.apiCalls) calls · \(UsageWorkspaceView.cost(day.estimatedCost))")
            }
            .dockFont(.machineMetadata)
            .foregroundStyle(Color.dockSecondaryText)
        }
        .dockPadding(8)
        .dockHUDPanel()
    }
}

/// Report period, freshness and refresh for Usage.
struct UsageToolbar: View {
    let inputs: UsageWorkspaceView.Inputs
    let refresh: () -> Void

    private var refreshState: ProjectionRefreshState? { inputs.usageRefresh }
    private var isRefreshing: Bool {
        refreshState?.isRefreshing == true || inputs.yearRefresh?.isRefreshing == true
            || inputs.providersRefresh?.isRefreshing == true
    }

    var body: some View {
        HStack(spacing: 10) {
            Text("Past year · spend breakdown: past 30 days")
                .dockFont(.metadata)
                .foregroundStyle(Color.dockSecondaryText)

            Spacer(minLength: 8)

            if let lastSuccess = refreshState?.lastSuccess {
                Text("Updated \(lastSuccess, format: .dateTime.hour().minute())")
                    .dockFont(.machineMetadata)
                    .foregroundStyle(refreshState?.isStale == true ? Color.dockWarning : Color.dockMetadataText)
                    .lineLimit(1)
            }

            DockIconButton(
                icon: .arrowsClockwise,
                label: isRefreshing ? "Refreshing usage" : "Refresh usage",
                isBusy: isRefreshing, hasBackground: false,
                style: DockThemePalette(theme: DockThemeRuntime.current)
            ) {
                refresh()
            }
        }
    }
}
