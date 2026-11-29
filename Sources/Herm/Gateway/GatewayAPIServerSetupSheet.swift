import SwiftUI

struct GatewayAPIServerTarget: Identifiable {
    let name: String
    let client: HermesRPCClientProtocol
    let isCurrent: @MainActor () -> Bool

    var id: ObjectIdentifier { ObjectIdentifier(client) }
}

struct GatewayAPIServerSetupSheet: View {
    let target: GatewayAPIServerTarget
    @StateObject private var model: MessagingPlatformsModel
    @State private var replacementKey = ""
    @State private var confirmedRestart = false
    @Environment(\.dismiss) private var dismiss

    init(target: GatewayAPIServerTarget) {
        self.target = target
        _model = StateObject(wrappedValue: MessagingPlatformsModel(client: target.client))
    }

    private var server: MessagingPlatform? { model.gatewayAPIServer }
    private var needsEnable: Bool {
        server.map { !$0.enabled || !$0.configured } ?? false
    }
    private var needsReplacementKey: Bool {
        server.map { platform in
            !platform.configured && platform.envVars.contains { $0.key == "API_SERVER_KEY" && $0.isSet }
        } ?? false
    }
    private var startAction: String? {
        guard let server, !needsEnable else { return nil }
        switch server.state {
        case "gateway_stopped": return "Start gateway"
        case "pending_restart", "startup_failed", "fatal", "error": return "Restart gateway"
        default: return nil
        }
    }

    var body: some View {
        DockModal(title: "Hermes API server", subtitle: target.name, onClose: { if !model.busy { dismiss() } }) {
            if let server {
                HStack(spacing: DockSpacing.control) {
                    DockSectionLabel(title: "Status")
                    ForEach(server.statusLabels.indices, id: \.self) { index in
                        let status = server.statusLabels[index]
                        DockStatusPill(tone: status.0, text: status.1)
                    }
                }
                if needsEnable {
                    Text(
                        "Enable the authenticated HTTP API at this gateway’s configured address. Your network settings won’t change."
                    )
                    .dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                    if needsReplacementKey {
                        SecureField("Replacement authentication key", text: $replacementKey)
                            .textFieldStyle(.dockGlass)
                        Text("Hermes could not use the saved key. Enter a new key of at least 16 characters.")
                            .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                    } else if !server.configured {
                        Text("Herm will generate a key on enable and save it to Hermes.")
                            .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                    }
                } else {
                    Text(
                        "RoomLink also needs an address the room’s gateway can reach. Retry the RoomLink check to see what’s still needed."
                    )
                    .dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                }
            } else if model.loading {
                DockLoadingState(title: "Checking API server…")
            } else if model.error == nil {
                ModalNote(text: "This connection did not report API server controls.", icon: .info)
            }
            if let issue = model.error ?? server?.errorMessage {
                ModalNote(text: HermesDiagnosticsService.safeSummary(issue), icon: .warning)
            }
        } footer: {
            Spacer()
            Button("Done") { dismiss() }
                .buttonStyle(DockModalButtonStyle(isPrimary: false))
                .keyboardShortcut(.cancelAction)
                .disabled(model.busy)
            if needsEnable {
                Button("Enable API server") {
                    Task {
                        await model.enableGatewayAPIServer(replacementKey: replacementKey, isCurrent: target.isCurrent)
                        if model.gatewayAPIServer?.configured == true { replacementKey = "" }
                    }
                }
                .buttonStyle(DockModalButtonStyle(isPrimary: true))
                .disabled(
                    model.loading || model.busy
                        || (needsReplacementKey
                            && replacementKey.trimmingCharacters(in: .whitespacesAndNewlines).count < 16)
                )
            } else if let startAction {
                Button(startAction) { confirmedRestart = true }
                    .buttonStyle(DockModalButtonStyle(isPrimary: true))
                    .disabled(model.loading || model.busy)
            } else {
                Button("Refresh") { Task { await model.load(profileID: nil) } }
                    .buttonStyle(DockModalButtonStyle(isPrimary: true))
                    .disabled(model.loading || model.busy)
            }
        }
        .task { await model.load(profileID: nil) }
        .interactiveDismissDisabled(model.busy)
        .confirmationDialog("\(startAction ?? "Restart gateway") on \(target.name)?", isPresented: $confirmedRestart) {
            if let startAction {
                Button(startAction) {
                    Task {
                        guard target.isCurrent() else {
                            model.error = "This gateway connection changed. Reopen API server settings and try again."
                            return
                        }
                        await model.restartGateway(start: startAction == "Start gateway", profileID: nil)
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "This applies the API server settings only on \(target.name). Restarting can interrupt active turns there."
            )
        }
    }
}
