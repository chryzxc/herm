import Charts
import SwiftUI

struct RichQuantitativeView: View {
    let data: RichBreakdown
    let style: RichBreakdown.Style
    @DockChromeTheme private var theme
    private var palette: DockThemePalette { DockThemePalette(theme: theme) }

    var body: some View {
        let items = style == .pareto ? data.items.sorted { $0.value > $1.value } : data.items
        let sums = items.reduce(into: [Double]()) { $0.append(($0.last ?? 0) + $1.value) }
        VStack(alignment: .leading, spacing: DockSpacing.group) {
            if let maximum = data.targetLabel {
                Text(maximum).dockFont(.metadata).foregroundStyle(palette.secondaryText)
            }
            switch style {
            case .gauges:
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 116))], spacing: DockSpacing.section) {
                    ForEach(items) { item in gauge(item) }
                }
            case .lollipop, .diverging:
                let maxValue = items.map { abs($0.value) }.max() ?? 0
                ForEach(items) { item in
                    VStack(spacing: DockSpacing.tight) {
                        reading(item)
                        track(maxValue > 0 ? item.value / maxValue : 0)
                    }
                }
            default:
                switch style {
                case .radar: radar
                case .boxplot: box
                case .waffle: waffle(sums)
                default: plot(items, sums)
                }
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: DockSpacing.control) {
                        if style == .waffle {
                            Circle().fill(palette.chartSeries(index, count: items.count)).frame(width: 9, height: 9)
                        } else if style != .boxplot {
                            Text("\(index + 1)").dockFont(.metadata).foregroundStyle(palette.secondaryText)
                        }
                        reading(item)
                        if style == .pareto || style == .waffle {
                            let share = (style == .pareto ? sums[index] : item.value) / data.total
                            Text("· " + share.formatted(.percent.precision(.fractionLength(0...1))))
                                .dockFont(.metadata).foregroundStyle(palette.secondaryText)
                        } else if style == .waterfall || style == .cumulative {
                            Text("→ " + sums[index].formatted(.number.precision(.significantDigits(1...10))))
                                .foregroundStyle(palette.secondaryText)
                        }
                    }.accessibilityElement(children: .combine)
                }
            }
        }.monospacedDigit().textSelection(.enabled)
    }

    private func reading(_ item: RichBreakdown.Item) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(item.label).foregroundStyle(palette.secondaryText)
            Spacer(minLength: DockSpacing.tight)
            Text(data.amount(item)).fontWeight(.semibold).multilineTextAlignment(.trailing)
        }
    }

    private func gauge(_ item: RichBreakdown.Item) -> some View {
        let fraction = item.value / (data.target ?? 1)
        return VStack(spacing: DockSpacing.tight) {
            ZStack(alignment: .bottom) {
                ZStack {
                    Circle().trim(from: 0.5, to: 1).stroke(palette.divider, lineWidth: 9)
                    Circle().trim(from: 0.5, to: 0.5 + fraction / 2).stroke(palette.accent, lineWidth: 9)
                }.frame(width: 100, height: 100).frame(height: 50, alignment: .top).accessibilityHidden(true)
                Text(data.amount(item)).dockFont(.rowTitle, weight: .semibold).lineLimit(1).minimumScaleFactor(0.7)
                    .frame(width: 86)
            }.padding(.top, DockSpacing.control)
            Text(item.label).dockFont(.metadata).foregroundStyle(palette.secondaryText)
        }.accessibilityElement(children: .combine)
    }

    private func track(_ fraction: Double) -> some View {
        GeometryReader { proxy in
            let width = max(0, proxy.size.width - 10)
            let origin = style == .diverging ? width / 2 : 0
            let length = fraction * (width - origin)
            ZStack(alignment: .leading) {
                DockMeterMark(tint: palette.divider).frame(height: 2)
                DockMeterMark(tint: fraction < 0 ? palette.destructive : palette.accent)
                    .frame(width: abs(length), height: style == .diverging ? 9 : 3)
                    .offset(x: 5 + origin + min(length, 0))
                if style == .diverging {
                    Rectangle().fill(palette.secondaryText).frame(width: 1, height: 15).offset(x: 5 + origin)
                } else {
                    Circle().fill(palette.accent).frame(width: 10, height: 10).offset(x: length)
                }
            }
        }.frame(height: 15).accessibilityHidden(true)
    }

    private func plot(_ items: [RichBreakdown.Item], _ sums: [Double]) -> some View {
        let maximum = items.map(\.value).max() ?? 0
        let scale = maximum > 0 ? maximum : 1
        let extent = sums.map { abs($0) }.max() ?? 0
        let divisor = extent > 0 ? extent : 1
        return VStack(alignment: .leading, spacing: DockSpacing.control) {
            if style != .step {
                Text(style == .pareto ? "Amount · cumulative share" : "Change · running total")
                    .dockFont(.metadata).foregroundStyle(palette.secondaryText)
            }
            Chart {
                RuleMark(y: .value("Zero", 0)).foregroundStyle(palette.divider)
                ForEach(items.indices, id: \.self) { i in
                    let x = PlottableValue.value("Position", String(i + 1))
                    let value = items[i].value
                    if style == .waterfall {
                        BarMark(
                            x: x, yStart: .value("Start", i == 0 ? 0 : sums[i - 1] / divisor),
                            yEnd: .value("End", sums[i] / divisor)
                        )
                        .foregroundStyle(value < 0 ? palette.destructive : palette.accent)
                    } else if style == .pareto {
                        BarMark(x: x, y: .value("Amount", value / data.total)).foregroundStyle(
                            palette.accent.opacity(0.4))
                        LineMark(x: x, y: .value("Cumulative", sums[i] / data.total)).symbol(.circle)
                            .foregroundStyle(palette.accent)
                    } else {
                        let y = PlottableValue.value("Level", style == .step ? value / scale : sums[i] / divisor)
                        AreaMark(x: x, y: y).interpolationMethod(style == .step ? .stepEnd : .linear)
                            .foregroundStyle(palette.accent.opacity(0.1))
                        LineMark(x: x, y: y).interpolationMethod(style == .step ? .stepEnd : .linear)
                            .symbol(.circle).foregroundStyle(palette.accent)
                    }
                }
            }
            .chartYAxis(.hidden).chartXAxis {
                AxisMarks(values: (1...items.count).map(String.init)) { _ in
                    AxisValueLabel().foregroundStyle(palette.secondaryText)
                }
            }.frame(height: 156).accessibilityHidden(true)
        }
    }

    private func waffle(_ sums: [Double]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 3), count: 10), spacing: 3) {
            ForEach(0..<100, id: \.self) { cell in
                let index = sums.firstIndex { ($0 / data.total * 100).rounded() > Double(cell) } ?? sums.count - 1
                RoundedRectangle(cornerRadius: min(3, theme.style.controlRadius))
                    .fill(palette.chartSeries(index, count: sums.count)).frame(height: 12)
            }
        }.frame(maxWidth: 360).accessibilityHidden(true)
    }

    private var radar: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = max(0, min(center.x, center.y) - 16)
            func point(_ i: Int, _ distance: Double) -> CGPoint {
                let angle = Double(i) * 2 * .pi / Double(data.items.count) - .pi / 2
                return CGPoint(x: center.x + cos(angle) * distance, y: center.y + sin(angle) * distance)
            }
            for level in 1...5 {
                var path = Path()
                for i in data.items.indices {
                    let fraction = level == 5 ? data.items[i].value / (data.target ?? 1) : Double(level) / 4
                    let p = point(i, radius * fraction)
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                    if level == 4 {
                        context.draw(Text("\(i + 1)").foregroundColor(palette.primaryText), at: point(i, radius + 12))
                    }
                }
                path.closeSubpath()
                if level == 5 { context.fill(path, with: .color(palette.accent.opacity(0.2))) }
                context.stroke(
                    path, with: .color(level == 5 ? palette.accent : palette.divider), lineWidth: level == 5 ? 2 : 1)
            }
        }.frame(height: 208).accessibilityHidden(true)
    }

    private var box: some View {
        Canvas { context, size in
            let values = data.items.map(\.value)
            guard values.count == 5, values[4] > values[0] else { return }
            let x = values.map { 2 + (($0 - values[0]) / (values[4] - values[0])) * max(0, size.width - 4) }
            context.fill(
                Path(CGRect(x: x[0], y: 31, width: x[4] - x[0], height: 2)), with: .color(palette.secondaryText))
            let rect = Path(CGRect(x: x[1], y: 8, width: x[3] - x[1], height: 48))
            context.fill(rect, with: .color(palette.accent.opacity(0.22)))
            context.stroke(rect, with: .color(palette.accent), lineWidth: 2)
            for i in [0, 2, 4] {
                let height: CGFloat = i == 2 ? 48 : 24
                context.fill(
                    Path(CGRect(x: x[i] - 1, y: 32 - height / 2, width: 2, height: height)),
                    with: .color(palette.primaryText))
            }
        }.frame(height: 64).accessibilityHidden(true)
    }
}
