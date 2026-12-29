import AppKit
import WebKit

#if PREVIEW_WEBKIT
    @main
    struct WebKitCheck {
        @MainActor static func main() {
            _ = NSApplication.shared
            Task {
                do {
                    let frame = try await exercisePageSafety()
                    let dest = URL(fileURLWithPath: CommandLine.arguments[1])
                    try NSBitmapImageRep(cgImage: frame).representation(using: .png, properties: [:])!.write(to: dest)
                    print("WebKit capture, hidden resource and form guards passed", frame.width, frame.height)
                    exit(0)
                } catch {
                    print(error)
                    exit(1)
                }
            }
            NSApp.run()
        }
    }

    @MainActor
    private func exercisePageSafety() async throws -> CGImage {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("demo-\(UUID()).html")
        try
            "<title>Inventory</title><h2>Inventory</h2><p>Products sorted by name</p><ol><li>Apricot</li><li>Pear</li></ol>"
            .write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addUserScript(
            WKUserScript(
                source: BrowserPageSafety.monitor,
                injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 390, height: 268), configuration: config)
        let window = NSWindow(contentRect: web.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        window.ignoresMouseEvents = true
        window.setFrameOrigin(NSPoint(x: 20, y: 60))
        window.orderFrontRegardless()
        defer {
            web.stopLoading()
            window.orderOut(nil)
        }
        web.loadFileURL(url, allowingReadAccessTo: url)
        for _ in 0..<100 {
            if !web.isLoading, web.title == "Inventory", await BrowserPageSafety.permitsCapture(web) { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        guard let frame = await BrowserPageSafety.frame(web), max(frame.width, frame.height) <= 640 else {
            let state: [Int]? = await BrowserPageSafety.evaluate(
                "[Number(document.hidden), Number(!!window.__hermSafety), Number(document.readyState === 'complete')]",
                on: web)
            let allowed = BrowserCapturePolicy.allows(web.url)
            let detail =
                "Hidden, monitor, ready: \(String(describing: state)); allowed: \(allowed); window: \(window.isVisible)"
            throw NSError(domain: "PreviewCheck", code: 1, userInfo: [NSLocalizedDescriptionKey: detail])
        }
        window.contentView = nil
        try await Task.sleep(for: .milliseconds(100))
        let resources = await BrowserTabResources.inspect(web)
        guard let resources, resources.nodes > 0, resources.idle, await BrowserPageSafety.frame(web) == nil else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        window.contentView = web
        _ = try await web.evaluateJavaScript("document.body.append(document.createElement('input')); 1")
        _ = try await web.evaluateJavaScript(
            "document.querySelector('input').remove(); window.__hermSafety={interactive:false}; 1")
        guard await BrowserPageSafety.frame(web) == nil else { throw CocoaError(.validationMultipleErrors) }
        window.contentView = nil
        guard await BrowserTabResources.inspect(web)?.idle == false else { throw CocoaError(.fileReadNoPermission) }
        return frame
    }
#endif
