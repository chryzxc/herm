import SwiftUI

enum EdgeQuotaLayout: String, CaseIterable {
    case list, grid

    static let storageKey = "hermes.notch.quota.layout"

    var title: String { self == .list ? "List" : "Grid" }
    var symbol: Ph { self == .list ? .listBullets : .squaresFour }
}

/// Shared inset icon selector for the Tasks source and Quota layout.
struct EdgePreviewModeToggle<Option: Hashable>: View {
    let options: [Option]
    let selection: Option
    let title: (Option) -> String
    /// Nil draws text segments; icons only suit options whose glyph says what they do.
    let symbol: ((Option) -> Ph)?
    let select: (Option) -> Void
    @DockChromeTheme private var theme

    var body: some View {
        if symbol == nil {
            // Secondary filter under the Tasks/Quota tabs: plain text so it never reads as a second tab bar.
            HStack(spacing: 10) {
                ForEach(options, id: \.self) { option in
                    Button {
                        select(option)
                    } label: {
                        Text(title(option))
                            .dockFont(.control, weight: selection == option ? .semibold : .regular)
                            .foregroundStyle(selection == option ? Color.dockPrimaryText : Color.dockMetadataText)
                            .frame(height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.dockHover)
                    .help(title(option))
                    .accessibilityLabel(title(option))
                    .accessibilityAddTraits(selection == option ? .isSelected : [])
                }
            }
        } else {
            segmented
        }
    }

    private var segmented: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                DockTabSegment(isSelected: selection == option, height: 22, inset: 0, action: { select(option) }) {
                    DockIcon(
                        symbol?(option) ?? .circle, size: 13,
                        color: selection == option
                            ? (theme.style.selection == .invert ? .dockCanvas : .dockPrimaryText)
                            : .dockSecondaryText
                    )
                    .frame(width: 26)
                }
                .help(title(option))
                .accessibilityLabel(title(option))
            }
        }
        .dockTabTrack()
    }
}

/// Layout toggle and refresh control shown in the notch tab row while the
/// Quota tab is selected, so the preview body can spend its height on providers.
struct EdgeQuotaToolbar: View {
    @ObservedObject var control: ControlCenterModel
    @AppStorage(EdgeQuotaLayout.storageKey) private var layout: EdgeQuotaLayout = .list

    private var refreshing: Bool { control.refreshState(for: "provider.quota")?.isRefreshing == true }

    var body: some View {
        HStack(spacing: 4) {
            EdgePreviewModeToggle(
                options: EdgeQuotaLayout.allCases, selection: layout,
                title: { "\($0.title) layout" }, symbol: { $0.symbol }
            ) { layout = $0 }

            Button {
                control.refreshProviderQuota()
            } label: {
                Group {
                    if refreshing {
                        DockLoadingIndicator().controlSize(.small).scaleEffect(0.7)
                    } else {
                        DockIcon(.arrowClockwise).dockFont(.body, weight: .semibold)
                    }
                }
                .foregroundStyle(Color.dockSecondaryText)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .disabled(refreshing)
            .help("Refresh quota")
            .accessibilityLabel("Refresh quota")
        }
    }
}

/// A small projection of the same quota inventory used by the full workspace:
/// every connected provider with its 5-hour and weekly windows.
struct EdgeQuotaPreview: View {
    @State private var quotaCheckedAt: [String: Date] = [:]
    @ObservedObject var control: ControlCenterModel
    let openQuota: () -> Void
    /// Set while a quota announcement is showing: only that provider is drawn.
    var change: EdgeQuotaChange? = nil
    var sessionActions: (() -> Void)? = nil
    @AppStorage(EdgeQuotaLayout.storageKey) private var layout: EdgeQuotaLayout = .list

    private var refreshing: Bool { control.refreshState(for: "provider.quota")?.isRefreshing == true }
    /// Pooled accounts with no usage windows stay on the Quota page; the notch is for capacity.
    private var quotas: [ProviderQuotaSnapshot] {
        control.providerQuotas.filter { !$0.provider.hasPrefix("hermes-pool-") }
    }

    var body: some View {
        VStack(spacing: 0) {
            EdgePreviewScrollView {
                if let change {
                    EdgeQuotaChangeCard(change: change)
                        .id(change.current.updatedAt)
                } else if quotas.isEmpty {
                    EdgePreviewEmptyState(
                        icon: .gauge, title: refreshing ? "Loading quota…" : "Quota unavailable",
                        detail: refreshing
                            ? "Reading connected providers"
                            : "Open Quota to connect a provider or review its status.")
                } else {
                    if layout == .grid { grid } else { list }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().overlay(Color.dockBorderLight)
            footer
        }
        .dockFont(.body)
        .foregroundStyle(Color.dockPrimaryText)
        .dockPadding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onReceive(control.providerQuotaFreshness.$checkedAt) { quotaCheckedAt = $0 }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let updatedAt = quotas.map({ quotaCheckedAt[$0.provider] ?? $0.updatedAt }).max() {
                TimelineView(.periodic(from: .now, by: 60)) { timeline in
                    Text(
                        refreshing
                            ? "Refreshing…"
                            : control.refreshState(for: "provider.quota")?.isStale == true
                                ? "Stale data"
                                : "Updated \(Self.shortDuration(timeline.date.timeIntervalSince(updatedAt))) ago"
                    )
                    .foregroundStyle(Color.dockSecondaryText)
                }
            }
            Spacer(minLength: 0)
            if let sessionActions {
                Button("Session…", action: sessionActions).buttonStyle(.dockCompact).accessibilityLabel(
                    "Capacity and actions for the selected quick destination")
            }
            Button(action: openQuota) {
                DockIconLabel("Open Quota", icon: .arrowRight)
            }
            .buttonStyle(.dockCompact)
        }
        .lineLimit(1)
        .dockPadding(.vertical, 6)
    }

    // MARK: List

    private var list: some View {
        VStack(spacing: 0) {
            ForEach(Array(quotas.enumerated()), id: \.element.provider) { index, snapshot in
                if index > 0 { Divider().overlay(Color.dockBorderLight) }
                VStack(alignment: .leading, spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                            providerName(snapshot).frame(width: 148, alignment: .leading)
                            meters(snapshot).frame(minWidth: 224)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            providerName(snapshot)
                            meters(snapshot)
                        }
                    }
                    PeakNoticeBadge(quotaID: snapshot.provider, compact: true)
                }
                .dockPadding(.vertical, 9)
            }
        }
    }

    private func providerName(_ snapshot: ProviderQuotaSnapshot) -> some View {
        HStack(spacing: 6) {
            ProviderMarkBadge(mark: QuotaWorkspaceView.mark(for: snapshot))
            Text(snapshot.displayName)
                .dockFont(.body, weight: .semibold)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .help(snapshot.displayName)
    }

    private func meters(_ snapshot: ProviderQuotaSnapshot) -> some View {
        let windows = Self.compactWindows(snapshot.windows)
        return VStack(alignment: .leading, spacing: 6) {
            if windows.isEmpty {
                Text(snapshot.safeDetail ?? "No quota windows reported")
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(windows, id: \.window.id) { item in
                QuotaWindowMeter(label: item.label, window: item.window)
            }
        }
    }

    // MARK: Grid

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            ForEach(quotas, id: \.provider) { snapshot in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        ProviderMarkBadge(
                            mark: ProviderMark(providerID: snapshot.provider, displayName: snapshot.displayName),
                            size: 18)
                        Text(snapshot.displayName)
                            .dockFont(.metadata, weight: .semibold)
                            .lineLimit(1)
                    }
                    PeakNoticeBadge(quotaID: snapshot.provider, compact: true)
                    let windows = Self.compactWindows(snapshot.windows)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 60))], spacing: 8) {
                        if windows.isEmpty {
                            Text(snapshot.safeDetail ?? "No quota windows reported")
                                .dockFont(.metadata)
                                .foregroundStyle(Color.dockSecondaryText)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, minHeight: 50, alignment: .topLeading)
                        }
                        ForEach(windows, id: \.window.id) { item in
                            ring(item.label, item.window).frame(maxWidth: .infinity)
                        }
                    }
                }
                .dockPadding(.horizontal, 8)
                .dockPadding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .dockWell()
            }
        }
        .dockPadding(.vertical, 8)
    }

    private func ring(_ label: String, _ window: ProviderQuotaWindow) -> some View {
        let remaining = Self.remainingPercent(window.remainingPercent)
        let marker = QuotaForecasting.visibleDailyBudgetMarker(for: window)
        return VStack(spacing: 5) {
            ZStack {
                Circle().stroke(Color.dockBorder, lineWidth: 3)
                if let remaining, remaining > 0 {
                    Circle()
                        .trim(from: 0, to: remaining / 100)
                        .stroke(Self.color(window.threshold), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                if let marker {
                    // Daily budget line: a radial tick across the ring at the
                    // balance to keep after today's even-use budget.
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.dockWarningFill)
                        .frame(width: 2, height: 8)
                        .offset(y: -19)
                        .rotationEffect(.degrees(marker / 100 * 360))
                }
                Group {
                    if let remaining {
                        Text("\(Int(remaining.rounded()))%")
                            .dockFont(.metadata, weight: .semibold)
                            .monospacedDigit()
                    } else if let value = Self.ringValue(window) {
                        Text(value)
                            .dockFont(.compactStatus, weight: .semibold)
                            .monospacedDigit()
                            .minimumScaleFactor(0.6)
                            .frame(maxWidth: 32)
                    } else {
                        Text("—").dockFont(.metadata, weight: .semibold)
                    }
                }
                .lineLimit(1)
            }
            .frame(width: 38, height: 38)
            HStack(spacing: 4) {
                Text(label).foregroundStyle(Color.dockPrimaryText)
                Self.resetText(window).foregroundStyle(Color.dockSecondaryText).monospacedDigit()
            }
            .dockFont(.metadata)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityLabel(label, window))
    }

    // MARK: Shared

    /// Time until the window resets. `inSentence` spells it out where no other text explains the duration.
    @ViewBuilder
    fileprivate static func resetText(_ window: ProviderQuotaWindow, inSentence: Bool = false) -> some View {
        if let resets = window.resetsAt {
            TimelineView(.periodic(from: .now, by: 60)) { timeline in
                let left = resets.timeIntervalSince(timeline.date)
                if left > 0 {
                    Text(inSentence ? "Resets in \(shortDuration(left))" : shortDuration(left))
                } else {
                    Text(inSentence ? "Resets now" : "Now")
                }
            }
            .help(
                "Resets \(resets.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()))")
        } else if let text = window.resetsDisplay {
            Text(text)
        }
    }

    fileprivate static func color(_ threshold: ProviderQuotaThreshold) -> Color {
        QuotaWorkspaceView.color(for: threshold)
    }

    fileprivate static func accessibilityLabel(_ label: String, _ window: ProviderQuotaWindow) -> String {
        var parts = [label == "5h" ? "5-hour window" : label == "7d" ? "Weekly window" : window.label]
        if let remaining = remainingPercent(window.remainingPercent) {
            parts.append("\(Int(remaining.rounded())) percent remaining")
        } else {
            parts.append(window.remainingDisplay ?? "remaining unavailable")
        }
        if let marker = QuotaForecasting.visibleDailyBudgetMarker(for: window) {
            parts.append("daily budget line at \(Int(marker)) percent")
        }
        if let resets = window.resetsAt {
            parts.append(
                "resets \(resets.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()))")
        }
        return parts.joined(separator: ", ")
    }

    /// Short in-ring text for windows that report a value, not a percentage
    /// (pay-as-you-go balance and runway).
    nonisolated static func ringValue(_ window: ProviderQuotaWindow) -> String? {
        guard let display = window.remainingDisplay else { return nil }
        if display == "Under a day" { return "<1d" }
        return display.replacingOccurrences(of: " days", with: "d").replacingOccurrences(of: " est.", with: "")
    }

    /// Keeps every reported allowance, with the common session and weekly windows first.
    nonisolated static func compactWindows(_ windows: [ProviderQuotaWindow]) -> [(
        label: String, window: ProviderQuotaWindow
    )] {
        let session = windows.first { $0.label == "Session" || $0.id == "gemini-5h" }
        let weekly = windows.first { $0.label == "Weekly" || $0.id == "gemini-weekly" }
        let known = [session.map { ("5h", $0) }, weekly.map { ("7d", $0) }].compactMap { $0 }
        if !known.isEmpty {
            let ids = Set(known.map { $0.1.id })
            return known.map { (label: $0.0, window: $0.1) }
                + windows.filter { !ids.contains($0.id) }.map { (label: $0.label, window: $0) }
        }
        // Pay-as-you-go cards: balance plus how long it lasts.
        if let runway = windows.first(where: { $0.id == "hermes-runway" }), let balance = windows.first {
            return [(label: balance.label, window: balance), (label: "Runway", window: runway)]
        }
        return windows.map { (label: $0.label, window: $0) }
    }

    static func shortDuration(_ interval: TimeInterval) -> String {
        let minutes = max(0, Int(interval / 60))
        if minutes < 1 { return "<1m" }
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return minutes % 60 == 0 ? "\(hours)h" : "\(hours)h \(minutes % 60)m" }
        return hours % 24 == 0 ? "\(hours / 24)d" : "\(hours / 24)d \(hours % 24)h"
    }

    /// Remaining capacity clamped to 0–100, matching the Quota page.
    nonisolated static func remainingPercent(_ remaining: Double?) -> Double? {
        guard let remaining, remaining.isFinite else { return nil }
        return min(100, max(0, remaining))
    }
}

/// One allowance as a row: window, remaining bar and time until reset.
struct QuotaWindowMeter: View {
    let label: String
    let window: ProviderQuotaWindow
    /// Spells out "left" and "Resets in" where the row stands without a quota heading.
    var detailed = false

    var body: some View {
        let remaining = EdgeQuotaPreview.remainingPercent(window.remainingPercent)
        let marker = QuotaForecasting.visibleDailyBudgetMarker(for: window)
        return HStack(spacing: 8) {
            Text(label)
                .foregroundStyle(Color.dockSecondaryText)
                .frame(minWidth: 18, alignment: .leading)
                .fixedSize()
            if let remaining {
                DockProgressBar(
                    fraction: remaining / 100, tint: EdgeQuotaPreview.color(window.threshold), track: .dockBorder
                )
                .overlay(alignment: .leading) {
                    if let marker {
                        GeometryReader { geometry in
                            RoundedRectangle(cornerRadius: 1)
                                .fill(Color.dockWarningFill)
                                .frame(width: 2, height: 9)
                                .offset(x: min(max(0, geometry.size.width * marker / 100), geometry.size.width - 2))
                        }
                        .frame(height: 9)
                    }
                }
                Text("\(Int(remaining.rounded()))%\(detailed ? " left" : "")")
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .frame(minWidth: 34, alignment: .trailing)
                    .fixedSize()
            } else {
                Text(window.remainingDisplay ?? "Remaining unavailable")
                    .foregroundStyle(Color.dockSecondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if detailed {
                EdgeQuotaPreview.resetText(window, inSentence: true).monospacedDigit()
                    .foregroundStyle(Color.dockSecondaryText)
                    .frame(minWidth: 112, alignment: .trailing)
                    .layoutPriority(1)
            } else {
                ZStack(alignment: .trailing) {
                    Color.clear.frame(width: 54, height: 1)
                    EdgeQuotaPreview.resetText(window).monospacedDigit().foregroundStyle(Color.dockSecondaryText)
                }
                .frame(width: 54, alignment: .trailing)
            }
        }
        .dockFont(.metadata)
        .lineLimit(1)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(EdgeQuotaPreview.accessibilityLabel(label, window))
    }
}

/// One provider's reading before and after a quota drop.
struct EdgeQuotaChange: Equatable {
    let previous: ProviderQuotaSnapshot
    let current: ProviderQuotaSnapshot

    func previousRemaining(_ window: ProviderQuotaWindow) -> Double? {
        previous.windows.first { $0.id == window.id }?.remainingPercent
    }
}

/// The announced provider alone, its meters sliding from the previous
/// reading to the current one so the drop reads at a glance.
struct EdgeQuotaChangeCard: View {
    let change: EdgeQuotaChange
    /// Inside the combined status view: no header subtitle or outer padding.
    var compact = false
    /// Chat banner: provider and meters in one row instead of a stack.
    var inline = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settled = false

    var body: some View {
        let layout =
            inline
            ? AnyLayout(HStackLayout(alignment: .center, spacing: 20))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: compact ? 10 : 16))
        layout {
            HStack(spacing: 8) {
                ProviderMarkBadge(
                    mark: ProviderMark(providerID: change.current.provider, displayName: change.current.displayName))
                VStack(alignment: .leading, spacing: 2) {
                    Text(change.current.displayName).dockFont(.rowTitle, weight: .semibold)
                    if !compact {
                        Text("Quota used since the last check")
                            .dockFont(.metadata)
                            .foregroundStyle(Color.dockSecondaryText)
                    }
                }
            }
            .fixedSize()
            ForEach(EdgeQuotaPreview.compactWindows(change.current.windows), id: \.window.id) { item in
                meter(item.label, item.window)
            }
        }
        .lineLimit(1)
        .dockPadding(.vertical, compact ? 0 : 14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .task {
            guard !reduceMotion else {
                settled = true
                return
            }
            // Let the notch finish opening before the meters move.
            try? await Task.sleep(for: .milliseconds(450))
            withAnimation(.easeInOut(duration: 1.4)) { settled = true }
        }
    }

    @ViewBuilder
    private func meter(_ label: String, _ window: ProviderQuotaWindow) -> some View {
        if let now = EdgeQuotaPreview.remainingPercent(window.remainingPercent) {
            let before = EdgeQuotaPreview.remainingPercent(change.previousRemaining(window)) ?? now
            let shown = settled ? now : before
            let color = QuotaWorkspaceView.color(for: ProviderQuotaWindow.threshold(forRemaining: shown))
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(label == "5h" ? "5-hour" : label == "7d" ? "Weekly" : label)
                        .dockFont(.metadata, weight: .semibold)
                        .foregroundStyle(Color.dockSecondaryText)
                    Spacer(minLength: 0)
                    if before - now >= 0.5 {
                        Text("−\(Int((before - now).rounded()))%")
                            .dockFont(.metadata, weight: .semibold)
                            .monospacedDigit()
                            .foregroundStyle(Color.dockWarning)
                            .opacity(settled ? 1 : 0)
                    }
                    CountingPercent(value: shown)
                        .dockFont(.metric, weight: .semibold)
                        .monospacedDigit()
                }
                GeometryReader { geometry in
                    Capsule().fill(Color.dockBorder)
                        .overlay(alignment: .leading) {
                            // Where the window stood at the previous reading.
                            Capsule().fill(color.opacity(0.25)).frame(width: geometry.size.width * before / 100)
                        }
                        .overlay(alignment: .leading) {
                            Capsule().fill(color).frame(width: geometry.size.width * shown / 100)
                        }
                }
                .frame(height: 6)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                "\(label == "5h" ? "5-hour window" : label == "7d" ? "Weekly window" : window.label), \(Int(before.rounded())) to \(Int(now.rounded())) percent remaining"
            )
        }
    }
}

/// A percentage that counts through intermediate values while animating.
private struct CountingPercent: View, @preconcurrency Animatable {
    var value: Double
    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View { Text("\(Int(value.rounded()))%") }
}

enum ChatQuotaSettingsKey {
    static let chip = "hermes.chat.shows-quota-chip"
    static let dropBanner = "hermes.chat.shows-quota-drop-banner"
}

/// Opens provider quota from the composer. Shows the selected provider's limiting
/// window when available.
struct ChatQuotaChip: View {
    @ObservedObject var control: ControlCenterModel
    let openQuota: () -> Void
    /// Hermes provider of the selected model (e.g. `openai-codex`); its quota is shown when known.
    var selectedProvider: String? = nil
    @AppStorage(ChatQuotaSettingsKey.chip) private var enabled = true
    @State private var showingDetail = false

    private var reading: (snapshot: ProviderQuotaSnapshot, window: ProviderQuotaWindow, remaining: Double)? {
        guard let selectedProvider, QuotaWorkspacePresentation.quotaProviderID(for: selectedProvider) != nil else {
            return nil
        }
        return control.quotaReading(for: selectedProvider, preferShortWindow: true)
    }

    var body: some View {
        if enabled {
            let reading = reading
            Button {
                showingDetail.toggle()
            } label: {
                Group {
                    if let reading {
                        let lineWidth: CGFloat = 2
                        let diameter = ComposerControlLabel.progressRingDiameter - lineWidth
                        QuotaRingArc(
                            arc: .init(
                                label: reading.window.label, remaining: reading.remaining,
                                threshold: ProviderQuotaWindow.threshold(forRemaining: reading.remaining)),
                            lineWidth: lineWidth
                        )
                        .frame(width: diameter, height: diameter)
                        .overlay {
                            ProviderMarkBadge(
                                mark: QuotaWorkspaceView.mark(for: reading.snapshot), size: 16, tile: false)
                        }
                    } else {
                        DockIcon(.gauge, size: 14, color: .dockSecondaryText)
                    }
                }
                .frame(width: ComposerControlLabel.hitSize, height: ComposerControlLabel.hitSize)
                .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .help(
                reading.map { "\($0.snapshot.displayName) · \($0.window.label) · \(Int($0.remaining.rounded()))% left" }
                    ?? (selectedProvider == nil ? "Provider quota" : "Quota unavailable for the selected provider")
            )
            .accessibilityLabel(
                reading.map {
                    "\($0.snapshot.displayName), \($0.window.label), \(Int($0.remaining.rounded())) percent remaining"
                }
                    ?? (selectedProvider == nil ? "Provider quota" : "Quota unavailable for the selected provider")
            )
            .dockPopover(isPresented: $showingDetail, arrowEdge: .top) {
                EdgeQuotaPreview(control: control) {
                    showingDetail = false
                    openQuota()
                }
                .frame(width: 320, height: 300)
            }
        }
    }
}

/// The notch's drop announcement, shown over the chat while the workspace
/// hides the notch: same 10% bands, same card, gone after a few seconds.
struct ChatQuotaBanner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var control: ControlCenterModel
    /// The chat's reading width and side inset, so the banner lines up with messages.
    let metrics: ConversationWorkspaceMetrics
    @AppStorage(ChatQuotaSettingsKey.dropBanner) private var enabled = true
    @State private var lastQuotas: [ProviderQuotaSnapshot]?
    @State private var change: EdgeQuotaChange?
    @State private var dismissTask: Task<Void, Never>?

    var body: some View {
        Group {
            if let change {
                EdgeQuotaChangeCard(change: change, compact: true, inline: true)
                    .id(change.current.updatedAt)
                    .dockPadding(.horizontal, 12)
                    .dockPadding(.vertical, 8)
                    .frame(maxWidth: metrics.readingWidth)
                    .dockHUDPanel()
                    .dockPadding(.horizontal, metrics.contentInset)
                    .dockPadding(.top, 8)
                    .transition(DockMotion.reveal(from: .top, reduceMotion: reduceMotion))
                    .dockTapAction { self.change = nil }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: change)
        .onReceive(control.$providerQuotas) { quotas in
            // An empty list is a reset (rebind or failed read), not a reading.
            guard !quotas.isEmpty else { return }
            defer { lastQuotas = quotas }
            guard enabled, let previousQuotas = lastQuotas,
                let provider = EdgeQuotaBands.droppedProvider(
                    from: EdgeQuotaBands.bands(previousQuotas),
                    to: EdgeQuotaBands.bands(quotas)),
                let previous = previousQuotas.first(where: { $0.provider == provider }),
                let current = quotas.first(where: { $0.provider == provider })
            else { return }
            change = EdgeQuotaChange(previous: previous, current: current)
            dismissTask?.cancel()
            dismissTask = Task {
                try? await Task.sleep(for: .seconds(6))
                guard !Task.isCancelled else { return }
                change = nil
            }
        }
    }
}
