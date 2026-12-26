import SwiftUI
import Testing
import WebKit

@testable import Herm

@MainActor
struct FileDocumentPreviewTests {
    @Test func routesDocumentsByType() {
        let fixtures: [(String, FilePreviewKind)] = [
            ("page.HTML", .html), ("index.htm", .html), ("page.xhtml", .html),
            ("guide.md", .markdown), ("photo.HEIC", .image), ("image.png", .image),
            ("notes.pdf", .pdf), ("sheet.xlsx", .quickLook), ("clip.mov", .quickLook),
            ("data.csv", .text), ("config.json", .text), ("app.ts", .text), ("page.html.txt", .text),
        ]
        for (name, expected) in fixtures {
            #expect(FilePreviewKind(url: URL(fileURLWithPath: "/tmp/" + name)) == expected)
        }
        #expect(FilePreviewKind(url: URL(string: "https://example.org/page.html")!) == nil)
    }

    @Test func fileOutputsShareTheDocumentRouteAndLinksStayExternal() {
        let file = ArtifactRecord(value: "/tmp/report.html", sessionID: "s", sessionTitle: "Report", timestamp: .now)
        let link = ArtifactRecord(
            value: "https://example.org/report.html", sessionID: "s", sessionTitle: "Report", timestamp: .now)
        #expect(file.inspectorFileURL?.path == file.value)
        #expect(link.inspectorFileURL == nil)
    }

    @Test func completeHTMLSurvivesTextLimitAndRefresh() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".html")
        defer { try? FileManager.default.removeItem(at: url) }
        let html = "<p>" + String(repeating: "🌱", count: 16000) + "</p>"
        try html.write(to: url, atomically: true, encoding: .utf8)
        let first = try #require(PlanFileCache.shared.preview(at: url, kind: .html, after: nil))
        #expect(first.content == .text(html, truncated: false))
        #expect(PlanFileCache.shared.preview(at: url, kind: .html, after: first.revision) == nil)
        try Data(repeating: 65, count: HermesInlinePreview.maxFileBytes + 1).write(to: url, options: .atomic)
        let next = try #require(PlanFileCache.shared.preview(at: url, kind: .html, after: first.revision))
        #expect(
            next.content == .text(String(repeating: "A", count: ArtifactTextPreview.Content.limit), truncated: true))
    }

    @Test func gatewayKeepsBytesAndRejectsIncompleteResponses() async throws {
        let bytes = Data([0, 1, 2])
        let value = "data:application/octet-stream;base64," + bytes.base64EncodedString()
        #expect(try HermesGatewayFileRoutes.previewData(["size": 3, "data_url": value]) == bytes)
        #expect(throws: (any Error).self) {
            try HermesGatewayFileRoutes.previewData(["size": 2, "data_url": value])
        }
        let body = "<h1>Remote</h1>\n"
        guard case .text(let text) = try await GatewayFilePreviewView.Content.decode(Data(body.utf8), kind: .html)
        else {
            Issue.record("Missing HTML")
            return
        }
        #expect(text == body)
        guard case .unavailable = try await GatewayFilePreviewView.Content.decode(bytes, kind: .pdf)
        else {
            Issue.record("Invalid PDF accepted")
            return
        }
    }

    @Test func htmlMountsOfflineViewerUnlessTruncated() async throws {
        func web(_ view: NSView) -> WKWebView? {
            if let web = view as? WKWebView { return web }
            for child in view.subviews {
                if let result = web(child) { return result }
            }
            return nil
        }
        for truncated in [false, true] {
            let host = NSHostingView(
                rootView: FileDocumentPreview(
                    kind: .html, text: "<h1>Report</h1>", showsSource: .constant(false), sourceOnly: truncated
                ) {
                    Text("Source")
                })
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
                styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.orderOut(nil) }
            host.layoutSubtreeIfNeeded()
            if truncated {
                #expect(web(host) == nil)
            } else {
                let viewer = try #require(web(host))
                #expect(!viewer.configuration.websiteDataStore.isPersistent)
                for _ in 0..<150 {
                    if viewer.url != nil && !viewer.isLoading { break }
                    try await Task.sleep(for: .milliseconds(20))
                }
                #expect(viewer.url?.scheme == "herm-generated")
                let source = try await viewer.evaluateJavaScript("document.querySelector('iframe').srcdoc") as? String
                #expect(source?.contains("<h1>Report</h1>") == true)
                #expect(source?.contains("--herm-background") == false)
            }
        }
    }
}
