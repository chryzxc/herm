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
        VStack(alignment: .leading, spacing: 2) {
            if let account {
                Text("Rate limit · \(account.displayName)")
                let resets = account.windows.filter { $0.resetsAt != nil || $0.resetsDisplay?.isEmpty == false }
                if resets.isEmpty { Text("Reset: Unknown") }
                ForEach(resets) { window in
                    let reset = window.resetsAt?.formatted() ?? window.resetsDisplay ?? "Unknown"
                    Text("\(window.label) reset: \(reset)")
                }
                Text("Last refresh: \(account.updatedAt.formatted())")
            } else {
                Text("Rate limit · Reset and last refresh unknown")
            }
        }.dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
            .onReceive(
                Publishers.Merge(
                    DockModel.changed(control.$providerQuotas), DockModel.changed(control.$hermesActiveCredentialKeys)
                )
            ) { presentationRevision &+= 1 }
    }
}
