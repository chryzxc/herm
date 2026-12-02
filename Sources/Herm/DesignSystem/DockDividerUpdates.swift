import AppKit
import QuartzCore

/// Pointer events can outpace the display. Keep the newest width without publishing
/// geometry on each event, and flush the authoritative pointer position on mouse-up.
@MainActor
final class DockDividerUpdates {
    private var pending: (() -> Void)?
    private var displayLink: CADisplayLink?

    func submit(in window: NSWindow? = NSApp.currentEvent?.window, _ update: @escaping () -> Void) {
        guard let window else {
            cancel()
            update()
            return
        }
        pending = update
        if displayLink == nil {
            let target = Target()
            target.owner = self
            let link = window.displayLink(target: target, selector: #selector(Target.frame(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
        displayLink?.isPaused = false
    }

    func deliver() {
        displayLink?.isPaused = true
        let update = pending
        pending = nil
        update?()
    }

    func cancel() {
        displayLink?.invalidate()
        displayLink = nil
        pending = nil
    }

    @MainActor
    private final class Target: NSObject {
        weak var owner: DockDividerUpdates?

        @objc func frame(_ link: CADisplayLink) {
            guard let owner else {
                link.invalidate()
                return
            }
            owner.deliver()
        }
    }
}
