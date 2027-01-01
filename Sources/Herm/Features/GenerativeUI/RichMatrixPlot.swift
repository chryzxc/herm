import Charts
import SwiftUI

/// Row-oriented charts share one unit and scale. Keep the original strings for exact readouts.
struct RichMatrixPlot: Sendable {
    enum Style: String, Sendable {
        case donut, range, heatmap

        var seriesCount: ClosedRange<Int> {
            switch self {
            case .donut: 1...1
            case .range: 2...2
            case .heatmap: 2...8
            }
        }
    }

    struct Row: Identifiable, Sendable {
        let id: String
        let label: String
        let text: [String]
        let values: [Double]
        let ordinal: Int
    }

    let style: Style
    let rows: [Row]
    let columns: [RichDataset.Column]
    let label: String
    let unit: String
    let minimum: Double
    let maximum: Double
    let total: Double

    init?(_ dataset: RichDataset, chart: RichDatasetChart) {
        guard let style = Style(rawValue: chart.style), style.seriesCount.contains(chart.series.count),
            (style == .donut ? 2...10 : 1...24).contains(dataset.rows.count),
            let key = dataset.columns.firstIndex(where: { $0.id == chart.label })
        else { return nil }
        let indices = chart.series.compactMap { id in dataset.columns.firstIndex { $0.id == id && $0.type == .number } }
        let columns = indices.map { dataset.columns[$0] }
        guard indices.count == chart.series.count, Set(columns.map(\.unit)).count == 1 else { return nil }
        var rows: [Row] = []
        for row in dataset.rows {
            guard row.values.count == dataset.columns.count else { return nil }
            let text = indices.map { row.values[$0] }
            let values = text.compactMap(Double.init)
            guard values.count == indices.count, values.allSatisfy(\.isFinite) else { return nil }
            if style == .range && values[0] > values[1] { return nil }
            rows.append(Row(id: row.id, label: row.values[key], text: text, values: values, ordinal: rows.count))
        }
        let values = rows.flatMap(\.values)
        guard RichIdentity.unique(rows.map { $0.label.trimmingCharacters(in: .whitespacesAndNewlines) }),
            let low = values.min(), let high = values.max(), (high - low).isFinite
        else { return nil }
        let total = style == .donut ? values.reduce(0, +) : 0
        if style == .donut && (low < 0 || total <= 0 || !total.isFinite) { return nil }
        self.style = style
        self.columns = columns
        self.rows = rows
        self.label = dataset.columns[key].title
        self.unit = columns[0].unit ?? ""
        self.minimum = low
        self.maximum = high
        self.total = total
    }

    func position(_ value: Double) -> Double {
        maximum == minimum ? 0.5 : (value - minimum) / (maximum - minimum)
    }
}

struct RichMatrixPlotView: View {
    let plot: RichMatrixPlot
    @Binding var selectedID: String
    @Environment(\.richGlance) private var glance
    @DockChromeTheme private var theme
    private var palette: DockThemePalette { DockThemePalette(theme: theme) }

    private var selected: RichMatrixPlot.Row? {
        glance ? nil : plot.rows.first { $0.id == selectedID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DockSpacing.control) {
            switch plot.style {
            case .donut:
                heading(plot.columns[0].title)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: DockSpacing.section) {
                        ring
                        shares.frame(minWidth: 230)
                    }
                    VStack(spacing: DockSpacing.group) {
                        ring
                        shares
                    }
                }
            case .range:
                heading(plot.columns.map(\.title).joined(separator: " – "))
                ForEach(plot.rows) { row in
                    selectable(row) { interval(row) }
                }
            case .heatmap:
                heading(plot.label)
                ViewThatFits(in: .horizontal) {
                    matrix(stacked: false)
                    matrix(stacked: true)
                    ScrollView(.horizontal) { matrix(stacked: false).padding(.bottom, DockSpacing.group) }
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .dockFont(.body)
        .foregroundStyle(palette.primaryText)
        .monospacedDigit()
    }

    private func heading(_ title: String) -> some View {
        Text(plot.unit.isEmpty ? title : "\(title) (\(plot.unit))")
            .dockFont(.body, weight: .semibold)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func selectable<Content: View>(
        _ row: RichMatrixPlot.Row, @ViewBuilder content: () -> Content
    ) -> some View {
        if glance {
            content()
        } else {
            Button {
                selectedID = selectedID == row.id ? "" : row.id
            } label: {
                HStack(spacing: DockSpacing.control) {
                    DockIcon(
                        selectedID == row.id ? .checkCircle : .circle, size: 14,
                        color: selectedID == row.id ? palette.accent : palette.metadataText)
                    content()
                }
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .accessibilityAddTraits(selectedID == row.id ? .isSelected : [])
        }
    }

    private func color(_ row: RichMatrixPlot.Row) -> Color {
        palette.chartSeries(row.ordinal, count: plot.rows.count)
    }

    private var ring: some View {
        Chart(plot.rows) { row in
            SectorMark(
                angle: .value(row.label, row.values[0] / plot.total),
                innerRadius: .ratio(0.71), angularInset: 1
            )
            .cornerRadius(min(3, theme.style.controlRadius))
            .foregroundStyle(color(row))
            .opacity(selected == nil || selectedID == row.id ? 1 : 0.35)
        }
        .frame(width: 158, height: 158)
        .overlay {
            VStack(spacing: DockSpacing.micro) {
                Text(selected?.label ?? "Total").dockFont(.metadata, weight: .medium).lineLimit(2)
                    .foregroundStyle(palette.secondaryText)
                Text(selected?.text[0] ?? plot.total.formatted(.number.precision(.significantDigits(1...12))))
                    .dockFont(.metric).lineLimit(1).minimumScaleFactor(0.6)
            }
            .frame(width: 94)
            .multilineTextAlignment(.center)
        }
        .accessibilityHidden(true)
    }

    private var shares: some View {
        VStack(spacing: DockSpacing.tight) {
            ForEach(plot.rows) { row in
                selectable(row) {
                    HStack(spacing: DockSpacing.control) {
                        Circle().fill(color(row)).frame(width: 8, height: 8).accessibilityHidden(true)
                        Text(row.label).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: DockSpacing.tight)
                        Text(row.text[0]).fontWeight(.semibold)
                        Text((row.values[0] / plot.total).formatted(.percent.precision(.fractionLength(0...1))))
                            .dockFont(.metadata).foregroundStyle(palette.secondaryText)
                            .frame(minWidth: 50, alignment: .trailing)
                    }
                }
            }
        }
    }

    private func interval(_ row: RichMatrixPlot.Row) -> some View {
        VStack(alignment: .leading, spacing: DockSpacing.tight) {
            HStack(alignment: .firstTextBaseline) {
                Text(row.label)
                Spacer(minLength: DockSpacing.control)
                Text(row.text.joined(separator: " – ")).fontWeight(.semibold)
            }
            .fixedSize(horizontal: false, vertical: true)
            GeometryReader { geometry in
                let width = max(0, geometry.size.width - 9)
                let start = width * plot.position(row.values[0])
                let end = width * plot.position(row.values[1])
                ZStack(alignment: .leading) {
                    Rectangle().fill(palette.divider).frame(height: 1)
                    DockMeterMark(tint: palette.accent.opacity(0.65))
                        .frame(width: end - start, height: 6).offset(x: start + 4.5)
                    Circle().frame(width: 9, height: 9).offset(x: start)
                    Circle().frame(width: 9, height: 9).offset(x: end)
                }
                .foregroundStyle(palette.accent)
            }.frame(height: 9).accessibilityHidden(true)
        }
        .padding(.vertical, DockSpacing.tight)
    }

    private func matrix(stacked: Bool) -> some View {
        let controlWidth = glance ? 0 : 14 + DockSpacing.control
        let layout =
            stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: DockSpacing.tight))
            : AnyLayout(HStackLayout(spacing: DockSpacing.tight))
        return VStack(spacing: DockSpacing.tight) {
            HStack(spacing: DockSpacing.tight) {
                if !stacked { Color.clear.frame(width: 120, height: 1) }
                ForEach(plot.columns) { column in
                    Text(column.title).dockFont(.metadata, weight: .semibold)
                        .multilineTextAlignment(.center)
                        .frame(minWidth: 64, maxWidth: .infinity)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.leading, stacked ? controlWidth : 0)
            ForEach(plot.rows) { row in
                selectable(row) {
                    layout {
                        Text(row.label).frame(width: stacked ? nil : 120 - controlWidth, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: DockSpacing.tight) {
                            ForEach(plot.columns.indices, id: \.self) { index in
                                let value = row.text[index]
                                Text(value)
                                    .frame(minWidth: 64, maxWidth: .infinity, minHeight: 30)
                                    .background(
                                        palette.heatmapTint(plot.position(row.values[index])),
                                        in: DockThemeShape(
                                            cornerRadius: theme.style.controlRadius, geometry: theme.style.geometry)
                                    )
                                    .accessibilityLabel("\(plot.columns[index].title) \(value)")
                            }
                        }
                    }
                }
            }
        }
    }
}
