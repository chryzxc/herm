import AppKit
import Foundation
import SwiftUI
import Testing

@testable import Herm

@MainActor
private final class DocumentNotesFixture: AnyAnnotationCoordinator {
    var appliedHighlights: [AnnotationHighlight] = []
    func mouseUp(in textView: NSTextView, at point: NSPoint) {}
    func open(_ highlight: AnnotationHighlight) {}
}

struct FileAnnotationTests {
    @MainActor
    @Test func documentMarkerLayoutOnlyVisitsTheRequestedBand() {
        let text = ReviewTextView()
        text.frame = CGRect(x: 0, y: 0, width: 600, height: 2000)
        text.textContainer?.containerSize.width = 560
        let line = "A short line for an annotation.\n"
        text.string = String(repeating: line, count: 100)
        let notes = DocumentNotesFixture()
        text.coordinator = notes
        let firstID = UUID()
        notes.appliedHighlights = [
            AnnotationHighlight(id: firstID, range: NSRange(location: 2, length: 5), style: .draft, number: 1),
            AnnotationHighlight(
                id: UUID(), range: NSRange(location: line.utf16.count * 90 + 2, length: 5), style: .draft, number: 2),
        ]
        let band = CGRect(x: 0, y: 0, width: 600, height: 100)
        #expect(text.markers(in: band).map(\.highlight.id) == [firstID])
    }
    @MainActor
    @Test func preparedDocumentPreservesRenderedTableAndQuoteOffsets() throws {
        let source = "## Title\n\n> A quote\n\n| Name | Count |\n| --- | --- |\n| **A** | 3 |\n\nClosing."
        let palette = NativeMarkdownPalette()
        let before = NativeMarkdownAttributedTextBuilder.document(source, palette: palette)
        let input = try #require(PreparedReviewMarkdown.prepare(source))
        let after = NativeMarkdownAttributedTextBuilder.document(input, palette: palette)
        #expect(after.string.string == before.string.string)
        #expect(after.quoteRanges == before.quoteRanges)
    }

    @Test func renderedSelectionsMatchRawMarkdown() {
        let doc = FileAnnotationText("Use **SQLite** for `local` storage, see [docs](https://x.y).\n- Step one")
        #expect(doc.contains("Use SQLite for local storage"))
        #expect(doc.contains("see docs"))
        #expect(doc.contains("x.y).\n- Step one"))
        #expect(!doc.contains("Use Postgres"))
        #expect(!doc.contains("  **  "))
        #expect(FileAnnotationText("Réviser **CAFÉ**").contains("cafe\u{301}"))
    }

    @Test func rangePicksOccurrenceNearestHint() {
        let rendered = "Step one. Later: Step one again."
        #expect(FileAnnotationText.range(of: "Step one", in: rendered, near: nil) == NSRange(location: 0, length: 8))
        #expect(FileAnnotationText.range(of: "Step one", in: rendered, near: 20) == NSRange(location: 17, length: 8))
        #expect(FileAnnotationText.range(of: "missing", in: rendered, near: 0) == nil)
    }

    @MainActor
    @Test func selectionTrimsSurroundingWhitespace() {
        let text = "a\n  No login.\n• Next" as NSString
        let trimmed = AnnotatableDocumentView<EmptyView>.Coordinator.trimmed(NSRange(location: 1, length: 13), in: text)
        #expect(text.substring(with: trimmed) == "No login.")
        #expect(
            AnnotatableDocumentView<EmptyView>.Coordinator.trimmed(NSRange(location: 1, length: 3), in: text).length
                == 0)
    }

    @Test func promptQuotesEachNote() {
        let notes = [
            FileAnnotation(quote: "Use SQLite", note: "Change to Postgres"),
            FileAnnotation(quote: "Old\nbit", note: "Remove this"),
            FileAnnotation(note: "Shorter overall"),
        ]
        let prompt = FileAnnotationText.prompt(path: "/tmp/plan.md", annotations: notes)
        #expect(prompt.hasPrefix("Please revise `/tmp/plan.md` in place"))
        #expect(prompt.contains("1. \"Use SQLite\" → Change to Postgres"))
        #expect(prompt.contains("2. \"Old bit\" → Remove this"))
        #expect(prompt.contains("3. [General] Shorter overall"))
    }

    @Test func messageSourceQuotesItsExcerptAndKeepsAPathFreeKey() {
        let id = UUID()
        let source = AnnotationSource.message(id: id, text: "  First   line here\nsecond line")
        #expect(source.key == "message:\(id.uuidString)")
        #expect(AnnotationSource.file(URL(fileURLWithPath: "/tmp/plan.md")).key == "/tmp/plan.md")
        let prompt = source.prompt([FileAnnotation(quote: "line here", note: "Explain")])
        #expect(prompt.hasPrefix("Here are my notes on this earlier chat message: “First line here”."))
        #expect(prompt.contains("1. \"line here\" → Explain"))
        #expect(FileAnnotationText.excerpt(String(repeating: "a", count: 90), limit: 80).count == 81)
    }

    @Test func lineDiffListsRemovedThenInserted() {
        let diff = FileAnnotationText.lineDiff(old: "a\nb\nc", new: "a\nB\nc\nd")
        #expect(diff == [.init(sign: "-", text: "b"), .init(sign: "+", text: "B"), .init(sign: "+", text: "d")])
        #expect(FileAnnotationText.lineDiff(old: "same", new: "same").isEmpty)
    }

    @MainActor
    @Test func reconcileMarksSentNotesWhoseQuoteVanished() async throws {
        let store = FileManager.default.temporaryDirectory.appendingPathComponent("reviews-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: store) }
        let center = FilePreviewCenter(fileURL: store)
        center.add(FileAnnotation(quote: "Use SQLite", note: "Postgres"), to: "/p.md")
        center.add(FileAnnotation(quote: "Keep me", note: "?"), to: "/p.md")
        center.markSent("/p.md", baseline: "Use **SQLite**. Keep me.")
        center.add(FileAnnotation(quote: "Use SQLite", note: "draft"), to: "/p.md")

        await center.reconcile("/p.md", preview: .text("Use Postgres.", truncated: true))
        #expect(center.review("/p.md").annotations.allSatisfy { !$0.resolved })
        await center.reconcile("/p.md", preview: .text("Use Postgres. Keep me.", truncated: false))

        let notes = center.review("/p.md").annotations
        #expect(notes.map(\.resolved) == [true, false, false])
        #expect(center.review("/p.md").baseline == "Use **SQLite**. Keep me.")
        // Reviews include document contents, not just the positions of annotations.
        center.flushSaves()
        let attributes = try FileManager.default.attributesOfItem(atPath: store.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        #expect(FilePreviewCenter(fileURL: store).review("/p.md") == center.review("/p.md"))
    }

    @Test func privateSnapshotsReplaceOlderModesAndCleanUpFailedWrites() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: folder) }
        let archive = folder.appendingPathComponent("notes.json")
        try PrivateDataFile.write(Data("first".utf8), to: archive)
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: archive.path)
        try PrivateDataFile.write(Data("latest".utf8), to: archive)
        let attributes = try files.attributesOfItem(atPath: archive.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        let invalid = folder.appendingPathComponent("occupied", isDirectory: true)
        try files.createDirectory(at: invalid, withIntermediateDirectories: false)
        #expect(throws: (any Error).self) { try PrivateDataFile.write(Data(), to: invalid) }
        #expect(try files.contentsOfDirectory(atPath: folder.path).sorted() == ["notes.json", "occupied"])
        #expect(try Data(contentsOf: archive) == Data("latest".utf8))
    }

    @MainActor @Test func backgroundSavesRetainTheLastOrderedSnapshot() {
        let store = FileManager.default.temporaryDirectory.appendingPathComponent("reviews-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: store) }
        let center = FilePreviewCenter(fileURL: store)
        var note = FileAnnotation(note: "first")
        center.add(note, to: "/p.md")
        for index in 0..<40 {
            note.note = "edit \(index)"
            center.update(note, in: "/p.md")
        }
        center.markSent("/p.md", baseline: "Last review")
        center.flushSaves()
        #expect(FilePreviewCenter(fileURL: store).review("/p.md") == center.review("/p.md"))
        #expect(center.review("/p.md").annotations.first?.note == "edit 39")
    }
}
