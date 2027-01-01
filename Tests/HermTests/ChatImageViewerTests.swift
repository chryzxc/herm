import AppKit
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct ChatImageViewerTests {
    @Test func remoteAndDataImagesUseDistinctViewerTabs() async {
        let tabs = SessionMessageTabs()
        let data = "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"
        let first = "https://example.com/image.png?one"
        let second = "https://example.com/image.png?two"
        for path in [data, first, second] {
            ChatMediaAttachmentCard.openAttachment(path, workspace: "session", tabs: tabs)
        }
        let state = tabs.workspace("session")
        #expect(state.tabs.count == 3)
        #expect(state.tabs.first?.content.title == "Image")
        #expect(state.selection == state.tabs.last?.id)
        let decoded = await AttachmentThumbnailLoader.shared.image(at: URL(string: data)!)
        #expect(decoded?.width == 1)
        #expect(decoded?.height == 1)
        let oversized = URL(
            string: "data:image/gif;base64," + String(repeating: "A", count: RichDocument.maximumBytes))!
        #expect(FilePreviewKind(url: oversized) == nil)
    }

    @Test func openingImagesSelectsTheCorrectFileTab() {
        let first = URL(fileURLWithPath: "/tmp/first.png")
        let second = URL(fileURLWithPath: "/tmp/second.png")
        let tabs = SessionMessageTabs()
        ChatMediaAttachmentCard.openAttachment(first.path, workspace: "session", tabs: tabs)
        ChatMediaAttachmentCard.openAttachment(second.path, workspace: "session", tabs: tabs)
        ChatMediaAttachmentCard.openAttachment(first.path, workspace: "session", tabs: tabs)
        let workspace = tabs.workspace("session")
        #expect(workspace.tabs.count == 2)
        #expect(workspace.selection == workspace.tabs.first?.id)
        if case .file(let selected) = workspace.tabs.first?.content {
            #expect(selected == first)
        } else {
            Issue.record("Expected a file preview")
        }
    }

    @Test func zoomScalesFittedImageInsteadOfViewport() {
        let viewport = CGSize(width: 328, height: 618)
        let panorama = FilePreviewZoom.fittedSize(image: CGSize(width: 1000, height: 100), viewport: viewport, scale: 4)
        #expect(abs(panorama.width - 1312) < 0.001)
        #expect(abs(panorama.height - 131.2) < 0.001)
        let tall = FilePreviewZoom.fittedSize(image: CGSize(width: 100, height: 1000), viewport: viewport, scale: 4)
        #expect(abs(tall.width - 247.2) < 0.001)
        #expect(abs(tall.height - 2472) < 0.001)
    }

    @Test func zoomInAndOutAreBounded() {
        var zoom = FilePreviewZoom()
        zoom.increase()
        #expect(zoom.scale > 1)
        zoom.decrease()
        #expect(abs(zoom.scale - 1) < 0.001)
        for _ in 0..<100 { zoom.increase() }
        #expect(zoom.scale == FilePreviewZoom.maximum)
        for _ in 0..<100 { zoom.decrease() }
        #expect(zoom.scale == FilePreviewZoom.minimum)
    }

    @Test func doubleClickTogglesBetweenFitAndEnlarged() {
        var zoom = FilePreviewZoom()
        zoom.toggle()
        #expect(zoom.scale == 2)
        zoom.increase()
        zoom.toggle()
        #expect(zoom.scale == 1)
    }

    @Test func doubleClickZoomsAtThePointerAndDraggingPans() async throws {
        let host = NSHostingView(rootView: PanFixture())
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()

        func find(_ view: NSView) -> ImagePanView? {
            view as? ImagePanView ?? view.subviews.lazy.compactMap(find).first
        }
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat, clicks: Int = 1) throws -> NSEvent {
            try #require(
                NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
        }
        func settle(_ width: CGFloat, _ view: ImagePanView) async throws {
            for _ in 0..<100 where view.frame.width != width {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        let view = try #require(find(host))
        let clip = try #require(view.enclosingScrollView?.contentView)

        // At fit there is nothing to pan.
        view.mouseDown(with: try mouse(.leftMouseDown, 100, 100))
        view.mouseDragged(with: try mouse(.leftMouseDragged, 50, 50))
        #expect(clip.bounds.origin == .zero)

        // The spot 150 pt right and 50 pt down stays under the pointer at twice the size.
        view.mouseDown(with: try mouse(.leftMouseDown, 150, 150, clicks: 2))
        try await settle(400, view)
        #expect(view.frame.width == 400)
        #expect(abs(clip.bounds.minX - 150) < 1)
        #expect(abs(clip.bounds.minY - 50) < 1)

        // Dragging right and down reveals what is left and above, and stops at the edge.
        view.mouseDown(with: try mouse(.leftMouseDown, 100, 100))
        view.mouseDragged(with: try mouse(.leftMouseDragged, 130, 80))
        #expect(abs(clip.bounds.minX - 120) < 1)
        #expect(abs(clip.bounds.minY - 30) < 1)
        view.mouseDragged(with: try mouse(.leftMouseDragged, 900, -900))
        #expect(clip.bounds.origin == .zero)
        view.mouseUp(with: try mouse(.leftMouseUp, 900, -900))

        view.mouseDown(with: try mouse(.leftMouseDown, 100, 100, clicks: 2))
        try await settle(200, view)
        #expect(view.frame.width == 200)
    }
}

private struct PanFixture: View {
    @State private var zoom = FilePreviewZoom()

    var body: some View {
        ScrollView([.horizontal, .vertical], showsIndicators: false) {
            Color.clear
                .frame(width: 200 * zoom.scale, height: 200 * zoom.scale)
                .overlay { ImagePanSurface { zoom.toggle() } }
        }
        .frame(width: 200, height: 200)
    }
}
