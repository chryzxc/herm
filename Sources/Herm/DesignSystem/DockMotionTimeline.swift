import AppKit
import SwiftUI

extension EnvironmentValues {
    @Entry var motionRecordingHost: DockMotionRecordingHost?
}

final class DockMotionRecordingHost: Sendable {
    let name: String
    init(_ name: String) { self.name = name }
}

/// Not nested: closures can only infer a context type that does not depend on their own content.
struct DockMotionContext { let date: Date }

/// Decorative motion, and labels that count seconds. Use this instead of `TimelineView`.
///
/// A `TimelineView` ticking at 4 Hz or more makes its hosting view lay out on every
/// display refresh, whatever its rate: one 15 fps Bot face kept the whole window at
/// 120 layouts a second, idle or scrolling. A 1 Hz one adds a layout after every other
/// change in its window. Plain state invalidates once per tick.
struct DockMotionTimeline<Content: View>: View {
    private let rate: Int
    private let paused: Bool
    private let content: (DockMotionContext) -> Content
    @Environment(\.dockHostVisible) private var hostVisible
    @Environment(\.motionRecordingHost) private var recordingHost
    @ObservedObject private var power = DockMotionPower.shared
    @State private var date = Date.now

    init(rate: Int = 30, paused: Bool = false, @ViewBuilder content: @escaping (DockMotionContext) -> Content) {
        self.rate = rate
        self.paused = paused
        self.content = content
    }

    var body: some View {
        let cadence = paused || !hostVisible ? 0 : power.rate(for: rate)
        content(DockMotionContext(date: date))
            .task(id: cadence) {
                guard cadence > 0 else { return }
                // A resumed timeline must not show the instant it stopped at until the first tick.
                date = .now
                await DockMotionClock.shared.run(rate: cadence) { tick in
                    if HermPerformanceRecorder.active, let recordingHost {
                        HermPerformanceRecorder.markScoped(recordingHost.name, owner: recordingHost)
                    }
                    date = tick
                }
            }
    }
}

/// One display link per rate, so every animated view changes in the same pass. Runs
/// only while something subscribes. A `Timer` here skipped a third of its ticks: macOS
/// delivers timers late to a process that is not in front.
@MainActor
final class DockMotionClock: NSObject {
    static let shared = DockMotionClock()
    private var subscribers: [Int: [UUID: (Date) -> Void]] = [:]
    private var links: [Int: CADisplayLink] = [:]

    var activeRates: Set<Int> { Set(links.keys) }

    private override init() {
        super.init()
        // A link dies with its display.
        NotificationCenter.default.addObserver(
            self, selector: #selector(restart), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    /// Ticks until the calling task is cancelled.
    func run(rate: Int, tick: @escaping (Date) -> Void) async {
        guard !Task.isCancelled else { return }
        let id = UUID()
        subscribers[rate, default: [:]][id] = tick
        if links[rate] == nil { start(rate) }
        defer {
            subscribers[rate]?[id] = nil
            if subscribers[rate]?.isEmpty != false {
                subscribers[rate] = nil
                links.removeValue(forKey: rate)?.invalidate()
            }
        }
        // Returns only on cancellation.
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3_600)) }
    }

    private func start(_ rate: Int) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let link = screen.displayLink(target: self, selector: #selector(fire))
        let rateHz = Float(rate)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: rateHz, maximum: rateHz, preferred: rateHz)
        links[rate] = link
        // Common modes: visible status motion keeps running while a list scrolls.
        link.add(to: .main, forMode: .common)
    }

    @objc private func restart() {
        for link in links.values { link.invalidate() }
        links = [:]
        for rate in subscribers.keys { start(rate) }
    }

    @objc private func fire(_ link: CADisplayLink) {
        guard let rate = links.first(where: { $0.value === link })?.key else { return }
        HermPerformanceRecorder.mark("motionTick@\(rate)Hz")
        // Hidden windows drop to 1 Hz: this tick still lands, the next one waits.
        let hold = DockMotionBudgetMonitor.shared.budget.hold
        if hold > 0 {
            link.isPaused = true
            Task {
                try? await Task.sleep(for: .seconds(hold))
                link.isPaused = false
            }
        }
        // The shared tick grid, so clocks of different rates agree on the instant.
        let now = Date().timeIntervalSinceReferenceDate
        let date = Date(timeIntervalSinceReferenceDate: (now * Double(rate)).rounded() / Double(rate))
        for tick in Array(subscribers[rate, default: [:]].values) { tick(date) }
    }
}
