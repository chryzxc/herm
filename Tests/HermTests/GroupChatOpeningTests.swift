import AppKit
import SwiftUI
import Testing
import Vision

@testable import Herm

@Suite(.serialized) @MainActor
struct GroupChatOpeningTests {
    @Test
    func openingRoomWithStartedTailPreservesHistoryAndStatus() async {
        let client = OpeningRoomClient(messageCount: 2, bookkeepingCount: 400, startedTail: true)
        let store = GroupChatStore()
        store.bind(to: client)
        await store.poll("existing")
        #expect(client.sendCount == 0)
        #expect(store.events["existing"]?.map(\.seq) == [1, 2, 402])
    }

    @Test
    func openingRoomWithBookkeepingTailLoadsConversationWithoutSending() async {
        let client = OpeningRoomClient(messageCount: 2, bookkeepingCount: GroupChatStore.historyWindow)
        let store = GroupChatStore()
        store.bind(to: client)
        await store.poll("existing")
        #expect(client.sendCount == 0)
        #expect(store.events["existing"]?.map(\.seq) == [1, 2])
    }

    @Test(arguments: [2, 80])
    func openingExistingRoomRendersHistoryWithoutSending(messageCount: Int) async throws {
        let app = NSApplication.shared
        let accessibility = app.value(forKey: "accessibilityEnhancedUserInterface")
        app.setValue(true, forKey: "accessibilityEnhancedUserInterface")
        defer { app.setValue(accessibility, forKey: "accessibilityEnhancedUserInterface") }
        let client = OpeningRoomClient(messageCount: messageCount)
        let store = GroupChatStore()
        store.replyNotifier = { _, _ in }
        store.bind(to: client)
        await store.refreshRooms()
        let bots = BotModeModel()
        let host = NSHostingView(
            rootView: GroupChatView(
                store: store, botMode: bots, roomID: "existing",
                toolbar: { identity, actions in
                    AnyView(
                        HStack {
                            identity
                            actions
                        })
                }, onDisbanded: {}
            )
            .dockThemedRoot()
            .environment(\.dockHostVisible, true)
            // Read the settled badge, not an intermediate animation frame.
            .transaction {
                $0.animation = nil
                $0.disablesAnimations = true
            })
        host.frame = NSRect(x: 0, y: 0, width: 700, height: 650)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        for _ in 0..<100 {
            host.layoutSubtreeIfNeeded()
            if store.events["existing"]?.count == messageCount { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        #expect(client.sendCount == 0)
        #expect(store.events["existing"]?.count == messageCount)
        let text = try visibleText(in: host)
        #expect(text.contains("Stored message \(messageCount)"))
        #expect(text.contains("Message the group") && text.contains("to mention a member"))
        if messageCount == 2 {
            await store.send("New message", to: "existing")
            try await Task.sleep(for: .milliseconds(200))
            host.layoutSubtreeIfNeeded()
            let updatedText = try visibleText(in: host)
            #expect(client.sendCount == 1)
            #expect(store.events["existing"]?.map(\.text) == ["Stored message 1", "Stored message 2", "New message"])
            #expect(updatedText.contains("Stored message 2"))
            #expect(updatedText.contains("New message"))
        } else {
            let transcript = try #require(scrollableTranscript(in: host))
            let controller = ConversationScrollController()
            controller.clipView = transcript.contentView
            controller.shiftVisibleTop(by: -window.frame.height)
            try await Task.sleep(for: .milliseconds(200))
            let readingTop = try #require(controller.geometry).visibleTop
            #expect((controller.geometry?.distanceToBottom ?? 0) > 100)

            client.arrivals = [
                ("message.user", "main", "User follow-up"),
                ("message.member", "another-thread", "Reply in another thread"),
                ("message.member", "main", "Latest bot reply"),
            ]
            await store.poll("existing")
            let unreadText = try await waitForVisibleText(["1 new message"], in: host)
            #expect(abs((try #require(controller.geometry)).visibleTop - readingTop) < 2)
            #expect(unreadText.contains("1 new message"))

            func latestControl(in element: AnyObject) -> AnyObject? {
                if element.accessibilityLabel?() == "Scroll to bottom, 1 new" { return element }
                return (element.accessibilityChildren?() ?? []).lazy.compactMap {
                    latestControl(in: $0 as AnyObject)
                }.first
            }
            let latest = try #require(latestControl(in: host))
            #expect(latest.accessibilityPerformPress?() == true)
            let latestText = try await waitForVisibleText(["Latest bot reply"], excluding: "1 new message", in: host)
            let bottom = try #require(controller.geometry)
            #expect(
                ConversationScrollMetrics.isAtBottom(
                    topMinY: -bottom.visibleTop, bottomMaxY: bottom.documentHeight - bottom.visibleTop,
                    viewportHeight: bottom.visibleHeight, tolerance: ConversationScrollMetrics.pastEndTolerance),
                "Native clip geometry at the end: \(bottom)")
            #expect(latestText.contains("Latest bot reply"))
            #expect(!latestText.contains("1 new message"))
        }
    }

    @Test
    func populatedRoomKeepsVisibleRowsAcrossTranscriptLayoutChange() async throws {
        let client = OpeningRoomClient(messageCount: 80)
        let store = GroupChatStore()
        store.replyNotifier = { _, _ in }
        store.bind(to: client)
        await store.refreshRooms()
        let host = NSHostingView(
            rootView: GroupChatView(
                store: store, botMode: BotModeModel(), roomID: "existing",
                toolbar: { identity, actions in
                    AnyView(
                        HStack {
                            identity
                            actions
                        })
                },
                onDisbanded: {}
            ).dockThemedRoot().environment(\.dockHostVisible, true))
        host.frame = NSRect(x: 0, y: 0, width: 700, height: 650)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        for _ in 0..<100 {
            host.layoutSubtreeIfNeeded()
            if store.events["existing"]?.count == 80 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        #expect(try visibleText(in: host).contains("Stored message 80"))

        client.arrivals = [
            ("message.member", "main", "Fresh reply with enough words to wrap across the group transcript")
        ]
        await store.poll("existing")
        let stationary = try await waitForVisibleText(["Stored message 80", "Fresh reply"], in: host)
        #expect(stationary.contains("Stored message 80"))
        #expect(stationary.contains("Fresh reply"))
        for width: CGFloat in [420, 700] {
            window.setContentSize(NSSize(width: width, height: 650))
            try await Task.sleep(for: .milliseconds(200))
            host.layoutSubtreeIfNeeded()
            let text = try visibleText(in: host)
            #expect(text.contains("Stored message 80"))
            #expect(text.contains("Fresh reply"))
        }
        #expect(store.events["existing"]?.map(\.id) == (1...81).map { "stored-\($0)" })

        let transcript = try #require(scrollableTranscript(in: host))
        let controller = ConversationScrollController()
        controller.clipView = transcript.contentView
        controller.shiftVisibleTop(by: -(try #require(controller.geometry)).visibleTop)
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        let older = try visibleText(in: host)
        #expect(older.range(of: #"\bStored message 1\b"#, options: .regularExpression) != nil)
        #expect(older.range(of: #"\bStored message 2\b"#, options: .regularExpression) != nil)
        #expect(!older.contains("Stored message 80"))
        controller.scrollToBottom()
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        let latest = try visibleText(in: host)
        #expect(latest.contains("Stored message 80"))
        #expect(latest.contains("Fresh reply"))
    }

    @Test
    func largeRoomFollowsTailAndKeepsReadingPositionDuringNewReplies() async throws {
        let messageCount = 400
        let windowSize = GroupChatStore.historyWindow
        let client = OpeningRoomClient(messageCount: messageCount)
        let store = GroupChatStore()
        store.replyNotifier = { _, _ in }
        store.bind(to: client)
        await store.refreshRooms()
        let host = NSHostingView(
            rootView: GroupChatView(
                store: store, botMode: BotModeModel(), roomID: "existing",
                toolbar: { _, _ in AnyView(EmptyView()) }, onDisbanded: {}
            )
            .dockThemedRoot()
            .environment(\.dockHostVisible, true)
            .transaction { $0.disablesAnimations = true })
        host.frame = NSRect(x: 0, y: 0, width: 700, height: 650)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        for _ in 0..<100 {
            host.layoutSubtreeIfNeeded()
            if store.events["existing"]?.count == windowSize, scrollableTranscript(in: host) != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let transcript = try #require(scrollableTranscript(in: host))
        let controller = ConversationScrollController()
        controller.clipView = transcript.contentView
        for _ in 0..<100 {
            host.layoutSubtreeIfNeeded()
            if let geometry = controller.geometry,
                geometry.distanceToBottom < ConversationScrollMetrics.pastEndTolerance
            {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        // Let the initial tail scroll and deferred Markdown layout finish before moving the reader.
        try await Task.sleep(for: .milliseconds(800))
        let tail = try #require(controller.geometry)
        #expect(tail.distanceToBottom < ConversationScrollMetrics.pastEndTolerance, "\(tail)")

        controller.shiftVisibleTop(by: -2 * tail.visibleHeight)
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        let reading = try #require(controller.geometry)
        #expect(tail.visibleTop - reading.visibleTop > tail.visibleHeight, "\(tail) → \(reading)")
        client.arrivals = [("message.member", "main", "A new reply")]
        await store.poll("existing")
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        #expect(abs((try #require(controller.geometry)).visibleTop - reading.visibleTop) < 2)
        #expect(store.events["existing"]?.count == windowSize + 1)

        // Keep an outstanding jump until the earlier page containing its row loads.
        store.requestFocus("stored-200", in: "existing")
        try await Task.sleep(for: .milliseconds(100))
        #expect(store.focusRequests["existing"] == "stored-200")
        for _ in stride(from: windowSize, to: messageCount, by: windowSize) {
            await store.loadEarlier("existing")
        }
        #expect(store.events["existing"]?.count == messageCount + 1)
        let target = try await waitForVisibleText(["Stored message 200"], in: host)
        #expect(store.focusRequests["existing"] == nil)
        #expect(target.contains("Stored message 200"))
    }

    private func scrollableTranscript(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView,
            let document = scroll.documentView,
            document.bounds.height > scroll.contentView.bounds.height + 100
        {
            return scroll
        }
        return view.subviews.lazy.compactMap(scrollableTranscript).first
    }

    private func waitForVisibleText(_ expected: [String], excluding excluded: String? = nil, in host: NSView)
        async throws -> String
    {
        // Count looks, not seconds: one recognition pass can take over a second on a busy runner.
        var text = ""
        for _ in 0..<20 {
            host.layoutSubtreeIfNeeded()
            text = try visibleText(in: host)
            let hasExcluded = excluded.map { text.contains($0) } ?? false
            if !hasExcluded, expected.allSatisfy({ text.contains($0) }) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        return text
    }

    private func visibleText(in host: NSView) throws -> String {
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let image = try #require(bitmap.cgImage)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }
}

@MainActor
private final class OpeningRoomClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    private let messageCount: Int
    private let bookkeepingCount: Int
    private let startedTail: Bool
    private(set) var sendCount = 0
    var arrivals: [(kind: String, thread: String, text: String)] = []

    init(messageCount: Int, bookkeepingCount: Int = 0, startedTail: Bool = false) {
        self.messageCount = messageCount
        self.bookkeepingCount = bookkeepingCount
        self.startedTail = startedTail
    }
    func connect() async throws {}
    func close() {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        switch method {
        case "groups.capabilities": return ["driver": true]
        case "groups.list":
            return [
                "rooms": [["room_id": "existing", "name": "Existing room", "members": [], "latest_seq": messageCount]]
            ]
        case "groups.log":
            let since = params["since_seq"] as? Int ?? 0
            let originalLatest = messageCount + bookkeepingCount
            let lastUserMessage = originalLatest + sendCount
            let latest = lastUserMessage + arrivals.count
            let end = min(latest, since + (params["limit"] as? Int ?? 500))
            let events: [[String: Any]] =
                since < end
                ? ((since + 1)...end).map { seq in
                    let arrival = seq > lastUserMessage ? arrivals[seq - lastUserMessage - 1] : nil
                    let kind: String
                    if let arrival {
                        kind = arrival.kind
                    } else if seq <= messageCount || seq > originalLatest {
                        kind = "message.user"
                    } else if startedTail && seq == originalLatest {
                        kind = "turn.started"
                    } else {
                        kind = "turn.settled"
                    }
                    return [
                        "seq": seq, "event_id": "stored-\(seq)",
                        "kind": kind,
                        "created_at": 1_700_000_000.0,
                        "payload": [
                            "text": arrival?.text ?? (seq > originalLatest ? "New message" : "Stored message \(seq)"),
                            "thread_id": arrival?.thread ?? "main", "member_id": "bot",
                        ],
                    ]
                } : []
            return ["events": events, "cursor": end, "latest_seq": latest, "has_more": end < latest]
        case "groups.state": return ["driver_status": ["working": false]]
        case "groups.send":
            sendCount += 1
            return [:]
        default: return [:]
        }
    }
}
