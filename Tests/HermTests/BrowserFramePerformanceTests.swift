import AppKit
import Combine
import Foundation
import Testing
import os

@testable import Herm

@MainActor
struct BrowserFramePerformanceTests {
    @Test func wheelBurstsPreserveDistanceReversalsAndButtonOrder() throws {
        let sent = OSAllocatedUnfairLock(initialState: [String]())
        let writer = CDPConnection.Writer { text, _ in sent.withLock { $0.append(text) } }
        let connection = CDPConnection(receive: { _ in }, writer: writer, cancel: {})
        defer { connection.close() }
        for dy in [1, 2, 3, -2] {
            connection.fire(
                "Input.dispatchMouseEvent",
                ["type": "mouseWheel", "x": 1, "y": 2, "modifiers": 0, "deltaX": 0, "deltaY": dy],
                session: "tab")
        }
        connection.fire("Input.dispatchMouseEvent", ["type": "mousePressed"], session: "tab")
        let events = try sent.withLock { $0 }.map { text in
            let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
            return try #require(object?["params"] as? [String: Any])
        }
        #expect(events.compactMap { $0["deltaY"] as? Int } == [1, 5, -2])
        #expect(events.last?["type"] as? String == "mousePressed")
    }

    @Test func resizedStreamWaitsForTheNewViewportAndRetriesAStaleRasterOnce() {
        let css = CGSize(width: 900, height: 700)
        let pixels = CGSize(width: 1632, height: 1269)
        let viewport = BrowserScreencast.Viewport(cssSize: css, pixelSize: pixels, backingScale: 2, isMobile: false)
        var stream = BrowserScreencast(sessionID: "resizing", viewport: viewport)

        #expect(stream.receive(cssSize: CGSize(width: 432, height: 780), pixelSize: pixels) == .ignore)
        #expect(stream.receive(cssSize: css, pixelSize: CGSize(width: 864, height: 672)) == .restart)
        #expect(stream.receive(cssSize: css, pixelSize: CGSize(width: 864, height: 1269)) == .ignore)
        #expect(stream.receive(cssSize: css, pixelSize: pixels) == .display)
    }

    @Test func aCorrectlyProportionedFrameIsUsableAfterOneRetry() {
        let css = CGSize(width: 900, height: 700)
        let viewport = BrowserScreencast.Viewport(
            cssSize: css, pixelSize: CGSize(width: 1632, height: 1269), backingScale: 2, isMobile: false)
        var stream = BrowserScreencast(sessionID: "fallback", viewport: viewport)
        let smaller = CGSize(width: 864, height: 672)
        #expect(stream.receive(cssSize: css, pixelSize: smaller) == .restart)
        #expect(stream.receive(cssSize: css, pixelSize: smaller) == .display)
    }

    @Test func screencastMatchesSmallPanesAndBoundsLargeFrames() {
        let browser = AgentBrowser(profileID: "frame-size")
        browser.resize(to: CGSize(width: 640, height: 400), scale: 2)
        let native = CGSize(width: 1280, height: 800)
        #expect(browser.screencastPixelSize(for: browser.captureViewportSize) == native)

        browser.presetWidth = 1280
        #expect(browser.captureViewportSize == native)
        #expect(browser.screencastPixelSize(for: browser.captureViewportSize) == native)

        browser.presetWidth = 0
        browser.resize(to: native, scale: 2)
        let pixels = browser.screencastPixelSize(for: browser.captureViewportSize)
        #expect(browser.captureViewportSize == native)
        #expect(pixels.width > native.width)
        #expect(pixels.width * pixels.height <= 1920 * 1080)
        #expect(abs(pixels.width / pixels.height - native.width / native.height) < 0.002)
    }

    @Test func frameAndRuntimeEventsDoNotPublishNavigationChanges() {
        let browser = AgentBrowser(profileID: "frame-publications")
        var publications = 0
        let subscription = browser.objectWillChange.sink { publications += 1 }
        defer { subscription.cancel() }
        for _ in 0..<120 {
            browser.receiveNavigation("Page.screencastFrame", params: [:])
            browser.receiveNavigation("Runtime.consoleAPICalled", params: [:])
        }
        #expect(publications == 0)
        let failure: [String: Any] = ["frame": ["unreachableUrl": "https://example.invalid"]]
        browser.receiveNavigation("Page.frameNavigated", params: failure)
        #expect(publications == 1)
        #expect(browser.navigation.error != nil)
        browser.receiveNavigation("Page.frameNavigated", params: failure)
        #expect(publications == 1)
    }

    @Test func repeatedTargetInfoPublishesOnlyRealChanges() {
        let browser = AgentBrowser(profileID: "target-publications")
        var publications = 0
        let subscription = browser.objectWillChange.sink { publications += 1 }
        defer { subscription.cancel() }
        func info(_ title: String) -> [String: Any] {
            ["targetInfo": ["type": "page", "targetId": "tab", "title": title, "url": "https://example.com/"]]
        }
        browser.handle("Target.targetCreated", info("Example"), nil)
        #expect(publications == 1)
        for _ in 0..<20 { browser.handle("Target.targetInfoChanged", info("Example"), nil) }
        #expect(publications == 1)
        browser.handle("Target.targetInfoChanged", info("Example, renamed"), nil)
        #expect(publications == 2)
        #expect(browser.pages.map(\.title) == ["Example, renamed"])
    }

    /// Chat deltas publish on `DockModel` many times a second; the Browser tab must not redraw for them.
    @Test func browserViewsDoNotObserveTheChatModel() {
        let model = DockModel(initialSessionID: "browser-observation")
        let workspace = SessionBrowserWorkspace(
            key: SessionBrowserKey(profileID: nil, sessionID: "browser-observation"))
        let views: [Any] = [
            SessionBrowserView(model: model, workspace: workspace),
            AgentBrowserPane(browser: workspace.agent, model: model),
        ]
        for view in views {
            let stored = Mirror(reflecting: view).children.first { $0.label == "model" || $0.label == "_model" }
            #expect(stored?.label == "model")
            #expect(stored?.value is DockModel)
        }
    }

    @Test func losslessFramesDecodeAwayFromTheMainActor() async throws {
        let base64 = try losslessFramePayload()
        let event: [String: Any] = [
            "method": "Page.screencastFrame", "sessionId": "visible",
            "params": ["data": base64, "sessionId": 12],
        ]
        let message = URLSessionWebSocketTask.Message.data(try JSONSerialization.data(withJSONObject: event))
        let discarded = CDPConnection.decode(message) { _ in false }?["params"] as? [String: Any]
        #expect(discarded?["data"] == nil)
        #expect(discarded?["frameSource"] == nil)
        #expect(discarded?["sessionId"] as? Int == 12)
        let accepted = CDPConnection.decode(message) { $0 == "visible" }?["params"] as? [String: Any]
        #expect((accepted?["frameSource"] as? CDPConnection.FrameSource)?.pixelSize.width == 32)
        #expect(accepted?["decodedFrame"] == nil)
        #expect(
            AgentBrowser.screencastParameters(pixelSize: CGSize(width: 32, height: 16))["everyNthFrame"] as? Int == 1)

        let decoded = await Task.detached { CDPConnection.FrameSource(base64: base64)?.decode()?.image }.value
        let image = try #require(decoded)
        #expect(image.width == 32)
        #expect(image.height == 16)
        let pixel = try #require(NSBitmapImageRep(cgImage: image).colorAt(x: 0, y: 0))
        #expect(pixel.redComponent == 1)
        #expect(pixel.greenComponent == 0)
        #expect(CDPConnection.FrameSource(base64: "invalid base64") == nil)
        #expect(CDPConnection.FrameSource(base64: Data("not an image".utf8).base64EncodedString()) == nil)
    }

    @Test func frameCreditPrecedesPayloadHandling() throws {
        let base64 = try losslessFramePayload()
        let enqueued = OSAllocatedUnfairLock(initialState: [String]())
        let writer = CDPConnection.Writer { text, _ in enqueued.withLock { $0.append(text) } }
        func commands() throws -> [WireCommand] {
            try enqueued.withLock { $0 }.map { try JSONDecoder().decode(WireCommand.self, from: Data($0.utf8)) }
        }

        writer.write("Page.enable", session: "visible")
        var expected = [WireCommand(id: 1, method: "Page.enable", sessionId: "visible", params: [:])]
        let wanted = try frameMessage(session: "visible", frame: 12, payload: base64)
        expected.append(
            WireCommand(id: 2, method: "Page.screencastFrameAck", sessionId: "visible", params: ["sessionId": 12]))
        let decoded = CDPConnection.decode(wanted, writer: writer) { session in
            #expect((try? commands()) == expected, "Expected matching frame credit enqueued before payload handling")
            return session == "visible"
        }
        let params = try #require(decoded?["params"] as? [String: Any])
        #expect((params["frameSource"] as? CDPConnection.FrameSource)?.pixelSize.width == 32)
        writer.write("Target.getTargets")
        expected.append(WireCommand(id: 3, method: "Target.getTargets", sessionId: nil, params: [:]))
        #expect(try commands() == expected)

        for (session, frame, payload) in [("stale", 13, base64), ("visible", 14, "invalid base64")] {
            let message = try frameMessage(session: session, frame: frame, payload: payload)
            let decoded = CDPConnection.decode(message, writer: writer) { $0 == "visible" }
            let params = try #require(decoded?["params"] as? [String: Any])
            #expect(params["frameSource"] == nil)
            expected.append(
                WireCommand(
                    id: expected.count + 1, method: "Page.screencastFrameAck", sessionId: session,
                    params: ["sessionId": frame]))
            #expect(try commands() == expected)
        }

        let invalidIDs: [(session: Any?, frame: Any?)] = [(nil, 12), (42, 12), ("visible", nil), ("visible", "12")]
        for (session, frame) in invalidIDs {
            let message = try frameMessage(session: session, frame: frame, payload: base64)
            _ = try #require(CDPConnection.decode(message, writer: writer) { _ in true })
            #expect(try commands() == expected)
        }

        let reply: [String: Any] = ["id": 1, "sessionId": "visible", "result": ["sessionId": 12]]
        let message = URLSessionWebSocketTask.Message.data(try JSONSerialization.data(withJSONObject: reply))
        let decodedReply = try #require(CDPConnection.decode(message, writer: writer) { _ in true })
        #expect(decodedReply as NSDictionary == reply as NSDictionary)
        #expect(try commands() == expected)
    }

    @Test func receiveRearmsBeforeFrameDelivery() async throws {
        let payload = try losslessFramePayload()
        let first = try frameMessage(session: "visible", frame: 12, payload: payload)
        let successor = try frameMessage(session: "visible", frame: 13, payload: payload)
        for closeDuringDelivery in [false, true] {
            let pump = ReceiveFixture()
            let connection = pump.connection()
            defer { connection.close() }
            connection.fire("Page.startScreencast", session: "visible")
            var delivered: [Int?] = []
            connection.onEvent = { method, params, session in
                delivered.append(params["sessionId"] as? Int)
                #expect(method == "Page.screencastFrame")
                #expect(session == "visible")
                #expect((params["decodedFrame"] as? CDPConnection.Frame)?.image.width == 32)
                if delivered.count == 1 {
                    #expect(pump.registrations == 2)
                    let firstAck = pump.commands().contains {
                        $0.method == "Page.screencastFrameAck" && $0.params["sessionId"] == 12
                    }
                    #expect(firstAck)
                    pump.completeInBackgroundAndWait(.success(successor))
                    let successorAck = pump.commands().contains {
                        $0.method == "Page.screencastFrameAck" && $0.params["sessionId"] == 13
                    }
                    #expect(successorAck)
                    #expect(delivered == [12])
                    #expect(pump.registrations == 3)
                    if closeDuringDelivery { connection.close() }
                }
            }
            pump.complete(.success(first))
            try await waitUntil { pump.processed == (closeDuringDelivery ? 1 : 2) }
            #expect(delivered == (closeDuringDelivery ? [12] : [12, 13]))
            #expect(pump.registrations == 3)
        }
    }

    @Test func aBusyUIAcknowledgesFramesAndDeliversOnlyTheNewestInWireOrder() async throws {
        let pump = ReceiveFixture()
        let connection = pump.connection()
        defer { connection.close() }
        connection.fire("Page.startScreencast", session: "visible")
        let payload = try losslessFramePayload()
        var delivered: [String] = []
        connection.onEvent = { method, params, _ in
            delivered.append((params["sessionId"] as? Int).map(String.init) ?? method)
        }
        // Complete the reads from the socket queue before letting the main actor deliver anything.
        pump.completeInBackgroundAndWait(.success(try frameMessage(session: "visible", frame: 1, payload: payload)))
        pump.completeInBackgroundAndWait(.success(.string("{\"method\":\"before.frame\"}")))
        pump.completeInBackgroundAndWait(.success(try frameMessage(session: "visible", frame: 2, payload: payload)))
        pump.completeInBackgroundAndWait(.success(.string("{\"method\":\"after.frame\"}")))
        pump.completeInBackgroundAndWait(.success(try frameMessage(session: "stale", frame: 3, payload: payload)))
        #expect(delivered.isEmpty)
        #expect(pump.registrations == 6)
        #expect(
            pump.commands().filter { $0.method == "Page.screencastFrameAck" }.compactMap { $0.params["sessionId"] } == [
                1, 2, 3,
            ])

        try await waitUntil { pump.processed == 4 }
        #expect(delivered == ["before.frame", "2", "after.frame"])
    }

    @Test func switchingCaptureBeforeDeliveryDiscardsTheOldSessionAndPreservesItsCredit() async throws {
        let pump = ReceiveFixture()
        let connection = pump.connection()
        defer { connection.close() }
        let payload = try losslessFramePayload()
        var shown: [String] = []
        connection.onEvent = { _, _, session in if let session { shown.append(session) } }
        connection.fire("Page.startScreencast", session: "previous")
        pump.completeInBackgroundAndWait(.success(try frameMessage(session: "previous", frame: 1, payload: payload)))
        connection.fire("Page.stopScreencast", session: "previous")
        connection.fire("Page.startScreencast", session: "current")
        pump.completeInBackgroundAndWait(.success(try frameMessage(session: "current", frame: 2, payload: payload)))
        try await waitUntil { pump.processed == 2 }
        #expect(shown == ["current"])
        #expect(
            pump.commands().filter { $0.method == "Page.screencastFrameAck" }.map(\.sessionId) == [
                "previous", "current",
            ])
    }

    @Test func unawaitedInputReceiptsStayOffTheMainQueue() async throws {
        let pump = ReceiveFixture()
        let connection = pump.connection()
        defer { connection.close() }
        for _ in 0..<120 { connection.fire("Input.dispatchMouseEvent") }
        let commands = pump.commands()
        try #require(commands.count == 120)
        for command in commands {
            pump.complete(.success(.string("{\"id\":\(command.id),\"result\":{}}")))
        }
        var observed = false
        connection.onEvent = { _, _, _ in observed = true }
        pump.complete(.success(.string("{\"method\":\"after.receipts\"}")))
        try await waitUntil { observed }
        #expect(pump.registrations == 122)
        #expect(pump.processed == 1)
    }

    @Test(arguments: [false, true])
    func anImmediateSocketReplyOrWriteFailureResolvesItsWaiter(fails: Bool) async throws {
        let next = OSAllocatedUnfairLock<CDPConnection.ReceiveCompletion?>(initialState: nil)
        let writer = CDPConnection.Writer { command, completion in
            if fails {
                completion(URLError(.networkConnectionLost))
            } else if let message = try? JSONDecoder().decode(WireCommand.self, from: Data(command.utf8)) {
                let read = next.withLock { slot in
                    defer { slot = nil }
                    return slot
                }
                read?(.success(.string("{\"id\":\(message.id),\"result\":{\"value\":42}}")))
                completion(nil)
            }
        }
        let connection = CDPConnection(receive: { read in next.withLock { $0 = read } }, writer: writer, cancel: {})
        defer { connection.close() }
        var outcome: Result<Int?, Error>?
        let task = Task {
            do { outcome = .success(try await connection.send("Page.enable")["value"] as? Int) } catch {
                outcome = .failure(error)
            }
        }
        defer { task.cancel() }
        try await waitUntil { outcome != nil }
        if fails {
            guard case .failure(let error) = outcome else {
                Issue.record("Expected write failure")
                return
            }
            #expect((error as? URLError)?.code == .networkConnectionLost)
        } else {
            #expect(try outcome?.get() == 42)
        }
    }

    @Test func ordinaryConsoleTrafficNeverEntersTheUIInbox() async throws {
        let pump = ReceiveFixture()
        let connection = pump.connection()
        defer { connection.close() }
        var events: [String] = []
        connection.onEvent = { method, _, _ in events.append(method) }
        for _ in 0..<500 {
            pump.complete(.success(.string(#"{"method":"Runtime.consoleAPICalled","params":{"type":"log"}}"#)))
        }
        #expect(pump.registrations == 501)
        pump.complete(.success(.string(#"{"method":"Runtime.consoleAPICalled","params":{"type":"error"}}"#)))
        pump.complete(.success(.string(#"{"method":"Runtime.exceptionThrown"}"#)))
        pump.complete(.success(.string(#"{"method":"Page.frameNavigated"}"#)))
        try await waitUntil { events.last == "Page.frameNavigated" }
        #expect(events == ["Runtime.consoleAPICalled", "Runtime.exceptionThrown", "Page.frameNavigated"])
        #expect(pump.processed == 3)
    }

    @Test func receivePumpPreservesReplyAndCloseContracts() async throws {
        let pump = ReceiveFixture()
        let connection = pump.connection()
        defer { connection.close() }
        var events: [String] = []
        connection.onEvent = { method, _, _ in events.append(method) }
        var reply: Result<Int?, Error>?
        let replyTask = Task {
            do {
                try Task.checkCancellation()
                reply = .success(try await connection.send("Page.enable")["value"] as? Int)
            } catch { reply = .failure(error) }
        }
        defer { replyTask.cancel() }
        try await waitUntil { !pump.commands().isEmpty }
        let id = try #require(pump.commands().first?.id)
        pump.complete(.success(.string("{\"method\":\"first\"}")))
        try await waitUntil { pump.registrations == 2 }
        pump.complete(.success(.string("not json")))
        try await waitUntil { pump.registrations == 3 }
        pump.complete(.success(.string("{\"id\":\(id),\"result\":{\"value\":42}}")))
        try await waitUntil { pump.registrations == 4 }
        pump.complete(.success(.string("{\"method\":\"second\"}")))
        try await waitUntil { events.count == 2 && reply != nil }
        #expect(try reply?.get() == 42)
        #expect(events == ["first", "second"])
        connection.close()

        let failed = ReceiveFixture()
        let lostConnection = failed.connection()
        defer { lostConnection.close() }
        var closed = 0
        lostConnection.onClose = { closed += 1 }
        var lostReply: Result<Void, Error>?
        let lostTask = Task {
            do {
                try Task.checkCancellation()
                _ = try await lostConnection.send("Page.enable")
                lostReply = .success(())
            } catch { lostReply = .failure(error) }
        }
        defer { lostTask.cancel() }
        try await waitUntil { !failed.commands().isEmpty }
        failed.complete(.failure(URLError(.networkConnectionLost)))
        try await waitUntil { lostReply != nil }
        do {
            try lostReply?.get()
            Issue.record("Expected network loss")
        } catch {
            #expect((error as? URLError)?.code == .networkConnectionLost)
        }
        #expect(closed == 1)
        #expect(failed.registrations == 1)
        lostConnection.close()

        let stopped = ReceiveFixture()
        let closedConnection = stopped.connection()
        defer { closedConnection.close() }
        var lateEvents = 0
        var lateClose = 0
        closedConnection.onEvent = { _, _, _ in lateEvents += 1 }
        closedConnection.onClose = { lateClose += 1 }
        var cancelledReply: Result<Void, Error>?
        let cancelledTask = Task {
            do {
                try Task.checkCancellation()
                _ = try await closedConnection.send("Page.enable")
                cancelledReply = .success(())
            } catch { cancelledReply = .failure(error) }
        }
        defer {
            cancelledTask.cancel()
            stopped.failWrites()
        }
        try await waitUntil { !stopped.commands().isEmpty }
        closedConnection.close()
        closedConnection.close()
        stopped.complete(.success(.string("{\"method\":\"late\"}")))
        try await waitUntil { cancelledReply != nil }
        do {
            try cancelledReply?.get()
            Issue.record("Expected cancellation")
        } catch {
            #expect(error is CancellationError)
        }

        #expect(stopped.cancellations == 1)
        #expect(stopped.registrations == 1)
        #expect(lateEvents == 0)
        #expect(lateClose == 0)
    }

    @Test(arguments: [false, true])
    func aStaleResizeFrameCannotReplaceTheOnlyUsableFrame(staleMetadata: Bool) async throws {
        let pump = ReceiveFixture()
        let connection = pump.connection()
        defer { connection.close() }
        connection.fire("Page.startScreencast", session: "visible")
        let css = CGSize(width: 32, height: 16)
        let viewport = BrowserScreencast.Viewport(cssSize: css, pixelSize: css, backingScale: 1, isMobile: false)
        var stream = BrowserScreencast(sessionID: "visible", viewport: viewport)
        var displayed: [Int] = []
        connection.onEvent = { _, params, _ in
            guard let frame = params["decodedFrame"] as? CDPConnection.Frame,
                let metadata = params["metadata"] as? [String: Double],
                let width = metadata["deviceWidth"], let height = metadata["deviceHeight"],
                let id = params["sessionId"] as? Int
            else { return }
            let pixels = CGSize(width: frame.image.width, height: frame.image.height)
            if stream.receive(cssSize: CGSize(width: width, height: height), pixelSize: pixels) == .display {
                displayed.append(id)
            }
        }
        let payload = try losslessFramePayload()
        let valid = try frameMessage(session: "visible", frame: 1, payload: payload, cssSize: css)
        let stale = try frameMessage(
            session: "visible", frame: 2, payload: staleMetadata ? payload : losslessFramePayload(width: 16),
            cssSize: staleMetadata ? CGSize(width: 16, height: 16) : css)
        pump.completeInBackgroundAndWait(.success(valid))
        pump.completeInBackgroundAndWait(.success(stale))

        try await waitUntil { pump.processed == 2 }
        #expect(displayed == [1])
    }

    private enum PumpTimeout: Error { case expired }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw PumpTimeout.expired
    }

    @MainActor
    private final class ReceiveFixture {
        struct Reads: Sendable {
            var completion: CDPConnection.ReceiveCompletion?
            var registrations = 0
        }
        let reads = OSAllocatedUnfairLock(initialState: Reads())
        var registrations: Int { reads.withLock { $0.registrations } }
        var cancellations = 0
        var processed = 0
        let enqueued = OSAllocatedUnfairLock(initialState: [String]())
        let writeCompletions = OSAllocatedUnfairLock(initialState: [@Sendable (Error?) -> Void]())

        func connection() -> CDPConnection {
            let writer = CDPConnection.Writer { [enqueued, writeCompletions] text, completion in
                enqueued.withLock { $0.append(text) }
                writeCompletions.withLock { $0.append(completion) }
            }
            return CDPConnection(
                receive: { [reads] completion in
                    reads.withLock {
                        #expect($0.completion == nil, "Receive registration overwritten")
                        $0.registrations += 1
                        $0.completion = completion
                    }
                }, writer: writer, cancel: { self.cancellations += 1 },
                onReceiveProcessed: { self.processed += $0 })
        }

        private func takeRead() -> CDPConnection.ReceiveCompletion? {
            reads.withLock { read in
                defer { read.completion = nil }
                return read.completion
            }
        }

        func complete(_ result: Result<URLSessionWebSocketTask.Message, Error>) {
            let callback = takeRead()
            #expect(callback != nil, "No receive registered")
            callback?(result)
        }

        func completeInBackgroundAndWait(_ result: Result<URLSessionWebSocketTask.Message, Error>) {
            let callback = takeRead()
            #expect(callback != nil, "No successor receive registered")
            let finished = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                callback?(result)
                finished.signal()
            }
            #expect(finished.wait(timeout: .now() + 2) == .success, "Successor callback timed out")
        }

        func commands() -> [WireCommand] {
            enqueued.withLock { $0 }.compactMap { try? JSONDecoder().decode(WireCommand.self, from: Data($0.utf8)) }
        }

        func failWrites() {
            let completions = writeCompletions.withLock { completions in
                let pending = completions
                completions.removeAll()
                return pending
            }
            for completion in completions { completion(CancellationError()) }
        }
    }

    private struct WireCommand: Decodable, Equatable {
        let id: Int
        let method: String
        let sessionId: String?
        let params: [String: Int]
    }

    private func frameMessage(session: Any?, frame: Any?, payload: String, cssSize: CGSize? = nil) throws
        -> URLSessionWebSocketTask.Message
    {
        var params: [String: Any] = ["data": payload]
        params["sessionId"] = frame
        if let cssSize {
            params["metadata"] = ["deviceWidth": Double(cssSize.width), "deviceHeight": Double(cssSize.height)]
        }
        var event: [String: Any] = ["method": "Page.screencastFrame", "params": params]
        event["sessionId"] = session
        return .data(try JSONSerialization.data(withJSONObject: event))
    }

    private func losslessFramePayload(width: Int = 32) throws -> String {
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 16, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))
        // Avoid AppKit color conversion: it can yield transparent pixels without an app color space.
        let pixels = try #require(bitmap.bitmapData)
        for y in 0..<16 {
            for x in 0..<width {
                let offset = y * bitmap.bytesPerRow + x * 4
                pixels[offset] = 255
                pixels[offset + 1] = 0
                pixels[offset + 2] = 0
                pixels[offset + 3] = 255
            }
        }
        return try #require(bitmap.representation(using: .png, properties: [:])).base64EncodedString()
    }
}
