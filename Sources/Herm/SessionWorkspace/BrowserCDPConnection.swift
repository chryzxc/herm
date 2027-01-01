import CoreGraphics
import Foundation
import ImageIO
import os

/// Minimal Chrome DevTools Protocol client: JSON over a websocket, flat sessions.
@MainActor
final class CDPConnection {
    struct Frame: Sendable { let image: CGImage }

    /// ImageIO can read the raster dimensions without allocating its display bitmap.
    struct FrameSource {
        private let source: CGImageSource
        let pixelSize: CGSize

        init?(base64: String) {
            guard let data = Data(base64Encoded: base64),
                let source = CGImageSourceCreateWithData(data as CFData, nil),
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let width = properties[kCGImagePropertyPixelWidth] as? Int,
                let height = properties[kCGImagePropertyPixelHeight] as? Int, width > 0, height > 0
            else { return nil }
            self.source = source
            pixelSize = CGSize(width: width, height: height)
        }

        func decode() -> Frame? {
            CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
                .map(Frame.init)
        }
    }

    typealias ReceiveCompletion = @Sendable (Result<URLSessionWebSocketTask.Message, Error>) -> Void
    typealias Receive = @Sendable (@escaping ReceiveCompletion) -> Void

    private let receive: Receive
    private let cancel: () -> Void
    private let onReceiveProcessed: ((Int) -> Void)?
    private let writer: Writer
    private let frameSession = OSAllocatedUnfairLock<String?>(initialState: nil)
    private let inbox = OSAllocatedUnfairLock(initialState: Inbox())
    /// JSON and immutable decoded images move from the socket callback to the main actor.
    private struct Reply: @unchecked Sendable { let value: [String: Any] }
    private enum Incoming: Sendable {
        case object(Reply)
        case frame(Reply, FrameGeometry)
        case disconnected

        func decodedFrame(for session: String?) -> Incoming? {
            guard case .frame(let reply, let geometry) = self, geometry.session == session,
                var params = reply.value["params"] as? [String: Any],
                let source = params.removeValue(forKey: "frameSource") as? FrameSource,
                let decoded = source.decode()
            else { return nil }
            var object = reply.value
            params["decodedFrame"] = decoded
            object["params"] = params
            return .frame(Reply(value: object), geometry)
        }
    }

    private struct FrameGeometry: Equatable, Sendable {
        let session: String?
        let cssSize: CGSize?
        let pixelSize: CGSize
    }

    private struct Inbox: Sendable {
        var closed = false
        var batch: Batch?
        var delivering = false
    }

    private struct Batch: Sendable {
        typealias PendingFrame = (position: Int, geometry: FrameGeometry, message: Incoming)
        var messages: [Incoming] = []
        var frame: PendingFrame?
        var fallbackFrame: PendingFrame?
        var received = 0

        mutating func append(_ message: Incoming) {
            guard case .frame(_, let geometry) = message else {
                messages.append(message)
                return
            }
            // Prefer a different geometry during resize. Otherwise keep the preceding
            // packet in case the newest image has a readable header but a damaged bitmap.
            if let frame, frame.geometry != geometry || fallbackFrame == nil || fallbackFrame?.geometry == geometry {
                fallbackFrame = frame
            }
            frame = (messages.count, geometry, message)
        }

        func decodedMessages(for session: String?) -> [Incoming] {
            var result = messages
            let newest = frame?.message.decodedFrame(for: session)
            if let frame, let message = newest {
                result.insert(message, at: frame.position)
            }
            if let fallbackFrame, newest == nil || fallbackFrame.geometry != frame?.geometry,
                let message = fallbackFrame.message.decodedFrame(for: session)
            {
                result.insert(message, at: fallbackFrame.position)
            }
            return result
        }
    }
    private let pending = OSAllocatedUnfairLock(initialState: [Int: CheckedContinuation<Reply, Error>]())
    var onEvent: ((String, [String: Any], String?) -> Void)?
    var onClose: (() -> Void)?

    convenience init(url: URL) {
        let task = URLSession.shared.webSocketTask(with: url)
        let writer = Writer { text, completion in
            task.send(.string(text), completionHandler: completion)
        }
        // Screencast frames and screenshots are base64 images, well past the 1 MB default.
        task.maximumMessageSize = 64 << 20
        task.resume()
        self.init(
            receive: { task.receive(completionHandler: $0) }, writer: writer,
            cancel: { task.cancel(with: .goingAway, reason: nil) })
    }

    init(
        receive: @escaping Receive, writer: Writer, cancel: @escaping () -> Void,
        onReceiveProcessed: ((Int) -> Void)? = nil
    ) {
        self.receive = receive
        self.writer = writer
        self.cancel = cancel
        self.onReceiveProcessed = onReceiveProcessed
        receiveNext()
    }

    func send(_ method: String, _ params: [String: Any] = [:], session: String? = nil) async throws -> [String: Any] {
        guard !inbox.withLock({ $0.closed }) else { throw CancellationError() }
        flushWheel()
        return try await withCheckedThrowingContinuation { continuation in
            write(method, params, session: session, waiter: continuation)
        }.value
    }

    private var wheelBurst = false
    private var pendingWheel: (params: [String: Any], session: String?)?

    func flushWheel() {
        guard let pendingWheel else { return }
        self.pendingWheel = nil
        write("Input.dispatchMouseEvent", pendingWheel.params, session: pendingWheel.session)
    }

    func fire(_ method: String, _ params: [String: Any] = [:], session: String? = nil) {
        guard method == "Input.dispatchMouseEvent", params["type"] as? String == "mouseWheel" else {
            flushWheel()
            write(method, params, session: session)
            return
        }
        // Send the first movement immediately. Merge only adjacent deltas in this main-queue turn.
        if !wheelBurst {
            wheelBurst = true
            write(method, params, session: session)
            DispatchQueue.main.async { [weak self] in
                self?.wheelBurst = false
                self?.flushWheel()
            }
            return
        }
        if let previous = pendingWheel, previous.session == session,
            let combined = Self.combineWheel(previous.params, params)
        {
            pendingWheel = (combined, session)
        } else {
            flushWheel()
            pendingWheel = (params, session)
        }
    }

    private static func combineWheel(_ previous: [String: Any], _ next: [String: Any]) -> [String: Any]? {
        var a = previous
        var b = next
        var combined = next
        for key in ["deltaX", "deltaY"] {
            guard let x = (a.removeValue(forKey: key) as? NSNumber)?.doubleValue,
                let y = (b.removeValue(forKey: key) as? NSNumber)?.doubleValue,
                x == 0 || y == 0 || x.sign == y.sign
            else { return nil }
            combined[key] = x + y
        }
        return (a as NSDictionary).isEqual(to: b) ? combined : nil
    }

    func close() {
        pendingWheel = nil
        let wasOpen = inbox.withLock { inbox in
            guard !inbox.closed else { return false }
            inbox.closed = true
            inbox.batch = nil
            return true
        }
        guard wasOpen else { return }
        frameSession.withLock { $0 = nil }
        onEvent = nil
        onClose = nil
        cancel()
        failPending(CancellationError())
    }

    @discardableResult
    private func write(
        _ method: String, _ params: [String: Any], session: String?, waiter: CheckedContinuation<Reply, Error>? = nil
    ) -> Int {
        if method == "Page.startScreencast" {
            frameSession.withLock { $0 = session }
        } else if method == "Page.stopScreencast" {
            frameSession.withLock { if $0 == session { $0 = nil } }
        }
        guard let waiter else { return writer.write(method, params, session: session) }
        return writer.write(
            method, params, session: session,
            register: { [pending] id in
                pending.withLock { $0[id] = waiter }
            },
            completion: { [pending] id, error in
                guard let error else { return }
                pending.withLock { $0.removeValue(forKey: id) }?.resume(throwing: error)
            })
    }

    nonisolated private func receiveNext() {
        guard !inbox.withLock({ $0.closed }) else { return }
        receive { [weak self] result in self?.received(result) }
    }

    nonisolated private func received(_ result: Result<URLSessionWebSocketTask.Message, Error>) {
        guard !inbox.withLock({ $0.closed }) else { return }
        let incoming: Incoming?
        switch result {
        case .failure:
            incoming = .disconnected
        case .success(let message):
            let object = Self.decode(message, writer: writer) { session in frameSession.withLock { $0 == session } }
            incoming = object.flatMap(incomingMessage)
        }
        let schedule = inbox.withLock { inbox in
            guard !inbox.closed, let incoming else { return false }
            if inbox.batch == nil { inbox.batch = Batch() }
            inbox.batch?.received += 1
            inbox.batch?.append(incoming)
            guard !inbox.delivering else { return false }
            inbox.delivering = true
            return true
        }
        // Reading and acknowledging never waits for the UI thread to install a frame.
        if case .success = result { receiveNext() }
        if schedule { scheduleDelivery() }
    }

    nonisolated private func incomingMessage(_ object: [String: Any]) -> Incoming? {
        // Chrome replies even to every wheel event and frame acknowledgment. Only an
        // awaited command has a consumer. Discard other receipts before waking the UI.
        if let id = object["id"] as? Int, !pending.withLock({ $0[id] != nil }) { return nil }
        // The shared browser's console displays errors, so ordinary log traffic
        // can be dropped before it queues behind input and navigation.
        if object["method"] as? String == "Runtime.consoleAPICalled",
            (object["params"] as? [String: Any])?["type"] as? String != "error"
        {
            return nil
        }
        let reply = Reply(value: object)
        guard object["method"] as? String == "Page.screencastFrame" else { return .object(reply) }
        guard let params = object["params"] as? [String: Any], let source = params["frameSource"] as? FrameSource
        else { return nil }
        let metadata = params["metadata"] as? [String: Any]
        let cssSize: CGSize? =
            if let width = metadata?["deviceWidth"] as? Double, let height = metadata?["deviceHeight"] as? Double {
                CGSize(width: width, height: height)
            } else {
                nil
            }
        return .frame(
            reply,
            FrameGeometry(
                session: object["sessionId"] as? String, cssSize: cssSize,
                pixelSize: source.pixelSize))
    }

    nonisolated private func scheduleDelivery() {
        Task { @MainActor [weak self] in await self?.deliverBatch() }
    }

    private func deliverBatch() async {
        guard
            let batch = inbox.withLock({ inbox -> Batch? in
                defer { inbox.batch = nil }
                return inbox.batch
            })
        else { return }
        defer {
            onReceiveProcessed?(batch.received)
            let more = inbox.withLock { inbox in
                inbox.delivering = inbox.batch != nil
                return inbox.delivering
            }
            if more { scheduleDelivery() }
        }
        let messages: [Incoming]
        if batch.frame != nil {
            // One decompression job per connection. The socket can acknowledge and replace
            // newer compressed frames while this job runs or the main thread is occupied.
            let session = frameSession.withLock { $0 }
            messages = await Task.detached(priority: .userInitiated) { batch.decodedMessages(for: session) }.value
        } else {
            messages = batch.messages
        }
        for message in messages {
            guard !inbox.withLock({ $0.closed }) else { return }
            switch message {
            case .object(let reply): dispatch(reply.value)
            case .frame(let reply, let geometry):
                if frameSession.withLock({ $0 == geometry.session }) { dispatch(reply.value) }
            case .disconnected:
                failPending(URLError(.networkConnectionLost))
                onClose?()
            }
        }
    }

    nonisolated static func decode(
        _ message: URLSessionWebSocketTask.Message, writer: Writer? = nil, wantsFrame: (String) -> Bool
    ) -> [String: Any]? {
        let data: Data? =
            switch message {
            case .string(let text): text.data(using: .utf8)
            case .data(let data): data
            @unknown default: nil
            }
        guard let data, var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if object["method"] as? String == "Page.screencastFrame",
            var params = object["params"] as? [String: Any]
        {
            let session = object["sessionId"] as? String
            // Free Chromium's capture slot even when this raster is stale or unusable.
            if let session, let frame = params["sessionId"] as? Int {
                writer?.write("Page.screencastFrameAck", ["sessionId": frame], session: session)
            }
            // Only read the header here. Batching needs both CSS and encoded pixel dimensions.
            let payload = params.removeValue(forKey: "data") as? String
            if let session, wantsFrame(session) {
                params["frameSource"] = payload.flatMap(FrameSource.init)
            }
            object["params"] = params
        }
        return object
    }

    private func dispatch(_ object: [String: Any]) {
        if let id = object["id"] as? Int {
            guard let continuation = pending.withLock({ $0.removeValue(forKey: id) }) else { return }
            if let error = object["error"] as? [String: Any] {
                continuation.resume(
                    throwing: NSError(
                        domain: "Herm.CDP", code: error["code"] as? Int ?? 0,
                        userInfo: [NSLocalizedDescriptionKey: error["message"] as? String ?? "CDP error"]))
            } else {
                continuation.resume(returning: Reply(value: object["result"] as? [String: Any] ?? [:]))
            }
        } else if let method = object["method"] as? String {
            onEvent?(method, object["params"] as? [String: Any] ?? [:], object["sessionId"] as? String)
        }
    }

    private func failPending(_ error: Error) {
        let waiting = pending.withLock { waiting in
            defer { waiting = [:] }
            return waiting
        }
        for continuation in waiting.values { continuation.resume(throwing: error) }
    }

    struct Writer: Sendable {
        typealias Enqueue = @Sendable (String, @escaping @Sendable (Error?) -> Void) -> Void

        private let enqueue: Enqueue
        private let nextID = OSAllocatedUnfairLock(initialState: 0)

        init(enqueue: @escaping Enqueue) {
            self.enqueue = enqueue
        }

        @discardableResult
        func write(
            _ method: String, _ params: [String: Any] = [:], session: String? = nil,
            register: (@Sendable (Int) -> Void)? = nil,
            completion: (@Sendable (Int, Error?) -> Void)? = nil
        ) -> Int {
            // Serialize IDs and enqueue order. The caller's JSON stays on its own thread.
            nextID.withLockUnchecked { nextID in
                nextID += 1
                let id = nextID
                register?(id)
                var message: [String: Any] = ["id": id, "method": method, "params": params]
                if let session { message["sessionId"] = session }
                do {
                    let data = try JSONSerialization.data(withJSONObject: message)
                    enqueue(String(decoding: data, as: UTF8.self)) { error in completion?(id, error) }
                } catch {
                    completion?(id, error)
                }
                return id
            }
        }
    }
}
