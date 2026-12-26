import AppKit
import SwiftUI

/// A regular, resizable window hosting the same workspace as the floating panel.
/// It exists for a secondary display: park it and it stays until closed, while
/// the notch keeps working on the main screen. The app only shows in the Dock
/// and Cmd-Tab while this window is open.
@MainActor
final class DockWindowController: NSObject, NSWindowDelegate {
    /// Reopen at launch if the window was open when the app last ran.
    static let wasOpenKey = "hermes.window.was-open"

    private let model: DockModel
    private let controlCenter: ControlCenterModel
    private let presentation = DockPanelPresentation()
    private var window: NSWindow?
    var onReturnToFloating: (() -> Void)?

    /// Window mode: true from `open()` until the user closes the window. Hiding
    /// via the shortcut or minimizing keeps it, so the floating panel stays away.
    private(set) var isOpen = false

    init(model: DockModel, controlCenter: ControlCenterModel) {
        self.model = model
        self.controlCenter = controlCenter
        presentation.isFullscreen = true  // the window always uses the full session navigation layout
    }

    func open() {
        let window = window ?? makeWindow()
        self.window = window
        let enteringWindowMode = !isOpen
        isOpen = true
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        // A global shortcut fires while another app is frontmost; cooperative
        // activation can be refused there, so take focus explicitly.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        model.markPopoverVisible()
        if enteringWindowMode { UserDefaults.standard.set(true, forKey: Self.wasOpenKey) }
    }

    /// The notch's task state, which the window's status bar counts too.
    func attachStatus(_ state: EdgeNotchState) {
        presentation.islandStatus = state
    }

    func showSettings() {
        open()
        presentation.settingsRequest &+= 1
    }

    func showGatewayPage(_ id: String, page: ControlTab) {
        open()
        presentation.gatewayPageRequest = .init(gatewayID: id, tab: page)
    }

    func showQuota() {
        open()
        presentation.quotaRequest &+= 1
    }

    func showNeedsYou() {
        open()
        presentation.needsYouVisit = UUID()
    }

    func showDeepLink(_ result: HermDeepLink.ParseResult, visit: UUID) {
        open()
        presentation.deepLinkRequest = .init(result: result, visit: visit)
    }

    func showKanban(_ task: KanbanTaskSummary) {
        controlCenter.revealKanbanTask(task)
        open()
        presentation.kanbanRequest &+= 1
    }

    /// Shortcut: hide when frontmost, otherwise bring it on top of other apps.
    func toggle() {
        if let window, window.isKeyWindow, NSApp.isActive {
            window.orderOut(nil)
            model.markPopoverHidden()
        } else {
            open()
        }
    }

    func windowWillClose(_ notification: Notification) {
        isOpen = false
        NSApp.setActivationPolicy(.accessory)
        model.markPopoverHidden()
        UserDefaults.standard.set(false, forKey: Self.wasOpenKey)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = "Herm"
        // Unified chrome: app background runs under the titlebar, like VS Code.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // An empty unified toolbar gives the native 52pt title row with the
        // traffic lights centered in it; the sidebar header and chat title fill that row.
        window.toolbar = NSToolbar(identifier: "HermDockWindowToolbar")
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        TitlebarDoubleClickArea.disableImplicitWindowDrag(window)
        window.backgroundColor = .clear
        window.minSize = NSSize(
            width: 900 * DockWorkspaceScale.window,
            height: 600 * DockWorkspaceScale.window)
        window.delegate = self
        let workspace = DockWindowHostingView(
            rootView: DockWindowWorkspace {
                DockPopover(
                    workspaceModel: model, panelPresentation: presentation, controlCenter: controlCenter,
                    botMode: model.botMode,
                    onClose: { [weak window] in window?.performClose(nil) },
                    onOpenSettings: { [weak self] in self?.showSettings() },
                    onFullscreenToggle: { [weak window] in window?.toggleFullScreen(nil) },
                    onOpenWindow: { [weak self, weak window] in
                        window?.close()
                        self?.onReturnToFloating?()
                    },
                    usesWindowChrome: true,
                    presentsStartup: !ScrollPerformanceFixture.isRequested
                )
            })
        workspace.sizingOptions = []
        workspace.safeAreaRegions = []
        // Herm lays out its own 52pt title row. A titlebar safe area would let
        // split and scroll views stretch up behind it and cover page headers.
        window.contentView = workspace
        if !window.setFrameUsingName("HermDockWindow") {
            // First launch: prefer a secondary display, since that is the point.
            let screen = NSScreen.screens.first { $0 != NSScreen.main } ?? NSScreen.main
            if let frame = screen?.visibleFrame {
                window.setFrame(frame.insetBy(dx: frame.width * 0.06, dy: frame.height * 0.06), display: false)
            }
        }
        window.setFrameAutosaveName("HermDockWindow")
        return window
    }
}
