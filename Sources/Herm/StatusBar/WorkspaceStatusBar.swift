import Combine
import SwiftUI

/// The 32pt bar along the bottom of the workspace card. Left: live work and
/// what needs a decision. Right: context. Each item previews its own status.
struct WorkspaceStatusBar: View {
    static let height: CGFloat = 32

    @ObservedObject var status: WorkspaceStatusModel
    let edgeState: EdgeNotchState
    @ObservedObject var interruptions: HermInterruptionCoordinator
    @ObservedObject private var preferences = StatusBarPreferences.shared
    @State private var showsOverflow = false
    @State private var hoveredPreview: UUID?
    @State private var pinnedItem: PreviewItem?
    @State private var resourceMonitor = GatewayResourceMonitor()
    var isFloating = false
    var isCompact = false
    var hostIsVisible = true
    var terminalScope: WorkspaceStatusModel.TerminalScope?
    var workflow: DeveloperWorkflowModel?
    var repositoryDetailPath: String?
    var resourceGateways: [DockModel] = []
    var requestRepositoryDetails: (() async -> Void)?
    let performAction: (StatusBarEntry.Action) -> Void
    let openSettings: () -> Void

    private struct TerminalMonitor: Equatable {
        let scope: WorkspaceStatusModel.TerminalProcessScope?
        let servers: Bool
    }

    private enum PreviewItem: Equatable {
        case entry(StatusBarItem)
        case heldNotifications
        case gatewayResources
    }

    private var isVisible: Bool { preferences.isVisible(inFloatingPanel: isFloating) }

    private var monitorsResources: Bool {
        isVisible && hostIsVisible && preferences.isOn(.gatewayResources)
    }

    @ViewBuilder private var resourcePolling: some View {
        if monitorsResources {
            // ForEach keeps each poll's lifetime tied to its source, even when the active gateway moves first.
            ForEach(resourceGateways.map { (source: GatewayResourceMonitor.Source($0), gateway: $0) }, id: \.source) {
                entry in
                let connected = resourceMonitor.connected.contains(entry.source)
                Color.clear.frame(width: 0, height: 0)
                    .accessibilityHidden(true)
                    .task(id: connected) {
                        if connected { await resourceMonitor.monitor(entry.gateway, source: entry.source) }
                    }
            }
        }
    }

    var body: some View {
        let detailPath =
            isVisible && hostIsVisible && preferences.needsRepositoryDetails
            ? repositoryDetailPath : nil
        Group {
            if isVisible {
                let layout = status.layout
                let monitor = TerminalMonitor(scope: terminalScope?.processes, servers: preferences.isOn(.processes))
                let tests = preferences.isOn(.verification)
                content(layout)
                    .buttonStyle(.dockHover)
                    .dockButtonSize(.inline)
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockPrimaryText)
                    .dockPadding(.horizontal, 8)
                    .frame(height: Self.height)
                    .frame(maxWidth: .infinity)
                    .dockShellChrome()
                    .overlay(alignment: .top) { Color.dockBorder.frame(height: DockLayout.paneDivider) }
                    .contentShape(Rectangle())
                    .dockContextMenu { menu }
                    .onChange(of: status.isTrayPresented) { _, presented in
                        if presented {
                            showsOverflow = false
                            hoveredPreview = nil
                            pinnedItem = nil
                        }
                    }
                    .onChange(of: terminalScope, initial: true) { _, scope in
                        status.updateTerminalScope(currentVerificationScope(scope), tests: tests)
                    }
                    .onChange(of: tests) { _, tests in
                        status.updateTerminalScope(currentVerificationScope(terminalScope), tests: tests)
                    }
                    .onReceive(GatewayResourceMonitor.connections(for: resourceGateways)) {
                        resourceMonitor.updateConnections($0)
                    }
                    .background { resourcePolling }
                    .task(id: monitor) {
                        await status.monitorTerminals(in: monitor.scope, servers: monitor.servers)
                    }
            }
        }
        .onChange(of: isVisible && hostIsVisible, initial: true) { _, visible in
            status.setSimulatorVisible(visible)
        }
        .onDisappear { status.setSimulatorVisible(false) }
        .task(id: detailPath) {
            guard detailPath != nil else { return }
            await requestRepositoryDetails?()
        }
        .onChange(of: isVisible) { _, visible in
            guard !visible else { return }
            showsOverflow = false
            hoveredPreview = nil
            pinnedItem = nil
            status.isTrayPresented = false
            status.updateTerminalScope(nil, tests: false)
        }
        .onChange(of: monitorsResources) { _, active in
            if !active { resourceMonitor.markReadingsStale() }
        }
        .task(id: isVisible && hostIsVisible && preferences.isOn(.taskSummary)) {
            guard isVisible, hostIsVisible, preferences.isOn(.taskSummary) else { return }
            await status.monitorTasks()
        }
        .onReceive(
            workflow?.$changeRevision.map { $0?.fingerprint }.removeDuplicates()
                .receive(on: DispatchQueue.main).eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()
        ) { _ in
            guard isVisible, preferences.isOn(.verification) else { return }
            status.updateTerminalScope(currentVerificationScope(terminalScope), tests: true)
        }
    }

    private func currentVerificationScope(_ scope: WorkspaceStatusModel.TerminalScope?)
        -> WorkspaceStatusModel.TerminalScope?
    {
        guard let scope, let workflow else { return scope }
        let repository = workflow.repository
        let matches =
            scope.repositoryID == repository.repositoryID && !repository.isStale && repository.statusError == nil
        return .init(
            identity: scope.identity, directory: scope.directory, repositoryID: matches ? scope.repositoryID : nil,
            fingerprint: matches ? workflow.repositoryFingerprint : nil)
    }

    @ViewBuilder private func content(_ layout: StatusBarLayout) -> some View {
        let readings = preferences.isOn(.gatewayResources) ? resourceMonitor.readings(for: resourceGateways) : []
        let resources = readings.contains { $0.resources != nil } ? readings : []
        if interruptions.quiet {
            quiet(layout, resources: resources)
        } else if layout.isStale {
            ViewThatFits(in: .horizontal) {
                if !resources.isEmpty { stale(layout, resources: resources) }
                stale(layout)
            }
        } else {
            let trailing = layout.trailing.filter { entry in
                switch entry.item {
                case .processes:
                    terminalScope != nil && status.terminalScope?.processes == terminalScope?.processes
                case .verification:
                    terminalScope != nil && status.terminalScope == currentVerificationScope(terminalScope)
                default: true
                }
            }
            ViewThatFits(in: .horizontal) {
                ForEach(
                    Self.folds(chips: layout.chips.count, trailing: trailing.count, hasResources: !resources.isEmpty),
                    id: \.self
                ) {
                    fold in
                    row(
                        fold, chips: layout.chips, trailing: trailing, resources: resources)
                }
            }
        }
    }

    /// Widest first: optional context drops before the leading counts.
    struct Fold: Hashable {
        let chips: Int
        let trailing: Int
        var hasResources = false

        func overflow(chips allChips: [StatusBarEntry], trailing allTrailing: [StatusBarEntry]) -> [StatusBarEntry] {
            Array(allChips.dropFirst(chips)) + Array(allTrailing.dropFirst(trailing))
        }
    }

    static func folds(chips: Int, trailing: Int, hasResources: Bool = false) -> [Fold] {
        let widest = hasResources ? [Fold(chips: chips, trailing: trailing, hasResources: true)] : []
        return widest + (0...trailing).reversed().map { Fold(chips: chips, trailing: $0) }
            + (0..<chips).reversed().map { Fold(chips: $0, trailing: 0) }
    }

    private func row(
        _ fold: Fold, chips: [StatusBarEntry], trailing: [StatusBarEntry],
        resources: [GatewayResourceMonitor.Reading]
    ) -> some View {
        let hidden = fold.overflow(chips: chips, trailing: trailing)
        let extraResources = fold.hasResources ? [] : resources
        return HStack(spacing: 4) {
            if let summary = status.returnSummary {
                returnChip(summary)
            }
            ForEach(chips.prefix(fold.chips)) { chip($0) }
            if let tasks = trailing.prefix(fold.trailing).first(where: { $0.item == .taskSummary }) {
                if fold.chips > 0 { separator }
                segment(tasks)
            }
            Spacer(minLength: 8)
            if fold.hasResources { gatewayResourcePill(resources) }
            ForEach(trailing.prefix(fold.trailing)) { entry in
                if entry.item != .taskSummary { segment(entry) }
            }
            if !hidden.isEmpty || !extraResources.isEmpty {
                overflow(hidden, resources: extraResources)
            }
            if !trailing.isEmpty || !resources.isEmpty { separator }
            trayButton
        }
    }

    private func overflow(_ entries: [StatusBarEntry], resources: [GatewayResourceMonitor.Reading]) -> some View {
        let count = entries.count + (resources.isEmpty ? 0 : 1)
        return Button {
            hoveredPreview = nil
            pinnedItem = nil
            status.isTrayPresented = false
            showsOverflow.toggle()
        } label: {
            pillLabel {
                HStack(spacing: DockSpacing.micro) {
                    Text("+\(count)").monospacedDigit()
                    DockIcon(.caretUp, size: 9, color: .dockSecondaryText)
                }
            }
        }
        .accessibilityLabel("Show \(count) more status items")
        .help("More status items")
        .dockPopover(isPresented: $showsOverflow, arrowEdge: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: DockSpacing.control) {
                    gatewayResourcePill(resources)
                    ForEach(entries) { entry in
                        if entry.tone == .decision { chip(entry) } else { segment(entry) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .dockPadding(DockSpacing.group)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: 288, height: min(360, CGFloat(count) * 34 + 24))
            .dockMenuSurface()
        }
    }

    // MARK: - Modes

    private func quiet(_ layout: StatusBarLayout, resources: [GatewayResourceMonitor.Reading]) -> some View {
        let attention = layout.chips.filter { $0.item == .needsYou }
        let held = interruptions.entries.count + interruptions.overflow
        let tasks = layout.trailing.first { $0.item == .taskSummary }
        return ViewThatFits(in: .horizontal) {
            if !resources.isEmpty {
                quietRow(attention, held: held > 0 ? held : nil, tasks: tasks, resources: resources)
            }
            if let tasks { quietRow(attention, held: held > 0 ? held : nil, tasks: tasks) }
            if held > 0 { quietRow(attention, held: held) }
            quietRow(attention, held: nil)
        }
    }

    private func quietRow(
        _ attention: [StatusBarEntry], held: Int?, tasks: StatusBarEntry? = nil,
        resources: [GatewayResourceMonitor.Reading] = []
    ) -> some View {
        let quietLabel = interruptions.expiry.map { "Quiet until \(StatusBarLayout.clock($0))" }
        return HStack(spacing: 4) {
            HStack(spacing: 6) {
                DockIcon(.moon, size: 12, weight: .fill, color: .dockSecondaryText)
                    .accessibilityHidden(true)
                Text(quietLabel ?? "Quiet").monospacedDigit().lineLimit(1)
            }
            .foregroundStyle(Color.dockSecondaryText)
            .dockPadding(.horizontal, 8)
            .modifier(
                hoverPreview {
                    .init(
                        headline: quietLabel ?? "Quiet until you end it", title: "Quiet mode", icon: .moon,
                        detail: "Banners and sounds are paused. Requests that need your attention still appear.",
                        footerAction: .none)
                })
            if !attention.isEmpty || held != nil { separator }
            // The attention queue remains reachable during Quiet mode.
            ForEach(attention) { chip($0) }
            if let held {
                summaryChip("\(held.formatted()) held", icon: .caretUp) {
                    togglePreview(.heldNotifications)
                }
                .modifier(
                    hoverPreview(for: .heldNotifications) {
                        .heldNotifications(interruptions.entries, overflow: interruptions.overflow)
                    })
            }
            Spacer(minLength: 8)
            gatewayResourcePill(resources)
            if let tasks { segment(tasks) }
            Button {
                interruptions.end()
            } label: {
                pillLabel { Text("End quiet") }
            }
            .modifier(
                hoverPreview {
                    .init(
                        headline: "Resume banners and sounds for new updates", title: "End quiet", icon: .bellRinging,
                        footerAction: .none)
                })
            trayButton
        }
    }

    /// The last data stays, greyed and inert; the right slot says why.
    private func stale(
        _ layout: StatusBarLayout, resources: [GatewayResourceMonitor.Reading] = []
    ) -> some View {
        HStack(spacing: 4) {
            Group {
                ForEach(layout.chips) { chip($0) }
            }
            .disabled(true)
            .opacity(0.55)
            Spacer(minLength: 8)
            let message =
                layout.isOffline
                ? status.staleSince.map { "Stale since \(StatusBarLayout.clock($0)) · reconnecting" } ?? "Reconnecting"
                : "Activity status unavailable"
            Text(message)
                .foregroundStyle(Color.dockSecondaryText)
                .lineLimit(1)
                .modifier(
                    hoverPreview {
                        .init(
                            headline: message, title: "Connection status", icon: .plugs,
                            detail: "The displayed counts are from the last available update.", footerAction: .none)
                    })
            gatewayResourcePill(resources)
            trayButton
        }
    }

    private func returnChip(_ summary: (since: Date, text: String)) -> some View {
        let since = "Since \(StatusBarLayout.clock(summary.since))"
        return summaryChip("\(since): \(summary.text)", icon: .arrowUpRight) {
            status.dismissReturnSummary()
            perform(.tab(.usage))
        }
        .modifier(
            hoverPreview {
                .init(
                    headline: summary.text, title: "While you were away", icon: .clockCounterClockwise,
                    detail: since, footerAction: .none)
            })
    }

    // MARK: - Pieces

    private var separator: some View {
        Color.dockBorder.frame(width: DockLayout.hairline, height: 14).dockPadding(.horizontal, 4)
    }

    private func iconColor(for tone: StatusBarEntry.Tone) -> Color {
        switch tone {
        case .decision, .warning: .dockWarning
        case .problem: .dockDestructive
        case .outcome, .context: .dockSecondaryText
        }
    }

    private func chip(_ entry: StatusBarEntry) -> some View {
        let isAttention = entry.tone == .decision
        return Button {
            activate(entry)
        } label: {
            let label = HStack(spacing: 5) {
                if let icon = entry.icon {
                    DockIcon(icon, size: 12, weight: isAttention ? .fill : .regular, color: iconColor(for: entry.tone))
                        .accessibilityHidden(true)
                }
                Text(entry.text).dockFont(.metadata)
                    .foregroundStyle(isAttention ? Color.dockPrimaryText : Color.dockSecondaryText)
                    .monospacedDigit().lineLimit(1).frame(maxWidth: 168)
            }
            Group {
                if isAttention {
                    label.dockStatusPill(tint: .dockWarningFill)
                } else {
                    label.dockPadding(.horizontal, 6)
                }
            }
            .frame(height: 24)
            .fixedSize()
            .contentShape(Rectangle())
        }
        .modifier(hoverPreview(for: entry))
    }

    private func summaryChip(_ text: String, icon: Ph, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: DockSpacing.micro) {
                Text(text).dockFont(.metadata).underline().monospacedDigit().lineLimit(1)
                DockIcon(icon, size: 9, color: .dockSecondaryText).accessibilityHidden(true)
            }
            .foregroundStyle(Color.dockSecondaryText)
            .dockPill(outline: Color.dockBorder)
            .fixedSize()
            .contentShape(Capsule())
        }
    }

    /// Right-zone context with an affordance for navigation or a pinned preview.
    @ViewBuilder private func segment(_ entry: StatusBarEntry) -> some View {
        if let counts = entry.taskSummary {
            HStack(spacing: 8) {
                if let count = counts.needsYou {
                    taskCount(
                        count, title: "Needs you", icon: .tray, color: count > 0 ? .dockWarning : .dockSecondaryText)
                }
                if let count = counts.toPlan {
                    taskCount(count, title: "To plan", icon: .trayArrowDown, color: .dockSecondaryText)
                }
                if counts.sourcesStale {
                    DockIcon(.warning, size: 11, color: .dockWarning)
                        .accessibilityLabel("Some sources couldn’t refresh")
                }
            }
            .dockPadding(.horizontal, 6)
            .fixedSize()
            .help(entry.help.isEmpty ? "Tasks that need you and source suggestions to plan" : entry.help)
        } else {
            standardSegment(entry)
        }
    }

    private func taskCount(_ count: Int, title: String, icon: Ph, color: Color) -> some View {
        HStack(spacing: 4) {
            DockIcon(icon, size: 12, color: color).accessibilityHidden(true)
            Text(count.formatted()).monospacedDigit()
            if !isCompact { Text(title) }
        }
        .foregroundStyle(color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(count)")
    }

    @ViewBuilder private func standardSegment(_ entry: StatusBarEntry) -> some View {
        let label = HStack(spacing: 5) {
            if let icon = entry.icon {
                DockIcon(icon, size: 12, color: iconColor(for: entry.tone)).accessibilityHidden(true)
            }
            Text(isCompact ? entry.compactText ?? entry.text : entry.text)
                .dockFont(.metadata).lineLimit(1).truncationMode(.middle).frame(maxWidth: 170)
            if entry.action != .none {
                DockIcon(entry.action == .preview ? .caretUp : .arrowUpRight, size: 9).accessibilityHidden(true)
            }
        }
        .foregroundStyle(Color.dockSecondaryText)
        .dockPadding(.horizontal, 6)
        .frame(height: 24)
        .fixedSize()
        Group {
            if entry.action == .none {
                label.contentShape(Rectangle())
            } else {
                Button {
                    activate(entry)
                } label: {
                    label.contentShape(Rectangle())
                }
            }
        }
        .modifier(hoverPreview(for: entry))
    }

    private func pillLabel(tint: Color? = nil, @ViewBuilder content: () -> some View) -> some View {
        content()
            .dockPill(tint: tint, outline: tint?.opacity(0.34) ?? .dockBorder)
            .contentShape(Capsule())
            .frame(height: 24)
            .fixedSize()
    }

    @ViewBuilder private func gatewayResourcePill(_ readings: [GatewayResourceMonitor.Reading]) -> some View {
        if !readings.isEmpty {
            let summary = GatewayResourcePreview.peakSummary(in: readings)
            let peak = summary?.metric
            let level = peak?.level ?? .normal
            let label = summary?.title ?? "Gateway · Stale"
            let tint = level == .normal ? nil : level.tint
            let item = PreviewItem.gatewayResources
            Button {
                togglePreview(item)
            } label: {
                pillLabel(tint: tint) {
                    HStack(spacing: DockSpacing.micro) {
                        DockIcon(level == .normal ? .gauge : .warning, size: 12, color: level.tint)
                            .accessibilityHidden(true)
                        Text(label).monospacedDigit()
                        DockIcon(.caretUp, size: 9, color: .dockSecondaryText).accessibilityHidden(true)
                    }
                    .foregroundStyle(level.tint)
                }
            }
            .accessibilityLabel("Gateway resources")
            .accessibilityValue(summary.map { "\($0.title), \(level.title)" } ?? "Not current")
            .accessibilityHint(pinnedItem == item ? "Closes details" : "Opens details")
            .modifier(
                StatusBarHoverPreview(
                    selection: $hoveredPreview, isPinned: previewPin(item),
                    allowsHover: !status.isTrayPresented && pinnedItem == nil
                ) {
                    GatewayResourcePreview(readings: readings)
                })
        }
    }

    private var trayButton: some View {
        Button {
            hoveredPreview = nil
            pinnedItem = nil
            status.toggleActivity()
        } label: {
            HStack(spacing: 6) {
                DockIcon(.pulse, size: 13, color: .dockPrimaryText).accessibilityHidden(true)
                if !isCompact {
                    Text("Activity").dockFont(.control, weight: .regular)
                    Text(Self.activityKeycap).dockFont(.metadata, design: .monospaced)
                        .foregroundStyle(Color.dockSecondaryText).accessibilityHidden(true)
                }
            }
            .dockPadding(.horizontal, 6)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(status.isTrayPresented ? "Close Activity popover" : "Show Activity popover")
        .modifier(
            StatusBarHoverPreview(
                selection: $hoveredPreview, isPinned: $status.isTrayPresented, allowsHover: pinnedItem == nil
            ) {
                preview(status.layout.preview)
            })
    }

    private func hoverPreview(for entry: StatusBarEntry) -> some ViewModifier {
        hoverPreview(for: .entry(entry.item)) { status.layout.preview(for: entry) }
    }

    private func hoverPreview(
        for item: PreviewItem? = nil, content: @escaping () -> StatusBarLayout.Preview
    ) -> some ViewModifier {
        let pin = item.map(previewPin) ?? .constant(false)
        return StatusBarHoverPreview(
            selection: $hoveredPreview, isPinned: pin, allowsHover: !status.isTrayPresented && pinnedItem == nil
        ) {
            preview(content())
        }
    }

    private func previewPin(_ item: PreviewItem) -> Binding<Bool> {
        Binding(
            get: { pinnedItem == item },
            set: { if !$0, pinnedItem == item { pinnedItem = nil } })
    }

    private func preview(_ data: StatusBarLayout.Preview) -> some View {
        WorkspaceActivityTray(preview: data, state: edgeState) { action in
            status.isTrayPresented = false
            perform(action)
        }
    }

    /// From the command registry, so the bar, menu and shortcut list agree.
    static let activityKeycap = HermCommand.all.first { $0.id == .toggleActivity }?.keycap ?? ""

    private func activate(_ entry: StatusBarEntry) {
        if entry.action == .preview {
            togglePreview(.entry(entry.item))
        } else {
            perform(entry.action)
        }
    }

    private func togglePreview(_ item: PreviewItem) {
        status.isTrayPresented = false
        hoveredPreview = nil
        pinnedItem = pinnedItem == item ? nil : item
    }

    private func perform(_ action: StatusBarEntry.Action) {
        hoveredPreview = nil
        pinnedItem = nil
        showsOverflow = false
        performAction(action)
    }

    // MARK: - Right-click

    @ViewBuilder private var menu: some View {
        ForEach(StatusBarItem.allCases.filter { !$0.isLocked }) { item in
            let access = BackendReach.access(item.resource)
            Toggle(
                item.title,
                isOn: preferences.binding(for: item)
            )
            .disabled(!access.isAvailable)
        }
        Divider()
        Button("Status bar settings…", action: openSettings)
        Button("Hide status bar") { preferences.isEnabled = false }
    }
}
