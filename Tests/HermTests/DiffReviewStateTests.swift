import AppKit
import Testing

@testable import Herm

@MainActor
struct DiffReviewStateTests {
    private let document = DiffDocument(path: "main.swift", patch: "@@ -1 +1 @@\n-old\n+new")

    @Test func diffBlameRejectsMismatchedSourceText() {
        let commit = RepositoryBlameCommit(
            hash: "123", author: "Author", authoredAt: nil, summary: "Change", isUncommitted: false)
        let source = RepositoryBlameDocument(
            path: "main.swift",
            lines: [
                RepositoryBlameLine(lineNumber: 1, text: "different", commit: commit)
            ])
        let mapped = DiffBlame.map(document: document, old: source, new: source)
        #expect(mapped.old.isEmpty)
        #expect(mapped.new.isEmpty)
    }

    @Test func diffBlameDefaultsOffAndUnsupportedIsHonest() {
        let state = DiffReviewState()
        #expect(!state.showsBlame)
        state.toggleBlame(loader: nil)
        #expect(state.showsBlame)
        #expect(state.blame.reason != nil)
        state.toggleBlame(loader: nil)
        #expect(!state.showsBlame)
        #expect(state.blame.reason == nil)
    }

    @Test func quickDiffWithoutANoteActionOmitsTheRevisionNoteMenuItem() throws {
        let canvas = DiffCanvasContainer(frame: NSRect(x: 0, y: 0, width: 330, height: 200))
        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        for hasNotes in [true, false] {
            canvas.update(
                document, split: false, wraps: true, wordDiffs: true, findRequest: 0,
                reveal: nil, viewport: nil, onNote: hasNotes ? { _ in } : nil, onComment: nil)
            canvas.layoutSubtreeIfNeeded()
            let stack = try #require(canvas.subviews.first as? NSStackView)
            let scroll = try #require(stack.arrangedSubviews.first as? NSScrollView)
            let text = try #require(scroll.documentView as? NSTextView)
            let menu = try #require(text.menu(for: event))
            #expect(menu.items.contains { $0.title == "Add revision note" } == hasNotes)
        }
    }

    @Test func gutterCommentsKeepOldAndNewLineAnchorsAndDisableWithTheAction() throws {
        let canvas = DiffCanvasContainer(frame: NSRect(x: 0, y: 0, width: 1000, height: 400))
        let document = DiffDocument(path: "file.swift", patch: "@@ -4,2 +7,2 @@\n-old\n+new\n context")
        for split in [false, true] {
            var comments: [DiffLine] = []
            canvas.update(
                document, split: split, wraps: false, wordDiffs: false, findRequest: 0,
                reveal: nil, viewport: nil, onNote: { _ in }, onComment: { comments.append($0) })
            canvas.layoutSubtreeIfNeeded()
            let stack = try #require(canvas.subviews.first as? NSStackView)
            for case let scroll as NSScrollView in stack.arrangedSubviews {
                let ruler = try #require(scroll.verticalRulerView)
                let image = NSImage(size: NSSize(width: 100, height: 400))
                image.lockFocus()
                ruler.drawHashMarksAndLabels(in: ruler.bounds)
                image.unlockFocus()
                let buttons = ruler.subviews.compactMap { $0 as? NSButton }
                #expect(!buttons.isEmpty)
                for button in buttons { button.performClick(nil) }
            }
            #expect(comments.contains { $0.oldLine == 4 && $0.newLine == nil })
            #expect(comments.contains { $0.newLine == 7 && $0.oldLine == nil })
            #expect(!comments.contains { $0.oldLine == nil && $0.newLine == nil })
            canvas.update(
                document, split: split, wraps: false, wordDiffs: false, findRequest: 0,
                reveal: nil, viewport: nil, onNote: { _ in }, onComment: nil)
            for case let scroll as NSScrollView in stack.arrangedSubviews {
                let ruler = try #require(scroll.verticalRulerView)
                let image = NSImage(size: NSSize(width: 100, height: 400))
                image.lockFocus()
                ruler.drawHashMarksAndLabels(in: ruler.bounds)
                image.unlockFocus()
                #expect(ruler.subviews.compactMap { $0 as? NSButton }.isEmpty)
            }
        }
    }

    @Test func blameGutterUsesOnlyRenderedSideEntries() throws {
        let canvas = DiffCanvasContainer(frame: NSRect(x: 0, y: 0, width: 1000, height: 400))
        let commit = RepositoryBlameCommit(
            hash: "abc", author: "Author", authoredAt: nil, summary: "test", isUncommitted: false)
        let entry = RepositoryBlameLine(lineNumber: 1, text: "old", commit: commit)
        func widths(_ blame: DiffBlame, split: Bool) throws -> [CGFloat] {
            canvas.update(
                document, split: split, wraps: false, wordDiffs: false, findRequest: 0,
                reveal: nil, viewport: nil, blame: blame, onNote: nil, onComment: nil)
            canvas.layoutSubtreeIfNeeded()
            let stack = try #require(canvas.subviews.first as? NSStackView)
            return try stack.arrangedSubviews.map {
                try #require(($0 as? NSScrollView)?.verticalRulerView).ruleThickness
            }
        }
        let empty = try widths(DiffBlame(), split: true)
        let old = try widths(DiffBlame(old: [1: entry]), split: true)
        #expect(old[0] == empty[0] + 128)
        #expect(old[1] == empty[1])
        let unifiedEmpty = try widths(DiffBlame(), split: false)
        let mismatched = try widths(DiffBlame(new: [1: entry]), split: false)
        #expect(unifiedEmpty == mismatched)
    }

    @Test func blameColumnShowsAuthorDateAndAccessibleDetails() throws {
        let canvas = DiffCanvasContainer(frame: NSRect(x: 0, y: 0, width: 800, height: 300))
        let window = NSWindow(contentRect: canvas.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = canvas
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let commit = RepositoryBlameCommit(
            hash: "abc123", author: "Example Author", authoredAt: Date(timeIntervalSince1970: 1_600_000_000),
            summary: "A change", isUncommitted: false)
        let entry = RepositoryBlameLine(lineNumber: 1, text: "old", commit: commit)
        canvas.update(
            document, split: false, wraps: false, wordDiffs: false, findRequest: 0,
            reveal: nil, viewport: nil, blame: DiffBlame(old: [1: entry]), onNote: nil, onComment: nil)
        canvas.layoutSubtreeIfNeeded()
        let stack = try #require(canvas.subviews.first as? NSStackView)
        let scroll = try #require(stack.arrangedSubviews.first as? NSScrollView)
        let ruler = try #require(scroll.verticalRulerView)
        let image = NSImage(size: NSSize(width: 300, height: 300))
        image.lockFocus()
        ruler.drawHashMarksAndLabels(in: ruler.bounds)
        image.unlockFocus()
        let labels = (ruler.accessibilityChildren() ?? []).compactMap {
            ($0 as? NSAccessibilityElement)?.accessibilityLabel()
        }
        #expect(labels.contains { $0.contains("Example Author") && $0.contains("abc123") && $0.contains("A change") })
        let text = try #require(scroll.documentView as? NSTextView)
        let range = (text.string as NSString).range(of: "old")
        text.setSelectedRange(range)
        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let menu = try #require(text.menu(for: event))
        let item = try #require(menu.items.first { $0.title == "Copy blame details" })
        _ = NSApp.sendAction(try #require(item.action), to: item.target, from: item)
        #expect(NSPasteboard.general.string(forType: .string)?.contains("abc123") == true)
    }

    @Test func blameColumnToggleRestoresWidthAndCommentTargets() throws {
        let canvas = DiffCanvasContainer(frame: NSRect(x: 0, y: 0, width: 1000, height: 400))
        let commit = RepositoryBlameCommit(
            hash: "abc", author: "A", authoredAt: nil, summary: "S", isUncommitted: false)
        let entry = RepositoryBlameLine(lineNumber: 1, text: "old", commit: commit)
        func width(_ blame: DiffBlame) throws -> CGFloat {
            canvas.update(
                document, split: false, wraps: true, wordDiffs: false, findRequest: 0,
                reveal: nil, viewport: nil, blame: blame, onNote: nil, onComment: { _ in })
            canvas.layoutSubtreeIfNeeded()
            let stack = try #require(canvas.subviews.first as? NSStackView)
            return try #require((stack.arrangedSubviews.first as? NSScrollView)?.verticalRulerView).ruleThickness
        }
        let off = try width(DiffBlame())
        #expect(try width(DiffBlame(old: [1: entry])) == off + 128)
        #expect(try width(DiffBlame()) == off)
    }

    @Test func splitRulerUsesLessSpaceThanUnifiedRuler() throws {
        let canvas = DiffCanvasContainer(frame: NSRect(x: 0, y: 0, width: 1000, height: 400))
        func width(split: Bool) throws -> CGFloat {
            canvas.update(
                document, split: split, wraps: false, wordDiffs: false, findRequest: 0,
                reveal: nil, viewport: nil, onNote: nil, onComment: { _ in })
            canvas.layoutSubtreeIfNeeded()
            let stack = try #require(canvas.subviews.first as? NSStackView)
            let scroll = try #require(stack.arrangedSubviews.first as? NSScrollView)
            return try #require(scroll.verticalRulerView).ruleThickness
        }
        let unified = try width(split: false)
        let split = try width(split: true)
        #expect(split < unified)
    }

    @Test func commentingGutterStartsAtTheSourceEdgeAfterWindowLayout() async throws {
        let canvas = DiffCanvasContainer(frame: NSRect(x: 0, y: 0, width: 352, height: 200))
        let window = NSWindow(contentRect: canvas.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = canvas
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        canvas.update(
            DiffDocument(path: "file.swift", patch: "@@ -1 +1 @@\n-old\n+" + String(repeating: "source ", count: 60)),
            split: false, wraps: false, wordDiffs: false, findRequest: 0,
            reveal: nil, viewport: nil, onNote: { _ in }, onComment: { _ in })
        for _ in 0..<4 {
            canvas.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
        let stack = try #require(canvas.subviews.first as? NSStackView)
        let scroll = try #require(stack.arrangedSubviews.first as? NSScrollView)
        #expect(scroll.contentView.bounds.minX == -scroll.contentView.contentInsets.left)
    }

    @Test func wrappedTextResizesWithTheCanvasButNotOnRepeatedLayout() throws {
        let canvas = DiffCanvasContainer(frame: NSRect(x: 0, y: 0, width: 700, height: 400))
        canvas.update(
            DiffDocument(path: "wrap.swift", patch: "@@ -1 +1 @@\n-old\n+" + String(repeating: "source ", count: 100)),
            split: false, wraps: true, wordDiffs: false, findRequest: 0,
            reveal: nil, viewport: nil, onNote: nil, onComment: nil)
        canvas.layoutSubtreeIfNeeded()
        let stack = try #require(canvas.subviews.first as? NSStackView)
        let scroll = try #require(stack.arrangedSubviews.first as? NSScrollView)
        let text = try #require(scroll.documentView as? NSTextView)
        let wide = text.frame.width
        canvas.needsLayout = true
        canvas.layoutSubtreeIfNeeded()
        #expect(text.frame.width == wide)
        canvas.setFrameSize(NSSize(width: 400, height: 400))
        canvas.layoutSubtreeIfNeeded()
        #expect(text.frame.width < wide)
        #expect(text.frame.width == max(100, DiffCanvasContainer.wrappedTextWidth(in: scroll)))
        // Legacy scrollers (as on CI) reserve their own track; wrapped text must still fit beside the ruler.
        scroll.scrollerStyle = .legacy
        canvas.setFrameSize(NSSize(width: 420, height: 400))
        canvas.layoutSubtreeIfNeeded()
        #expect(text.frame.width == max(100, DiffCanvasContainer.wrappedTextWidth(in: scroll)))
    }

    @Test func longDiffStartsAtLeftEdge() throws {
        let canvas = DiffCanvasContainer(frame: NSRect(x: 0, y: 0, width: 700, height: 400))
        let document = DiffDocument(
            path: "long.swift", patch: "@@ -1 +1 @@\n-old\n+" + String(repeating: "source ", count: 100))
        for split in [false, true] {
            canvas.update(
                document, split: split, wraps: false, wordDiffs: false, findRequest: 0,
                reveal: nil, viewport: nil, onNote: { _ in }, onComment: nil)
            canvas.layoutSubtreeIfNeeded()
            let stack = try #require(canvas.subviews.first as? NSStackView)
            for case let scroll as NSScrollView in stack.arrangedSubviews {
                #expect(scroll.contentView.bounds.minX == -scroll.contentView.contentInsets.left)
            }
        }
    }

    @Test func wrappedLongLinesFitThePaneAfterResizing() throws {
        let canvas = DiffCanvasContainer(frame: NSRect(x: 0, y: 0, width: 1000, height: 400))
        let longLine = String(repeating: "longIdentifier", count: 60)
        let document = DiffDocument(path: "long.swift", patch: "@@ -1 +1 @@\n-" + longLine + "\n+" + longLine)
        for split in [false, true] {
            canvas.update(
                document, split: split, wraps: true, wordDiffs: false, findRequest: 0,
                reveal: nil, viewport: nil, onNote: { _ in }, onComment: nil)
            for width in [1000.0, 352.0, 800.0] {
                canvas.setFrameSize(NSSize(width: width, height: 400))
                canvas.layoutSubtreeIfNeeded()
                let stack = try #require(canvas.subviews.first as? NSStackView)
                for case let scroll as NSScrollView in stack.arrangedSubviews {
                    let text = try #require(scroll.documentView as? NSTextView)
                    let container = try #require(text.textContainer)
                    let layout = try #require(text.layoutManager)
                    layout.ensureLayout(for: container)
                    #expect(!scroll.hasHorizontalScroller)
                    #expect(!text.isHorizontallyResizable)
                    #expect(
                        abs(container.containerSize.width - (text.frame.width - 2 * text.textContainerInset.width)) < 1)
                    #expect(text.frame.width <= scroll.contentSize.width + 1)
                    #expect(layout.usedRect(for: container).height > CGFloat(document.lines.count) * 21)
                    #expect(text.string.contains(longLine))
                }
            }
        }
    }

    @Test func scrollingEitherSplitPaneMovesBothWithoutChangingFocus() throws {
        let canvas = DiffCanvasContainer(frame: NSRect(x: 0, y: 0, width: 1000, height: 200))
        let window = NSWindow(contentRect: canvas.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = canvas
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let lines = (1...100).map { " line \($0)" }.joined(separator: "\n")
        let longLine = String(repeating: "long word ", count: 80)
        let document = DiffDocument(path: "file.swift", patch: "@@ -1,101 +1,101 @@\n-old\n+\(longLine)\n" + lines)
        let viewport = DiffViewportState()
        canvas.update(
            document, split: true, wraps: true, wordDiffs: false, findRequest: 0,
            reveal: nil, viewport: viewport, onNote: nil, onComment: nil)
        canvas.layoutSubtreeIfNeeded()
        let stack = try #require(canvas.subviews.first as? NSStackView)
        let scrolls = stack.arrangedSubviews.compactMap { $0 as? NSScrollView }
        try #require(scrolls.count == 2)
        let leftText = try #require(scrolls[0].documentView as? NSTextView)
        let rowPositions = try scrolls.map { scroll in
            let text = try #require(scroll.documentView as? NSTextView)
            let manager = try #require(text.layoutManager)
            let offset = (text.string as NSString).range(of: "line 1").location
            try #require(offset != NSNotFound)
            return manager.lineFragmentRect(
                forGlyphAt: manager.glyphIndexForCharacter(at: offset), effectiveRange: nil
            ).minY
        }
        #expect(rowPositions[0] == rowPositions[1])
        #expect(scrolls.map(\.hasVerticalScroller) == [true, true])
        #expect(window.makeFirstResponder(leftText))
        let clips = scrolls.map(\.contentView)
        let horizontalOffsets = clips.map { $0.bounds.minX }
        // Exercise both native viewport paths while keyboard focus stays on the left.
        for (index, y) in [120.0, 240.0].enumerated() {
            let clip = clips[index]
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
            #expect(abs(clips[0].bounds.minY - y) < 0.5)
            #expect(abs(clips[0].bounds.minY - clips[1].bounds.minY) < 0.5)
            #expect(window.firstResponder === leftText)
        }
        #expect(clips.map { $0.bounds.minX } == horizontalOffsets)
        #expect(viewport.origins.map(\.y) == clips.map { $0.bounds.minY })
    }

    @Test func largeWrappedSplitKeepsMatchingRowsAlignedAcrossRapidResizes() async throws {
        let patch = (0..<180).flatMap { row in
            [
                "-let old\(row) = source.value",
                "+let new\(row) = service.makeValue(context: request.context, fallback: source.value, validate: true)",
                " let shared\(row) = source.identifier",
            ]
        }.joined(separator: "\n")
        let document = DiffDocument(path: "example.swift", patch: "@@ -1,360 +1,360 @@\n" + patch)
        #expect(!document.isTruncated)
        let canvas = DiffCanvasContainer(frame: NSRect(x: 0, y: 0, width: 1040, height: 600))
        canvas.update(
            document, split: true, wraps: true, wordDiffs: false, findRequest: 0,
            reveal: nil, viewport: nil, onNote: nil, onComment: nil)
        canvas.layoutSubtreeIfNeeded()
        let stack = try #require(canvas.subviews.first as? NSStackView)
        let scrolls = try stack.arrangedSubviews.map { try #require($0 as? NSScrollView) }
        let texts = try scrolls.map { try #require($0.documentView as? NSTextView) }
        func matchingRows() throws -> [CGFloat] {
            try texts.map { text in
                let manager = try #require(text.layoutManager)
                let offset = (text.string as NSString).range(of: "let shared0").location
                return manager.lineFragmentRect(
                    forGlyphAt: manager.glyphIndexForCharacter(at: offset), effectiveRange: nil
                ).minY
            }
        }
        func awaitAlignedWidth() async throws {
            for _ in 0..<100 {
                canvas.layoutSubtreeIfNeeded()
                let widths = scrolls.map { max(100, DiffCanvasContainer.wrappedTextWidth(in: $0)) }
                let positions = try matchingRows()
                let resized = zip(texts, widths).allSatisfy { text, width in
                    text.textContainer?.containerSize.width == width - 2 * text.textContainerInset.width
                }
                if resized, positions[0] == positions[1] { return }
                try await Task.sleep(for: .milliseconds(5))
            }
            Issue.record("The latest split width did not align both columns")
        }
        try await awaitAlignedWidth()
        let initial = try matchingRows()
        for width in [960.0, 880.0, 800.0, 720.0] {
            canvas.setFrameSize(NSSize(width: width, height: 600))
            canvas.layoutSubtreeIfNeeded()
            let positions = try matchingRows()
            #expect(positions[0] == positions[1])
        }
        try await awaitAlignedWidth()
        let resized = try matchingRows()
        #expect(resized[0] > initial[0])
    }

    @Test func largeWrappedUnifiedDiffAppliesTheLatestWidthAndKeepsSelection() async throws {
        let lines = (0..<650).map {
            "+let entry\($0) = request.validatedPayload(for: response.identifier)"
        }.joined(separator: "\n")
        let document = DiffDocument(path: "example.swift", patch: "@@ -0,0 +1,650 @@\n" + lines)
        #expect(!document.isTruncated)
        let canvas = DiffCanvasContainer(frame: NSRect(x: 0, y: 0, width: 660, height: 600))
        canvas.update(
            document, split: false, wraps: true, wordDiffs: false, findRequest: 0,
            reveal: nil, viewport: nil, onNote: nil, onComment: nil)
        canvas.layoutSubtreeIfNeeded()
        let stack = try #require(canvas.subviews.first as? NSStackView)
        let scroll = try #require(stack.arrangedSubviews.first as? NSScrollView)
        let text = try #require(scroll.documentView as? NSTextView)
        let container = try #require(text.textContainer)

        func awaitWidth() async throws {
            for _ in 0..<150 {
                canvas.layoutSubtreeIfNeeded()
                let width = max(100, DiffCanvasContainer.wrappedTextWidth(in: scroll))
                if text.frame.height > 600, text.frame.width == width,
                    container.containerSize.width == width - 2 * text.textContainerInset.width
                {
                    return
                }
                try await Task.sleep(for: .milliseconds(5))
            }
            Issue.record("The latest unified width did not apply")
        }
        try await awaitWidth()
        let wideSize = text.frame.size
        let measuredWidth = container.containerSize.width
        let selection = (text.string as NSString).range(of: "entry400")
        text.setSelectedRange(selection)
        for width in [600.0, 540.0, 460.0, 380.0] {
            canvas.setFrameSize(NSSize(width: width, height: 600))
            canvas.layoutSubtreeIfNeeded()
        }
        #expect(container.containerSize.width == measuredWidth)
        try await awaitWidth()
        #expect(text.frame.width < wideSize.width && text.frame.height > wideSize.height)
        #expect(text.selectedRange() == selection)
        let manager = try #require(text.layoutManager)
        manager.ensureLayout(for: container)
        #expect(text.frame.height >= manager.usedRect(for: container).maxY + 2 * text.textContainerInset.height)
    }

    @Test func oneSidedSplitDiffUsesOneFullWidthPane() throws {
        let canvas = DiffCanvasContainer(frame: NSRect(x: 0, y: 0, width: 1000, height: 400))
        for patch in ["@@ -0,0 +1 @@\n+added", "@@ -1 +0,0 @@\n-deleted"] {
            canvas.update(
                DiffDocument(path: "file.swift", patch: patch), split: true, wraps: true,
                wordDiffs: false, findRequest: 0, reveal: nil, viewport: nil, onNote: { _ in }, onComment: nil)
            canvas.layoutSubtreeIfNeeded()
            let stack = try #require(canvas.subviews.first as? NSStackView)
            #expect(stack.arrangedSubviews.count == 1)
            let scroll = try #require(stack.arrangedSubviews.first as? NSScrollView)
            #expect(scroll.frame.width > 900)
            let text = try #require(scroll.documentView as? NSTextView)
            #expect(text.string.contains(patch.contains("+added") ? "added" : "deleted"))
        }
    }

    @Test func cachedDocumentsKeepOriginalAndExpandedSourcesSeparate() {
        let state = DiffReviewState()
        let original = state.document(path: "file.swift", patch: "@@ -2 +2 @@\n-old\n+new")
        let expanded = state.document(path: "file.swift", patch: "@@ -1,2 +1,2 @@\n before\n-old\n+new")
        #expect(original.identity != expanded.identity)
        #expect(state.document(path: "file.swift", patch: original.patch) == original)
        #expect(state.document(path: "file.swift", patch: expanded.patch) == expanded)
        let other = state.document(path: "other.swift", patch: original.patch)
        #expect(other.path == "other.swift")
        #expect(other.identity != original.identity)
        let changed = state.document(path: "file.swift", patch: "@@ -2 +2 @@\n-old\n+changed")
        #expect(changed.identity != original.identity)
    }

    @Test func aHunkWithoutSourceLinesCannotCreateAnAnchor() {
        let state = DiffReviewState()
        state.beginNote(
            selection: DiffSelection(lines: []), documentID: document.identity,
            path: document.path, comparison: nil)
        #expect(state.pendingNote == nil)
        #expect(state.contextError != nil)
    }

    @Test func refreshedComparisonKeepsThePendingNotesOriginalAnchor() throws {
        let state = DiffReviewState()
        let original = DiffComparisonIdentity(repository: "/fixture", revision: String(repeating: "a", count: 40))
        let changed = DiffComparisonIdentity(repository: "/fixture", revision: String(repeating: "b", count: 40))
        let identity = original.documentID(document)
        state.revisionNotes.register(path: document.path, identity: identity)
        state.beginNote(
            selection: DiffSelection(lines: Array(document.lines.suffix(1))),
            documentID: identity, path: document.path, comparison: original)
        state.note = "Handle empty input"
        state.revisionNotes.register(path: document.path, identity: changed.documentID(document))
        #expect(state.saveNote())
        let saved = try #require(state.notes.first)
        #expect(saved.documentID == identity)
        #expect(saved.comparison == original)
        #expect(saved.selection.excerpt == "new")
        #expect(state.revisionNotes.isStale(saved))
        #expect(state.pendingNote == nil)
    }

    @Test func cancelledEditLeavesTheOriginalNoteUntouched() throws {
        let state = DiffReviewState()
        let note = RevisionNote(
            documentID: document.identity, path: document.path,
            selection: DiffSelection(lines: document.lines), text: "Original")
        state.notes = [note]
        state.editNote(note)
        state.note = "Uncommitted edit"
        state.cancelNote()
        #expect(state.notes.first?.id == note.id)
        #expect(state.notes.first?.text == "Original")
        #expect(state.pendingNote == nil)
    }

    @Test func concurrentRemovalKeepsEditedTextWithoutRecreatingTheNote() {
        let state = DiffReviewState()
        let note = RevisionNote(
            documentID: document.identity, path: document.path,
            selection: DiffSelection(lines: document.lines), text: "Original")
        state.notes = [note]
        state.editNote(note)
        state.note = "Keep this edited text"
        state.notes = []
        #expect(!state.saveNote())
        #expect(state.notes.isEmpty)
        #expect(state.note == "Keep this edited text")
        #expect(state.pendingNote?.id == note.id)
        #expect(state.noteError != nil)
    }

    @Test func oversizeUnicodeNoteStaysEditableUntilCorrected() {
        let state = DiffReviewState()
        state.beginNote(
            selection: DiffSelection(lines: document.lines), documentID: document.identity,
            path: document.path, comparison: nil)
        state.note = String(repeating: "🙂", count: 5000)
        #expect(!state.saveNote())
        #expect(state.notes.isEmpty)
        #expect(state.pendingNote != nil)
        #expect(state.noteError != nil)
        state.note = "Shortened note"
        #expect(state.noteError == nil)
        #expect(state.saveNote())
        #expect(state.notes.first?.text == "Shortened note")
    }

    @Test func fullTrayStillAllowsEditingAnExistingNote() throws {
        let state = DiffReviewState()
        state.notes = (0..<100).map { index in
            RevisionNote(
                documentID: document.identity, path: document.path,
                selection: DiffSelection(lines: document.lines), text: "Note \(index)")
        }
        state.beginNote(
            selection: DiffSelection(lines: document.lines), documentID: document.identity,
            path: document.path, comparison: nil)
        state.note = "New note retained for later"
        #expect(!state.saveNote())
        #expect(state.pendingNote != nil)
        #expect(state.notes.count == 100)
        state.editNote(try #require(state.notes.first))
        state.note = "Corrected existing note"
        #expect(state.saveNote())
        #expect(state.notes.count == 100)
        #expect(state.notes.first?.text == "Corrected existing note")
    }

    @Test func mixedUnifiedSelectionUsesTheWholeRangeOnItsAnchorSide() {
        let patch = "@@ -10,3 +10,2 @@\n-a\n-b\n-c\n+x\n+y"
        let selection = DiffSelection(lines: DiffDocument(path: "file", patch: patch).lines)
        let note = RevisionNote(documentID: "captured", path: "file", selection: selection, text: "Review this")
        #expect(note.locationLabel == "file:10–12 · old")
        #expect(note.context(currentIdentity: "captured").body.contains("old lines 10–12"))
    }

    @Test func unchangedPatchRebindsActionsWithoutLosingSelection() throws {
        _ = NSApplication.shared
        let canvas = DiffCanvasContainer(frame: NSRect(x: 0, y: 0, width: 700, height: 400))
        var callbacks: [String] = []
        var commented = false
        canvas.update(
            document, split: false, wraps: false, wordDiffs: false, findRequest: 0,
            reveal: nil, viewport: nil, onNote: { _ in callbacks.append("old revision") }, onComment: nil)
        func textView(in view: NSView) -> NSTextView? {
            if let text = view as? NSTextView { return text }
            return view.subviews.lazy.compactMap { textView(in: $0) }.first
        }
        let text = try #require(textView(in: canvas))
        let selection = (text.string as NSString).range(of: "new")
        #expect(selection.location != NSNotFound)
        text.setSelectedRange(selection)
        let ruler = try #require(text.enclosingScrollView?.verticalRulerView)
        let initialWidth = ruler.ruleThickness
        ruler.needsDisplay = false
        canvas.update(
            document, split: false, wraps: false, wordDiffs: false, findRequest: 0,
            reveal: nil, viewport: nil, onNote: nil, onComment: nil)
        #expect(!ruler.needsDisplay)
        canvas.update(
            document, split: false, wraps: false, wordDiffs: false, findRequest: 0,
            reveal: nil, viewport: nil, onNote: { _ in callbacks.append("new revision") },
            onComment: { _ in commented = true })
        // AppKit may have consumed the redraw during the scroll adjustment.
        #expect(ruler.ruleThickness == initialWidth + 24)
        #expect(textView(in: canvas) === text)
        #expect(text.selectedRange() == selection)
        let event = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: .zero,
                modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1,
                pressure: 0))
        let menu = try #require(text.menu(for: event))
        let note = try #require(menu.items.first { $0.title == "Add revision note" })
        #expect(NSApp.sendAction(try #require(note.action), to: note.target, from: note))
        #expect(callbacks == ["new revision"])
        let comment = try #require(menu.items.first { $0.title == "Comment on GitHub…" })
        #expect(NSApp.sendAction(try #require(comment.action), to: comment.target, from: comment))
        #expect(commented)
        canvas.update(
            document, split: false, wraps: false, wordDiffs: false, findRequest: 0,
            reveal: nil, viewport: nil, onNote: { _ in }, onComment: nil)
        #expect(textView(in: canvas) === text)
        #expect(try #require(text.menu(for: event)).items.allSatisfy { $0.title != "Comment on GitHub…" })
    }
}
