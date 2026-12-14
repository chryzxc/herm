import AppKit
import Observation
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct SidebarSplitLayoutTests {
    @Test func workspaceProductionWiringKeepsWidthObservationInSplits() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(
            contentsOf: root.appendingPathComponent("Sources/Herm/Conversation/DockPopover+Layout.swift"),
            encoding: .utf8)
        let widthHandler = try #require(
            source.range(of: "Color.clear.onChange(of: settledWidth, initial: true)"))
        let widthHandlerEnd = try #require(
            source.range(of: ".animation(.dockEase", range: widthHandler.upperBound..<source.endIndex))
        let handler = source[widthHandler.lowerBound..<widthHandlerEnd.lowerBound]
        let expectedHandler = """
            Color.clear.onChange(of: settledWidth, initial: true) { _, width in
                guard let width else { return }
                if workspaceGeometry.updateWidth(width, hidesChatList: { hidesChatList }) {
                    workspaceLayoutRevision &+= 1
                }
            }
            """
        #expect(handler.filter { !$0.isWhitespace }.contains(expectedHandler.filter { !$0.isWhitespace }))
        #expect(source.contains("let settledWidth: CGFloat? = hostPresentation.isResizing ? nil : geometry.size.width"))
        let innerStart = try #require(source.range(of: "var desktopTrailingWorkspace: AnyView"))
        let innerEnd = try #require(
            source.range(of: "var isGlobalSurfaceActive: Bool", range: innerStart.upperBound..<source.endIndex))
        let inner = source[innerStart.lowerBound..<innerEnd.lowerBound]
        #expect(inner.contains("liveMinimumLeadingWidth: adaptiveConversationMinimum"))
        #expect(source.contains("liveMinimumTrailingWidth: adaptiveConversationMinimum.map"))
        #expect(source.contains("leadingResizePace: .sidebar"))
    }

    @Test func workspaceWidthChangesOnlyInvalidateDisclosureAtThresholds() {
        let geometry = WorkspaceGeometry()
        final class Flag: @unchecked Sendable { var isSet = false }
        for fullscreen in [false, true] {
            for inspector in [false, true] {
                for manualHide in [false, true] {
                    func hidden() -> Bool {
                        manualHide
                            || DesktopWorkspaceFractions.listCannotFit(width: geometry.width, isFullscreen: fullscreen)
                            || (inspector
                                && DesktopWorkspaceFractions.shouldCollapseQueue(
                                    width: geometry.width, isFullscreen: fullscreen))
                    }
                    let threshold: CGFloat =
                        fullscreen ? (inspector ? 1235 : 873) : (inspector ? 1075 : 713)
                    _ = geometry.updateWidth(threshold + 1, hidesChatList: hidden)
                    for (width, flips): (CGFloat, Bool) in [
                        (threshold, false), (threshold - 1, true), (threshold, true), (threshold + 1, false),
                    ] {
                        let before = hidden()
                        let changed = geometry.updateWidth(width, hidesChatList: hidden)
                        #expect(changed == (before != hidden()))
                        #expect(changed == (flips && !manualHide))
                    }
                }
            }
        }
        _ = geometry.updateWidth(774, hidesChatList: { true })
        let raw = Flag()
        withObservationTracking {
            _ = geometry.width
        } onChange: {
            raw.isSet = true
        }
        let minimum = Flag()
        withObservationTracking {
            _ = geometry.expandedConversationMinimum
        } onChange: {
            minimum.isSet = true
        }
        #expect(!geometry.updateWidth(773, hidesChatList: { true }))
        #expect(!minimum.isSet)
        #expect(!geometry.updateWidth(775, hidesChatList: { true }))
        #expect(minimum.isSet)
        #expect(!raw.isSet)
        for (width, expected): (CGFloat, CGFloat) in [
            (773, 360), (774, 360), (775, 361), (900, 486), (933, 519), (934, 520), (935, 520),
        ] {
            #expect(!geometry.updateWidth(width, hidesChatList: { true }))
            #expect(geometry.expandedConversationMinimum == expected)
        }
        for width in Array(774...934) + Array((774...934).reversed()) {
            #expect(!geometry.updateWidth(CGFloat(width), hidesChatList: { true }))
        }
        #expect(geometry.width == 774)
    }

    @Test func workspaceSplitUsesLiveMinimumAtUnchangedHostWidth() async throws {
        _ = NSApplication.shared
        let geometry = WorkspaceGeometry()
        _ = geometry.updateWidth(934, hidesChatList: { true })
        let sizes = SplitSizeProbe()
        let host = NSHostingView(
            rootView: DockWorkspaceSplit(
                leading: splitProbe { sizes.leading = $0 },
                trailing: splitProbe { sizes.trailing = $0 },
                leadingFraction: DesktopWorkspaceFractions.conversationOfRemainder,
                minimumLeadingWidth: 520,
                minimumTrailingWidth: 360,
                liveMinimumLeadingWidth: { geometry.expandedConversationMinimum }
            ).frame(width: 847, height: 200))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 847, height: 200),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await waitForSplitLayout(host) { abs(sizes.leading - 520) < 1 }
        #expect(abs(sizes.leading - 520) < 1)
        _ = geometry.updateWidth(900, hidesChatList: { true })
        try await waitForSplitLayout(host) { abs(sizes.leading - 486) < 1 && sizes.trailing >= 359 }
        #expect(abs(sizes.leading - 486) < 1)
        #expect(sizes.trailing >= 359)
    }

    @Test func sidebarDividerRendersAtFractionalWidths() throws {
        for scheme in [ColorScheme.light, .dark] {
            for width: CGFloat in [300, 337.25, 337.75] {
                let renderer = ImageRenderer(
                    content: DockWorkspaceSplit(
                        leading: Color.dockCanvas,
                        trailing: Color.dockCanvas,
                        initialLeadingWidth: width,
                        minimumLeadingWidth: 300,
                        minimumTrailingWidth: 360,
                        dividerWidth: 1
                    )
                    .frame(width: 900, height: 200)
                    .environment(\.dockShellToolbarHeight, 52)
                    .environment(\.colorScheme, scheme))
                let image = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
                let y = image.pixelsHigh / 2
                let canvas = try #require(image.colorAt(x: Int(width) - 4, y: y))
                let samples = (Int(width)..<Int(width) + 3).compactMap { image.colorAt(x: $0, y: y) }
                #expect(samples.contains { $0 != canvas }, "Divider at \(width)pt in \(scheme)")
            }
        }
    }

    private func waitForSplitLayout(_ host: NSView, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for workspace split layout")
    }

    private func splitProbe(_ update: @escaping (CGFloat) -> Void) -> some View {
        GeometryReader { geometry in
            Color.clear.onChange(of: geometry.size.width, initial: true) { _, width in update(width) }
        }
    }

    private final class SplitSizeProbe {
        var leading: CGFloat = 0
        var trailing: CGFloat = 0
    }

    @Test func changingPaneMinimumsRelayoutsWithoutAnotherWindowResize() {
        let split = makeSplit(width: 847)
        split.minimumLeadingWidth = 520
        split.minimumTrailingWidth = 360
        split.fraction = DesktopWorkspaceFractions.conversationOfRemainder
        split.addArrangedSubview(NSView())
        split.addArrangedSubview(NSView())
        split.layout()
        split.minimumLeadingWidth = 486
        split.layout()
        #expect(split.arrangedSubviews[1].frame.width >= 360)
    }

    @Test func minimumWindowCollapsesQueueBeforeInspectorLosesItsWidth() {
        #expect(DesktopWorkspaceFractions.shouldCollapseQueue(width: 900, isFullscreen: true))
        #expect(DesktopWorkspaceFractions.shouldCollapseQueue(width: 1200, isFullscreen: true))
        #expect(!DesktopWorkspaceFractions.shouldCollapseQueue(width: 1235, isFullscreen: true))
        #expect(!DesktopWorkspaceFractions.shouldCollapseQueue(width: 1110, isFullscreen: false))
        let split = makeSplit(width: 847)
        split.minimumLeadingWidth = 486
        split.minimumTrailingWidth = 360
        split.fraction = DesktopWorkspaceFractions.conversationOfRemainder
        split.addArrangedSubview(NSView())
        split.addArrangedSubview(NSView())
        split.layout()
        #expect(split.arrangedSubviews[0].frame.width >= 486)
        #expect(split.arrangedSubviews[1].frame.width >= 360)
    }

    @Test func narrowWorkspacePreservesReadableSidebar() {
        let split = makeSplit(width: 668)
        #expect(split.minimumLeadingPosition == 300)
        #expect(split.maximumLeadingPosition == 300)
    }

    @Test func wideWorkspaceLeavesRoomForBothPanes() {
        let split = makeSplit(width: 1200)
        #expect(split.minimumLeadingPosition == 300)
        #expect(split.maximumLeadingPosition == 1200 - split.dividerThickness - 520)
    }

    @Test func resizingClampsSidebarToItsMinimum() {
        let split = makeSplit(width: 1200)
        split.fraction = 0.34
        split.addArrangedSubview(NSView())
        split.addArrangedSubview(NSView())
        split.layout()
        split.setFrameSize(NSSize(width: 668, height: 600))
        split.layout()
        #expect(abs(split.arrangedSubviews[0].frame.width - 300) < 1)
    }

    @Test func undersizedHostKeepsPositionsWithinBounds() {
        let split = makeSplit(width: 200)
        #expect(split.minimumLeadingPosition == 200 - split.dividerThickness)
        #expect(split.maximumLeadingPosition == split.minimumLeadingPosition)
    }

    @Test func floatingInspectorExpansionKeepsBothWorkspacePanesVisible() {
        // Remaining space after the navigation rail and 300pt conversation list.
        for width: CGFloat in [730, 834] {
            let split = makeSplit(width: width)
            split.minimumLeadingWidth = DesktopWorkspaceFractions.minimumConversationWidth(isFullscreen: false)
            split.minimumTrailingWidth = 360
            split.fraction = DesktopWorkspaceFractions.conversationOfRemainder
            split.addArrangedSubview(NSView())
            split.addArrangedSubview(NSView())
            split.layout()

            for _ in 0..<2 {
                split.setTrailingCollapsed(true)
                split.layout()
                #expect(split.arrangedSubviews[1].frame.width < 1)
                split.setTrailingCollapsed(false)
                split.layout()
                #expect(split.arrangedSubviews[0].frame.width >= 360)
                #expect(split.arrangedSubviews[1].frame.width >= 359)
                #expect(split.arrangedSubviews.count == 2)
            }
        }
    }

    @Test func sidebarCollapseRetainsBothPanesAndRestoresTheDivider() {
        let split = makeSplit(width: 1200)
        split.fraction = 0.30
        let leading = NSView()
        let trailing = NSView()
        split.addArrangedSubview(leading)
        split.addArrangedSubview(trailing)
        split.layout()
        let originalWidth = leading.frame.width

        for _ in 0..<3 {
            split.setCollapsed(leading: true, trailing: false)
            split.layout()
            #expect(leading.frame.width < 1)
            #expect(trailing.frame.width >= 1198)
            #expect(split.arrangedSubviews[0] === leading)
            #expect(split.arrangedSubviews[1] === trailing)
            split.setCollapsed(leading: false, trailing: false)
            split.layout()
            #expect(abs(leading.frame.width - originalWidth) < 1)
        }
    }

    @Test func offscreenPaneSwapCommitsTheNewGeometryWithoutMotion() {
        let split = makeSplit(width: 1200)
        split.wantsLayer = true
        let leading = NSView()
        let trailing = NSView()
        split.addArrangedSubview(leading)
        split.addArrangedSubview(trailing)
        for hideLeading in [true, false, true] {
            split.setCollapsed(leading: hideLeading, trailing: !hideLeading, animated: true)
            split.layout()
            let visible = hideLeading ? trailing : leading
            let hidden = hideLeading ? leading : trailing
            #expect(visible.frame.width >= 1198)
            #expect(hidden.frame.width < 1)
            #expect(split.layer?.animation(forKey: "herm.paneVisibility") == nil)
        }
    }

    @Test func fixedWidthDividerSurvivesCollapsingEitherPane() {
        let split = makeSplit(width: 1200)
        split.addArrangedSubview(NSView())
        split.addArrangedSubview(NSView())
        split.setPosition(410, ofDividerAt: 0)
        split.layout()
        let originalWidth = split.arrangedSubviews[0].frame.width
        for leading in [true, false] {
            split.setCollapsed(leading: leading, trailing: !leading)
            split.layout()
            split.setCollapsed(leading: false, trailing: false)
            split.layout()
            #expect(abs(split.arrangedSubviews[0].frame.width - originalWidth) < 1)
        }
    }

    @Test func desktopPanesStayNearTwentyFiveFortyThirtyFiveAcrossWindowSizes() {
        for (width, fullscreen): (CGFloat, Bool) in [(1134, false), (1534, true), (1934, true)] {
            let minimumConversation = DesktopWorkspaceFractions.minimumConversationWidth(isFullscreen: fullscreen)
            let outer = makeSplit(width: width)
            outer.minimumTrailingWidth = minimumConversation + 1 + 360
            outer.fraction = DesktopWorkspaceFractions.queue
            outer.addArrangedSubview(NSView())
            outer.addArrangedSubview(NSView())
            outer.layout()

            let inner = makeSplit(width: outer.arrangedSubviews[1].frame.width)
            inner.minimumLeadingWidth = minimumConversation
            inner.minimumTrailingWidth = 360
            inner.fraction = DesktopWorkspaceFractions.conversationOfRemainder
            inner.addArrangedSubview(NSView())
            inner.addArrangedSubview(NSView())
            inner.layout()

            #expect(abs(outer.arrangedSubviews[0].frame.width / width - 0.25) < 0.035)
            #expect(abs(inner.arrangedSubviews[0].frame.width / width - 0.40) < 0.035)
            #expect(abs(inner.arrangedSubviews[1].frame.width / width - 0.35) < 0.035)
        }
    }

    @Test func fullscreenRetainsItsWiderConversationMinimum() {
        #expect(DesktopWorkspaceFractions.minimumConversationWidth(isFullscreen: true) == 520)
    }

    private func makeSplit(width: CGFloat) -> FractionPreservingSplitView {
        let split = FractionPreservingSplitView(frame: NSRect(x: 0, y: 0, width: width, height: 600))
        split.isVertical = true
        split.dividerStyle = .thin
        split.minimumLeadingWidth = 300
        split.minimumTrailingWidth = 520
        return split
    }
}
