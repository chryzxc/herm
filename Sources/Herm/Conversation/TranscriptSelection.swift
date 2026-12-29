import AppKit
import SwiftUI

struct TranscriptSelectionToolbar: View {
    let excerpt: String
    let quote: (() -> Void)?
    let dismiss: () -> Void

    var body: some View {
        DockFloatingToolbar {
            if let quote {
                Button("Quote", icon: .quotes, action: quote)
                    .buttonStyle(.dockSecondary)
                    .accessibilityLabel("Quote selection in chat")
                    .help("Quote selection in chat (⌘⇧Return)")
                DockToolDivider()
            }
            DockCopyButton(excerpt, accessibilityLabel: "Copy selection", presentation: .toolbarIcon)
            DockIconButton(icon: .x, label: "Dismiss selection tools", size: 24, action: dismiss)
        }
        .fixedSize()
    }
}

/// One observer per transcript, never one per message. The overlay lives outside
/// the document so it cannot change line wrapping, measured height or scroll anchors.
@MainActor
final class TranscriptSelection: NSObject {
    private weak var clip: NSClipView?
    private var overlay: NSView?
    private var monitor: Any?
    private var pending: Task<Void, Never>?

    static func excerpt(_ text: String, range: NSRange) -> String? {
        guard range.length > 0, let indices = Range(range, in: text) else { return nil }
        let value = String(text[indices])
        return value.contains(where: { !$0.isWhitespace }) ? value : nil
    }

    func attach(to clip: NSClipView) {
        detach()
        self.clip = clip
        NotificationCenter.default.addObserver(
            self, selector: #selector(changed(_:)), name: NSTextView.didChangeSelectionNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowResigned(_:)), name: NSWindow.didResignKeyNotification, object: clip.window)
    }

    func detach() {
        NotificationCenter.default.removeObserver(self)
        hide()
        clip = nil
    }

    @objc private func windowResigned(_ notification: Notification) { hide() }

    func hide() {
        pending?.cancel()
        pending = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        overlay?.removeFromSuperview()
        overlay = nil
    }

    @objc private func changed(_ notification: Notification) {
        guard let text = notification.object as? NativeMarkdownTextSectionView, let clip,
            text.isDescendant(of: clip)
        else { return }
        hide()
        guard text.selectedRanges.count == 1, text.selectedRange().length > 0 else { return }
        pending = Task { @MainActor [weak self, weak text] in
            repeat {
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            } while NSEvent.pressedMouseButtons != 0
            if let text { self?.show(text) }
        }
    }

    private func show(_ text: NativeMarkdownTextSectionView) {
        guard let clip, let scroll = clip.enclosingScrollView, let window = text.window,
            window.isKeyWindow, window.firstResponder === text, text.isDescendant(of: clip),
            !text.isHiddenOrHasHiddenAncestor, let host = text.ancestorMarkdownDocument,
            let messageID = host.quoteMessageID, let target = host.quoteSelection,
            let excerpt = Self.excerpt(text.string, range: text.selectedRange())
        else { return }
        let selected = text.selectedRange()
        let anchor = text.firstRect(forCharacterRange: selected, actualRange: nil)
        let line = scroll.convert(window.convertFromScreen(anchor), from: nil)
        let viewport = scroll.convert(clip.bounds, from: clip).insetBy(dx: 5, dy: 5)
        guard line.intersects(viewport) else { return }
        let quote: (() -> Void)?
        if let source = target.source, target.sessionID != nil, source.snapshot.context.actionsReady,
            source.snapshot.sessionID == target.sessionID, !source.snapshot.isPreview
        {
            quote = { [weak self, weak text, weak host] in
                self?.hide()
                guard let text, let host, text.ancestorMarkdownDocument === host,
                    host.quoteMessageID == messageID, host.quoteSelection == target,
                    text.selectedRange() == selected, Self.excerpt(text.string, range: selected) == excerpt
                else { return }
                target(excerpt, messageID: messageID)
            }
        } else {
            quote = nil
        }
        let tools = NSHostingView(
            rootView: TranscriptSelectionToolbar(excerpt: excerpt, quote: quote) { [weak self] in self?.hide() })
        let size = tools.fittingSize
        guard size.width <= viewport.width, size.height <= viewport.height else { return }
        let x = min(max(line.midX - size.width / 2, viewport.minX), viewport.maxX - size.width)
        let upper = line.minY - size.height - 5
        let lower = line.maxY + 5
        let y = upper >= viewport.minY ? upper : lower
        guard y + size.height <= viewport.maxY else { return }
        tools.frame = CGRect(origin: CGPoint(x: x.rounded(), y: y.rounded()), size: size)
        scroll.addSubview(tools, positioned: .above, relativeTo: nil)
        overlay = tools
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) {
            [weak self, weak tools, weak window, weak text, weak host] event in
            guard let self, let tools, event.window === window else { return event }
            guard let text, let host, text.window === window, !text.isHiddenOrHasHiddenAncestor,
                text.ancestorMarkdownDocument === host, host.quoteMessageID == messageID,
                host.quoteSelection == target, text.selectedRange() == selected
            else {
                self.hide()
                return event
            }
            if event.type == .keyDown {
                if event.keyCode == 53 {
                    self.hide()
                    return nil
                }
                if event.keyCode == 36,
                    event.modifierFlags.intersection([.command, .shift, .option, .control]) == [.command, .shift],
                    let quote
                {
                    quote()
                    return nil
                }
                if event.keyCode != 48, !event.modifierFlags.contains(.command),
                    let responder = window?.firstResponder as? NSView, !responder.isDescendant(of: tools)
                {
                    self.hide()
                }
            } else if !tools.bounds.contains(tools.convert(event.locationInWindow, from: nil)) {
                self.hide()
            }
            return event
        }
    }
}

extension NativeMarkdownTextSectionView {
    fileprivate var ancestorMarkdownDocument: NativeMarkdownDocumentContainerView? {
        var parent = superview
        while let view = parent {
            if let host = view as? NativeMarkdownDocumentContainerView { return host }
            parent = view.superview
        }
        return nil
    }
}
