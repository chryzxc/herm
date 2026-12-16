import AppKit
import SwiftUI
import Testing

@testable import Herm

/// The scrolled pane can invalidate its constraints while its sibling stays idle.
@MainActor
@Suite("Pane layout budget", .serialized)
struct PaneLayoutBudgetTests {
    private static let steps = 30
    private static let slack = 2

    private struct Shell: View {
        let onAppearRow: (Int) -> Void

        var body: some View {
            VStack(spacing: 0) {
                Text("Header").frame(height: 52)
                FullscreenPanelSplitView(
                    leading: ScrollView {
                        LazyVStack(alignment: .leading) {
                            ForEach(0..<400, id: \.self) { index in
                                Text("Row \(index) with some text that wraps across the width of the pane")
                                    .padding(8)
                                    .onAppear { onAppearRow(index) }
                            }
                        }
                    },
                    trailing: VStack {
                        ForEach(0..<30, id: \.self) { Text("Inspector \($0)") }
                    }
                )
            }
        }
    }

    @Test func paneSchedulesConstraintUpdates() throws {
        let pane = splitPaneHost()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = pane
        window.layoutIfNeeded()
        pane.updateConstraintsForSubtreeIfNeeded()
        try #require(!pane.needsUpdateConstraints)
        pane.needsUpdateConstraints = true
        #expect(pane.needsUpdateConstraints)
    }

    @Test func unchangedLeadingContentSkipsDeliveryUntilPresentationChanges() {
        let split = FullscreenPanelSplitView(leading: Text("Chats"), trailing: EmptyView())
        let coordinator = split.makeCoordinator()
        var environment = EnvironmentValues()
        let text = Text("Chats")
        #expect(coordinator.acceptsLeading(text, environment: environment, collapsed: false, matches: ==))
        #expect(!coordinator.acceptsLeading(text, environment: environment, collapsed: false, matches: ==))
        environment.dockWorkspaceScale = 1.5
        #expect(coordinator.acceptsLeading(text, environment: environment, collapsed: false, matches: ==))
        #expect(coordinator.acceptsLeading(text, environment: environment, collapsed: true, matches: ==))
        #expect(coordinator.acceptsLeading(Text("Bots"), environment: environment, collapsed: true, matches: ==))
    }

    @Test(arguments: [false, true])
    func scrollingLeadingPaneStaysWithinLayoutBudget(wheel: Bool) async throws {
        var seenRows = Set<Int>()
        let root = DockWindowHostingView(rootView: Shell { seenRows.insert($0) })
        let window = makeWindow(containing: root)
        defer { window.orderOut(nil) }
        for _ in 0..<3 { try await settle(window) }

        let scrollView = try #require(Self.scrollViews(in: root).first)
        let initialRows = seenRows
        var counts: [String: Int] = [:]
        DockHostLayoutTiming.layoutObserver = { counts[$0, default: 0] += 1 }
        defer {
            DockHostLayoutTiming.layoutObserver = nil
            DockScrollActivity.recordScroll(in: window, at: -.infinity)
        }
        // A cold runner can still be finishing the first layout; count only once the window is idle.
        for _ in 0..<20 {
            counts = [:]
            try await settle(window)
            if counts.isEmpty { break }
        }
        counts = [:]

        for step in 1...Self.steps {
            if wheel { DockScrollActivity.recordScroll(in: window, at: ProcessInfo.processInfo.systemUptime) }
            let clip = scrollView.contentView
            clip.scroll(to: NSPoint(x: 0, y: CGFloat(step) * 40))
            scrollView.reflectScrolledClipView(clip)
            try await settle(window)
        }

        #expect(!seenRows.subtracting(initialRows).isEmpty, "new rows never appeared while the pane was scrolling")
        #expect(counts["panelTrailing", default: 0] == 0, "sibling pane re-laid out while scrolling: \(counts)")
        #expect(
            counts["panelLeading", default: 0] <= Self.steps + Self.slack,
            "scrolled pane re-laid out more than once per step: \(counts)")
        #expect(
            counts["root", default: 0] <= Self.steps + Self.slack,
            "scrolling the pane scheduled an extra outer layout per step: \(counts)")
    }

    @MainActor
    private final class Toggle: ObservableObject { @Published var expanded = true }

    @MainActor
    private final class DesktopPanes: ObservableObject {
        @Published var showsChats = true
        @Published var showsInspector = true
    }

    private struct DesktopShell: View {
        @ObservedObject var panes: DesktopPanes

        var body: some View {
            DockWorkspaceSplit(
                leading: ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(0..<80, id: \.self) { Text("Chat \($0)").frame(height: 32) }
                    }
                },
                trailing: DockWorkspaceSplit(
                    leading: Text("Conversation"),
                    trailing: Text("Inspector"),
                    leadingFraction: 0.55,
                    minimumLeadingWidth: 360,
                    minimumTrailingWidth: 250,
                    isTrailingCollapsed: !panes.showsInspector
                ),
                leadingFraction: 0.25,
                minimumLeadingWidth: 300,
                minimumTrailingWidth: 610,
                isLeadingCollapsed: !panes.showsChats
            )
        }
    }

    @Test func desktopPanesShareTheWindowHostAndRetainTheChatsScrollView() async throws {
        let panes = DesktopPanes()
        let root = DockWindowHostingView(rootView: DesktopShell(panes: panes))
        let window = makeWindow(containing: root)
        defer { window.orderOut(nil) }
        for _ in 0..<3 { try await settle(window) }

        let scroll = try #require(Self.scrollViews(in: root).first)
        let chatsWidth = scroll.frame.width
        #expect(chatsWidth >= 299)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 640))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await settle(window)
        let readingPosition = scroll.contentView.bounds.minY
        #expect(readingPosition > 0)

        var roles: Set<String> = []
        DockHostLayoutTiming.layoutObserver = { roles.insert($0) }
        defer { DockHostLayoutTiming.layoutObserver = nil }
        panes.showsChats = false
        panes.showsInspector = false
        for _ in 0..<3 { try await settle(window) }
        #expect(scroll.window === window)
        panes.showsChats = true
        panes.showsInspector = true
        for _ in 0..<3 { try await settle(window) }
        #expect(Self.scrollViews(in: root).first === scroll)
        #expect(abs(scroll.frame.width - chatsWidth) < 1)
        #expect(abs(scroll.contentView.bounds.minY - readingPosition) < 1)
        #expect(roles == ["root"])
    }

    @Test func dividerDeliversOnlyTheNewestWidthAndDropsCancelledWork() {
        let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        let divider = DockDividerUpdates()
        defer { divider.cancel() }
        var widths: [Int] = []
        for width in 400...440 {
            divider.submit(in: window) { widths.append(width) }
        }
        #expect(widths.isEmpty)
        divider.deliver()
        divider.deliver()
        #expect(widths == [440])
        divider.submit(in: window) { widths.append(441) }
        divider.cancel()
        divider.deliver()
        #expect(widths == [440])
    }

    @MainActor
    private final class ResizePreview: ObservableObject {
        @Published var size = CGSize(width: 500, height: 420)
        @Published var isResizing = false
    }

    private struct ResizePreviewShell: View {
        @ObservedObject var preview: ResizePreview
        let onContentSize: (CGSize) -> Void
        let onViewportSize: (CGSize) -> Void
        let onRowPosition: (String, CGFloat) -> Void
        let onChatWidth: (Int, CGFloat) -> Void
        private let sessions = ScrollPerformanceFixture(
            projectCount: 30, sessionCount: 3_500, messageCount: 1, streamingBytes: 1,
            streamingCadenceMilliseconds: 100
        ).sessions
        private let owner = BotSummary(
            id: "fixture-owner", name: "Fixture Owner", title: nil, description: nil, model: nil,
            isActive: false, chat: nil, avatarURL: nil, preview: nil, lastActive: nil, isHidden: false,
            hasAvatar: false, isDefault: false)
        private let replies: [String] = {
            let sample = ScrollPerformanceFixture(
                projectCount: 1, sessionCount: 3, messageCount: 1, streamingBytes: 6_000,
                streamingCadenceMilliseconds: 100
            ).idleLongMarkdown
            return (0..<3).map { index in
                sample.replacingOccurrences(of: "fixture", with: "fixture \(index)")
                    .replacingOccurrences(of: "result", with: "result\(index)")
                    .replacingOccurrences(of: "36", with: String(36 + index))
            }
        }()

        private var sidebar: some View {
            DockPaneViewport(resizePace: .sidebar) {
                GeometryReader { geometry in
                    let style = DockThemePalette(theme: DockThemeRuntime.current)
                    HoverPausingScrollView(
                        usesAppKitScrollPhase: true, pausesAllHitTesting: false, pausesHitTestingWhileResizing: true
                    ) {
                        LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                            sessionSection("Pinned", sessions.prefix(17), pinned: true, style: style)
                            sessionSection("Recents", sessions.dropFirst(17), pinned: false, style: style)
                        }
                    }
                    .coordinateSpace(name: SessionSidebarStickyBackground.coordinateSpace)
                    .onChange(of: geometry.size, initial: true) { _, size in onContentSize(size) }
                }
            }
            .clipped()
            .frame(width: preview.size.width, height: preview.size.height)
            .overlay {
                GeometryReader { geometry in
                    Color.clear.onChange(of: geometry.size, initial: true) { _, size in onViewportSize(size) }
                }
            }
        }

        private func sessionSection(
            _ title: String, _ rows: ArraySlice<HermesSession>, pinned: Bool, style: DockThemePalette
        ) -> some View {
            Section {
                ForEach(rows) { session in
                    SessionNavSidebarSessionRow(
                        session: session, selectedSessionID: sessions[20].id,
                        sessionStatus: session.id == sessions[20].id ? .working : .none,
                        style: style, repositoryName: "Fixture Workspace", isPinned: pinned, isActive: false,
                        isDeleting: false, isUpdatingVisibility: false, isRenaming: false,
                        onSelect: { _ in }, onTogglePin: { _ in }, onRename: { _, _ in false },
                        ownerBot: owner, gatewayName: pinned ? "Fixture peer" : "Fixture local", isLocalGateway: !pinned
                    )
                    .equatable()
                    .onGeometryChange(for: CGFloat.self) { geometry in
                        geometry.frame(in: .named(SessionSidebarStickyBackground.coordinateSpace)).midY
                    } action: { y in
                        onRowPosition(session.id, y)
                    }
                }
                .sessionSidebarRowsUnderStickyHeader()
            } header: {
                Text(title).frame(maxWidth: .infinity, minHeight: 30)
                    .sessionSidebarStickyBackground()
            }
        }

        var body: some View {
            HStack(spacing: 0) {
                sidebar
                GeometryReader { geometry in
                    HStack(spacing: 0) {
                        ForEach(0..<3) { index in
                            DockPaneViewport(resizeLane: .init(index: index, count: 3)) {
                                GeometryReader { pane in
                                    ScrollView { MarkdownMessageView(markdown: replies[index]) }
                                        .onChange(of: pane.size.width, initial: true) { _, width in
                                            onChatWidth(index, width)
                                        }
                                }
                            }
                            .clipped()
                            .frame(width: geometry.size.width / 3)
                        }
                    }
                }
                .frame(height: preview.size.height)
            }
            .environment(\.dockHostResizing, preview.isResizing)
        }
    }

    @Test func dragMovesPaneBoundsAndUpdatesContentBeforeRelease() async throws {
        let preview = ResizePreview()
        let initial = preview.size
        var contentSizes: [CGSize] = []
        var viewportSizes: [CGSize] = []
        var rowPositions: [String: CGFloat] = [:]
        var chatWidths: [Int: CGFloat] = [:]
        let host = DockWindowHostingView(
            rootView: ResizePreviewShell(
                preview: preview, onContentSize: { contentSizes.append($0) },
                onViewportSize: { viewportSizes.append($0) },
                onRowPosition: { rowPositions[$0] = $1 }, onChatWidth: { chatWidths[$0] = $1 }))
        let window = makeWindow(containing: host, width: 1_480)
        defer { window.orderOut(nil) }
        for _ in 0..<3 { try await settle(window) }
        try #require(contentSizes.last == initial)
        try #require(viewportSizes.last == initial)
        try #require(chatWidths.count == 3)
        let initialChatWidths = chatWidths
        let scroll = try #require(Self.scrollViews(in: host).first)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 1_200))
        scroll.reflectScrolledClipView(scroll.contentView)
        // Let the lazy stack instantiate and measure that page before taking
        // the resize baseline. Its first estimate can adjust the clip origin.
        for _ in 0..<8 { try await settle(window) }
        let readingOffset = scroll.contentView.bounds.minY
        #expect(readingOffset > 0)
        let middle = initial.height / 2
        let anchor = try #require(rowPositions.min { abs($0.value - middle) < abs($1.value - middle) })
        try #require(abs(anchor.value - middle) < 40)

        contentSizes.removeAll()
        viewportSizes.removeAll()
        preview.isResizing = true
        let sizes = (1...8).map { CGSize(width: 500 + $0, height: 420) }
        for size in sizes {
            preview.size = size
            try await settle(window)
        }
        let deadline = Date().addingTimeInterval(2)
        func allChatsReflowed() -> Bool {
            chatWidths.allSatisfy { (index, width) in width < initialChatWidths[index, default: 0] }
        }
        while contentSizes.last != sizes.last || !allChatsReflowed(), Date() < deadline {
            try await settle(window)
        }
        #expect(viewportSizes == sizes)
        #expect(preview.isResizing)
        #expect(contentSizes.last == sizes.last)
        #expect(allChatsReflowed())
        #expect(Self.scrollViews(in: host).first === scroll)
        let resizedRow = try #require(rowPositions[anchor.key])
        #expect(abs(resizedRow - anchor.value) < 1, "The same session row must stay at the same viewport position")

        // Pointer-up can arrive between two ticks and must still land exactly.
        let released = CGSize(width: 508.5, height: 379)
        preview.size = released
        preview.isResizing = false
        for _ in 0..<3 { try await settle(window) }
        #expect(contentSizes.last == released)
        #expect(Self.scrollViews(in: host).first === scroll)
    }

    @Test func sidebarResizeClockStaysResponsiveInLowFrequencyWindows() {
        let start = Date(timeIntervalSinceReferenceDate: 90)
        let sidebar = DockPaneResizeSchedule(pace: .sidebar, paused: false)
        let rich = DockPaneResizeSchedule(pace: .richContent, paused: false)
        let sidebarTicks = Array(sidebar.entries(from: start, mode: .lowFrequency).prefix(4))
        let richTicks = Array(rich.entries(from: start, mode: .normal).prefix(2))
        #expect(sidebarTicks == Array(sidebar.entries(from: start, mode: .normal).prefix(4)))
        #expect(abs(sidebarTicks[1].timeIntervalSince(sidebarTicks[0]) - 1.0 / 120) < 0.000_001)
        #expect(sidebarTicks[2] == richTicks[1])
        #expect(
            Array(DockPaneResizeSchedule(pace: .sidebar, paused: true).entries(from: start, mode: .normal)) == [start])
    }

    @Test func innerDividerOnlyPacesItsTwoNeighbors() {
        for divider in 1...2 {
            let lanes = (0..<3).map { DockPaneResizeLane.column($0, count: 3, divider: divider) }
            #expect(lanes[divider - 1]?.index == 0)
            #expect(lanes[divider]?.index == 1)
            #expect(lanes.compactMap { $0?.count } == [2, 2])
            #expect(lanes[divider == 1 ? 2 : 0] == nil)
        }
        let outer = (0..<3).compactMap { DockPaneResizeLane.column($0, count: 3, divider: nil) }
        #expect(outer.map(\.index) == [0, 1, 2])
        #expect(outer.map(\.count) == [3, 3, 3])
        #expect(DockPaneResizeLane.column(0, count: 1, divider: nil) == nil)
    }

    @Test func threeChatPanesReflowOnSeparateTicksBeforeTheDividerIsReleased() {
        let start = Date(timeIntervalSinceReferenceDate: 90)
        let laneTicks = (0..<3).map { index in
            let schedule = DockPaneResizeSchedule(
                pace: .richContent, paused: false, lane: .init(index: index, count: 3))
            return Array(schedule.entries(from: start, mode: .normal).prefix(5)).map {
                Int(($0.timeIntervalSinceReferenceDate * 120).rounded())
            }
        }
        #expect(Set(laneTicks.flatMap { $0 }).count == 15)
        for ticks in laneTicks {
            #expect(ticks[1] - ticks[0] == 3)
        }

        var samples = Array(repeating: DockPaneLayoutSample(), count: 3)
        let first = CGSize(width: 500, height: 420)
        let dragged = CGSize(width: 528, height: 420)
        let released = CGSize(width: 534, height: 420)
        let idleTicks = laneTicks.map { Date(timeIntervalSinceReferenceDate: Double($0[1]) / 120) }
        let nextTicks = laneTicks.map { Date(timeIntervalSinceReferenceDate: Double($0[2]) / 120) }
        for index in samples.indices {
            #expect(samples[index].resolve(first, resizeTick: nil) == first)
            let firstTick = Date(timeIntervalSinceReferenceDate: Double(laneTicks[index][0]) / 120)
            #expect(samples[index].resolve(first, resizeTick: firstTick) == first)
            #expect(samples[index].resolve(first, resizeTick: idleTicks[index]) == first)
        }
        for index in samples.indices {
            #expect(samples[index].resolve(dragged, resizeTick: idleTicks[index]) == first)
        }
        for advanced in samples.indices {
            for index in samples.indices {
                let tick = index <= advanced ? nextTicks[index] : idleTicks[index]
                #expect(samples[index].resolve(dragged, resizeTick: tick) == (index <= advanced ? dragged : first))
            }
        }
        for index in samples.indices {
            #expect(samples[index].resolve(released, resizeTick: nil) == released)
        }
    }

    @Test func multiplePointerEventsUseOneContentSizePerResizeTick() {
        let first = CGSize(width: 500, height: 420)
        let pending = CGSize(width: 527, height: 422)
        let released = CGSize(width: 539, height: 398)
        let tick = Date(timeIntervalSinceReferenceDate: 100)
        var sample = DockPaneLayoutSample()
        #expect(sample.resolve(first, resizeTick: tick) == first)
        #expect(sample.resolve(pending, resizeTick: tick) == first)
        #expect(sample.resolve(pending, resizeTick: tick.addingTimeInterval(0.1)) == pending)
        #expect(sample.resolve(released, resizeTick: nil) == released)
    }

    @Test(arguments: [1, 12])
    func sidebarTracksEveryTickWhenPlacementFitsTheFrameBudget(step: Int) {
        var sample = DockPaneLayoutSample()
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let initial = CGSize(width: 500, height: 420)
        #expect(sample.resolve(initial, resizeTick: nil) == initial)
        #expect(sample.resolve(initial, resizeTick: start) == initial)

        var latest = initial
        for frame in 1...120 {
            latest.width = initial.width + CGFloat(frame * step)
            let tick = start.addingTimeInterval(Double(frame) / 120)
            #expect(sample.resolve(latest, resizeTick: tick) == latest)
            #expect(sample.acceptedNewSize)
            sample.recordPlacement(seconds: 0.003)
        }

        let pointerPaused = start.addingTimeInterval(1.05)
        #expect(sample.resolve(latest, resizeTick: pointerPaused) == latest)
        latest.width += 0.5
        #expect(sample.resolve(latest, resizeTick: nil) == latest)
    }

    @Test func expensivePanePlacementLeavesTimeForInputAndLandsOnRelease() {
        var sample = DockPaneLayoutSample()
        let tick = Date(timeIntervalSinceReferenceDate: 100)
        let first = CGSize(width: 500, height: 420)
        let next = CGSize(width: 560, height: 420)
        #expect(sample.resolve(first, resizeTick: tick) == first)
        sample.recordPlacement(seconds: 0.025)
        #expect(sample.resolve(next, resizeTick: tick.addingTimeInterval(0.02)) == first)
        #expect(sample.resolve(next, resizeTick: tick.addingTimeInterval(0.06)) == next)
        #expect(sample.resolve(first, resizeTick: nil) == first)
    }

    @MainActor
    private final class FeatureFeed: ObservableObject { @Published var revision = 0 }

    private struct ScopedWorkspace: View {
        let feed: FeatureFeed
        let onShell: () -> Void
        let onFeature: (Int) -> Void

        var body: some View {
            let _ = onShell()
            DockWorkspaceSplit(
                leading: ScrollView { Text("Conversation").frame(height: 1_200) },
                trailing: DockObservedPane(model: feed) { feature in
                    let _ = onFeature(feature.revision)
                    Text("Repository update \(feature.revision)")
                },
                minimumLeadingWidth: 300, minimumTrailingWidth: 360
            )
        }
    }

    @Test func featureRefreshUpdatesItsPaneWithoutReevaluatingTheShell() async throws {
        let feed = FeatureFeed()
        var shellEvaluations = 0
        var rendered = -1
        let host = DockWindowHostingView(
            rootView: ScopedWorkspace(
                feed: feed, onShell: { shellEvaluations += 1 }, onFeature: { rendered = $0 }))
        let window = makeWindow(containing: host)
        defer { window.orderOut(nil) }
        for _ in 0..<3 { try await settle(window) }
        try #require(rendered == 0)
        try #require(shellEvaluations > 0)
        let baseline = shellEvaluations
        feed.revision = 1
        for _ in 0..<3 { try await settle(window) }
        #expect(rendered == 1)
        #expect(shellEvaluations == baseline)
    }

    private struct CollapsingPane: View {
        @ObservedObject var toggle: Toggle
        var body: some View {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section {
                        if toggle.expanded {
                            ForEach(0..<40, id: \.self) { Text("Pinned \($0)").frame(height: 40) }
                        }
                    } header: {
                        Text("Pinned").frame(height: 30)
                    }
                    Section {
                        ForEach(0..<5, id: \.self) { Text("Recent \($0)").frame(height: 40) }
                    } header: {
                        Text("Recents").frame(height: 30)
                    }
                }
            }
        }
    }

    /// A section collapse resizes the scroll content; the pane must lay it out at the new size.
    @Test func collapsingASectionResizesThePanesScrollContent() async throws {
        let toggle = Toggle()
        let root = DockWindowHostingView(
            rootView: FullscreenPanelSplitView(leading: CollapsingPane(toggle: toggle), trailing: Text("Inspector")))
        let window = makeWindow(containing: root)
        defer { window.orderOut(nil) }
        for _ in 0..<3 { try await settle(window) }
        let scrollView = try #require(Self.scrollViews(in: root).first)
        let expandedHeight = try #require(scrollView.documentView).frame.height
        // As the header does: an animated toggle, then only AppKit's own display cycle.
        var roles: [String] = []
        DockHostLayoutTiming.layoutObserver = { roles.append($0) }
        defer { DockHostLayoutTiming.layoutObserver = nil }
        withAnimation(.easeInOut(duration: 0.2)) { toggle.expanded = false }
        try await Task.sleep(for: .milliseconds(600))
        let collapsedHeight = try #require(scrollView.documentView).frame.height
        #expect(collapsedHeight < expandedHeight - 1000, "expanded \(expandedHeight), collapsed \(collapsedHeight)")
        // Once the animation settles, the pane stops invalidating and re-laying itself out.
        roles.removeAll()
        try await Task.sleep(for: .milliseconds(300))
        #expect(roles.isEmpty, "pane kept re-laying out after the collapse: \(roles.count) passes")
    }

    private func makeWindow<Content: View>(
        containing root: DockWindowHostingView<Content>, width: CGFloat = 1_200
    ) -> NSWindow {
        let frame = NSRect(x: 0, y: 0, width: width, height: 800)
        root.sizingOptions = []
        root.safeAreaRegions = []
        root.frame = frame
        let window = NSWindow(
            contentRect: frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = root
        // Without a minimum AppKit can clamp the fixture to 1pt when no screen is available.
        window.contentMinSize = frame.size
        window.setContentSize(frame.size)
        window.orderFrontRegardless()
        return window
    }

    private func settle(_ window: NSWindow) async throws {
        window.layoutIfNeeded()
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(17))
    }

    private static func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
    }
}
