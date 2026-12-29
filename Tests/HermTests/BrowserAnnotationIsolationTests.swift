import AppKit
import SwiftUI
import Testing
import WebKit

@testable import Herm

@MainActor
struct BrowserAnnotationIsolationTests {
    @Test func pageScriptsCannotForgeSelectionsOrCancelAnnotationMode() async throws {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addUserScript(
            WKUserScript(
                source: "window.__posts = []; window.hermAnnotate = s => window.__posts.push(s);\n"
                    + BrowserAnnotation.script,
                injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 200), configuration: config)
        let window = NSWindow(contentRect: web.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.orderFront(nil)
        window.makeFirstResponder(web)
        defer {
            web.stopLoading()
            window.orderOut(nil)
        }
        web.loadHTMLString("<button id='target'>Page-controlled content</button>", baseURL: nil)
        var ready = false
        for _ in 0..<100 {
            ready =
                (try? await integer("Number(!!window.__hermAnnotate)", in: web)) == 1
            if ready { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(ready)
        _ = try await integer("window.__hermAnnotate.setEnabled(true, null, '\(UUID())', 8); 1", in: web)
        _ = try await web.evaluateJavaScript(
            """
            document.querySelector('#target').dispatchEvent(new MouseEvent('click', {bubbles:true, metaKey:true}));
            window.dispatchEvent(new KeyboardEvent('keydown', {key:'Escape', bubbles:true}));
            """)
        try await Task.sleep(for: .milliseconds(100))
        let posts = try await integer("window.__posts.length", in: web)
        #expect(posts == 0)
    }

    @Test func trustedClicksRestoreMarkersAndStageOnlyTheEditedSelection() async throws {
        let model = DockModel(initialSessionID: "web-review", loadArchives: false)
        defer {
            model.clearPendingImages()
            model.shutdown()
        }
        let key = try #require(model.browserSessionKey)
        let controller = BrowserController(key: key, dataStore: .nonPersistent())
        controller.model = model
        let web = controller.web
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 220), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = web
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.orderFront(nil)
        window.makeFirstResponder(web)
        defer {
            web.stopLoading()
            window.orderOut(nil)
        }
        let html = """
            <title>Review fixture</title>
            <style>
                button { position:fixed; left:20px; top:30px; width:120px; height:40px; font:14px system-ui; }
                #preview { top:90px; }
            </style>
            <button id="save">Save</button><button id="preview">Preview</button>
            """
        let url = try #require(URL(string: "data:text/html;base64," + Data(html.utf8).base64EncodedString()))
        web.load(URLRequest(url: url))
        for _ in 0..<150 where web.isLoading || controller.pageTitle.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(controller.pageTitle == "Review fixture")
        controller.annotating = true
        let page = controller.reviewPins.pageID
        let ready = try await integer("Number(!!window.__hermAnnotate)", in: web)
        try #require(ready == 1)
        try click(at: NSPoint(x: 50, y: 170), in: window, modifiers: .command)
        for _ in 0..<150 where controller.reviewPins.pins.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
        }
        let pin = try #require(controller.reviewPins.pins.first)
        #expect(pin.annotation.text == "Save")
        #expect(pin.id == 1)
        try click(at: NSPoint(x: 50, y: 110), in: window, modifiers: .command)
        for _ in 0..<150 where controller.reviewPins.pins.count < 2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        let pins = controller.reviewPins
        try #require(pins.pins.count == 2)
        #expect(pins.selected == 2)
        #expect(model.attachedContexts.isEmpty && model.pendingImages.isEmpty && !model.isSending)
        controller.annotating = false
        controller.annotating = true
        #expect(controller.reviewPins.pageID == page)
        // The marker overlaps the top right of the saved button.
        _ = try await integer("Number(!!window.__hermAnnotate)", in: web)
        try click(at: NSPoint(x: 140, y: 190), in: window)
        for _ in 0..<100 where !controller.reviewPins.reviewing {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(pins.reviewing && pins.selected == 1)
        pins.edit(1, comment: "Make Save more prominent")
        pins.include(1, false)
        pins.selected = 2
        pins.edit(2, comment: "Align with the title")
        try await renderIfRequested(controller, web: web, model: model)
        #expect(controller.stageReview(in: model))
        #expect(!controller.annotating && !pins.reviewing && pins.pins.map(\.id) == [1])
        let staged = try #require(model.attachedContexts.first)
        #expect(staged.body.contains("Align with the title") && !staged.body.contains("Make Save"))
        #expect(!model.isSending)
        controller.webView(web, didStartProvisionalNavigation: nil)
        #expect(pins.pins.first?.detached == true && !pins.reviewing)
        #expect(pins.pins.first?.screenshot == false)
        #expect(model.attachedContexts.first?.id == staged.id)
        for attachment in model.pendingImages { try await attachment.waitForStaging() }
    }

    private func renderIfRequested(_ controller: BrowserController, web: WKWebView, model: DockModel) async throws {
        guard let directory = ProcessInfo.processInfo.environment["HERM_BROWSER_UI_DIR"] else { return }
        let root = URL(fileURLWithPath: directory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let page = try await web.takeSnapshot(configuration: nil)
        let image = try #require(page.cgImage(forProposedRect: nil, context: nil, hints: nil))
        try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
            .write(to: root.appendingPathComponent("browser-pins.png"))
        let editor = BrowserReviewEditor(pins: controller.reviewPins, host: controller, model: model).dockThemedRoot()
        let host = NSHostingView(rootView: editor)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(120))
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:]))
            .write(to: root.appendingPathComponent("browser-review.png"))
    }

    private func click(at location: NSPoint, in window: NSWindow, modifiers: NSEvent.ModifierFlags = []) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: location, modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
    }

    private func integer(_ script: String, in web: WKWebView) async throws -> Int {
        try await withCheckedThrowingContinuation { continuation in
            web.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
                continuation.resume(with: result.map { ($0 as? NSNumber)?.intValue ?? -1 })
            }
        }
    }

}
