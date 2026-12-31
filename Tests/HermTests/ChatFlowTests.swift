import AppKit
import Foundation
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct ChatFlowTests {
    @Test func localPromptLinksCarryOnlyAnIdentifier() {
        let link = LocalPromptLink(id: UUID())
        #expect(LocalPromptLink(link.value)?.id == link.id)
        for value in [link.value + "?text=insert", link.value + "#tools", LocalPromptLink.prefix + "text"] {
            #expect(LocalPromptLink(value) == nil)
        }
    }

    @Test func restoringPasteUsesUTF16AndRejectsUnsafeSizesOrCarets() throws {
        let paste = ComposerPasteRecovery(id: "a", text: "x🙂", draft: "🙂end", caret: 2)
        let insertion = try #require(paste.insertion)
        #expect(insertion.text == "🙂x🙂end")
        #expect(insertion.caret == 5)
        #expect(ComposerPasteRecovery(id: "b", text: "x", draft: "🙂", caret: 1).insertion == nil)
        let huge = String(repeating: "a", count: 128 * 1024 + 1)
        #expect(ComposerPasteRecovery(id: "c", text: huge, draft: "", caret: 0).insertion == nil)
    }

    @Test func recallStripsInlineTokensAndNeverReopensFilesOrCaptures() {
        var context = ChatContext(id: "one", title: "Excerpt", body: "From the note", projectPath: "/example")
        context.inlineToken = "\u{E000}"
        var file = ChatContext(id: "file", title: "File", body: "file")
        file.attachmentURL = URL(fileURLWithPath: "/example/file")
        var capture = ChatContext(id: "capture", title: "Capture", body: "capture")
        capture.kind = .capture
        let recall = ComposerRecall(text: "Review\u{E000}", contexts: [context, file, capture], quote: nil)
        #expect(recall.text == "Review")
        #expect(recall.snippets == [ChatContext(id: "one", title: "Excerpt", body: "From the note")])
    }

    @Test func quoteNoteRemainsDistinctFromTheQuotedPassage() throws {
        var quote = ReplyQuote(author: "Reader", text: "Original passage", isSelection: true)
        quote.note = "Check this"
        let parts = try #require(ReplyQuote.split(quote.composing("Details")))
        #expect(parts.quote.snippet == "Original passage")
        #expect(parts.body == "Check this\n\nDetails")
    }

    @Test func whitespaceAndErrorsAreNotUnsentContent() {
        var draft = SessionComposerDraft(
            text: " \n ", images: [], pdfURLs: [], contexts: [], replyQuote: nil,
            attachmentError: "No attachment", pdfError: nil)
        #expect(!draft.hasUnsentContent)
        draft = SessionComposerDraft(
            text: "", images: [], pdfURLs: [URL(fileURLWithPath: "/example/test.pdf")],
            contexts: [], replyQuote: nil, attachmentError: nil, pdfError: nil)
        #expect(draft.hasUnsentContent)
    }

    @Test func collapsedChapterRevealsItsAnchorAndStopsAtErrorsOrStreaming() {
        let start = ChatMessage(role: .user, text: "Question")
        let reply = ChatMessage(role: .hermes, text: "Answer")
        let failure = ChatMessage(role: .hermes, text: "Unavailable", isError: true)
        var chapters = TranscriptChapters()
        let rows = [start, reply, failure]
        chapters.collapse(after: start.id, messages: rows, streaming: reply.id)
        #expect(chapters.hidden.isEmpty)
        chapters.collapse(after: start.id, messages: rows, streaming: nil)
        #expect(chapters.hidden == [reply.id])
        #expect(MessageNavigator.event(for: failure) == "Failure")
        chapters.reveal(reply.id)
        #expect(chapters.groups.isEmpty && chapters.hidden.isEmpty)
    }

    @Test func longNavigatorPrioritizesFailureBetweenSamples() throws {
        var rows = (0..<100).map { ChatMessage(role: .hermes, text: String($0)) }
        let snapshot = MessageNavigatorSnapshot(items: MessageNavigator.items(messages: rows, sessionID: "chat"))
        rows[2] = ChatMessage(id: rows[2].id, role: .hermes, text: "Failure", isError: true)
        let next = try #require(
            MessageNavigator.updating(
                snapshot, oldMessageCount: rows.count, messages: rows,
                changed: [2], sessionID: "chat"))
        #expect(next.markers.count == 24)
        #expect(next.markers[1].messageID == rows[2].id)
        #expect(next.markers[1].event == "Failure")
    }

    @Test func outlineSkipsCodeAndRetainsDuplicateHeadings() {
        let markdown = "# One\n```swift\n# Not a heading\n```\n## One\nText"
        let passages = ResponseOutline.passages(markdown)
        #expect(passages.map(\.title) == ["One", "One"])
        #expect(passages.map(\.id) == [1, 2])
        #expect(passages.flatMap(\.lines).joined(separator: "\n") == markdown)
    }

    @Test func bookmarksDecodeOldReferencesAndStoreOnlyMetadata() throws {
        let old = Data(#"{"rowID":7,"role":"assistant"}"#.utf8)
        var record = try JSONDecoder().decode(MessagePinRecord.self, from: old)
        #expect(record.label == nil && record.tint == nil)
        record.label = "Review"
        record.tint = .amber
        record.excerptOffset = 2
        #expect(record.excerpt(in: "🙂:Passage") == "Passage")
        let encoded = try JSONEncoder().encode(record)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("Passage"))
        #expect(try JSONDecoder().decode(MessagePinRecord.self, from: encoded) == record)
    }

    @Test func foldedActivityShowsTheLastReadableActionInsteadOfInternalNames() {
        let calls = ["terminal", "read_file", ActiveToolCall.thinkingName, ActiveToolCall.compactionName].map {
            ActiveToolCall(id: $0, name: $0, input: "", context: "build.sh", startedAt: .now, isComplete: true)
        }
        #expect(TurnCurrentStep.lastStep(calls) == "Read build.sh")
        #expect(TurnCurrentStep.lastStep(Array(calls.suffix(2))) == nil)

        func height(_ activity: [ActiveToolCall]) -> CGFloat {
            let row = TurnActivityView(
                activity: activity, runningSince: nil, duration: nil, isAttached: true, isLatest: true,
                backgroundProcesses: SessionBackgroundProcesses())
            return NSHostingView(rootView: row.frame(width: 320).fixedSize(horizontal: false, vertical: true))
                .fittingSize.height
        }
        let single = height([calls[1]])
        #expect(single > 0)
        #expect(abs(height(calls) - single) < 1)
    }

    @Test func pointerOrderUsesFreshValuesAndGatewayIdentity() {
        func row(_ gateway: String?, _ title: String) -> GatewaySidebarSession {
            GatewaySidebarSession(
                gatewayID: gateway,
                session: HermesSession(
                    id: "same", profileID: nil,
                    title: title, preview: "", startedAt: nil, messageCount: 1, source: HermesFeatureIDs.sessionSource))
        }
        let order = [row(nil, "Local").id, row("remote", "Old").id]
        let rows = [row("remote", "Updated"), row(nil, "Local")]
        let held = GatewaySidebarSession.preservingOrder(order, in: rows, limit: 2)
        #expect(held.map(\.id) == order)
        #expect(held.last?.session.title == "Updated")
        #expect(GatewaySidebarSession.preservingOrder(nil, in: rows, limit: 1).first?.id == rows[0].id)
    }

    @Test func pointerOrderNeverHidesNewerSessionsBehindShowMore() {
        let rows = ["new", "a", "b", "c"].map {
            GatewaySidebarSession(
                gatewayID: nil,
                session: HermesSession(
                    id: $0, profileID: nil, title: $0, preview: "", startedAt: nil, messageCount: 1,
                    source: HermesFeatureIDs.sessionSource))
        }
        let held = [rows[1].id, rows[2].id]
        func ids(_ limit: Int) -> [String] {
            GatewaySidebarSession.preservingOrder(held, in: rows, limit: limit).map(\.session.id)
        }
        #expect(ids(2) == ["a", "b", "new"])
        #expect(ids(1) == ["a", "new"])
        #expect(ids(4) == ["a", "b", "new", "c"])
    }

    @Test func streamingEditShiftsOnlyAnUnaffectedTrailingSelection() {
        let change = StreamingPassageChange(old: "🙂x tail", new: "🙂long tail")
        #expect(change.after == NSRange(location: 2, length: 4))
        #expect(change.preserving(NSRange(location: 4, length: 4)) == NSRange(location: 7, length: 4))
        #expect(change.preserving(NSRange(location: 2, length: 1)) == nil)
    }
}
