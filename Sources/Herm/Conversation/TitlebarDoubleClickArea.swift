import AppKit
import SwiftUI

/// Transparent titlebar strip: double-click follows the system title-bar preference (zoom by default), single-click drags it.
struct TitlebarDoubleClickArea: NSViewRepresentable {
    final class Strip: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                // Honor System Settings > Desktop & Dock > "Double-click a window's title bar to".
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize": window?.miniaturize(nil)
                case "None": break
                default: window?.zoom(nil)
                }
            } else {
                // Windows set `isMovable = false` so only this strip moves them; see `disableImplicitWindowDrag`.
                window?.performDrag(with: event)
            }
        }
    }

    /// SwiftUI puts focus-ring and key-view proxy views over every focusable control, and AppKit
    /// counts them as draggable titlebar, so pressing and dragging a toolbar icon moved the window.
    /// Turning off AppKit's implicit drag leaves the strip's `performDrag` as the only way to move it.
    @MainActor static func disableImplicitWindowDrag(_ window: NSWindow) {
        window.isMovable = false
    }

    func makeNSView(context: Context) -> Strip { Strip() }
    func updateNSView(_ view: Strip, context: Context) {}
}
