import SwiftUI

/// A year of daily activity, one square per day, oldest week on the left.
struct UsageHeatmap: View, Equatable {
    @Environment(\.dockWorkspaceScale) private var workspaceScale
    let daily: [TokenUsageReport.Day]
    let open: ((Date) -> Void)?
    private let values: [Date: TokenUsageReport.Day]

    init(daily: [TokenUsageReport.Day], open: ((Date) -> Void)? = nil) {
        self.open = open
        self.daily = daily
        values = Dictionary(daily.map { (Calendar.current.startOfDay(for: $0.day), $0) }, uniquingKeysWith: { $1 })
    }
    private let themeRevision = DockThemeRuntime.revision
    private let today = Calendar.current.startOfDay(for: Date())
    @State private var metric: Metric = .tokens

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.themeRevision == rhs.themeRevision && lhs.daily == rhs.daily && lhs.today == rhs.today
    }

    enum Metric: String, CaseIterable, Identifiable {
        case tokens = "Tokens"
        case cost = "Cost"
        case calls = "API calls"
        var id: String { rawValue }
        func value(_ day: TokenUsageReport.Day) -> Double {
            switch self {
            case .tokens: Double(day.inputTokens + day.outputTokens)
            case .cost: day.estimatedCost
            case .calls: Double(day.apiCalls)
            }
        }
    }

    private static let weeks = 53
    private static let gap = 0.2  // fraction of a cell left as spacing
    private var labelHeight: CGFloat {
        ceil(DockTypography.size(.machineMetadata, scale: workspaceScale) * 1.5) + DockSpacing.micro
    }

    /// Only the first week starting in a month is a label candidate. A partial opening month
    /// must not shift its label into the next week, too close to the next month's name.
    nonisolated static func monthLabelX(
        day: Int, columnX: CGFloat, labelWidth: CGFloat, canvasWidth: CGFloat, previousEnd: CGFloat?
    ) -> CGFloat? {
        guard day <= 7 else { return nil }
        let x = min(columnX, canvasWidth - labelWidth)
        guard x >= 0, previousEnd.map({ x >= $0 + DockSpacing.micro }) ?? true else { return nil }
        return x
    }

    private var calendar: Calendar { .current }

    /// First day of the leftmost column.
    private var start: Date {
        let today = calendar.startOfDay(for: Date())
        let week = calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today
        return calendar.date(byAdding: .day, value: -7 * (Self.weeks - 1), to: week) ?? week
    }

    var body: some View {
        let start = start
        let peak = values.values.map(metric.value).max() ?? 0
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                DockSectionLabel(title: "Yearly activity")
                Spacer()
                HStack(spacing: 4) {
                    ForEach(Metric.allCases) { choice in
                        DockTabButton(title: choice.rawValue, isSelected: metric == choice) { metric = choice }
                    }
                }
                .dockTabTrack()
            }

            Color.clear
                .aspectRatio(Double(Self.weeks) / 7, contentMode: .fit)
                .padding(.top, labelHeight)
                .overlay { canvas(start: start, values: values, peak: peak) }
                .overlay { Hover(start: start, labelHeight: labelHeight, values: values, open: open) }

            if let open {
                DockMenu("Open reported day", icon: .calendarBlank) {
                    ForEach(values.keys.filter { $0 <= today }.sorted(by: >), id: \.self) { day in
                        Button(day.formatted(date: .long, time: .omitted)) { open(day) }
                    }
                }
            }
            Text("Main conversation only · days bucketed by session start · select a reported day for work")
                .dockFont(.metadata)
                .foregroundStyle(Color.dockMetadataText)
        }
        .dockCard(padding: 14)
    }

    private func canvas(start: Date, values: [Date: TokenUsageReport.Day], peak: Double) -> some View {
        Canvas { context, size in
            let pitch = size.width / Double(Self.weeks)
            let cell = pitch * (1 - Self.gap)
            let top = labelHeight
            let calendar = self.calendar
            let today = calendar.startOfDay(for: Date())
            var previousEnd: CGFloat?
            for week in 0..<Self.weeks {
                for row in 0..<7 {
                    guard let date = calendar.date(byAdding: .day, value: week * 7 + row, to: start), date <= today
                    else { continue }
                    let day = row == 0 ? calendar.component(.day, from: date) : nil
                    if let day, day <= 7 {
                        let label = context.resolve(
                            Text(date, format: .dateTime.month(.abbreviated)).font(
                                DockTypography.font(.machineMetadata, scale: workspaceScale)
                            ).foregroundStyle(Color.dockMetadataText))
                        let width = label.measure(in: size).width
                        if let x = Self.monthLabelX(
                            day: day, columnX: Double(week) * pitch,
                            labelWidth: width, canvasWidth: size.width, previousEnd: previousEnd)
                        {
                            context.draw(label, at: CGPoint(x: x, y: 0), anchor: .topLeading)
                            previousEnd = x + width
                        }
                    }
                    let rect = CGRect(x: Double(week) * pitch, y: top + Double(row) * pitch, width: cell, height: cell)
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: cell * 0.25),
                        with: .color(color(values[date].map(metric.value) ?? 0, peak: peak)))
                }
            }
        }
    }

    static func dayIndex(at point: CGPoint, pitch: CGFloat, labelHeight: CGFloat) -> Int? {
        let y = point.y - labelHeight
        guard pitch > 0, point.x >= 0, point.x < CGFloat(weeks) * pitch, y >= 0, y < 7 * pitch else { return nil }
        return Int(point.x / pitch) * 7 + Int(y / pitch)
    }

    /// Hover belongs to the overlay. Changing the highlighted day must not repaint a year's cells.
    private struct Hover: View {
        let start: Date
        let labelHeight: CGFloat
        let values: [Date: TokenUsageReport.Day]
        let open: ((Date) -> Void)?
        @State private var index: Int?

        var body: some View {
            GeometryReader { geometry in
                let pitch = geometry.size.width / CGFloat(UsageHeatmap.weeks)
                let cell = pitch * (1 - UsageHeatmap.gap)
                Color.clear
                    .overlay(alignment: .topLeading) {
                        if let index, let day = Calendar.current.date(byAdding: .day, value: index, to: start),
                            day <= Date()
                        {
                            RoundedRectangle(cornerRadius: cell * 0.25)
                                .stroke(Color.dockPrimaryText, lineWidth: 1)
                                .frame(width: cell, height: cell)
                                .offset(x: CGFloat(index / 7) * pitch, y: labelHeight + CGFloat(index % 7) * pitch)
                            UsageHeatmap.stats(day, values[day])
                                .dockHUDPanel()
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                                .allowsHitTesting(false)
                        }
                    }
                    .contentShape(Rectangle())
                    .accessibilityLabel("Yearly activity")
                    .accessibilityAction(named: "Open latest active day") {
                        if let day = values.keys.filter({ $0 >= start && $0 <= Date() }).max() { open?(day) }
                    }
                    .onTapGesture { point in
                        guard let index = UsageHeatmap.dayIndex(at: point, pitch: pitch, labelHeight: labelHeight),
                            let day = Calendar.current.date(byAdding: .day, value: index, to: start),
                            day <= Date(), values[day] != nil
                        else { return }
                        open?(day)
                    }
                    .onContinuousHover { phase in
                        let next: Int? =
                            switch phase {
                            case .active(let point):
                                UsageHeatmap.dayIndex(at: point, pitch: pitch, labelHeight: labelHeight)
                            case .ended: nil
                            }
                        if next != index { index = next }
                    }
            }
        }
    }

    private func color(_ value: Double, peak: Double) -> Color {
        guard value > 0, peak > 0 else { return Color.dockBorderLight }
        let tint: Color =
            switch metric {
            case .tokens, .calls: .dockInfoFill
            case .cost: .dockReviewFill
            }
        // Four steps of the metric's color, brightest at the peak.
        let level = min(3, Int(value / peak * 4))
        return tint.opacity(0.3 + 0.23 * Double(level))
    }

    private static func stats(_ date: Date, _ day: TokenUsageReport.Day?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(date, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
                .dockFont(.metadata, weight: .semibold)
                .foregroundStyle(Color.dockPrimaryText)
            if let day {
                Group {
                    Text(
                        "\(UsageWorkspaceView.tokens(day.inputTokens)) in · \(UsageWorkspaceView.tokens(day.outputTokens)) out"
                    )
                    Text(
                        "\(UsageWorkspaceView.tokens(day.cacheReadTokens)) cache · \(UsageWorkspaceView.tokens(day.reasoningTokens)) reasoning"
                    )
                    Text(
                        "\(day.sessions) sessions · \(day.apiCalls) calls · \(UsageWorkspaceView.cost(day.estimatedCost))"
                    )
                }
                .dockFont(.machineMetadata)
                .foregroundStyle(Color.dockSecondaryText)
            } else {
                Text("No activity")
                    .dockFont(.machineMetadata)
                    .foregroundStyle(Color.dockSecondaryText)
            }
        }
        .fixedSize()
        .dockPadding(10)
    }
}
