import AppKit
import SwiftUI
import Testing

@testable import Herm

@MainActor
@Suite struct MarkdownScrollLayoutInvalidationTests {
    private final class FlippedDocument: NSView {
        override var isFlipped: Bool { true }
    }

    private struct Fixture {
        let window: NSWindow
        let scroll: NSScrollView
        let container: NativeMarkdownDocumentContainerView
        let height: CGFloat
    }

    private func makeFixture() -> Fixture {
        let paragraphs = (0..<40).map { "Paragraph \($0) " + String(repeating: "scroll text ", count: 30) }
        let document = MarkdownRenderDocumentBuilder.build(
            source: paragraphs.joined(separator: "\n\n"),
            key: MarkdownRenderKey(messageID: UUID(), contentRevision: 1, themeRevision: 1))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled],
            backing: .buffered, defer: false)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        let container = NativeMarkdownDocumentContainerView(frame: NSRect(x: 0, y: 0, width: 620, height: 10))
        container.apply(document: document)
        let height = container.measuredHeight(forWidth: 620)
        container.frame = NSRect(x: 0, y: 0, width: 620, height: height)
        let documentView = FlippedDocument(frame: NSRect(x: 0, y: 0, width: 640, height: height))
        documentView.addSubview(container)
        scroll.documentView = documentView
        window.contentView = scroll
        window.contentView?.layoutSubtreeIfNeeded()
        return Fixture(window: window, scroll: scroll, container: container, height: height)
    }

    /// Every scroll tick posts a clip-view bounds change. A Markdown document
    /// whose mounted sections stay the same must not ask AppKit for another
    /// layout pass on each tick; that work lands in the display cycle per frame.
    @Test func scrollTickThatKeepsMountedSectionsDoesNotInvalidateLayout() throws {
        let fixture = makeFixture()
        #expect(fixture.height > 2_000)
        #expect(!fixture.container.needsLayout)
        let mounted = fixture.container.mountedSectionViews.count

        fixture.scroll.contentView.scroll(to: NSPoint(x: 0, y: 2))

        #expect(fixture.container.mountedSectionViews.count == mounted)
        #expect(!fixture.container.needsLayout)
    }

    @Test func historyAnchorLandingUpdatesTheFinalViewportWithoutAnotherLayoutPass() {
        let fixture = makeFixture()
        guard !NSApp.isFullKeyboardAccessEnabled else { return }
        let document = fixture.container
        let controller = ConversationScrollController()
        document.scrollController = controller
        let original = document.mountedSectionViews.map(\.frame)
        #expect(!original.isEmpty)
        controller.isLandingHistoryPage = true
        fixture.scroll.contentView.scroll(to: NSPoint(x: 0, y: fixture.height * 0.75))
        fixture.window.contentView?.layoutSubtreeIfNeeded()
        #expect(document.mountedSectionViews.map(\.frame) == original)
        #expect(!document.needsLayout)
        let measurements = document.sectionMeasurementCount
        controller.isLandingHistoryPage = false
        let frames = document.mountedSectionViews.map(\.frame)
        #expect(frames != original)
        #expect(frames.contains { $0.intersects(document.visibleRect) })
        #expect(!document.needsLayout)
        #expect(document.sectionMeasurementCount == measurements)
    }

    @Test func concealedSessionMountsOnlyAfterBothPositionCorrectionsFinish() {
        let fixture = makeFixture()
        guard !NSApp.isFullKeyboardAccessEnabled else { return }
        let document = fixture.container
        let controller = ConversationScrollController()
        controller.clipView = fixture.scroll.contentView
        document.scrollController = controller
        let mounts = document.viewportMountChanges
        controller.isConcealed = true
        fixture.scroll.contentView.scroll(to: NSPoint(x: 0, y: fixture.height * 0.4))
        #expect(document.viewportMountChanges == mounts)
        controller.isLandingHistoryPage = true
        fixture.scroll.contentView.scroll(to: NSPoint(x: 0, y: fixture.height * 0.8))
        controller.isLandingHistoryPage = false
        #expect(document.viewportMountChanges == mounts)
        controller.isConcealed = false
        #expect(document.viewportMountChanges > mounts)
        #expect(document.mountedSectionViews.contains { $0.frame.intersects(document.visibleRect) })
        #expect(fixture.scroll.alphaValue == 1)
    }

    @Test func firstIdealSizeProbeUsesThePreparedHistoryWidth() {
        let source = String(repeating: "Prepared history paragraph. ", count: 100)
        let key = MarkdownRenderKey(messageID: UUID(), contentRevision: 1, themeRevision: DockThemeRuntime.revision)
        let document = MarkdownRenderDocumentBuilder.build(source: source, key: key)
        let container = NativeMarkdownDocumentContainerView()
        container.apply(document: document)
        let controller = ConversationScrollController()
        container.scrollController = controller
        let width: CGFloat = 437
        let context = NativeMarkdownDocumentContainerView.MeasurementContext(
            width: width, bodySize: DockTypography.size(.conversation), bodyWeight: .regular,
            themeRevision: DockThemeRuntime.revision, mentionRevision: BotMentions.revision,
            themeID: DockThemeRuntime.current)
        let frames = document.sections.indices.map { index in
            CGRect(x: 0, y: index * 100, width: Int(width), height: 100)
        }
        controller.preparedPage = .init(
            documents: [key: document], measurements: [:], layouts: [key: .init(context: context, frames: frames)])

        let ideal = NativeMarkdownDocumentSizing.size(for: .unspecified, view: container)
        #expect(ideal == CGSize(width: width, height: frames.last?.maxY ?? 0))
        #expect(container.sectionMeasurementCount == 0)
        let proposed = NativeMarkdownDocumentSizing.size(for: .init(width: 500, height: nil), view: container)
        #expect(proposed.width == 500)
    }

    @Test func completedDocumentReusesItsSolveDuringResizeAndReflowsAfterward() {
        let fixture = makeFixture()
        let document = fixture.container
        let previousWidth = document.cachedSolveWidth
        let measured = document.sectionMeasurementCount
        document.resizeMeasurement = .deferred
        let narrowWidth = previousWidth / 2

        #expect(document.measuredHeight(forWidth: narrowWidth) == fixture.height)
        #expect(document.cachedSolveWidth == previousWidth)
        #expect(document.sectionMeasurementCount == measured)

        document.resizeMeasurement = .exact
        #expect(document.measuredHeight(forWidth: narrowWidth) > fixture.height)
        #expect(document.cachedSolveWidth == narrowWidth)
    }

    @Test func pacedResizeReusesNearbyWidthsForLongMarkdownAndSettlesExactly() {
        let document = NativeMarkdownDocumentContainerView()
        let key = MarkdownRenderKey(messageID: UUID(), contentRevision: 1, themeRevision: DockThemeRuntime.revision)
        let source = (0..<64).map { step in
            """
            ### Step \(step)

            \(String(repeating: "Review **the result** before continuing. ", count: 8))

            | File | Result |
            | --- | --- |
            | `example-\(step).swift` | Ready to review |

            ```swift
            print("Step \(step)")
            ```
            """
        }.joined(separator: "\n\n")
        guard !NSApp.isFullKeyboardAccessEnabled else { return }
        document.apply(document: MarkdownRenderDocumentBuilder.build(source: source, key: key))
        let initialHeight = document.measuredHeight(forWidth: 503)
        let initialMeasurements = document.sectionMeasurementCount
        document.resizeMeasurement = .paced
        #expect(document.measuredHeight(forWidth: 503) == initialHeight)
        #expect(document.sectionMeasurementCount == initialMeasurements)

        let height = document.measuredHeight(forWidth: 487)
        #expect(document.cachedSolveWidth == 480)
        let measurements = document.sectionMeasurementCount
        for width in 488...495 {
            #expect(document.measuredHeight(forWidth: CGFloat(width)) == height)
        }
        #expect(document.sectionMeasurementCount == measurements)
        _ = document.measuredHeight(forWidth: 477)
        #expect(document.cachedSolveWidth == 464)
        #expect(document.sectionMeasurementCount > measurements)

        document.resizeMeasurement = .exact
        _ = document.measuredHeight(forWidth: 477)
        #expect(document.cachedSolveWidth == 477)
    }

    /// Scrolling far enough to need other sections mounts them from the scroll
    /// notification itself, so no layout pass is spent on the new range.
    @Test func scrollingIntoOtherSectionsMountsWithoutLayoutRequest() throws {
        let fixture = makeFixture()
        let container = fixture.container
        #expect(fixture.height > 2_000)
        let visitsBefore = container.viewportSectionVisits
        let mountsBefore = container.viewportMountChanges
        let mountedBefore = Set(container.mountedSectionViews.map(ObjectIdentifier.init))

        fixture.scroll.contentView.scroll(to: NSPoint(x: 0, y: fixture.height / 2))

        #expect(container.viewportMountChanges > mountsBefore)
        #expect(container.viewportSectionVisits > visitsBefore)
        #expect(Set(container.mountedSectionViews.map(ObjectIdentifier.init)) != mountedBefore)
        #expect(!container.needsLayout)
    }

    @Test func shortLookaheadStillMountsEveryVisibleSectionOnFastJumps() {
        let fixture = makeFixture()
        guard !NSApp.isFullKeyboardAccessEnabled else { return }
        let container = fixture.container
        container.keepsAccessibilitySectionsMounted = true
        container.layoutSubtreeIfNeeded()
        let allFrames = container.mountedSectionViews.map(\.frame)
        container.keepsAccessibilitySectionsMounted = false
        container.layoutSubtreeIfNeeded()
        let clip = fixture.scroll.contentView
        // Force a discontinuous viewport move, as with a scrub or fast fling.
        for top in [fixture.height * 0.75, fixture.height * 0.2, fixture.height * 0.95] {
            clip.scroll(to: NSPoint(x: 0, y: top))
            let visible = container.visibleRect
            let mountedFrames = container.mountedSectionViews.map(\.frame)
            #expect(allFrames.filter { $0.intersects(visible) }.allSatisfy(mountedFrames.contains))
            #expect(mountedFrames.allSatisfy { $0.intersects(visible.insetBy(dx: 0, dy: -2 * clip.bounds.height)) })
        }
        #expect(container.intrinsicContentSize.height == fixture.height)
    }

    @Test func smallScrollStepsReuseTheBufferedSectionLayout() {
        let fixture = makeFixture()
        guard !NSApp.isFullKeyboardAccessEnabled else { return }
        let container = fixture.container
        container.keepsAccessibilitySectionsMounted = true
        container.layoutSubtreeIfNeeded()
        let allFrames = container.mountedSectionViews.map(\.frame)
        container.keepsAccessibilitySectionsMounted = false
        container.layoutSubtreeIfNeeded()
        let start = container.viewportUpdateCount

        for top in stride(from: 8, through: 640, by: 8) {
            fixture.scroll.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(top)))
            let visible = container.visibleRect
            let mounted = container.mountedSectionViews.map(\.frame)
            #expect(allFrames.filter { $0.intersects(visible) }.allSatisfy(mounted.contains))
        }

        #expect(container.viewportUpdateCount - start <= 10, "80 scroll events must reuse mounted buffers")
        #expect(!container.needsLayout)
    }

    @Test func scrollSkipsAnOffscreenReplyUntilItEntersTheClip() throws {
        let fixture = makeFixture()
        let documentView = try #require(fixture.scroll.documentView)
        let source = "A reply below the fold"
        let other = NativeMarkdownDocumentContainerView(frame: .zero)
        other.apply(
            document: MarkdownRenderDocumentBuilder.build(
                source: source, key: MarkdownRenderKey(messageID: UUID(), contentRevision: 1, themeRevision: 1)))
        let y = fixture.height + 200
        other.frame = NSRect(x: 0, y: y, width: 620, height: other.measuredHeight(forWidth: 620))
        documentView.setFrameSize(NSSize(width: 640, height: y + 600))
        documentView.addSubview(other)
        fixture.window.layoutIfNeeded()
        let initialUpdates = other.viewportUpdateCount
        #expect(other.mountedSectionViews.isEmpty)

        for offset in stride(from: 10, through: 200, by: 10) {
            fixture.scroll.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(offset)))
        }
        #expect(other.viewportUpdateCount == initialUpdates)
        #expect(other.mountedSectionViews.isEmpty)

        fixture.scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        #expect(!other.mountedSectionViews.isEmpty)
    }

    @Test func partiallyVisibleShortReplyDoesNotRepeatViewportWork() throws {
        let fixture = makeFixture()
        let documentView = try #require(fixture.scroll.documentView)
        let reply = NativeMarkdownDocumentContainerView(frame: NSRect(x: 0, y: 450, width: 620, height: 10))
        let source = String(repeating: "Short reply with enough text to wrap across rows. ", count: 16)
        reply.apply(
            document: MarkdownRenderDocumentBuilder.build(
                source: source, key: MarkdownRenderKey(messageID: UUID(), contentRevision: 1, themeRevision: 1)))
        let height = reply.measuredHeight(forWidth: 620)
        reply.setFrameSize(NSSize(width: 620, height: height))
        documentView.addSubview(reply)
        fixture.window.layoutIfNeeded()
        let clip = fixture.scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: 55))
        let mounted = reply.mountedSectionViews.map(ObjectIdentifier.init)
        #expect(!mounted.isEmpty)
        #expect(reply.frame.maxY > clip.bounds.maxY, "The reply must still be partially clipped")
        let updates = reply.viewportUpdateCount

        for offset in 56...60 { clip.scroll(to: NSPoint(x: 0, y: CGFloat(offset))) }
        #expect(reply.viewportUpdateCount == updates)
        #expect(reply.mountedSectionViews.map(ObjectIdentifier.init) == mounted)
        clip.scroll(to: NSPoint(x: 0, y: reply.frame.maxY + 20))
        #expect(reply.viewportUpdateCount > updates, "Leaving the clip must re-evaluate the mount band")
        // The mount and retention bands extend up to two viewports beyond the clip.
        // Leave them both before expecting the short reply to unmount.
        fixture.window.makeFirstResponder(nil)
        let beyondRetentionBand = reply.frame.maxY + 2 * clip.bounds.height + 20
        clip.scroll(to: NSPoint(x: 0, y: beyondRetentionBand))
        #expect(clip.bounds.minY >= beyondRetentionBand - 1)
        if !NSApp.isFullKeyboardAccessEnabled { #expect(reply.mountedSectionViews.isEmpty) }
    }
}
