import SwiftUI

struct HermesGatewaySettingsView: View {
    @ObservedObject var service: HermesGatewayLifecycleModel
    @DockChromeTheme private var theme
    @State private var confirmsRestart = false

    private var statusColor: Color {
        if service.isRestarting || !service.hasChecked { return .dockSecondaryText }
        return service.status.state == .running ? .dockSuccess : .dockWarning
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(statusColor).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(service.label)
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                    .accessibilityLabel("Messaging gateway, \(service.label)")
                Spacer(minLength: 0)
                DockToolGroup {
                    DockIconButton(
                        icon: .arrowsClockwise, label: "Refresh messaging gateway status", isBusy: service.isRefreshing,
                        style: DockThemePalette(theme: theme)
                    ) {
                        Task { await service.refresh() }
                    }
                    .disabled(service.isRestarting)
                    Button {
                        confirmsRestart = true
                    } label: {
                        DockActionLabel(
                            title: "Restart gateway", pendingTitle: "Restarting…", isPending: service.isRestarting
                        )
                    }
                    .buttonStyle(.dockSecondary)
                    .disabled(!service.canRestart)
                }
                .dockButtonSize(.inline)
                .fixedSize()
            }
            Text(service.detail)
                .dockFont(.metadata)
                .foregroundStyle(service.error == nil ? Color.dockSecondaryText : Color.dockWarning)
                .lineLimit(service.error == nil ? 3 : nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .help(service.detail)
        }
        .task {
            while !Task.isCancelled {
                await service.refresh()
                do { try await Task.sleep(for: .seconds(15)) } catch { break }
            }
        }
        .confirmationDialog("Restart Hermes gateway?", isPresented: $confirmsRestart) {
            Button("Restart gateway", role: .destructive) {
                Task { await service.restart() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "This restarts the default-profile messaging gateway. Connected messaging channels and scheduled work may be interrupted while it restarts."
            )
        }
        .accessibilityIdentifier("hermes-gateway-settings")
    }
}
