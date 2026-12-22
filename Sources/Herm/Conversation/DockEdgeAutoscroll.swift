import AppKit
import SwiftUI

/// Keeps a reorder list moving while the pointer stays near or beyond its leading or trailing edge.
enum DockEdgeAutoscroll {
    /// How close to a viewport edge a held pointer must stay to keep scrolling.
    static let band: CGFloat = 28
    /// Furthest one step may scroll, so a held pointer cannot skip a row.
    static let step: CGFloat = 10

    enum Direction: Equatable {
        case towardStart
        case towardEnd
    }

    /// The scroll a pointer asks for, or nil beside the viewport or between the bands.
    /// A viewport too short for two bands never scrolls on its own.
    static func direction(pointer: CGPoint, viewport: CGRect, axis: Axis = .vertical) -> Direction? {
        if axis == .horizontal {
            guard viewport.width > band * 2, pointer.y >= viewport.minY, pointer.y < viewport.maxY
            else { return nil }
            if pointer.x < viewport.minX + band { return .towardStart }
            if pointer.x > viewport.maxX - band { return .towardEnd }
            return nil
        }
        guard viewport.height > band * 2, pointer.x >= viewport.minX, pointer.x < viewport.maxX
        else { return nil }
        if pointer.y < viewport.minY + band { return .towardStart }
        if pointer.y > viewport.maxY - band { return .towardEnd }
        return nil
    }

    /// Scroll one step within AppKit's clip limits and return the actual origin change.
    @MainActor
    static func scrollStep(in scrollView: NSScrollView, toward direction: Direction, axis: Axis = .vertical) -> CGFloat
    {
        guard scrollView.documentView != nil else { return 0 }
        let clip = scrollView.contentView
        let before = clip.bounds
        // Only an unflipped vertical clip advances toward smaller coordinates.
        let horizontal = axis == .horizontal
        let sign: CGFloat = (horizontal || clip.isFlipped) == (direction == .towardStart) ? -1 : 1
        let proposed = before.offsetBy(dx: horizontal ? sign * step : 0, dy: horizontal ? 0 : sign * step)
        let next = clip.constrainBoundsRect(proposed)
        let origin = NSPoint(x: horizontal ? next.minX : before.minX, y: horizontal ? before.minY : next.minY)
        guard origin != before.origin else { return 0 }
        clip.scroll(to: origin)
        let delta = horizontal ? clip.bounds.minX - before.minX : clip.bounds.minY - before.minY
        if delta != 0 { scrollView.reflectScrolledClipView(clip) }
        return delta
    }

    /// A clip-space point measured from the visible top-left, so the start band is the top
    /// whether or not the clip is flipped.
    static func topLeft(_ point: CGPoint, in bounds: CGRect, isFlipped: Bool) -> CGPoint {
        CGPoint(x: point.x - bounds.minX, y: isFlipped ? point.y - bounds.minY : bounds.maxY - point.y)
    }

    /// Content travel in row coordinates since `startOrigin`; negative goes toward the start.
    static func travel(from startOrigin: CGFloat, to origin: CGFloat, isFlipped: Bool) -> CGFloat {
        (origin - startOrigin) * (isFlipped ? 1 : -1)
    }
}

/// The clip a dragged reorder list scrolls, held weakly so a dismissed popover releases it.
@MainActor
final class DockScrollTarget {
    private(set) weak var scrollView: NSScrollView?
    private(set) var attachment = UUID()
    private weak var owner: NSView?

    /// A replacement probe in the same clip takes ownership without interrupting the drag.
    @discardableResult
    func attach(_ scrollView: NSScrollView, from probe: NSView) -> Bool {
        let replaced = self.scrollView != nil && self.scrollView !== scrollView
        if self.scrollView !== scrollView { attachment = UUID() }
        self.scrollView = scrollView
        owner = probe
        return replaced
    }

    func detach(from probe: NSView) -> Bool {
        guard owner === probe else { return false }
        owner = nil
        scrollView = nil
        attachment = UUID()
        return true
    }
}

/// Binds the nearest enclosing `NSScrollView` from inside its document, so a list scrolls
/// itself rather than a scroll view found elsewhere in the window.
@MainActor
struct DockScrollViewProbe: NSViewRepresentable {
    let target: DockScrollTarget
    let onAttach: @MainActor () -> Void
    let onDetach: @MainActor () -> Void

    func makeNSView(context: Context) -> Probe { Probe(target: target, onAttach: onAttach, onDetach: onDetach) }
    func updateNSView(_ nsView: Probe, context: Context) {
        nsView.onAttach = onAttach
        nsView.onDetach = onDetach
    }
    static func dismantleNSView(_ nsView: Probe, coordinator: ()) { nsView.dismantle() }

    final class Probe: NSView {
        let target: DockScrollTarget
        var onAttach: @MainActor () -> Void
        var onDetach: @MainActor () -> Void
        private var isDismantled = false

        init(
            target: DockScrollTarget, onAttach: @escaping @MainActor () -> Void,
            onDetach: @escaping @MainActor () -> Void
        ) {
            self.target = target
            self.onAttach = onAttach
            self.onDetach = onDetach
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            bind()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            bind()
        }

        private func bind() {
            guard !isDismantled else { return }
            if window != nil, let scrollView = enclosingScrollView {
                let wasUnbound = target.scrollView == nil
                if target.attach(scrollView, from: self) {
                    onDetach()
                } else if wasUnbound {
                    onAttach()
                }
            } else if target.detach(from: self) {
                onDetach()
            }
        }

        func dismantle() {
            isDismantled = true
            if target.detach(from: self) { onDetach() }
            onAttach = {}
            onDetach = {}
        }
    }
}

/// Edge autoscroll for every system drag (`.draggable`, `onDrop`) Herm starts: SwiftUI scroll views
/// never scroll on their own while a drag session holds the pointer near their edge.
/// The innermost scroll view under the pointer that can still move along an edge scrolls one step per tick.
@MainActor
final class DockDragAutoscroller {
    static let shared = DockDragAutoscroller()
    private var monitor: Any?
    private var timer: Timer?
    private var dragChangeCount = 0

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged]) { [weak self] event in
            self?.handle(event)
            return event
        }
    }

    private func handle(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            dragChangeCount = NSPasteboard(name: .drag).changeCount
            return
        }
        guard timer == nil else { return }
        // Common modes keep the timer firing inside the drag session's tracking loop.
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
            MainActor.assumeIsolated { DockDragAutoscroller.shared.tick() }
        }
        timer.tolerance = 0.005
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard NSEvent.pressedMouseButtons & 1 != 0 else {
            timer?.invalidate()
            timer = nil
            return
        }
        // Only a real drag session writes the drag pasteboard; a gesture-driven reorder scrolls itself.
        guard NSPasteboard(name: .drag).changeCount != dragChangeCount else { return }
        let screenPoint = NSEvent.mouseLocation
        guard let window = Self.window(at: screenPoint), let content = window.contentView else { return }
        let windowPoint = window.convertPoint(fromScreen: screenPoint)
        var view = content.hitTest(windowPoint)
        while let scrollView = view as? NSScrollView ?? view?.enclosingScrollView {
            let clip = scrollView.contentView
            let bounds = clip.bounds
            let pointer = DockEdgeAutoscroll.topLeft(
                clip.convert(windowPoint, from: nil), in: bounds, isFlipped: clip.isFlipped)
            let viewport = CGRect(origin: .zero, size: bounds.size)
            for axis in [Axis.vertical, .horizontal] {
                guard let direction = DockEdgeAutoscroll.direction(pointer: pointer, viewport: viewport, axis: axis)
                else { continue }
                if DockEdgeAutoscroll.scrollStep(in: scrollView, toward: direction, axis: axis) != 0 { return }
            }
            view = scrollView.superview
        }
    }

    /// The frontmost Herm window under the pointer; menu-bar panels are not in `orderedWindows`.
    private static func window(at point: NSPoint) -> NSWindow? {
        let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
        if let window = NSApp.window(withWindowNumber: number), window.isVisible { return window }
        let candidates = NSApp.windows.filter { $0.isVisible && $0.frame.contains(point) }
        return candidates.first(where: \.isKeyWindow) ?? candidates.max { $0.level.rawValue < $1.level.rawValue }
    }
}
