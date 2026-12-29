import SwiftUI

extension AutomationRunEvidence {
    fileprivate var compactTitle: String {
        switch self {
        case .started: "Start"
        case .status: "Status"
        case .error: "Error"
        }
    }

    var icon: Ph {
        switch self {
        case .started: .clock
        case .status: .pulse
        case .error: .warning
        }
    }

    @MainActor func value(for run: CronRunSummary) -> String {
        switch self {
        case .started: run.claimedAt.map(HumanDateFormatting.dateAndTime) ?? "Time not reported"
        case .status: run.status.isEmpty ? "Status not reported" : run.status
        case .error: run.error ?? "Error not reported"
        }
    }
}

struct AutomationRunEvidenceView: View {
    let run: CronRunSummary
    @State private var selection: AutomationRunEvidence?

    var body: some View {
        let fields = AutomationRunEvidence.fields(for: run)
        let field = selection ?? (fields.contains(.error) ? .error : .status)
        VStack(alignment: .leading, spacing: 10) {
            let binding = Binding(get: { field }, set: { selection = $0 })
            ViewThatFits(in: .horizontal) {
                DockSegmentedPicker(selection: binding, options: fields.map { ($0, $0.rawValue) })
                DockSegmentedPicker(selection: binding, options: fields.map { ($0, $0.compactTitle) })
            }
            HStack(alignment: .top, spacing: 8) {
                DockIcon(field.icon, size: 15, color: field == .error ? .dockDestructive : .dockMetadataText)
                Text(field.value(for: run))
                    .dockFont(.body).foregroundStyle(Color.dockPrimaryText)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("\(field.rawValue): \(field.value(for: run))")
            }
            Text("Hermes doesn’t report individual workflow steps.")
                .dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
