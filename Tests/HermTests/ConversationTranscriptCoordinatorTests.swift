import AppKit
import Testing

@testable import Herm

@MainActor
struct ConversationTranscriptCoordinatorTests {
    @Test func historyDoesNotMountAnUnmeasuredRichReplyAlongsideOtherRows() {
        let page = ConversationPageReadiness(count: 4, preparedPage: nil, bodyHeights: [40, .infinity, 0, 30])
        #expect(page.mountCount(available: 4, consumed: 0, viewportHeight: 600) == 1)
        #expect(page.mountCount(available: 3, consumed: 1, viewportHeight: 600) == 1)
        #expect(page.mountCount(available: 2, consumed: 2, viewportHeight: 600) == 2)
    }

    @Test func historyMountsThroughTheFirstScreenOfMeasuredContent() {
        let ready = ConversationPageReadiness(count: 6, preparedPage: nil, bodyHeights: [0, 4_000, 0, 0, 0, 0])
        #expect(ready.mountCount(available: 6, consumed: 0, viewportHeight: 600) == 2)
        #expect(ready.mountCount(available: 4, consumed: 2, viewportHeight: 600) == 4)
    }

    @Test func unreadRepliesIncludeSameRowCompletionButExcludeUserAndActivityRows() {
        let model = DockModel(initialSessionID: "unread-replies")
        model.messages = [ChatMessage(role: .user, text: "Question")]
        let coordinator = ConversationTranscriptCoordinator()
        coordinator.synchronize(model: model)
        coordinator.presentation.isAtBottom = false
        let replyID = UUID()
        model.messages.append(ChatMessage(id: replyID, role: .hermes, text: ""))
        coordinator.synchronize(model: model)
        #expect(coordinator.presentation.unseenMessageCount == 0)
        model.messages[1] = ChatMessage(id: replyID, role: .hermes, text: "Final reply")
        coordinator.synchronize(model: model)
        coordinator.synchronize(model: model)
        #expect(coordinator.presentation.unseenMessageCount == 1)
        model.messages.append(ChatMessage(role: .user, text: "Follow-up"))
        model.messages.append(ChatMessage(role: .hermes, text: "Activity", systemEvent: SystemEvent(label: "System")))
        coordinator.synchronize(model: model)
        #expect(coordinator.presentation.unseenMessageCount == 1)
        model.messages.append(ChatMessage(role: .hermes, text: "Second reply"))
        coordinator.synchronize(model: model)
        #expect(coordinator.presentation.unseenMessageCount == 2)
        coordinator.jumpToLatest(reduceMotion: true)
        #expect(coordinator.presentation.unseenMessageCount == 0)
    }

    private final class Document: NSView {
        override var isFlipped: Bool { true }
    }

    private func layout(
        _ coordinator: ConversationTranscriptCoordinator, range: Range<Int>? = nil,
        generation: UInt64? = nil
    ) -> ConversationTranscriptLayout {
        let range = range ?? coordinator.mountedRange
        return ConversationTranscriptLayout(
            sessionID: coordinator.sessionID, generation: generation ?? coordinator.generation,
            range: range,
            rows: range.map { index in
                MessageNavigatorViewport(
                    target: .init(sessionID: coordinator.sessionID ?? "", messageID: identities[index]),
                    index: index,
                    minY: CGFloat(index - range.lowerBound) * 300,
                    maxY: CGFloat(index - range.lowerBound + 1) * 300)
            })
    }
    private let identities = (0..<500).map { _ in UUID() }

    @Test func historyWaitsForPreparationAndRejectsAReversedGesture() throws {
        let controller = ConversationScrollController()
        let coordinator = ConversationTranscriptCoordinator(controller: controller)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        let document = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 3_600))
        scroll.documentView = document
        controller.clipView = scroll.contentView
        coordinator.reset(sessionID: "one", totalCount: 500, bubbleCount: 500)
        coordinator.receiveLayout(layout(coordinator))
        controller.shiftVisibleTop(by: 40)
        let original = coordinator.mountedRange
        var ready = false
        coordinator.pageReadiness = { range, _ in
            .init(count: ready ? range.count : 0, preparedPage: nil)
        }
        coordinator.userMoved(try #require(controller.geometry), delta: -10)
        #expect(coordinator.mountedRange == original)
        #expect(coordinator.pendingPage == nil)
        coordinator.userMoved(try #require(controller.geometry), delta: 10)
        ready = true
        coordinator.retryPreparedPage()
        #expect(coordinator.mountedRange == original)
        coordinator.userMoved(try #require(controller.geometry), delta: -10)
        #expect(coordinator.mountedRange.lowerBound == original.lowerBound - ConversationMessageWindow.mountSliceLimit)
        #expect(coordinator.pendingPage != nil)
    }

    @Test func reopeningAViewedSessionSkipsTheUnreadJump() {
        let coordinator = ConversationTranscriptCoordinator()
        coordinator.reset(sessionID: "one", totalCount: 10, bubbleCount: 10)
        #expect(!coordinator.restoresViewedPosition)
        coordinator.reset(sessionID: "two", totalCount: 10, bubbleCount: 10)
        #expect(!coordinator.restoresViewedPosition)
        coordinator.reset(sessionID: "one", totalCount: 12, bubbleCount: 12)
        #expect(coordinator.restoresViewedPosition)
        // Re-synchronizing the same session keeps the decision.
        coordinator.reset(sessionID: "one", totalCount: 13, bubbleCount: 13)
        #expect(coordinator.restoresViewedPosition)
    }

    @Test(arguments: [false, true])
    func longReplyOpensWithBoundedTailAndChecksActualCoverage(delayed: Bool) {
        let model = DockModel(initialSessionID: "saved")
        defer { model.shutdown() }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        scroll.documentView = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 4_000))
        let coordinator = ConversationTranscriptCoordinator()
        coordinator.controller.clipView = scroll.contentView
        if delayed { coordinator.synchronize(model: model) }
        var messages = (0..<29).map { ChatMessage(role: .hermes, text: "Short \($0)") }
        #expect(ConversationTranscriptCoordinator.longReplyTail(messages, viewportHeight: 600) == nil)
        messages.append(ChatMessage(role: .hermes, text: String(repeating: "Code line\n", count: 200)))
        if delayed {
            model.transcriptHistoryCursor = .init(storageSessionID: "saved", profileID: nil)
            model.messages = messages
        } else {
            model.sessionTranscriptPreview = .init(messages: messages, rowIDs: [:], references: [:], isPreloaded: true)
            model.sessionTranscriptLoadState = .refreshing
            #expect(coordinator.openingMessages(model: model).isEmpty)
            model.sessionTranscriptPreview?.readCoverage = .init(updatedAt: .now, latestRowAt: .now)
        }
        coordinator.synchronize(model: model)
        #expect(coordinator.mountedRange == 29..<30)
        // Folded code or stripped markup may occupy less space than the source suggests.
        let range = coordinator.mountedRange
        let rows = range.map { index in
            MessageNavigatorViewport(
                target: .init(sessionID: "saved", messageID: messages[index].id),
                index: index, minY: CGFloat(index * 40), maxY: CGFloat(index * 40 + 40))
        }
        coordinator.receiveLayout(
            .init(sessionID: coordinator.sessionID, generation: coordinator.generation, range: range, rows: rows))
        #expect(coordinator.mountedRange == ConversationMessageWindow.tailRange(totalCount: 30))
    }

    @Test func estimatedTailIncludesTheNewestPromptAndStopsAtTheLongReply() {
        var messages = (0..<12).map { ChatMessage(role: .hermes, text: "Short \($0)") }
        messages[10] = ChatMessage(role: .hermes, text: String(repeating: "Line\n", count: 120))
        messages[11] = ChatMessage(role: .user, text: "Follow up")
        #expect(ConversationTranscriptCoordinator.longReplyTail(messages, viewportHeight: 600) == 10..<12)
        #expect(ConversationTranscriptCoordinator.longReplyTail(messages, viewportHeight: 900) == nil)
    }

    @Test func returningTailUsesVerifiedMeasurementsAndRecoversWhenRowsShrink() {
        let controller = ConversationScrollController()
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        let document = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 4_000))
        scroll.documentView = document
        controller.clipView = scroll.contentView
        let coordinator = ConversationTranscriptCoordinator(controller: controller)
        var messages = (0..<30).map { ChatMessage(role: .hermes, text: "Reply \($0)") }
        func open(_ id: String) {
            coordinator.reset(
                sessionID: id, totalCount: messages.count, bubbleCount: messages.count, messages: messages)
        }
        func measureRows(height: CGFloat) {
            let range = coordinator.mountedRange
            let rows = range.map { index in
                let y = CGFloat(index - range.lowerBound) * height
                return MessageNavigatorViewport(
                    target: .init(sessionID: "one", messageID: messages[index].id), index: index,
                    minY: y, maxY: y + height, contentRevision: messages[index].contentRevision)
            }
            coordinator.receiveLayout(
                .init(sessionID: "one", generation: coordinator.generation, range: range, rows: rows))
        }
        open("one")
        let initial = coordinator.mountedRange
        measureRows(height: 850)
        open("two")
        open("one")
        #expect(coordinator.mountedRange == 29..<30)
        // One visible screen without a second screen of scrollback is insufficient.
        measureRows(height: 600)
        #expect(coordinator.mountedRange == initial)
        measureRows(height: 850)
        open("two")
        messages[29] = ChatMessage(id: messages[29].id, role: .hermes, text: "Edited reply")
        open("one")
        #expect(coordinator.mountedRange == initial)
        measureRows(height: 850)
        coordinator.jump(to: 0)
        #expect(coordinator.measuredHeight(for: messages[29]) == 850)
        let edited = ChatMessage(id: messages[29].id, role: .hermes, text: "New body")
        #expect(coordinator.measuredHeight(for: edited) == nil)
        open("two")
        #expect(coordinator.measuredHeight(for: messages[29]) == nil)
    }

    @Test func partialHistoryRetainsItsRequestAcrossLayoutAndReversalCancelsIt() async throws {
        let controller = ConversationScrollController()
        let coordinator = ConversationTranscriptCoordinator(controller: controller)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        let document = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 3_600))
        scroll.documentView = document
        controller.clipView = scroll.contentView
        coordinator.reset(sessionID: "one", totalCount: 500, bubbleCount: 500)
        coordinator.receiveLayout(layout(coordinator))
        controller.shiftVisibleTop(by: 40)
        let original = coordinator.mountedRange
        var ready = 2
        var targets: [Range<Int>] = []
        coordinator.pageReadiness = { range, _ in
            targets.append(range)
            return .init(count: ready, preparedPage: nil)
        }
        coordinator.userMoved(try #require(controller.geometry), delta: -10)
        #expect(coordinator.mountedRange.lowerBound == original.lowerBound - 2)
        #expect(coordinator.hasHistoryRequest)
        let newLayout = layout(coordinator)
        document.setFrameSize(NSSize(width: 640, height: CGFloat(newLayout.range.count) * 300))
        coordinator.receiveLayout(newLayout)
        for _ in 0..<100 where coordinator.pendingPage != nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(coordinator.pendingPage == nil)
        // Continue after the reader returns to the edge; the original target stays fixed.
        controller.shiftVisibleTop(by: -1_000)
        ready = 4
        coordinator.userMoved(try #require(controller.geometry), delta: -1_000)
        coordinator.retryPreparedPage()
        for _ in 0..<100 where coordinator.mountedRange == newLayout.range {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(coordinator.mountedRange.lowerBound == original.lowerBound - 4)
        #expect(targets.count >= 2 && targets.first == targets.last)
        #expect(coordinator.hasHistoryRequest)
        coordinator.userMoved(try #require(controller.geometry), delta: 10)
        #expect(!coordinator.hasHistoryRequest)
    }

    @Test func readyHistoryMountsInSeparateUpdatesWithoutRequestingThePageAgain() async throws {
        let controller = ConversationScrollController()
        let coordinator = ConversationTranscriptCoordinator(controller: controller)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        let document = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 3_600))
        scroll.documentView = document
        controller.clipView = scroll.contentView
        coordinator.reset(sessionID: "one", totalCount: 500, bubbleCount: 500)
        let original = layout(coordinator)
        coordinator.receiveLayout(original)
        var requests: [Range<Int>] = []
        coordinator.pageReadiness = { range, _ in
            requests.append(range)
            let ready = requests.count == 1 ? 6 : range.count
            return .init(count: ready, preparedPage: nil)
        }
        let slice = ConversationMessageWindow.mountSliceLimit
        controller.shiftVisibleTop(by: 40)
        let current = try #require(controller.geometry)
        let anchor = try #require(coordinator.rowViewports.first)
        coordinator.userMoved(current, delta: -10)
        #expect(coordinator.mountedRange.lowerBound == original.range.lowerBound - slice)
        #expect(coordinator.hasHistoryRequest)
        let mounted = layout(coordinator)
        document.setFrameSize(NSSize(width: 640, height: CGFloat(mounted.rows.count) * 300))
        coordinator.receiveLayout(mounted)
        let retained = try #require(coordinator.rowViewports.first { $0.target == anchor.target })
        let settled = try #require(controller.geometry)
        #expect(abs(retained.minY - settled.visibleTop - (anchor.minY - current.visibleTop)) <= 0.5)
        #expect(coordinator.pendingPage == nil)
        // A wheel event and a preparation callback in the landing frame
        // cannot install a second slice.
        controller.shiftVisibleTop(by: -1_000)
        coordinator.userMoved(try #require(controller.geometry), delta: -1_000)
        coordinator.retryPreparedPage()
        #expect(coordinator.mountedRange == mounted.range)
        #expect(coordinator.performance.pageTransactions == 1)
        for _ in 0..<50 where coordinator.pendingPage == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(coordinator.mountedRange.lowerBound == original.range.lowerBound - 2 * slice)
        #expect(coordinator.performance.pageTransactions == 2)
        #expect(coordinator.hasHistoryRequest)
        #expect(requests.count == 2 && requests.first == requests.last)
    }

    @Test(arguments: [2, ConversationMessageWindow.pageSize])
    func historyPreparesAheadWithoutMountingOrRepeatingRequests(ready: Int) throws {
        let controller = ConversationScrollController()
        let coordinator = ConversationTranscriptCoordinator(controller: controller)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        scroll.documentView = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 3_600))
        controller.clipView = scroll.contentView
        coordinator.reset(sessionID: "one", totalCount: 500, bubbleCount: 500)
        coordinator.receiveLayout(layout(coordinator))
        let original = coordinator.mountedRange
        var requested: [Range<Int>] = []
        coordinator.pageReadiness = { range, _ in
            requested.append(range)
            return .init(count: ready, preparedPage: nil)
        }
        controller.userScrollDidMove()
        controller.shiftVisibleTop(by: 1_500 - (try #require(controller.geometry)).visibleTop)
        coordinator.userMoved(try #require(controller.geometry), delta: -150)
        coordinator.retryPreparedPage()
        #expect(requested == [(original.lowerBound - ConversationMessageWindow.pageSize)..<original.lowerBound])
        #expect(coordinator.mountedRange == original)

        // During momentum the first small slice can land with more than
        // two screens left. The preparation callback shares this threshold.
        controller.shiftVisibleTop(by: -150)
        let beforeReveal = try #require(controller.geometry)
        if ready == 2 {
            coordinator.retryPreparedPage()
        } else {
            coordinator.userMoved(beforeReveal, delta: -150)
        }
        coordinator.retryPreparedPage()
        let expectedStart = original.lowerBound - 2
        #expect(requested.count == 2)
        #expect(coordinator.mountedRange.lowerBound == expectedStart)
        #expect(coordinator.performance.pageTransactions == 1)
        #expect(coordinator.hasHistoryRequest)
        let anchor = try #require(coordinator.pendingPage?.anchor)
        let mounted = layout(coordinator)
        scroll.documentView?.setFrameSize(NSSize(width: 640, height: CGFloat(mounted.rows.count) * 300))
        coordinator.receiveLayout(mounted)
        let retained = try #require(mounted.rows.first { $0.target.messageID == anchor.messageID })
        let geometry = try #require(controller.geometry)
        #expect(abs(retained.minY - geometry.visibleTop - anchor.offset) <= 0.5)
        #expect(coordinator.pendingPage == nil)
    }

    @Test func storedHistoryRefillsAheadAndKeepsAnInFlightPageAnchor() throws {
        let controller = ConversationScrollController()
        let coordinator = ConversationTranscriptCoordinator(controller: controller)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        let document = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 3_600))
        scroll.documentView = document
        controller.clipView = scroll.contentView
        let bufferedCount = ConversationMessageWindow.initialLimit + 4 * ConversationMessageWindow.pageSize
        coordinator.reset(sessionID: "one", totalCount: bufferedCount, bubbleCount: bufferedCount)
        let opening = layout(coordinator)
        coordinator.receiveLayout(opening)
        var refills = 0
        coordinator.onEarlierHistory = { refills += 1 }

        controller.shiftVisibleTop(by: 2_000)
        coordinator.userMoved(try #require(controller.geometry), delta: -10)
        #expect(refills == 0)
        controller.shiftVisibleTop(by: -500)
        coordinator.userMoved(try #require(controller.geometry), delta: 10)
        #expect(refills == 0)
        coordinator.userMoved(try #require(controller.geometry), delta: -500)
        #expect(refills == 1)
        #expect(coordinator.mountedRange == opening.range)
        #expect(coordinator.pendingPage == nil)

        controller.shiftVisibleTop(by: -1_460)
        coordinator.userMoved(try #require(controller.geometry), delta: -1_460)
        let pending = try #require(coordinator.pendingPage)
        let localLayout = layout(coordinator)
        let inserted = 40
        coordinator.messagesChanged(
            oldCount: bufferedCount, newCount: bufferedCount + inserted, bubbleCount: bufferedCount + inserted,
            prepend: .init(generation: 1, count: inserted, resultingCount: bufferedCount + inserted))
        #expect(coordinator.pendingPage?.anchor.messageID == pending.anchor.messageID)
        #expect(coordinator.pendingPage?.range == coordinator.mountedRange)
        coordinator.receiveLayout(localLayout)
        #expect(coordinator.pendingPage != nil)

        document.setFrameSize(NSSize(width: 640, height: CGFloat(localLayout.rows.count) * 300))
        let rebased = ConversationTranscriptLayout(
            sessionID: "one", generation: coordinator.generation, range: coordinator.mountedRange,
            rows: localLayout.rows.map {
                .init(target: $0.target, index: $0.index + inserted, minY: $0.minY, maxY: $0.maxY)
            })
        coordinator.receiveLayout(rebased)
        let row = try #require(rebased.rows.first { $0.target.messageID == pending.anchor.messageID })
        let geometry = try #require(controller.geometry)
        #expect(abs(row.minY - geometry.visibleTop - pending.anchor.offset) <= 0.5)
        #expect(coordinator.pendingPage == nil)
        #expect(coordinator.performance.pageTransactions == 1)
    }

    @Test func laterHistoryRevealsOnlyTheReadyContiguousRows() throws {
        let controller = ConversationScrollController()
        let coordinator = ConversationTranscriptCoordinator(controller: controller)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        let document = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 7_500))
        scroll.documentView = document
        controller.clipView = scroll.contentView
        coordinator.reset(sessionID: "one", totalCount: 500, bubbleCount: 500)
        coordinator.jump(to: 250)
        coordinator.receiveLayout(layout(coordinator))
        let original = coordinator.mountedRange
        controller.userScrollDidMove()
        controller.shiftVisibleTop(by: 6_850)
        coordinator.pageReadiness = { _, _ in .init(count: 3, preparedPage: nil) }
        coordinator.userMoved(try #require(controller.geometry), delta: 12)
        #expect(coordinator.mountedRange.upperBound == original.upperBound + 3)
        #expect(coordinator.hasHistoryRequest)
        #expect(coordinator.pendingPage != nil)
        coordinator.reset(sessionID: "two", totalCount: 500, bubbleCount: 500)
        #expect(!coordinator.hasHistoryRequest)
        #expect(coordinator.pendingPage == nil)
    }

    @Test func bufferedScrollMountsOneFullSliceWithoutWaitingForTheWholePage() throws {
        let controller = ConversationScrollController()
        let coordinator = ConversationTranscriptCoordinator(controller: controller)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        let document = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 7_500))
        scroll.documentView = document
        controller.clipView = scroll.contentView
        coordinator.reset(sessionID: "one", totalCount: 500, bubbleCount: 500)
        coordinator.jump(to: 250)
        coordinator.receiveLayout(layout(coordinator))
        let original = coordinator.mountedRange
        // 500 points of mounted content remain below: inside the reveal distance, not urgent.
        controller.shiftVisibleTop(by: 6_400)
        var ready = 3
        coordinator.pageReadiness = { _, _ in .init(count: ready, preparedPage: nil) }
        coordinator.userMoved(try #require(controller.geometry), delta: 12)
        #expect(coordinator.mountedRange == original)
        #expect(coordinator.pendingPage == nil)
        #expect(coordinator.hasHistoryRequest)
        ready = ConversationMessageWindow.mountSliceLimit
        coordinator.retryPreparedPage()
        #expect(coordinator.mountedRange.upperBound == original.upperBound + ready)
        #expect(coordinator.performance.pageTransactions == 1)
        #expect(coordinator.pendingPage != nil)
        #expect(coordinator.hasHistoryRequest)
    }

    @Test func wheelTicksRecheckAWaitingPageOnlyWhenItBecomesUrgent() throws {
        let controller = ConversationScrollController()
        let coordinator = ConversationTranscriptCoordinator(controller: controller)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        let document = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 7_500))
        scroll.documentView = document
        controller.clipView = scroll.contentView
        coordinator.reset(sessionID: "one", totalCount: 500, bubbleCount: 500)
        coordinator.jump(to: 250)
        coordinator.receiveLayout(layout(coordinator))
        let original = coordinator.mountedRange
        var checks = 0
        coordinator.pageReadiness = { _, _ in
            checks += 1
            return .init(count: 1, preparedPage: nil)
        }

        controller.shiftVisibleTop(by: 6_400)
        coordinator.userMoved(try #require(controller.geometry), delta: 12)
        for _ in 0..<10 {
            controller.shiftVisibleTop(by: 8)
            coordinator.userMoved(try #require(controller.geometry), delta: 8)
        }
        #expect(checks == 1)
        #expect(coordinator.mountedRange == original)

        controller.shiftVisibleTop(by: 350)
        coordinator.userMoved(try #require(controller.geometry), delta: 350)
        #expect(checks == 2)
        #expect(coordinator.mountedRange.upperBound == original.upperBound + 1)
    }

    @Test func emergencyPageBufferIsBoundedOnLargeViewports() {
        #expect(!ConversationMessageWindow.isNearHistoryEdge(76, 600))
        #expect(ConversationMessageWindow.isNearHistoryEdge(75, 600))
        #expect(!ConversationMessageWindow.isNearHistoryEdge(81, 1_200))
        #expect(ConversationMessageWindow.isNearHistoryEdge(80, 1_200))
    }

    @Test func finalResizeKeepsTheReadingAnchorWithoutPaging() throws {
        let controller = ConversationScrollController()
        let coordinator = ConversationTranscriptCoordinator(controller: controller)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        let document = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 3_600))
        scroll.documentView = document
        controller.clipView = scroll.contentView
        coordinator.reset(sessionID: "one", totalCount: 500, bubbleCount: 500)
        let original = layout(coordinator)
        coordinator.receiveLayout(original)
        coordinator.presentation.isAtBottom = false
        controller.shiftVisibleTop(by: 720 - (try #require(controller.geometry)).visibleTop)
        let anchor = try #require(original.rows.first { $0.maxY > 720 })
        coordinator.preservePositionForResize()

        let reflowed = original.rows.map {
            MessageNavigatorViewport(target: $0.target, index: $0.index, minY: $0.minY * 1.5, maxY: $0.maxY * 1.5)
        }
        document.setFrameSize(NSSize(width: 480, height: 5_400))
        coordinator.receiveLayout(
            ConversationTranscriptLayout(
                sessionID: original.sessionID, generation: original.generation, range: original.range, rows: reflowed))
        let geometry = try #require(controller.geometry)
        #expect(abs((anchor.minY * 1.5 - geometry.visibleTop) - (anchor.minY - 720)) <= 0.5)
        #expect(coordinator.performance.pageTransactions == 0)
        #expect(coordinator.mountedRange == original.range)
    }

    @Test func repinningMidGestureCompactsOnlyOnceTheScrollSettles() throws {
        let controller = ConversationScrollController()
        let coordinator = ConversationTranscriptCoordinator(controller: controller)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        let document = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 6_600))
        scroll.documentView = document
        controller.clipView = scroll.contentView
        coordinator.reset(sessionID: "one", totalCount: 500, bubbleCount: 500)
        coordinator.jump(to: 490, afterLayout: {})
        coordinator.receiveLayout(layout(coordinator))
        let widened = coordinator.mountedRange
        #expect(widened.upperBound == 500 && widened.count > ConversationMessageWindow.initialLimit)
        controller.shiftVisibleTop(by: 6_000)
        coordinator.userMoved(try #require(controller.geometry), delta: 12)
        #expect(coordinator.presentation.isAtBottom)
        #expect(coordinator.mountedRange == widened)
        coordinator.settled(try #require(controller.geometry))
        #expect(coordinator.mountedRange == ConversationMessageWindow.compactedRange(totalCount: 500))
    }

    @Test func historyDoesNotMountAnUnpreparedPageAfterOneSecond() async throws {
        let controller = ConversationScrollController()
        let coordinator = ConversationTranscriptCoordinator(controller: controller)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        let document = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 3_600))
        scroll.documentView = document
        controller.clipView = scroll.contentView
        coordinator.reset(sessionID: "one", totalCount: 500, bubbleCount: 500)
        coordinator.receiveLayout(layout(coordinator))
        controller.shiftVisibleTop(by: 40)
        let original = coordinator.mountedRange
        var ready = false
        coordinator.pageReadiness = { range, _ in
            .init(count: ready ? range.count : 0, preparedPage: nil)
        }
        coordinator.userMoved(try #require(controller.geometry), delta: -10)
        try await Task.sleep(for: .milliseconds(1_100))
        #expect(coordinator.mountedRange == original)
        #expect(coordinator.pendingPage == nil)
        ready = true
        coordinator.retryPreparedPage()
        #expect(coordinator.mountedRange.lowerBound == original.lowerBound - ConversationMessageWindow.mountSliceLimit)
        #expect(coordinator.pendingPage != nil)
    }

    @Test func settleCannotCompleteAnUnlaidOutPageAndOldGeometryCannotRestoreIt() async throws {
        let controller = ConversationScrollController()
        let coordinator = ConversationTranscriptCoordinator(controller: controller)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        let document = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 3_600))
        scroll.documentView = document
        controller.clipView = scroll.contentView
        coordinator.reset(sessionID: "one", totalCount: 500, bubbleCount: 500)
        let original = layout(coordinator)
        coordinator.receiveLayout(original)
        controller.shiftVisibleTop(by: 40)
        coordinator.userMoved(try #require(controller.geometry), delta: -10)
        let page = try #require(coordinator.pendingPage)
        coordinator.settled(try #require(controller.geometry))
        #expect(coordinator.pendingPage?.generation == page.generation)
        coordinator.receiveLayout(original)
        #expect(coordinator.performance.anchorCorrections == 0)
        // Another upward delta arrives while the new rows are being measured.
        controller.shiftVisibleTop(by: -20)
        coordinator.userMoved(try #require(controller.geometry), delta: -20)
        let updated = layout(coordinator)
        document.setFrameSize(NSSize(width: 640, height: CGFloat(updated.range.count) * 300))
        coordinator.receiveLayout(updated)
        for _ in 0..<5 { await Task.yield() }
        let anchor = try #require(updated.rows.first { $0.target.messageID == page.anchor.messageID })
        #expect(abs(anchor.minY - (controller.geometry?.visibleTop ?? 0) + 20) < 1)
        #expect(coordinator.pendingPage == nil)
        #expect(coordinator.performance.pageTransactions == 1)
        #expect(coordinator.performance.anchorCorrections == 1)
    }

    @Test func sessionReplacementAndExplicitNavigationRejectOldTransactions() throws {
        let coordinator = ConversationTranscriptCoordinator()
        coordinator.reset(sessionID: "one", totalCount: 500, bubbleCount: 500)
        coordinator.receiveLayout(layout(coordinator))
        coordinator.userMoved(
            .init(visibleTop: 40, visibleHeight: 600, documentHeight: 3_600), delta: -20)
        let stale = layout(coordinator)
        #expect(coordinator.pendingPage != nil)
        coordinator.reset(sessionID: "two", totalCount: 500, bubbleCount: 500)
        coordinator.receiveLayout(stale)
        #expect(coordinator.rowViewports.isEmpty)
        #expect(coordinator.pendingPage == nil)
        coordinator.jump(to: 250)
        #expect(coordinator.mountedRange == 238..<263)
        #expect(!coordinator.presentation.isAtBottom)
        coordinator.jumpToLatest(reduceMotion: true)
        #expect(coordinator.mountedRange == 488..<500)
        #expect(coordinator.presentation.isAtBottom)
    }

    @Test func prependKeepsMountedIdentityAndDoesNotCancelAnUnloadedNavigatorRequest() {
        let coordinator = ConversationTranscriptCoordinator()
        coordinator.reset(sessionID: "one", totalCount: 100, bubbleCount: 100)
        coordinator.jump(to: 20)
        let original = coordinator.mountedRange
        let navigation = coordinator.navigationGeneration
        coordinator.messagesChanged(
            oldCount: 100, newCount: 120, bubbleCount: 120,
            prepend: .init(generation: 1, count: 20, resultingCount: 120))
        #expect(coordinator.mountedRange == (original.lowerBound + 20)..<(original.upperBound + 20))
        #expect(coordinator.navigationGeneration == navigation)
        #expect(coordinator.presentation.unseenMessageCount == 0)
    }

    @Test func aLargeSameSessionReplacementKeepsAShortTranscriptMounted() {
        let coordinator = ConversationTranscriptCoordinator()
        coordinator.reset(sessionID: "one", totalCount: 500, bubbleCount: 500)
        coordinator.jump(to: 450)
        coordinator.messagesChanged(oldCount: 500, newCount: 3, bubbleCount: 3, prepend: nil)
        #expect(coordinator.mountedRange == 0..<3)
        coordinator.receiveLayout(layout(coordinator))
        #expect(coordinator.rowViewports.count == 3)
        #expect(coordinator.pendingPage == nil)
        coordinator.reset(sessionID: "one", totalCount: 500, bubbleCount: 500)
        coordinator.jump(to: 450)
        coordinator.messagesChanged(oldCount: 500, newCount: 100, bubbleCount: 100, prepend: nil)
        #expect(coordinator.mountedRange == 88..<100)
    }

    @Test func settlingProgrammaticGeometryNeverStartsAnotherPage() {
        let coordinator = ConversationTranscriptCoordinator()
        coordinator.reset(sessionID: "one", totalCount: 500, bubbleCount: 500)
        coordinator.receiveLayout(layout(coordinator))
        let edge = ConversationScrollGeometry(visibleTop: 40, visibleHeight: 600, documentHeight: 3_600)
        coordinator.settled(edge)
        #expect(coordinator.performance.pageTransactions == 0)
        coordinator.userMoved(edge, delta: -10)
        #expect(coordinator.performance.pageTransactions == 1)
        coordinator.settled(edge)
        #expect(coordinator.performance.pageTransactions == 1)
    }

    @Test func navigationWaitsForItsOwnLayoutAndCancellationRejectsIt() async {
        let controller = ConversationScrollController()
        let coordinator = ConversationTranscriptCoordinator(controller: controller)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        scroll.documentView = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 3_600))
        controller.clipView = scroll.contentView
        coordinator.reset(sessionID: "one", totalCount: 500, bubbleCount: 500)
        let stale = layout(coordinator)
        var jumps = 0
        coordinator.jump(to: 200) { jumps += 1 }
        coordinator.receiveLayout(stale)
        for _ in 0..<5 { await Task.yield() }
        #expect(jumps == 0)
        coordinator.receiveLayout(layout(coordinator))
        for _ in 0..<5 { await Task.yield() }
        #expect(jumps == 1)
        coordinator.jump(to: 300) { jumps += 1 }
        coordinator.receiveLayout(layout(coordinator))
        coordinator.reset(sessionID: "two", totalCount: 10, bubbleCount: 10)
        for _ in 0..<5 { await Task.yield() }
        #expect(jumps == 1)
        coordinator.messagesChanged(oldCount: 10, newCount: 3, bubbleCount: 3, prepend: nil)
        #expect(coordinator.mountedRange.upperBound <= 3)
    }

    @Test func promotingACachedWindowWithOlderHistoryKeepsTheNativeReadingPosition() throws {
        let model = DockModel(initialSessionID: "preview")
        let controller = ConversationScrollController()
        let coordinator = ConversationTranscriptCoordinator(controller: controller)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        scroll.documentView = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 3_600))
        controller.clipView = scroll.contentView
        let cached = Array(messages().prefix(36))
        coordinator.reset(
            sessionID: model.transcriptPresentationID, totalCount: cached.count, bubbleCount: cached.count)
        coordinator.receiveLayout(layout(coordinator))
        controller.shiftVisibleTop(by: 750 - (try #require(controller.geometry)).visibleTop)
        coordinator.presentation.isAtBottom = false
        let before = try #require(controller.geometry).visibleTop
        let range = coordinator.mountedRange
        let rows = range.map { ConversationTranscriptSnapshot.Row(index: $0, message: cached[$0]) }
        model.messages = Array(messages().suffix(100)) + cached
        coordinator.promotePreview(model: model, previewRows: rows)
        #expect(coordinator.mountedRange == (range.lowerBound + 100)..<(range.upperBound + 100))
        #expect(coordinator.pendingPage == nil)
        #expect(controller.geometry?.visibleTop == before)
        #expect(!controller.isConcealed)
    }

    @Test func firstMessagesLandAtTheTailOnceTheirRowsHaveLaidOut() async throws {
        let controller = ConversationScrollController()
        let coordinator = ConversationTranscriptCoordinator(controller: controller)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        scroll.documentView = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 3_600))
        controller.clipView = scroll.contentView
        let initialTop = try #require(controller.geometry).visibleTop
        coordinator.reset(sessionID: "opening", totalCount: 0, bubbleCount: 0)
        coordinator.messagesChanged(oldCount: 0, newCount: 500, bubbleCount: 500, prepend: nil)

        coordinator.contentResized()
        for _ in 0..<10 { await Task.yield() }
        #expect(controller.isConcealed)
        #expect(controller.geometry?.visibleTop == initialTop)

        coordinator.receiveLayout(layout(coordinator))
        #expect(controller.geometry?.distanceToBottom == 0)
        #expect(!controller.isConcealed)
    }

    private func messages() -> [ChatMessage] {
        identities.map { ChatMessage(id: $0, role: .hermes, text: "message") }
    }

    private func leaveAwayFromBottom(
        _ coordinator: ConversationTranscriptCoordinator, controller: ConversationScrollController, id: String
    ) {
        coordinator.reset(sessionID: id, totalCount: 500, bubbleCount: 500, messages: messages())
        coordinator.receiveLayout(layout(coordinator))
        controller.shiftVisibleTop(by: 40)
        coordinator.presentation.isAtBottom = false
    }

    @Test func sessionReturnRestoresTheReadingAnchor() throws {
        let controller = ConversationScrollController()
        let coordinator = ConversationTranscriptCoordinator(controller: controller)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        scroll.documentView = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 20_000))
        controller.clipView = scroll.contentView
        leaveAwayFromBottom(coordinator, controller: controller, id: "one")
        let anchored = try #require(coordinator.mountedRange.first)
        coordinator.reset(sessionID: "two", totalCount: 500, bubbleCount: 500, messages: messages())
        coordinator.reset(sessionID: "one", totalCount: 500, bubbleCount: 500, messages: messages())
        #expect(coordinator.mountedRange.contains(anchored))
        #expect(coordinator.pendingPage?.anchor.messageID == identities[anchored])
        #expect(coordinator.pendingPage?.anchor.offset == -40)
        #expect(!coordinator.presentation.isAtBottom)
    }

    @Test(arguments: [false, true])
    func restoredAnchorStaysPinnedWhileRowsAboveSettle(paging: Bool) async throws {
        let controller = ConversationScrollController()
        let coordinator = ConversationTranscriptCoordinator(controller: controller)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        scroll.documentView = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 20_000))
        controller.clipView = scroll.contentView
        leaveAwayFromBottom(coordinator, controller: controller, id: "one")
        if paging {
            coordinator.userMoved(try #require(controller.geometry), delta: -5)
        } else {
            coordinator.reset(sessionID: "two", totalCount: 500, bubbleCount: 500, messages: messages())
            coordinator.reset(sessionID: "one", totalCount: 500, bubbleCount: 500, messages: messages())
        }
        let anchor = try #require(coordinator.pendingPage?.anchor)
        coordinator.receiveLayout(layout(coordinator))
        if !paging {
            #expect(controller.isConcealed)
            for _ in 0..<20 where controller.isConcealed { await Task.yield() }
            #expect(!controller.isConcealed)
        }
        #expect(coordinator.pendingPage == nil)
        let grown = { (by: CGFloat) in
            let base = self.layout(coordinator)
            return ConversationTranscriptLayout(
                sessionID: base.sessionID, generation: base.generation, range: base.range,
                rows: base.rows.map {
                    MessageNavigatorViewport(target: $0.target, index: $0.index, minY: $0.minY + by, maxY: $0.maxY + by)
                })
        }
        // A row above the anchor finishes measuring 30pt taller.
        coordinator.receiveLayout(grown(30))
        let row = try #require(grown(30).rows.first { $0.target.messageID == anchor.messageID })
        let top = try #require(controller.geometry).visibleTop
        #expect(row.minY - top == anchor.offset)
        // Once the reader scrolls, later layout changes no longer move the view.
        coordinator.userMoved(try #require(controller.geometry), delta: 5)
        coordinator.receiveLayout(grown(60))
        #expect(try #require(controller.geometry).visibleTop == top)
    }

    @Test func restoredAnchorLandsWhenTheSessionScrollViewAttachesAfterLayout() async throws {
        let controller = ConversationScrollController()
        let coordinator = ConversationTranscriptCoordinator(controller: controller)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        scroll.documentView = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 20_000))
        controller.clipView = scroll.contentView
        leaveAwayFromBottom(coordinator, controller: controller, id: "one")
        coordinator.reset(sessionID: "two", totalCount: 500, bubbleCount: 500, messages: messages())
        coordinator.reset(sessionID: "one", totalCount: 500, bubbleCount: 500, messages: messages())
        let anchor = try #require(coordinator.pendingPage?.anchor)
        // The per-session scroll view is replaced; its first layout precedes the attach.
        controller.clipView = nil
        coordinator.receiveLayout(layout(coordinator))
        #expect(coordinator.pendingPage != nil)
        let fresh = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        fresh.documentView = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 20_000))
        controller.clipView = fresh.contentView
        coordinator.contentResized()
        #expect(controller.isConcealed)
        // Simulate AppKit moving the clip after the first correction but before reveal.
        controller.shiftVisibleTop(by: -20)
        for _ in 0..<20 { await Task.yield() }
        #expect(controller.isConcealed)
        coordinator.contentResized()
        for _ in 0..<20 where controller.isConcealed { await Task.yield() }
        #expect(!controller.isConcealed)
        #expect(coordinator.pendingPage == nil)
        let row = try #require(layout(coordinator).rows.first { $0.target.messageID == anchor.messageID })
        #expect(row.minY - (try #require(controller.geometry).visibleTop) == anchor.offset)
    }

    @Test func sessionReturnRestoresAReparsedTranscriptByPosition() throws {
        let controller = ConversationScrollController()
        let coordinator = ConversationTranscriptCoordinator(controller: controller)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        scroll.documentView = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 20_000))
        controller.clipView = scroll.contentView
        leaveAwayFromBottom(coordinator, controller: controller, id: "one")
        let anchored = try #require(coordinator.mountedRange.first)
        coordinator.reset(sessionID: "two", totalCount: 500, bubbleCount: 500, messages: messages())
        // The returning transcript was parsed again and carries new message ids.
        let reparsed = identities.map { _ in ChatMessage(role: .hermes, text: "message") }
        coordinator.reset(sessionID: "one", totalCount: 500, bubbleCount: 500, messages: reparsed)
        #expect(coordinator.pendingPage?.anchor.messageID == reparsed[anchored].id)
        #expect(coordinator.pendingPage?.anchor.offset == -40)
        #expect(!coordinator.presentation.isAtBottom)
    }

    @Test func sessionReturnWithoutAnAnchorMountsTheTail() throws {
        let controller = ConversationScrollController()
        let coordinator = ConversationTranscriptCoordinator(controller: controller)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        scroll.documentView = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 20_000))
        controller.clipView = scroll.contentView
        let tail = ConversationMessageWindow.rangeForSessionReplacement(totalCount: 500)
        // At the bottom nothing is saved.
        coordinator.reset(sessionID: "one", totalCount: 500, bubbleCount: 500, messages: messages())
        coordinator.receiveLayout(layout(coordinator))
        coordinator.reset(sessionID: "two", totalCount: 500, bubbleCount: 500, messages: messages())
        coordinator.reset(sessionID: "one", totalCount: 500, bubbleCount: 500, messages: messages())
        #expect(coordinator.mountedRange == tail)
        #expect(coordinator.pendingPage == nil)
        // An anchored message that is no longer shown falls back to the tail.
        leaveAwayFromBottom(coordinator, controller: controller, id: "gone")
        coordinator.reset(sessionID: "two", totalCount: 500, bubbleCount: 500, messages: messages())
        coordinator.reset(
            sessionID: "gone", totalCount: 1, bubbleCount: 1, messages: [ChatMessage(role: .hermes, text: "new")])
        #expect(coordinator.pendingPage == nil)
        #expect(coordinator.presentation.isAtBottom)
    }

    @Test func savedReadingAnchorsAreCappedAtEightSessions() throws {
        let controller = ConversationScrollController()
        let coordinator = ConversationTranscriptCoordinator(controller: controller)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        scroll.documentView = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 20_000))
        controller.clipView = scroll.contentView
        for index in 0..<9 { leaveAwayFromBottom(coordinator, controller: controller, id: "s\(index)") }
        coordinator.reset(sessionID: "s0", totalCount: 500, bubbleCount: 500, messages: messages())
        #expect(coordinator.pendingPage == nil)
        #expect(coordinator.mountedRange == ConversationMessageWindow.rangeForSessionReplacement(totalCount: 500))
        coordinator.reset(sessionID: "s1", totalCount: 500, bubbleCount: 500, messages: messages())
        #expect(coordinator.pendingPage != nil)
    }

    @Test func invalidatingCancelsNativeRemainders() async throws {
        let controller = ConversationScrollController()
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 640, height: 600))
        let document = Document(frame: NSRect(x: 0, y: 0, width: 640, height: 800))
        scroll.documentView = document
        controller.clipView = scroll.contentView
        controller.shiftVisibleTop(by: 2_000)
        controller.cancelPendingAdjustments()
        document.setFrameSize(NSSize(width: 640, height: 4_000))
        for _ in 0..<5 { await Task.yield() }
        #expect(try #require(controller.geometry).visibleTop == 200)
    }
}
