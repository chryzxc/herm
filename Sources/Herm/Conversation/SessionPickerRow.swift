import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Rows sliding under a still pointer otherwise flip hover on every row they
/// pass, each building and tearing down its action buttons. Like Finder, hover
/// pauses while the list scrolls. Use scoped hit testing when headers must
/// remain interactive. `content` is stored so phase changes don't rebuild it.
/// Without it SwiftUI re-hit-tests every hover region on each scroll frame
/// (`EventBindingManager.enqueueHoverUpdateIfNeeded`), even with the pointer still.
struct HoverPausingScrollView<Content: View>: View {
    let content: Content
    private let usesAppKitScrollPhase: Bool
    private let pausesAllHitTesting: Bool
    private let pausesHitTestingWhileResizing: Bool
    @State private var isScrolling = false
    @Environment(\.dockHostResizing) private var isResizing

    init(
        usesAppKitScrollPhase: Bool = false, pausesAllHitTesting: Bool = true,
        pausesHitTestingWhileResizing: Bool = false, @ViewBuilder content: () -> Content
    ) {
        self.usesAppKitScrollPhase = usesAppKitScrollPhase
        self.pausesAllHitTesting = pausesAllHitTesting
        self.pausesHitTestingWhileResizing = pausesHitTestingWhileResizing
        self.content = content()
    }

    private var scrollContent: some View {
        let pausesHitTesting = isScrolling || (pausesHitTestingWhileResizing && isResizing)
        return
            content
            .environment(\.dockScrollIsInProgress, pausesHitTesting)
            .allowsHitTesting(!pausesAllHitTesting || !pausesHitTesting)
    }

    var body: some View {
        if #available(macOS 15, *), !usesAppKitScrollPhase {
            ScrollView { scrollContent }
                .onScrollPhaseChange { _, phase in isScrolling = phase.isScrolling }
        } else {
            ScrollView {
                scrollContent.background {
                    AppKitScrollPhaseObserver(onPhase: { isScrolling = $0 }).allowsHitTesting(false)
                }
            }
            .onDisappear { isScrolling = false }
        }
    }
}

extension EnvironmentValues {
    @Entry fileprivate var dockScrollIsInProgress = false
}

private struct DockPauseHitTestingWhileScrolling: ViewModifier {
    @Environment(\.dockScrollIsInProgress) private var isScrolling

    func body(content: Content) -> some View {
        content.allowsHitTesting(!isScrolling)
    }
}

extension View {
    func dockPauseHitTestingWhileScrolling() -> some View {
        modifier(DockPauseHitTestingWhileScrolling())
    }
}

struct AppKitScrollPhaseObserver: NSViewRepresentable {
    let onPhase: (Bool) -> Void
    final class Probe: NSView {
        var onPhase: ((Bool) -> Void)?
        private var tracking = false
        /// A mouse wheel posts no live-scroll notifications, so its discrete
        /// events count as one scroll until they pause.
        private var wheeling = false
        private var wheelMonitor: Any?
        private var wheelEnd: Task<Void, Never>?
        private weak var scroll: NSScrollView?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            bind()
        }
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            bind()
        }
        private func bind() {
            let next = window == nil ? nil : enclosingScrollView
            guard scroll !== next else { return }
            if let scroll {
                for name in [NSScrollView.willStartLiveScrollNotification, NSScrollView.didEndLiveScrollNotification] {
                    NotificationCenter.default.removeObserver(self, name: name, object: scroll)
                }
            }
            if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
            wheelMonitor = nil
            wheelEnd?.cancel()
            if tracking || wheeling {
                tracking = false
                wheeling = false
                Task { @MainActor [weak self] in
                    guard let self, !tracking, !wheeling else { return }
                    onPhase?(false)
                }
            }
            scroll = next
            guard let next else { return }
            wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                MainActor.assumeIsolated { self?.wheel(event) }
                return event
            }
            NotificationCenter.default.addObserver(
                self, selector: #selector(start), name: NSScrollView.willStartLiveScrollNotification, object: next)
            NotificationCenter.default.addObserver(
                self, selector: #selector(end), name: NSScrollView.didEndLiveScrollNotification, object: next)
        }
        private func wheel(_ event: NSEvent) {
            guard event.phase.isEmpty, event.momentumPhase.isEmpty, !tracking, let scroll, event.window === window,
                scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil))
            else { return }
            if !wheeling {
                wheeling = true
                onPhase?(true)
            }
            wheelEnd?.cancel()
            wheelEnd = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(180))
                guard let self, !Task.isCancelled, wheeling else { return }
                wheeling = false
                if !tracking { onPhase?(false) }
            }
        }
        @objc private func start(_ note: Notification) {
            tracking = true
            onPhase?(true)
        }
        @objc private func end(_ note: Notification) {
            tracking = false
            onPhase?(false)
        }
    }
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.onPhase = onPhase }
}

/// Sweeps an accent highlight across a working session's title. Static under
/// Reduce Motion; only working rows pay for the timeline.
struct WorkingTitleShimmer: ViewModifier {
    let isActive: Bool
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dockHostResizing) private var isResizing

    func body(content: Content) -> some View {
        if isActive && !reduceMotion && !isResizing {
            content.overlay {
                DockLayerMotion(kind: .sweep(period: 2.2, fraction: 0.4, clamp: 40...(.infinity)), color: color)
                    .mask(content)
                    .allowsHitTesting(false)
            }
        } else if isActive {
            content.foregroundStyle(color)
        } else {
            content
        }
    }
}
