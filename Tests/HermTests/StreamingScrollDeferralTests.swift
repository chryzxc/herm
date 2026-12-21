import AppKit
import Combine
import Foundation
import Testing

@testable import Herm

@MainActor
struct StreamingScrollDeferralTests {
    @Test func simultaneousRepliesStaggerSiblingLayoutsAndKeepLatestChunks() async throws {
        let window = NSWindow()
        let controllers = (0..<3).map { _ in
            let clip = NSClipView()
            window.contentView?.addSubview(clip)
            let controller = ConversationScrollController()
            controller.clipView = clip
            return controller
        }
        let streams = controllers.map { _ in StreamingText() }
        let presentations = zip(streams, controllers).map { stream, controller in
            let view = StreamingTextPresentation()
            stream.appendPresentation("Initial")
            view.observe(stream, controller: controller)
            return view
        }
        defer { for view in presentations { view.stopObserving() } }
        for stream in streams { stream.appendPresentation(" update") }
        #expect(presentations[0].snapshot(for: streams[0]).text == "Initial update")
        #expect(presentations[1].snapshot(for: streams[1]).text == "Initial")
        streams[1].appendPresentation(" latest")
        streams[2].clearPresentation()
        #expect(presentations[2].snapshot(for: streams[2]).text.isEmpty)
        // A busy main actor may resume this test before the deferred sibling redraw.
        let deadline = ContinuousClock.now + .seconds(3)
        while presentations[1].snapshot(for: streams[1]).text != streams[1].text, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(presentations[1].snapshot(for: streams[1]).text == "Initial update latest")
        #expect(presentations[1].snapshot(for: streams[1]).chunks == streams[1].chunks)
        #expect(presentations[2].snapshot(for: streams[2]).text.isEmpty)
    }

    @Test func threeRichRepliesShareTheScrollingWindowWithoutStallingAnotherWindow() async throws {
        _ = NSApplication.shared
        let workspace = NSWindow()
        let detached = NSWindow()
        let windows = [workspace, workspace, workspace, detached]
        let size = ScrollPerformanceFixture(
            projectCount: 0, sessionCount: 4, messageCount: 0, streamingBytes: 70_000,
            streamingCadenceMilliseconds: 0)
        let source = size.idleLongMarkdown
        let controllers = windows.map { window in
            let clip = NSClipView(frame: NSRect(x: 0, y: 0, width: 375, height: 600))
            window.contentView?.addSubview(clip)
            let controller = ConversationScrollController()
            controller.clipView = clip
            return controller
        }
        try #require(controllers[2].clipView?.window === workspace)
        let streams = controllers.map { _ in StreamingText() }
        let presentations = zip(streams, controllers).map { stream, controller in
            stream.appendPresentation(source)
            let presentation = StreamingTextPresentation()
            presentation.observe(stream, controller: controller)
            return presentation
        }
        defer {
            for presentation in presentations { presentation.stopObserving() }
        }
        var redraws = streams.map { _ in 0 }
        let observations = presentations.enumerated().map { index, view in
            view.objectWillChange.sink { redraws[index] += 1 }
        }
        controllers[0].userScrollDidMove()
        for batch in 0..<5 {
            DockScrollActivity.recordScroll(in: workspace, at: ProcessInfo.processInfo.systemUptime)
            for (index, stream) in streams.enumerated() {
                stream.appendPresentation("\n\n- **Batch \(batch)** in pane \(index), `updated`.\n")
            }
            try await Task.sleep(for: .milliseconds(8))
        }
        #expect(redraws == [0, 0, 0, 5])
        #expect(presentations[1].snapshot(for: streams[1]).text == source)
        #expect(presentations[2].snapshot(for: streams[2]).chunks.map(\.text).joined() == source)
        #expect(presentations[3].snapshot(for: streams[3]).text == streams[3].text)
        controllers[0].userScrollDidSettle()
        let deadline = ContinuousClock.now + .seconds(3)
        while redraws.prefix(3).contains(0), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(redraws == [1, 1, 1, 5])
        for (view, stream) in zip(presentations, streams) {
            #expect(view.snapshot(for: stream).text == stream.text)
            #expect(view.snapshot(for: stream).chunks == stream.chunks)
        }
        withExtendedLifetime(observations) {}
    }

    @Test func manualScrollDefersUpdatesAndSettlePresentsTheLatestTextOnce() {
        let streaming = StreamingText()
        streaming.appendPresentation("# Heading\n\nBefore scrolling.")
        let controller = ConversationScrollController()
        let presentation = StreamingTextPresentation()
        presentation.observe(streaming, controller: controller)
        var updates = 0
        let observation = presentation.objectWillChange.sink { updates += 1 }
        controller.userScrollDidMove()
        for delta in ["\n\n**First update.**", "\n\n- Second update.\n", "\n\n> Latest update.\n"] {
            streaming.appendPresentation(delta)
            #expect(updates == 0)
        }
        #expect(streaming.text.hasSuffix("> Latest update.\n"))
        controller.userScrollDidSettle()
        #expect(updates == 1)
        #expect(streaming.chunks.map(\.text).joined() == streaming.text)
        controller.userScrollDidSettle()
        #expect(updates == 1)
        streaming.appendPresentation("Normal following resumes.")
        #expect(updates == 2)
        withExtendedLifetime(observation) {}
    }

    @Test func firstTextAndClearingRemainVisibleDuringAScroll() {
        let streaming = StreamingText()
        let controller = ConversationScrollController()
        controller.userScrollDidMove()
        let presentation = StreamingTextPresentation()
        presentation.observe(streaming, controller: controller)
        var updates = 0
        let observation = presentation.objectWillChange.sink { updates += 1 }
        streaming.appendPresentation("# Initial snapshot\n\nReadable while scrolling.")
        #expect(updates == 1)
        streaming.appendPresentation("Deferred update.")
        #expect(updates == 1)
        streaming.clearPresentation()
        #expect(updates == 2)
        #expect(streaming.text.isEmpty)
        streaming.appendPresentation("A new response.")
        #expect(updates == 3)
        withExtendedLifetime(observation) {}
    }

    @Test func completionKeepsTheOutgoingReplyVisibleUntilTheTranscriptTakesOver() {
        let streaming = StreamingText()
        let id = UUID()
        var visibility: [Bool] = []
        let observation = ConversationMessageRow.visibleTextChanges(streaming, messageID: id).sink {
            visibility.append($0)
        }
        streaming.appendPresentation("# Result\n\nReady.")
        let chunks = streaming.chunks
        streaming.retainCompletionPresentation(for: id)
        streaming.clearLivePresentation()

        #expect(streaming.text.isEmpty)
        #expect(visibility == [false, true])
        #expect(streaming.retainedCompletion(for: id)?.text == "# Result\n\nReady.")
        #expect(streaming.retainedCompletion(for: id)?.chunks == chunks)
        #expect(streaming.retainedCompletion(for: UUID()) == nil)

        streaming.clearPresentation()
        #expect(visibility == [false, true, false])
        withExtendedLifetime(observation) {}
    }

    @Test func changingStreamsAndUnmountingCancelTheOldSubscriptions() {
        let first = StreamingText()
        first.appendPresentation("Old response")
        let second = StreamingText()
        second.appendPresentation("New response")
        let controller = ConversationScrollController()
        let presentation = StreamingTextPresentation()
        presentation.observe(first, controller: controller)
        var updates = 0
        let observation = presentation.objectWillChange.sink { updates += 1 }
        controller.userScrollDidMove()
        presentation.observe(second, controller: controller)
        #expect(updates == 1, "A new stream must display its initial snapshot immediately")
        first.appendPresentation(" must not return")
        second.appendPresentation(" is current")
        #expect(updates == 1)
        controller.userScrollDidSettle()
        #expect(updates == 2)
        first.appendPresentation(" remains detached")
        #expect(updates == 2)
        presentation.stopObserving()
        second.appendPresentation(" unmounted")
        controller.userScrollDidMove()
        controller.userScrollDidSettle()
        #expect(updates == 2)
        withExtendedLifetime(observation) {}
    }

    @Test func remountingPresentsTextReceivedWhileTheViewWasHidden() {
        let streaming = StreamingText()
        streaming.appendPresentation("Before hiding.")
        let presentation = StreamingTextPresentation()
        presentation.observe(streaming, controller: nil)
        var updates = 0
        let observation = presentation.objectWillChange.sink { updates += 1 }
        presentation.stopObserving()
        streaming.appendPresentation(" Received while hidden.")
        #expect(updates == 0)
        presentation.observe(streaming, controller: nil)
        #expect(updates == 1)
        #expect(streaming.text == "Before hiding. Received while hidden.")
        withExtendedLifetime(observation) {}
    }
}
