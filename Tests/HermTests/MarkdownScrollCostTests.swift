import AppKit
import SwiftUI
import Testing

@testable import Herm

/// Work a transcript scroll tick must not repeat for every mounted Markdown
/// block: SwiftUI hosting updates, nested scroll view tiles, and link rect
/// layout. Each was a measured per-frame cost in long Markdown chats.
@MainActor
@Suite struct MarkdownScrollCostTests {
    private final class FlippedDocument: NSView {
        override var isFlipped: Bool { true }
    }

    private struct Fixture {
        let window: NSWindow
        let scroll: NSScrollView
        let container: NativeMarkdownDocumentContainerView
        let height: CGFloat
    }

    private func makeFixture(_ source: String) -> Fixture {
        let document = MarkdownRenderDocumentBuilder.build(
            source: source, key: MarkdownRenderKey(messageID: UUID(), contentRevision: 1, themeRevision: 1))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled],
            backing: .buffered, defer: false)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        let container = NativeMarkdownDocumentContainerView(frame: NSRect(x: 0, y: 0, width: 620, height: 10))
        container.apply(document: document)
        let height = container.measuredHeight(forWidth: 620)
        container.frame = NSRect(x: 0, y: 0, width: 620, height: height)
        let documentView = FlippedDocument(frame: NSRect(x: 0, y: 0, width: 640, height: height + 2_000))
        documentView.addSubview(container)
        scroll.documentView = documentView
        window.contentView = scroll
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        return Fixture(window: window, scroll: scroll, container: container, height: height)
    }

    private func descendants<T: NSView>(of view: NSView, as type: T.Type) -> [T] {
        view.subviews.flatMap { child in [child as? T].compactMap { $0 } + descendants(of: child, as: type) }
    }

    private var codeSource: String {
        let code = (0..<12).map { "let value\($0) = compute(\($0)) // a long trailing comment that overflows" }
        return "Intro\n\n```swift\n" + code.joined(separator: "\n") + "\n```\n\nOutro."
    }

    @Test func rosterChangesKeepUnrelatedTextAndCodePrepared() throws {
        let source = "Long **Markdown** with cached layout.\n\n" + codeSource
        let fixture = makeFixture(source)
        let container = fixture.container
        let firstMeasurements = container.sectionMeasurementCount
        let controller = ConversationScrollController()
        container.scrollController = controller
        _ = container.measuredHeight(forWidth: 620)
        let before = try #require(controller.markdownMeasurementContext)
        let key = MarkdownRenderKey(messageID: UUID(), contentRevision: 1, themeRevision: 1)
        let document = MarkdownRenderDocumentBuilder.build(source: source, key: key)
        let bot = BotSummary(
            id: "reviewer", name: "Reviewer", title: nil, description: nil, model: nil, isActive: false,
            chat: nil, avatarURL: nil, preview: nil, lastActive: nil, isHidden: false, hasAvatar: false,
            isDefault: false)
        BotMentions.update(bots: [bot], avatars: [:])
        defer { BotMentions.update(bots: [], avatars: [:]) }
        container.apply(document: document)
        #expect(container.measuredHeight(forWidth: 620) == fixture.height)
        #expect(container.sectionMeasurementCount == firstMeasurements)
        let after = try #require(controller.markdownMeasurementContext)
        #expect(before.mentionRevision != after.mentionRevision)
        func keys(_ text: String) throws -> [NativeMarkdownCompletedHeightCache.Key] {
            let section = try #require(MarkdownRenderDocumentBuilder.build(source: text, key: key).sections.first)
            return [before, after].map { NativeMarkdownDocumentContainerView.measurementKey(for: section, context: $0) }
        }
        let ordinary = try keys("Text **without** bot names")
        #expect(ordinary[0] == ordinary[1])
        let encodedMention = try keys("Ask &#64;reviewer to check the result")
        #expect(encodedMention[0] != encodedMention[1])
        let literalCode = try keys("```text\n@reviewer\n```")
        #expect(literalCode[0] == literalCode[1])
    }

    @Test func preparedDocumentGeometryUsesTheMatchingWidth() throws {
        let document = MarkdownRenderDocumentBuilder.build(
            source: codeSource, key: .init(messageID: UUID(), contentRevision: 1, themeRevision: 1))
        let reference = NativeMarkdownDocumentContainerView()
        let controller = ConversationScrollController()
        reference.scrollController = controller
        reference.apply(document: document)
        let height = reference.measuredHeight(forWidth: 620)
        let context = try #require(controller.markdownMeasurementContext)
        var frames: [CGRect] = []
        for (index, section) in document.sections.enumerated() {
            let key = NativeMarkdownDocumentContainerView.measurementKey(for: section, context: context)
            let sectionHeight = try #require(NativeMarkdownCompletedHeightCache.height(for: key))
            let spacing =
                index == 0
                ? 0
                : NativeMarkdownDocumentContainerView.spacing(
                    after: document.sections[index - 1].source, before: section)
            frames.append(
                NativeMarkdownPreparedLayout.frame(
                    after: frames.last, width: context.width, height: sectionHeight, spacing: spacing))
        }
        controller.preparedPage = ConversationPreparedPage(
            documents: [document.key: document], measurements: [:],
            layouts: [document.key: .init(context: context, frames: frames)])
        let mounted = NativeMarkdownDocumentContainerView()
        mounted.scrollController = controller
        mounted.apply(document: document)
        let hits = NativeMarkdownCompletedHeightCache.hits
        #expect(mounted.measuredHeight(forWidth: 620) == height)
        #expect(NativeMarkdownCompletedHeightCache.hits == hits)
        #expect(mounted.sectionMeasurementCount == 0)
        #expect(mounted.measuredHeight(forWidth: 440) == reference.measuredHeight(forWidth: 440))
    }

    @Test func finishingStreamRetainsTheSelectedTextViewAcrossSectionIDChanges() throws {
        let source = "Paragraph to keep selected"
        let fixture = makeFixture(source)
        let key = MarkdownRenderKey(messageID: UUID(), contentRevision: 1, themeRevision: 1)
        let document = MarkdownRenderDocumentBuilder.build(source: source, key: key)
        let section = try #require(document.sections.first)
        fixture.container.applyStreaming(
            sections: [
                .init(
                    id: 99, sourceRange: section.sourceRange, source: section.source,
                    kind: section.kind, continuation: section.continuation)
            ],
            source: source)
        fixture.container.layoutSubtreeIfNeeded()
        let streamText = try #require(fixture.container.mountedSectionViews.first as? NSTextView)
        streamText.setSelectedRange(NSRange(location: 0, length: 9))
        let measurements = fixture.container.sectionMeasurementCount

        fixture.container.apply(document: document)
        fixture.container.layoutSubtreeIfNeeded()

        #expect(fixture.container.mountedSectionViews.first === streamText)
        #expect(streamText.selectedRange() == NSRange(location: 0, length: 9))
        #expect(fixture.container.sectionMeasurementCount == measurements)
    }

    /// A hosted SwiftUI view re-renders whenever its window position changes,
    /// so the code block chrome must stay pure AppKit.
    @Test func codeBlockChromeHostsNoSwiftUI() {
        let fixture = makeFixture(codeSource)
        #expect(descendants(of: fixture.container, as: NativeMarkdownCopyButton.self).count == 1)
        #expect(
            !descendants(of: fixture.container, as: NSView.self).contains {
                String(describing: type(of: $0)).contains("HostingView")
            })
    }

    @Test func fencedTextWrapsInsideTheBlockWhenResized() throws {
        let body =
            "Hello,\n\n" + String(repeating: "A sentence that needs room to wrap. ", count: 10)
            + "\n" + String(repeating: "x", count: 100)
        let fixture = makeFixture("```text\n\(body)\n```")
        let document = fixture.container
        #expect(descendants(of: document, as: NSScrollView.self).isEmpty)

        let narrowHeight = document.measuredHeight(forWidth: 240)
        #expect(narrowHeight > fixture.height)
        for (width, height) in [(CGFloat(620), fixture.height), (240, narrowHeight)] {
            document.frame = NSRect(x: 0, y: 0, width: width, height: height)
            document.layoutSubtreeIfNeeded()
            let text = try #require(descendants(of: document, as: NSTextView.self).first)
            #expect(text.string == body)
            let container = try #require(text.textContainer)
            let layout = try #require(text.layoutManager)
            layout.ensureLayout(for: container)
            let used = layout.usedRect(for: container)
            #expect(used.maxX <= text.bounds.width)
            #expect(used.maxY <= text.bounds.height)
            #expect(layout.firstUnlaidCharacterIndex() == text.textStorage?.length)
        }
    }

    @Test func passiveCodeCannotMoveTheTranscriptButSelectionCan() throws {
        let source = "```swift\n" + String(repeating: "let value = 42\n", count: 300) + "```"
        let fixture = makeFixture(source)
        let controller = ConversationScrollController()
        fixture.container.scrollController = controller
        let text = try #require(descendants(of: fixture.container, as: NativeMarkdownTextSectionView.self).first)
        let clip = fixture.scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: 1_000))
        let position = clip.bounds.origin
        #expect(position.y == 1_000)
        let start = NSRect(x: 0, y: 0, width: 8, height: 18)
        #expect(!text.scrollToVisible(start))
        text.scroll(.zero)
        #expect(clip.bounds.origin == position)

        text.setSelectedRange(NSRange(location: 0, length: 3))
        text.scrollRangeToVisible(text.selectedRange())
        #expect(clip.bounds.minY < position.y)
        #expect(text.selectedRange() == NSRange(location: 0, length: 3))

        text.setSelectedRange(NSRange(location: 0, length: 0))
        fixture.container.keepsAccessibilitySectionsMounted = true
        clip.scroll(to: position)
        text.scroll(.zero)
        #expect(clip.bounds.minY < position.y)
        withExtendedLifetime(controller) {}
    }

    @Test func fencedBlockLayerColorsFollowItsEffectiveAppearance() throws {
        let previousTheme = DockThemeRuntime.current
        DockThemeRuntime.current = .clean
        defer { DockThemeRuntime.current = previousTheme }

        let light = try #require(NSAppearance(named: .aqua))
        let dark = try #require(NSAppearance(named: .darkAqua))
        let fixture = makeFixture(codeSource)
        let code = try #require(descendants(of: fixture.container, as: NativeMarkdownCodeView.self).first)
        fixture.window.appearance = dark
        light.performAsCurrentDrawingAppearance {
            code.update(code: "```text\nExample\n```", language: "text")
        }

        let darkFill = try #require(code.layer?.backgroundColor)
        dark.performAsCurrentDrawingAppearance {
            #expect(darkFill == NativeMarkdownPalette().surface.cgColor)
            #expect(code.layer?.borderColor == NativeMarkdownPalette().border.cgColor)
            fixture.window.appearance = light
        }
        light.performAsCurrentDrawingAppearance {
            #expect(code.layer?.backgroundColor == NativeMarkdownPalette().surface.cgColor)
            #expect(code.layer?.borderColor == NativeMarkdownPalette().border.cgColor)
        }
        #expect(code.layer?.backgroundColor != darkFill)
    }

    @Test func copyButtonCopiesAndShowsConfirmationUntilCleared() {
        let button = NativeMarkdownCopyButton(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        var copies = 0
        button.onCopy = { copies += 1 }

        button.performClick(nil)

        #expect(copies == 1)
        #expect(button.isShowingConfirmation)
        #expect(button.toolTip == "Copied")

        button.setConfirmation(false)

        #expect(!button.isShowingConfirmation)
        #expect(button.toolTip == "Copy code")
    }

    /// Cursor rects reset on every scroll tick. Unchanged text and viewport
    /// reuse the measured link rects; changed text measures again.
    @Test func linkRectsAreReusedUntilTextChanges() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled],
            backing: .buffered, defer: false)
        let text = NativeMarkdownTextSectionView()
        text.update(markdown: "Read [the docs](https://example.com) and [more](https://example.org).", kind: .prose)
        let height = text.measuredHeight(forWidth: 600)
        text.frame = NSRect(x: 0, y: 0, width: 600, height: height)
        window.contentView?.addSubview(text)

        text.resetCursorRects()
        let computed = text.linkRectComputationCount
        let glyphRangeReads = text.linkRectGlyphRangeReads
        text.resetCursorRects()
        text.resetCursorRects()

        #expect(computed >= 1)
        #expect(text.linkRectComputationCount == computed)
        #expect(text.linkRectGlyphRangeReads == glyphRangeReads)

        text.update(markdown: "Now [one link](https://example.net).", kind: .prose)
        text.resetCursorRects()

        #expect(text.linkRectComputationCount == computed + 1)
        #expect(text.linkRectGlyphRangeReads == glyphRangeReads + 1)

        text.update(markdown: "Plain text with no links.", kind: .prose)
        text.resetCursorRects()
        #expect(text.linkRectComputationCount == computed + 1)
    }

    @Test func partialLinkSectionReusesGlyphsForSmallScrollStepsAndUpdatesAfterJump() throws {
        let source = String(repeating: "A long answer with a [link](https://example.org) to read. ", count: 200)
        let fixture = makeFixture(source)
        let text = try #require(fixture.container.mountedSectionViews.first as? NativeMarkdownTextSectionView)
        let clip = fixture.scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: 200))
        text.resetCursorRects()
        let reads = text.linkRectGlyphRangeReads
        let computations = text.linkRectComputationCount
        let start = text.visibleRect
        #expect(reads > 0)
        #expect(start.height > 80)

        for offset in 1...30 {
            clip.scroll(to: NSPoint(x: 0, y: 200 + offset))
            text.resetCursorRects()
        }
        #expect(text.visibleRect.minY > start.minY)
        #expect(text.linkRectGlyphRangeReads == reads)
        #expect(text.linkRectComputationCount == computations)

        clip.scroll(to: NSPoint(x: 0, y: fixture.height * 0.75))
        text.resetCursorRects()
        #expect(!text.visibleRect.intersects(start))
        #expect(text.linkRectGlyphRangeReads > reads)
        #expect(text.linkRectComputationCount > computations)
    }

    /// Mounting a section lays out only what it draws, so a long section's
    /// layout must not be forced up front, while measurement stays complete.
    @Test func displayedTextUsesNonContiguousLayoutWithCompleteMeasurement() {
        let text = NativeMarkdownTextSectionView()
        let paragraph = String(repeating: "Long wrapped text for layout. ", count: 400)
        text.update(markdown: paragraph, kind: .prose)

        #expect(text.layoutManager?.allowsNonContiguousLayout == true)

        let height = text.measuredHeight(forWidth: 400)
        let contiguous = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 10))
        contiguous.textContainer?.lineFragmentPadding = 0
        contiguous.textContainerInset = .zero
        contiguous.textContainer?.size = NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude)
        contiguous.textStorage?.setAttributedString(text.attributedString())
        contiguous.layoutManager?.ensureLayout(for: contiguous.textContainer!)
        let expected = ceil(contiguous.layoutManager!.usedRect(for: contiguous.textContainer!).height)

        #expect(abs(height - expected) <= 1)
    }
}
