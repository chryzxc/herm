import AppKit
import Darwin
import SwiftUI
import Testing

@testable import Herm

@MainActor
private final class SessionSwitchTimingRPC: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    let rows: [[String: Any]]

    init(rows: [[String: Any]]) { self.rows = rows }
    func connect() async throws {}
    func close() {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        guard method == "session.resume" else { return [:] }
        try await Task.sleep(for: .milliseconds(30))
        let id = params["session_id"] as? String ?? ""
        return ["session_id": "runtime-\(id)", "session_key": id, "messages": [], "hydrating": true]
    }

    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        try await Task.sleep(for: .milliseconds(10))
        if path.contains("/timeline") { return ["entries": []] }
        let query = URLComponents(string: path)?.queryItems ?? []
        let limit = Int(query.first { $0.name == "limit" }?.value ?? "") ?? 120
        let offset = Int(query.first { $0.name == "offset" }?.value ?? "") ?? 0
        let upper = max(0, rows.count - offset)
        let page = Array(rows[max(0, upper - limit)..<upper])
        return ["messages": page, "pagination": ["returned": page.count]]
    }
}

@MainActor
struct ConversationTranscriptIntegrationTests {
    /// Match DockPopover's broad observation around an equatable transcript.
    struct Parent: View {
        @ObservedObject var model: DockModel
        let transcript: ConversationTranscriptView
        var timeline: SessionTraceModel? = nil
        @ViewBuilder
        var body: some View {
            let _ = model.isLoadingSessions
            if let timeline {
                HStack(spacing: 0) {
                    transcript.equatable()
                    SessionTraceView(model: model, trace: timeline).equatable().frame(width: 400)
                }
            } else {
                transcript.equatable()
            }
        }
    }

    final class RowEvaluations {
        var messageBodies = 0
        var timelineCanvases = 0
        var activityBodies = 0
    }

    struct Root: View {
        let parent: Parent
        let evaluations: RowEvaluations
        var scale: CGFloat = 1
        var workspaceSessions: [HermesSession]? = nil
        var isResizing = false

        @ViewBuilder private var surface: some View {
            if let workspaceSessions {
                DockWorkspaceShell(
                    toolbarHeight: 0, rail: { Color.dockSidebar.frame(width: 52) },
                    content: {
                        DockWorkspaceSplit(
                            leading: ScrollView {
                                LazyVStack(alignment: .leading, spacing: 0) {
                                    ForEach(workspaceSessions) { session in
                                        SessionNavSidebarSessionRow(
                                            session: session, selectedSessionID: nil,
                                            sessionStatus: .none,
                                            style: DockThemePalette(theme: DockThemeRuntime.current),
                                            repositoryName: nil, isPinned: false, isActive: false, isDeleting: false,
                                            isUpdatingVisibility: false, isRenaming: false, onSelect: { _ in },
                                            onTogglePin: { _ in }, onRename: { _, _ in false },
                                            onToggleHidden: { _, _ in false }, onRequestDelete: { _ in })
                                    }
                                }
                            },
                            trailing: parent,
                            leadingFraction: 0.25, minimumLeadingWidth: 300, minimumTrailingWidth: 720)
                    })
            } else {
                parent
            }
        }

        var body: some View {
            let content = surface.environment(\.dockHostResizing, isResizing)
            #if DEBUG
                content.environment(
                    \.conversationRowEvaluation,
                    { name, _ in
                        if name == "message" { evaluations.messageBodies += 1 }
                        if name == "timeline-canvas" { evaluations.timelineCanvases += 1 }
                        if name == "turn-activity" { evaluations.activityBodies += 1 }
                    }
                )
                .environment(\.dockWorkspaceScale, scale)
            #else
                content.environment(\.dockWorkspaceScale, scale)
            #endif
        }
    }

    @MainActor
    final class Fixture {
        let model: DockModel
        let controller = ConversationScrollController()
        let coordinator: ConversationTranscriptCoordinator
        let performance = ConversationPerformanceMonitor()
        let evaluations = RowEvaluations()
        let timeline: SessionTraceModel?
        let host: NSHostingView<Root>
        let window: NSWindow
        var layoutWorkMS = 0.0

        static func makeModel(sessionID: String, loadArchives: Bool, rpcClient: HermesRPCClientProtocol?) -> DockModel {
            let fixtureID = UUID().uuidString
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("herm-transcript-test-\(fixtureID)")
            let defaults = UserDefaults(suiteName: "Herm.TranscriptTests.\(fixtureID)")!
            return DockModel(
                sessionAgentStateFileURL: root.appendingPathComponent("agents.json"), defaults: defaults,
                initialSessionID: sessionID, botActivityFileURL: root.appendingPathComponent("bots.json"),
                loadArchives: loadArchives, rpcClient: rpcClient,
                sidebarSessionSeenStore: SidebarSessionSeenStore(defaults: defaults))
        }

        init(
            source: String? = nil, streaming: Bool = false, messages: [ChatMessage]? = nil,
            includeTimeline: Bool = false, trailingContentInset: CGFloat = 0,
            rpcClient: HermesRPCClientProtocol? = nil, initialUnreadIndex: Int? = nil,
            scale: CGFloat = 1, workspaceSessions: [HermesSession]? = nil,
            sessionID: String = "scroll-integration", loadArchives: Bool = true
        ) {
            timeline = includeTimeline ? SessionTraceModel() : nil
            coordinator = ConversationTranscriptCoordinator(controller: controller)
            _ = NSApplication.shared
            model = Self.makeModel(sessionID: sessionID, loadArchives: loadArchives, rpcClient: rpcClient)
            model.messages =
                messages
                ?? (0..<500).map { index in
                    ChatMessage(
                        role: .hermes,
                        text: ((index.isMultiple(of: 5) ? source : nil)
                            ?? String(repeating: "Paragraph **content** with `code` and wrapping text.\n\n", count: 6))
                            + "\nMessage \(index)")
                }
            if let initialUnreadIndex { model.unreadDividerMessageID = model.messages[initialUnreadIndex].id }
            if streaming {
                model.streamingMessageID = model.messages.last?.id
                model.streamingText.appendPresentation(source ?? "A streaming reply")
            }
            let transcriptCoordinator = coordinator
            let view = ConversationTranscriptView(
                model: model, controlCenter: ControlCenterModel(), botMode: BotModeModel(),
                messageActionState: ConversationMessageActionState(), voiceOutput: VoiceOutput(),
                conversationMetrics: .resolve(isFullscreen: true), conversationHermFaceID: nil,
                isShowingMessageSearch: .constant(false), pinnedMessageJumpID: .constant(nil),
                selectedChatImage: .constant(nil), trailingContentInset: trailingContentInset,
                coordinator: transcriptCoordinator
            )
            let rootView = Root(
                parent: Parent(model: model, transcript: view, timeline: timeline), evaluations: evaluations,
                scale: scale, workspaceSessions: workspaceSessions)
            host =
                workspaceSessions == nil
                ? NSHostingView(rootView: rootView) : DockWindowHostingView(rootView: rootView)
            host.sizingOptions = []
            let width: CGFloat = workspaceSessions != nil ? 1_320 : includeTimeline ? 1_040 : 640
            host.frame = NSRect(x: 0, y: 0, width: width, height: 600)
            window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
        }

        func settle() async throws {
            for _ in 0..<10 {
                let start = DispatchTime.now().uptimeNanoseconds
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                layoutWorkMS += Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        /// Settles until `condition` holds, for slow CI runners; gives up after about 5 s.
        func settle(until condition: () -> Bool) async throws {
            for _ in 0..<25 where !condition() { try await settle() }
        }

        func move(to top: CGFloat) throws {
            let clip = try #require(controller.clipView)
            let geometry = try #require(controller.geometry)
            let document = try #require(clip.documentView)
            let origin = document.isFlipped ? top : geometry.documentHeight - geometry.visibleHeight - top
            clip.scroll(to: NSPoint(x: 0, y: origin))
        }
    }

    @Test func wideningDuringResizeStartsTheMessageMapReadOnlyAfterRelease() async throws {
        let fixture = Fixture(
            messages: [.init(role: .hermes, text: "Current reply")],
            rpcClient: SessionSwitchTimingRPC(rows: []), loadArchives: false)
        fixture.model.sessionStorageID = "stored"
        fixture.model.transcriptHistoryCursor = .init(storageSessionID: "stored", profileID: nil)
        fixture.window.orderFrontRegardless()
        defer { fixture.window.orderOut(nil) }
        try await fixture.settle()
        #expect(fixture.model.hasUnloadedTranscript)
        #expect(fixture.model.transcriptTimelineTask == nil)

        fixture.host.rootView.isResizing = true
        fixture.window.setContentSize(NSSize(width: 980, height: 600))
        try await fixture.settle()
        #expect(fixture.host.bounds.width >= 980)
        #expect(fixture.model.transcriptTimelineTask == nil)

        fixture.host.rootView.isResizing = false
        try await fixture.settle(until: { fixture.model.transcriptTimelineTask != nil })
        #expect(fixture.model.transcriptTimelineTask != nil)
    }

    @Test func unreadDividerMountsAndJumpsToItsMessage() async throws {
        let messages = (0..<60).map { ChatMessage(role: .hermes, text: "Reply \($0)") }
        let fixture = Fixture(messages: messages)
        fixture.window.orderFrontRegardless()
        defer { fixture.window.orderOut(nil) }
        try await fixture.settle()
        let previousNavigation = fixture.coordinator.navigationGeneration
        fixture.model.unreadDividerMessageID = messages[20].id
        try await fixture.settle()
        #expect(fixture.coordinator.navigationGeneration == previousNavigation + 1)
        #expect(fixture.coordinator.mountedRange.contains(20))
        let row = try #require(fixture.coordinator.rowViewports.first { $0.target.messageID == messages[20].id })
        let geometry = try #require(fixture.controller.geometry)
        #expect(row.minY >= geometry.visibleTop - 2)
        #expect(row.minY < geometry.visibleTop + geometry.visibleHeight)
        #expect(!fixture.coordinator.presentation.isAtBottom)
    }

    @Test(arguments: [false, true])
    func finishingAnActivityHeavyReplyPreservesScrollPosition(browsingHistory: Bool) async throws {
        let messages = (0..<20).map { index in
            ChatMessage(role: .hermes, text: "Earlier reply \(index)\n\n" + String(repeating: "Paragraph. ", count: 45))
        }
        let fixture = Fixture(messages: messages)
        let model = fixture.model
        let sessionID = try #require(model.sessionID)
        model.receiveGatewayEvent("message.start", params: ["session_id": sessionID, "payload": [:]])
        let replyID = try #require(model.streamingMessageID)
        let text = "The reply is ready."
        model.receiveGatewayEvent(
            "message.delta", params: ["session_id": sessionID, "payload": ["delta": text]])
        model.flushStreamingMessage()
        model.streamingTurnActivity = (0..<24).map { index in
            ActiveToolCall(
                id: "step-\(index)", name: "terminal", input: "Fixture step", context: "",
                startedAt: .distantPast, isComplete: true)
        }
        fixture.window.orderFrontRegardless()
        defer { fixture.window.orderOut(nil) }
        try await fixture.settle()

        if browsingHistory {
            let row = try #require(fixture.coordinator.rowViewports.first { $0.index == 14 })
            try fixture.move(to: row.minY + 20)
            try await fixture.settle()
        }
        let before = try #require(fixture.controller.geometry)
        #expect(fixture.coordinator.presentation.isAtBottom == !browsingHistory)

        model.receiveGatewayEvent("message.complete", params: ["session_id": sessionID, "payload": ["text": text]])
        try await fixture.settle()

        let after = try #require(fixture.controller.geometry)
        #expect(model.messages.last?.id == replyID)
        #expect(model.messages.last?.text == text)
        #expect(after.documentHeight < before.documentHeight - 100)
        #expect(fixture.coordinator.presentation.isAtBottom == !browsingHistory)
        if browsingHistory {
            #expect(abs(after.visibleTop - before.visibleTop) < 1)
        } else {
            #expect(after.distanceToBottom < 1)
        }
    }

    @Test func initialUnreadPositionSurvivesAppearance() async throws {
        let messages = (0..<60).map { ChatMessage(role: .hermes, text: "Reply \($0)") }
        let fixture = Fixture(messages: messages, initialUnreadIndex: 20)
        fixture.window.orderFrontRegardless()
        defer { fixture.window.orderOut(nil) }
        try await fixture.settle()
        #expect(fixture.coordinator.mountedRange.contains(20))
        let row = try #require(fixture.coordinator.rowViewports.first { $0.target.messageID == messages[20].id })
        let geometry = try #require(fixture.controller.geometry)
        #expect(row.minY >= geometry.visibleTop - 2)
        #expect(row.minY < geometry.visibleTop + geometry.visibleHeight)
        #expect(!fixture.coordinator.presentation.isAtBottom)
    }

    @Test(arguments: [false, true])
    func delayedUnreadMarkerDoesNotOverrideAChosenReadingPosition(moved: Bool) async throws {
        let messages = (0..<60).map { ChatMessage(role: .hermes, text: "Reply \($0)") }
        let fixture = Fixture(messages: messages)
        defer { fixture.window.orderOut(nil) }
        try await fixture.settle()
        let geometry = try #require(fixture.controller.geometry)
        if moved {
            fixture.coordinator.userMoved(geometry, delta: -10)
        }
        fixture.model.unreadDividerMessageID = messages[20].id
        try await fixture.settle()
        #expect(fixture.coordinator.mountedRange.contains(20) == !moved)
        if moved {
            #expect(abs((try #require(fixture.controller.geometry)).visibleTop - geometry.visibleTop) < 1)
        }
    }

    @Test func unreadPositionSurvivesPreviewPromotion() async throws {
        let messages = (0..<60).map { ChatMessage(role: .hermes, text: "Reply \($0)") }
        let fixture = Fixture(messages: messages)
        fixture.model.sessionTranscriptPreview = SessionTranscriptPreview(
            messages: messages, rowIDs: [:], references: [:])
        fixture.model.sessionTranscriptLoadState = .refreshing
        fixture.window.orderFrontRegardless()
        defer { fixture.window.orderOut(nil) }
        try await fixture.settle()
        fixture.model.unreadDividerMessageID = messages[20].id
        fixture.model.sessionTranscriptPreview = nil
        fixture.model.sessionTranscriptLoadState = .ready
        try await fixture.settle()
        #expect(fixture.coordinator.mountedRange.contains(20))
        let row = try #require(fixture.coordinator.rowViewports.first { $0.target.messageID == messages[20].id })
        let geometry = try #require(fixture.controller.geometry)
        #expect(row.minY >= geometry.visibleTop - 2)
        #expect(row.minY < geometry.visibleTop + geometry.visibleHeight)
        #expect(!fixture.coordinator.presentation.isAtBottom)
    }

    @Test func visibleHistoryWaitsForAdjacentPreparation() async throws {
        let source = "```swift\n" + String(repeating: "let value = 42 // complete line\n", count: 2_000) + "```"
        let fixture = Fixture(source: source)
        fixture.controller.allowsOccludedPreparationForTesting = true
        fixture.window.orderFrontRegardless()
        defer { fixture.window.orderOut(nil) }
        try await fixture.settle()
        let original = fixture.coordinator.mountedRange
        let first = try #require(fixture.coordinator.rowViewports.min { $0.index < $1.index })
        NativeMarkdownCompletedHeightCache.removeAll()
        fixture.controller.userScrollDidMove()
        try fixture.move(to: first.minY + 20)
        fixture.host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(20))
        fixture.controller.userScrollDidSettle()
        let deadline = Date().addingTimeInterval(20)
        while fixture.coordinator.mountedRange == original, Date() < deadline {
            fixture.host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(fixture.coordinator.mountedRange.lowerBound < original.lowerBound)
        #expect(fixture.coordinator.mountedRange.lowerBound >= original.lowerBound - ConversationMessageWindow.pageSize)
        try await fixture.settle()
        #expect(fixture.coordinator.pendingPage == nil)
    }

    @Test(arguments: [CGFloat(220), CGFloat(360)], [CGFloat(1.1), CGFloat(0.96)])
    func railSpaceKeepsTheNativeScrollbarAtTheOuterEdge(railWidth: CGFloat, scale: CGFloat) async throws {
        let fixture = Fixture(trailingContentInset: railWidth, scale: scale)
        defer { fixture.window.orderOut(nil) }
        try await fixture.settle()
        let scroll = try #require(fixture.controller.clipView?.superview as? NSScrollView)
        let scrollFrame = fixture.host.convert(scroll.bounds, from: scroll)
        #expect(abs(scrollFrame.maxX - fixture.host.bounds.maxX) < 1)
        func containers(_ view: NSView) -> [NativeMarkdownDocumentContainerView] {
            (view as? NativeMarkdownDocumentContainerView).map { [$0] } ?? view.subviews.flatMap(containers)
        }
        let bodies = containers(fixture.host)
        #expect(!bodies.isEmpty)
        for body in bodies {
            let frame = fixture.host.convert(body.bounds, from: body)
            #expect(frame.maxX <= fixture.host.bounds.maxX - railWidth + 1)
        }
        let before = try #require(fixture.controller.geometry)
        try fixture.move(to: max(0, before.visibleTop - 80))
        #expect(try #require(fixture.controller.geometry).visibleTop < before.visibleTop)
    }

    @Test func explicitRailReplyJumpRevealsTheTailWhileBrowsingHistory() async throws {
        let fixture = Fixture()
        defer { fixture.window.orderOut(nil) }
        try await fixture.settle()
        let geometry = try #require(fixture.controller.geometry)
        try fixture.move(to: max(0, geometry.visibleTop - 200))
        fixture.coordinator.presentation.isAtBottom = false
        try await fixture.settle()
        let original = fixture.host.rootView.parent.transcript
        let jumping = ConversationTranscriptView(
            model: original.model, controlCenter: original.controlCenter, botMode: original.botMode,
            messageActionState: original.messageActionState, voiceOutput: original.voiceOutput,
            conversationMetrics: original.conversationMetrics, conversationHermFaceID: nil,
            isShowingMessageSearch: .constant(false), pinnedMessageJumpID: .constant(nil),
            selectedChatImage: .constant(nil), latestJumpRequest: 1, coordinator: fixture.coordinator)
        #expect(original != jumping)
        fixture.host.rootView = Root(
            parent: Parent(model: fixture.model, transcript: jumping), evaluations: fixture.evaluations)
        try await fixture.settle()
        #expect(fixture.coordinator.presentation.isAtBottom)
        #expect(fixture.coordinator.mountedRange.upperBound == fixture.model.messages.count)
        let after = try #require(fixture.controller.geometry)
        #expect(after.documentHeight - after.visibleHeight - after.visibleTop < 2)
    }

    @Test func productionPagingKeepsTheVisibleMessageWithoutManualCorrection() async throws {
        try await checkProductionPaging()
    }

    @Test func prependResolutionPreservesVisibleAnchor() async throws {
        let pending = ChatMessage(role: .user, text: "Pending prompt")
        let rows = (0..<30).map { ChatMessage(role: .hermes, text: "Stored reply \($0)") }
        let fixture = Fixture(messages: rows + [pending])
        defer { fixture.window.orderOut(nil) }
        let model = fixture.model
        model.pendingSessionSends.append(
            SessionPendingSend(
                id: UUID(), owner: model.composerDraftKey,
                snapshot: SessionComposerDraft(
                    text: pending.text, images: [], pdfURLs: [], contexts: [], replyQuote: nil,
                    attachmentError: nil, pdfError: nil), message: pending, baselineRowID: 10, phase: .uncertain))
        try await fixture.settle()
        let geometry = try #require(fixture.controller.geometry)
        try fixture.move(to: max(0, geometry.visibleTop - 200))
        fixture.coordinator.presentation.isAtBottom = false
        try await fixture.settle()
        let before = try #require(fixture.controller.geometry)
        let anchor = try #require(
            fixture.coordinator.rowViewports.first {
                $0.maxY > before.visibleTop && $0.minY < before.visibleTop + before.visibleHeight
            })
        let offset = anchor.minY - before.visibleTop
        model.prependEarlierTranscript(
            [["row_id": 11, "role": "user", "content": pending.text]],
            cursor: TranscriptHistoryCursor(storageSessionID: "stored", profileID: nil))
        try await fixture.settle()
        let after = try #require(fixture.coordinator.rowViewports.first { $0.target == anchor.target })
        #expect(abs(after.minY - (try #require(fixture.controller.geometry)).visibleTop - offset) < 1)
        #expect(model.pendingSessionSends.isEmpty)
        #expect(model.messages.filter { $0.id == pending.id }.count == 1)
        #expect(model.lastTranscriptPrepend?.resultingCount == model.messages.count)
    }

    @Test func cachedTranscriptPromotesToFreshRowsWithoutChangingTheirIdentity() async throws {
        let fixture = Fixture(
            messages: (0..<36).map {
                ChatMessage(role: .hermes, text: String(repeating: "Cached reply \($0). ", count: 20))
            })
        defer { fixture.window.orderOut(nil) }
        let cached = fixture.model.messages
        fixture.model.positionsAtUnreadOnResume = false
        fixture.model.sessionStorageID = "stored-session"
        fixture.model.storageIDsByRuntimeID["requested-session"] = "stored-session"
        fixture.model.storageIDsByRuntimeID["resolved-runtime"] = "stored-session"
        fixture.model.sessionID = "requested-session"
        fixture.model.messages = []
        fixture.model.sessionTranscriptPreview = SessionTranscriptPreview(
            messages: cached, rowIDs: [:], references: [:])
        fixture.model.sessionTranscriptLoadState = .refreshing
        try await fixture.settle()
        #expect(fixture.coordinator.sessionID == fixture.model.transcriptPresentationID)
        #expect(!fixture.coordinator.rowViewports.isEmpty)
        let geometry = try #require(fixture.controller.geometry)
        try fixture.move(to: max(0, geometry.visibleTop - 200))
        fixture.coordinator.presentation.isAtBottom = false
        try await fixture.settle()
        let visible = try #require(fixture.controller.geometry)
        let anchor = try #require(
            fixture.coordinator.rowViewports.filter {
                $0.maxY > visible.visibleTop && $0.minY < visible.visibleTop + visible.visibleHeight
            }.min { $0.index < $1.index })
        let offset = anchor.minY - visible.visibleTop

        fixture.model.sessionID = "resolved-runtime"
        fixture.model.messages = (0..<10).map { ChatMessage(role: .user, text: "Older \($0)") } + cached
        fixture.model.sessionTranscriptPreview = nil
        fixture.model.sessionTranscriptLoadState = .ready
        try await fixture.settle()
        #expect(fixture.coordinator.sessionID == fixture.model.transcriptPresentationID)
        #expect(
            fixture.coordinator.rowViewports.allSatisfy { row in
                fixture.model.messages.contains { $0.id == row.target.messageID }
            })
        let restored = try #require(
            fixture.coordinator.rowViewports.first { $0.target.messageID == anchor.target.messageID })
        #expect(abs(restored.minY - (try #require(fixture.controller.geometry)).visibleTop - offset) < 1)
    }

    @Test func streamingTailStillAllowsPagingWhileBrowsingHistory() async throws {
        try await checkProductionPaging(streaming: true)
    }

    @Test func largerPagesPreserveAnchorsAcrossTallMarkdownAndCodeRows() async throws {
        let source =
            String(repeating: "A tall **Markdown** paragraph with `inline code`.\n\n", count: 240)
            + "```swift\n" + String(repeating: "let value = 42 // source line\n", count: 500) + "```\n"
        try await checkProductionPaging(source: source, streaming: true)
    }

    @Test(arguments: [false, true])
    func activityAndHiddenRowsStillAllowEarlierPaging(includesHiddenRows: Bool) async throws {
        let messages = (0..<60).map { index in
            let activity: [ActiveToolCall] =
                index.isMultiple(of: 3)
                ? [
                    ActiveToolCall(
                        id: "tool-\(index)", name: "terminal", input: "Synthetic command", context: "",
                        startedAt: .distantPast, result: "Done", isComplete: true)
                ] : []
            return ChatMessage(
                role: .hermes,
                text: includesHiddenRows && index % 3 == 1
                    ? "" : String(repeating: "History message \(index).\n\n", count: 8),
                activity: activity)
        }
        let fixture = Fixture(messages: messages)
        defer { fixture.window.orderOut(nil) }
        try await fixture.settle()
        #expect(fixture.coordinator.rowViewports.count == fixture.coordinator.mountedRange.count)
        let previousRange = fixture.coordinator.mountedRange
        let anchor = try #require(
            fixture.coordinator.rowViewports
                .filter { $0.maxY > $0.minY }.min { $0.index < $1.index })
        try fixture.move(to: anchor.minY + 40)
        try fixture.move(to: anchor.minY + 20)
        let offset = anchor.minY - (try #require(fixture.controller.geometry)).visibleTop
        try await fixture.settle()
        #expect(fixture.coordinator.mountedRange.lowerBound < previousRange.lowerBound)
        #expect(fixture.coordinator.pendingPage == nil)
        let restored = try #require(fixture.coordinator.rowViewports.first { $0.target == anchor.target })
        #expect(abs(restored.minY - (try #require(fixture.controller.geometry)).visibleTop - offset) < 1)
    }

    @Test func storedHistoryPrependBecomesVisibleWithActivityRows() async throws {
        let messages = (0..<12).map { index in
            ChatMessage(
                role: .hermes, text: String(repeating: "Loaded reply \(index).\n\n", count: 8),
                activity: [
                    ActiveToolCall(
                        id: "loaded-\(index)", name: "terminal", input: "Synthetic command",
                        context: "", startedAt: .distantPast, result: "Done", isComplete: true)
                ])
        }
        let fixture = Fixture(messages: messages)
        defer { fixture.window.orderOut(nil) }
        try await fixture.settle()
        let anchor = try #require(fixture.coordinator.rowViewports.min { $0.index < $1.index })
        let earlier = (0..<4).map { ChatMessage(role: .user, text: "Earlier stored message \($0)") }
        var requested = false
        fixture.coordinator.onEarlierHistory = {
            guard !requested else { return }
            requested = true
            fixture.model.messages = earlier + fixture.model.messages
            fixture.model.lastTranscriptPrepend = .init(generation: 1, count: 4, resultingCount: 16)
        }
        defer { fixture.coordinator.onEarlierHistory = {} }
        try fixture.move(to: anchor.minY + 40)
        try fixture.move(to: anchor.minY + 20)
        let offset = anchor.minY - (try #require(fixture.controller.geometry)).visibleTop
        try await fixture.settle(until: { requested && fixture.coordinator.pendingPage == nil })
        try await fixture.settle()
        #expect(requested)
        #expect(fixture.coordinator.mountedRange.lowerBound == 0)
        #expect(Set(earlier.map(\.id)).isSubset(of: Set(fixture.coordinator.rowViewports.map { $0.target.messageID })))
        #expect(fixture.coordinator.pendingPage == nil)
        let restored = try #require(fixture.coordinator.rowViewports.first { $0.target == anchor.target })
        #expect(abs(restored.minY - (try #require(fixture.controller.geometry)).visibleTop - offset) < 1)
    }

    func checkProductionPaging(source: String? = nil, streaming: Bool = false) async throws {
        let fixture = Fixture(source: source, streaming: streaming)
        defer { fixture.window.orderOut(nil) }
        try await fixture.settle()
        // Test four real transitions without one direction exhausting the transcript.
        fixture.coordinator.jump(to: 250)
        try await fixture.settle()
        for earlier in [true, true, false, false] {
            let previousRange = fixture.coordinator.mountedRange
            let previousPages = fixture.coordinator.performance.pageTransactions
            let previousCorrections = fixture.coordinator.performance.anchorCorrections
            let before = fixture.coordinator.rowViewports
            let anchor = try #require(earlier ? before.min { $0.index < $1.index } : before.max { $0.index < $1.index })
            let geometry = try #require(fixture.controller.geometry)
            let target = earlier ? anchor.minY + 20 : anchor.maxY - geometry.visibleHeight - 20
            try fixture.move(to: target)
            try fixture.move(to: target + (earlier ? -10 : 10))
            let offset = anchor.minY - (try #require(fixture.controller.geometry)).visibleTop
            if streaming { fixture.model.streamingText.appendPresentation("\n\nA live update while browsing.") }
            try await fixture.settle()
            let restored = try #require(fixture.coordinator.rowViewports.first { $0.target == anchor.target })
            let current = try #require(fixture.controller.geometry)
            #expect(abs(restored.minY - current.visibleTop - offset) < 1)
            #expect(fixture.coordinator.rowViewports.count <= ConversationMessageWindow.maxMountedRowCount)
            #expect(fixture.coordinator.pendingPage == nil)
            let range = fixture.coordinator.mountedRange
            let revealed =
                earlier ? previousRange.lowerBound - range.lowerBound : range.upperBound - previousRange.upperBound
            let remaining = earlier ? previousRange.lowerBound : fixture.model.messages.count - previousRange.upperBound
            let installs = fixture.coordinator.performance.pageTransactions - previousPages
            #expect(revealed > 0 && revealed <= min(ConversationMessageWindow.pageSize, remaining))
            #expect(revealed <= installs * ConversationMessageWindow.mountSliceLimit)
            #expect(fixture.coordinator.performance.anchorCorrections == previousCorrections + installs)
        }
        #expect(fixture.coordinator.performance.pageTransactions >= 4)
    }

    @Test func unrelatedParentRefreshDoesNotEvaluateMessageBodiesOrMeasureMarkdown() async throws {
        let fixture = Fixture()
        defer { fixture.window.orderOut(nil) }
        try await fixture.settle()
        let beforeBodies = fixture.evaluations.messageBodies
        func containers(_ view: NSView) -> [NativeMarkdownDocumentContainerView] {
            (view as? NativeMarkdownDocumentContainerView).map { [$0] } ?? view.subviews.flatMap(containers)
        }
        let beforeContainers = containers(fixture.host)
        let beforeMeasurements = beforeContainers.map(\.sectionMeasurementCount)
        #expect(!beforeContainers.isEmpty)
        #if DEBUG
            #expect(beforeBodies > 0)
        #endif
        fixture.model.sessions = []
        fixture.model.isLoadingSessions = true
        fixture.model.runtimeConfigurationError = "Unrelated synthetic refresh"
        try await fixture.settle()
        #expect(fixture.evaluations.messageBodies == beforeBodies)
        #expect(containers(fixture.host).map(ObjectIdentifier.init) == beforeContainers.map(ObjectIdentifier.init))
        #expect(containers(fixture.host).map(\.sectionMeasurementCount) == beforeMeasurements)
        let beforeRelevant = fixture.coordinator.performance.transcriptEvaluations
        fixture.model.approvalText = "A visible synthetic approval"
        try await fixture.settle()
        #expect(fixture.coordinator.performance.transcriptEvaluations > beforeRelevant)
    }

    @Test(arguments: [false, true])
    func concurrentSessionBurstsKeepCompletedRowsAndScrollPositionStable(browsingHistory: Bool) async throws {
        let fixture = Fixture(
            source: String(repeating: "Long **Markdown** paragraph with `code` and wrapping text.\n\n", count: 160),
            streaming: true)
        defer { fixture.window.orderOut(nil) }
        fixture.model.sessions = (0..<8).map {
            HermesSession(
                id: "background-\($0)", title: "Background \($0)", preview: "", startedAt: nil,
                messageCount: 500, source: "test", isWorking: true)
        }
        try await fixture.settle()
        if browsingHistory {
            fixture.coordinator.jump(to: 250)
            try await fixture.settle()
            let row = try #require(fixture.coordinator.rowViewports.first { $0.index == 250 })
            try fixture.move(to: row.minY + 20)
            try await fixture.settle()
        }
        // Slow runners keep mounting rows after a jump; baseline once body evaluations hold steady.
        var stable = 0
        for _ in 0..<20 where stable < 2 {
            let count = fixture.evaluations.messageBodies
            try await fixture.settle()
            stable = fixture.evaluations.messageBodies == count ? stable + 1 : 0
        }
        let streamingID = fixture.model.streamingMessageID
        let beforeRows = fixture.coordinator.rowViewports.filter { $0.target.messageID != streamingID }
        let beforeBodies = fixture.evaluations.messageBodies
        let beforeTop = try #require(fixture.controller.geometry).visibleTop
        func containers(_ view: NSView) -> [NativeMarkdownDocumentContainerView] {
            (view as? NativeMarkdownDocumentContainerView).map { [$0] } ?? view.subviews.flatMap(containers)
        }
        let beforeContainers = containers(fixture.host)
        let beforeMeasurements = beforeContainers.map(\.sectionMeasurementCount)
        let initialText = fixture.model.streamingText.text
        var receivedText = ""
        for batch in 0..<5 {
            for index in 0..<200 {
                let owner = "background-\(index % 8)"
                fixture.model.receiveGatewayEvent(
                    "message.delta",
                    params: [
                        "session_id": owner, "payload": ["delta": "Background chunk \(index)"],
                    ])
                fixture.model.receiveGatewayEvent(
                    "tool.call",
                    params: [
                        "session_id": owner,
                        "payload": [
                            "id": "\(batch)-\(index)", "name": "terminal", "args": ["command": "echo synthetic"],
                        ],
                    ])
                fixture.model.botLiveSteps[owner] = "Background step \(batch)-\(index)"
            }
            let delta = "\n\nVisible-session chunk \(batch)."
            receivedText += delta
            fixture.model.streamingText.appendPresentation(delta)
            fixture.model.activeToolCalls.append(
                ActiveToolCall(
                    id: "current-\(batch)", name: "terminal",
                    input: "Selected-session tool", context: "", startedAt: .distantPast, isComplete: false))
            fixture.model.isLoadingSessions.toggle()
            try await fixture.settle()
        }
        #expect(fixture.model.streamingText.text == initialText + receivedText)
        #expect(fixture.model.sessions.count == 8 && fixture.model.sessions.allSatisfy(\.isWorking))
        #expect(fixture.model.sessionActivityLabels.keys.filter { $0.hasPrefix("background-") }.count == 8)
        #expect(fixture.model.activeToolCalls.count == 5)
        #expect(fixture.evaluations.messageBodies == beforeBodies)
        #expect(fixture.coordinator.mountedRange.count <= ConversationMessageWindow.maxMountedRowCount)
        for row in beforeRows {
            let current = try #require(fixture.coordinator.rowViewports.first { $0.target == row.target })
            #expect(abs((current.maxY - current.minY) - (row.maxY - row.minY)) < 1)
        }
        if browsingHistory {
            #expect(abs((try #require(fixture.controller.geometry)).visibleTop - beforeTop) < 1)
            #expect(containers(fixture.host).map(ObjectIdentifier.init) == beforeContainers.map(ObjectIdentifier.init))
            #expect(containers(fixture.host).map(\.sectionMeasurementCount) == beforeMeasurements)
            let range = fixture.coordinator.mountedRange
            let first = try #require(fixture.coordinator.rowViewports.min { $0.index < $1.index })
            try fixture.move(to: first.minY + 20)
            try fixture.move(to: first.minY + 10)
            let offset = first.minY - (try #require(fixture.controller.geometry)).visibleTop
            try await fixture.settle()
            #expect(fixture.coordinator.mountedRange.lowerBound < range.lowerBound)
            #expect(fixture.coordinator.pendingPage == nil)
            let restored = try #require(fixture.coordinator.rowViewports.first { $0.target == first.target })
            #expect(abs(restored.minY - (try #require(fixture.controller.geometry)).visibleTop - offset) < 1)
        }
    }

    @Test func botStepUpdatesOnlyEvaluateTheirOwningActivityRow() async throws {
        let messages = (0..<60).map { index in
            ChatMessage(
                role: .hermes, text: "Completed reply \(index)",
                activity: [
                    ActiveToolCall(
                        id: "call-\(index)", name: "terminal", input: "Synthetic tool",
                        context: "", startedAt: .distantPast, isComplete: true)
                ])
        }
        let fixture = Fixture(messages: messages)
        defer { fixture.window.orderOut(nil) }
        let record = BotActivityRecord(
            id: "bot-dispatch:call-59", originSessionID: "scroll-integration",
            botID: "fixture-bot", botName: "Bot", summary: "Waiting for input", state: .waiting)
        fixture.model.restoreBotActivityArchive(["scroll-integration": [record]])
        fixture.model.botLiveSteps = [record.id: "Original step"]
        try await fixture.settle()
        // A cold runner can still be mounting rows; take the baseline once evaluations stop changing.
        for _ in 0..<25 {
            let before = (fixture.evaluations.messageBodies, fixture.evaluations.activityBodies)
            try await fixture.settle()
            if (fixture.evaluations.messageBodies, fixture.evaluations.activityBodies) == before { break }
        }
        let bodies = fixture.evaluations.messageBodies
        let activity = fixture.evaluations.activityBodies
        #if DEBUG
            #expect(activity > 0)
        #endif
        fixture.model.botLiveSteps[record.id] = "Current step"
        try await fixture.settle()
        #expect(fixture.evaluations.messageBodies == bodies)
        #if DEBUG
            #expect(fixture.evaluations.activityBodies == activity + 1)
        #endif
        fixture.model.botLiveSteps["unrelated-record"] = "Background step"
        try await fixture.settle()
        #if DEBUG
            #expect(fixture.evaluations.activityBodies == activity + 1)
        #endif
        var completed = record
        completed.state = .completed
        fixture.model.replaceBotActivityRecord(
            completed, at: try #require(fixture.model.botActivityIndex.location(for: record.id)))
        try await fixture.settle()
        #expect(fixture.evaluations.messageBodies == bodies)
        #if DEBUG
            #expect(fixture.evaluations.activityBodies == activity + 2)
        #endif
    }

    @Test func thousandLiveToolsKeepHistoryAndStreamingTextStable() async throws {
        let fixture = Fixture(streaming: true)
        defer { fixture.window.orderOut(nil) }
        var calls = (0..<1_000).map { index in
            ActiveToolCall(
                id: "tool-\(index)", name: "terminal", input: "", context: "", startedAt: .distantPast,
                isComplete: false)
        }
        fixture.model.activeToolCalls = calls
        try await fixture.settle()
        fixture.coordinator.jump(to: 250)
        try await fixture.settle()
        let row = try #require(fixture.coordinator.rowViewports.first { $0.index == 250 })
        try fixture.move(to: row.minY + 20)
        try await fixture.settle()
        let top = try #require(fixture.controller.geometry).visibleTop
        let bodies = fixture.evaluations.messageBodies
        let initial = fixture.model.streamingText.text
        calls[500].isComplete = true
        fixture.model.activeToolCalls = calls
        fixture.model.streamingText.appendPresentation(" exact streamed suffix")
        try await fixture.settle()
        #expect(fixture.model.streamingTurnActivity.map(\.id) == calls.map(\.id))
        #expect(fixture.model.streamingTurnActivity[500].isComplete)
        #expect(fixture.model.streamingText.text == initial + " exact streamed suffix")
        #expect(fixture.evaluations.messageBodies == bodies)
        #expect(abs((try #require(fixture.controller.geometry)).visibleTop - top) < 1)
    }

    /// Long Markdown turns of uneven height (prose, lists, tables, code) through the
    /// real resume path; every frame after returning must show the message the
    /// reader left at the same offset, with or without a cached transcript.
    @Test(.serialized, arguments: [true, false])
    func sessionReturnKeepsTheLastViewedMessageInLongMarkdown(cached: Bool) async throws {
        func reply(_ turn: Int) -> String {
            var text = "## Turn \(turn) analysis\n\n"
            for paragraph in 0..<(3 + turn % 7) {
                text += "Paragraph \(paragraph) explains **why** the `Coordinator` keeps its anchor while "
                text += String(
                    repeating: "rows above it measure Markdown asynchronously and grow. ", count: 4 + turn % 5)
                text += "\n\n"
            }
            text +=
                (0..<(2 + turn % 4)).map { "- Item \($0) with `inline code` and a [link](https://example.com)" }
                .joined(separator: "\n") + "\n\n"
            if turn.isMultiple(of: 3) {
                text += "| Column | Value | Notes |\n|---|---|---|\n"
                text += (0..<6).map { "| row \($0) | \($0 * turn) | some wrapped table text |" }.joined(separator: "\n")
                text += "\n\n"
            }
            if turn.isMultiple(of: 2) {
                text += "```swift\n" + String(repeating: "let value = compute(input) // line\n", count: 10 + turn * 7)
                text += "```\n\n"
            }
            return text + "End of turn \(turn)."
        }
        func session(_ id: String) -> HermesSession {
            HermesSession(id: id, title: id, preview: "", startedAt: nil, messageCount: 0, source: "test")
        }
        var rows: [[String: Any]] = []
        for turn in 0..<40 {
            rows.append(["id": rows.count + 1, "role": "user", "content": "Question \(turn): walk me through it."])
            rows.append(["id": rows.count + 1, "role": "assistant", "content": reply(turn)])
        }
        let fixture = Fixture(messages: [], rpcClient: SessionSwitchTimingRPC(rows: rows))
        defer { fixture.window.orderOut(nil) }
        try await fixture.settle()
        #expect(await fixture.model.resumeSession(session("a"), reportFailure: true))
        try await fixture.settle()
        let sessionA = try #require(fixture.model.transcriptPresentationID)
        for _ in 0..<5 {
            let geometry = try #require(fixture.controller.geometry)
            try fixture.move(to: max(0, geometry.visibleTop - 2_500))
            try await fixture.settle()
        }
        try fixture.move(to: try #require(fixture.controller.geometry).visibleTop - 137)
        try await fixture.settle()
        func topRow() throws -> (text: String, offset: CGFloat)? {
            let geometry = try #require(fixture.controller.geometry)
            let messages = fixture.model.displayedTranscriptMessages
            guard
                let row = fixture.coordinator.rowViewports.filter({
                    $0.maxY > geometry.visibleTop && $0.minY < geometry.visibleTop + geometry.visibleHeight
                }).min(by: { $0.index < $1.index }), messages.indices.contains(row.index)
            else { return nil }
            return (String(messages[row.index].text.prefix(40)), row.minY - geometry.visibleTop)
        }
        for cycle in 0..<3 {
            if cycle > 0 {
                try fixture.move(to: try #require(fixture.controller.geometry).visibleTop - CGFloat(900 * cycle + 61))
                try await fixture.settle()
            }
            let left = try #require(try topRow())
            #expect(await fixture.model.resumeSession(session("b"), reportFailure: true))
            try await fixture.settle()
            if !cached { fixture.model.sessionTranscriptCache.removeAll() }
            if !cached, cycle == 1 {
                // An intermediate visit can end before even the first transcript page arrives.
                fixture.coordinator.reset(sessionID: sessionA, totalCount: 0, bubbleCount: 0)
                fixture.coordinator.reset(
                    sessionID: fixture.model.transcriptPresentationID, totalCount: 0, bubbleCount: 0)
            }
            let back = Task { await fixture.model.resumeSession(session("a"), reportFailure: true) }
            var frames: [String] = []
            var wrong = 0
            var hidden = 0
            for _ in 0..<100 {
                fixture.host.layoutSubtreeIfNeeded()
                fixture.host.displayIfNeeded()
                if fixture.controller.clipView?.enclosingScrollView?.alphaValue == 0 {
                    hidden += 1
                } else if fixture.coordinator.sessionID == sessionA, let top = try topRow() {
                    if top.text != left.text || abs(top.offset - left.offset) >= 2 { wrong += 1 }
                    let frame = "\(top.text.suffix(20))|\(Int(top.offset))"
                    if frames.last != frame { frames.append(frame) }
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(await back.value)
            let landed = try #require(try topRow())
            #expect(landed.text == left.text, "cycle \(cycle)")
            #expect(abs(landed.offset - left.offset) < 2, "cycle \(cycle)")
            #expect(hidden < 15, "cycle \(cycle) concealed for \(hidden) frames")
            #expect(wrong == 0, "cycle \(cycle) left \(Int(left.offset)); frames \(frames)")
        }
    }

    @Test func sessionReplacementResetsProductionMountingAndRejectsOldGeometry() async throws {
        let fixture = Fixture()
        defer { fixture.window.orderOut(nil) }
        try await fixture.settle()
        let clip = try #require(fixture.controller.clipView)
        let document = try #require(clip.documentView)
        let stale = ConversationTranscriptLayout(
            sessionID: fixture.coordinator.sessionID,
            generation: fixture.coordinator.generation, range: fixture.coordinator.mountedRange,
            rows: fixture.coordinator.rowViewports)
        fixture.model.sessionID = "replacement"
        fixture.model.messages = (0..<4).map { ChatMessage(role: .hermes, text: "Replacement message \($0)") }
        try await fixture.settle()
        fixture.coordinator.receiveLayout(stale)
        #expect(fixture.controller.clipView === clip, "Session selection should reuse the native scroll view")
        #expect(clip.documentView === document, "The native document boundary should also stay mounted")
        #expect(fixture.coordinator.sessionID == fixture.model.transcriptPresentationID)
        #expect(fixture.coordinator.mountedRange == 0..<4)
        #expect(fixture.coordinator.pendingPage == nil)
        #expect(fixture.coordinator.rowViewports.allSatisfy { $0.target.sessionID == "replacement" })
        #expect(fixture.coordinator.rowViewports.count == 4)
        #expect(fixture.coordinator.presentation.isAtBottom)
        #expect(fixture.controller.geometry.map { $0.distanceToBottom < 1 } == true)
    }

    @Test func timelineAndChatStayIsolatedDuringLiveActivityAndHistoryPaging() async throws {
        let start = Date().addingTimeInterval(-1_000)
        let messages = (0..<500).map { index in
            ChatMessage(
                role: index.isMultiple(of: 2) ? .user : .hermes,
                text: String(repeating: "Message \(index), **Markdown** and `code`.\n\n", count: 6),
                timestamp: start.addingTimeInterval(Double(index)),
                activity: index.isMultiple(of: 2)
                    ? []
                    : [
                        ActiveToolCall(
                            id: "old-\(index)", name: "terminal",
                            input: "Saved tool", context: "", startedAt: start.addingTimeInterval(Double(index)),
                            isComplete: true, traceDuration: 1, traceTiming: .runtime)
                    ])
        }
        let fixture = Fixture(streaming: true, messages: messages, includeTimeline: true)
        defer { fixture.window.orderOut(nil) }
        fixture.model.isHermesConnected = true
        fixture.model.status = .working
        fixture.model.streamingMessageSessionID = fixture.model.sessionID
        fixture.model.streamingResponseStartedAt = Date()
        fixture.model.activeSubagents = (0..<8).map {
            HermesSubagent(
                id: "worker-\($0)", name: "Worker \($0)", goal: "Selected-session work",
                status: "running", startedAt: Date())
        }
        try await fixture.settle()
        fixture.coordinator.jump(to: 250)
        try await fixture.settle()
        let anchor = try #require(fixture.coordinator.rowViewports.first { $0.index == 250 })
        try fixture.move(to: anchor.minY + 20)
        try await fixture.settle()
        let timeline = try #require(fixture.timeline)
        // This fixture's window stays offscreen; subscribe explicitly so this
        // test exercises simultaneous updates independently of occlusion.
        timeline.observe(fixture.model)
        defer { timeline.suspend() }
        for _ in 0..<60 where timeline.isLoading {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(!timeline.turns.isEmpty)
        var stable = 0
        for _ in 0..<20 where stable < 2 {
            let count = fixture.evaluations.messageBodies
            try await fixture.settle()
            stable = fixture.evaluations.messageBodies == count ? stable + 1 : 0
        }
        try #require(stable == 2)
        let top = try #require(fixture.controller.geometry).visibleTop
        let bodies = fixture.evaluations.messageBodies
        let scans = timeline.historyScanCount
        for batch in 0..<5 {
            for index in 0..<200 {
                fixture.model.receiveGatewayEvent(
                    "tool.call",
                    params: [
                        "session_id": "background-\(index % 8)",
                        "payload": ["id": "\(batch)-\(index)", "name": "terminal"],
                    ])
            }
            fixture.model.streamingText.appendPresentation("\n\nIncoming chunk \(batch).")
            fixture.model.activeToolCalls.append(
                ActiveToolCall(
                    id: "selected-\(batch)", name: "terminal",
                    input: "Selected tool", context: "", startedAt: Date(), isComplete: false, traceTiming: .observed))
            fixture.model.isLoadingSessions.toggle()
            try await fixture.settle()
        }
        try await Task.sleep(for: .milliseconds(400))
        try await fixture.settle()
        #expect(timeline.historyScanCount == scans)
        #expect(timeline.turns.flatMap(\.calls).filter { $0.id.hasPrefix("selected-") }.count == 5)
        #expect(timeline.turns.last?.agentCount == 8)
        #expect(fixture.evaluations.messageBodies == bodies)
        #expect(abs((try #require(fixture.controller.geometry)).visibleTop - top) < 1)
        let canvases = fixture.evaluations.timelineCanvases
        let updates = timeline.updateCount
        for index in 0..<100 {
            fixture.model.botLiveSteps["background"] = "Step \(index)"
            fixture.model.isLoadingSessions.toggle()
        }
        try await fixture.settle()
        #expect(timeline.updateCount == updates)
        #expect(fixture.evaluations.timelineCanvases == canvases)
        let previousRange = fixture.coordinator.mountedRange
        let first = try #require(fixture.coordinator.rowViewports.min { $0.index < $1.index })
        try fixture.move(to: first.minY + 20)
        try fixture.move(to: first.minY + 10)
        let offset = first.minY - (try #require(fixture.controller.geometry)).visibleTop
        try await fixture.settle()
        #expect(fixture.coordinator.mountedRange.lowerBound < previousRange.lowerBound)
        #expect(fixture.coordinator.pendingPage == nil)
        let restored = try #require(fixture.coordinator.rowViewports.first { $0.target == first.target })
        #expect(abs(restored.minY - (try #require(fixture.controller.geometry)).visibleTop - offset) < 1)
    }

    /// Production-sized, synthetic workload. The default fixtures isolate a
    /// renderer; this one measures the whole workspace while other chats run.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HERM_WORKSPACE_PROFILE"] == "1"))
    func productionWorkspaceScrollUnderLoad() async throws {
        let scale = ScrollPerformanceFixture(
            projectCount: 30, sessionCount: 3_500, messageCount: 2_200,
            streamingBytes: 70_000, streamingCadenceMilliseconds: 100)
        _ = NSApplication.shared
        let environment = ProcessInfo.processInfo.environment
        let showsMentions = environment["HERM_WORKSPACE_PROFILE_PLAIN_MENTIONS"] != "1"
        let plainTextControl = environment["HERM_WORKSPACE_PROFILE_PLAIN_TEXT"] == "1"
        let bots = Self.workspaceProfileBots()
        let avatar = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            NSColor.systemPurple.setFill()
            rect.fill()
            return true
        }
        let avatarData = try #require(avatar.tiffRepresentation)
        let avatars = Dictionary(uniqueKeysWithValues: bots.prefix(4).map { ($0.id, avatarData) })
        BotMentions.update(bots: showsMentions ? bots : [], avatars: showsMentions ? avatars : [:])
        defer { BotMentions.update(bots: [], avatars: [:]) }

        let mentionLine =
            "@fixture-1 and **@Fixture-5** reviewed `@fixture-2` and [@fixture-3](https://example.invalid/results)."
        let attributed = NativeMarkdownAttributedTextBuilder.document(mentionLine, palette: .init()).string
        var renderedMentions: [String] = []
        attributed.enumerateAttribute(.attachment, in: NSRange(location: 0, length: attributed.length)) {
            attachment, range, _ in
            guard let attachment = attachment as? NSTextAttachment, attachment.image != nil,
                let url = attributed.attribute(.link, at: range.location, effectiveRange: nil) as? URL,
                let botID = BotMentions.previewBotID(url)
            else { return }
            renderedMentions.append(botID)
        }
        #expect(renderedMentions == (showsMentions ? ["fixture-1", "fixture-5"] : []))

        let richSource = scale.idleLongMarkdown.replacingOccurrences(
            of: "The transcript remains continuous while the renderer keeps stable sections immutable.",
            with: mentionLine)
        let primarySource = plainTextControl ? Self.workspacePlainText(bytes: richSource.utf8.count) : richSource
        let sessions = scale.sessions
        let history = Self.workspaceHistory(count: scale.messageCount, rich: primarySource, label: "primary")
        let main = Fixture(
            messages: history, includeTimeline: true, rpcClient: SessionSwitchTimingRPC(rows: []),
            workspaceSessions: sessions, sessionID: sessions[0].id, loadArchives: false)
        let peer = Fixture(
            messages: Self.workspaceHistory(count: 240, rich: richSource, label: "secondary"),
            rpcClient: SessionSwitchTimingRPC(rows: []),
            sessionID: sessions[1].id, loadArchives: false)
        let background = (2..<4).map { index in
            Fixture.makeModel(
                sessionID: sessions[index].id, loadArchives: false, rpcClient: SessionSwitchTimingRPC(rows: []))
        }
        let models = [main.model, peer.model] + background
        let archiveDirectories = models.map {
            $0.agentStateStore.fileURL.deletingLastPathComponent().standardizedFileURL
        }
        let temporaryDirectory = FileManager.default.temporaryDirectory.standardizedFileURL
        try #require(Set(archiveDirectories).count == models.count)
        for (model, directory) in zip(models, archiveDirectories) {
            try #require(directory.deletingLastPathComponent().standardizedFileURL.path == temporaryDirectory.path)
            try #require(model.botActivityStore.fileURL.deletingLastPathComponent().standardizedFileURL == directory)
        }
        defer {
            main.window.orderOut(nil)
            peer.window.orderOut(nil)
            for model in models { model.shutdown() }
        }
        main.model.sessions = sessions
        main.controller.allowsOccludedPreparationForTesting = true
        main.window.orderFrontRegardless()
        try await main.settle()

        let richIndex = 1_199
        let rich = history[richIndex]
        main.coordinator.jump(to: richIndex)
        try await main.settle()
        let origin = try #require(main.coordinator.rowViewports.first { $0.target.messageID == rich.id }).minY + 1_440
        try main.move(to: origin)
        try await main.settle()
        let quietPages = try await profileWorkspaceScroll(main, phase: "loaded-quiet") { step in
            let progress = step < 72 ? step : 144 - step
            try main.move(to: origin + CGFloat(progress * 32))
        }
        #expect(quietPages == 0, "The loaded control must not page history")

        // Keep the Markdown, viewport, workspace chrome and scroll offsets identical.
        // Only the history depth changes, so content cost is not mistaken for row-count cost.
        do {
            let short = Fixture(
                messages: Array(history[(richIndex - 5)...(richIndex + 6)]),
                includeTimeline: true, rpcClient: SessionSwitchTimingRPC(rows: []),
                workspaceSessions: sessions, sessionID: "short-history-control", loadArchives: false)
            defer {
                short.window.orderOut(nil)
                short.model.shutdown()
            }
            short.model.sessions = sessions
            short.window.orderFrontRegardless()
            try await short.settle()
            let row = try #require(short.coordinator.rowViewports.first { $0.target.messageID == rich.id })
            let shortOrigin = row.minY + 1_440
            try short.move(to: shortOrigin)
            try await short.settle()
            let shortPages = try await profileWorkspaceScroll(short, phase: "short-same-reply") { step in
                let progress = step < 72 ? step : 144 - step
                try short.move(to: shortOrigin + CGFloat(progress * 32))
            }
            #expect(shortPages == 0)
        }

        peer.window.setFrameOrigin(NSPoint(x: 600, y: 80))
        peer.window.orderFrontRegardless()
        try await peer.settle()
        for (index, model) in models.enumerated() {
            model.receiveGatewayEvent("message.start", params: ["session_id": sessions[index].id])
            main.model.updateSessionActivity(sessionID: sessions[index].id, isWorking: true)
        }
        let allSending = models.allSatisfy { $0.isSending }
        try #require(allSending)
        func send(_ delta: String, to index: Int) {
            models[index].receiveGatewayEvent(
                "message.delta", params: ["session_id": sessions[index].id, "payload": ["delta": delta]])
        }
        for index in models.indices { send(String(richSource.prefix(16_384)), to: index) }
        try await peer.settle()
        func feed(_ step: Int) {
            guard step.isMultiple(of: 12) else { return }
            for index in models.indices {
                let botID = bots[(step / 12 + index) % bots.count].id
                send("\n\nUpdate \(step): @\(botID) checked **measured work** and `fixture results`.\n", to: index)
            }
        }
        let busyPages = try await profileWorkspaceScroll(main, phase: "loaded-busy", peer: peer) { step in
            feed(step)
            let progress = step < 72 ? step : 144 - step
            try main.move(to: origin + CGFloat(progress * 32))
        }
        #expect(busyPages == 0, "Background turns must not page the foreground document")

        main.coordinator.jump(to: richIndex + 77)
        try await main.settle()
        var clippedSteps = 0
        var distance: CGFloat = 0
        let historyPages = try await profileWorkspaceScroll(main, phase: "history-busy", peer: peer) { step in
            feed(144 + step)
            let geometry = try #require(main.controller.geometry)
            let jump = step.isMultiple(of: 18)
            let top = geometry.visibleTop
            let destination = jump ? min(top, geometry.visibleHeight / 2) : max(0, top - 108)
            if !jump && top < 108 { clippedSteps += 1 }
            distance += top - destination
            try main.move(to: destination)
        }
        print("workspace_history_scroll distance_pt=\(distance) clipped_steps=\(clippedSteps)")
        #expect(historyPages > 0, "The history phase must exercise the paging transaction")
        #expect(main.coordinator.mountedRange.count <= ConversationMessageWindow.maxMountedRowCount)
        for model in models {
            #expect(model.streamingMessageBuffer.contains("Update 276:"), "Every session must receive live deltas")
        }
        print(
            "workspace_scroll_load sidebar=\(sessions.count) history=\(history.count) tools=\(history.reduce(0) { $0 + $1.activity.count }) reply_bytes=\(rich.text.utf8.count) active_sessions=\(models.count) mounted_windows=2 avatar_pills=\(showsMentions) plain_text=\(plainTextControl)"
        )
    }

    private static func workspacePlainText(bytes: Int) -> String {
        let paragraph =
            "This fixture describes the outcome of the workspace review and the next steps in plain text. "
            + "The notes include measured results, remaining questions, and enough text to wrap.\n\n"
        return String(String(repeating: paragraph, count: bytes / paragraph.utf8.count + 1).prefix(bytes))
    }

    private static func workspaceProfileBots() -> [BotSummary] {
        (1...8).map { number in
            BotSummary(
                id: "fixture-\(number)", name: "Fixture-\(number)", title: nil, description: nil, model: nil,
                isActive: false, chat: nil, avatarURL: nil, preview: nil, lastActive: nil, isHidden: false,
                hasAvatar: number <= 4, isDefault: false)
        }
    }

    private static func workspaceHistory(count: Int, rich: String, label: String) -> [ChatMessage] {
        let code = "```swift\n" + String(repeating: "let result = await worker.run()\n", count: 300) + "```\n"
        let toolOutput = String(
            repeating: "Synthetic repository output with inspected files and summaries.\n", count: 32)
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        return (0..<count).map { index in
            if index.isMultiple(of: 2) {
                return ChatMessage(
                    role: .user,
                    text: "\(label) request \(index)\n"
                        + String(repeating: "Inspect the current workspace. ", count: 12),
                    timestamp: timestamp)
            }
            let text: String
            if index % 120 == 119 {
                text = rich
            } else if index % 12 == 7 {
                text = code
            } else {
                text = String(
                    repeating: "@fixture-\(index % 8 + 1) reviewed **findings**, a `symbol`, and a short response.\n\n",
                    count: 6)
            }
            let activity =
                (index % 16 == 1 ? 0..<8 : 0..<0).map { step in
                    ActiveToolCall(
                        id: "fixture-\(label)-\(index)-\(step)", name: "read_file", input: "fixture.swift", context: "",
                        startedAt: timestamp, result: toolOutput, isComplete: true)
                }
            return ChatMessage(
                role: .hermes, text: "\(label) reply \(index)\n\n" + text, timestamp: timestamp, activity: activity)
        }
    }

    /// Records main-run-loop display callbacks, including work between driven input steps.
    @MainActor private final class DisplayCallbacks: NSObject {
        var gaps: [Double] = []
        var intervals: [Double] = []
        var missed = 0
        private var previousArrival: CFTimeInterval?
        private var previousStamp: CFTimeInterval?

        @objc func tick(_ link: CADisplayLink) {
            let now = CACurrentMediaTime()
            let interval = max(1.0 / 240, link.targetTimestamp - link.timestamp)
            if let previousArrival, let previousStamp {
                gaps.append((now - previousArrival) * 1_000)
                intervals.append(interval * 1_000)
                missed += HermPerformanceRecorder.droppedFrames(
                    delta: link.timestamp - previousStamp, expected: interval)
            }
            previousArrival = now
            previousStamp = link.timestamp
        }
    }

    private func profileWorkspaceScroll(
        _ fixture: Fixture, phase: String, peer: Fixture? = nil, step: (Int) throws -> Void
    ) async throws -> Int {
        var work: [Double] = []
        var scrollWork: [Double] = []
        var layoutWork: [Double] = []
        var foregroundLayout: [Double] = []
        var peerLayout: [Double] = []
        var displayWork: [Double] = []
        // SwiftUI can mount a history slice after displayIfNeeded returns. Keep
        // synchronous work separate from the delay until the main actor resumes.
        struct Sample {
            let reveal: Bool
            let gap: Double
            let gapCPU: Double
            let elapsed: Double
        }
        var samples: [Sample] = []
        let firstPages = fixture.coordinator.performance.pageTransactions
        let startingRange = fixture.coordinator.mountedRange
        let firstCorrections = fixture.coordinator.performance.anchorCorrections
        let firstBodies = fixture.evaluations.messageBodies
        let firstMeasurements = NativeMarkdownDocumentContainerView.totalForegroundMeasurements
        let firstMountChanges = NativeMarkdownDocumentContainerView.totalViewportMountChanges
        let callbacks = DisplayCallbacks()
        let screen =
            ProcessInfo.processInfo.environment["HERM_WORKSPACE_PROFILE_DISPLAY_LINK"] == "1"
            ? fixture.window.screen : nil
        let link = screen?.displayLink(target: callbacks, selector: #selector(DisplayCallbacks.tick(_:)))
        link?.add(to: .main, forMode: .common)
        defer { link?.invalidate() }
        let firstCPU = mainThreadCPUMilliseconds()
        for index in 0..<144 {
            let bodies = fixture.evaluations.messageBodies
            let corrections = fixture.coordinator.performance.anchorCorrections
            let start = DispatchTime.now().uptimeNanoseconds
            try step(index)
            let scrolled = DispatchTime.now().uptimeNanoseconds
            fixture.host.layoutSubtreeIfNeeded()
            let foregroundLaidOut = DispatchTime.now().uptimeNanoseconds
            peer?.host.layoutSubtreeIfNeeded()
            let laidOut = DispatchTime.now().uptimeNanoseconds
            fixture.host.displayIfNeeded()
            peer?.host.displayIfNeeded()
            let drawn = DispatchTime.now().uptimeNanoseconds
            work.append(Double(drawn - start) / 1_000_000)
            scrollWork.append(Double(scrolled - start) / 1_000_000)
            layoutWork.append(Double(laidOut - scrolled) / 1_000_000)
            foregroundLayout.append(Double(foregroundLaidOut - scrolled) / 1_000_000)
            peerLayout.append(Double(laidOut - foregroundLaidOut) / 1_000_000)
            displayWork.append(Double(drawn - laidOut) / 1_000_000)
            let drawnCPU = mainThreadCPUMilliseconds()
            try await Task.sleep(for: .milliseconds(8))
            let resumed = DispatchTime.now().uptimeNanoseconds
            samples.append(
                Sample(
                    reveal: fixture.evaluations.messageBodies > bodies
                        || fixture.coordinator.performance.anchorCorrections > corrections,
                    gap: Double(resumed - drawn) / 1_000_000,
                    gapCPU: mainThreadCPUMilliseconds() - drawnCPU,
                    elapsed: Double(resumed - start) / 1_000_000))
        }
        let cpu = mainThreadCPUMilliseconds() - firstCPU
        let sorted = work.sorted()
        let pages = fixture.coordinator.performance.pageTransactions - firstPages
        print(
            "workspace_scroll phase=\(phase) steps=\(work.count) work_p95_ms=\(sorted[Int(Double(sorted.count - 1) * 0.95)]) work_p99_ms=\(sorted[Int(Double(sorted.count - 1) * 0.99)]) work_max_ms=\(sorted.last ?? 0) main_cpu_ms=\(cpu) pages=\(pages) anchor_corrections=\(fixture.coordinator.performance.anchorCorrections - firstCorrections) message_bodies=\(fixture.evaluations.messageBodies - firstBodies)"
        )
        print(
            "workspace_markdown phase=\(phase) measurements=\(NativeMarkdownDocumentContainerView.totalForegroundMeasurements - firstMeasurements) mount_changes=\(NativeMarkdownDocumentContainerView.totalViewportMountChanges - firstMountChanges)"
        )
        func p95(_ values: [Double]) -> Double { values.sorted()[Int(Double(values.count - 1) * 0.95)] }
        let betweenInputs = samples.map(\.gap)
        print(
            "workspace_input_spacing phase=\(phase) requested_pause_ms=8 between_inputs_p95_ms=\(p95(betweenInputs)) between_inputs_max_ms=\(betweenInputs.max() ?? 0)"
        )
        if phase == "history-busy" {
            for reveal in [true, false] {
                let group = samples.filter { $0.reveal == reveal }
                guard !group.isEmpty else { continue }
                let gaps = group.map(\.gap).sorted()
                let elapsed = group.map(\.elapsed).sorted()
                let p99 = Int(Double(group.count - 1) * 0.99)
                print(
                    "workspace_history_step reveal=\(reveal) count=\(group.count) gap_median_ms=\(gaps[gaps.count / 2]) gap_p95_ms=\(p95(gaps)) gap_p99_ms=\(gaps[p99]) gap_cpu_p95_ms=\(p95(group.map(\.gapCPU))) elapsed_p95_ms=\(p95(elapsed)) elapsed_p99_ms=\(elapsed[p99])"
                )
            }
            let rows = startingRange.lowerBound - fixture.coordinator.mountedRange.lowerBound
            print("workspace_history older_rows_revealed=\(rows) page_size=\(ConversationMessageWindow.pageSize)")
            #expect(rows >= 2 * ConversationMessageWindow.pageSize, "The fling must traverse multiple prepared pages")
        }
        if !callbacks.gaps.isEmpty {
            print(
                "workspace_display_link phase=\(phase) samples=\(callbacks.gaps.count) expected_p95_ms=\(p95(callbacks.intervals)) gap_p95_ms=\(p95(callbacks.gaps)) gap_max_ms=\(callbacks.gaps.max() ?? 0) missed_slots=\(callbacks.missed)"
            )
        }
        if let worst = work.indices.max(by: { work[$0] < work[$1] }) {
            print(
                "workspace_worst phase=\(phase) step=\(worst) input_ms=\(scrollWork[worst]) layout_ms=\(layoutWork[worst]) foreground_layout_ms=\(foregroundLayout[worst]) peer_layout_ms=\(peerLayout[worst]) display_ms=\(displayWork[worst])"
            )
        }
        if phase == "history-busy", let value = ProcessInfo.processInfo.environment["HERM_HISTORY_P95_BUDGET_MS"] {
            let budget = try #require(Double(value))
            try #require(budget.isFinite && budget > 0)
            #expect(p95(work) <= budget, "Older-history reveal exceeded the configured frame budget")
        }
        print(
            "workspace_scroll_breakdown phase=\(phase) scroll_input_p95_ms=\(p95(scrollWork)) layout_p95_ms=\(p95(layoutWork)) display_p95_ms=\(p95(displayWork))"
        )
        return pages
    }

    /// Five cold/warm pairs; layout/display work excludes synthetic pacing sleeps.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HERM_SESSION_PROFILE"] == "1"))
    func releaseSessionSwitchTimings() async throws {
        func session(_ id: String) -> HermesSession {
            HermesSession(id: id, title: id, preview: "", startedAt: nil, messageCount: 0, source: "test")
        }
        func waitForLayout(_ fixture: Fixture, generation: Int, cached: Bool) async throws -> Double {
            for _ in 0..<1_000 {
                fixture.host.layoutSubtreeIfNeeded()
                fixture.host.displayIfNeeded()
                let recorded =
                    cached
                    ? fixture.model.sessionSwitchCachedLayoutRecorded : fixture.model.sessionSwitchFreshLayoutRecorded
                // Layout can be accepted while the clip is still hidden for scroll restoration.
                if fixture.model.sessionResumeGeneration == generation,
                    recorded, !fixture.controller.isConcealed
                {
                    return Double(DispatchTime.now().uptimeNanoseconds - fixture.model.sessionSwitchStartedAt)
                        / 1_000_000
                }
                try await Task.sleep(for: .milliseconds(2))
            }
            throw URLError(.timedOut)
        }
        for scenario in ["prose", "code", "tool_heavy", "streaming"] {
            for pair in 0..<5 {
                let body =
                    scenario == "code"
                    ? "```swift\n" + String(repeating: "let value = 42\n", count: 500) + "```"
                    : String(repeating: "A **readable** paragraph with `code`.\n\n", count: 80)
                var rows: [[String: Any]] = []
                for turn in 0..<18 {
                    rows.append(["id": rows.count + 1, "role": "user", "content": "Question \(turn)"])
                    if scenario == "tool_heavy" {
                        for _ in 0..<20 {
                            rows.append(["id": rows.count + 1, "role": "tool", "content": "Tool output"])
                        }
                    }
                    rows.append(["id": rows.count + 1, "role": "assistant", "content": body])
                }
                let fixture = Fixture(messages: [], rpcClient: SessionSwitchTimingRPC(rows: rows))
                defer { fixture.window.orderOut(nil) }
                try await fixture.settle()
                let coldGeneration = fixture.model.sessionResumeGeneration + 1
                let cold = Task { await fixture.model.resumeSession(session("a"), reportFailure: true) }
                let coldMS = try await waitForLayout(fixture, generation: coldGeneration, cached: false)
                #expect(await cold.value)
                #expect(await fixture.model.resumeSession(session("b"), reportFailure: true))
                try await fixture.settle()
                if scenario == "streaming" {
                    fixture.model.streamingMessageID = fixture.model.messages.last?.id
                    fixture.model.streamingText.appendPresentation("Background streaming")
                }
                let warmGeneration = fixture.model.sessionResumeGeneration + 1
                let warm = Task { await fixture.model.resumeSession(session("a"), reportFailure: true) }
                let cachedMS = try await waitForLayout(fixture, generation: warmGeneration, cached: true)
                #expect(await warm.value)
                print(
                    "session_switch_fixture scenario=\(scenario) pair=\(pair) cold_ms=\(coldMS) cached_ms=\(cachedMS)")
            }
        }
    }

    /// Five cold/warm pairs; layout/display work excludes synthetic pacing sleeps.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HERM_CHAT_PROFILE"] == "1"))
    func releaseTranscriptBaseline() async throws {
        let environment = ProcessInfo.processInfo.environment
        let requestedPair = environment["HERM_CHAT_PROFILE_PAIR"].flatMap(Int.init)
        let requestedScenario = environment["HERM_CHAT_PROFILE_SCENARIO"]
        let prose = ScrollPerformanceFixture.standard.idleLongMarkdown
        let code = "```swift\n" + String(repeating: "let value = 42 // complete source line\n", count: 1_000) + "```\n"
        for scenario in ["prose", "code", "streaming"] {
            guard requestedScenario == nil || requestedScenario == scenario else { continue }
            for pair in 0..<5 {
                guard requestedPair == nil || requestedPair == pair else { continue }
                for warm in [false, true] {
                    let fixture = Fixture(
                        source: (scenario == "code" ? code : prose) + "\nScenario \(scenario) pair \(pair)",
                        streaming: scenario == "streaming")
                    defer { fixture.window.orderOut(nil) }
                    try await fixture.settle()
                    let first = try #require(fixture.coordinator.rowViewports.min { $0.index < $1.index })
                    let previousLayoutWork = fixture.layoutWorkMS
                    let parsesBefore = MarkdownRenderDocumentCache.parseCount
                    let hitsBefore = NativeMarkdownCompletedHeightCache.hits
                    let missesBefore = NativeMarkdownCompletedHeightCache.misses
                    let cpuStarted = mainThreadCPUMilliseconds()
                    let codeBefore = NativeMarkdownCodeTiming.milliseconds
                    let start = DispatchTime.now().uptimeNanoseconds
                    try fixture.move(to: first.minY + 20)
                    if scenario == "streaming" {
                        fixture.model.streamingText.appendPresentation("\n\nA streaming update.")
                    }
                    fixture.host.layoutSubtreeIfNeeded()
                    fixture.host.displayIfNeeded()
                    let workMS = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                    let codeAfter = NativeMarkdownCodeTiming.milliseconds
                    try await fixture.settle()
                    let pageWork = workMS + fixture.layoutWorkMS - previousLayoutWork
                    let mainCPU = mainThreadCPUMilliseconds() - cpuStarted
                    print(
                        "chat_release scenario=\(scenario) pair=\(pair) warm=\(warm) step_work_ms=\(workMS) page_work_ms=\(pageWork) main_thread_cpu_ms=\(mainCPU) sync_parses=\(MarkdownRenderDocumentCache.parseCount - parsesBefore) measurement_hits=\(NativeMarkdownCompletedHeightCache.hits - hitsBefore) measurement_misses=\(NativeMarkdownCompletedHeightCache.misses - missesBefore)"
                    )
                    if scenario == "code" {
                        func elapsed(_ phase: NativeMarkdownCodeTiming.Phase) -> Double {
                            codeAfter[phase, default: 0] - codeBefore[phase, default: 0]
                        }
                        print(
                            "native_code pair=\(pair) warm=\(warm) creation_ms=\(elapsed(.creation)) install_ms=\(elapsed(.textInstallation)) layout_ms=\(elapsed(.layout))"
                        )
                    }
                }
            }
        }
    }
}

func mainThreadCPUMilliseconds() -> Double {
    var info = thread_basic_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            thread_info(pthread_mach_thread_np(pthread_self()), thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
        }
    }
    precondition(result == KERN_SUCCESS)
    return Double(info.user_time.seconds + info.system_time.seconds) * 1_000
        + Double(info.user_time.microseconds + info.system_time.microseconds) / 1_000
}
