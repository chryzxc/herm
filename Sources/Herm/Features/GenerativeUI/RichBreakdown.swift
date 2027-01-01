import SwiftUI

struct RichBreakdown: Codable, Equatable, Sendable {
    struct Item: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let label: String
        let value: Double
        var second: Double?
    }

    let items: [Item]
    enum Style: String, Codable, Sendable {
        case overlap, weather, risk, tests, burndown, dumbbell
        case split, scale, unitPrice, basket, budget, focus, standings, summary
        case scatter, slope, paired, stacked, bullet, pyramid, gantt, band, capacity, invoice, histogram, ranks, stars,
            votes, clock
        case bars, funnel, goals, composition
        case waterfall, diverging, lollipop, pareto, waffle, gauges, radar, step, cumulative, boxplot
    }
    var unit: String?
    var style: Style?
    var target: Double?

    var total: Double { items.reduce(0) { $0 + $1.value } }

    func validate() -> Bool {
        guard
            !items.isEmpty && items.count <= 40 && RichIdentity.unique(items.map(\.id)) && (unit?.count ?? 0) <= 64
                && items.allSatisfy({
                    !$0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.label.count <= 256
                        && $0.value.isFinite
                })
        else { return false }
        switch style {
        case .overlap, .weather, .risk, .tests, .burndown, .dumbbell:
            guard target == nil else { return false }
            if style == .overlap || style == .burndown, items.count < 2 { return false }
            return items.allSatisfy { item in
                let a = item.value
                guard let b = item.second, b.isFinite else { return false }
                let whole = a.rounded() == a && b.rounded() == b
                switch style {
                case .weather: return a >= -1000 && a <= b && b <= 1000
                case .overlap: return whole && a >= 0 && a < b && b <= 1440
                case .risk: return whole && (1...5).contains(a) && (1...5).contains(b)
                case .tests: return whole && a >= 0 && b >= 0 && a + b > 0 && a + b <= 1_000_000_000
                default: return a >= 0 && b >= 0
                }
            }
        case .unitPrice:
            return target == nil && items.count >= 2
                && items.allSatisfy {
                    guard let quantity = $0.second, quantity.isFinite, quantity > 0 else { return false }
                    return $0.value >= 0 && ($0.value / quantity).isFinite
                }
        case .scatter, .slope, .paired, .stacked, .bullet, .pyramid, .gantt, .band, .capacity, .invoice, .ranks, .clock:
            guard target == nil,
                items.allSatisfy({ item in
                    guard let b = item.second, b.isFinite, b >= 0, item.value >= 0 else { return false }
                    let a = item.value
                    switch style {
                    case .bullet: return b > 0
                    case .capacity: return b > 0 && a <= b
                    case .gantt: return a < b
                    case .band: return a <= b
                    case .stacked: return (a + b).isFinite
                    case .clock: return a < 24 && b < 60 && a.rounded() == a && b.rounded() == b
                    case .ranks: return a > 0 && b > 0 && a.rounded() == a && b.rounded() == b
                    default: return true
                    }
                })
            else { return false }
            if style == .invoice { return items.reduce(0) { $0 + $1.value * ($1.second ?? 0) }.isFinite }
            return style != .band || items.count >= 2
        default: guard items.allSatisfy({ $0.second == nil }) else { return false }
        }
        let values = items.map(\.value)
        if style == .waterfall || style == .diverging {
            return target == nil && values.reduce(0) { $0 + abs($1) }.isFinite
        }
        guard values.allSatisfy({ $0 >= 0 }) else { return false }
        if style == .budget {
            guard let target else { return false }
            return total.isFinite && target.isFinite && target > 0
        }
        if style == .goals || style == .radar || style == .gauges {
            guard let target, target.isFinite, target > 0 else { return false }
            if style == .goals { return true }
            return (style == .radar ? 3...8 : 1...6).contains(items.count) && values.allSatisfy { $0 <= target }
        }
        guard target == nil else { return false }
        switch style {
        case .split: return total > 0 && total.isFinite
        case .scale: return values.allSatisfy { $0 > 0 && ($0 * 12).isFinite }
        case .basket: return (total * 99).isFinite
        case .focus: return total <= 1440 && values.allSatisfy { $0 > 0 && $0.rounded() == $0 }
        case .summary: return items.count >= 2 && total.isFinite
        case .stars: return values.allSatisfy { $0 <= 5 }
        case .votes, .histogram: return total.isFinite && total > 0 && values.allSatisfy { $0.rounded() == $0 }
        case .boxplot: return values.count == 5 && values == values.sorted() && values[0] < values[4]
        case .waffle: return (2...8).contains(items.count) && values.allSatisfy { $0 > 0 } && total.isFinite
        case .step: return values.count > 1
        case .cumulative, .pareto: return values.count > 1 && total.isFinite && total > 0
        case .composition: return (2...12).contains(items.count) && total.isFinite && total > 0
        case .funnel:
            return items.count >= 2 && items[0].value > 0
                && zip(items, items.dropFirst()).allSatisfy { $0.value >= $1.value }
        default: return true
        }
    }

    func amount(_ item: Item) -> String {
        let value = item.value.formatted(.number.precision(.significantDigits(1...15)))
        var text = value
        if let second = item.second {
            let next = second.formatted(.number.precision(.significantDigits(1...15)))
            switch style {
            case .overlap: return Self.time(item.value) + "–" + Self.time(second)
            case .weather: text = value + " to " + next
            case .risk: return "Likelihood " + value + ", impact " + next
            case .tests: return value + " passed, " + next + " failed"
            case .dumbbell: text = value + " → " + next
            case .burndown: text = value + " actual / " + next + " planned"
            case .clock: return String(format: "%02.0f:%02.0f", item.value, second)
            case .unitPrice:
                text = value + (unit.map { " " + $0 } ?? "") + " / " + next
                return text
            case .invoice: text = value + " × " + next
            case .slope, .ranks: text = value + " → " + next
            case .band, .gantt: text = value + "–" + next
            default: text = value + " / " + next
            }
        }
        return [text, unit].compactMap { $0 }.joined(
            separator: " ")
    }

    static func time(_ minutes: Double) -> String {
        String(format: "%02.0f:%02.0f", floor(minutes / 60), minutes.truncatingRemainder(dividingBy: 60))
    }

    var targetLabel: String? {
        target.map {
            (style == .goals ? "Target: " : "Maximum: ")
                + [$0.formatted(.number.precision(.significantDigits(1...15))), unit].compactMap { $0 }.joined(
                    separator: " ")
        }
    }

    var plainText: String {
        ([targetLabel].compactMap { $0 } + items.map { "\($0.label): \(amount($0))" }).joined(separator: "\n")
    }
}

struct RichBreakdownView: View {
    let breakdown: RichBreakdown

    @DockChromeTheme private var theme

    var body: some View {
        switch breakdown.style {
        case .overlap, .weather, .risk, .tests, .burndown, .dumbbell:
            if let style = breakdown.style { RichIntervalView(data: breakdown, style: style) }
        case .split, .scale, .unitPrice, .basket, .budget, .focus, .standings, .summary:
            if let style = breakdown.style { RichCalculatorView(data: breakdown, style: style) }
        case nil, .bars, .funnel, .goals, .composition: bars
        case .scatter, .slope, .paired, .stacked, .bullet, .pyramid, .gantt, .band, .capacity, .invoice,
            .histogram, .ranks, .stars, .votes, .clock:
            if let style = breakdown.style { RichComparisonPlot(data: breakdown, style: style) }
        case .some(let style): RichQuantitativeView(data: breakdown, style: style)
        }
    }

    private var bars: some View {
        let largest = breakdown.items.map(\.value).max() ?? 0
        return VStack(alignment: .leading, spacing: DockSpacing.group) {
            if let target = breakdown.targetLabel {
                Text(target).dockFont(.rowTitle, weight: .semibold).monospacedDigit()
            }
            if breakdown.style == .composition {
                GeometryReader { proxy in
                    HStack(spacing: 0) {
                        ForEach(Array(breakdown.items.enumerated()), id: \.element.id) { index, item in
                            color(index).frame(width: proxy.size.width * (item.value / breakdown.total))
                        }
                    }
                }
                .frame(height: 14).clipShape(Capsule()).accessibilityHidden(true)
            }
            ForEach(Array(breakdown.items.enumerated()), id: \.element.id) { index, item in
                VStack(alignment: .leading, spacing: DockSpacing.tight) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline) {
                            label(item, index: index)
                            Spacer(minLength: DockSpacing.group)
                            amount(item)
                        }
                        VStack(alignment: .leading, spacing: DockSpacing.micro) {
                            label(item, index: index)
                            amount(item)
                        }
                    }
                    if breakdown.style == .funnel {
                        GeometryReader { proxy in
                            DockMeterMark(tint: Color.dockAccent)
                                .frame(width: proxy.size.width * (item.value / largest))
                                .frame(maxWidth: .infinity)
                        }.frame(height: 10).accessibilityHidden(true)
                    } else if breakdown.style != .composition {
                        let scale = breakdown.target ?? largest
                        DockProgressBar(
                            fraction: scale > 0 ? min(item.value, scale) / scale : 0, tint: .dockAccent,
                            height: 6, track: Color.dockAccent.opacity(0.12), minFill: 2)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }.textSelection(.enabled)
    }

    private func color(_ index: Int) -> Color {
        DockThemePalette(theme: theme).chartSeries(index, count: breakdown.items.count)
    }

    private func label(_ item: RichBreakdown.Item, index: Int) -> some View {
        HStack(spacing: DockSpacing.tight) {
            if breakdown.style == .composition {
                Circle().fill(color(index)).frame(width: 8, height: 8).accessibilityHidden(true)
                Text((item.value / breakdown.total).formatted(.percent.precision(.fractionLength(0...1))))
                    .monospacedDigit()
            }
            Text(item.label).dockFont(.body).foregroundStyle(Color.dockSecondaryText)
        }
    }

    private func amount(_ item: RichBreakdown.Item) -> some View {
        Text(breakdown.amount(item)).dockFont(.body, weight: .semibold).monospacedDigit()
    }
}
