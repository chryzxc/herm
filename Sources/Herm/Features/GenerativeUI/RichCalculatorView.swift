import SwiftUI

struct RichCalculatorView: View {
    let data: RichBreakdown
    let style: RichBreakdown.Style
    @Environment(\.richGlance) private var glance
    @DockChromeTheme private var theme
    @State private var people = 2
    @State private var batches = 1.0
    @State private var quantities: [String: Int] = [:]
    @State private var excluded: Set<String> = []

    private func amount(_ value: Double) -> String {
        let formatted = value.formatted(.number.precision(.significantDigits(1...8)))
        return [formatted, data.unit].compactMap { $0 }.joined(separator: " ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DockSpacing.group) {
            switch style {
            case .split:
                forEachAmount
                Divider()
                if !glance {
                    DockStepper(label: "People: \(people)", value: $people, range: 1...100)
                    reading("Estimated per person", amount(data.total / Double(people)), prominent: true)
                }
                reading("Total", amount(data.total))
            case .scale:
                if !glance {
                    DockStepper(label: "Batches: \(batches.formatted())×", value: $batches, range: 0.5...12, step: 0.5)
                    Divider()
                }
                ForEach(data.items) { item in reading(item.label, amount(item.value * (glance ? 1 : batches))) }
            case .unitPrice: prices
            case .basket: basket
            case .budget: budget
            case .focus: durations
            case .standings: rankings
            case .summary: statistics
            default: EmptyView()
            }
        }
        .monospacedDigit()
        .onChange(of: data) { _, _ in
            people = 2
            batches = 1
            quantities = [:]
            excluded = []
        }
    }

    private var forEachAmount: some View {
        ForEach(data.items) { item in reading(item.label, data.amount(item)) }
    }

    private func reading(_ label: String, _ value: String, prominent: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(Color.dockSecondaryText)
            Spacer(minLength: DockSpacing.control)
            Text(value).dockFont(prominent ? .rowTitle : .body, weight: .semibold).multilineTextAlignment(.trailing)
        }.accessibilityElement(children: .combine)
    }

    private var prices: some View {
        let sorted = data.items.sorted { $0.pricePerUnit < $1.pricePerUnit }
        let peak = sorted.last?.pricePerUnit ?? 0
        return ForEach(sorted) { item in
            VStack(alignment: .leading, spacing: DockSpacing.tight) {
                reading(item.label, amount(item.pricePerUnit) + " per unit")
                DockProgressBar(
                    fraction: peak > 0 ? item.pricePerUnit / peak : 0,
                    tint: item.pricePerUnit == sorted.first?.pricePerUnit ? .dockSuccess : .dockAccent)
                Text(data.amount(item)).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
            }
        }
    }

    private var basket: some View {
        let cost = data.items.reduce(0.0) { $0 + $1.value * Double(glance ? 1 : quantities[$1.id] ?? 1) }
        return VStack(spacing: DockSpacing.group) {
            ForEach(data.items) { item in
                HStack {
                    VStack(alignment: .leading, spacing: DockSpacing.micro) {
                        Text(item.label)
                        Text(data.amount(item) + " each").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                    }
                    Spacer()
                    if !glance {
                        Text("× \(quantities[item.id] ?? 1)")
                        DockStepper(
                            label: item.label, showsLabel: false,
                            value: Binding(get: { quantities[item.id] ?? 1 }, set: { quantities[item.id] = $0 }),
                            range: 0...99
                        )
                        .fixedSize()
                    }
                }
            }
            Divider()
            reading("Estimated subtotal", amount(cost), prominent: true)
        }
    }

    @ViewBuilder private var budget: some View {
        if let limit = data.target {
            let used = data.items.filter { glance || !excluded.contains($0.id) }.reduce(0) { $0 + $1.value }
            reading(used > limit ? "Over budget" : "Remaining", amount(abs(limit - used)), prominent: true)
            DockProgressBar(
                fraction: min(used, limit) / limit, tint: used > limit ? .dockDestructive : .dockAccent, height: 8)
            reading("Allocated", amount(used) + " / " + amount(limit))
            Divider()
            ForEach(data.items) { item in
                HStack {
                    if glance {
                        Text(item.label)
                    } else {
                        Toggle(
                            item.label,
                            isOn: Binding(
                                get: { !excluded.contains(item.id) },
                                set: { enabled in
                                    if enabled { excluded.remove(item.id) } else { excluded.insert(item.id) }
                                })
                        ).toggleStyle(.dockCheckbox)
                    }
                    Spacer()
                    Text(data.amount(item)).foregroundStyle(Color.dockSecondaryText)
                }
            }
        }
    }

    private var durations: some View {
        let colors = DockThemePalette(theme: theme)
        let items = data.items
        return VStack(alignment: .leading, spacing: DockSpacing.group) {
            reading("Total duration", "\(Int(data.total)) min", prominent: true)
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        colors.chartSeries(index, count: items.count).frame(
                            width: proxy.size.width * (item.value / data.total))
                    }
                }
            }.frame(height: 16).clipShape(Capsule()).accessibilityHidden(true)
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                let start = Int(items.prefix(index).reduce(0) { $0 + $1.value })
                HStack(spacing: DockSpacing.control) {
                    Circle().fill(colors.chartSeries(index, count: items.count)).frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: DockSpacing.micro) {
                        Text(item.label).fontWeight(.medium)
                        Text("\(start)–\(start + Int(item.value)) min").dockFont(.metadata)
                            .foregroundStyle(Color.dockSecondaryText)
                    }
                    Spacer()
                    Text("\(Int(item.value)) min").fontWeight(.semibold)
                }
            }
        }
    }

    private var rankings: some View {
        let sorted = data.items.sorted { $0.value > $1.value }
        return ForEach(sorted) { item in
            let rank = sorted.prefix { $0.value > item.value }.count + 1
            HStack(spacing: DockSpacing.group) {
                Text("#\(rank)").dockFont(.rowTitle, weight: .bold)
                    .foregroundStyle(rank == 1 ? Color.dockAccent : Color.dockSecondaryText).frame(minWidth: 32)
                VStack(spacing: DockSpacing.tight) {
                    reading(item.label, data.amount(item))
                    let best = sorted.first?.value ?? 0
                    DockProgressBar(
                        fraction: best > 0 ? item.value / best : 0,
                        tint: rank == 1 ? .dockAccent : .dockSecondaryText, height: 4
                    )
                    .accessibilityHidden(true)
                }
            }
        }
    }

    private var statistics: some View {
        let values = data.items.map(\.value).sorted()
        let low = values.first ?? 0
        let high = values.last ?? 0
        return VStack(alignment: .leading, spacing: DockSpacing.group) {
            reading("Mean", amount(data.total / Double(values.count)))
            reading("Median", amount(data.median))
            reading("Range", amount(high - low))
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    DockMeterMark(tint: Color.dockBorderLight).frame(height: 2)
                    let midpoint = high == low ? 0.5 : (data.median - low) / (high - low)
                    Rectangle().fill(Color.dockSecondaryText).frame(width: 1, height: 22)
                        .offset(x: 5 + max(0, proxy.size.width - 10) * midpoint)
                    ForEach(data.items) { item in
                        let fraction = high == low ? 0.5 : (item.value - low) / (high - low)
                        Circle().fill(Color.dockAccent.opacity(0.75)).frame(width: 10, height: 10)
                            .offset(x: max(0, proxy.size.width - 10) * fraction)
                    }
                }
            }.frame(height: 22).accessibilityHidden(true)
            HStack {
                Text(amount(low))
                Spacer()
                Text("│ Median")
                Spacer()
                Text(amount(high))
            }.dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
            DisclosureGroup("Observations (\(values.count))") { forEachAmount }
                .disclosureGroupStyle(DockDisclosureGroupStyle())
        }
    }
}

extension RichBreakdown.Item {
    var pricePerUnit: Double { value / (second ?? 1) }
}

extension RichBreakdown {
    var median: Double {
        let values = items.map(\.value).sorted()
        guard !values.isEmpty else { return 0 }
        let middle = values.count / 2
        return values.count.isMultiple(of: 2) ? (values[middle - 1] + values[middle]) / 2 : values[middle]
    }
}
