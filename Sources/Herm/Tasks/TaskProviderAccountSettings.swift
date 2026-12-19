import SwiftUI

struct TaskProviderAccountSettings: View {
    @ObservedObject var model: TaskSourceModel
    let onEditToken: (TaskSourceKind) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DockSpacing.tight) {
            ForEach(TaskSourceModel.externalSources) { source in
                accountRow(source)
            }
            if model.providerOAuth == nil {
                Text("Browser sign-in isn’t configured. You can connect with an API token.")
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockMetadataText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func accountRow(_ source: TaskSourceKind) -> some View {
        let snapshot = model.providers[source] ?? TaskProviderSnapshot()
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                TaskSourceLogo(kind: source, isOn: snapshot.connected, size: 24)
                Text(source.title)
                    .dockFont(.metadata, weight: .semibold)
                    .fixedSize()
                Spacer(minLength: 8)
                if model.browserSignIns.contains(source) {
                    Button("Cancel sign-in") { model.cancelProviderSignIn(source) }
                        .buttonStyle(.dockSecondary)
                        .accessibilityLabel("Cancel \(source.title) sign-in")
                } else if snapshot.state == .loading {
                    DockLoadingIndicator().controlSize(.mini)
                        .accessibilityLabel("Checking \(source.title)")
                } else if snapshot.requiresKeychainAccess {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: DockSpacing.tight) { lockedTokenActions(source) }
                            .fixedSize()
                        VStack(alignment: .trailing, spacing: DockSpacing.micro) { lockedTokenActions(source) }
                    }
                } else {
                    if model.providerOAuth != nil {
                        if !snapshot.connected || snapshot.state.isFailure {
                            Button("Sign in") {
                                model.signInToProvider(source)
                            }
                            .buttonStyle(.dockSecondary)
                            .accessibilityLabel("Sign in to \(source.title) in your browser")
                        }
                        DockMenu(outlined: true) {
                            if snapshot.connected {
                                Button("Sign in again", icon: .signIn) { model.signInToProvider(source) }
                            }
                            Button("Use API token", icon: .key) { onEditToken(source) }
                        } label: {
                            DockIcon(.dotsThree, size: 14)
                                .accessibilityLabel("\(source.title) account options")
                        }
                    } else {
                        Button(snapshot.connected ? "Update token" : "Use API token") { onEditToken(source) }
                            .buttonStyle(.dockSecondary)
                            .accessibilityLabel(
                                snapshot.connected ? "Update \(source.title) token" : "Connect \(source.title)")
                    }
                    if snapshot.connected {
                        Button("Disconnect", role: .destructive) { model.disconnectProvider(source) }
                            .buttonStyle(.dockSecondary)
                            .accessibilityLabel("Disconnect \(source.title)")
                    }
                }
            }
            if case .failed(let message, _) = snapshot.state {
                Text(message)
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockWarning)
                    .fixedSize(horizontal: false, vertical: true)
                    .dockPadding(.leading, 32)
            }
        }
    }

    @ViewBuilder private func lockedTokenActions(_ source: TaskSourceKind) -> some View {
        Button("Use API token") { onEditToken(source) }
            .buttonStyle(.dockSecondary)
            .accessibilityLabel("Use an API token for \(source.title)")
        Button("Unlock token") { model.allowProviderKeychainAccess(source) }
            .buttonStyle(.dockSecondary)
            .help("Allow Keychain access for \(source.title)")
            .accessibilityLabel("Unlock the saved \(source.title) token in Keychain")
    }
}
