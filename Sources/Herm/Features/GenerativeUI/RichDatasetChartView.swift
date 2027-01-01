import Charts
import SwiftUI

struct RichDatasetChartView: View {
    let dataset: RichDataset
    let configuration: RichDatasetChart
    @ObservedObject var state: RichArtifactPresentationState

    var body: some View {
        RichDatasetPlot(
            dataset: dataset, configuration: configuration,
            selectedID: state.selection(RichSelectionIdentity.dataset(dataset.id)))
    }

    nonisolated static let rowWidth: CGFloat = 72

    nonisolated static func visibleRows(count: Int, offset: CGFloat, width: CGFloat) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        // Advance one block at a time, keeping a spare block on both sides of the viewport.
        let block = 12
        let first = Int(min(max(0, offset / rowWidth), CGFloat(count - 1))) / block * block
        let visible = Int(min(CGFloat(count), ceil(max(0, width) / rowWidth)))
        return max(0, first - block)..<min(count, first + block * 2 + visible)
    }

    nonisolated static func axisLabels(_ labels: [String], thinned: Bool, compact: Bool = false) -> [String] {
        guard compact || (thinned && labels.count > 12) else { return labels }
        let limit = compact ? 5 : 8
        let step = max(1, (labels.count + limit - 1) / limit)
        return labels.enumerated().filter { $0.offset % step == 0 }.map(\.element)
    }
}

/// The caller owns selection. A result peek never opens the artifact's presentation store.
struct RichDatasetPlot: View {
    let dataset: RichDataset
    let configuration: RichDatasetChart
    @Binding var selectedID: String
    var compact = false
    @State private var selectedLabel: String?
    @Environment(\.richGlance) private var glance
    @DockChromeTheme private var theme
    private var palette: DockThemePalette { DockThemePalette(theme: theme) }
    private var labelIndex: Int { dataset.columns.firstIndex { $0.id == configuration.label } ?? 0 }
    private var selectedRow: RichDataset.Row? {
        dataset.rows.first { $0.id == selectedID }
    }
    var body: some View {
        if let plot = RichMatrixPlot(dataset, chart: configuration) {
            RichMatrixPlotView(plot: plot, selectedID: $selectedID)
        } else {
            cartesianPlot
        }
    }

    private var cartesianPlot: some View {
        VStack(alignment: .leading, spacing: DockSpacing.group) {
            if compact {
                chart(dataset.rows[...]).dockPadding(.top, 4)
            } else {
                GeometryReader { geometry in
                    ScrollView(.horizontal) {
                        scrollingChart(width: geometry.size.width)
                            .dockPadding(.top, 4)
                            .dockPadding(.bottom, 12)
                    }
                    .scrollIndicators(.never)
                }.frame(height: 200)
            }
            if dataset.rows.isEmpty {
                Text("No data supplied.").dockFont(.metadata).foregroundStyle(palette.secondaryText)
            } else if glance {
                if showsLegend { legend }
            } else {
                inspector
            }
        }
    }

    private var showsLegend: Bool {
        configuration.series.count > 1
            || dataset.columns.contains {
                configuration.series.contains($0.id) && ($0.unit != nil || $0.title != "Value")
            }
    }

    @ViewBuilder private var inspector: some View {
        let picker = DockOptionPicker(
            label: "Inspect", selection: $selectedID,
            options: [("", "Choose a row")] + dataset.rows.map { ($0.id, $0.values[labelIndex]) }
        )
        if showsLegend {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DockSpacing.group) {
                    legend.frame(minWidth: 150)
                    picker.fixedSize()
                }
                VStack(alignment: .leading, spacing: DockSpacing.control) {
                    legend
                    picker
                }
            }
        } else {
            picker.frame(maxWidth: .infinity, alignment: .trailing)
        }
        if let row = selectedRow {
            Text(
                zip(dataset.columns, row.values).map { "\($0.title): \($1)\($0.unit.map { " " + $0 } ?? "")" }
                    .joined(separator: " · ")
            )
            .dockFont(.metadata).monospacedDigit()
            .foregroundStyle(palette.secondaryText).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var legend: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 140), alignment: .leading)],
            alignment: .leading, spacing: 8
        ) {
            ForEach(Array(configuration.series.enumerated()), id: \.element) { offset, series in
                if let column = dataset.columns.first(where: { $0.id == series }) {
                    HStack(spacing: 5) {
                        Circle().fill(palette.chartSeries(offset, count: configuration.series.count))
                            .frame(width: 8, height: 8).accessibilityHidden(true)
                        Text(column.title + (column.unit.map { " (" + $0 + ")" } ?? ""))
                            .dockFont(.metadata)
                            .foregroundStyle(palette.secondaryText)
                    }.fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// Keep the full scale and scroll distance while limiting the marks built for dense plots.
    @ViewBuilder private func scrollingChart(width: CGFloat) -> some View {
        let count = dataset.rows.count
        let fullWidth = max(width, CGFloat(count) * RichDatasetChartView.rowWidth + 40)
        if !glance, count > 64, let domain = denseDomain() {
            ChartViewport(count: count, width: width) { range in
                chart(dataset.rows[range])
                    .chartXScale(domain: domain.labels)
                    .chartYScale(domain: domain.bounds)
                    .frame(width: fullWidth)
            }
        } else {
            chart(dataset.rows[...]).frame(width: glance ? width : fullWidth)
        }
    }

    // Repeated categories or missing line points break the one-band-per-row mapping.
    private func denseDomain() -> (labels: [String], bounds: ClosedRange<Double>)? {
        let index = labelIndex
        let labels = dataset.rows.map { $0.values[index] }
        guard Set(labels).count == labels.count else { return nil }
        var low = 0.0
        var high = 0.0
        for series in configuration.series {
            guard let column = dataset.columns.firstIndex(where: { $0.id == series }) else { return nil }
            for row in dataset.rows {
                guard let value = Double(row.values[column]), value.isFinite else { return nil }
                low = min(low, value)
                high = max(high, value)
            }
        }
        return (labels, low...(high > low ? high : 1))
    }

    /// One series with few bars reads better with values on the marks than against the axis.
    private var annotatesBars: Bool {
        configuration.series.count == 1 && dataset.rows.count <= (compact ? 7 : 12)
    }

    private func chart(_ rows: ArraySlice<RichDataset.Row>) -> some View {
        let selection = glance && !compact ? nil : selectedRow
        let axisLabels = RichDatasetChartView.axisLabels(
            rows.map { $0.values[labelIndex] }, thinned: glance, compact: compact)
        return Chart {
            ForEach(configuration.series, id: \.self) { series in
                if let index = dataset.columns.firstIndex(where: { $0.id == series }) {
                    ForEach(rows) { row in
                        if let value = Double(row.values[index]) {
                            if configuration.style == "area" {
                                AreaMark(
                                    x: .value(dataset.columns[labelIndex].title, row.values[labelIndex]),
                                    y: .value(dataset.columns[index].title, value)
                                )
                                .foregroundStyle(
                                    LinearGradient(
                                        colors: [
                                            palette.accent.opacity(0.38),
                                            palette.accent.opacity(0.04),
                                        ],
                                        startPoint: .top, endPoint: .bottom))
                            }
                            if configuration.style == "line" || configuration.style == "area" {
                                LineMark(
                                    x: .value(dataset.columns[labelIndex].title, row.values[labelIndex]),
                                    y: .value(dataset.columns[index].title, value)
                                )
                                .foregroundStyle(by: .value("Series", series))
                                .symbol(by: .value("Series", series))
                                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                            } else if configuration.style == "point" {
                                PointMark(
                                    x: .value(dataset.columns[labelIndex].title, row.values[labelIndex]),
                                    y: .value(dataset.columns[index].title, value)
                                )
                                .foregroundStyle(by: .value("Series", series))
                                .symbol(by: .value("Series", series))
                                .symbolSize(45)
                            } else {
                                BarMark(
                                    x: .value(dataset.columns[labelIndex].title, row.values[labelIndex]),
                                    y: .value(dataset.columns[index].title, value)
                                )
                                .foregroundStyle(by: .value("Series", series))
                                .position(by: .value("Series", series))
                                .cornerRadius(min(3, theme.style.controlRadius))
                                .opacity(selection != nil && row.id != selectedID ? 0.55 : 1)
                                .annotation(position: value < 0 ? .bottom : .top, spacing: 3) {
                                    if annotatesBars && (!compact || row.values[index].count <= 4) {
                                        Text(row.values[index]).dockFont(.metadata).monospacedDigit()
                                            .fontWeight(compact && row.id == selectedID ? .semibold : nil)
                                            .foregroundStyle(palette.secondaryText)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            // Bar selection uses contrast so a vertical rule never obscures the value label.
            if configuration.style != "bar", let selection {
                RuleMark(x: .value("Selected", selection.values[labelIndex]))
                    .foregroundStyle(palette.secondaryText)
            }
        }
        .chartForegroundStyleScale(
            domain: configuration.series,
            range: configuration.series.indices.map {
                palette.chartSeries($0, count: configuration.series.count)
            }
        )
        .chartLegend(.hidden)
        .chartXSelection(value: $selectedLabel)
        .chartXAxis {
            AxisMarks(values: axisLabels) { value in
                AxisValueLabel {
                    if let label = value.as(String.self) {
                        Text(label).lineLimit(2).multilineTextAlignment(.center).frame(width: compact ? 44 : 68)
                            .fixedSize(horizontal: false, vertical: true).foregroundStyle(palette.secondaryText)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { _ in
                AxisGridLine().foregroundStyle(palette.divider)
                AxisValueLabel().foregroundStyle(palette.secondaryText)
            }
        }
        .frame(height: compact ? 108 : 184)
        .onChange(of: selectedLabel) { _, value in
            if let row = dataset.rows.first(where: { $0.values[labelIndex] == value }) {
                selectedID = row.id
            }
        }
    }
}

/// Own scrolling state below the domain calculation, inspector and full row picker.
private struct ChartViewport<Content: View>: View {
    let count: Int
    let width: CGFloat
    @ViewBuilder let content: (Range<Int>) -> Content
    @State private var range: Range<Int>?

    var body: some View {
        let initial = RichDatasetChartView.visibleRows(count: count, offset: 0, width: width)
        content(range.flatMap { $0.upperBound <= count ? $0 : nil } ?? initial)
            .onGeometryChange(for: Range<Int>.self) { [count, width] geometry in
                let offset = -geometry.frame(in: .scrollView(axis: .horizontal)).minX
                return RichDatasetChartView.visibleRows(count: count, offset: offset, width: width)
            } action: {
                range = $0
            }
    }
}
