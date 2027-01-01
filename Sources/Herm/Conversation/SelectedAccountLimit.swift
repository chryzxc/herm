import Combine
import SwiftUI

struct SelectedAccountLimit: View {
    let control: ControlCenterModel
    @State private var presentationRevision = 0
    let provider: String

    private var account: ProviderQuotaSnapshot? {
        guard let id = QuotaWorkspacePresentation.quotaProviderID(for: provider) else { return nil }
        let matches = control.providerQuotas.filter { $0.provider == id || $0.provider.hasPrefix(id + "-") }
        let pooled = matches.filter { $0.hermesCredential != nil }
        if pooled.isEmpty { return matches.count == 1 ? matches.first : nil }
        let active = pooled.filter { $0.hermesCredential.map(control.isHermesActiveCredential) == true }
        return active.count == 1 ? active.first : nil
    }

    var body: some View {
        let _ = presentationRevision
        VStack(alignment: .leading, spacing: 6) {
            if let account {
                HStack(spacing: 8) {
                    Text(account.displayName).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    TimelineView(.periodic(from: .now, by: 60)) { timeline in
                        let age = timeline.date.timeIntervalSince(account.updatedAt)
                        Text(age < 60 ? "Updated now" : "Updated \(EdgeQuotaPreview.shortDuration(age)) ago")
                    }
                    .monospacedDigit()
                    .fixedSize()
                    .help("Limits last read \(account.updatedAt.formatted())")
                }
                let windows = EdgeQuotaPreview.compactWindows(account.windows)
                if windows.isEmpty { Text(account.safeDetail ?? "No limits reported").lineLimit(2) }
                ForEach(windows, id: \.window.id) { item in
                    QuotaWindowMeter(label: item.label, window: item.window, detailed: true)
                        .foregroundStyle(Color.dockPrimaryText)
                }
            } else {
                Text("Account limits unavailable")
            }
        }
        .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
        .onReceive(
            Publishers.Merge(
                DockModel.changed(control.$providerQuotas), DockModel.changed(control.$hermesActiveCredentialKeys)
            )
        ) { presentationRevision &+= 1 }
    }
}
