import AppKit
import SwiftUI
import Testing

@testable import Herm

@MainActor
@Suite(.serialized)
struct DockMotionTimelineTests {
    @Test func mountedAgentsOutsideTheScrollViewportDoNotSubscribe() async throws {
        guard #available(macOS 15.0, *) else { return }
        _ = try await measure(
            ScrollView {
                VStack {
                    DockMotionTimeline(rate: 6) { Face(date: $0.date) }.modifier(AgentRowMotion())
                    Color.clear.frame(height: 600)
                    DockMotionTimeline(rate: 8) { Face(date: $0.date) }.modifier(AgentRowMotion())
                }
            }, resetting: Counter()
        ) {
            #expect(DockMotionClock.shared.activeRates.contains(6))
            #expect(!DockMotionClock.shared.activeRates.contains(8))
        }
    }

    /// The test process counts as hidden, so its clock drops to 1 Hz. The on-screen
    /// measurement is in docs/chat-performance.md.
    @Test func motionLaysTheWindowOutOncePerTickNotOncePerDisplayFrame() async throws {
        let ticks = Counter()
        let layouts = try await measure(
            VStack {
                ForEach(0..<5, id: \.self) { index in
                    DockMotionTimeline(rate: 15) { context in
                        Face(date: context.date)
                            .onChange(of: context.date) { if index == 0 { ticks.count += 1 } }
                    }
                }
            }, resetting: ticks)
        #expect((1...17).contains(ticks.count), "clock ran at \(ticks.count) Hz")
        #expect(layouts <= ticks.count * 2 + 2, "\(layouts) layouts for \(ticks.count) ticks")
    }

    @Test func clockStopsWithItsLastVisibleView() async throws {
        let ticks = Counter()
        // Rates no other view uses, so parallel suites can't hold these timers.
        for view in [
            AnyView(DockMotionTimeline(rate: 7, paused: true) { Face(date: $0.date) }),
            AnyView(DockMotionTimeline(rate: 7) { Face(date: $0.date) }.environment(\.dockHostVisible, false)),
        ] {
            _ = try await measure(view, resetting: ticks) {
                #expect(!DockMotionClock.shared.activeRates.contains(7))
            }
        }
        _ = try await measure(DockMotionTimeline(rate: 9) { Face(date: $0.date) }, resetting: ticks) {
            #expect(DockMotionClock.shared.activeRates.contains(9))
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(!DockMotionClock.shared.activeRates.contains(9))
    }

    /// A `TimelineView` in either label takes this from about 15 layouts to about 40.
    @Test func elapsedLabelsAddNoLayoutPerOtherChange() async throws {
        let layouts = try await measure(
            VStack {
                Ticker()
                ResponseDurationLabel(startedAt: .now, finishedDuration: nil)
                ConversationRoughElapsedTime(since: .now) { Text($0) }
            }, resetting: Counter())
        #expect(layouts <= 25, "\(layouts) layouts for 15 changes")
    }

    /// Layout passes of the hosting view in one second.
    private func measure(
        _ view: some View, resetting ticks: Counter, whileVisible check: () -> Void = {}
    ) async throws -> Int {
        let host = CountingHost(rootView: AnyView(view))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 160, height: 240), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer {
            window.contentView = nil
            window.close()
        }
        try await Task.sleep(for: .milliseconds(500))
        (host.layouts, ticks.count) = (0, 0)
        try await Task.sleep(for: .seconds(1))
        check()
        return host.layouts
    }
}

@MainActor private final class Counter { var count = 0 }

private struct Ticker: View {
    @State private var count = 0
    var body: some View {
        Text("\(count)").task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(66))
                count += 1
            }
        }
    }
}

private struct Face: View {
    let date: Date
    var body: some View {
        Canvas { context, size in
            let x = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * size.width
            context.fill(Path(ellipseIn: CGRect(x: x, y: 0, width: 8, height: 8)), with: .color(.red))
        }
        .frame(width: 30, height: 30)
    }
}

private final class CountingHost: NSHostingView<AnyView> {
    var layouts = 0
    override func layout() {
        layouts += 1
        super.layout()
    }
}
