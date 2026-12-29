import Charts
import SwiftUI

/// Daily buckets cover conversation accounting, independently of background totals.
struct UsageDailyRollup: Equatable {
    struct Point: Identifiable, Equatable {
        let date: Date
        let cost: Double
        let cumulativeCost: Double
        var id: Date { date }
    }
    let points: [Point]
    let total: Double
    let peak: Point?
    var average: Double? { points.isEmpty ? nil : total / Double(points.count) }

    init(daily: [TokenUsageReport.Day]) {
        // A repeated bucket is a replacement, matching the heatmap's semantics.
        let rows = UsageInterval(daily, selection: nil).days
        var sum = 0.0
        points = rows.map { row in
            sum += row.estimatedCost
            return Point(date: row.day, cost: row.estimatedCost, cumulativeCost: sum)
        }
        total = sum
        peak = points.max { ($0.cost, $1.date) < ($1.cost, $0.date) }
    }
}

struct UsageDailyInsights: View {
    let usage: UsageInterval
    @Binding var selection: ClosedRange<Date>?

    var body: some View {
        let rollup = UsageDailyRollup(daily: usage.records)
        VStack(alignment: .leading, spacing: 12) {
            DockSectionLabel(title: "Conversation usage")
            if let average = rollup.average, let peak = rollup.peak {
                DockChipFlow(spacing: 8, hugsContent: true) {
                    endpoint(start: true)
                    endpoint(start: false)
                    Button("All days") { selection = nil }
                        .buttonStyle(.dockSecondary)
                        .disabled(usage.selection == nil)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 134), alignment: .leading)], spacing: 12) {
                    metric("Estimated cost (USD)", UsageWorkspaceView.cost(usage.cost))
                    metric("Average / reported day", UsageWorkspaceView.cost(average))
                    metric(
                        "Highest day · \(peak.date.formatted(.dateTime.month(.abbreviated).day()))",
                        UsageWorkspaceView.cost(peak.cost))
                    metric("Sessions", usage.sessions.formatted())
                    metric("API calls", usage.calls.formatted())
                    metric("Input tokens", usage.input.formatted())
                    metric("Output tokens", usage.output.formatted())
                    metric("Cache read tokens", usage.cache.formatted())
                    metric("Reasoning tokens in output", usage.reasoning.formatted())
                }
                Divider()
                Text("Cumulative estimated cost (USD)").dockFont(.control).foregroundStyle(Color.dockSecondaryText)
                Chart(rollup.points) { point in
                    PointMark(
                        x: .value("Date", point.date, unit: .day), y: .value("Cumulative USD", point.cumulativeCost)
                    )
                    .foregroundStyle(Color.dockReviewFill).symbolSize(28)
                    .accessibilityLabel(point.date.formatted(.dateTime.month(.wide).day()))
                    .accessibilityValue(UsageWorkspaceView.cost(point.cumulativeCost))
                }
                .usageDayAxis(usage.records)
                .frame(height: 110)
                Text(
                    "Reported days: \(rollup.points.count). Grouped by session start, excluding missing days and background work."
                )
                .dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("No conversation days reported. Refresh to check again.")
                    .dockFont(.body).foregroundStyle(Color.dockSecondaryText)
            }
        }
        .dockCard(padding: 14)
    }

    private func endpoint(start: Bool) -> some View {
        let bound = start ? usage.records.first?.day : usage.records.last?.day
        let label = start ? "From" : "Through"
        let date = bound?.formatted(.dateTime.month(.abbreviated).day()) ?? "—"
        return DockMenu("\(label) \(date)", icon: .calendarBlank) {
            ForEach(usage.days) { row in
                Button(row.day.formatted(date: .long, time: .omitted)) {
                    if start {
                        selection = row.day...max(row.day, usage.records.last?.day ?? row.day)
                    } else {
                        selection = min(row.day, usage.records.first?.day ?? row.day)...row.day
                    }
                }
                .accessibilityAddTraits(row.day == bound ? .isSelected : [])
            }
        }
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).dockFont(.body, weight: .semibold).monospacedDigit()
                .foregroundStyle(Color.dockPrimaryText)
            Text(label).dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
        }
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// The automatic axis otherwise suggests intraday observations for short selections.
    @ViewBuilder func usageDayAxis(_ days: [TokenUsageReport.Day]) -> some View {
        if days.count > 3 {
            self
        } else {
            chartXAxis {
                AxisMarks(values: days.map(\.day)) { tick in
                    AxisValueLabel(centered: true) {
                        if let date = tick.as(Date.self) {
                            Text(date, format: .dateTime.month(.abbreviated).day())
                                .dockFont(.machineMetadata).foregroundStyle(Color.dockMetadataText)
                        }
                    }
                }
            }
        }
    }
}
