import AppKit
import Combine
import SwiftTerm
import SwiftUI

extension TerminalView: WorkspaceTerminalResponder {}

/// Each shell retains its screen and scrollback when switching tabs.
@MainActor
final class SessionTerminalEmulator: NSObject, @preconcurrency TerminalViewDelegate {
    let view: ContextTerminalView
    private weak var session: LocalTerminalSession?

    init(session: LocalTerminalSession) {
        self.session = session
        view = ContextTerminalView(
            frame: .zero, font: .monospacedSystemFont(ofSize: 12, weight: .regular),
            options: TerminalOptions(scrollback: LocalTerminalSession.maxOutputLines))
        super.init()
        view.terminalDelegate = self
        view.setAccessibilityLabel("Terminal. Type commands at the shell prompt.")
        view.setAccessibilityIdentifier(WorkflowAccessibilityIdentifier.terminalOutput)
    }

    func reset() { view.receiveOutput(Array("\u{1b}c".utf8)[...]) }
    func send(source: TerminalView, data: ArraySlice<UInt8>) { session?.sendInput(data) }
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        session?.resize(columns: newCols, rows: newRows)
    }
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        view.showLinkMenu(link)
    }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

struct SessionTerminalCanvas: NSViewRepresentable {
    final class Coordinator {
        var openLink: ((URL) -> Void)?
        var onAttach: ((TerminalSelection) -> Void)?
        var directory: String?
    }

    @Environment(\.dockWorkspaceScale) private var workspaceScale
    @Environment(\.dockHostVisible) private var hostVisible
    let terminalView: ContextTerminalView
    let conversation: DockModel?
    let sessionOwner: String?
    let directory: String?
    var openLink: ((URL) -> Void)? = nil
    var remoteSession = false

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> ContextTerminalView {
        let view = terminalView
        view.presentationOwner = ObjectIdentifier(context.coordinator)
        view.requestsInitialFocus = true
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: ContextTerminalView, context: Context) {
        let owner = ObjectIdentifier(context.coordinator)
        guard view.presentationOwner == owner else { return }
        let actions = context.coordinator
        view.remoteSession = remoteSession
        view.actions = nil
        if hostVisible, let conversation, let sessionOwner,
            WorkspaceIdentity.terminalSession(conversation) == sessionOwner
        {
            actions.openLink = openLink
            actions.directory = directory
            actions.onAttach = { [weak conversation] selection in
                guard let conversation, WorkspaceIdentity.terminalSession(conversation) == sessionOwner else { return }
                var chip = ChatContext(id: UUID().uuidString, title: selection.title, body: selection.body)
                chip.kind = .terminal
                conversation.attachChatContext(chip)
            }
            view.actions = actions
        }
        applyTheme(view)
        view.presentsOutput = hostVisible
        if hostVisible, view.requestsInitialFocus {
            DispatchQueue.main.async { [weak view] in
                guard let view, view.presentationOwner == owner, view.requestsInitialFocus,
                    view.presentsOutput, let window = view.window
                else { return }
                view.requestsInitialFocus = false
                window.makeFirstResponder(view)
            }
        }
    }

    static func dismantleNSView(_ view: ContextTerminalView, coordinator: Coordinator) {
        // A retained emulator may already be mounted by a new representable.
        guard view.presentationOwner == ObjectIdentifier(coordinator) else { return }
        view.presentationOwner = nil
        view.presentsOutput = false
        view.actions = nil
        view.requestsInitialFocus = false
    }

    private func applyTheme(_ view: ContextTerminalView) {
        let font = NSFont.monospacedSystemFont(
            ofSize: DockTypography.size(.code, scale: workspaceScale), weight: .regular)
        if view.font != font { view.font = font }
        guard view.paletteRevision != DockThemeRuntime.revision else { return }
        view.paletteRevision = DockThemeRuntime.revision
        view.nativeBackgroundColor = NSColor(Color.dockCanvas)
        view.nativeForegroundColor = NSColor(Color.dockPrimaryText)
        view.caretColor = NSColor(Color.dockAccent)
        view.caretTextColor = NSColor(Color.dockOnAccentText)
        view.selectedTextBackgroundColor = NSColor(Color.dockAccentMuted)
        view.selectedTextForegroundColor = NSColor(Color.dockPrimaryText)
        // Keep ANSI meanings; explicit RGB output remains owned by the terminal program.
        let normal: [SwiftUI.Color] = [
            .dockSecondaryText, .dockDestructive, .dockSuccess,
            DockAccentColor.amber.color, .dockInfo, .dockMerged, DockAccentColor.cyan.color, .dockPrimaryText,
        ]
        let colors = (normal + normal).map { color -> SwiftTerm.Color in
            let rgb = NSColor(color).usingColorSpace(.sRGB) ?? .gray
            return SwiftTerm.Color(
                red: UInt16(rgb.redComponent * 65535),
                green: UInt16(rgb.greenComponent * 65535), blue: UInt16(rgb.blueComponent * 65535))
        }
        view.installColors(colors)
    }
}

final class ContextTerminalView: TerminalView {
    let reviewChanges = PassthroughSubject<Void, Never>()
    var reviewingOutput = false
    var paletteRevision: Int?
    weak var actions: SessionTerminalCanvas.Coordinator?
    var presentationOwner: ObjectIdentifier?
    var requestsInitialFocus = false
    var remoteSession = false

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, !getTerminal().isCurrentBufferAlternate,
            event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command
        else { return super.performKeyEquivalent(with: event) }
        switch event.keyCode {
        case 115: scroll(toPosition: 0)
        case 119: scroll(toPosition: 1)
        case 116: scrollUp(lines: max(1, getTerminal().rows - 1))
        case 121: scrollDown(lines: max(1, getTerminal().rows - 1))
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
    private var hasPendingDisplay = false
    var presentsOutput = false {
        didSet {
            guard presentsOutput, !oldValue, hasPendingDisplay else { return }
            hasPendingDisplay = false
            super.bufferActivated(source: getTerminal())
            feed(byteArray: [])
        }
    }

    func receiveOutput(_ bytes: ArraySlice<UInt8>) {
        if reviewingOutput { reviewChanges.send() }
        if presentsOutput {
            feed(byteArray: bytes)
        } else {
            // Keep the ANSI parser and scrollback live while deferring the AppKit refresh.
            getTerminal().feed(buffer: bytes)
            hasPendingDisplay = true
        }
    }

    override func scrolled(source: Terminal, yDisp: Int) {
        if presentsOutput { super.scrolled(source: source, yDisp: yDisp) }
    }

    override func bufferActivated(source: Terminal) {
        if presentsOutput { super.bufferActivated(source: source) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let text = selection.getSelectedText()
        if let actions, let attach = actions.onAttach,
            let excerpt = TerminalSelection(
                text, start: selection.start.row + 1, end: selection.end.row + 1, directory: actions.directory)
        {
            addItem(
                "Attach to chat", to: menu, icon: .paperclip,
                help: "Add the selection to your draft without sending it."
            ) {
                [weak self, weak actions] in
                guard let actions, self?.actions === actions else { return }
                attach(excerpt)
            }
            if let url = TerminalSelection.webURL(text) { addOpenInHerm(url, to: menu) }
        }
        addItem(
            "Copy terminal context (up to 80 rows)", to: menu, icon: .copy,
            help: "Copy recent terminal output to the clipboard."
        ) { [weak self] in self?.copyContext() }
        return menu
    }

    func showLinkMenu(_ link: String) {
        guard presentsOutput, let url = TerminalSelection.webURL(link) else { return }
        let menu = NSMenu()
        if let host = url.host {
            menu.addItem(withTitle: host, action: nil, keyEquivalent: "").isEnabled = false
        }
        if remoteSession && InspectorAddress.isLocal(url.host ?? "") {
            menu.addItem(withTitle: "This address belongs to the remote host", action: nil, keyEquivalent: "")
                .isEnabled = false
        } else {
            addOpenInHerm(url, to: menu)
            addItem(
                "Open in default browser", to: menu, icon: .arrowSquareOut, help: "Open this link outside Herm."
            ) { ExternalOpen.open(url) }
        }
        addItem("Copy link", to: menu, icon: .copy, help: "Copy the link without opening it.") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private func addOpenInHerm(_ url: URL, to menu: NSMenu) {
        guard !(remoteSession && InspectorAddress.isLocal(url.host ?? "")), let actions, let openLink = actions.openLink
        else { return }
        addItem("Open in Herm", to: menu, icon: .browser, help: "Open this link in the current chat’s Browser.") {
            [weak self, weak actions] in
            guard let actions, self?.actions === actions else { return }
            openLink(url)
        }
    }

    private func addItem(_ title: String, to menu: NSMenu, icon: Ph, help: String, perform: @escaping () -> Void) {
        let item = CodeMenuItem(title, handler: perform)
        item.image = icon.appKitMenuImage(color: .labelColor)
        item.image?.isTemplate = true
        item.toolTip = help
        menu.addItem(item)
    }

    @objc private func copyContext() {
        let terminal = getTerminal()
        let text = (max(0, terminal.rows - 80)..<terminal.rows).compactMap {
            terminal.getLine(row: $0)?.translateToString(trimRight: true)
        }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(String(text.suffix(16000)), forType: .string)
    }

}
