import SwiftUI

struct RichComparisonPlot: View {
    let data: RichBreakdown
    let style: RichBreakdown.Style
    @DockChromeTheme private var theme
    private var palette: DockThemePalette { DockThemePalette(theme: theme) }
    private var items: [RichBreakdown.Item] { data.items }
    private var maximum: Double {
        let peak =
            items.map { item in
                style == .stacked ? item.value + (item.second ?? 0) : max(item.value, item.second ?? 0)
            }.max() ?? 0
        return peak > 0 ? peak : 1
    }

    private var legend: String? {
        switch style {
        case .scatter: "X / Y"
        case .paired, .stacked: "A / B"
        case .pyramid: "Left / Right"
        case .gantt: "Start – end"
        case .band: "Lower – upper"
        case .bullet: "Actual / target"
        case .slope: "Before → after"
        case .ranks: "Previous → current"
        case .clock: "Local time · snapshot"
        case .invoice: "Quantity × price"
        case .capacity: "Used / capacity"
        default: nil
        }
    }

    var body: some View {
        let scale = maximum
        VStack(alignment: .leading, spacing: DockSpacing.group) {
            if let legend {
                HStack(spacing: DockSpacing.tight) {
                    if style == .paired || style == .stacked || style == .pyramid {
                        Circle().fill(palette.accent).frame(width: 9, height: 9)
                        Circle().fill(palette.secondaryText).frame(width: 9, height: 9)
                    }
                    Text(legend).dockFont(.metadata).foregroundStyle(palette.secondaryText)
                }
            }
            if style == .clock || style == .capacity {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 116))], spacing: DockSpacing.section) {
                    ForEach(items) { item in dial(item) }
                }
            } else {
                if [.scatter, .slope, .paired, .stacked, .histogram, .band].contains(style) {
                    plot(scale).frame(height: 158).accessibilityHidden(true)
                }
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    VStack(alignment: .leading, spacing: DockSpacing.tight) {
                        HStack(alignment: .firstTextBaseline, spacing: DockSpacing.control) {
                            if style == .scatter || style == .slope {
                                Circle().fill(palette.chartSeries(index, count: items.count)).frame(width: 9, height: 9)
                            }
                            Text(item.label).foregroundStyle(palette.secondaryText)
                            Spacer(minLength: 0)
                            if style == .stars { stars(item.value) }
                            Text(data.amount(item)).fontWeight(.medium).multilineTextAlignment(.trailing)
                            detail(item)
                        }
                        if style == .bullet || style == .gantt || style == .pyramid || style == .votes {
                            track(item, scale: scale)
                        }
                    }.accessibilityElement(children: .combine)
                }
                if style == .invoice || style == .votes {
                    Divider()
                    HStack {
                        Text(style == .votes ? "Total votes" : "Subtotal")
                        Spacer()
                        Text(style == .votes ? data.total.formatted() : price(items.reduce(0) { $0 + cost($1) }))
                    }.dockFont(.rowTitle, weight: .semibold)
                }
            }
        }.monospacedDigit().textSelection(.enabled)
    }

    private func cost(_ item: RichBreakdown.Item) -> Double { item.value * (item.second ?? 0) }
    private func price(_ value: Double) -> String {
        [value.formatted(.number.precision(.fractionLength(2...6))), data.unit].compactMap { $0 }.joined(separator: " ")
    }

    @ViewBuilder private func detail(_ item: RichBreakdown.Item) -> some View {
        switch style {
        case .invoice: Text("= " + price(cost(item))).fontWeight(.semibold)
        case .votes: Text((item.value / data.total).formatted(.percent.precision(.fractionLength(0...1))))
        case .ranks:
            let gain = item.value - (item.second ?? 0)
            Text(gain == 0 ? "—" : (gain > 0 ? "↑ " : "↓ ") + abs(gain).formatted())
                .foregroundStyle(gain > 0 ? palette.success : gain < 0 ? palette.destructive : palette.secondaryText)
                .frame(minWidth: 46, alignment: .trailing)
        default: EmptyView()
        }
    }

    private func stars(_ value: Double) -> some View {
        let row = HStack(spacing: 2) {
            ForEach(0..<5, id: \.self) { _ in Image(systemName: "star.fill").resizable().frame(width: 13, height: 13) }
        }
        return row.foregroundStyle(palette.divider).overlay {
            row.foregroundStyle(palette.accent).mask(alignment: .leading) {
                Rectangle().frame(width: max(0, min(73, value * 15 - min(1, value.rounded(.down)) * 2)))
            }
        }.accessibilityHidden(true)
    }

    private func track(_ item: RichBreakdown.Item, scale: Double) -> some View {
        GeometryReader { proxy in
            let width = max(0, proxy.size.width - 2)
            let a = width * (item.value / (style == .votes ? data.total : scale))
            let b = width * ((item.second ?? 0) / scale)
            ZStack(alignment: .leading) {
                DockMeterMark(tint: palette.divider.opacity(0.55))
                switch style {
                case .pyramid:
                    DockMeterMark(tint: palette.accent).frame(width: a / 2).offset(x: (width - a) / 2)
                    DockMeterMark(tint: palette.secondaryText).frame(width: b / 2).offset(x: width / 2 + 2)
                case .gantt:
                    DockMeterMark(tint: palette.accent).frame(width: b - a).offset(x: a)
                default:
                    DockMeterMark(tint: palette.accent).frame(width: a)
                    if style == .bullet {
                        Rectangle().fill(palette.primaryText).frame(width: 2, height: 16)
                            .background(Color.dockCanvas.padding(-1)).offset(x: b)
                    }
                }
            }
        }.frame(height: 9).accessibilityHidden(true)
    }

    private func dial(_ item: RichBreakdown.Item) -> some View {
        VStack(spacing: DockSpacing.tight) {
            ZStack {
                Circle().stroke(palette.divider, lineWidth: style == .clock ? 2 : 7)
                if style == .clock {
                    let minutes = item.second ?? 0
                    ForEach(0..<12, id: \.self) { tick in
                        Rectangle().fill(palette.secondaryText).frame(width: 1, height: 4)
                            .offset(y: -32).rotationEffect(.degrees(Double(tick * 30)))
                    }
                    DockMeterMark(tint: palette.primaryText).frame(width: 4, height: 20).offset(y: -10)
                        .rotationEffect(.degrees(item.value * 30 + minutes / 2))
                    DockMeterMark(tint: palette.accent).frame(width: 2, height: 28).offset(y: -14)
                        .rotationEffect(.degrees(minutes * 6))
                    Circle().fill(palette.primaryText).frame(width: 6, height: 6)
                } else {
                    let fraction = item.value / (item.second ?? 1)
                    Circle().trim(from: 0, to: fraction).stroke(palette.accent, lineWidth: 7).rotationEffect(
                        .degrees(-90))
                    Text(fraction.formatted(.percent.precision(.fractionLength(0...1))))
                        .fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.75)
                }
            }.frame(width: 76, height: 76).padding(4).accessibilityHidden(true)
            Text(item.label).dockFont(.metadata).foregroundStyle(palette.secondaryText)
            Text(data.amount(item)).dockFont(.rowTitle, weight: .semibold)
        }.accessibilityElement(children: .combine)
    }

    private func plot(_ scale: Double) -> some View {
        Canvas { context, size in
            let labels = [.paired, .stacked, .histogram, .band].contains(style)
            let width = max(0, size.width - 16)
            let height = size.height - (labels ? 34 : 16)
            let cell = width / Double(items.count)
            func y(_ value: Double) -> Double { 8 + height * (1 - value / scale) }
            func line(_ a: CGPoint, _ b: CGPoint, _ color: Color, _ weight: Double) {
                var path = Path()
                path.move(to: a)
                path.addLine(to: b)
                context.stroke(path, with: .color(color), lineWidth: weight)
            }
            for row in 0...4 {
                let level = 8 + height * Double(row) / 4
                line(CGPoint(x: 8, y: level), CGPoint(x: width + 8, y: level), palette.divider, 1)
            }
            var band = Path()
            for (i, item) in items.enumerated() {
                let x = 8 + Double(i) * cell
                let a = item.value
                let b = item.second ?? 0
                let color = palette.chartSeries(i, count: items.count)
                func dot(_ p: CGPoint) {
                    context.fill(
                        Path(ellipseIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)), with: .color(color))
                }
                func bar(_ offset: Double, _ fraction: Double, _ start: Double, _ end: Double, _ tint: Color) {
                    let rect = CGRect(
                        x: x + cell * offset, y: y(end), width: cell * fraction, height: y(start) - y(end))
                    context.fill(Path(rect), with: .color(tint))
                }
                if labels && cell > 28 {
                    let position = style == .band ? 8 + width * Double(i) / Double(items.count - 1) : x + cell / 2
                    let caption = Text(item.label).font(.caption).foregroundColor(palette.secondaryText)
                    let resolved = context.resolve(caption)
                    let length = resolved.measure(in: size).width
                    if length < cell - 4 {
                        context.draw(
                            resolved,
                            at: CGPoint(x: max(length / 2, min(size.width - length / 2, position)), y: height + 22))
                    }
                }
                switch style {
                case .scatter: dot(CGPoint(x: 8 + width * (a / scale), y: y(b)))
                case .slope:
                    let start = CGPoint(x: 8, y: y(a))
                    let end = CGPoint(x: 8 + width, y: y(b))
                    line(start, end, color, 2)
                    dot(start)
                    dot(end)
                case .paired:
                    bar(0.1, 0.38, 0, a, palette.accent)
                    bar(0.52, 0.38, 0, b, palette.secondaryText)
                case .stacked:
                    bar(0.12, 0.76, 0, a, palette.accent)
                    bar(0.12, 0.76, a, a + b, palette.secondaryText)
                case .histogram:
                    bar(0, 1, 0, a, palette.accent)
                    line(CGPoint(x: x, y: y(a)), CGPoint(x: x, y: y(0)), palette.divider, 1)
                case .band:
                    let p = CGPoint(x: 8 + width * Double(i) / Double(items.count - 1), y: y(b))
                    if i == 0 { band.move(to: p) } else { band.addLine(to: p) }
                default: break
                }
            }
            if style == .band {
                for i in items.indices.reversed() {
                    band.addLine(to: CGPoint(x: 8 + width * Double(i) / Double(items.count - 1), y: y(items[i].value)))
                }
                band.closeSubpath()
                context.fill(band, with: .color(palette.accent.opacity(0.22)))
                context.stroke(band, with: .color(palette.accent), lineWidth: 2)
            }
        }
    }
}
