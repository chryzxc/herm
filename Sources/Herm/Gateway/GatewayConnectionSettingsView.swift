import SwiftUI

extension GatewayWorkspaces {
    /// The Settings page can be scoped to a peer even while the editor shows Main.
    func settingsRuntime(
        for connection: GatewayConnectionSettings, launch: GatewayConnectionSettings, pageRuntime: DockModel?
    ) -> DockModel? {
        let main = connection.id == launch.id
        let owner = main ? paneRuntime(nil) ?? pageRuntime : workspace(connection.id)?.model
        guard let owner, !owner.hasShutDown, owner.gatewaySettings.usesSameTransport(as: connection) else { return nil }
        // Before Local is first saved, the store and the running model generate independent IDs.
        guard owner.gatewaySettings.id == connection.id || (main && launch.mode == .local && connection.mode == .local)
        else { return nil }
        return owner
    }
}

struct GatewayConnectionSettingsView: View {
    @StateObject private var model: GatewayConnectionModel
    @ObservedObject private var store: GatewayConnectionStore
    @ObservedObject private var workspaces: GatewayWorkspaces
    private let pageRuntime: DockModel?
    @State private var confirmsRestart = false
    @State private var confirmsLocalAlongside = false
    @State private var confirmsRemoval = false
    @State private var confirmsDisable = false
    @State private var confirmsMakeMain = false
    @State private var apiServerSetup: GatewayAPIServerTarget?
    let onRestart: () -> Void

    init(
        store: GatewayConnectionStore = .shared, workspaces: GatewayWorkspaces = .shared,
        primaryRuntime: DockModel? = nil, onRestart: @escaping () -> Void
    ) {
        self.store = store
        self.workspaces = workspaces
        self.pageRuntime = primaryRuntime
        _model = StateObject(wrappedValue: GatewayConnectionModel(store: store))
        self.onRestart = onRestart
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            if !store.environmentOverride {
                connectionList.disabled(model.isBusy)
            }
            SettingsSection(
                title: editorTitle, subtitle: editorSubtitle, tint: .dockAccent
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    if store.environmentOverride {
                        Text(
                            "This connection was set by HERMES_DESKTOP_REMOTE_URL. Restart Herm without that startup setting to change it here."
                        )
                        .dockFont(.body).foregroundStyle(Color.dockWarning)
                    }
                    SettingsPreferenceRow(title: "Connection mode", detail: "") {
                        DockMenuPicker(
                            title: modeTitle(model.draft.mode),
                            selection: Binding(
                                get: { model.draft.mode },
                                set: { mode in
                                    if mode == .cloud && model.draft.mode != .cloud { model.draft.remoteURL = "" }
                                    if model.draft.name == modeDefaultName(model.draft.mode) {
                                        model.draft.name = modeDefaultName(mode)
                                    }
                                    model.draft.mode = mode
                                }
                            )
                        ) {
                            ForEach(availableModes, id: \.self) { mode in
                                DockMenuOption(modeTitle(mode), value: mode)
                            }
                        }
                    }
                    .disabled(store.environmentOverride)
                    if !store.environmentOverride {
                        field("Connection name", text: $model.draft.name, prompt: "Name")
                    }
                    switch model.draft.mode {
                    case .local:
                        Text("Start a private Hermes backend on this Mac. No remote sign-in is needed.")
                            .dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                    case .remote: remoteFields
                    case .ssh: sshFields
                    case .cloud: cloudFields
                    }
                    Divider().overlay(Color.dockBorderLight)
                    actions
                    Text(model.message.isEmpty ? " " : model.message)
                        .dockFont(.body)
                        .foregroundStyle(model.isError ? Color.dockWarning : Color.dockSecondaryText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, minHeight: 36, alignment: .topLeading)
                }
                .disabled(model.isBusy)
            }
            if let target = apiServerTarget {
                SettingsSection(title: "API server", subtitle: target.name, tint: .dockAccent) {
                    SettingsPreferenceRow(
                        title: "Hermes API server", detail: "Required for this gateway’s bots to join RoomLink groups."
                    ) {
                        Button("Configure…") { apiServerSetup = target }
                            .buttonStyle(.dockSecondary)
                            .accessibilityLabel("Configure API server on \(target.name)")
                    }
                }
            }
        }
        .dockSheet(item: $apiServerSetup) { GatewayAPIServerSetupSheet(target: $0) }
        .task {
            await model.refreshAuthentication()
            if model.draft.mode == .cloud && model.portalSignedIn { await model.refreshCloud() }
        }
        .onChange(of: model.draft.remoteURL) { _, _ in Task { await model.refreshAuthentication() } }
        .onChange(of: model.draft.mode) { _, _ in Task { await model.refreshAuthentication() } }
        .confirmationDialog("Save main gateway and restart Herm?", isPresented: $confirmsRestart) {
            Button("Save main gateway and restart", role: .destructive) {
                Task { if await model.save() { onRestart() } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Herm will reopen with these settings as its main gateway. Enabled gateways will reconnect. Unsaved chat drafts will be cleared."
            )
        }
        .confirmationDialog("Use Local and keep this gateway?", isPresented: $confirmsLocalAlongside) {
            Button("Use Local and restart Herm") {
                Task { if await model.save(target: .localAndAlongside) { onRestart() } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Herm will restart with Local as the main gateway and keep your saved remote connection. Both will connect whenever Herm opens. Unsaved draft text will be cleared."
            )
        }
        .confirmationDialog("Remove this saved connection?", isPresented: $confirmsRemoval) {
            Button("Remove saved connection", role: .destructive) {
                model.removeSavedConnection()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if model.draft.connectsAlongside == true {
                Text("Herm will disconnect this gateway and forget its settings. Its chats stay on the gateway.")
            } else {
                Text("Herm will forget this gateway’s settings. Its chats stay on the gateway.")
            }
        }
        .confirmationDialog("Disable this gateway?", isPresented: $confirmsDisable) {
            Button("Disable gateway", role: .destructive) { model.setEnabled(false) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This can interrupt running chats. The gateway's settings and saved chats are kept.")
        }
        .confirmationDialog("Make this the main gateway?", isPresented: $confirmsMakeMain) {
            Button("Make main and restart Herm") { if model.makeMain() { onRestart() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Herm will restart. Both the previous main gateway and your other enabled gateways will reconnect. Unsaved drafts will be cleared."
            )
        }
        .accessibilityIdentifier("gateway-connection-settings")
    }

    private var apiServerTarget: GatewayAPIServerTarget? {
        guard
            let running = workspaces.settingsRuntime(
                for: model.draft, launch: store.launchSettings, pageRuntime: pageRuntime)
        else { return nil }
        return GatewayAPIServerTarget(
            name: running.gatewaySettings.name, client: running.controlRPCClient,
            isCurrent: { [weak running] in running?.hasShutDown == false })
    }

    private var listedConnections: [GatewayConnectionSettings] {
        let main =
            store.launchSettings.id == store.selected.id
            ? [store.selected] : [store.launchSettings, store.selected]
        let mainIDs = Set(main.map(\.id))
        return main + store.connections.filter { !mainIDs.contains($0.id) }
    }

    private var connectionList: some View {
        SettingsSection(title: "Connections", subtitle: "", tint: .dockAccent) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(spacing: 4) {
                    ForEach(listedConnections) { connection in
                        let selected = model.draft.id == connection.id
                        Button {
                            model.select(connection)
                        } label: {
                            HStack(spacing: 10) {
                                DockIcon(
                                    connection.mode == .local ? .desktop : .globe, size: 16, color: .dockSecondaryText)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(connection.name).dockFont(.body, weight: .semibold).lineLimit(1)
                                    Text(connectionDetail(connection)).dockFont(.metadata)
                                        .foregroundStyle(Color.dockSecondaryText).lineLimit(1)
                                }
                                Spacer(minLength: 8)
                                connectionStatus(connection)
                                DockIcon(.check, size: 12, color: .dockAccent).opacity(selected ? 1 : 0)
                            }
                            .dockPadding(.vertical, 6).dockListRow(isHighlighted: selected)
                        }
                        .buttonStyle(.dockHover)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                Button("Add gateway", icon: .plus, action: newConnection).buttonStyle(.dockSecondary)
            }
        }
    }

    private func connectionDetail(_ connection: GatewayConnectionSettings) -> String {
        let role: String
        if connection.id == store.launchSettings.id {
            role = connection == store.launchSettings ? "Main gateway" : "Main settings saved for restart"
        } else if connection.id == store.selected.id {
            role = "Main gateway after restart"
        } else {
            role = "Additional"
        }
        return "\(role) · \(modeTitle(connection.mode))"
    }

    @ViewBuilder private func connectionStatus(_ connection: GatewayConnectionSettings) -> some View {
        if connection.id == store.launchSettings.id {
            if let owner = workspaces.settingsRuntime(
                for: store.launchSettings, launch: store.launchSettings, pageRuntime: pageRuntime)
            {
                GatewayConnectionStatus(runtime: owner)
            } else if pageRuntime != nil {
                GatewayConnectionStatusLabel(title: "Unavailable")
            }
        } else if connection.id == store.selected.id, connection.id != store.launchSettings.id {
            GatewayConnectionStatusLabel(title: "Restart required")
        } else if let gateway = workspaces.workspace(connection.id) {
            GatewayWorkspaceStatus(workspace: gateway)
        } else if connection.connectsAlongside != true, connection.id != store.launchSettings.id {
            GatewayConnectionStatusLabel(title: "Inactive")
        }
    }

    private var savedDraft: GatewayConnectionSettings? { listedConnections.first { $0.id == model.draft.id } }
    private var hasEdits: Bool { savedDraft != model.draft || !model.tokenDraft.isEmpty }
    private var hasPendingMain: Bool { store.launchSettings != store.selected && model.draft == store.selected }
    private var editorTitle: String { savedDraft?.name ?? "New gateway" }
    private var editorSubtitle: String {
        if store.environmentOverride { return "" }
        if !isEditingAdditional { return "Main gateway · Changes take effect after restart" }
        if savedDraft == nil { return "Add a connection without replacing the main gateway" }
        return savedDraft?.connectsAlongside == true ? "Additional gateway" : "Inactive gateway"
    }

    private var remoteFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            field("Remote URL", text: $model.draft.remoteURL, prompt: "https://host.example/hermes")
                .disabled(store.environmentOverride)
            Text(
                "Dashboard base URL; path prefixes are supported. Remote gateways require HTTPS; HTTP is allowed only on loopback. SSH connections use an encrypted tunnel."
            )
            .dockFont(.body).foregroundStyle(Color.dockSecondaryText)
            SettingsPreferenceRow(title: "Authentication", detail: "") {
                DockMenuPicker(
                    title: model.draft.authentication == .token ? "Session token" : "Sign in",
                    selection: $model.draft.authentication
                ) {
                    DockMenuOption("Session token", value: GatewayConnectionSettings.Authentication.token)
                    DockMenuOption("Sign in", value: GatewayConnectionSettings.Authentication.signIn)
                }
            }.disabled(store.environmentOverride)
            if model.draft.authentication == .token {
                SecureField("Leave blank to keep this URL's saved token", text: $model.tokenDraft)
                    .textFieldStyle(.dockGlass).dockFont(.body)
                    .accessibilityLabel("Gateway session token")
                    .disabled(store.environmentOverride)
                Text("Session tokens are stored in macOS Keychain and used for HTTP and WebSocket authentication.")
                    .dockFont(.body).foregroundStyle(Color.dockSecondaryText)
            } else {
                signInActions(portal: false)
                Text(
                    "OAuth opens your browser when the gateway supports native sign-in; username and password use the gateway's sign-in page. Tokens stay in Keychain and sessions renew through the gateway."
                )
                .dockFont(.body).foregroundStyle(Color.dockSecondaryText)
            }
        }
    }

    private var sshFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(
                "Hermes Agent opens the SSH connection. Use a Tailscale hostname, an SSH config alias, or user@host with key-based authentication."
            )
            .dockFont(.body).foregroundStyle(Color.dockSecondaryText)
            field("Host", text: $model.draft.sshHost, prompt: "user@host or SSH alias")
            field("User", text: $model.draft.sshUser, prompt: "Use SSH config")
            SettingsPreferenceRow(title: "Port", detail: "") {
                TextField("22", value: $model.draft.sshPort, format: .number.grouping(.never))
                    .textFieldStyle(.dockGlass).dockFont(.body).frame(width: 90)
                    .accessibilityLabel("SSH port")
            }
            field("Private key", text: $model.draft.sshKeyPath, prompt: "Use SSH agent or SSH config")
            field("Remote Hermes path", text: $model.draft.remoteHermesPath, prompt: "Discover automatically")
            field("Remote profile", text: $model.draft.remoteProfile, prompt: "Default")
            Text(
                "Requires the local Hermes Agent Webapp and a current Hermes installation on a Linux or macOS host. Save the gateway before testing it."
            )
            .dockFont(.body).foregroundStyle(Color.dockSecondaryText)
        }
    }

    private var cloudFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sign in to Hermes Cloud, choose an organization if needed, then select an agent on your account.")
                .dockFont(.body).foregroundStyle(Color.dockSecondaryText)
            signInActions(portal: true)
            if model.portalSignedIn {
                if !model.organizations.isEmpty {
                    Text("Choose an organization").dockFont(.body, weight: .semibold).foregroundStyle(
                        Color.dockPrimaryText)
                    ForEach(model.organizations) { organization in
                        Button(organization.name) {
                            model.draft.cloudOrganization = organization.slug
                            Task { await model.refreshCloud() }
                        }.buttonStyle(.dockSecondary).dockFont(.body)
                    }
                }
                ForEach(model.agents) { agent in
                    DockAsyncButton(action: { await model.chooseAgent(agent) }) {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(agent.name).dockFont(.body, weight: .semibold).foregroundStyle(
                                    Color.dockPrimaryText)
                                Text(agent.status).dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                            }
                            Spacer()
                            if agent.dashboardURL == model.draft.remoteURL {
                                DockIcon(.check, size: 12, color: .dockAccent)
                            }
                        }.dockPadding(.vertical, 6).dockListRow(
                            isHighlighted: agent.dashboardURL == model.draft.remoteURL)
                    }.buttonStyle(.dockHover).disabled(agent.dashboardURL == nil)
                }
            }
            if !model.draft.remoteURL.isEmpty {
                Text("Selected agent: \(model.draft.name)").dockFont(.body, weight: .semibold).foregroundStyle(
                    Color.dockPrimaryText)
                Text(model.draft.remoteURL).dockFont(.body).foregroundStyle(Color.dockSecondaryText).textSelection(
                    .enabled)
            }
        }
    }

    private func signInActions(portal: Bool) -> some View {
        HStack(spacing: 8) {
            let signedIn = portal ? model.portalSignedIn : model.signedIn
            Text(signedIn ? "Signed in" : "Sign-in required").dockFont(.body).foregroundStyle(Color.dockSecondaryText)
            Spacer()
            if portal && signedIn {
                DockAsyncButton(showsProgressInPlace: true) {
                    await model.refreshCloud()
                } label: {
                    DockIconButtonLabel(icon: .arrowsClockwise, hasBackground: false, size: 24)
                }
                .buttonStyle(.dockHover)
                .accessibilityLabel("Refresh agents").help("Refresh agents")
            }
            DockAsyncButton(signedIn ? "Sign in again" : "Sign in") { await model.signIn() }
            if signedIn { DockAsyncButton("Sign out") { await model.signOut() } }
        }.buttonStyle(.dockSecondary).dockFont(.body, weight: .medium)
    }

    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { actionButtons }
            VStack(alignment: .leading, spacing: 8) { actionButtons }
        }
    }

    private var isEditingAdditional: Bool {
        model.draft.id != store.selected.id && model.draft.id != store.launchSettings.id
            && (model.draft.connectsAlongside != nil || store.connections.contains(where: { $0.id == model.draft.id }))
    }

    @ViewBuilder private var managementButtons: some View {
        if savedDraft?.mode == .ssh {
            Button("Register with Hermes Agent") { Task { await model.registerSavedSSHGateway() } }
        }
        if model.draft.connectsAlongside == true {
            Button("Disable gateway…") { confirmsDisable = true }
        } else {
            Button("Enable gateway") { model.setEnabled(true) }
        }
        Button("Make main…") { confirmsMakeMain = true }
        Button("Remove…", role: .destructive) { confirmsRemoval = true }
    }

    @ViewBuilder private var actionButtons: some View {
        Button {
            Task { await model.test() }
        } label: {
            DockActionLabel(title: "Test connection", pendingTitle: "Connecting…", isPending: model.isBusy)
        }.buttonStyle(.dockSecondary)
        if !store.environmentOverride {
            if isEditingAdditional {
                if savedDraft != nil {
                    DockMenu(outlined: true) {
                        managementButtons
                    } label: {
                        optionsLabel("Manage gateway")
                    }
                    .disabled(hasEdits)
                    .help(hasEdits ? "Save changes before managing this gateway." : "Manage this saved gateway")
                }
                Button(savedDraft == nil ? "Save and connect" : "Save changes") {
                    Task { await model.save(target: .alongside) }
                }
                .buttonStyle(.dockPrimary)
                .disabled(!hasEdits)
            } else {
                if model.draft == store.selected, store.selected.mode.supportsAlongside {
                    Button("Use Local and keep this gateway") { confirmsLocalAlongside = true }
                        .buttonStyle(.dockPrimary)
                } else if model.draft.mode.supportsAlongside,
                    model.draft.endpoint != store.launchSettings.endpoint,
                    model.draft.endpoint != store.selected.endpoint
                {
                    Button("Connect alongside") { Task { await model.save(target: .alongside) } }
                        .buttonStyle(.dockPrimary)
                }
                DockMenu(outlined: true) {
                    if savedDraft?.mode == .ssh {
                        Button("Register with Hermes Agent", icon: .plug) {
                            Task { await model.registerSavedSSHGateway() }
                        }
                        .disabled(hasEdits)
                    }
                    Button("Save for next restart", icon: .floppyDisk) { Task { await model.save() } }.disabled(
                        !hasEdits)
                    Button(hasEdits ? "Save and restart…" : "Restart Herm…", icon: .arrowClockwise) {
                        confirmsRestart = true
                    }
                } label: {
                    optionsLabel("Main gateway options")
                }
                .disabled(!hasEdits && !hasPendingMain && savedDraft?.mode != .ssh)
            }
        }
    }

    private func optionsLabel(_ title: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
            DockIcon(.caretDown, size: 11, color: .dockSecondaryText)
                .accessibilityHidden(true)
        }
    }

    private func newConnection() {
        var draft = GatewayConnectionSettings()
        draft.mode = .remote
        draft.name = "Remote"
        draft.connectsAlongside = true
        model.select(draft)
    }

    private var availableModes: [GatewayConnectionSettings.Mode] {
        if isEditingAdditional && model.draft.mode == .local { return [.local] }
        return GatewayConnectionSettings.Mode.allCases.filter {
            !isEditingAdditional || $0.supportsAlongside
        }
    }

    private func modeDefaultName(_ mode: GatewayConnectionSettings.Mode) -> String {
        mode == .ssh ? "SSH" : mode.rawValue.capitalized
    }

    private func field(_ title: String, text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).dockFont(.body, weight: .semibold).foregroundStyle(Color.dockPrimaryText)
            TextField(prompt, text: text).textFieldStyle(.dockGlass).dockFont(.body)
                .accessibilityLabel(title)
        }
    }

    private func modeTitle(_ mode: GatewayConnectionSettings.Mode) -> String {
        switch mode {
        case .local: "Local gateway"
        case .remote: "Remote gateway"
        case .ssh: "Connect via SSH"
        case .cloud: "Hermes Cloud"
        }
    }
}

private struct GatewayWorkspaceStatus: View {
    let workspace: SecondaryGatewayWorkspace

    var body: some View {
        let state = workspace.reachability
        GatewayConnectionStatusLabel(
            title: state.title, issue: state == .unavailable ? workspace.issue : nil, connected: state == .connected)
    }
}

private struct GatewayConnectionStatus: View {
    let runtime: DockModel
    @State private var connected = false
    @State private var issue: String?

    var body: some View {
        GatewayConnectionStatusLabel(
            title: connected ? "Connected" : issue == nil ? "Connecting…" : "Unavailable",
            issue: issue, connected: connected
        )
        .onReceive(runtime.$isHermesConnected.removeDuplicates()) { connected = $0 }
        .onReceive(runtime.$hermesConnectionIssue.removeDuplicates()) { issue = $0 }
    }
}

private struct GatewayConnectionStatusLabel: View {
    let title: String
    var issue: String? = nil
    var connected = false

    var body: some View {
        HStack(spacing: 4) {
            if connected || issue != nil {
                DockIcon(connected ? .checkCircle : .warningCircle, size: 12)
            }
            Text(title).lineLimit(1)
        }
        .dockFont(.metadata)
        .foregroundStyle(issue == nil ? Color.dockSecondaryText : Color.dockWarning)
        .help(issue ?? title)
    }
}
