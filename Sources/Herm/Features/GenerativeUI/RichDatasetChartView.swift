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
        VStack(alignment: .leading, spacing: 10) {
            if compact {
                chart.dockPadding(.top, 4)
            } else {
                GeometryReader { geometry in
                    ScrollView(.horizontal) {
                        // A glance can't scroll sideways, so its marks share the visible width instead.
                        chart.frame(
                            width: glance
                                ? geometry.size.width
                                : max(geometry.size.width, CGFloat(dataset.rows.count) * 72 + 40)
                        )
                        .dockPadding(.top, 4)
                        .dockPadding(.bottom, 12)
                    }
                    .scrollIndicators(.never)
                }.frame(height: 200)
            }
            if dataset.rows.isEmpty {
                Text("No data supplied.").dockFont(.metadata).foregroundStyle(palette.metadataText)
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
                            .frame(width: 7, height: 7)
                        Text(column.title + (column.unit.map { " (" + $0 + ")" } ?? ""))
                            .dockFont(.metadata)
                            .foregroundStyle(palette.secondaryText)
                    }.fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// Every category, or about eight evenly spaced ones when a glance squeezes many into its width.
    private var axisLabels: [String] {
        RichDatasetChartView.axisLabels(dataset.rows.map { $0.values[labelIndex] }, thinned: glance, compact: compact)
    }

    /// One series with few bars reads better with values on the marks than against the axis.
    private var annotatesBars: Bool {
        configuration.series.count == 1 && dataset.rows.count <= (compact ? 7 : 12)
    }

    private var chart: some View {
        let selection = glance && !compact ? nil : selectedRow
        return Chart {
            ForEach(configuration.series, id: \.self) { series in
                if let index = dataset.columns.firstIndex(where: { $0.id == series }) {
                    ForEach(dataset.rows) { row in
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
                                .lineStyle(StrokeStyle(lineWidth: 2))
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
                            .fixedSize(horizontal: false, vertical: true).foregroundStyle(palette.metadataText)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading) { _ in
                AxisGridLine().foregroundStyle(palette.divider.opacity(0.48))
                AxisValueLabel().foregroundStyle(palette.metadataText)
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
