import AppKit
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct MarkdownResizePreparationTests {
    @MainActor private final class ResizeState: ObservableObject {
        @Published var active: Bool
        init(active: Bool) { self.active = active }
    }

    @MainActor private struct Transcript: View {
        @ObservedObject var state: ResizeState
        let controller: ConversationScrollController

        var body: some View {
            ScrollView {
                Color.clear.frame(height: 800).background {
                    ConversationScrollEventObserver(
                        controller: controller, onScroll: { _, _ in }, onScrollSettled: { _ in })
                }
            }
            .environment(\.dockHostResizing, state.active)
        }
    }

    @Test func adjacentPreparationWaitsForOwningDividerAndResumesAtReleasedWidth() async throws {
        _ = NSApplication.shared
        let stateA = ResizeState(active: true)
        let stateB = ResizeState(active: false)
        let controllerA = ConversationScrollController()
        let controllerB = ConversationScrollController()
        let frame = NSRect(x: 0, y: 0, width: 620, height: 400)
        let hostA = NSHostingView(rootView: Transcript(state: stateA, controller: controllerA))
        let hostB = NSHostingView(rootView: Transcript(state: stateB, controller: controllerB))
        let windowA = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        let windowB = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        windowA.contentView = hostA
        windowB.contentView = hostB
        windowA.orderFrontRegardless()
        windowB.orderFrontRegardless()
        let prefetchA = ConversationMarkdownPrefetch()
        let prefetchB = ConversationMarkdownPrefetch()
        defer {
            prefetchA.cancel()
            prefetchB.cancel()
            windowA.orderOut(nil)
            windowB.orderOut(nil)
        }
        let attachDeadline = Date().addingTimeInterval(5)
        while (controllerA.clipView == nil || controllerB.clipView == nil) && Date() < attachDeadline {
            hostA.layoutSubtreeIfNeeded()
            hostB.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        let clipA = try #require(controllerA.clipView)
        _ = try #require(controllerB.clipView)
        let initial = NativeMarkdownDocumentContainerView.MeasurementContext(
            width: 620, bodySize: DockTypography.size(.conversation), bodyWeight: .regular,
            themeRevision: DockThemeRuntime.revision, mentionRevision: BotMentions.revision,
            themeID: DockThemeRuntime.current)
        let released = NativeMarkdownDocumentContainerView.MeasurementContext(
            width: 320, bodySize: DockTypography.size(.conversation), bodyWeight: .regular,
            themeRevision: DockThemeRuntime.revision, mentionRevision: BotMentions.revision,
            themeID: DockThemeRuntime.current)
        controllerA.allowsOccludedPreparationForTesting = true
        controllerB.allowsOccludedPreparationForTesting = true
        controllerA.markdownMeasurementContext = initial
        controllerB.markdownMeasurementContext = initial
        var messagesA = (0..<24).map { _ in ChatMessage(role: .user, text: "fixture") }
        var messagesB = messagesA
        messagesA[7] = ChatMessage(role: .hermes, text: "Resizing **prose** \(UUID())")
        messagesB[7] = ChatMessage(role: .hermes, text: "Independent **prose** \(UUID())")
        prefetchA.update(
            messages: messagesA, range: 8..<20, sessionID: "resize-a", streamingID: nil,
            controller: controllerA, isCurrent: { _, _ in true })
        prefetchB.update(
            messages: messagesB, range: 8..<20, sessionID: "resize-b", streamingID: nil,
            controller: controllerB, isCurrent: { _, _ in true })
        let idA = messagesA[7].id
        let idB = messagesB[7].id
        #expect(prefetchA.readyPrefix(messageIDs: [idA], context: initial).count == 0)
        #expect(prefetchB.readyPrefix(messageIDs: [idB], context: initial).count == 0)
        let waitDeadline = Date().addingTimeInterval(5)
        while prefetchA.warmWait == nil && prefetchA.preparationSlices == 0 && Date() < waitDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(prefetchA.warmWait != nil)
        #expect(prefetchA.preparationSlices == 0)
        #expect(prefetchA.readyPrefix(messageIDs: [idA], context: initial).count == 0)
        let independentDeadline = Date().addingTimeInterval(5)
        while !prefetchB.isReady(messageIDs: [idB], context: initial) && Date() < independentDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(prefetchB.isReady(messageIDs: [idB], context: initial))

        let key = MarkdownMessageView.renderKey(for: messagesA[7].text)
        let document = try #require(MarkdownRenderDocumentCache.cached(source: messagesA[7].text, key: key))
        let section = try #require(document.sections.first)
        let releasedKey = NativeMarkdownDocumentContainerView.measurementKey(for: section, context: released)
        controllerA.markdownMeasurementContext = released
        stateA.active = false
        let releaseDeadline = Date().addingTimeInterval(5)
        while NativeMarkdownCompletedHeightCache.measurement(for: releasedKey) == nil && Date() < releaseDeadline {
            hostA.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(prefetchA.preparationSlices > 0)
        _ = try #require(NativeMarkdownCompletedHeightCache.measurement(for: releasedKey))
        var page = prefetchA.readyPrefix(messageIDs: [idA], context: released)
        let pageDeadline = Date().addingTimeInterval(5)
        while page.count == 0, Date() < pageDeadline {
            try await Task.sleep(for: .milliseconds(10))
            page = prefetchA.readyPrefix(messageIDs: [idA], context: released)
        }
        #expect(page.count == 1)
        #expect(page.page.layouts[key]?.context == released)

        let old = try #require(controllerA.resizeObserver)
        let replacement = ConversationScrollEventObserver.Coordinator(
            controller: controllerA, onScroll: { _, _ in }, onScrollSettled: { _ in })
        replacement.hostResizing = true
        replacement.attachIfNeeded(from: try #require(clipA.documentView))
        old.detach()
        #expect(controllerA.resizeObserver === replacement)
        #expect(controllerA.clipView === clipA)
        #expect(controllerA.isHostResizing)
        replacement.detach()
    }
}
