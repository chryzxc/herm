import AppKit
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct MarkdownTablePreparationTests {
    private func descendants(_ view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }

    @Test(arguments: [40, 100]) func hostedForegroundTableMatchesNativeOutput(rows: Int) async throws {
        let token = UUID().uuidString
        let table =
            "| Header \(token) | [head](https://example.invalid/head) | Empty | D | E | F |\n"
            + "|---|---|---|---|---|---|\n"
            + (0..<rows).map { "| row \($0) | [body](https://example.invalid/\($0)) | | d | e | f |" }
            .joined(separator: "\n")
        let key = MarkdownMessageView.renderKey(for: table)
        let host = NSHostingView(rootView: NativeMarkdownDocumentHost(source: table, key: key).frame(width: 600))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 500),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let container = try #require(descendants(host).compactMap { $0 as? NativeMarkdownDocumentContainerView }.first)
        var slices: [Int] = []
        container.onForegroundSlice = { slices.append($0) }
        #expect(container.mountedSectionViews.isEmpty)
        for _ in 0..<500 {
            host.layoutSubtreeIfNeeded()
            if !container.mountedSectionViews.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(slices.count > 1)
        #expect(slices.allSatisfy { $0 > 0 && $0 <= 12 })
        let expected = NativeMarkdownAttributedTextBuilder.table(table, palette: NativeMarkdownPalette())
        let direct = NativeMarkdownTextSectionView()
        direct.update(markdown: table, kind: .table, preparedOutput: expected)
        for width: CGFloat in [600, 420] {
            #expect(abs(container.measuredHeight(forWidth: width) - direct.measuredHeight(forWidth: width)) < 1)
        }
        container.frame = NSRect(x: 0, y: 0, width: 600, height: container.measuredHeight(forWidth: 600))
        container.layoutSubtreeIfNeeded()
        let rendered = try #require(container.mountedSectionViews.compactMap { $0 as? NSTextView }.first)
        #expect(rendered.string == expected.string.string)
        let actualStorage = try #require(rendered.textStorage)
        var actualLinks: [String] = []
        var expectedLinks: [String] = []
        actualStorage.enumerateAttribute(.link, in: NSRange(location: 0, length: actualStorage.length)) { value, _, _ in
            if let value { actualLinks.append(String(describing: value)) }
        }
        expected.string.enumerateAttribute(
            .link, in: NSRange(location: 0, length: expected.string.length)
        ) { value, _, _ in
            if let value { expectedLinks.append(String(describing: value)) }
        }
        #expect(actualLinks == expectedLinks)
        #expect(expectedLinks.count == rows + 1)
    }

    @Test(arguments: [40, 100]) func tableStylingAdvancesInBoundedSteps(rows: Int) async throws {
        let source =
            "| Head | Link | Empty | D | E | F |\n|---|---|---|---|---|---|\n"
            + (0..<rows).map { "| **row \($0)** | [safe](https://example.invalid) | | d | e | f |" }
            .joined(separator: "\n")
        let prepared = try #require(await Task.detached { MarkdownPreparedTable.prepare(source) }.value)
        let styler = NativeMarkdownTableStyler(prepared, palette: NativeMarkdownPalette())
        var steps = 0
        while !styler.isFinished {
            let previous = styler.cursor
            styler.advance()
            #expect(styler.cursor > previous && styler.cursor - previous <= 12)
            steps += 1
        }
        #expect(steps > 1)
        let output = styler.output().string
        #expect(output.string.contains("row 0"))
        #expect(!output.string.hasSuffix("\n"))
        var links = 0
        output.enumerateAttribute(.link, in: NSRange(location: 0, length: output.length)) { value, _, _ in
            if value != nil { links += 1 }
        }
        #expect(links == rows)
    }

    @Test func coldForegroundTablesCommitAfterBoundedSlices() async throws {
        let source =
            "| Header | Link |\n|---|---|\n"
            + (0..<100).map { "| \($0)-\(UUID()) | [link](https://example.invalid) |" }.joined(separator: "\n")
        let document = MarkdownRenderDocumentBuilder.build(
            source: source, key: MarkdownMessageView.renderKey(for: source))
        let container = NativeMarkdownDocumentContainerView()
        var slices: [Int] = []
        container.onForegroundSlice = { slices.append($0) }
        container.apply(document: document)
        #expect(container.mountedSectionViews.isEmpty)
        for _ in 0..<300 where container.measuredHeight(forWidth: 600) == 0 {
            try await Task.sleep(for: .milliseconds(10))
            _ = container.measuredHeight(forWidth: 600)
        }
        #expect(slices.count > 1)
        #expect(slices.allSatisfy { $0 > 0 && $0 <= 12 })
        #expect(container.measuredHeight(forWidth: 600) > 0)
    }

    @Test func hostedReplacementAfterFirstSliceDoesNotPublishStaleTable() async throws {
        let source =
            "| Header |\n|---|\n"
            + (0..<100).map { "| \($0)-\(UUID()) |" }.joined(separator: "\n")
        let replacement = "Successor \(UUID())"
        func content(_ text: String) -> some View {
            NativeMarkdownDocumentHost(source: text, key: MarkdownMessageView.renderKey(for: text))
                .frame(width: 600)
        }
        let host = NSHostingView(rootView: content(source))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 500),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let container = try #require(descendants(host).compactMap { $0 as? NativeMarkdownDocumentContainerView }.first)
        var replaced = false
        var oldTask: Task<Void, Never>?
        container.onForegroundSlice = { _ in
            guard !replaced else { return }
            replaced = true
            oldTask = container.foregroundTask
            host.rootView = content(replacement)
        }
        for _ in 0..<500 {
            host.layoutSubtreeIfNeeded()
            let texts = descendants(host).compactMap { $0 as? NSTextView }
            if replaced && texts.contains(where: { $0.string.contains(replacement) }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(replaced)
        await oldTask?.value
        let texts = descendants(host).compactMap { $0 as? NSTextView }.filter { !$0.isHidden }.map(\.string)
        #expect(texts.contains { $0.contains(replacement) })
        #expect(!texts.contains { $0.contains("Header") })
        let cached = NativeMarkdownAttributedOutputCache.cachedOutput(
            markdown: source, kind: .table, themeRevision: DockThemeRuntime.revision,
            bodySize: DockTypography.size(.conversation), bodyWeight: .regular)
        #expect(cached == nil)
    }

    @Test func coldReplacementCapturesBeforeResetAndPublishesRequestedContext() async throws {
        let controller = ConversationScrollController()
        let container = NativeMarkdownDocumentContainerView()
        container.scrollController = controller
        let original = "Existing prose \(UUID())"
        container.apply(
            document: MarkdownRenderDocumentBuilder.build(
                source: original, key: MarkdownMessageView.renderKey(for: original)))
        let originalHeight = container.measuredHeight(forWidth: 600)
        #expect(originalHeight > 0)
        var capturedHeight: CGFloat?
        controller.willCommitForegroundMarkdown = { capturedHeight = container.measuredHeight(forWidth: 600) }
        let table = "| Head |\n|---|\n" + (0..<100).map { "| \($0)-\(UUID()) |" }.joined(separator: "\n")
        container.apply(
            document: MarkdownRenderDocumentBuilder.build(
                source: table, key: MarkdownMessageView.renderKey(for: table)))
        #expect(capturedHeight == originalHeight)
        let size = DockTypography.size(.conversation) + 3
        container.setBodyStyle(size: size, weight: .medium)
        _ = container.measuredHeight(forWidth: 420)
        let context = try #require(controller.markdownMeasurementContext)
        #expect(context.width == 420)
        #expect(context.bodySize == size)
        #expect(context.bodyWeight == .medium)
        #expect(context.themeRevision == DockThemeRuntime.revision)
        #expect(context.mentionRevision == BotMentions.revision)
        container.reset()
    }

    @Test func resetCancelsColdForegroundTable() async throws {
        let source = "| Header |\n|---|\n" + (0..<200).map { "| \($0)-\(UUID()) |" }.joined(separator: "\n")
        let document = MarkdownRenderDocumentBuilder.build(
            source: source, key: MarkdownMessageView.renderKey(for: source))
        let container = NativeMarkdownDocumentContainerView()
        container.apply(document: document)
        container.reset()
        try await Task.sleep(for: .milliseconds(100))
        #expect(container.mountedSectionViews.isEmpty)
        #expect(container.measuredHeight(forWidth: 600) == 0)
    }

    @Test func completedTableIsReusedByNewHost() async throws {
        let source = "| Header | Link |\n|---|---|\n| \(UUID()) | [link](https://example.invalid) |"
        let document = MarkdownRenderDocumentBuilder.build(
            source: source, key: MarkdownMessageView.renderKey(for: source))
        let first = NativeMarkdownDocumentContainerView()
        first.apply(document: document)
        for _ in 0..<300 where first.measuredHeight(forWidth: 600) == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        let height = first.measuredHeight(forWidth: 600)
        #expect(height > 0)
        let second = NativeMarkdownDocumentContainerView()
        second.apply(document: document)
        #expect(second.foregroundSliceCount == 0)
        #expect(second.measuredHeight(forWidth: 600) == height)
    }

    @Test func restylingUnchangedTextKeepsSelectionAndLink() throws {
        let view = NativeMarkdownTextSectionView()
        let source = "A [link](https://example.invalid) and text"
        view.update(markdown: source, kind: .prose)
        let selection = NSRange(location: 0, length: 1)
        view.setSelectedRange(selection)
        view.update(markdown: source, kind: .prose, bodySize: DockTypography.size(.conversation) + 1)
        #expect(view.selectedRange() == selection)
        let storage = try #require(view.textStorage)
        let range = (storage.string as NSString).range(of: "link")
        #expect(range.location != NSNotFound)
        if range.location != NSNotFound {
            #expect(storage.attribute(.link, at: range.location, effectiveRange: nil) != nil)
        }
    }

    @Test func replacingAnInFlightTableDoesNotInstallStaleContent() async throws {
        let source = "| Header |\n|---|\n" + (0..<200).map { "| \($0)-\(UUID()) |" }.joined(separator: "\n")
        let document = MarkdownRenderDocumentBuilder.build(
            source: source, key: MarkdownMessageView.renderKey(for: source))
        let replacement = "replacement \(UUID())"
        let replacementDocument = MarkdownRenderDocumentBuilder.build(
            source: replacement, key: MarkdownMessageView.renderKey(for: replacement))
        let container = NativeMarkdownDocumentContainerView()
        var replaced = false
        container.onForegroundSlice = { _ in
            guard !replaced else { return }
            replaced = true
            container.apply(document: replacementDocument)
        }
        container.apply(document: document)
        for _ in 0..<300 where !replaced {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(replaced)
        #expect(container.measuredHeight(forWidth: 600) > 0)
        #expect(container.foregroundSliceCount == 1)
    }
}
