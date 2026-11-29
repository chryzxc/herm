import CoreGraphics
import Foundation
import ImageIO
import os

/// Minimal Chrome DevTools Protocol client: JSON over a websocket, flat sessions.
@MainActor
final class CDPConnection {
    struct Frame: Sendable { let image: CGImage }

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
    }

    private struct FrameGeometry: Equatable, Sendable {
        let session: String?
        let cssSize: CGSize?
        let pixelSize: CGSize
    }

    private struct Inbox: Sendable {
        var closed = false
        var batch: Batch?
    }

    private struct Batch: Sendable {
        var messages: [Incoming] = []
        var frame: (position: Int, geometry: FrameGeometry, message: Incoming)?
        var fallbackFrame: (position: Int, message: Incoming)?
        var received = 0

        mutating func append(_ message: Incoming) {
            guard case .frame(_, let geometry) = message else {
                messages.append(message)
                return
            }
            // A stale resize raster must not displace the only usable image. Keep one fallback geometry.
            if let frame, frame.geometry != geometry {
                fallbackFrame = (frame.position, frame.message)
            }
            frame = (messages.count, geometry, message)
        }
    }
    private var pending: [Int: CheckedContinuation<Reply, Error>] = [:]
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
        try await withCheckedThrowingContinuation { continuation in
            pending[write(method, params, session: session)] = continuation
        }.value
    }

    func fire(_ method: String, _ params: [String: Any] = [:], session: String? = nil) {
        write(method, params, session: session)
    }

    func close() {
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
    private func write(_ method: String, _ params: [String: Any], session: String?) -> Int {
        if method == "Page.startScreencast" {
            frameSession.withLock { $0 = session }
        } else if method == "Page.stopScreencast" {
            frameSession.withLock { if $0 == session { $0 = nil } }
        }
        return writer.write(method, params, session: session) { [weak self] id, error in
            guard let error else { return }
            Task { @MainActor in self?.pending.removeValue(forKey: id)?.resume(throwing: error) }
        }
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
            incoming = object.flatMap(Self.incoming)
        }
        let schedule = inbox.withLock { inbox in
            guard !inbox.closed else { return false }
            let isNewBatch = inbox.batch == nil
            if isNewBatch { inbox.batch = Batch() }
            inbox.batch?.received += 1
            if let incoming { inbox.batch?.append(incoming) }
            return isNewBatch
        }
        // Reading and acknowledging never waits for the UI thread to install a frame.
        if case .success = result { receiveNext() }
        if schedule { Task { @MainActor [weak self] in self?.deliverBatch() } }
    }

    nonisolated private static func incoming(_ object: [String: Any]) -> Incoming? {
        let reply = Reply(value: object)
        guard object["method"] as? String == "Page.screencastFrame" else { return .object(reply) }
        guard let params = object["params"] as? [String: Any], let frame = params["decodedFrame"] as? Frame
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
                pixelSize: CGSize(width: frame.image.width, height: frame.image.height)))
    }

    private func deliverBatch() {
        guard
            var batch = inbox.withLock({ inbox -> Batch? in
                defer { inbox.batch = nil }
                return inbox.batch
            })
        else { return }
        if let frame = batch.frame { batch.messages.insert(frame.message, at: frame.position) }
        if let fallback = batch.fallbackFrame { batch.messages.insert(fallback.message, at: fallback.position) }
        defer { onReceiveProcessed?(batch.received) }
        for message in batch.messages {
            guard !inbox.withLock({ $0.closed }) else { return }
            switch message {
            case .object(let reply), .frame(let reply, _): dispatch(reply.value)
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
            // Decode on the socket callback, before handing the frame to the main actor.
            let payload = params.removeValue(forKey: "data") as? String
            if let session, wantsFrame(session) {
                params["decodedFrame"] = payload.flatMap(decodeFrame).map { Frame(image: $0) }
            }
            object["params"] = params
        }
        return object
    }

    nonisolated static func decodeFrame(_ base64: String) -> CGImage? {
        guard let data = Data(base64Encoded: base64),
            let source = CGImageSourceCreateWithData(data as CFData, nil)
        else { return nil }
        return CGImageSourceCreateImageAtIndex(
            source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    private func dispatch(_ object: [String: Any]) {
        if let id = object["id"] as? Int {
            guard let continuation = pending.removeValue(forKey: id) else { return }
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
        let waiting = pending
        pending = [:]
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
            completion: (@Sendable (Int, Error?) -> Void)? = nil
        ) -> Int {
            // Serialize IDs and enqueue order. The caller's JSON stays on its own thread.
            nextID.withLockUnchecked { nextID in
                nextID += 1
                let id = nextID
                var message: [String: Any] = ["id": id, "method": method, "params": params]
                if let session { message["sessionId"] = session }
                guard let data = try? JSONSerialization.data(withJSONObject: message),
                    let text = String(data: data, encoding: .utf8)
                else { return id }
                enqueue(text) { error in completion?(id, error) }
                return id
            }
        }
    }
}
