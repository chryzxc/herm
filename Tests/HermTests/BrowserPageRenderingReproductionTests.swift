import AppKit
import Testing
import os

@testable import Herm

@MainActor
struct BrowserPageRenderingReproductionTests {
    @Test func becomingVisibleReplaysCachedFrameAndPointer() throws {
        let browser = AgentBrowser(profileID: "cached-replay")
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        let canvas = AgentBrowserCanvas(frame: container.bounds)
        let hidden = AgentBrowserCanvas(frame: container.bounds)
        canvas.browser = browser
        hidden.browser = browser
        container.addSubview(canvas)
        container.addSubview(hidden)
        let window = NSWindow(contentRect: container.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = container
        defer { window.contentView = nil }
        let cachedImage = try frame()
        browser.receiveFrame(cachedImage, css: NSSize(width: 1280, height: 800))
        browser.updatePointer(AgentPointer(kind: .down, point: CGPoint(x: 640, y: 400)))
        hidden.surfaceVisible = false
        let visibleLayer = try #require(canvas.subviews.first?.layer)
        let hiddenLayer = try #require(hidden.subviews.first?.layer)
        #expect(hiddenLayer.contents == nil)
        let images = try (0..<8).map { _ in
            try frame()
        }
        var visibleChanges = 0
        var hiddenChanges = 0
        for image in images {
            browser.receiveFrame(image, css: NSSize(width: 1280, height: 800))
            if let shown = visibleLayer.contents, ObjectIdentifier(shown as CFTypeRef) == ObjectIdentifier(image) {
                visibleChanges += 1
            }
            if hiddenLayer.contents != nil { hiddenChanges += 1 }
        }
        print("FRAME WORK visible=\(visibleChanges) hidden=\(hiddenChanges)")
        #expect(visibleChanges == 8)
        #expect(hiddenChanges == 0)
        #expect(browser.viewers == 1)
        let latest = try #require(browser.lastFrame?.image)
        #expect(ObjectIdentifier(latest) == ObjectIdentifier(images[7]))
        let replayImage = try frame()
        browser.receiveFrame(replayImage, css: NSSize(width: 1280, height: 2000))
        let replayPoint = CGPoint(x: 320, y: 1000)
        browser.updatePointer(AgentPointer(kind: .move, point: replayPoint))
        hidden.setFrameSize(NSSize(width: 500, height: 400))
        hidden.surfaceVisible = true
        #expect(hidden.pageRect.width == 256)
        #expect(hidden.pageRect.height == 400)
        let shown = try #require(hiddenLayer.contents)
        #expect(CFGetTypeID(shown as CFTypeRef) == CGImage.typeID)
        #expect(ObjectIdentifier(shown as CFTypeRef) == ObjectIdentifier(replayImage))
        #expect(browser.panelSize == hidden.bounds.size)
        #expect(browser.lastPointer?.kind == .move)
        let cursor = try #require(hidden.subviews.compactMap { $0 as? AgentCursorView }.first)
        #expect(!cursor.isHidden)
        #expect(browser.lastPointer?.point == replayPoint)
        #expect(
            cursor.frame.origin
                == CGPoint(
                    x: hidden.pageRect.minX + 64 - AgentCursorView.tip.x,
                    y: hidden.pageRect.minY + 200 - AgentCursorView.tip.y))
        let next = try frame()
        browser.receiveFrame(next, css: NSSize(width: 1280, height: 800))
        #expect(ObjectIdentifier(try #require(visibleLayer.contents) as CFTypeRef) == ObjectIdentifier(next))
        #expect(ObjectIdentifier(try #require(hiddenLayer.contents) as CFTypeRef) == ObjectIdentifier(next))
        hidden.isHidden = true
        let other = AgentBrowser(profileID: "hidden-rebind")
        other.receiveFrame(cachedImage, css: NSSize(width: 1280, height: 800))
        hidden.browser = other
        #expect(hiddenLayer.contents == nil)
        #expect(other.viewers == 0)
        hidden.isHidden = false
        #expect(other.viewers == 1)
        #expect(ObjectIdentifier(try #require(hiddenLayer.contents) as CFTypeRef) == ObjectIdentifier(cachedImage))
    }

    @Test func hiddenCanvasDoesNotReceivePageFieldEvents() {
        let browser = AgentBrowser(profileID: "hidden-page-events")
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        let visible = AgentBrowserCanvas(frame: container.bounds)
        let hidden = AgentBrowserCanvas(frame: container.bounds)
        hidden.surfaceVisible = false
        visible.browser = browser
        hidden.browser = browser
        container.addSubview(visible)
        container.addSubview(hidden)
        let window = NSWindow(contentRect: container.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = container
        defer { window.contentView = nil }
        let range = NSRange(location: 0, length: 0)
        let hiddenBefore = hidden.firstRect(forCharacterRange: range, actualRange: nil)
        let visibleBefore = visible.firstRect(forCharacterRange: range, actualRange: nil)
        browser.pageEventUpdates.send(.field(CGRect(x: 100, y: 120, width: 200, height: 40)))
        #expect(hidden.firstRect(forCharacterRange: range, actualRange: nil) == hiddenBefore)
        #expect(visible.firstRect(forCharacterRange: range, actualRange: nil) != visibleBefore)
    }

    @Test func hiddenCanvasDoesNotStealTheFirstVisibleFrame() throws {
        let browser = AgentBrowser(profileID: "render-reproduction")
        let first = AgentBrowserCanvas(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        first.browser = browser
        let second = AgentBrowserCanvas(frame: first.frame)
        second.surfaceVisible = false
        second.browser = browser
        let window = NSWindow(
            contentRect: first.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = first
        defer { window.contentView = nil }
        let image = try frame()
        browser.frameUpdates.send((image, NSSize(width: 1280, height: 800)))
        let page = try #require(first.subviews.first)
        print("REPRO visible viewers=\(browser.viewers) visibleHasFrame=\(page.layer?.contents != nil)")
        #expect(page.layer?.contents != nil)
    }

    @Test func returningToASessionCanvasUpdatesItsStaleFrameGeometry() throws {
        let browser = AgentBrowser(profileID: "return-reproduction")
        let first = AgentBrowserCanvas(frame: NSRect(x: 0, y: 0, width: 640, height: 1000))
        first.browser = browser
        let window = NSWindow(
            contentRect: first.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = first
        defer { window.contentView = nil }
        let image = try frame()
        browser.frameUpdates.send((image, NSSize(width: 1280, height: 2000)))
        let second = AgentBrowserCanvas(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        second.browser = browser
        window.contentView = second
        first.surfaceVisible = false
        second.surfaceVisible = true
        browser.frameUpdates.send((image, NSSize(width: 1280, height: 800)))
        window.contentView = first
        second.surfaceVisible = false
        first.surfaceVisible = true
        first.setFrameSize(NSSize(width: 640, height: 400))
        browser.frameUpdates.send((image, NSSize(width: 1280, height: 800)))
        print("REPRO returned panel=\(first.bounds.size) visiblePage=\(first.pageRect)")
        #expect(first.pageRect.width == 640)
        #expect(first.pageRect.height == 400)
        second.browser = nil
        browser.frameUpdates.send((image, NSSize(width: 1000, height: 800)))
        #expect(first.pageRect.width == 500)
    }

    @Test func hiddenCanvasResizeDoesNotOverrideTheVisibleViewport() {
        let browser = AgentBrowser(profileID: "hidden-metrics")
        let visible = AgentBrowserCanvas(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        visible.browser = browser
        let window = NSWindow(
            contentRect: visible.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = visible
        defer { window.contentView = nil }
        let hidden = AgentBrowserCanvas(frame: .zero)
        hidden.surfaceVisible = false
        hidden.browser = browser
        hidden.setFrameSize(NSSize(width: 320, height: 1000))
        print("REPRO visible panel=\(visible.bounds.size) sharedViewport=\(browser.panelSize)")
        #expect(browser.panelSize == visible.bounds.size)
    }

    @Test func liveResizeFitsTheExistingFrameAndReportsTheReleasedViewport() {
        let browser = AgentBrowser(profileID: "resizing-canvas")
        let initial = CGSize(width: 640, height: 400)
        let canvas = AgentBrowserCanvas(frame: CGRect(origin: .zero, size: initial))
        let window = NSWindow(contentRect: canvas.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        canvas.browser = browser
        window.contentView = canvas
        defer { window.contentView = nil }

        canvas.isHostResizing = true
        canvas.setFrameSize(CGSize(width: 480, height: 400))
        canvas.setFrameSize(CGSize(width: 320, height: 360))

        #expect(canvas.pageRect.width <= 320)
        #expect(browser.panelSize == initial)

        canvas.isHostResizing = false

        #expect(browser.panelSize == CGSize(width: 320, height: 360))
    }

    @Test func unchangedCanvasUpdatesLeaveTheOtherWindowsViewportAlone() {
        let browser = AgentBrowser(profileID: "shared-viewport")
        let first = AgentBrowserCanvas(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let second = AgentBrowserCanvas(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        first.browser = browser
        second.browser = browser
        let firstWindow = NSWindow(contentRect: first.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let secondWindow = NSWindow(
            contentRect: second.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        firstWindow.contentView = first
        secondWindow.contentView = second
        defer {
            firstWindow.contentView = nil
            secondWindow.contentView = nil
        }
        #expect(browser.viewers == 2)
        for _ in 0..<30 {
            first.surfaceVisible = true
            first.setFrameSize(first.frame.size)
        }
        #expect(browser.panelSize == second.frame.size)
        first.setFrameSize(CGSize(width: 630, height: 400))
        #expect(browser.panelSize == first.frame.size)
        first.surfaceVisible = false
        first.setFrameSize(CGSize(width: 650, height: 400))
        #expect(browser.panelSize.width == 630)
        first.surfaceVisible = true
        #expect(browser.panelSize.width == 650)
    }

    @Test func liveChromiumFramesFillTheDesktopPreviewAfterResizing() async throws {
        try await withIsolatedChromium { cdp, session in
            try await verifyResizedPreview(cdp, session: session)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HERM_BROWSER_SCROLL_PROFILE"] == "1"))
    func scrollDensePageWithOtherTabsOpen() async throws {
        try await withIsolatedChromium { cdp, sid in
            let html = """
                <style>body{margin:0;font:15px system-ui;background:#f8f9fb;color:#19324c}
                header{position:sticky;top:0;background:#18364d;color:white;padding:12px}
                article{display:grid;grid-template-columns:90px 2fr 1fr;gap:12px;padding:9px;border-bottom:1px solid #aaa}
                code{color:#405d29}svg{width:88px;height:40px}</style><header>Build activity</header>
                <main></main><script>
                document.querySelector('main').innerHTML=Array.from({length:1800},(_,i)=>
                  '<article><svg viewBox="0 0 88 40"><path fill="none" stroke="hsl('+i%360+' 60% 40%)" d="M0 30 Q18 '+
                  i%35+' 30 24 T58 17 T88 7"/></svg><div><b>Build '+i+'</b><br>Checked files, comments and generated output.</div>'+
                  '<code>change.'+i+'.swift &nbsp; +'+i%29+' &minus;'+i%11+'</code></article>').join('');
                </script>
                """
            let url = "data:text/html;base64," + Data(html.utf8).base64EncodedString()
            for _ in 0..<3 { _ = try await cdp.send("Target.createTarget", ["url": url, "background": true]) }
            let size = CGSize(width: 960, height: 540)
            let pixels = CGSize(width: 1920, height: 1080)
            _ = try await cdp.send(
                "Emulation.setDeviceMetricsOverride",
                ["width": 960, "height": 540, "deviceScaleFactor": 2, "mobile": false], session: sid)
            _ = try await cdp.send("Page.navigate", ["url": url], session: sid)
            @MainActor func value(_ expression: String) async throws -> Double? {
                let reply = try await cdp.send(
                    "Runtime.evaluate", ["expression": expression, "returnByValue": true], session: sid)
                return (reply["result"] as? [String: Any])?["value"] as? Double
            }
            for _ in 0..<100 {
                if try await value("document.querySelectorAll('article').length") == 1800 { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(try await value("document.querySelectorAll('article').length") == 1800)
            let browser = AgentBrowser(profileID: "scroll-replay")
            let canvas = AgentBrowserCanvas(frame: CGRect(origin: .zero, size: size))
            let window = NSWindow(contentRect: canvas.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = canvas
            canvas.browser = browser
            defer { window.contentView = nil }
            var arrivals: [TimeInterval] = []
            var raster = CGSize.zero
            cdp.onEvent = { method, params, session in
                guard method == "Page.screencastFrame", session == sid,
                    let frame = params["decodedFrame"] as? CDPConnection.Frame
                else { return }
                raster = CGSize(width: frame.image.width, height: frame.image.height)
                browser.receiveFrame(frame.image, css: size)
                arrivals.append(ProcessInfo.processInfo.systemUptime)
            }
            _ = try await cdp.send(
                "Page.startScreencast", AgentBrowser.screencastParameters(pixelSize: pixels), session: sid)
            defer { cdp.fire("Page.stopScreencast", session: sid) }
            for _ in 0..<100 where arrivals.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
            try #require(!arrivals.isEmpty)
            arrivals.removeAll()
            let wheelSteps = 240
            for _ in 0..<wheelSteps {
                cdp.fire(
                    "Input.dispatchMouseEvent", ["type": "mouseWheel", "x": 480, "y": 270, "deltaX": 0, "deltaY": 24],
                    session: sid)
                try await Task.sleep(for: .milliseconds(8))
            }
            for _ in 0..<100 {
                if try await value("scrollY") == Double(24 * wheelSteps) { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(try await value("scrollY") == Double(24 * wheelSteps))
            try #require(arrivals.count > 2)
            let gaps = zip(arrivals, arrivals.dropFirst()).map { ($1 - $0) * 1_000 }.sorted()
            print(
                "browser_scroll tabs=4 rows=1800 inputs=\(wheelSteps) frames=\(arrivals.count) raster=\(raster) gap_p50_ms=\(gaps[gaps.count / 2]) gap_p95_ms=\(gaps[Int(Double(gaps.count - 1) * 0.95)])"
            )
            _ = try await cdp.send("Page.stopScreencast", session: sid)
            let screenshot = try await cdp.send(
                "Page.captureScreenshot", ["format": "jpeg", "quality": 85], session: sid)
            let jpeg = try #require(screenshot["data"] as? String)
            try await replayFrameBurst(jpeg)
        }
    }

    /// Hold the UI while the socket receives a burst, as happens during a busy window layout.
    private func replayFrameBurst(_ jpeg: String) async throws {
        let next = OSAllocatedUnfairLock<CDPConnection.ReceiveCompletion?>(initialState: nil)
        var processed = 0
        var displayed: [Int] = []
        let connection = CDPConnection(
            receive: { callback in next.withLock { $0 = callback } },
            writer: .init { _, _ in }, cancel: {}, onReceiveProcessed: { processed += $0 })
        defer { connection.close() }
        connection.fire("Page.startScreencast", session: "scroll")
        connection.onEvent = { _, params, _ in
            if let id = params["sessionId"] as? Int { displayed.append(id) }
        }
        let messages = try (1...48).map { id in
            let object: [String: Any] = [
                "method": "Page.screencastFrame", "sessionId": "scroll", "params": ["sessionId": id, "data": jpeg],
            ]
            return URLSessionWebSocketTask.Message.data(try JSONSerialization.data(withJSONObject: object))
        }
        let finished = DispatchSemaphore(value: 0)
        let start = ProcessInfo.processInfo.systemUptime
        DispatchQueue.global(qos: .userInitiated).async {
            for message in messages {
                let callback = next.withLock { slot in
                    defer { slot = nil }
                    return slot
                }
                callback?(.success(message))
            }
            finished.signal()
        }
        func waitForSocket() throws {
            try #require(finished.wait(timeout: .now() + 10) == .success)
        }
        try waitForSocket()
        let ingress = (ProcessInfo.processInfo.systemUptime - start) * 1_000
        for _ in 0..<200 where processed < messages.count { try await Task.sleep(for: .milliseconds(5)) }
        #expect(processed == messages.count)
        #expect(displayed == [48])
        print(
            "browser_burst frames=\(messages.count) jpeg_base64_bytes=\(jpeg.utf8.count) ingress_ms=\(ingress) displayed=\(displayed.count)"
        )
    }

    private func withIsolatedChromium(_ body: (CDPConnection, String) async throws -> Void) async throws {
        let executable = URL(fileURLWithPath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            Issue.record("Local Chrome unavailable for browser rendering reproduction")
            return
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("herm-render-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let chrome = Process()
        chrome.executableURL = executable
        chrome.arguments = [
            "--headless=new", "--remote-debugging-port=0", "--user-data-dir=\(root.path)",
            "--force-device-scale-factor=2",
            "--no-first-run", "--no-default-browser-check", "about:blank",
        ]
        chrome.standardOutput = FileHandle.nullDevice
        chrome.standardError = FileHandle.nullDevice
        try chrome.run()
        defer {
            chrome.terminate()
            chrome.waitUntilExit()
        }
        let portFile = root.appendingPathComponent("DevToolsActivePort")
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: portFile.path) {
            try await Task.sleep(for: .milliseconds(25))
        }
        let lines = try String(contentsOf: portFile, encoding: .utf8).split(separator: "\n")
        try #require(lines.count >= 2)
        let url = try #require(URL(string: "ws://127.0.0.1:\(lines[0])\(lines[1])"))
        let cdp = CDPConnection(url: url)
        defer { cdp.close() }
        let target = try await cdp.send("Target.createTarget", ["url": "about:blank"])
        let targetID = try #require(target["targetId"] as? String)
        let attached = try await cdp.send("Target.attachToTarget", ["targetId": targetID, "flatten": true])
        let session = try #require(attached["sessionId"] as? String)
        try await body(cdp, session)
    }

    private func verifyResizedPreview(_ cdp: CDPConnection, session: String) async throws {
        let browser = AgentBrowser(profileID: "render-metrics")
        browser.presetWidth = 1280
        let canvas = AgentBrowserCanvas(frame: .zero)
        canvas.browser = browser
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 400),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = canvas
        defer { window.contentView = nil }
        var frames = 0
        var reportedSize = CGSize.zero
        var reportedPixels = CGSize.zero
        var stream: BrowserScreencast?
        cdp.onEvent = { method, params, eventSession in
            guard method == "Page.screencastFrame", eventSession == session,
                let decoded = params["decodedFrame"] as? CDPConnection.Frame,
                let metadata = params["metadata"] as? [String: Any],
                let width = metadata["deviceWidth"] as? Double,
                let height = metadata["deviceHeight"] as? Double
            else { return }
            let css = CGSize(width: width, height: height)
            let pixels = CGSize(width: decoded.image.width, height: decoded.image.height)
            switch stream?.receive(cssSize: css, pixelSize: pixels) {
            case .display: break
            case .restart:
                if let stream {
                    cdp.fire("Page.stopScreencast", session: session)
                    cdp.fire(
                        "Page.startScreencast", AgentBrowser.screencastParameters(pixelSize: stream.viewport.pixelSize),
                        session: session)
                }
                return
            case .ignore, nil: return
            }
            reportedSize = css
            reportedPixels = pixels
            frames += 1
            browser.frameUpdates.send((decoded.image, reportedSize))
        }
        _ = try await cdp.send("Page.enable", session: session)
        _ = try await cdp.send(
            "Page.navigate",
            ["url": "data:text/html,<style>html,body{margin:0;width:100%;height:100%;background:rgb(255,0,0)}</style>"],
            session: session)
        let sizes = [NSSize(width: 640, height: 400), NSSize(width: 900, height: 500)]
        for (index, size) in sizes.enumerated() {
            canvas.setFrameSize(size)
            browser.resize(to: size, scale: 2)
            let viewport = browser.captureViewportSize
            let pixels = browser.screencastPixelSize(for: viewport)
            let previous = frames
            _ = try await cdp.send(
                "Emulation.setDeviceMetricsOverride",
                [
                    "width": Int(viewport.width), "height": Int(viewport.height), "deviceScaleFactor": 2,
                    "screenWidth": Int(viewport.width), "screenHeight": Int(viewport.height), "mobile": false,
                ], session: session)
            _ = try await cdp.send("Page.getLayoutMetrics", session: session)
            if index > 0 { _ = try await cdp.send("Page.stopScreencast", session: session) }
            stream = BrowserScreencast(
                sessionID: session,
                viewport: BrowserScreencast.Viewport(
                    cssSize: viewport, pixelSize: pixels, backingScale: 2, isMobile: false))
            _ = try await cdp.send(
                "Page.startScreencast", AgentBrowser.screencastParameters(pixelSize: pixels), session: session)
            for _ in 0..<200 {
                if frames > previous, reportedSize == viewport { break }
                try await Task.sleep(for: .milliseconds(25))
            }
            let page = try #require(canvas.subviews.first)
            print("REPRO panel=\(size) requested=\(viewport) metadata=\(reportedSize)")
            print("REPRO page=\(page.frame) frames=\(frames)")
            #expect(frames > previous)
            #expect(reportedSize == viewport)
            #expect(reportedPixels.width <= pixels.width)
            #expect(reportedPixels.height <= pixels.height)
            // After retrying, Chrome can send a correctly proportioned frame at its native CSS resolution.
            let minimumArea = min(pixels.width * pixels.height, viewport.width * viewport.height)
            #expect(reportedPixels.width * reportedPixels.height >= minimumArea * 0.99)
            #expect(abs(canvas.pageRect.width - size.width) < 1)
            #expect(abs(canvas.pageRect.height - size.height) < 1)
            #expect(page.layer?.contents != nil)
        }
    }

    private func frame() throws -> CGImage {
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 20, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
        let pixels = try #require(bitmap.bitmapData)
        for y in 0..<20 {
            for x in 0..<32 {
                let offset = y * bitmap.bytesPerRow + x * 4
                pixels[offset] = 255
                pixels[offset + 1] = 0
                pixels[offset + 2] = 0
                pixels[offset + 3] = 255
            }
        }
        return try #require(bitmap.cgImage)
    }
}
