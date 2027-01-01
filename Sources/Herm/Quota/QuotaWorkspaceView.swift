import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct QuotaWorkspaceLayout: Equatable, Sendable {
    static let cardInset: CGFloat = 14
    static let windowGap: CGFloat = 24
    private static let minimumWindowWidth: CGFloat = 240

    let stacksOverview: Bool
    let stacksAccount: Bool
    let separatesInsights: Bool
    private let windowCapacity: Int

    init(width: CGFloat) {
        stacksOverview = width < 700
        stacksAccount = width < 720
        separatesInsights = width >= 1000
        windowCapacity = Self.windowCapacity(cardWidth: width)
    }

    func windowColumns(count: Int) -> Int {
        min(count, windowCapacity)
    }

    private static func windowCapacity(cardWidth: CGFloat) -> Int {
        let contentWidth = cardWidth - 2 * cardInset
        return max(1, Int((contentWidth + windowGap) / (minimumWindowWidth + windowGap)))
    }
}

/// The fullscreen Quota destination: an overview of the whole provider pool,
/// then one signage card per connected provider, then providers that can be
/// connected. Every figure comes from a provider report; nothing is estimated
/// except the forecasts that `QuotaForecasting` labels as such.
struct QuotaWorkspaceView: View {
    @ObservedObject var control: ControlCenterModel
    var combinedSources: [GatewayReportSource] = []
    var onSelectGateway: (String) -> Void = { _ in }
    @State private var layout = QuotaWorkspaceLayout(width: 0)
    @State private var comparing = false
    @State private var quotaByGateway: [String: [ProviderQuotaSnapshot]] = [:]
    @State private var refreshByGateway: [String: ProjectionRefreshState] = [:]

    private var combined: Bool { combinedSources.count > 1 }
    private var rows: [QuotaGatewayReading] {
        combinedSources.flatMap { source in
            (quotaByGateway[source.id] ?? source.control.providerQuotas).map {
                QuotaGatewayReading(
                    gatewayID: source.id, gatewayName: source.name, snapshot: $0, isLocalGateway: source.option.isLocal)
            }
        }
    }
    private var combinedRefreshStates: [ProjectionRefreshState] {
        combinedSources.compactMap { refreshByGateway[$0.id] ?? $0.control.refreshState(for: "provider.quota") }
    }
    private var isRefreshing: Bool {
        combined ? combinedRefreshStates.contains(where: \.isRefreshing) : refreshState?.isRefreshing == true
    }

    private func refreshQuotas(scheduled: Bool = false) {
        if combined {
            for source in combinedSources { source.control.refreshProviderQuota(quiet: scheduled) }
        } else {
            control.refreshProviderQuota(quiet: scheduled)
        }
    }
    @AppStorage("dock.quota.autoRefreshMinutes") private var storedAutoRefreshMinutes = 0
    private var autoRefreshMinutes: Int { QuotaPollSchedule.pageMinutes(storedAutoRefreshMinutes) }
    @Environment(\.dockHostVisible) private var hostVisible
    @AppStorage(QuotaRailRing.preferenceKey) private var showsQuotaRings = QuotaRailRing.defaultShown
    @AppStorage(ChatQuotaSettingsKey.chip) private var showsQuotaChip = true
    @AppStorage(ChatQuotaSettingsKey.dropBanner) private var showsQuotaDropBanner = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var connectTarget: QuotaProviderDescriptor?
    @State private var addingPoolAccount = false
    @State private var gatewayForNewAccount: GatewayReportSource?
    @State private var showsPoolRotation = false
    @State private var signInSlug: String?
    @State private var renamingProviderID: String?
    @State private var renameDraft = ""
    @State private var draggingProviderID: String?
    @State private var removalCandidate: ProviderQuotaSnapshot?
    @State private var disconnectCandidate: ControlCenterModel.ProviderDisconnect?
    @State private var legacyKeys: Set<String> = []
    @State private var legacyKeyCandidate: QuotaProviderDescriptor?
    @State private var disconnectError: String?
    @FocusState private var renameFieldFocused: Bool
    @State private var isSyncingPeak = false
    @State private var peakSyncError: String?
    @State private var peakSyncedAt = ProviderPeakSchedule.syncedAt

    private var refreshState: ProjectionRefreshState? { control.refreshState(for: "provider.quota") }

    /// The user's drag-and-drop order, shared with the notch Quota tab.
    private var connectedSnapshots: [ProviderQuotaSnapshot] {
        combined ? rows.map(\.summarySnapshot) : control.providerQuotas
    }

    private var availableDescriptors: [QuotaProviderDescriptor] {
        guard !combined else { return [] }
        let connectedIDs = control.providerQuotas.map(\.provider)
        return QuotaProviderCatalog.all.filter { descriptor in
            control.isRegisteredInSettings(descriptor)
                && !connectedIDs.contains { $0 == descriptor.id || $0.hasPrefix(descriptor.id + "-") }
        }
    }

    private var canReorder: Bool { !combined && control.providerQuotas.count > 1 }

    var body: some View {
        let connected = connectedSnapshots
        let available = availableDescriptors
        let interval = QuotaPollSchedule.pageInterval(minutes: autoRefreshMinutes, visible: hostVisible)

        VStack(alignment: .leading, spacing: 16) {
            toolbar

            if isRefreshing && connected.isEmpty {
                compactMessage(
                    title: "Reading provider quota…",
                    detail: "Each connected provider is asked for its current windows.")
            } else {
                TimelineView(.everyMinute) { context in
                    VStack(alignment: .leading, spacing: 16) {
                        if connected.isEmpty {
                            compactMessage(
                                title: "No provider quota yet",
                                detail: combined
                                    ? "Add an account to a gateway to see its remaining capacity and reset windows."
                                    : "Connect a provider below to see its remaining capacity and reset windows."
                            )
                        } else {
                            overview(connected, now: context.date)
                            if connected.count > 1 {
                                DockTabBar(options: [false, true], selection: $comparing) {
                                    $0 ? "Compare providers" : "Accounts"
                                }
                            }
                            if comparing && connected.count > 1 {
                                comparison(connected, now: context.date)
                            } else {
                                providerList(connected, now: context.date)
                            }
                        }
                    }
                }

                if !available.isEmpty {
                    availableSection(available)
                }
            }

            if combined {
                ForEach(combinedSources) { source in
                    if let state = refreshByGateway[source.id], let error = state.error {
                        Text("\(source.name) · \(state.isStale ? "Showing last successful data. " : "")\(error)")
                            .dockFont(.metadata)
                            .foregroundStyle(Color.dockWarning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else if let state = refreshState, let error = state.error {
                Text(state.isStale ? "Showing last successful data. \(error)" : error)
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockWarning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .dockPadding(.top, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: QuotaWorkspaceLayout.self) {
            QuotaWorkspaceLayout(width: $0.size.width)
        } action: {
            layout = $0
        }
        .dockSheet(item: $connectTarget) { descriptor in
            ProviderConnectSheet(descriptor: descriptor, control: control)
        }
        .dockSheet(isPresented: $addingPoolAccount) { AddPoolAccountSheet(control: control) }
        .dockSheet(item: $gatewayForNewAccount) { source in
            AddPoolAccountSheet(control: source.control)
        }
        .dockSheet(isPresented: $showsPoolRotation) {
            DockModal(
                title: "Account rotation",
                subtitle: "Choose how Hermes selects accounts within each provider’s pool.",
                onClose: { showsPoolRotation = false }
            ) {
                ScrollView {
                    QuotaPoolRotationSettings(model: control.poolRotation, providers: control.hermesProviderRows ?? [])
                }
                .frame(height: 180)
            } footer: {
                Spacer()
                Button("Done") { showsPoolRotation = false }
                    .buttonStyle(.dockPrimary)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .dockSheet(item: Binding(get: { signInSlug.map(SlugItem.init) }, set: { signInSlug = $0?.id })) { item in
            AddPoolAccountSheet(
                control: control, initialProvider: item.id,
                onAdded: {
                    Task {
                        try? await control.loadHermesProviderRows()
                        control.refreshProviderQuota()
                    }
                })
        }
        .task(id: control.usesMacSources ? connectedSnapshots.map(\.provider) : nil) {
            legacyKeys = []
            guard control.usesMacSources else { return }
            do {
                let keys = try await ProviderKeyStore().presentKeys()
                if !Task.isCancelled { legacyKeys = keys }
            } catch { if !Task.isCancelled { disconnectError = "Herm could not read saved quota keys." } }
        }
        .task(id: interval) {
            guard let interval else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: interval, tolerance: .seconds(1)) } catch { return }
                guard !Task.isCancelled else { return }
                // Each gateway coalesces its own scheduled reads. A busy peer must not block the other reports.
                refreshQuotas(scheduled: true)
            }
        }
        .onReceive(
            Publishers.MergeMany(
                combinedSources.map { source in
                    source.control.$providerQuotas.map { (source.id, $0) }
                })
        ) { id, readings in
            if quotaByGateway[id] != readings { quotaByGateway[id] = readings }
        }
        .onReceive(
            Publishers.MergeMany(
                combinedSources.map { source in
                    source.control.$projectionRefreshStates.map { (source.id, $0["provider.quota"]) }
                })
        ) { id, state in
            if refreshByGateway[id] != state { refreshByGateway[id] = state }
        }
        .task { if !combined { try? await control.loadHermesProviderRows() } }
        .task { if !combined { await control.configEditor.load() } }  // rotation strategy for the credential menu
        .confirmationDialog(
            "Disconnect \(disconnectCandidate?.row.name ?? "provider")?",
            isPresented: Binding(get: { disconnectCandidate != nil }, set: { if !$0 { disconnectCandidate = nil } }),
            presenting: disconnectCandidate
        ) { target in
            Button("Disconnect", role: .destructive) { disconnect(target) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Hermes removes this provider's saved key and signed-in accounts for this profile.")
        }
        .confirmationDialog(
            "Remove saved quota key?",
            isPresented: Binding(get: { legacyKeyCandidate != nil }, set: { if !$0 { legacyKeyCandidate = nil } }),
            presenting: legacyKeyCandidate
        ) { descriptor in
            Button("Remove Key", role: .destructive) {
                do {
                    try control.removeLegacyQuotaKey(for: descriptor)
                    if let key = descriptor.storageKey { legacyKeys.remove(key) }
                } catch {
                    disconnectError = HermesDiagnosticsService.safeSummary(error.localizedDescription)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { descriptor in
            Text("Herm removes the key it saved for \(descriptor.displayName) quota.")
        }
        .alert(
            "Couldn't disconnect",
            isPresented: Binding(get: { disconnectError != nil }, set: { if !$0 { disconnectError = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(disconnectError ?? "")
        }
        .confirmationDialog(
            removalTitle,
            isPresented: Binding(get: { removalCandidate != nil }, set: { if !$0 { removalCandidate = nil } }),
            titleVisibility: .visible,
            presenting: removalCandidate
        ) { snapshot in
            Button("Remove from Hermes", role: .destructive) {
                control.removeHermesPooledCredential(for: snapshot.provider)
            }
            Button("Cancel", role: .cancel) {}
        } message: { snapshot in
            if let credential = snapshot.hermesCredential {
                Text(
                    "Runs `hermes auth remove \(credential.provider) \(credential.id)`. Hermes stops using “\(credential.label)” (#\(credential.position) in its \(credential.provider) pool) for every agent, not just this page. Sign in again with `hermes auth add` to restore it."
                )
            }
        }
    }

    private func disconnect(_ target: ControlCenterModel.ProviderDisconnect) {
        Task {
            do { try await control.disconnectHermesProvider(target) } catch {
                disconnectError = HermesDiagnosticsService.safeSummary(error.localizedDescription)
            }
        }
    }

    private var removalTitle: String {
        guard let removalCandidate else { return "Remove account from Hermes?" }
        return "Remove \(removalCandidate.displayName) from Hermes?"
    }

    // MARK: Toolbar

    /// One row: what the inventory says on the left, the actions that change it on the right.
    /// Preferences (auto-refresh, sidebar rings) live in one options menu.
    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: DockSpacing.group) {
                toolbarStatus
                Spacer(minLength: DockSpacing.group)
                toolbarActions
            }
            VStack(alignment: .leading, spacing: DockSpacing.control) {
                toolbarStatus
                toolbarActions
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dockPadding(.bottom, DockSpacing.group)
        .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: DockLayout.hairline) }
    }

    private var toolbarStatus: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(
                QuotaWorkspacePresentation.overviewSentence(
                    providerCount: connectedSnapshots.count + availableDescriptors.count,
                    connectedCount: connectedSnapshots.count,
                    attentionCount: connectedSnapshots.filter(QuotaWorkspacePresentation.needsAttention).count,
                    showsAvailability: !combined
                )
            )
            .dockFont(.control, weight: .medium)
            .foregroundStyle(Color.dockPrimaryText)
            .lineLimit(1)
            .truncationMode(.tail)

            freshnessLine
        }
    }

    /// Fixed single-line slot for data freshness and transient peak-sync feedback, so the
    /// toolbar never changes height.
    @ViewBuilder
    private var freshnessLine: some View {
        Group {
            if isSyncingPeak {
                Text("Syncing peak hours…").foregroundStyle(Color.dockMetadataText)
            } else if let peakSyncError {
                Text(peakSyncError).foregroundStyle(Color.dockWarning).help(peakSyncError)
            } else {
                let lastSuccess =
                    combined ? combinedRefreshStates.compactMap(\.lastSuccess).min() : refreshState?.lastSuccess
                let updated =
                    lastSuccess.map { "Updated \($0.formatted(.dateTime.hour().minute()))" }
                    ?? "Not updated yet"
                let cadence =
                    autoRefreshMinutes == 0 ? "" : " · refreshes every \(Self.autoRefreshShort(autoRefreshMinutes))"
                Text(updated + cadence)
                    .foregroundStyle(
                        (combined ? combinedRefreshStates.contains(where: \.isStale) : refreshState?.isStale == true)
                            ? Color.dockWarning : Color.dockMetadataText
                    )
                    .help(
                        refreshState?.isStale == true
                            ? "The last refresh failed; figures are from this time." : "Last successful provider read")
            }
        }
        .dockFont(.metadata)
        .lineLimit(1)
        .truncationMode(.tail)
    }

    /// Icon actions sit at their drawn size, one tight step apart; a 44pt hit frame around
    /// each read as a gap. Peak-hour sync is an action, so it stays outside the options menu.
    private var toolbarActions: some View {
        HStack(spacing: DockSpacing.tight) {
            DockIconButton(
                icon: .arrowsClockwise,
                label: isRefreshing ? "Refreshing provider quota" : "Refresh provider quota",
                isBusy: isRefreshing, hasBackground: false,
                style: DockThemePalette(theme: DockThemeRuntime.current)
            ) { refreshQuotas() }

            quotaOptionsMenu

            if !combined && control.usesMacSources {
                syncPeakButton.dockPadding(.leading, DockSpacing.tight)
            }

            if combined {
                DockMenu {
                    ForEach(combinedSources) { source in
                        Button(source.name) { gatewayForNewAccount = source }
                    }
                } label: {
                    DockIconLabel("Add account", icon: .plus)
                }
                .buttonStyle(.dockPrimary)
                .fixedSize()
                .accessibilityLabel("Add account")
            } else {
                addAccountButton
            }
        }
        .fixedSize()
    }

    private var syncPeakButton: some View {
        Button(action: syncPeakHours) {
            DockActionLabel(title: "Sync peak hours", pendingTitle: "Syncing…", isPending: isSyncingPeak)
        }
        .buttonStyle(.dockSecondary)
        .disabled(isSyncingPeak)
        .fixedSize()
        .help(
            peakSyncedAt.map { ProviderPeakSchedule.syncSummary(syncedAt: $0) }
                ?? "Ask Herm to search the web for current provider peak and off-peak hours.")
    }

    private var addAccountButton: some View {
        Button {
            addingPoolAccount = true
        } label: {
            DockIconLabel("Add account", icon: .plus)
        }
        .buttonStyle(.dockPrimary)
        .fixedSize()
        .help("Add an account to a Hermes credential pool")
    }

    private var quotaOptionsMenu: some View {
        DockMenu {
            Toggle("Show in sidebar", isOn: $showsQuotaRings)
            Divider()
            DockMenuSection("Quota in chat") {
                Toggle("Show quota beside the composer", isOn: $showsQuotaChip)
                Toggle("Quota drop banner", isOn: $showsQuotaDropBanner)
            }
            Divider()
            DockMenuSection("Auto-refresh") {
                DockMenuChoices(selection: Binding(get: { autoRefreshMinutes }, set: { storedAutoRefreshMinutes = $0 }))
                {
                    ForEach(QuotaPollSchedule.pageChoices, id: \.self) { minutes in
                        DockMenuOption(Self.autoRefreshTitle(minutes), value: minutes)
                    }
                }
            }
            if !combined {
                Divider()
                Button("Account rotation…", icon: .gear) { showsPoolRotation = true }
                    .help("Choose a rotation strategy for each Hermes credential pool.")
            }
        } label: {
            DockIconButtonLabel(icon: .slidersHorizontal, hasBackground: false)
        }
        .fixedSize()
        .help("Quota options")
        .accessibilityLabel("Quota options")
        .accessibilityValue(
            "Sidebar rings \(showsQuotaRings ? "on" : "off"), auto-refresh \(Self.autoRefreshTitle(autoRefreshMinutes))"
        )
    }

    private func syncPeakHours() {
        guard !isSyncingPeak else { return }
        isSyncingPeak = true
        peakSyncError = nil
        Task {
            peakSyncError = await ProviderPeakSchedule.syncFromWeb()
            peakSyncedAt = ProviderPeakSchedule.syncedAt
            isSyncingPeak = false
        }
    }

    private static func autoRefreshShort(_ minutes: Int) -> String {
        minutes == 1 ? "minute" : "\(minutes) minutes"
    }

    private static func autoRefreshTitle(_ minutes: Int) -> String {
        switch minutes {
        case 0: "Off"
        case 1: "Every minute"
        default: "Every \(minutes) minutes"
        }
    }

    // MARK: Overview

    private func overview(_ snapshots: [ProviderQuotaSnapshot], now: Date) -> some View {
        let best = QuotaWorkspacePresentation.bestAvailable(snapshots)
        let attention = snapshots.filter(QuotaWorkspacePresentation.needsAttention)
        let reset = QuotaWorkspacePresentation.nextReset(snapshots, now: now)

        let remaining = best.flatMap(QuotaWorkspacePresentation.effectiveRemaining)
        let headroom = overviewMetric(
            title: "Most headroom",
            value: remaining.map { "\(Int($0.rounded()))%" } ?? "—",
            valueColor: remaining.map { Self.figureColor(for: ProviderQuotaWindow.threshold(forRemaining: $0)) }
                ?? .dockMetadataText,
            help: "The provider with the most capacity left in its tightest window."
        ) {
            if let best, remaining != nil {
                overviewProvider(
                    best, details: [QuotaWorkspacePresentation.limitingWindow(best)?.label].compactMap { $0 })
            } else {
                Text("No provider reported a percentage")
            }
        }
        let needsAttention = overviewMetric(
            title: "Needs attention",
            value: "\(attention.count) of \(snapshots.count)",
            valueColor: attention.isEmpty ? .dockPrimaryText : .dockWarning,
            help: "Providers with a window at or below 20% remaining."
        ) {
            if attention.isEmpty {
                Text("No low or exhausted windows reported")
            } else {
                DockChipFlow(spacing: 8, hugsContent: true) {
                    ForEach(Array(attention.enumerated()), id: \.offset) { _, snapshot in overviewProvider(snapshot) }
                }
            }
        }
        let nextReset = overviewMetric(
            title: reset?.restoresAttention == true ? "Next recovery" : "Next reset",
            value: reset.map { QuotaWorkspacePresentation.compactDuration(from: now, to: $0.date) } ?? "—",
            valueColor: reset == nil ? .dockMetadataText : .dockPrimaryText,
            help: reset?.restoresAttention == true
                ? "The soonest reset of a window that is low or exhausted." : "The soonest reported window reset."
        ) {
            if let reset {
                overviewProvider(
                    reset.snapshot,
                    details: [
                        reset.window.label,
                        reset.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()),
                    ])
            } else {
                Text("No reset times reported")
            }
        }

        let stacked = layout.stacksOverview
        let flow =
            stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 0))
        return flow {
            headroom
            overviewDivider(stacked: stacked)
            needsAttention
            overviewDivider(stacked: stacked)
            nextReset
        }
        .dockCard(padding: 0)
    }

    private func overviewDivider(stacked: Bool) -> some View {
        Color.dockBorderLight
            .frame(width: stacked ? nil : DockLayout.hairline, height: stacked ? DockLayout.hairline : nil)
            .dockPadding(stacked ? .horizontal : .vertical, DockSpacing.group)
    }

    private func overviewProvider(_ snapshot: ProviderQuotaSnapshot, details: [String] = []) -> some View {
        ProviderLabel(
            mark: Self.mark(for: snapshot), title: ([snapshot.displayName] + details).joined(separator: " · "))
    }

    private func overviewMetric<Detail: View>(
        title: String, value: String, valueColor: Color, help: String? = nil, @ViewBuilder detail: () -> Detail
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            DockSectionLabel(title: title)
            Text(value)
                .dockFont(.metric)
                .foregroundStyle(valueColor)
                .lineLimit(1)
            detail()
                .dockFont(.metadata)
                .foregroundStyle(Color.dockMetadataText)
                .lineLimit(2)
                .truncationMode(.tail)
        }
        .dockPadding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .help(help ?? "")
    }

    // MARK: Providers

    private func comparison(_ snapshots: [ProviderQuotaSnapshot], now: Date) -> some View {
        let accounts =
            combined ? rows : snapshots.map { QuotaGatewayReading(gatewayID: "", gatewayName: "", snapshot: $0) }
        return ProviderComparison(
            items: accounts, stacked: layout.stacksOverview,
            title: { combined ? $0.summarySnapshot.displayName : $0.snapshot.displayName }
        ) { account in
            let snapshot = account.snapshot
            ProviderLabel(mark: Self.mark(for: snapshot), title: snapshot.displayName)
                .dockFont(.navigation, weight: .semibold).foregroundStyle(Color.dockPrimaryText)
            if combined {
                GatewaySessionPill(name: account.gatewayName, isLocal: account.isLocalGateway)
            }
            if let detail = metadataLine(snapshot) {
                Text(detail).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
            }
            Text("Updated \(snapshot.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                .dockFont(.machineMetadata).foregroundStyle(Color.dockMetadataText)
            if snapshot.windows.isEmpty {
                missingWindows(snapshot)
            } else {
                ForEach(snapshot.windows) { window in
                    Divider()
                    QuotaWindowCell(window: window, now: now)
                }
            }
        }
        .dockCard(padding: QuotaWorkspaceLayout.cardInset)
    }

    private func providerList(_ snapshots: [ProviderQuotaSnapshot], now: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if combined {
                let accounts = rows
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(accounts) { account in
                        if account.id != accounts.first?.id { Divider() }
                        accountRow(account, now: now)
                            .dockPadding(.vertical, DockSpacing.group)
                    }
                }
                .dockPadding(.horizontal, QuotaWorkspaceLayout.cardInset)
                .dockCard(padding: 0)
            } else {
                DockSectionLabel(title: "Connected", count: snapshots.count)
                    .dockPadding(.top, 4)
                ForEach(snapshots, id: \.provider) { snapshot in
                    providerCard(snapshot, now: now)
                        .onDrop(
                            of: [UTType.text],
                            delegate: QuotaReorderDropDelegate(
                                targetID: snapshot.provider,
                                isEnabled: canReorder,
                                draggingID: $draggingProviderID,
                                move: { control.moveProviderQuota($0, to: $1) }
                            )
                        )
                }
            }
        }
        .animation(reduceMotion ? nil : .dockEase(duration: 0.2), value: snapshots.map(\.provider))
    }

    private func accountRow(_ account: QuotaGatewayReading, now: Date) -> some View {
        let snapshot = account.snapshot
        let identity = HStack(spacing: 10) {
            ProviderMarkBadge(mark: Self.mark(for: snapshot), size: 26)
            VStack(alignment: .leading, spacing: 4) {
                Text(snapshot.displayName)
                    .dockFont(.navigation, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                    .lineLimit(2)
                    .help(snapshot.displayName)
                GatewaySessionPill(name: account.gatewayName, isLocal: account.isLocalGateway)
                if let label = QuotaWorkspacePresentation.healthLabel(snapshot) {
                    QuotaHealthPill(
                        text: label, color: Self.color(for: QuotaWorkspacePresentation.worstThreshold(snapshot)))
                }
            }
        }
        let manage = Button("Manage") { onSelectGateway(account.gatewayID) }
            .buttonStyle(.dockSecondary)
            .fixedSize()
            .accessibilityLabel("Manage \(snapshot.displayName) on \(account.gatewayName)")
        let readings = VStack(alignment: .leading, spacing: DockSpacing.group) {
            if snapshot.windows.isEmpty {
                missingWindows(snapshot)
            } else {
                ForEach(snapshot.windows) { window in
                    QuotaWindowCell(
                        window: window, now: now, isCompact: true, accountLayout: layout)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        return Group {
            if layout.stacksAccount {
                VStack(alignment: .leading, spacing: DockSpacing.group) {
                    HStack {
                        identity
                        Spacer()
                        manage
                    }
                    readings
                }
            } else {
                HStack(spacing: QuotaWorkspaceLayout.windowGap) {
                    identity.frame(width: layout.separatesInsights ? 280 : 220, alignment: .leading)
                    readings
                    manage
                }
            }
        }
    }

    private func missingWindows(_ snapshot: ProviderQuotaSnapshot) -> some View {
        Text(
            snapshot.hermesCredential != nil && snapshot.provider.hasPrefix("hermes-pool-")
                ? "In rotation · No usage windows reported"
                : "No quota windows reported"
        )
        .dockFont(.body)
        .foregroundStyle(Color.dockMetadataText)
    }

    private func providerCard(_ snapshot: ProviderQuotaSnapshot, now: Date) -> some View {
        let health = QuotaWorkspacePresentation.worstThreshold(snapshot)

        return VStack(alignment: .leading, spacing: 14) {
            providerHeader(snapshot, health: health)
            peakStatusLine(snapshot.provider, now: now)

            if snapshot.windows.isEmpty {
                missingWindows(snapshot)
            } else {
                LazyVGrid(
                    columns: Array(
                        repeating: GridItem(.flexible(), spacing: QuotaWorkspaceLayout.windowGap, alignment: .top),
                        count: layout.windowColumns(count: snapshot.windows.count)),
                    alignment: .leading,
                    spacing: 16
                ) {
                    ForEach(snapshot.windows) { window in
                        QuotaWindowCell(window: window, now: now)
                    }
                }
            }
        }
        .dockCard(padding: QuotaWorkspaceLayout.cardInset)
        .contextMenu { providerActions(snapshot) }
    }

    private func providerHeader(
        _ snapshot: ProviderQuotaSnapshot, health: ProviderQuotaThreshold
    ) -> some View {
        HStack(spacing: 10) {
            if canReorder {
                dragHandle(snapshot)
            }

            ProviderMarkBadge(mark: Self.mark(for: snapshot), size: 26)

            VStack(alignment: .leading, spacing: 2) {
                if renamingProviderID == snapshot.provider {
                    renameField(snapshot)
                } else {
                    Text(snapshot.displayName)
                        .dockFont(.navigation, weight: .semibold)
                        .foregroundStyle(Color.dockPrimaryText)
                        .lineLimit(1)
                        .onTapGesture(count: 2) { beginRename(snapshot) }
                        .help("Double-click to rename")
                }
                if let error = control.providerQuotaActionErrors[snapshot.provider] {
                    Text(error)
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockWarning)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(error)
                } else if let metadata = metadataLine(snapshot) {
                    Text(metadata)
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockMetadataText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 8)

            if let credential = snapshot.hermesCredential, control.isHermesActiveCredential(credential) {
                QuotaHealthPill(text: "Active", color: .dockAccent)
                    .help("Hermes picks this account for the next request (hermes auth list marks it ←).")
            }

            if control.isQuotaOnly(snapshot) {
                QuotaHealthPill(text: "Quota only", color: .dockMetadataText)
                    .help(
                        snapshot.usesExternalCredentials
                            ? "Herm reads this quota from a local credential outside the selected Hermes profile."
                            : "Not a Hermes provider. Herm only reads its quota; it isn't in Settings → Providers."
                    )
            }

            if let label = QuotaWorkspacePresentation.healthLabel(snapshot) {
                QuotaHealthPill(text: label, color: Self.color(for: health))
            }

            if control.isActionPending(ControlCenterModel.hermesCredentialRemovalActionID(snapshot.provider))
                || control.isActionPending(ControlCenterModel.hermesCredentialPrimaryActionID(snapshot.provider))
            {
                DockLoadingIndicator()
                    .controlSize(.small)
                    .frame(width: DockControlMetrics.compactHeight, height: DockControlMetrics.compactHeight)
                    .accessibilityLabel("Removing \(snapshot.displayName) from Hermes")
            } else {
                DockMenu {
                    providerActions(snapshot)
                } label: {
                    DockIcon(.dotsThree, size: 15, color: Color.dockSecondaryText)
                        .frame(width: DockControlMetrics.compactHeight, height: DockControlMetrics.compactHeight)
                        .contentShape(Rectangle())
                }
                .fixedSize()
                .help("Provider actions")
                .accessibilityLabel("Actions for \(snapshot.displayName)")
            }
        }
    }

    /// Pooled accounts outside the quota catalog take their Hermes provider's mark.
    static func mark(for snapshot: ProviderQuotaSnapshot) -> ProviderMark {
        if snapshot.provider.hasPrefix("hermes-pool-"), let credential = snapshot.hermesCredential {
            return ProviderMark(hermesProvider: credential.provider)
        }
        return ProviderMark(providerID: snapshot.provider, displayName: snapshot.displayName)
    }

    private func metadataLine(_ snapshot: ProviderQuotaSnapshot) -> String? {
        var parts: [String] = []
        if !combined, control.getProviderNickname(for: snapshot.provider) != nil,
            let reported = control.reportedProviderName(for: snapshot.provider),
            reported != snapshot.displayName
        {
            parts.append(reported)
        }
        if let credential = snapshot.hermesCredential { parts.append("Hermes pool · \(credential.label)") }
        if let model = snapshot.model { parts.append(model) }
        if let detail = snapshot.safeDetail { parts.append(detail) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func dragHandle(_ snapshot: ProviderQuotaSnapshot) -> some View {
        DockIcon(.list)
            .dockFont(.metadata, weight: .semibold)
            .foregroundStyle(Color.dockMetadataText)
            .frame(width: 16, height: DockControlMetrics.compactHeight)
            .contentShape(Rectangle())
            .modifier(DockDragCursor(isEnabled: true, isDragging: false))
            .onDrag {
                draggingProviderID = snapshot.provider
                return NSItemProvider(object: snapshot.provider as NSString)
            } preview: {
                HStack(spacing: 8) {
                    ProviderMarkBadge(mark: Self.mark(for: snapshot), size: 20)
                    Text(snapshot.displayName)
                        .dockFont(.body, weight: .semibold)
                        .foregroundStyle(Color.dockPrimaryText)
                }
                .dockPadding(.horizontal, 12)
                .dockPadding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: DockControlMetrics.paneRadius, style: .continuous)
                        .dockSurfaceFill(Color.dockSurface4)
                )
            }
            .help("Drag to reorder")
            // Move up/down in the actions menu is the accessible path.
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func providerActions(_ snapshot: ProviderQuotaSnapshot) -> some View {
        Button("Rename…", icon: .pencilSimple) { beginRename(snapshot) }
        if control.getProviderNickname(for: snapshot.provider) != nil {
            Button("Restore reported name", icon: .arrowCounterClockwise) {
                control.removeProviderNickname(for: snapshot.provider)
            }
        }
        if canReorder {
            let ids = control.providerQuotas.map(\.provider)
            Divider()
            Button("Move up", icon: .arrowUp) {
                withReorderAnimation { control.moveProviderQuota(snapshot.provider, by: -1) }
            }
            .disabled(ids.first == snapshot.provider)
            Button("Move down", icon: .arrowDown) {
                withReorderAnimation { control.moveProviderQuota(snapshot.provider, by: 1) }
            }
            .disabled(ids.last == snapshot.provider)
        }
        if let website = QuotaWorkspacePresentation.descriptor(forProvider: snapshot.provider)?.website {
            Divider()
            Button("Open provider website", icon: .arrowSquareOut) {
                ExternalOpen.open(website)
            }
        }
        if let credential = snapshot.hermesCredential {
            Divider()
            if !(control.isHermesActiveCredential(credential) && control.isHermesPinnedPrimary(credential)) {
                // round_robin rewrites the order after every pick, so "first" only means next in line.
                let rotates = control.poolStrategy(for: credential.provider) == "round_robin"
                Button(rotates ? "Make next in line" : "Make primary", icon: .arrowUp) {
                    control.makeHermesPooledCredentialPrimary(for: snapshot.provider)
                }
            }
            Button("Remove from Hermes…", icon: .trash, role: .destructive) {
                removalCandidate = snapshot
            }
        } else if let row = control.hermesDisconnectRow(for: snapshot), row.authenticated,
            let target = control.providerDisconnect(for: row)
        {
            Divider()
            Button("Disconnect…", icon: .trash, role: .destructive) { disconnectCandidate = target }
        }
        if control.usesMacSources, let descriptor = QuotaProviderCatalog.descriptor(for: snapshot.provider),
            let storageKey = descriptor.storageKey, legacyKeys.contains(storageKey)
        {
            Divider()
            Button("Remove Saved Quota Key…", icon: .trash, role: .destructive) { legacyKeyCandidate = descriptor }
        }
    }

    private func withReorderAnimation(_ body: () -> Void) {
        if reduceMotion { body() } else { withAnimation(.dockEase(duration: 0.2), body) }
    }

    // MARK: Rename

    private func renameField(_ snapshot: ProviderQuotaSnapshot) -> some View {
        TextField(control.reportedProviderName(for: snapshot.provider) ?? snapshot.displayName, text: $renameDraft)
            .textFieldStyle(.plain)
            .dockFont(.body, weight: .semibold)
            .foregroundStyle(Color.dockPrimaryText)
            .focused($renameFieldFocused)
            .onSubmit { commitRename(snapshot.provider) }
            .onExitCommand { renamingProviderID = nil }
            .onChange(of: renameFieldFocused) { _, focused in
                if !focused { commitRename(snapshot.provider) }
            }
            .dockPadding(.horizontal, 6)
            .frame(maxWidth: 280, minHeight: 22)
            .background(
                RoundedRectangle(cornerRadius: DockLayout.controlRadius - 2, style: .continuous)
                    .dockSurfaceFill(Color.dockControlSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DockLayout.controlRadius - 2, style: .continuous)
                    .stroke(Color.dockAccent.opacity(0.7), lineWidth: 1)
            )
            .accessibilityLabel("Provider name")
            .help("Return saves, Escape cancels. Leave empty to restore the reported name.")
    }

    private func beginRename(_ snapshot: ProviderQuotaSnapshot) {
        renameDraft = snapshot.displayName
        renamingProviderID = snapshot.provider
        // The field is inserted in this update; focus it on the next one.
        Task { @MainActor in renameFieldFocused = true }
    }

    private func commitRename(_ providerID: String) {
        guard renamingProviderID == providerID else { return }
        renamingProviderID = nil
        let name = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == control.reportedProviderName(for: providerID) {
            control.removeProviderNickname(for: providerID)
        } else {
            control.setProviderNickname(name, for: providerID)
        }
    }

    // MARK: Windows

    private func peakStatusLine(_ providerID: String, now: Date) -> some View {
        PeakNoticeBadge(quotaID: providerID)
    }

    // MARK: Available providers

    private struct SlugItem: Identifiable { let id: String }

    /// Hermes-backed entries use the same sign-in / key flows as Settings → Providers.
    private func connect(_ descriptor: QuotaProviderDescriptor) {
        if let row = control.hermesRow(for: descriptor), row.access == .browser {
            signInSlug = row.slug
        } else {
            connectTarget = descriptor
        }
    }

    private func availableSection(_ descriptors: [QuotaProviderDescriptor]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            DockSectionLabel(title: "Available to connect", count: descriptors.count)
                .dockPadding(.top, 8)
                .dockPadding(.bottom, 4)
            ForEach(descriptors) { descriptor in
                availableRow(descriptor)
            }
        }
    }

    private func availableRow(_ descriptor: QuotaProviderDescriptor) -> some View {
        // Same state Settings → Providers shows for this provider.
        let signedIn = control.hermesRow(for: descriptor)?.authenticated == true
        let diagnostic =
            control.providerQuotaDiagnostic(for: descriptor.id)
            ?? (signedIn ? "Connected in Settings; no quota reported yet." : nil)
        return HStack(spacing: 10) {
            ProviderMarkBadge(
                mark: ProviderMark(providerID: descriptor.id, displayName: descriptor.displayName), size: 22
            )
            .opacity(0.7)
            VStack(alignment: .leading, spacing: 3) {
                Text(descriptor.displayName)
                    .dockFont(.rowTitle)
                    .foregroundStyle(Color.dockSecondaryText)
                    .lineLimit(1)
                Text(diagnostic ?? descriptor.summary)
                    .dockFont(.metadata)
                    .foregroundStyle(diagnostic == nil ? Color.dockMetadataText : Color.dockWarning)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button {
                connect(descriptor)
            } label: {
                Text(signedIn ? "Update…" : "Connect…")
                    .dockFont(.control)
                    .frame(minWidth: 76)
            }
            .buttonStyle(.dockSecondary)
            if let website = descriptor.website {
                Link(destination: website) {
                    DockIcon(.arrowSquareOut, size: 13, color: Color.dockSecondaryText)
                        .frame(width: DockControlMetrics.hitTarget, height: DockControlMetrics.hitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.dockHover)
                .help("Open \(descriptor.displayName) website")
                .accessibilityLabel("Open \(descriptor.displayName) website")
            }
        }
        .frame(minHeight: 52)
        .overlay(alignment: .bottom) { Color.dockBorderLight.opacity(0.6).frame(height: DockLayout.hairline) }
    }

    // MARK: Shared

    private func compactMessage(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .dockFont(.body, weight: .semibold)
                .foregroundStyle(Color.dockPrimaryText)
            Text(detail)
                .dockFont(.body)
                .foregroundStyle(Color.dockSecondaryText)
        }
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
    }

    /// Shared with the notch Quota tab so both surfaces use the same hues.
    /// Traffic-light hues for meters and rings: green, orange, red.
    static func color(for threshold: ProviderQuotaThreshold) -> Color {
        switch threshold {
        case .healthy: .dockSuccess
        case .warning: .dockWarning
        case .critical: .dockDestructive
        case .unknown: .dockMetadataText
        }
    }

    /// Figures read as plain text until they need attention.
    static func figureColor(for threshold: ProviderQuotaThreshold) -> Color {
        threshold == .healthy ? .dockPrimaryText : color(for: threshold)
    }
}

/// Remaining-capacity meter. An exhausted window shows an empty track rather
/// than a token sliver, and the optional marker is today's budget line.
private struct QuotaMeter: View {
    let remaining: Double
    let color: Color
    let budgetMarker: Double?

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            // The taller marker is an overlay so it can't stretch the 6pt capsules.
            DockProgressBar(
                fraction: remaining / 100, tint: color, height: 6, track: .dockSurface4,
                minFill: remaining > 0 ? 4 : 0, fillsOnAppear: true, animationDuration: 0.45
            )
            .overlay(alignment: .leading) {
                if let budgetMarker {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.dockPrimaryText.opacity(0.7))
                        .frame(width: 2, height: 12)
                        .offset(x: min(max(0, width * budgetMarker / 100), width - 2))
                        .help("Balance to keep after today's even-use budget: \(Int(budgetMarker))%")
                }
            }
        }
        .frame(height: 6)
    }
}

/// Capsule health label in the quota semantic hue; mirrors `DockStatusPill`.
private struct QuotaHealthPill: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text)
                .dockFont(.metadata, weight: .semibold)
                .foregroundStyle(Color.dockPrimaryText)
                .lineLimit(1)
        }
        .dockPill()
        .accessibilityElement(children: .combine)
    }
}

/// Live reorder: hovering a dragged card over another moves it into that
/// position immediately, so the drop itself only has to end the drag.
private struct QuotaReorderDropDelegate: DropDelegate {
    let targetID: String
    let isEnabled: Bool
    @Binding var draggingID: String?
    let move: (String, String) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        isEnabled && draggingID != nil
    }

    func dropEntered(info: DropInfo) {
        guard isEnabled, let draggingID, draggingID != targetID else { return }
        withAnimation(.dockEase(duration: 0.2)) { move(draggingID, targetID) }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingID = nil
        return true
    }
}

// MARK: - Presentation

struct QuotaWorkspacePresentation {
    static func quotaProviderID(for hermesProvider: String?) -> String? {
        guard let p = hermesProvider?.lowercased() else { return nil }
        switch p {
        case let p where p.contains("codex") || p == "openai": return "codex"
        case let p where p.contains("anthropic") || p.contains("claude"): return "claude"
        case let p where p.contains("zai") || p.contains("glm"): return "glm"
        case let p where p.contains("opencode"): return "opencode"
        case let p where p.contains("gemini") || p.contains("antigravity"): return "antigravity"
        case let p where p.contains("deepseek"): return "deepseek"
        case let p where p.contains("kimi") || p.contains("moonshot"): return "kimi"
        case let p where p.contains("openrouter"): return "openrouter"
        default: return nil
        }
    }

    /// The composer prioritizes the short window. Other surfaces use the page's limiting window.
    static func reading(
        _ snapshots: [ProviderQuotaSnapshot], for provider: String?, preferShortWindow: Bool = false
    ) -> (
        snapshot: ProviderQuotaSnapshot, window: ProviderQuotaWindow, remaining: Double
    )? {
        let quotaID = quotaProviderID(for: provider)
        let matching = snapshots.filter { snapshot in
            guard let quotaID else { return false }
            return snapshot.provider == quotaID || snapshot.provider.hasPrefix(quotaID + "-")
        }
        // A known provider without a reading must not display another provider's quota.
        let candidates = quotaID == nil ? snapshots : matching
        guard preferShortWindow else {
            return candidates.compactMap { snapshot in
                guard let window = limitingWindow(snapshot), let remaining = window.remainingPercent else { return nil }
                return (snapshot: snapshot, window: window, remaining: remaining)
            }.min { $0.remaining < $1.remaining }
        }

        let now = Date.now
        return candidates.flatMap { snapshot in
            snapshot.windows.compactMap { window -> (ProviderQuotaSnapshot, ProviderQuotaWindow, Double, Int)? in
                guard let remaining = EdgeQuotaPreview.remainingPercent(window.remainingPercent) else { return nil }
                return (snapshot, window, remaining, composerWindowPriority(window, now: now))
            }
        }.min { ($0.3, $0.2) < ($1.3, $1.2) }.map { ($0.0, $0.1, $0.2) }
    }

    private static func composerWindowPriority(_ window: ProviderQuotaWindow, now: Date) -> Int {
        let label = window.label.lowercased()
        let id = window.id.lowercased()
        let words = (id + " " + label).split { !$0.isLetter && !$0.isNumber }
        if words.contains(where: { ["overall", "total", "aggregate"].contains($0) }) { return 2 }
        if QuotaForecasting.cycleDuration(for: window, now: now) != nil { return 1 }
        if label.contains("session") || label.contains("rolling") || label.contains("hour")
            || id == "5h" || id.hasSuffix("-5h")
        {
            return 0
        }
        return 1
    }

    struct ResetEvent {
        let snapshot: ProviderQuotaSnapshot
        let window: ProviderQuotaWindow
        let date: Date
        /// True when the reset restores a low or exhausted window.
        let restoresAttention: Bool
    }

    static func needsAttention(_ snapshot: ProviderQuotaSnapshot) -> Bool {
        snapshot.windows.contains { $0.threshold == .warning || $0.threshold == .critical }
    }

    static func severityRank(_ snapshot: ProviderQuotaSnapshot) -> Int {
        if snapshot.windows.contains(where: { $0.threshold == .critical }) { return 0 }
        if snapshot.windows.contains(where: { $0.threshold == .warning }) { return 1 }
        if snapshot.windows.isEmpty || snapshot.windows.contains(where: { $0.threshold == .unknown }) { return 2 }
        return 3
    }

    static func worstThreshold(_ snapshot: ProviderQuotaSnapshot) -> ProviderQuotaThreshold {
        switch severityRank(snapshot) {
        case 0: .critical
        case 1: .warning
        case 2: .unknown
        default: .healthy
        }
    }

    /// Applies the user's saved order. Providers without a saved position
    /// follow in catalog order (accounts such as `codex-hermes-<pool entry id>` group with
    /// their catalog entry), then in reported order.
    static func ordered(
        _ snapshots: [ProviderQuotaSnapshot],
        savedOrder: [String],
        catalogOrder: [String] = QuotaProviderCatalog.orderedProviderIDs()
    ) -> [ProviderQuotaSnapshot] {
        let saved = Dictionary(savedOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let catalog = Dictionary(catalogOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        func catalogRank(_ id: String) -> Int {
            catalog.filter { id == $0.key || id.hasPrefix($0.key + "-") }
                .max { $0.key.count < $1.key.count }?.value ?? Int.max
        }
        return snapshots.enumerated()
            .map {
                (
                    key: (saved[$0.element.provider] ?? Int.max, catalogRank($0.element.provider), $0.offset),
                    snapshot: $0.element
                )
            }
            .sorted { $0.key < $1.key }
            .map(\.snapshot)
    }

    /// Moves `id` into the position currently held by `target`.
    static func moving(_ id: String, to target: String, in ids: [String]) -> [String] {
        guard id != target,
            let from = ids.firstIndex(of: id),
            let to = ids.firstIndex(of: target)
        else { return ids }
        var result = ids
        result.remove(at: from)
        result.insert(id, at: to)
        return result
    }

    static func descriptor(forProvider providerID: String) -> QuotaProviderDescriptor? {
        QuotaProviderCatalog.all
            .filter { providerID == $0.id || providerID.hasPrefix($0.id + "-") }
            .max { $0.id.count < $1.id.count }
    }

    /// The window with the least remaining capacity; it bounds what the
    /// provider can actually do right now.
    static func limitingWindow(_ snapshot: ProviderQuotaSnapshot) -> ProviderQuotaWindow? {
        snapshot.windows
            .filter { $0.remainingPercent != nil }
            .min { ($0.remainingPercent ?? 0) < ($1.remainingPercent ?? 0) }
    }

    static func effectiveRemaining(_ snapshot: ProviderQuotaSnapshot) -> Double? {
        limitingWindow(snapshot)?.remainingPercent
    }

    /// The provider with the most usable capacity. Ties keep incoming order.
    static func bestAvailable(_ snapshots: [ProviderQuotaSnapshot]) -> ProviderQuotaSnapshot? {
        var best: (snapshot: ProviderQuotaSnapshot, remaining: Double)?
        for snapshot in snapshots {
            guard let remaining = effectiveRemaining(snapshot) else { continue }
            if best == nil || remaining > best!.remaining { best = (snapshot, remaining) }
        }
        return best?.snapshot
    }

    /// The soonest upcoming reset, preferring windows that are low or
    /// exhausted because those resets change what the user can do.
    static func nextReset(_ snapshots: [ProviderQuotaSnapshot], now: Date = .now) -> ResetEvent? {
        let events = snapshots.flatMap { snapshot in
            snapshot.windows.compactMap { window -> ResetEvent? in
                guard let reset = window.resetsAt, reset > now else { return nil }
                let attention = window.threshold == .warning || window.threshold == .critical
                return ResetEvent(snapshot: snapshot, window: window, date: reset, restoresAttention: attention)
            }
        }
        let attention = events.filter(\.restoresAttention)
        return (attention.isEmpty ? events : attention).min { $0.date < $1.date }
    }

    /// A short label for a provider that needs a decision; healthy and
    /// unknown providers carry no label.
    static func healthLabel(_ snapshot: ProviderQuotaSnapshot) -> String? {
        let percents = snapshot.windows.compactMap(\.remainingPercent)
        if percents.contains(where: { $0 <= 0 }) { return "Exhausted" }
        switch worstThreshold(snapshot) {
        case .critical: return "Critical"
        case .warning: return "Low"
        case .healthy, .unknown: return nil
        }
    }

    /// Remaining balance minus the even-use expectation; negative means the
    /// window is being spent faster than an even pace.
    static func paceDelta(for window: ProviderQuotaWindow, now: Date = .now) -> Double? {
        guard let remaining = window.remainingPercent,
            let expected = QuotaForecasting.expectedRemainingMarker(for: window, now: now)
        else { return nil }
        return remaining - expected
    }

    /// Compact countdown such as `45m`, `3h 20m`, or `2d 4h`.
    static func compactDuration(from now: Date, to date: Date) -> String {
        let minutes = max(0, Int(date.timeIntervalSince(now) / 60))
        if minutes < 1 { return "<1m" }
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 {
            let rest = minutes % 60
            return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
        }
        let days = hours / 24
        let restHours = hours % 24
        return restHours == 0 ? "\(days)d" : "\(days)d \(restHours)h"
    }

    static func overviewSentence(
        providerCount: Int, connectedCount: Int, attentionCount: Int, showsAvailability: Bool = true
    ) -> String {
        let connected = connectedCount == 1 ? "1 connected" : "\(connectedCount) connected"
        let attention = attentionCount == 1 ? "1 needs attention" : "\(attentionCount) need attention"
        let summary = "\(connected) · \(attention)"
        guard showsAvailability else { return summary }
        let availableCount = max(0, providerCount - connectedCount)
        let available = availableCount == 1 ? "1 available to connect" : "\(availableCount) available to connect"
        return "\(summary) · \(available)"
    }
}

/// One quota window as the Quota page shows it: label and reset, remaining figure, meter, and
/// up to two insight lines. Shared with the navigation rail's quota popover.
struct QuotaWindowCell: View {
    @AppStorage("herm.quota.used") private var used = false
    let window: ProviderQuotaWindow
    let now: Date
    /// Smaller figures for the rail popover and combined account list.
    var isCompact = false
    var accountLayout: QuotaWorkspaceLayout?

    var body: some View {
        Group {
            if accountLayout?.separatesInsights == true {
                HStack(spacing: QuotaWorkspaceLayout.windowGap) {
                    reading
                    VStack(alignment: .leading, spacing: 4) { insights }
                        .frame(width: 250, alignment: .leading)
                }
            } else {
                VStack(alignment: .leading, spacing: isCompact ? 6 : 8) {
                    reading
                    insights
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func heading(remaining: Double? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(window.label)
                .dockFont(isCompact ? .metadata : .control, weight: isCompact ? .medium : nil)
                .foregroundStyle(Color.dockSecondaryText)
                .lineLimit(1)
            if let remaining { percentage(remaining) }
            Spacer(minLength: 8)
            if let reset = window.resetsAt, reset > now {
                Text("Resets in \(QuotaWorkspacePresentation.compactDuration(from: now, to: reset))")
                    .dockFont(.machineMetadata)
                    .foregroundStyle(Color.dockMetadataText)
                    .lineLimit(1)
                    .help(reset.formatted(date: .complete, time: .shortened))
            } else if let reset = window.resetsDisplay {
                Text(reset)
                    .dockFont(.machineMetadata)
                    .foregroundStyle(Color.dockMetadataText)
                    .lineLimit(1)
            }
        }
    }

    private func percentage(_ remaining: Double) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text("\(Int((used ? 100 - remaining : remaining).rounded()))%")
                .dockFont(isCompact ? .navigation : .metric, weight: isCompact ? .semibold : nil)
                .foregroundStyle(QuotaWorkspaceView.figureColor(for: window.threshold))
            Text(used ? "used" : "left")
                .dockFont(.metadata)
                .foregroundStyle(Color.dockMetadataText)
        }
        .monospacedDigit()
    }

    private var reading: some View {
        VStack(alignment: .leading, spacing: isCompact ? 6 : 8) {
            if let remaining = window.remainingPercent {
                if accountLayout != nil && window.limitDisplay == nil {
                    ViewThatFits(in: .horizontal) {
                        heading(remaining: remaining)
                        VStack(alignment: .leading, spacing: 4) {
                            heading()
                            percentage(remaining)
                        }
                    }
                } else {
                    heading()
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        percentage(remaining)
                        Spacer(minLength: 8)
                        if let limit = window.limitDisplay {
                            Text(limit)
                                .dockFont(.machineMetadata)
                                .foregroundStyle(Color.dockSecondaryText)
                                .lineLimit(1)
                        }
                    }
                }
                QuotaMeter(
                    remaining: remaining,
                    color: QuotaWorkspaceView.color(for: window.threshold),
                    budgetMarker: QuotaForecasting.visibleDailyBudgetMarker(for: window, now: now)
                )
                .contextMenu { Toggle("Show percentage used", isOn: $used) }
                .accessibilityLabel(
                    "\(window.label), \(Int((used ? 100 - remaining : remaining).rounded())) percent \(used ? "used" : "remaining")"
                )
            } else {
                heading()
                Text(window.remainingDisplay ?? "No percentage reported")
                    .dockFont(.body)
                    .foregroundStyle(Color.dockSecondaryText)
                if let limit = window.limitDisplay {
                    Text(limit)
                        .dockFont(.machineMetadata)
                        .foregroundStyle(Color.dockSecondaryText)
                }
            }
        }
    }

    /// At most two lines explaining what the figure means for today.
    @ViewBuilder
    private var insights: some View {
        if let remaining = window.remainingPercent, remaining <= 0 {
            if let reset = window.resetsAt, reset > now {
                insight(
                    "Exhausted until \(reset.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()))",
                    color: .dockDestructive)
            } else if accountLayout == nil {
                insight("Exhausted", color: .dockDestructive)
            }
        } else {
            if let forecast = QuotaForecasting.limitForecast(for: window, now: now) {
                insight(
                    "Runs out in ~\(QuotaWorkspacePresentation.compactDuration(from: now, to: forecast)) at this pace",
                    color: window.threshold == .healthy ? .dockSecondaryText : .dockWarning,
                    icon: .flame
                )
                .help(
                    "Estimated from the average consumption so far this cycle; the provider does not report a depletion time."
                )
            }
            if let daily = QuotaForecasting.dailyBudgetBalance(for: window, now: now) {
                let exceeded = daily < 0
                let amount = Int(abs(daily))
                let overage = amount == 0 ? "Less than 1%" : "\(amount)%"
                insight(
                    exceeded ? "\(overage) over today's budget" : "\(amount)% available today",
                    color: exceeded ? .dockWarning : .dockSecondaryText
                )
                .help(
                    "Even-use budget through today, including unused days carried forward. The marker shows where it ends."
                )
            } else if let delta = QuotaWorkspacePresentation.paceDelta(for: window, now: now), abs(delta) >= 3 {
                insight(
                    delta < 0
                        ? "\(Int(-delta.rounded()))% over even-use pace"
                        : "\(Int(delta.rounded()))% under even-use pace",
                    color: delta < 0 ? .dockWarning : .dockSecondaryText
                )
                .help("Compared with spending this window evenly until it resets.")
            }
        }
    }

    private func insight(_ text: String, color: Color, icon: Ph? = nil) -> some View {
        HStack(spacing: 4) {
            if let icon { DockIcon(icon, size: 11, color: color == .dockSecondaryText ? .dockMetadataText : color) }
            Text(text)
                .dockFont(.metadata)
                .foregroundStyle(color)
                .lineLimit(1)
        }
    }
}

struct QuotaGatewayReading: Identifiable {
    struct ID: Hashable {
        let gateway: String
        let provider: String
    }

    let gatewayID: String
    let gatewayName: String
    let snapshot: ProviderQuotaSnapshot
    var isLocalGateway = false

    var id: ID { ID(gateway: gatewayID, provider: snapshot.provider) }
    var summarySnapshot: ProviderQuotaSnapshot {
        ProviderQuotaSnapshot(
            provider: snapshot.provider, displayName: snapshot.displayName + " · " + gatewayName,
            model: snapshot.model, updatedAt: snapshot.updatedAt, windows: snapshot.windows,
            safeDetail: snapshot.safeDetail, hermesCredential: snapshot.hermesCredential,
            usesExternalCredentials: snapshot.usesExternalCredentials)
    }
}
