import AppKit
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct ComposerInlineEditorTests {
    @Test(arguments: [false, true])
    func typingInForwardComposerKeepsCaretAfterTheInsertedText(delayedCompletion: Bool) async throws {
        _ = NSApplication.shared
        let pendingCaret = ForwardComposerCaretFixture()
        let host = NSHostingView(rootView: ForwardComposerTypingFixture(pendingCaret: pendingCaret))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 180),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        func find(_ view: NSView) -> NSTextView? {
            if let text = view as? NSTextView { return text }
            return view.subviews.lazy.compactMap(find).first
        }
        let text = try #require(find(host))
        window.makeFirstResponder(text)
        var expected = ""
        for character in "Please /cpipe check this forwarded message.\nThen review the result." {
            let insertion = String(character)
            let location = (expected as NSString).length
            // A completion's caret request can still be queued when typing resumes.
            if delayedCompletion, expected == "Please /cpipe " { pendingCaret.value = location }
            text.insertText(insertion, replacementRange: NSRange(location: NSNotFound, length: 0))
            expected += insertion
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            try #require(text.string == expected)
            try #require(
                text.selectedRange() == NSRange(location: location + (insertion as NSString).length, length: 0))
        }
    }

    @Test(arguments: [false, true])
    func nativeEditorRespectsDisabledState(disabled: Bool) async throws {
        let editor = ComposerInputEditor(
            text: .constant("Saved draft"), isFocused: false, onSubmit: {}, onCompletionKey: { _ in false },
            onFocusChanged: { _ in }, onCaretMoved: { _, _ in }, takePendingCaret: { nil },
            onTextChanged: { _, _ in }, onContentHeightChanged: { _ in })
        let host = NSHostingView(rootView: editor.disabled(disabled).frame(width: 352, height: 100))
        host.frame = NSRect(x: 0, y: 0, width: 352, height: 100)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        func find(_ view: NSView) -> NSTextView? {
            if let text = view as? NSTextView { return text }
            return view.subviews.lazy.compactMap(find).first
        }
        let text = try #require(find(host))
        #expect(text.isEditable == !disabled)
        #expect(text.string == "Saved draft")
        host.rootView = editor.disabled(!disabled).frame(width: 352, height: 100)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        #expect(text.isEditable == disabled)
        #expect(text.string == "Saved draft")
    }

    @Test func autocorrectDefaultsOnAndUpdatesWithoutChangingDraftOrSelection() async throws {
        let suite = "ComposerAutocorrectTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let editor = ComposerInputEditor(
            text: .constant("Saved draft"), isFocused: false, onSubmit: {}, onCompletionKey: { _ in false },
            onFocusChanged: { _ in }, onCaretMoved: { _, _ in }, takePendingCaret: { nil },
            onTextChanged: { _, _ in }, onContentHeightChanged: { _ in })
        let host = NSHostingView(rootView: editor.defaultAppStorage(defaults).frame(width: 352, height: 100))
        host.frame = NSRect(x: 0, y: 0, width: 352, height: 100)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        func find(_ view: NSView) -> NSTextView? {
            if let text = view as? NSTextView { return text }
            return view.subviews.lazy.compactMap(find).first
        }
        let text = try #require(find(host))
        #expect(text.isAutomaticSpellingCorrectionEnabled)
        #expect(text.isContinuousSpellCheckingEnabled)
        let selection = NSRange(location: 3, length: 2)
        text.setSelectedRange(selection)
        for enabled in [false, true] {
            defaults.set(enabled, forKey: ComposerTypingSettings.autocorrectKey)
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            #expect(text.isAutomaticSpellingCorrectionEnabled == enabled)
            #expect(text.isContinuousSpellCheckingEnabled == enabled)
            #expect(text.string == "Saved draft")
            #expect(text.selectedRange() == selection)
        }
    }

    @Test(arguments: [false, true])
    func nativeEditorRemeasuresWrappedDraftAfterResize(live: Bool) async throws {
        var heights: [CGFloat] = []
        func editor(_ draft: String, resizing: Bool = false) -> some View {
            ComposerInputEditor(
                text: .constant(draft), isFocused: false, onSubmit: {}, onCompletionKey: { _ in false },
                onFocusChanged: { _ in }, onCaretMoved: { _, _ in }, takePendingCaret: { nil },
                onTextChanged: { _, _ in }, onContentHeightChanged: { heights.append($0) }
            )
            .environment(\.dockHostResizing, resizing)
        }
        let draft = String(repeating: "Please review the test failures. ", count: 8) + "\nRestored line"
        let host = NSHostingView(rootView: editor(""))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 120),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        func find(_ view: NSView) -> ComposerInputTextView? {
            if let text = view as? ComposerInputTextView { return text }
            return view.subviews.lazy.compactMap(find).first
        }
        func waitFor(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while !condition(), ContinuousClock.now < deadline {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(condition())
        }
        try await waitFor { find(host) != nil && !heights.isEmpty }
        let text = try #require(find(host))
        let beforeRestore = heights.count
        host.rootView = editor(draft)
        try await waitFor { text.string == draft && heights.count > beforeRestore }
        #expect(find(host) === text)
        #expect(text.string == draft)
        let wideWidth = text.frame.width
        let wideHeight = try #require(heights.last)
        #expect(wideHeight > ComposerLayout.minHeight)
        let beforeNarrow = heights.count
        if live {
            host.rootView = editor(draft, resizing: true)
            host.layoutSubtreeIfNeeded()
        }
        window.setContentSize(NSSize(width: 220, height: 120))
        if live {
            try await waitFor { text.frame.width < wideWidth }
            // Give any queued native width callback a main-queue turn.
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            #expect(heights.count == beforeNarrow)
            host.rootView = editor(draft)
        }
        try await waitFor { text.frame.width < wideWidth && heights.count > beforeNarrow }
        #expect(text.frame.width < wideWidth)
        #expect(heights.count > beforeNarrow)
        #expect(try #require(heights.last) > wideHeight)
        let beforeWide = heights.count
        window.setContentSize(NSSize(width: 500, height: 120))
        try await waitFor { text.frame.width == wideWidth && heights.count > beforeWide }
        #expect(text.frame.width == wideWidth)
        #expect(heights.count > beforeWide)
        #expect(heights.last == wideHeight)
        #expect(text.string == draft)
    }

    @Test(arguments: [false, true])
    func nativePasteUsesTheOwningComposersHandler(imageOnly: Bool) async throws {
        var handled = false
        let editor = ComposerInputEditor(
            text: .constant("Saved draft"), isFocused: false, onSubmit: {}, onCompletionKey: { _ in false },
            onPaste: {
                handled = true
                return true
            },
            onFocusChanged: { _ in }, onCaretMoved: { _, _ in }, takePendingCaret: { nil },
            onTextChanged: { _, _ in }, onContentHeightChanged: { _ in })
        let host = NSHostingView(rootView: editor.frame(width: 352, height: 100))
        host.frame = NSRect(x: 0, y: 0, width: 352, height: 100)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        func find(_ view: NSView) -> NSTextView? {
            if let text = view as? NSTextView { return text }
            return view.subviews.lazy.compactMap(find).first
        }
        let text = try #require(find(host))
        NSPasteboard.general.clearContents()
        defer { NSPasteboard.general.clearContents() }
        if imageOnly {
            NSPasteboard.general.setData(Data(), forType: .png)
        } else {
            NSPasteboard.general.setString("Pasted content", forType: .string)
        }
        let pasteItem = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        #expect(text.validateUserInterfaceItem(pasteItem))
        text.paste(nil)
        #expect(handled)
        #expect(text.string == "Saved draft")
    }

    @Test(arguments: [false, true])
    func nativeFilePasteStagesURLsWithoutInsertingAnIcon(includesIcon: Bool) async throws {
        _ = NSApplication.shared
        var files: [URL] = []
        var handledPaste = false
        let editor = ComposerInputEditor(
            text: .constant("Keep this draft"), isFocused: false, onSubmit: {}, onCompletionKey: { _ in false },
            onDropFiles: { files = $0 },
            onPaste: {
                handledPaste = true
                return true
            },
            onFocusChanged: { _ in }, onCaretMoved: { _, _ in },
            takePendingCaret: { nil }, onTextChanged: { _, _ in }, onContentHeightChanged: { _ in })
        let host = NSHostingView(rootView: editor.frame(width: 352, height: 100))
        host.frame = NSRect(x: 0, y: 0, width: 352, height: 100)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        func find(_ view: NSView) -> NSTextView? {
            if let text = view as? NSTextView { return text }
            return view.subviews.lazy.compactMap(find).first
        }
        let text = try #require(find(host))
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        defer { pasteboard.clearContents() }
        let url = URL(fileURLWithPath: "/tmp/composer-brief.md")
        pasteboard.writeObjects([url as NSURL])
        if includesIcon { pasteboard.setData(Data("file icon".utf8), forType: .tiff) }
        let pasteItem = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        #expect(text.validateUserInterfaceItem(pasteItem))
        text.paste(nil)
        #expect(files == [url])
        #expect(!handledPaste)
        #expect(text.string == "Keep this draft")
        #expect(text.attributedString().attribute(.attachment, at: 0, effectiveRange: nil) == nil)
        text.isEditable = false
        #expect(!text.validateUserInterfaceItem(pasteItem))
        files = []
        text.paste(nil)
        #expect(files.isEmpty)
    }

    @Test func presentationSizeChangesPreserveDraftAndSelection() {
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 352, height: 100))
        let sync = ComposerEditorSynchronization()
        for size in [CGFloat(14), CGFloat(16), CGFloat(14)] {
            sync.synchronize(text, markdown: "Draft message", contexts: [], inset: .zero, bodySize: size)
            #expect(text.font?.pointSize == size)
            #expect(sync.markdown(in: text) == "Draft message")
            if size == 16 { #expect(text.selectedRange() == NSRange(location: 2, length: 3)) }
            text.setSelectedRange(NSRange(location: 2, length: 3))
        }
    }

    @Test func unchangedUpdatesAndSelectionReuseNativeWork() {
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 352, height: 100))
        let sync = ComposerEditorSynchronization()
        var heights: [CGFloat] = []
        func update(_ source: String) {
            sync.synchronize(text, markdown: source, contexts: [], inset: .zero)
            sync.updatePresentation(text) { heights.append($0) }
        }
        update("/help")
        let serializations = sync.serializationCount
        let highlights = sync.highlightCount
        let layouts = sync.layoutCount
        for caret in 0...5 {
            text.setSelectedRange(NSRange(location: caret, length: 0))
            #expect(sync.markdown(in: text) == "/help")
            update("/help")
        }
        #expect(sync.serializationCount == serializations)
        #expect(sync.highlightCount == highlights)
        #expect(sync.layoutCount == layouts)
        #expect(heights.count == 1)
        text.textStorage?.replaceCharacters(in: NSRange(location: 1, length: 4), with: "work")
        #expect(sync.markdown(in: text) == "/work")
        update("/work")
        #expect(sync.serializationCount == serializations + 1)
        #expect(sync.highlightCount == highlights + 1)
        #expect(sync.layoutCount == layouts + 1)
        update("/goal")  // External same-length replacement must not reuse the old draft.
        #expect(sync.markdown(in: text) == "/goal")
        #expect(sync.highlightCount == highlights + 2)
        let beforeResize = sync.layoutCount
        text.setFrameSize(NSSize(width: 180, height: 100))
        update("/goal")
        #expect(sync.layoutCount == beforeResize + 1)
    }

    @Test func heightWaitsForUsableWidthAndTracksDraftChanges() throws {
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 0, height: 100))
        text.isHorizontallyResizable = false
        text.textContainer?.widthTracksTextView = true
        let sync = ComposerEditorSynchronization()
        var heights: [CGFloat] = []
        func update(_ draft: String) {
            sync.synchronize(text, markdown: draft, contexts: [], inset: NSSize(width: 16, height: 0))
            sync.updatePresentation(text) { heights.append($0) }
        }
        update("Short draft")
        #expect(heights.isEmpty)
        text.setFrameSize(NSSize(width: 352, height: 100))
        update("Short draft")
        let short = try #require(heights.last)
        #expect(short == ComposerLayout.minHeight)
        update("One\nTwo\nThree\n")
        let multiline = try #require(heights.last)
        update("One\nTwo\nThree")
        #expect(multiline > (try #require(heights.last)))
        update("")  // Sending clears the draft.
        #expect(heights.last == ComposerLayout.minHeight)
        update("Short draft")  // Restoring a draft does not need another edit.
        #expect(heights.last == short)
        update(String(repeating: "A wrapping draft ", count: 12))
        let wide = try #require(heights.last)
        text.setFrameSize(NSSize(width: 180, height: 100))
        update(String(repeating: "A wrapping draft ", count: 12))
        #expect(try #require(heights.last) > wide)
        update("Short draft")
        #expect(heights.last == short)
    }

    @Test func contextReplacementAndAttachmentEditsInvalidateSerialization() throws {
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 352, height: 100))
        let sync = ComposerEditorSynchronization()
        var first = ChatContext(id: "first", title: "First", body: "one")
        first.inlineToken = "\u{E000}"
        sync.synchronize(text, markdown: "- \u{E000}", contexts: [first], inset: .zero)
        #expect(text.string.hasPrefix("• "))
        #expect(sync.markdown(in: text) == "- \u{E000}")
        var second = ChatContext(id: "second", title: "Second", body: "two")
        second.inlineToken = "\u{E001}"
        let replacement = InlineContextAttachment(context: second, token: "\u{E001}")
        text.textStorage?.addAttribute(.attachment, value: replacement, range: NSRange(location: 2, length: 1))
        #expect(sync.markdown(in: text) == "- \u{E001}")
        sync.synchronize(text, markdown: "- \u{E000}", contexts: [first], inset: .zero)
        #expect(sync.markdown(in: text) == "- \u{E000}")
        let old = try #require(
            text.textStorage?.attribute(.attachment, at: 2, effectiveRange: nil) as? InlineContextAttachment)
        first = ChatContext(id: "first", title: "Renamed", body: "one")
        first.inlineToken = "\u{E000}"
        sync.synchronize(text, markdown: "- \u{E000}", contexts: [first], inset: .zero)
        let new = try #require(
            text.textStorage?.attribute(.attachment, at: 2, effectiveRange: nil) as? InlineContextAttachment)
        #expect(old !== new)
        #expect(sync.markdown(in: text) == "- \u{E000}")
    }

    @Test func nativePlainTextEditorRetainsCopyableContextAttachments() async throws {
        _ = NSApplication.shared
        var context = ChatContext(id: "native-excerpt", title: "Selected lines", body: "Captured context")
        context.inlineToken = "\u{E000}"
        let source = "Before \u{E000} after"
        let editor = ComposerInputEditor(
            text: .constant(source), isFocused: false, onSubmit: {}, onCompletionKey: { _ in false },
            onFocusChanged: { _ in }, onCaretMoved: { _, _ in }, takePendingCaret: { nil }, onTextChanged: { _, _ in },
            onContentHeightChanged: { _ in }, contexts: [context])
        let host = NSHostingView(rootView: editor.frame(width: 352, height: 100))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 352, height: 100), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        func find(_ view: NSView) -> NSTextView? {
            if let text = view as? NSTextView { return text }
            return view.subviews.lazy.compactMap(find).first
        }
        let text = try #require(find(host))
        #expect(InlineContextCodec.serialize(text.attributedString()) == source)
        let storage = text.attributedString()
        #expect(storage.attribute(.attachment, at: 7, effectiveRange: nil) is InlineContextAttachment)
        text.setSelectedRange(NSRange(location: 0, length: storage.length))
        let pasteboard = NSPasteboard.withUniqueName()
        pasteboard.declareTypes([.string], owner: nil)
        #expect(text.writeSelection(to: pasteboard, type: .string))
        #expect(pasteboard.string(forType: .string) == "Before [Selected lines] after")
        pasteboard.releaseGlobally()
    }
}

private struct ForwardComposerTypingFixture: View {
    let pendingCaret: ForwardComposerCaretFixture
    @State private var note = ""
    @State private var height = ComposerLayout.minHeight
    @State private var showsCompletions = false

    var body: some View {
        VStack {
            if showsCompletions { Text("Completion results") }
            ComposerInputEditor(
                text: $note, isFocused: true, onSubmit: {}, onCompletionKey: { _ in false },
                onFocusChanged: { _ in }, onCaretMoved: { _, _ in },
                takePendingCaret: {
                    defer { pendingCaret.value = nil }
                    return pendingCaret.value
                },
                onTextChanged: { text, _ in showsCompletions = text.contains("/") },
                onContentHeightChanged: { height = ComposerLayout.height(for: $0) }, inset: NSSize(width: 10, height: 8)
            )
            .frame(height: height)
        }
        .frame(width: 340)
    }
}

private final class ForwardComposerCaretFixture { var value: Int? }
