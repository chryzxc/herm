import SwiftUI

/// The shared inspector receipt: the run's report, then only checks Hermes actually recorded.
struct KanbanHandoffView<ReviewAction: View>: View {
    let handoff: KanbanHandoff?
    let isRefreshing: Bool
    let openActivity: () -> Void
    @ViewBuilder let reviewAction: () -> ReviewAction

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Handoff")
                .dockFont(.body, weight: .semibold)
                .foregroundStyle(Color.dockPrimaryText)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 10) {
                Text(status)
                    .dockFont(.metadata, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                if let handoff {
                    receipt(handoff)
                } else if !isRefreshing {
                    Text("No run evidence available for this handoff.")
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockSecondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .dockPadding(10)
            .dockWell()
        }
    }

    private var status: String {
        if isRefreshing { return "Loading handoff…" }
        if handoff?.checksURL != nil { return "Hermes recorded passing PR checks" }
        return handoff?.head == nil ? "Not verified" : "Not verified for this revision"
    }

    private func receipt(_ handoff: KanbanHandoff) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let summary = handoff.summary {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Run \(handoff.runID) report").dockFont(.metadata, weight: .semibold)
                    Text(verbatim: summary).dockFont(.body)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .foregroundStyle(Color.dockSecondaryText)
            }
            if let head = handoff.head {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Reported revision").dockFont(.metadata)
                    Text(verbatim: head)
                        .dockFont(.compactStatus, design: .monospaced)
                        .textSelection(.enabled)
                }
                .foregroundStyle(Color.dockSecondaryText)
            }
            if let count = handoff.reportedTestCount {
                Text("Tests reported by worker: \(count)")
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText)
            }
            DockChipFlow(spacing: 8) {
                if let url = handoff.checksURL {
                    Link(destination: url) {
                        DockIconLabel("Open PR checks", icon: .arrowSquareOut)
                    }
                    .buttonStyle(.dockSecondary)
                    .help("Open the check results for this revision on GitHub")
                }
                Button("View activity", action: openActivity)
                    .buttonStyle(.dockSecondary)
            }
            reviewAction()
        }
        .dockButtonSize(.compact)
    }
}
