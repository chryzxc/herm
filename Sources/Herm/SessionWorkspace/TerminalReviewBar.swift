import Combine
import SwiftUI

struct TerminalReviewBar: View {
    let canvas: ContextTerminalView
    let output: () -> (String, Int)
    @Binding var errors: Bool
    let close: () -> Void
    @State private var query = ""
    @State private var text = ""
    @State private var index = TerminalReviewIndex()
    @State private var escapeMonitor: Any?
    @FocusState private var editing: Bool

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                if errors {
                    Text("Error lines").dockFont(.body, weight: .semibold)
                    Spacer(minLength: 0)
                } else {
                    TextField("Find literal text", text: $query)
                        .textFieldStyle(DockGlassTextFieldStyle(compact: true))
                        .focused($editing).onSubmit { index.move(1) }
                        .onExitCommand { dismiss() }
                }
                let count = index.matches.isEmpty ? "0" : "\(index.position + 1) of \(index.matches.count)"
                Text(count).dockFont(.metadata).monospacedDigit()
                    .accessibilityLabel("Matches").accessibilityValue(count)
                DockToolGroup {
                    DockIconButton(icon: .arrowUp, label: "Previous match") { index.move(-1) }
                    DockIconButton(icon: .arrowDown, label: "Next match") { index.move(1) }
                }.disabled(index.matches.isEmpty)
                DockIconButton(icon: .x, label: "Return to terminal", action: dismiss)
            }
            TerminalOutputExcerpt(text: text, selected: index.selected, markers: errors ? index.matches : [])
                .frame(height: 116).accessibilityLabel("Read-only scrollback")
        }
        .dockPadding(.vertical, 4)
        .onAppear {
            canvas.reviewingOutput = true
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard event.keyCode == 53, event.window === canvas.window,
                    event.window?.firstResponder === canvas || editing
                else { return event }
                dismiss()
                return nil
            }
            if errors { canvas.window?.makeFirstResponder(canvas) } else { editing = true }
            refresh()
        }
        .onDisappear {
            canvas.reviewingOutput = false
            if let escapeMonitor {
                NSEvent.removeMonitor(escapeMonitor)
                self.escapeMonitor = nil
            }
        }
        .onChange(of: query) { refresh() }
        .onChange(of: errors) {
            editing = !errors
            if errors { canvas.window?.makeFirstResponder(canvas) }
            refresh()
        }
        .onReceive(canvas.reviewChanges.throttle(for: .milliseconds(250), scheduler: RunLoop.main, latest: true)) {
            DispatchQueue.main.async { refresh() }
        }
    }

    private func refresh() {
        let (value, offset) = output()
        text = value
        index.update(value, query: query, errors: errors, offset: offset)
    }

    private func dismiss() {
        canvas.reviewingOutput = false
        close()
        canvas.window?.makeFirstResponder(canvas)
    }
}

/// A separate read-only projection leaves the PTY cursor and scroll position untouched.
private struct TerminalOutputExcerpt: NSViewRepresentable {
    let text: String
    let selected: NSRange?
    let markers: [NSRange]

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isSelectable = false
            view.drawsBackground = false
            view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        }
        scroll.drawsBackground = false
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, let storage = view.textStorage else { return }
        view.string = text
        let full = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.removeAttribute(.backgroundColor, range: full)
        storage.addAttribute(.foregroundColor, value: NSColor(Color.dockPrimaryText), range: full)
        for range in markers {
            storage.addAttribute(.foregroundColor, value: NSColor(Color.dockWarning), range: range)
        }
        if let selected {
            storage.addAttribute(.backgroundColor, value: NSColor.selectedTextBackgroundColor, range: selected)
            storage.addAttribute(.foregroundColor, value: NSColor.selectedTextColor, range: selected)
        }
        storage.endEditing()
        if let selected { view.scrollRangeToVisible(selected) }
    }
}
