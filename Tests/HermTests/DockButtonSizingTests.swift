import AppKit
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct DockButtonSizingTests {
    @Test func iconAndSearchControlsKeepTheirGeometryWhenContentChanges() {
        for scale: CGFloat in [0.96, 1, 1.1, 1.25] {
            for size in DockButtonSize.allCases {
                let side = DockWorkspaceScale.points(size.height, scale: scale)
                let copy = DockCopyButton("fixture", accessibilityLabel: "Copy message", presentation: .toolbarIcon)
                    .buttonStyle(.dockHover)
                    .dockButtonSize(size)
                #expect(fittingSize(copy, scale: scale) == CGSize(width: side, height: side))
                for busy in [false, true] {
                    let icon = DockIconButton(icon: .arrowsClockwise, label: "Refresh", isBusy: busy) {}
                        .dockButtonSize(size)
                    #expect(fittingSize(icon, scale: scale) == CGSize(width: side, height: side))
                }
            }
            let heights = ["", "query"].map { query in
                fittingSize(
                    DockSearchField(placeholder: "Search", text: .constant(query)).frame(width: 220), scale: scale
                )
                .height
            }
            #expect(heights.first == heights.last)
            #expect(heights.first == DockWorkspaceScale.points(32, scale: scale))
        }
    }

    @Test func compactPanelHeaderKeepsShortActionsTogether() {
        func height(_ width: CGFloat) -> CGFloat {
            let header = DockPageHeader(
                title: "Sessions", subtitle: "Recent conversations", onRefresh: {},
                trailing: { DockIconButton(icon: .notePencil, label: "New chat", hasBackground: false) {} })
            return fittingSize(header.frame(width: width), scale: 1.1).height
        }
        #expect(height(260) == height(540))
        #expect(height(180) > height(260))
    }

    @Test func mixedChipHeightsReflowAtTheAvailableWidth() {
        func height(_ width: CGFloat) -> CGFloat {
            let view = DockChipFlow(spacing: 8) {
                Color.clear.frame(width: 50, height: 16)
                Color.clear.frame(width: 60, height: 28)
                Color.clear.frame(width: 40, height: 20)
            }
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: true)
            return NSHostingView(rootView: view).fittingSize.height
        }
        #expect(height(166) == 28)
        #expect(height(165) == 56)
        #expect(height(100) == 80)
    }

    @Test func popoverActionsKeepInlineSizingInsideToolGroups() {
        let host = NSHostingView(
            rootView: DockToolGroup {
                Button("Open") {}.buttonStyle(.dockSecondary)
                DockIconButton(icon: .arrowsClockwise, label: "Refresh") {}
            }
            .dockButtonSize(.compact)
            .environment(\.dockIsPopover, true)
            .fixedSize())
        #expect(abs(host.fittingSize.height - DockButtonSize.inline.height) <= 1)
    }

    @Test func renderCompactSuggestionSources() throws {
        let model = TaskSourceModel()
        for source: TaskSourceKind in [.jira, .gitlab] {
            model.providers[source] = TaskProviderSnapshot(
                state: .failed(message: "The saved token is locked. Use an API token or unlock it.", stale: false),
                requiresKeychainAccess: true)
        }
        let view = TaskSourceSettings(
            githubEnabled: true, viewer: "fixture", githubState: .loading, githubSearchLimitReached: true,
            githubCoolingDown: false, warns: true, onToggle: { _ in }, onRefresh: {}, onEditToken: { _ in },
            providerModel: model)
        let host = NSHostingView(
            rootView: view.fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(Color.dockPrimaryText)
                .background(Color.dockCanvas)
                .environment(\.colorScheme, .dark))
        host.appearance = NSAppearance(named: .darkAqua)
        host.frame.size = host.fittingSize
        #expect(host.frame.width == 380)
        guard let path = ProcessInfo.processInfo.environment["HERM_SOURCE_POPOVER_SNAPSHOT"] else { return }
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: path))
    }

    @Test(arguments: [false, true]) func inlineTextActionsAreSmallerThanCompact(onWell: Bool) {
        let host = NSHostingView(
            rootView: HStack {
                Button("Open") {}.buttonStyle(DockSecondaryButtonStyle(onWell: onWell))
            }
            .dockButtonSize(.inline)
            .fixedSize())
        #expect(abs(host.fittingSize.height - 24) <= 1)
        #expect(host.fittingSize.height < DockControlMetrics.compactHeight)
    }

    @Test func prioritiesPendingAndDisabledStatesShareRenderedHeight() {
        for size in DockButtonSize.allCases {
            for scale: CGFloat in [1, 1.25] {
                for disabled in [false, true] {
                    for pending in [false, true] {
                        let heights = (0..<4).map { style in
                            let host = NSHostingView(
                                rootView: action(style, pending: pending)
                                    .dockButtonSize(size)
                                    .environment(\.dockWorkspaceScale, scale)
                                    .disabled(disabled)
                                    .fixedSize())
                            return host.fittingSize.height
                        }
                        let expected = DockWorkspaceScale.points(size.height, scale: scale)
                        for height in heights { #expect(abs(height - expected) <= 1) }
                        #expect((heights.max() ?? 0) - (heights.min() ?? 0) <= 1)
                    }
                }
            }
        }
    }

    @Test func nativeControlSizeCannotChangeOnlyOneActionsHeight() {
        for native in [ControlSize.mini, .small, .regular, .large] {
            for style in 0..<4 {
                let host = NSHostingView(rootView: action(style).controlSize(native).fixedSize())
                #expect(abs(host.fittingSize.height - DockControlMetrics.compactHeight) <= 1)
            }
        }
    }

    @Test func toggleButtonsKeepTheSameFootprint() {
        let palette = DockThemePalette(theme: .clean)
        for scale: CGFloat in [1, 1.25] {
            for disabled in [false, true] {
                let sizes = [false, true].map { isOn in
                    let buttons = [
                        AnyView(DockIconAction(icon: .highlighter, label: "Annotate", isOn: isOn, action: {})),
                        AnyView(
                            DockIconButton(
                                icon: .highlighter, label: "Annotate", isOn: isOn, style: palette, action: {})),
                        AnyView(
                            DockTabButton(
                                title: "Annotate", icon: .highlighter, isSelected: isOn, isToggle: true, action: {})),
                    ]
                    return buttons.map { fittingSize($0.disabled(disabled), scale: scale) }
                }
                #expect(sizes[0] == sizes[1])
            }
        }
    }

    @Test func floatingToolsHaveStableCompactTargets() {
        for scale: CGFloat in [1, 1.1, 1.25] {
            let sizes = [false, true].map { active in
                fittingSize(
                    DockFloatingToolbar {
                        DockIconButton(icon: .cursor, label: "Select", isOn: active) {}
                        DockToolDivider()
                        DockIconAction(icon: .hand, label: "Pan", isOn: !active) {}
                    }, scale: scale)
            }
            #expect(sizes.first == sizes.last)
            let target = DockWorkspaceScale.points(DockControlMetrics.compactHeight, scale: scale)
            #expect(abs(sizes[0].height - (target + 8)) <= 1)
            #expect(sizes[0].width >= target * 2)
        }
    }

    @Test func tabAndMessageTargetsStayInTheirSlots() {
        for scale: CGFloat in [1, 1.1] {
            for compact in [false, true] {
                let close = DockTabCloseButton(title: "Document", compact: compact) {}
                let size = fittingSize(close, scale: scale)
                #expect(size == (compact ? CGSize(width: 22, height: 26) : CGSize(width: 28, height: 32)))
            }
            for width: CGFloat in [24, 28] {
                let action = Button {
                } label: {
                    DockIcon(.copy, size: 12)
                }
                .buttonStyle(MessageActionButtonStyle(width: width))
                #expect(fittingSize(action, scale: scale) == CGSize(width: width, height: 28))
            }
        }
    }

    @Test func voiceToggleReservesSpaceForBothLabels() {
        let muted = VoiceControlLabel(title: "Unmute mic", icon: .microphoneSlash, alternateTitle: "Mute mic")
        let live = VoiceControlLabel(title: "Mute mic", icon: .microphone, alternateTitle: "Unmute mic")
        #expect(fittingSize(muted, scale: 1) == fittingSize(live, scale: 1))
    }

    @Test func gatewayTextAndIconActionsShareCompactHeight() {
        for scale: CGFloat in [1, 1.25] {
            for pending in [false, true] {
                let controls = [
                    AnyView(gatewayTestAction(pending)),
                    AnyView(Button("Save for next restart") {}.buttonStyle(.dockSecondary)),
                    AnyView(Button("Save and restart Herm") {}.buttonStyle(.dockPrimary)),
                    AnyView(gatewayRestartAction(pending)),
                    AnyView(
                        DockIconButton(
                            icon: .arrowsClockwise, label: "Refresh gateway status", isBusy: pending,
                            style: DockThemePalette(theme: .clean)
                        ) {}),
                ]
                for control in controls {
                    let host = NSHostingView(
                        rootView: control.environment(\.dockWorkspaceScale, scale).fixedSize())
                    let expected = DockWorkspaceScale.points(DockControlMetrics.compactHeight, scale: scale)
                    #expect(abs(host.fittingSize.height - expected) <= 1)
                }
            }
        }
    }

    @Test func modalFooterAndApprovalContainerSupplySizeToEveryStyle() {
        let host = NSHostingView(
            rootView:
                HStack {
                    action(0)
                    action(1)
                    action(2)
                    action(3)
                }.dockButtonSize(.standard).fixedSize())
        #expect(abs(host.fittingSize.height - DockControlMetrics.standardHeight) <= 1)
        let approvals = NSHostingView(
            rootView:
                HStack {
                    action(0)
                    action(1)
                }.dockButtonSize(.accessible).fixedSize())
        #expect(abs(approvals.fittingSize.height - DockControlMetrics.hitTarget) <= 1)
    }

    @Test func tasksHeaderActionsShareHeightAndSourceMarksScaleWithText() {
        let scales = [CGFloat(DockWorkspaceScale.compactTextSize), CGFloat(DockWorkspaceScale.defaultTextSize), 1.25]
        for scale in scales {
            let refresh = DockIconButton(
                icon: .arrowsClockwise, label: "Refresh", hasBackground: false,
                style: DockThemePalette(theme: .clean)
            ) {}
            let newTask = Button {
            } label: {
                DockIconLabel("New task", icon: .plus)
            }
            .buttonStyle(.dockPrimary)
            .disabled(true)
            let expected = DockWorkspaceScale.points(DockControlMetrics.compactHeight, scale: scale)
            let controls = [
                AnyView(refresh), AnyView(newTask), AnyView(taskSources(true)), AnyView(taskSources(false)),
            ]
            for control in controls {
                #expect(abs(fittingSize(control, scale: scale).height - expected) <= 1)
            }

            let inactiveWidth = fittingSize(taskSources(false), scale: scale).width
            let activeWidth = fittingSize(taskSources(true), scale: scale).width
            #expect(abs(activeWidth - inactiveWidth) <= 1)
        }
    }

    @Test func suggestionActionsStayCompactWithAssignmentAvailable() {
        for scale: CGFloat in [1, 1.25] {
            let ready = fittingSize(suggestionRow(0).actions, scale: scale)
            let blocked = fittingSize(suggestionRow(1).actions, scale: scale)
            let retry = fittingSize(suggestionRow(2).actions, scale: scale)
            let height = DockWorkspaceScale.points(DockControlMetrics.compactHeight, scale: scale)
            #expect(abs(ready.height - height) <= 1)
            #expect(abs(blocked.height - height) <= 1)
            #expect(abs(ready.width - blocked.width) <= 1)
            #expect(ready.width < 172 * scale)
            #expect(retry.width < ready.width)
        }
    }

    @Test func renderSuggestionActionsAtRegularAndNarrowWidths() throws {
        let previous = DockThemeRuntime.current
        defer { DockThemeRuntime.current = previous }
        let directory = URL(fileURLWithPath: "/tmp/herm-suggestion-actions")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (theme, dark, width): (DockThemeID, Bool, CGFloat) in [
            (.clean, true, 900), (.clean, false, 420), (.glass, true, 900), (.mono, true, 420),
        ] {
            DockThemeRuntime.current = theme
            let height: CGFloat = width < 600 ? 285 : 205
            let rows = VStack(spacing: 0) {
                suggestionRow(0, providerStatus: .reported("In progress"))
                suggestionRow(1, providerStatus: .reported("In Review"), kind: .jira)
                suggestionRow(2, providerStatus: .reported("Blocked"), kind: .clickUp)
            }
            .padding(.horizontal, 16)
            .frame(width: width, height: height, alignment: .topLeading)
            .background(Color.dockCanvas)
            .environment(\.colorScheme, dark ? .dark : .light)
            let host = NSHostingView(rootView: rows)
            host.frame = CGRect(x: 0, y: 0, width: width, height: height)
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: directory.appendingPathComponent("\(theme.rawValue)-\(Int(width)).png"))
        }
    }

    @Test func taskSourceMarksReflectTheAccountStateAndUseBundledArtwork() {
        let model = TaskSourceModel()
        model.providers[.jira] = TaskProviderSnapshot(connected: true)
        let button = taskSources(true, model: model)
        #expect(button.isSourceActive(.github))
        #expect(button.isSourceActive(.jira))
        #expect(!button.isSourceActive(.asana))
        #expect(!taskSources(false, model: model).isSourceActive(.github))
        #expect(ProviderMark.image(named: "asana-color") != nil)
        #expect(ProviderMark.image(named: "clickup-color") != nil)
    }

    // Writes reference images only; set BUTTON_SIZING_SNAPSHOT_DIR to review them.
    @Test func renderButtonSizeReference() throws {
        guard let path = ProcessInfo.processInfo.environment["BUTTON_SIZING_SNAPSHOT_DIR"] else { return }
        let previous = DockThemeRuntime.current
        defer { DockThemeRuntime.current = previous }
        let directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let appearances = DockThemeID.allCases.flatMap { theme -> [(DockThemeID, Bool)] in
            switch theme.appearance {
            case .light: [(theme, false)]
            case .dark: [(theme, true)]
            case .system: [(theme, false), (theme, true)]
            }
        }
        for (theme, dark) in appearances {
            DockThemeRuntime.current = theme
            let root = VStack(alignment: .leading, spacing: 20) {
                Text("Shared action sizes").dockFont(.pageTitle)
                ForEach([false, true], id: \.self) { disabled in
                    HStack(spacing: 8) {
                        Button {
                        } label: {
                            DockIconLabel("Open on GitHub", icon: .arrowUpRight)
                        }.buttonStyle(.dockPrimary)
                        Button {
                        } label: {
                            DockIconLabel("Copy", icon: .copy)
                        }.buttonStyle(.dockSecondary)
                        Button(role: .destructive) {
                        } label: {
                            DockIconLabel("Remove", icon: .trash)
                        }.buttonStyle(.dockSecondary)
                        Button {
                        } label: {
                            DockIconLabel("Details", icon: .arrowUpRight)
                        }.buttonStyle(.dockLink)
                    }.disabled(disabled)
                }
                ForEach(Array(DockButtonSize.allCases.enumerated()), id: \.offset) { _, size in
                    VStack(alignment: .leading, spacing: 8) {
                        Text("\(Int(size.height)) pt").dockFont(.body)
                        HStack(spacing: 8) {
                            action(0)
                            action(1)
                            action(2)
                            action(3)
                        }.dockButtonSize(size)
                        HStack(spacing: 8) {
                            action(0, pending: true)
                            action(1).disabled(true)
                        }.dockButtonSize(size)
                    }
                }
                Divider()
                Text("Gateway actions").dockFont(.body)
                HStack(spacing: 8) {
                    gatewayTestAction(false)
                    Button("Save for next restart") {}.buttonStyle(.dockSecondary)
                    Button("Save and restart Herm") {}.buttonStyle(.dockPrimary)
                }
                HStack(spacing: 8) {
                    DockIconButton(
                        icon: .arrowsClockwise, label: "Refresh gateway status",
                        style: DockThemePalette(theme: theme)
                    ) {}
                    gatewayRestartAction(false)
                    gatewayRestartAction(true).disabled(true)
                }
            }
            .padding(20)
            .frame(width: 660, height: 660, alignment: .topLeading)
            .foregroundStyle(Color.dockPrimaryText)
            .background(Color.dockCanvas)
            .environment(\.colorScheme, dark ? .dark : .light)
            let host = NSHostingView(rootView: root)
            host.frame = CGRect(x: 0, y: 0, width: 660, height: 660)
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: directory.appendingPathComponent("\(theme.rawValue)-\(dark ? "dark" : "light").png"))
        }
    }

    private func fittingSize<V: View>(_ view: V, scale: CGFloat) -> CGSize {
        NSHostingView(
            rootView: view.dockButtonSize(.compact).environment(\.dockWorkspaceScale, scale).fixedSize()
        ).fittingSize
    }

    private func taskSources(_ enabled: Bool, model: TaskSourceModel? = nil) -> TaskSourcesButton {
        TaskSourcesButton(
            githubEnabled: enabled, viewer: "viewer", githubState: .failed(message: "Unavailable", stale: false),
            isPresented: .constant(false), onToggle: { _ in }, onRefresh: {}, onEditToken: { _ in },
            providerModel: model)
    }

    private func suggestionRow(
        _ state: Int, providerStatus: TaskSourceStatus? = nil, kind: TaskSourceKind = .github
    ) -> TaskSourceRow {
        let item = TaskSourceItem(
            kind: kind, repository: "example/workbench", number: 42, isPullRequest: false,
            title: "Keep the review history visible when switching between workspaces", body: "",
            url: URL(string: "https://github.com/example/workbench/issues/42")!, updatedAt: nil,
            reason: .newInRepository, labels: ["enhancement"],
            providerStatus: providerStatus)
        let bot = BotSummary(
            id: "reviewer", name: "Reviewer", title: nil, description: nil, model: nil,
            isActive: true, chat: nil, avatarURL: nil, preview: nil, lastActive: nil, isHidden: false,
            hasAvatar: false, isDefault: false)
        return TaskSourceRow(
            item: item, projectID: nil, isPlanning: false, isRetry: state == 2, retryReason: nil, onCheckTasks: {},
            planBlocker: { _, _, assigned in state == 1 && !assigned ? "Checking Kanban task creation…" : nil },
            bots: [bot], isHidden: false, onPlan: { _, _, _ in }, onHide: {}, onShow: {})
    }

    @ViewBuilder private func action(_ style: Int, pending: Bool = false) -> some View {
        let button = Button {
        } label: {
            DockActionLabel(title: "Continue", pendingTitle: "Working…", isPending: pending, tint: .dockPrimaryText)
        }
        switch style {
        case 0: button.buttonStyle(.dockPrimary)
        case 1: button.buttonStyle(.dockSecondary)
        case 2: button.buttonStyle(.dockCompact)
        default: button.buttonStyle(DockModalButtonStyle(isPrimary: false))
        }
    }

    private func gatewayTestAction(_ pending: Bool) -> some View {
        Button {
        } label: {
            DockActionLabel(title: "Test connection", pendingTitle: "Connecting…", isPending: pending)
        }.buttonStyle(.dockSecondary)
    }

    private func gatewayRestartAction(_ pending: Bool) -> some View {
        Button {
        } label: {
            DockActionLabel(title: "Restart gateway", pendingTitle: "Restarting…", isPending: pending)
                .frame(width: 140)
        }.buttonStyle(.dockSecondary)
    }
}
