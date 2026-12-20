import SwiftUI

struct WorkActivityBreakdown: View {
    let activity: WorkRange
    @Binding var filter: WorkRecordFilter

    init(activity: WorkRange, filter: Binding<WorkRecordFilter> = .constant(.init())) {
        self.activity = activity
        _filter = filter
    }

    private func tint(_ kind: WorkRecordFilter.Kind) -> Color {
        switch kind {
        case .merges, .runs: .dockMergedFill
        case .tasks, .commits: .dockReviewFill
        case .sessions: .dockInfoFill
        case .failures: .dockWarningFill
        }
    }

    var body: some View {
        let kinds = WorkRecordFilter.Kind.allCases.dropLast()
        let peak = max(1, kinds.map { $0.count(in: activity) }.max() ?? 0)
        let failed = WorkRecordFilter.Kind.failures.count(in: activity)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                DockSectionLabel(title: "Recorded work")
                Spacer(minLength: 0)
                if failed > 0 {
                    Button("\(failed) failed \(failed == 1 ? "run" : "runs")") { filter.toggle(.failures) }
                        .buttonStyle(.dockLink)
                        .foregroundStyle(Color.dockWarning)
                        .accessibilityAddTraits(filter.kind == .failures ? .isSelected : [])
                }
            }
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: 12, alignment: .topLeading), count: kinds.count),
                spacing: 12
            ) {
                ForEach(kinds, id: \.self) { kind in
                    let count = kind.count(in: activity)
                    let selected = filter.kind == kind
                    Button {
                        filter.toggle(kind)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 4) {
                                Text(count.formatted()).dockFont(.metric).monospacedDigit()
                                Spacer(minLength: 0)
                                if selected { DockIcon(.checkCircle).dockFont(.body) }
                            }
                            Text(kind.rawValue).dockFont(.body).underline(count > 0)
                                .foregroundStyle(Color.dockSecondaryText)
                            DockProgressBar(fraction: Double(count) / Double(peak), tint: tint(kind), minFill: 3)
                        }
                        .foregroundStyle(Color.dockPrimaryText)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.dockHover)
                    .disabled(count == 0)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .help("Filter recorded work by \(kind.rawValue.lowercased())")
                }
            }
            Text("Categories overlap. Sessions appear on the date of their latest activity.")
                .dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
            Divider().overlay(Color.dockBorderLight)
            HStack {
                DockSearchField(placeholder: "Search records", text: $filter.query)
                if let kind = filter.kind {
                    Button("Clear \(kind.rawValue.lowercased())") { filter.kind = nil }
                        .buttonStyle(.dockSecondary)
                }
            }
        }
        .dockCard(padding: 14)
    }
}
