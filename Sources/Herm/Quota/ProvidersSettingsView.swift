import SwiftUI

/// One row of Hermes' provider catalog (`model.options` with
/// `include_unconfigured`). Unconfigured rows carry Hermes' own setup hint.
struct HermesProviderRow: Identifiable, Equatable {
    enum Access: Equatable { case apiKey, browser, external }

    let slug: String
    let name: String
    let authenticated: Bool
    let isCurrent: Bool
    let isUserDefined: Bool
    let authType: String?
    let keyEnv: String?
    let warning: String?
    let totalModels: Int

    var id: String { slug }

    /// How Herm can connect this provider: a pasted key (`model.save_key`),
    /// a browser sign-in (`hermes auth add`), or only through `hermes model`.
    var access: Access {
        if AddPoolAccountSheet.browserSignInProviders.contains(slug) { return .browser }
        if isUserDefined || Self.externalSlugs.contains(slug) { return .external }
        if let authType, authType != "api_key" { return .external }
        return .apiKey
    }

    private static let externalSlugs: Set<String> = ["bedrock", "vertex", "copilot", "copilot-acp", "custom", "moa"]

    static func rows(from result: [String: Any]) -> [Self] {
        (result["providers"] as? [[String: Any]] ?? []).compactMap { row in
            guard let slug = row["slug"] as? String, !slug.isEmpty else { return nil }
            return Self(
                slug: slug,
                name: (row["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? slug,
                authenticated: row["authenticated"] as? Bool ?? true,
                isCurrent: row["is_current"] as? Bool ?? false,
                isUserDefined: row["is_user_defined"] as? Bool ?? false,
                authType: row["auth_type"] as? String,
                keyEnv: row["key_env"] as? String,
                warning: row["warning"] as? String,
                totalModels: row["total_models"] as? Int ?? (row["models"] as? [Any])?.count ?? 0
            )
        }
    }
}

/// Settings → Providers: Hermes' whole provider catalog, connected first.
/// Accounts are added with the same sheet and sign-in flow as Quota.
struct ProvidersSettingsView: View {
    @ObservedObject var model: DockModel
    @ObservedObject var control: ControlCenterModel

    private enum Filter: Hashable { case all, connected, available }

    private var rows: [HermesProviderRow] { control.hermesProviderRows ?? [] }
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var query = ""
    @State private var filter = Filter.all
    @State private var expanded: String?
    @State private var keyDraft = ""
    @State private var busySlug: String?
    @State private var actionError: [String: String] = [:]
    @State private var actionSuccess: [String: String] = [:]
    @State private var addingAccountFor: String?
    @State private var confirmingDisconnect: ControlCenterModel.ProviderDisconnect?

    private var visible: [HermesProviderRow] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        return rows.filter { row in
            (needle.isEmpty || row.name.lowercased().contains(needle) || row.slug.contains(needle))
                && (filter == .all || (filter == .connected) == row.authenticated)
        }
    }

    var body: some View {
        let matches = visible
        let connected = matches.filter(\.authenticated)
        let available = matches.filter { !$0.authenticated }
        VStack(alignment: .leading, spacing: DockSpacing.page) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DockSpacing.control) {
                    providerSearch.frame(minWidth: 160, idealWidth: 160, maxWidth: .infinity)
                    filterActions.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: DockSpacing.control) {
                    providerSearch
                    filterActions
                }
            }
            if !connected.isEmpty {
                section("Connected", count: connected.count, rows: connected)
            }
            if !available.isEmpty {
                section("Available", count: available.count, rows: available)
            }
            if matches.isEmpty {
                if isLoading {
                    DockLoadingState(title: "Loading providers…")
                } else if let loadError {
                    DockEmptyState(title: "Providers unavailable", detail: loadError, icon: .warning) {
                        Button("Retry", action: load).buttonStyle(.dockSecondary)
                    }
                } else if rows.isEmpty {
                    DockEmptyState(title: "No providers reported", detail: "Refresh to check Hermes Agent again.")
                } else {
                    DockEmptyState(title: "No matching providers", icon: .magnifyingGlass) {
                        Button("Clear filters") {
                            query = ""
                            filter = .all
                        }.buttonStyle(.dockLink)
                    }
                }
            } else if let loadError, !isLoading {
                ModalNote(text: "Showing the last provider list. " + loadError, icon: .warning, tone: .dockWarning)
            }
        }
        .task { load() }
        .dockSheet(item: Binding(get: { addingAccountFor.map(SheetProvider.init) }, set: { addingAccountFor = $0?.id }))
        {
            item in
            AddPoolAccountSheet(control: control, initialProvider: item.id, onAdded: { load() })
        }
        .confirmationDialog(
            "Disconnect \(confirmingDisconnect?.row.name ?? "provider")?",
            isPresented: Binding(get: { confirmingDisconnect != nil }, set: { if !$0 { confirmingDisconnect = nil } }),
            presenting: confirmingDisconnect
        ) { target in
            Button("Disconnect", role: .destructive) { disconnect(target) }
        } message: { _ in
            Text("Hermes removes this provider's saved key and signed-in accounts for this profile.")
        }
    }

    private var providerSearch: some View {
        DockSearchField(placeholder: "Search providers", text: $query)
    }

    private var filterActions: some View {
        HStack(spacing: DockSpacing.control) {
            DockSegmentedPicker(
                selection: $filter, options: [(.all, "All"), (.connected, "Connected"), (.available, "Available")])
            Spacer(minLength: 0)
            DockIconButton(
                icon: .arrowsClockwise, label: "Reload providers from Hermes", isBusy: isLoading, hasBackground: false,
                action: load)
        }
    }

    private struct SheetProvider: Identifiable { let id: String }

    private func section(_ title: String, count: Int, rows: [HermesProviderRow]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            DockSectionLabel(title: title, count: count)
            VStack(spacing: 8) {
                ForEach(rows) { row in
                    providerRow(row).dockCard(padding: 0)
                }
            }
        }
    }

    private func poolCount(_ slug: String) -> Int {
        control.providerQuotas.filter { $0.hermesCredential?.provider == slug }.count
    }

    private func providerRow(_ row: HermesProviderRow) -> some View {
        let isExpanded = expanded == row.slug
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.18)) { expanded = isExpanded ? nil : row.slug }
                keyDraft = ""
            } label: {
                HStack(spacing: 10) {
                    ProviderMarkBadge(mark: ProviderMark(hermesProvider: row.slug), size: 24)
                        .opacity(row.authenticated ? 1 : 0.6)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(row.name)
                                .dockFont(.rowTitle, weight: .semibold)
                                .foregroundStyle(Color.dockPrimaryText)
                            if row.isCurrent { tag("Current", color: .dockAccent) }
                        }
                        Text(subtitle(row))
                            .dockFont(.metadata)
                            .foregroundStyle(Color.dockMetadataText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    tag(accessTitle(row.access), color: .dockMetadataText)
                    DockIcon(isExpanded ? .caretDown : .caretRight)
                        .foregroundStyle(Color.dockMetadataText)
                }
                .dockPadding(.horizontal, 12)
                .dockPadding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.dockPress)
            .accessibilityLabel("\(row.name), \(row.authenticated ? "connected" : "not connected")")

            if isExpanded {
                detail(row)
                    .dockPadding(.top, 12)
                    .dockPadding(.horizontal, 12)
                    .dockPadding(.leading, 34)
                    .dockPadding(.bottom, 12)
                    .transition(.dockPanelReveal)
            }
        }
    }

    private func subtitle(_ row: HermesProviderRow) -> String {
        var parts = [row.slug]
        if row.totalModels > 0 { parts.append("\(row.totalModels) model\(row.totalModels == 1 ? "" : "s")") }
        let pooled = poolCount(row.slug)
        if pooled > 0 { parts.append("\(pooled) pooled account\(pooled == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    private func accessTitle(_ access: HermesProviderRow.Access) -> String {
        switch access {
        case .apiKey: "API key"
        case .browser: "Sign-in"
        case .external: "External"
        }
    }

    private func tag(_ text: String, color: Color) -> some View {
        Text(text)
            .dockFont(.compactStatus, weight: .semibold)
            .foregroundStyle(color)
            .dockPill()
    }

    @ViewBuilder
    private func detail(_ row: HermesProviderRow) -> some View {
        let busy = busySlug == row.slug
        VStack(alignment: .leading, spacing: 10) {
            switch row.access {
            case .apiKey:
                HStack(spacing: 8) {
                    SecureField(row.keyEnv.map { "Paste \($0)" } ?? "Paste an API key", text: $keyDraft)
                        .textFieldStyle(.dockGlass)
                        .onSubmit { saveKey(row) }
                    Button(row.authenticated ? "Replace Key" : "Save Key") { saveKey(row) }
                        .buttonStyle(.dockPrimary)
                        .disabled(busy || keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                ModalNote(
                    text: "Saved by Hermes in its own .env\(row.keyEnv.map { " as \($0)" } ?? "").", icon: .lockSimple)
            case .browser:
                ModalNote(
                    text: row.authenticated
                        ? "Signed in. Add another account to let Hermes rotate between them."
                        : "Sign in through your browser. Hermes keeps the account in its credential pool.",
                    icon: .user)
            case .external:
                ModalNote(text: row.warning ?? "Configure this provider with Hermes' setup wizard.", icon: .info)
                HStack(spacing: 6) {
                    Text("hermes model")
                        .dockFont(.code)
                        .foregroundStyle(Color.dockPrimaryText)
                        .textSelection(.enabled)
                    DockCopyButton("hermes model", accessibilityLabel: "Copy command", presentation: .icon)
                        .buttonStyle(.dockPress)
                }
            }

            if let error = actionError[row.slug] {
                ModalNote(text: error, icon: .warning, tone: .dockWarning)
            }
            if let success = actionSuccess[row.slug] {
                ModalNote(text: success, icon: .info)
            }
            if !control.usesMacSources {
                ModalNote(
                    text: "Backend quota and OpenRouter balance appear when supported by the connected gateway.",
                    icon: .info)
            }

            HStack(spacing: 8) {
                if row.access == .browser && !row.authenticated {
                    Button {
                        addingAccountFor = row.slug
                    } label: {
                        DockIconLabel("Sign In", icon: .user)
                    }
                    .buttonStyle(.dockPrimary)
                } else if row.access != .external {
                    Button {
                        addingAccountFor = row.slug
                    } label: {
                        DockIconLabel(
                            control.usesMacSources ? "Add Pool Account" : "Backend Sign-In", icon: .plus)
                    }
                    .buttonStyle(.dockSecondary)
                }
                Spacer()
                if busy { DockLoadingIndicator().controlSize(.small) }
                if row.authenticated, !row.isUserDefined, row.access != .external,
                    let target = control.providerDisconnect(for: row)
                {
                    Button("Disconnect", role: .destructive) { confirmingDisconnect = target }
                        .buttonStyle(.dockSecondary)
                        .disabled(busy)
                }
            }
            .controlSize(.small)
        }
    }

    // MARK: - Hermes RPC

    private func load() {
        isLoading = true
        Task {
            do {
                try await control.loadHermesProviderRows()
                control.refreshProviderQuota(quiet: true)
                loadError = nil
            } catch {
                loadError = HermesDiagnosticsService.safeSummary(error.localizedDescription)
            }
            isLoading = false
        }
    }

    private func saveKey(_ row: HermesProviderRow) {
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        busySlug = row.slug
        actionError[row.slug] = nil
        actionSuccess[row.slug] = nil
        Task {
            do {
                try await control.saveHermesProviderKey(key, row: row)
                keyDraft = ""
                actionSuccess[row.slug] = "Key saved on the backend. Quota and balance are checked separately."
            } catch let error as BotKeyShareError {
                keyDraft = ""
                actionError[row.slug] = HermesDiagnosticsService.safeSummary(error.localizedDescription)
            } catch {
                actionError[row.slug] = HermesDiagnosticsService.safeSummary(error.localizedDescription)
            }
            busySlug = nil
        }
    }

    private func disconnect(_ target: ControlCenterModel.ProviderDisconnect) {
        let row = target.row
        busySlug = row.slug
        actionError[row.slug] = nil
        actionSuccess[row.slug] = nil
        Task {
            do { try await control.disconnectHermesProvider(target) } catch {
                actionError[row.slug] = HermesDiagnosticsService.safeSummary(error.localizedDescription)
            }
            busySlug = nil
        }
    }

}
