import SwiftUI

/// The same two-column inspection for billing identities and gateway-scoped accounts.
/// Only selection and layout are shared; each owner supplies its own measurements.
struct ProviderComparison<Item: Identifiable, Detail: View>: View {
    let items: [Item]
    let stacked: Bool
    let title: (Item) -> String
    @ViewBuilder let detail: (Item) -> Detail
    @State private var pair = ProviderPair<Item.ID>()

    var body: some View {
        let ids = items.map(\.id)
        if let current = pair.resolved(in: ids),
            let first = items.first(where: { $0.id == current.first }),
            let second = items.first(where: { $0.id == current.second })
        {
            let layout =
                stacked
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 24))
            layout {
                column(first, current: current, leading: true)
                column(second, current: current, leading: false)
            }
            .onChange(of: ids, initial: true) { _, _ in pair = current }
        }
    }

    private func column(_ item: Item, current: ProviderPair<Item.ID>, leading: Bool) -> some View {
        let selection = Binding(get: { item.id }, set: { pair = current.selecting($0, leading: leading) })
        return VStack(alignment: .leading, spacing: 12) {
            DockOptionPicker(selection: selection, options: items.map { ($0.id, title($0)) }, maxTitleWidth: 196)
                .accessibilityLabel(leading ? "First provider" : "Second provider")
                .accessibilityValue(title(item))
                .help(title(item))
            detail(item)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

struct UsageProviderComparison: View {
    let providers: [TokenUsageReport.Provider]
    let days: Int
    let stacked: Bool

    var body: some View {
        let cost = providers.reduce(0.0) { $0 + $1.estimatedCost }
        let input = providers.reduce(0.0) { $0 + Double($1.inputTokens) }
        let output = providers.reduce(0.0) { $0 + Double($1.outputTokens) }
        VStack(alignment: .leading, spacing: 12) {
            DockSectionLabel(title: "Compare providers · full \(days)-day report")
            ProviderComparison(
                items: providers, stacked: stacked, title: { $0.provider.isEmpty ? "Unknown provider" : $0.provider }
            ) { provider in
                measure(
                    "Estimated USD", value: UsageWorkspaceView.cost(provider.estimatedCost),
                    amount: provider.estimatedCost, total: cost, tint: .dockReviewFill)
                measure(
                    "Input tokens", value: provider.inputTokens.formatted(),
                    amount: Double(provider.inputTokens), total: input, tint: .dockInfoFill)
                measure(
                    "Output tokens", value: provider.outputTokens.formatted(),
                    amount: Double(provider.outputTokens), total: output, tint: .dockMergedFill)
            }
            Text(
                "Each bar shows a share of all providers’ usage for that row. Includes background work, regardless of the selected dates."
            )
            .dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
            .fixedSize(horizontal: false, vertical: true)
        }
        .dockCard(padding: 14)
    }

    private func measure(_ label: String, value: String, amount: Double, total: Double, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(label).dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                Spacer(minLength: 0)
                Text(value).dockFont(.body, weight: .semibold).foregroundStyle(Color.dockPrimaryText)
                if total > 0 {
                    Text(UsageWorkspaceView.percent(amount / total * 100))
                        .dockFont(.machineMetadata).foregroundStyle(Color.dockMetadataText)
                }
            }
            .monospacedDigit()
            if total > 0 {
                DockProgressBar(fraction: amount / total, tint: tint).accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
