import SwiftUI

struct SelectedAccountLimit: View {
    @ObservedObject var control: ControlCenterModel
    let provider: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if QuotaWorkspacePresentation.quotaProviderID(for: provider) != nil,
                let reading = control.quotaReading(for: provider, preferShortWindow: true),
                reading.snapshot.hermesCredential.map({ control.isHermesActiveCredential($0) }) ?? true {
                Text("Rate limit · \(reading.snapshot.displayName) · \(reading.window.label)")
                let reset = reading.window.resetsAt?.formatted() ?? reading.window.resetsDisplay ?? "Unknown"
                Text("Reset: \(reset)")
                Text("Last refresh: \(reading.snapshot.updatedAt.formatted())")
            } else {
                Text("Rate limit · Reset and last refresh unknown")
            }
        }.dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
    }
}
