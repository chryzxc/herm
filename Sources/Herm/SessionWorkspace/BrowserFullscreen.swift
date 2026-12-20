import SwiftUI

/// Only the presentation moves. Both hosts use the tab's existing page controller.
@MainActor
final class BrowserFullscreen: NSObject, ObservableObject, NSWindowDelegate {
    @Published private(set) var isPresented = false
    private var window: NSWindow?

    func present<Content: View>(@ViewBuilder content: (@escaping () -> Void) -> Content) {
        guard window == nil else { return }
        let screen = NSApp.keyWindow?.screen ?? NSScreen.main
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false, screen: screen)
        self.window = window
        window.title = "Herm Browser"
        window.sharingType = NSApp.keyWindow?.sharingType ?? .readOnly
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
        window.delegate = self
        window.center()
        isPresented = true
        window.contentView = NSHostingView(rootView: content { [weak self] in self?.close() })
        window.makeKeyAndOrderFront(nil)
        window.toggleFullScreen(nil)
    }

    func close() {
        window?.close()
    }

    func windowDidExitFullScreen(_ notification: Notification) { close() }
    func windowDidFailToEnterFullScreen(_ window: NSWindow) { close() }

    func windowWillClose(_ notification: Notification) {
        window?.delegate = nil
        window = nil
        isPresented = false
    }
}
