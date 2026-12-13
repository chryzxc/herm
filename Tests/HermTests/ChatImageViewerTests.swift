import Foundation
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
}
