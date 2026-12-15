import AppKit
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct ComposerFollowUpTests {
    @Test func groupFollowUpUsesOnlyTheSelectedThreadAndWaitsForAReply() throws {
        let events: [GroupRoomEvent] = [
            .init(id: "1", seq: 1, kind: .user, text: "Review the export", threadID: "review"),
            .init(
                id: "2", seq: 2, kind: .member(memberID: "reviewer"), text: "I can compare the exports.",
                threadID: "review"),
            .init(id: "3", seq: 3, kind: .user, text: "Describe the layout"),
            .init(id: "4", seq: 4, kind: .member(memberID: "designer"), text: "The panel moved."),
            .init(id: "5", seq: 5, kind: .notice, text: "Renamed room"),
        ]
        let review = try #require(ComposerFollowUp.groupContext(in: events, thread: "review"))
        #expect(review.replyID == "2")
        #expect(review.messages.map(\.text) == ["Review the export", "I can compare the exports."])
        let main = try #require(ComposerFollowUp.groupContext(in: events, thread: GroupChatStore.mainThreadID))
        #expect(main.replyID == "4")
        #expect(main.messages.map(\.text) == ["Describe the layout", "The panel moved."])
        let pending = GroupRoomEvent(id: "6", seq: 6, kind: .user, text: "Check the labels", threadID: "review")
        #expect(ComposerFollowUp.groupContext(in: events + [pending], thread: "review") == nil)
        let failure = GroupRoomEvent(id: "7", seq: 7, kind: .failed(memberID: "reviewer"), text: "", threadID: "review")
        #expect(ComposerFollowUp.groupContext(in: events + [failure], thread: "review") == nil)
    }

    @Test func contextKeepsRecentMessagesInOrderAndPreservesTheConclusion() throws {
        let conclusion = " The receiving team must tell us who owns the handoff."
        let longReply = "The first detail. " + String(repeating: "x", count: 1_200) + conclusion
        let messages: [ChatMessage] = [
            .init(role: .user, text: "Old question"),
            .init(role: .hermes, text: "Old answer"),
            .init(role: .user, text: "Earlier question"),
            .init(role: .hermes, text: "Earlier answer"),
            .init(role: .user, text: "What changed?"),
            .init(role: .hermes, text: longReply),
            .init(role: .hermes, text: "Internal detail", systemEvent: .init(label: "Model switch")),
        ]
        let context = try #require(ComposerFollowUp.context(in: messages))
        #expect(
            context.messages.dropLast().map(\.text) == [
                "Old question", "Old answer", "Earlier question", "Earlier answer", "What changed?",
            ])
        #expect(context.messages.map(\.isUser) == [true, false, true, false, true, false])
        let reply = try #require(context.messages.last?.text)
        #expect(reply.hasPrefix("The first detail."))
        #expect(reply.hasSuffix(conclusion))
        #expect(reply.contains("\n…\n"))
        #expect(reply.count == 1_203)
        #expect(ComposerFollowUp.context(in: [.init(role: .hermes, text: "Welcome")]) == nil)
        #expect(ComposerFollowUp.context(in: messages + [.init(role: .user, text: "Still waiting")]) == nil)
        #expect(ComposerFollowUp.context(in: messages + [.init(role: .hermes, text: "Error", isError: true)]) == nil)
        let handoff = ChatMessage(role: .hermes, text: "Bot status", isBotHandoffReply: true)
        #expect(ComposerFollowUp.context(in: messages + [handoff]) == nil)
    }

    @Test func contextBoundsEarlierExcerptsWithoutDroppingTheLatestRequest() throws {
        let intermediate = (0..<10).map { index in
            ChatMessage(role: .hermes, text: "Update \(index). " + String(repeating: "a", count: 400))
        }
        let messages = [ChatMessage(role: .user, text: "Review invite expiry.")] + intermediate
        let context = try #require(ComposerFollowUp.context(in: messages))
        #expect(context.messages.count == 8)
        #expect(context.messages.first?.text == "Review invite expiry.")
        #expect(context.messages[1].text.hasPrefix("Update 3."))
        #expect(context.messages[1].text.count == 323)
        #expect(context.messages.last?.text == intermediate.last?.text)
    }

    @Test func progressMessagesKeepRecentUserPhrasing() throws {
        let conversation: [ChatMessage] = [
            .init(role: .user, text: "keep it local"),
            .init(role: .hermes, text: "I can prepare a patch."),
            .init(role: .user, text: "go ahead"),
        ]
        let updates = (1...9).map { ChatMessage(role: .hermes, text: "Progress \($0)") }
        let context = try #require(ComposerFollowUp.context(in: conversation + updates))
        #expect(context.messages.count == 8)
        #expect(context.messages.filter(\.isUser).map(\.text) == ["keep it local", "go ahead"])
        #expect(context.messages.last?.text == "Progress 9")
    }

    @Test func attachmentOnlyRequestDoesNotReuseAnOlderRequest() {
        let messages: [ChatMessage] = [
            .init(role: .user, text: "Check the layout."),
            .init(role: .hermes, text: "The layout is fine."),
            .init(role: .user, text: "", attachmentURLs: [URL(fileURLWithPath: "/tmp/draft.pdf")]),
            .init(role: .hermes, text: "Please tell me what to check in the PDF."),
        ]
        #expect(ComposerFollowUp.context(in: messages) == nil)
    }

    @Test func outputMustBeAShortPlainDraftWithEvidenceFromTheLatestReply() throws {
        let evidence = "compare just that"
        let draft = "Show the old and new gutter positions."
        let context = try #require(
            ComposerFollowUp.context(in: [
                .init(role: .user, text: "Review the layout"),
                .init(role: .hermes, text: "The gutter moved. I can show the old and new positions."),
                .init(role: .user, text: "Keep it focused on the gutter."),
                .init(role: .hermes, text: "Understood. We can \(evidence)."),
            ]))
        #expect(OnDeviceAssist.cleanFollowUp("\n\(draft) ", evidence: evidence, in: context) == draft)
        #expect(
            OnDeviceAssist.cleanFollowUp("Show the `gutter` **now**.", evidence: evidence, in: context)
                == "Show the gutter now.")
        #expect(OnDeviceAssist.cleanFollowUp(draft, evidence: "", in: context) == nil)
        #expect(OnDeviceAssist.cleanFollowUp(draft, evidence: "explain the entire layout", in: context) == nil)
        #expect(OnDeviceAssist.cleanFollowUp(draft, evidence: "Review the layout", in: context) == nil)
        #expect(OnDeviceAssist.cleanFollowUp(draft, evidence: "show the old and new positions", in: context) == nil)
        for invalid in [
            "", "NO_SUGGESTION", "no_suggestion.", "One\nTwo", "/help", "@bot", "User: Show the gutter.",
            "\"Show the gutter.\"", "- Show the gutter.", String(repeating: "x", count: 91),
            "Should I show the gutter?", "Do you want me to show the gutter?", "I'll show the gutter.",
            "I can show a before-and-after view.", "I could compare both versions.",
        ] {
            #expect(OnDeviceAssist.cleanFollowUp(invalid, evidence: evidence, in: context) == nil)
        }
    }

    @Test func unrelatedPredictionCannotBorrowARealQuoteOrAnOldTopic() throws {
        let offer = "I can compare the two layouts."
        let context = try #require(
            ComposerFollowUp.context(in: [
                .init(role: .user, text: "Run the tests."),
                .init(role: .hermes, text: "The tests passed."),
                .init(role: .user, text: "How did the sidebar change?"),
                .init(role: .hermes, text: offer),
            ]))
        for draft in ["Can you rerun the tests?", "Please publish the report"] {
            #expect(OnDeviceAssist.cleanFollowUp(draft, evidence: offer, in: context) == nil)
        }
        let relevant = "Can you compare both layouts?"
        #expect(OnDeviceAssist.cleanFollowUp(relevant, evidence: offer, in: context) == relevant)
    }

    @Test func repeatedPredictionsAreScopedToTheConversationAndReply() throws {
        func request(_ session: String) throws -> ComposerFollowUp.Request {
            let context = try #require(
                ComposerFollowUp.context(in: [
                    .init(role: .user, text: "Check the export."),
                    .init(role: .hermes, text: "The export timed out."),
                ]))
            return .init(owner: .session(.init(profileID: nil, sessionID: session)), context: context)
        }
        var history = ComposerFollowUp.History()
        func offer(_ text: String, for request: ComposerFollowUp.Request) -> Bool {
            history.shouldOffer(text, for: request)
        }
        let first = try request("first")
        let next = try request("first")
        let other = try request("second")
        #expect(first != next)
        #expect(offer("Try again?", for: first))
        #expect(offer("Try again?", for: first))
        #expect(offer("Try again?", for: other))
        #expect(!offer("try AGAIN", for: next))
        #expect(!offer("Try again?", for: next))
        #expect(offer("Check the export logs", for: next))
    }

    @Test func conversationalRepliesDependOnTheLatestExchange() throws {
        let offer = "I can show the changes."
        let failure = "The download timed out."
        let history: [ChatMessage] = [
            .init(role: .user, text: "go ahead"),
            .init(role: .hermes, text: "The patch is ready."),
            .init(role: .user, text: "try again"),
        ]
        let review = try #require(ComposerFollowUp.context(in: history + [.init(role: .hermes, text: offer)]))
        let retry = try #require(ComposerFollowUp.context(in: history + [.init(role: .hermes, text: failure)]))
        #expect(
            OnDeviceAssist.cleanFollowUp("go ahead", evidence: offer, in: review, shortReply: .accept) == "go ahead")
        #expect(
            OnDeviceAssist.cleanFollowUp("try again", evidence: failure, in: retry, shortReply: .retry) == "try again")
        #expect(OnDeviceAssist.cleanFollowUp("go ahead", evidence: failure, in: retry, shortReply: .retry) == nil)
        #expect(OnDeviceAssist.cleanFollowUp("try again", evidence: offer, in: review) == nil)
        #expect(OnDeviceAssist.cleanFollowUp("go ahead", evidence: offer, in: retry, shortReply: .accept) == nil)
        #expect(
            OnDeviceAssist.cleanFollowUp("show me the changes", evidence: offer, in: review) == "show me the changes")
        let long = String(repeating: "one ", count: 20)
        #expect(OnDeviceAssist.cleanFollowUp(long, evidence: offer, in: review) == nil)
    }

    @Test func shortAcceptanceRequiresOneUnambiguousOffer() throws {
        let offer = "I can show the changes."
        for (reply, evidence) in [
            ("The changes are ready.", "The changes are ready."),
            ("I can show the changes or push the branch.", "I can show the changes or push the branch."),
            ("\(offer) I can push the branch.", offer),
            ("After sign-off, \(offer)", offer),
        ] {
            let context = try #require(
                ComposerFollowUp.context(in: [
                    .init(role: .user, text: "Review the patch"), .init(role: .hermes, text: reply),
                ]))
            #expect(
                OnDeviceAssist.cleanFollowUp("go ahead", evidence: evidence, in: context, shortReply: .accept) == nil)
        }
    }

    @Test func completedChangeDoesNotBecomeTheNextRequest() throws {
        let result = "Set the account’s default Node old-generation heap limit to **6 GiB**"
        let pending = "I haven’t rerun the failing tests"
        let context = try #require(
            ComposerFollowUp.context(in: [
                .init(role: .user, text: "The tests run out of memory on the Linux server."),
                .init(role: .hermes, text: "The default heap is too small."),
                .init(role: .user, text: "Please increase the Node heap limit to 6 GiB."),
                .init(
                    role: .hermes,
                    text: "\(result) without changing the project. \(pending), so the fix is unverified."),
            ]))
        for echo in [
            "Set the Node heap limit to 6 GiB on the Linux server",
            "Can you increase the Node heap limit to 6 GiB?",
        ] {
            for quote in [result, pending] {
                #expect(OnDeviceAssist.cleanFollowUp(echo, evidence: quote, in: context) == nil)
            }
        }
        for next in [
            "Rerun the failing tests.",
            "Can you rerun the failing tests?",
            "Rerun the failing tests on the Linux server and see if they pass.",
            "Can you verify the tests pass with the 6 GiB Node heap limit?",
        ] {
            #expect(OnDeviceAssist.cleanFollowUp(next, evidence: pending, in: context) == next)
        }
    }

    @Test func copiedReplyOrExcerptIsRejectedEvenWithMatchingEvidence() throws {
        let olderReply = "I can update bot and skill sync."
        let reply =
            "Parked, Christian. I won’t make any bot or skill sync changes."
            + " Shared memory sync remains as it is."
        let context = try #require(
            ComposerFollowUp.context(in: [
                .init(role: .user, text: "What are my options for sync?"),
                .init(role: .hermes, text: olderReply),
                .init(role: .user, text: "Park this for now."),
                .init(role: .hermes, text: reply),
            ]))
        for echo in [reply, "PARKED CHRISTIAN. I won't make any bot or skill sync changes…", olderReply] {
            #expect(OnDeviceAssist.cleanFollowUp(echo, evidence: "skill sync", in: context) == nil)
        }
        #expect(
            OnDeviceAssist.cleanFollowUp(
                "Update both sync settings.", evidence: olderReply, in: context) == nil)
    }

    @Test func aDirectOfferCanBecomeAShortRequestWithoutDroppingItsConditions() throws {
        let offer = "Should I test the keyboard shortcut"
        let draft = "Test the keyboard shortcut"
        for (reply, evidence, expected) in [
            ("The review is ready. \(offer)?", "\(offer)?", draft),
            ("\(offer) after sign-off?", offer, nil),
            ("After sign-off, I can test the keyboard shortcut.", "I can test the keyboard shortcut.", nil),
        ] {
            let context = try #require(
                ComposerFollowUp.context(in: [
                    .init(role: .user, text: "Review the layout"), .init(role: .hermes, text: reply),
                ]))
            #expect(OnDeviceAssist.cleanFollowUp(draft, evidence: evidence, in: context) == expected)
        }
    }

    @Test(arguments: [false, true])
    func reopenedComposerUsesSavedHistoryBeforeLiveAttach(readOnly: Bool) async throws {
        _ = NSApplication.shared
        let suite = "ComposerFollowUpTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let model = DockModel(
            sessionAgentStateFileURL: path.appendingPathComponent("agents.json"), defaults: defaults,
            initialSessionID: "follow-up-fixture", botActivityFileURL: path.appendingPathComponent("bots.json"))
        defer { model.shutdown() }
        model.sessionTranscriptLoadState = readOnly ? .failed("Live attach unavailable") : .refreshing
        model.status = readOnly ? .offline : .working
        let suggestion = "Can you show me where the gutter moved?"
        let composer = ChatComposerView(
            model: model, composer: model.composer, speechInput: SpeechInput(), botMode: BotModeModel(), onStop: {},
            generateFollowUp: { _ in suggestion })
        let host = NSHostingView(rootView: composer.defaultAppStorage(defaults).dockThemedRoot())
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 180), styleMask: [.borderless], backing: .buffered,
            defer: false)
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        let editor = try #require(findEditor(in: host))
        try #require(window.makeFirstResponder(nil))
        let savedMessages: [ChatMessage] = [
            .init(role: .user, text: "Review the layout."), .init(role: .hermes, text: "The gutter moved."),
        ]
        #expect(editor.onFollowUpSuggestion?() == nil)
        if readOnly {
            model.transcriptHistoryCursor = TranscriptHistoryCursor(
                storageSessionID: "follow-up-fixture", profileID: nil, readOnlyResolvedSessionID: "follow-up-fixture")
            model.messages = savedMessages
        } else {
            model.sessionTranscriptPreview = SessionTranscriptPreview(
                messages: savedMessages, rowIDs: [:], references: [:])
        }
        try await wait(in: host) { editor.onFollowUpSuggestion?() == suggestion }
        #expect(!model.sessionActionsReady)
        #expect(window.firstResponder !== editor)
        #expect(editor.accessibilityHelp()?.contains(suggestion) == true)
        #expect(model.draft.isEmpty)
        try #require(window.makeFirstResponder(editor))

        let tab = try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))
        editor.keyDown(with: tab)
        #expect(editor.string == suggestion)
        #expect(model.draft == suggestion)
        #expect(model.displayedTranscriptMessages.map(\.id) == savedMessages.map(\.id))
        #expect(editor.selectedRange().location == suggestion.utf16.count)
        #expect(editor.onFollowUpSuggestion?() == nil)

        model.messages = savedMessages
        model.sessionTranscriptPreview = nil
        model.transcriptHistoryCursor = nil
        model.sessionTranscriptLoadState = .ready
        model.status = .idle
        #expect(model.draft == suggestion)
        model.draft = ""
        try await wait(in: host) { editor.string.isEmpty && editor.onFollowUpSuggestion?() == suggestion }
        defaults.set(false, forKey: ComposerTypingSettings.followUpSuggestionsKey)
        try await wait(in: host) { editor.accessibilityHelp()?.contains(suggestion) != true }
        #expect(editor.onFollowUpSuggestion?() == nil)
        #expect(model.draft.isEmpty)
    }

    private func findEditor(in view: NSView) -> ComposerInputTextView? {
        if let editor = view as? ComposerInputTextView { return editor }
        return view.subviews.lazy.compactMap(findEditor(in:)).first
    }

    private func wait(in host: NSView, until ready: () -> Bool) async throws {
        for _ in 0..<100 {
            host.layoutSubtreeIfNeeded()
            if ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(ready())
    }
}
