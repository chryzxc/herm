import SwiftUI

extension RichBreakdown {
    var sharedWindow: Range<Double>? {
        guard let start = items.map(\.value).max(), let end = items.compactMap(\.second).min(), start < end else {
            return nil
        }
        return start..<end
    }
}

struct RichIntervalView: View {
    let data: RichBreakdown
    let style: RichBreakdown.Style
    @DockChromeTheme private var theme
    private var palette: DockThemePalette { DockThemePalette(theme: theme) }
    private var items: [RichBreakdown.Item] { data.items }

    var body: some View {
        let values = items.map(\.value) + items.compactMap(\.second)
        let low = style == .overlap || style == .weather ? values.min() ?? 0 : 0
        let high = values.max() ?? 0
        let span = high > low ? high - low : 1
        VStack(alignment: .leading, spacing: DockSpacing.group) {
            switch style {
            case .risk: matrix
            case .burndown: lines(scale: span)
            case .overlap:
                if let window = data.sharedWindow {
                    Text(
                        "Everyone free: \(RichBreakdown.time(window.lowerBound))–\(RichBreakdown.time(window.upperBound))"
                    )
                    .fontWeight(.semibold)
                } else {
                    Text("No shared time").fontWeight(.semibold)
                }
            case .tests:
                let failures = items.compactMap(\.second).reduce(0, +)
                Text("\(data.total.formatted()) passed · \(failures.formatted()) failed").fontWeight(.semibold)
            case .dumbbell: Text("Before → after").dockFont(.metadata).foregroundStyle(palette.secondaryText)
            default: EmptyView()
            }
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: DockSpacing.tight) {
                    HStack(alignment: .firstTextBaseline, spacing: DockSpacing.control) {
                        Text(item.label).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Text(data.amount(item)).dockFont(.metadata).multilineTextAlignment(.trailing)
                            .lineLimit(nil).fixedSize(horizontal: false, vertical: true).layoutPriority(1)
                            .foregroundStyle(palette.secondaryText)
                    }
                    if let other = item.second {
                        if style == .tests {
                            let fraction = item.value / (item.value + other)
                            DockProgressBar(
                                fraction: fraction, tint: palette.success, height: 6, track: palette.destructive)
                        } else if style != .risk && style != .burndown {
                            rail(start: item.value, end: other, low: low, span: span)
                        }
                    }
                }.accessibilityElement(children: .combine)
            }
        }.monospacedDigit().textSelection(.enabled)
    }

    private func rail(start: Double, end: Double, low: Double, span: Double) -> some View {
        Canvas { context, size in
            func x(_ value: Double) -> CGFloat { 6 + (value - low) / span * max(0, size.width - 12) }
            let a = x(start)
            let b = x(end)
            func segment(_ left: CGFloat, _ right: CGFloat, _ thickness: CGFloat, _ color: Color) {
                let rect = CGRect(x: left, y: (size.height - thickness) / 2, width: right - left, height: thickness)
                context.fill(Path(roundedRect: rect, cornerRadius: thickness / 2), with: .color(color))
            }
            segment(0, size.width, 2, palette.divider)
            if style == .overlap {
                segment(a, b, 8, palette.accent.opacity(0.3))
                if let common = data.sharedWindow {
                    segment(x(common.lowerBound), x(common.upperBound), 8, palette.accent)
                }
            } else {
                segment(min(a, b), max(a, b), 4, palette.accent.opacity(0.65))
                let first = Path(ellipseIn: CGRect(x: a - 4, y: 3, width: 8, height: 8))
                context.stroke(first, with: .color(palette.secondaryText), lineWidth: 1.5)
                context.fill(Path(ellipseIn: CGRect(x: b - 4, y: 3, width: 8, height: 8)), with: .color(palette.accent))
            }
        }.frame(height: 14).accessibilityHidden(true)
    }

    private var matrix: some View {
        VStack(alignment: .leading, spacing: DockSpacing.micro) {
            Text("Impact ↑").dockFont(.metadata).foregroundStyle(palette.secondaryText)
            ForEach((1...5).reversed(), id: \.self) { impact in
                HStack(spacing: DockSpacing.micro) {
                    Text("\(impact)").dockFont(.metadata).frame(width: 16)
                    ForEach(1...5, id: \.self) { likelihood in
                        let score = impact * likelihood
                        let count = items.filter { $0.value == Double(likelihood) && $0.second == Double(impact) }.count
                        Text(count == 0 ? "" : String(count)).fontWeight(.semibold)
                            .frame(maxWidth: .infinity, minHeight: 27)
                            .background(
                                DockThemeShape(cornerRadius: 4, role: .control)
                                    .fill(palette.accent.opacity(0.05 + Double(score) * 0.012))
                            )
                            .overlay {
                                if count > 0 { DockThemeShape(cornerRadius: 4, role: .control).stroke(palette.accent) }
                            }
                    }
                }
            }
            HStack(spacing: DockSpacing.micro) {
                Color.clear.frame(width: 16, height: 1)
                ForEach(1...5, id: \.self) { Text("\($0)").dockFont(.metadata).frame(maxWidth: .infinity) }
            }
            Text("Likelihood → · count per cell").dockFont(.metadata).foregroundStyle(palette.secondaryText)
        }.accessibilityHidden(true)
    }

    private func lines(scale: Double) -> some View {
        VStack(alignment: .leading, spacing: DockSpacing.tight) {
            Text("Work remaining · dashed line shows plan").dockFont(.metadata).foregroundStyle(palette.secondaryText)
            Canvas { context, size in
                let width = max(0, size.width - 12)
                for plan in [true, false] {
                    var path = Path()
                    for (i, item) in items.enumerated() {
                        let x = 6 + width * Double(i) / Double(max(1, items.count - 1))
                        let value = plan ? item.second ?? 0 : item.value
                        let point = CGPoint(x: x, y: 6 + (1 - value / scale) * (size.height - 12))
                        if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                        if !plan {
                            let marker = CGRect(x: x - 4, y: point.y - 4, width: 8, height: 8)
                            context.fill(Path(ellipseIn: marker), with: .color(palette.accent))
                        }
                    }
                    context.stroke(
                        path, with: .color(plan ? palette.secondaryText : palette.accent),
                        style: StrokeStyle(lineWidth: plan ? 1.5 : 2.5, lineJoin: .round, dash: plan ? [5, 4] : []))
                }
            }.frame(height: 128).accessibilityHidden(true)
        }
    }
}
