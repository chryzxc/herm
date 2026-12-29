import AppKit
import Foundation
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct ConversationMessageRowTests {
    @Test func activityExpansionDefaultParticipatesInEquality() {
        let collapsed = TurnActivityView(activity: [], runningSince: nil, duration: nil)
        let expanded = TurnActivityView(activity: [], runningSince: nil, duration: nil, expandsByDefault: true)
        #expect(collapsed != expanded)
        #expect(expanded == TurnActivityView(activity: [], runningSince: nil, duration: nil, expandsByDefault: true))
    }

    private func makeRow(
        message: ChatMessage,
        isStreamingMessage: Bool = false,
        activeBotProfileID: String? = nil,
        botRosterRevision: Int = 0,
        actionTarget: MessageNavigatorTarget? = nil
    ) -> ConversationMessageRow {
        ConversationMessageRow(
            message: message,
            isStreamingMessage: isStreamingMessage,
            streamingText: nil,
            activeBotProfileID: activeBotProfileID,
            botsByID: [:],
            avatarImages: [:],
            botRosterRevision: botRosterRevision,
            onImagePreview: { _ in },
            actionTarget: actionTarget
        )
    }

    @Test func identicalMessageValuesAreEqual() {
        let message = ChatMessage(role: .hermes, text: "hello")
        let first = makeRow(message: message)
        let second = makeRow(message: message)
        #expect(first == second)
    }

    @Test func approvalWaitOnlyAppliesToQueuedMessages() {
        #expect(MessageDeliveryStatus.queued.presented(approvalPending: true).label == "Waiting for approval")
        #expect(MessageDeliveryStatus.queued.presented(approvalPending: false) == .queued)
        for status: MessageDeliveryStatus in [.sending, .accepted, .unconfirmed] {
            #expect(status.presented(approvalPending: true) == status)
        }
    }

    @Test func deliveryPresentationParticipatesInRowEquality() {
        let message = ChatMessage(role: .user, text: "hello")
        func row(
            _ status: MessageDeliveryStatus?, checking: Bool = false, note: String? = nil, available: Bool = false,
            deleteQueued: (() -> Void)? = nil
        ) -> ConversationMessageRow {
            ConversationMessageRow(
                message: message, isStreamingMessage: false, streamingText: nil, activeBotProfileID: nil,
                botsByID: [:], avatarImages: [:], botRosterRevision: 0, onImagePreview: { _ in },
                delivery: status, deliveryChecking: checking, deliveryCheckNote: note,
                deliveryCheckAvailable: available, onDeleteQueued: deleteQueued)
        }
        let base = row(nil)
        for status: MessageDeliveryStatus in [.sending, .accepted, .queued, .waitingForApproval, .unconfirmed] {
            #expect(base != row(status))
        }
        #expect(row(.unconfirmed) != row(.unconfirmed, checking: true))
        #expect(row(.unconfirmed) != row(.unconfirmed, note: "Unavailable"))
        #expect(row(.unconfirmed) != row(.unconfirmed, available: true))
        #expect(row(.queued) != row(.queued, deleteQueued: {}))
    }

    @Test func deliveryMetadataKeepsHeightAtNarrowWidth() {
        let message = ChatMessage(role: .user, text: "A message with delivery metadata")
        let statuses: [MessageDeliveryStatus?] = [.sending, .accepted, .queued, .waitingForApproval, nil, .unconfirmed]
        let heights = statuses.map { status in
            let view =
                ConversationMessageRow(
                    message: message, isStreamingMessage: false, streamingText: nil, activeBotProfileID: nil,
                    botsByID: [:], avatarImages: [:], botRosterRevision: 0, onImagePreview: { _ in },
                    delivery: status, deliveryCheckAvailable: true, onDeleteQueued: status == .queued ? {} : nil
                )
                .frame(width: 420)
                .environment(\.dockWorkspaceScale, CGFloat(DockWorkspaceScale.compactTextSize))
            let host = NSHostingView(rootView: view)
            return host.fittingSize.height
        }
        #expect((heights.max() ?? 0) - (heights.min() ?? 0) < 1, "Row heights \(heights)")
    }

    @Test func sessionChangesRefreshMessageActionClosures() {
        let message = ChatMessage(role: .hermes, text: "saved reply")
        let original = MessageNavigatorTarget(sessionID: "original", messageID: message.id)
        let resumed = MessageNavigatorTarget(sessionID: "resumed", messageID: message.id)
        #expect(makeRow(message: message, actionTarget: original) == makeRow(message: message, actionTarget: original))
        #expect(makeRow(message: message, actionTarget: original) != makeRow(message: message, actionTarget: resumed))
    }

    @Test func everyComparedFieldBreaksEquality() {
        let base = ChatMessage(role: .hermes, text: "hello")

        #expect(makeRow(message: base) != makeRow(message: ChatMessage(role: .hermes, text: "changed")))
        #expect(makeRow(message: base) != makeRow(message: ChatMessage(role: .user, text: "hello")))
        #expect(makeRow(message: base) != makeRow(message: ChatMessage(role: .hermes, text: "hello", image: NSImage())))
        #expect(makeRow(message: base) != makeRow(message: ChatMessage(role: .hermes, text: "hello", isSteering: true)))
        #expect(
            makeRow(message: base)
                != makeRow(message: ChatMessage(role: .hermes, text: "hello", steeringStatus: "SENT")))
        #expect(makeRow(message: base) != makeRow(message: ChatMessage(role: .hermes, text: "hello", isError: true)))
        #expect(
            makeRow(message: base) != makeRow(message: ChatMessage(role: .hermes, text: "hello", botProfileID: "bot")))
        #expect(
            makeRow(message: base) != makeRow(message: ChatMessage(role: .hermes, text: "hello", botDisplayName: "Bot"))
        )
        #expect(
            makeRow(message: base) != makeRow(message: ChatMessage(role: .hermes, text: "hello", responseDuration: 1.5))
        )
        #expect(makeRow(message: base) != makeRow(message: base, isStreamingMessage: true))
        #expect(makeRow(message: base) != makeRow(message: base, activeBotProfileID: "profile"))
        #expect(makeRow(message: base) != makeRow(message: base, botRosterRevision: 1))
    }

    @Test func messageActionsAreUniqueAndHaveHoverLabels() {
        let actions = ConversationMessageActionKind.allCases

        #expect(Set(actions.map(\.id)).count == actions.count)
        #expect(Set(actions.map(\.icon)).count == actions.count)
        #expect(
            actions.map(\.label) == [
                "Copy message",
                "Read message aloud",
                "Branch from this message",
                "Refresh this response",
                "Reply to this message",
                "Pin message",
                "Delete queued message",
            ])
    }

    @Test func messageActionStateTracksOnlyTheInitiatingAction() async throws {
        let state = ConversationMessageActionState()
        let messageID = UUID()

        #expect(state.pendingAction(for: messageID) == nil)
        state.run(messageID, action: .refresh) {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(state.pendingAction(for: messageID) == .refresh)
        #expect(state.pendingActions.count == 1)

        let deadline = Date().addingTimeInterval(5)
        while state.pendingAction(for: messageID) != nil && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(state.pendingAction(for: messageID) == nil)
    }

    @Test func incompleteSessionMarksSessionActionsUnavailable() {
        let message = ChatMessage(role: .hermes, text: "hello")
        let row = ConversationMessageRow(
            message: message,
            isStreamingMessage: false,
            streamingText: nil,
            activeBotProfileID: nil,
            botsByID: [:],
            avatarImages: [:],
            botRosterRevision: 0,
            onImagePreview: { _ in },
            areSessionActionsAvailable: false
        )

        #expect(!row.areSessionActionsAvailable)
    }

    @Test func metadataLabelsAreComputedOnceAtInit() {
        let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
        let message = ChatMessage(role: .hermes, text: "body", timestamp: timestamp, responseDuration: 95)

        #expect(message.timeLabel == timestamp.formatted(date: .abbreviated, time: .shortened))
        #expect(message.durationLabel == ResponseDurationFormatting.string(seconds: 95))
        #expect(ChatMessage(role: .hermes, text: "body").durationLabel == nil)
    }

    #if DEBUG
        @Test func historyActionsActivateOnlyWhenVisibleAndSettled() async throws {
            _ = NSApplication.shared
            let scroll = ConversationScrollController()
            scroll.userScrollDidMove()
            let recorder = RowEvaluationRecorder()
            func actions(_ key: String) -> some View {
                ConversationHistoryActions(scroll: scroll) { iconsOnly in
                    let _ = recorder.values[key, default: []].append(iconsOnly ? 0 : 1)
                    Color.clear.frame(width: 24, height: 28)
                }
            }
            let host = NSHostingView(
                rootView: ScrollView {
                    VStack(spacing: 0) {
                        actions("top")
                        Color.clear.frame(height: 240)
                        actions("bottom")
                    }
                })
            host.sizingOptions = []
            host.frame = NSRect(x: 0, y: 0, width: 320, height: 120)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            try await settle(host)
            let immediate =
                NSApp.isFullKeyboardAccessEnabled || NSWorkspace.shared.isVoiceOverEnabled
                || NSWorkspace.shared.isSwitchControlEnabled
            #expect(recorder.values["top"]?.last == (immediate ? 1 : 0))
            scroll.userScrollDidSettle()
            scroll.userScrollDidMove()
            try await settle(host)
            #expect(recorder.values["top"]?.last == (immediate ? 1 : 0))
            scroll.userScrollDidSettle()
            try await settle(host)
            #expect(recorder.values["top"]?.last == 1)
            #expect(recorder.values["bottom"]?.last == (immediate ? 1 : 0))
            window.setContentSize(NSSize(width: 320, height: 400))
            try await settle(host)
            #expect(recorder.values["bottom"]?.last == 1)
            scroll.userScrollDidMove()
            try await settle(host)
            #expect(recorder.values["top"]?.last == 1)
            #expect(recorder.values["bottom"]?.last == 1)
        }

        @Test func historyIconsAndControlsReserveTheSameMessageHeight() {
            let scroll = ConversationScrollController()
            for role in [ChatMessage.Role.user, .hermes] {
                let message = ChatMessage(role: role, text: "Saved message", responseDuration: 2, tokenCount: 42)
                for width: CGFloat in [320, 640] {
                    let row = makeRow(message: message).frame(width: width).environment(
                        \.conversationScrollController, scroll)
                    scroll.userScrollDidMove()
                    let height = NSHostingView(rootView: row).fittingSize.height
                    scroll.userScrollDidSettle()
                    #expect(height > 0)
                    #expect(NSHostingView(rootView: row).fittingSize.height == height)
                }
            }
        }

        @Test func hoverUpdatesProductionTimestampWithoutReevaluatingMessage() async throws {
            for message in [
                ChatMessage(role: .user, text: "hello"),
                ChatMessage(role: .hermes, text: "**answer**", responseDuration: 2, tokenCount: 42),
                ChatMessage(role: .hermes, text: "failure", isError: true),
            ] {
                let hover = ConversationRowHoverPresentation()
                let row = ConversationMessageRow(
                    message: message, isStreamingMessage: false, streamingText: nil,
                    activeBotProfileID: nil, botsByID: [:], avatarImages: [:],
                    botRosterRevision: 0, onImagePreview: { _ in }, hoverPresentation: hover
                )
                try await checkHover(
                    row.equatable(), hover: hover, parent: "message", leaf: "timestamp",
                    resting: message.isError ? nil : 0, hovering: message.isError ? nil : 1)
            }
        }

        @Test func hoverUpdatesSystemAndFeedBackgroundWithoutReevaluatingContent() async throws {
            for expanded in [false, true] {
                let systemHover = ConversationRowHoverPresentation()
                let system = SystemEventCard(
                    event: SystemEvent(label: "System"), text: "**Headline**\nFull detail",
                    timeLabel: "12:00", isExpanded: expanded, hoverPresentation: systemHover
                )
                try await checkHover(
                    system, hover: systemHover, parent: "system", leaf: "background",
                    resting: expanded ? 0.05 : 0, hovering: 0.05)
                let feedHover = ConversationRowHoverPresentation()
                let feed = FeedEventRow(
                    event: SystemEvent(label: "Feed", isFeed: true), line: FeedLine("**Headline**\nFull detail"),
                    timeLabel: "12:00", botsByID: [:], avatarImages: [:],
                    isExpanded: expanded, hoverPresentation: feedHover
                )
                try await checkHover(
                    feed, hover: feedHover, parent: "feed", leaf: "background",
                    resting: expanded ? 0.05 : 0, hovering: 0.05)
            }
        }

        private func checkHover<Content: View>(
            _ content: Content, hover: ConversationRowHoverPresentation,
            parent: String, leaf: String, resting: Double?, hovering: Double?
        ) async throws {
            let recorder = RowEvaluationRecorder()
            let host = NSHostingView(
                rootView: content.environment(
                    \.conversationRowEvaluation,
                    { name, value in
                        recorder.values[name, default: []].append(value)
                    }))
            host.frame = NSRect(x: 0, y: 0, width: 700, height: 400)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            let size = host.fittingSize
            let identities = nativeViewIdentities(host)
            // Slow runners can evaluate the first frames late, so take the baseline once the count
            // holds through several settles in a row.
            var parentCount = -1
            var stableSettles = 0
            for _ in 0..<40 where stableSettles < 3 {
                try await settle(host)
                let count = recorder.values[parent, default: []].count
                stableSettles = count == parentCount ? stableSettles + 1 : 0
                parentCount = count
            }
            #expect(parentCount > 0)
            #expect(recorder.values[leaf]?.last == resting)
            for entered in [true, false, true, false] {
                hover.isHovering = entered
                try await settle(host)
                #expect(recorder.values[leaf]?.last == (entered ? hovering : resting))
                #expect(host.fittingSize == size)
                #expect(nativeViewIdentities(host) == identities)
            }
            // Slow runners may land one late layout pass after the baseline; a hover regression
            // re-evaluates the row on every one of the four toggles.
            #expect(recorder.values[parent, default: []].count <= parentCount + 1)
            print(
                "Hover evaluations \(parent): \(recorder.values.mapValues { $0.count }); \(leaf): \(recorder.values[leaf] ?? [])"
            )
        }

        private func settle(_ host: NSView) async throws {
            for _ in 0..<3 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        private func nativeViewIdentities(_ view: NSView) -> [ObjectIdentifier] {
            [ObjectIdentifier(view)] + view.subviews.flatMap(nativeViewIdentities)
        }
    #endif
}

@MainActor
private final class RowEvaluationRecorder {
    var values: [String: [Double]] = [:]
}
