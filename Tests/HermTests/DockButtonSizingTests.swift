import AppKit
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct DockButtonSizingTests {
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

            let sourcesOnly = fittingSize(taskSources(false), scale: scale).width
            let withLogo = fittingSize(taskSources(true), scale: scale).width
            let iconAndGap = DockWorkspaceScale.points(DockIconLabel.iconSize, scale: scale) + DockSpacing.tight
            #expect(abs(withLogo - sourcesOnly - iconAndGap) <= 1)
        }
    }

    @Test func renderButtonSizeReference() throws {
        let previous = DockThemeRuntime.current
        defer { DockThemeRuntime.current = previous }
        let directory = URL(fileURLWithPath: "/tmp/herm-button-sizing")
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

    private func taskSources(_ enabled: Bool) -> some View {
        TaskSourcesButton(
            githubEnabled: enabled, viewer: nil, githubState: .failed(message: "Unavailable", stale: false),
            isPresented: .constant(false), onToggle: { _ in }, onRefresh: {})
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
