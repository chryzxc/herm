import AppKit
import SwiftUI

protocol WorkspaceTerminalResponder: AnyObject {}

/// Window-local landmarks, also used when a picker outlives its source control.
struct WorkspaceRegion: NSViewRepresentable {
    enum Kind: String, CaseIterable {
        case rail = "Navigation"
        case list = "Chats"
        case content = "Workspace"
        case inspector = "Inspector"
    }

    let kind: Kind
    var visible = true
    var switchTabs: (() -> Void)?

    func makeNSView(context: Context) -> Landmark { Landmark() }

    func updateNSView(_ view: Landmark, context: Context) {
        view.region = self
        view.setAccessibilityLabel(kind.rawValue)
    }

    final class Landmark: NSView {
        static let mounted = NSHashTable<Landmark>.weakObjects()
        var region: WorkspaceRegion?
        override var acceptsFirstResponder: Bool { region?.visible == true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            Self.mounted.remove(self)
            if window != nil {
                setAccessibilityElement(true)
                setAccessibilityRole(.group)
                setAccessibilityRoleDescription("Pane heading")
                Self.mounted.add(self)
            }
        }

        var frameInWindow: NSRect { convert(visibleRect, to: nil) }

        func focus() {
            guard let name = region?.kind.rawValue, let window, window.makeFirstResponder(self) else { return }
            NSAccessibility.post(
                element: window, notification: .announcementRequested,
                userInfo: [.announcement: name, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
    }

    static func visible(in window: NSWindow) -> [Landmark] {
        Kind.allCases.compactMap { kind in
            Landmark.mounted.allObjects.first {
                $0.window === window && $0.region?.kind == kind && $0.region?.visible == true
                    && !$0.isHiddenOrHasHiddenAncestor && !$0.visibleRect.isEmpty
            }
        }
    }

    static func current(in window: NSWindow) -> Landmark? {
        if let landmark = window.firstResponder as? Landmark { return landmark }
        guard let view = window.firstResponder as? NSView else { return nil }
        let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        return visible(in: window).reversed().first { $0.frameInWindow.contains(point) }
    }

    static func acceptsCommands(in window: NSWindow) -> Bool {
        guard window.isKeyWindow, NSApp.modalWindow == nil, window.sheetParent == nil, window.attachedSheet == nil,
            (window.firstResponder as? NSTextInputClient)?.hasMarkedText() != true
        else { return false }
        var responder = window.firstResponder
        while let next = responder {
            if next is WorkspaceTerminalResponder { return false }
            responder = next.nextResponder
        }
        return true
    }

    static func cycle(_ delta: Int) {
        guard let window = NSApp.keyWindow, acceptsCommands(in: window) else { return }
        let regions = visible(in: window)
        guard !regions.isEmpty else { return }
        let index = current(in: window).flatMap { regions.firstIndex(of: $0) } ?? (delta > 0 ? -1 : 0)
        regions[(index + delta + regions.count) % regions.count].focus()
    }

    static func switchTabs() {
        guard let window = NSApp.keyWindow, acceptsCommands(in: window) else { return }
        visible(in: window).first { $0.region?.kind == .inspector }?.region?.switchTabs?()
    }
}

@MainActor
final class WorkspaceFocusReturn {
    private weak var window: NSWindow?
    private weak var view: NSView?

    private var selection: NSRange?
    private var kind: WorkspaceRegion.Kind?

    func capture() {
        guard let window = NSApp.keyWindow else { return }
        self.window = window
        view = window.firstResponder as? NSView
        let editor = view as? NSTextView
        if editor?.isFieldEditor == true { view = editor?.delegate as? NSView }
        selection = editor?.selectedRange()
        kind = WorkspaceRegion.current(in: window)?.region?.kind
    }

    func restore() {
        DispatchQueue.main.async { [self] in
            guard let window, window.isKeyWindow, window.attachedSheet == nil else { return }
            if let source = view, source.window === window, !source.isHiddenOrHasHiddenAncestor,
                !source.visibleRect.isEmpty,
                window.makeFirstResponder(source)
            {
                if let selection, let editor = window.firstResponder as? NSTextView,
                    NSMaxRange(selection) <= editor.string.utf16.count
                {
                    editor.setSelectedRange(selection)
                }
            } else {
                let regions = WorkspaceRegion.visible(in: window)
                let fallback = regions.first { $0.region?.kind == .content } ?? regions.first
                (regions.first { $0.region?.kind == kind } ?? fallback)?.focus()
            }
        }
    }
}
