import AppKit
import Testing

@testable import Herm

@MainActor
struct MarkdownPreparationTests {
    @Test func concurrentPanesShareTheMainActorPreparationBudget() {
        var budget = ConversationMarkdownPrefetch.ForegroundBudget()
        let frameStart: UInt64 = 1_000_000_000
        for pane in 0..<3 {
            #expect(budget.waitNanoseconds(at: frameStart + UInt64(pane) * 700_000) == 0)
            budget.record(700_000)
        }
        let nextPane = frameStart + 2_100_000
        #expect(budget.waitNanoseconds(at: nextPane) == 6_233_333)
        #expect(budget.waitNanoseconds(at: frameStart + 8_333_333) == 0)
    }

    @MainActor @Test func shortParagraphReplyUsesOneTextViewAndKeepsInlineFormatting() throws {
        let source =
            "First **important** paragraph.\n\nRead the [report](https://example.com/report).\n\nFinal `value`."
        let key = MarkdownMessageView.renderKey(for: source)
        let result = MarkdownRenderDocumentBuilder.build(source: source, key: key)
        try #require(result.sections.count == 1)
        let section = try #require(result.sections.first)
        #expect(section.source == source)
        #expect(section.sourceRange == 0..<source.utf8.count)
        let text = NativeMarkdownAttributedTextBuilder.document(section.source, palette: .init()).string
        let report = (text.string as NSString).range(of: "report")
        try #require(report.location != NSNotFound)
        #expect((text.attribute(.link, at: report.location, effectiveRange: nil) as? URL)?.host == "example.com")
        #expect(text.string.contains("Final value."))
        let extended = String(repeating: source + "\n\n", count: 30)
        #expect(MarkdownRenderDocumentBuilder.build(source: extended, key: key).sections.count > 1)
        let fenced = source + "\n\n```swift\nlet x = 1\n```"
        #expect(
            MarkdownRenderDocumentBuilder.build(source: fenced, key: key).sections.contains {
                $0.kind == .code(language: "swift")
            })
    }

    @Test func indentedLinesAfterABlankLineRenderAsCode() throws {
        let source =
            "To activate:\n\n    cd ~/repo\n\n    git switch main\n\nDone.\n\n- item\n\n    item continuation"
        let key = MarkdownMessageView.renderKey(for: source)
        let sections = MarkdownRenderDocumentBuilder.build(source: source, key: key).sections
        let code = sections.filter { $0.kind == .code(language: nil) }
        try #require(code.count == 1)
        #expect(NativeMarkdownCodeView.parsedCode(code[0].source) == ("cd ~/repo\n\ngit switch main", true))
        #expect(sections.contains { $0.source.contains("Done.") && $0.kind == .prose })
        let lazy = MarkdownRenderDocumentBuilder.build(source: "Line one\n    still prose", key: key).sections
        #expect(!lazy.contains { $0.kind == .code(language: nil) })
    }

    @Test func backgroundMarkdownPreparationPreservesInlineSemantics() async {
        let source =
            "# Heading\n\nText **bold**, 👩‍💻 and [web](https://example.invalid) "
            + "and [local](sandbox:/workspace/report%20notes.txt), not [remote](file://other.host/report.txt).\n\n- item\n- second"
        let prepared = await Task.detached {
            MarkdownRenderDocumentBuilder.preparedBlocks(for: source)
        }.value
        MarkdownPreparedBlockCache.insert(prepared, for: source)
        let palette = NativeMarkdownPalette()
        let cached = NativeMarkdownAttributedTextBuilder.document(source, palette: palette).string
        let withoutCache = NativeMarkdownAttributedTextBuilder.document(source + "\n", palette: palette).string
        #expect(cached.string == withoutCache.string)
        for rendered in [cached, withoutCache] {
            var links: Set<String> = []
            rendered.enumerateAttribute(.link, in: NSRange(location: 0, length: rendered.length)) { value, _, _ in
                if let link = value as? URL { links.insert(link.absoluteString) }
            }
            #expect(links == ["https://example.invalid", "file:///workspace/report%20notes.txt"])
        }
    }

    @Test func largeCodePreparationMatchesForegroundHeightAtWrappedWidth() {
        let source = "```swift\n" + String(repeating: "let value = 42 // a complete line\n", count: 6_000) + "```"
        let reference = NativeMarkdownCodeView()
        reference.update(code: source, language: "swift")
        let incremental = NativeMarkdownCodeView()
        incremental.update(code: source, language: "swift")
        incremental.beginIncrementalLayout(forWidth: 200)
        var offset = 0
        var slices = 0
        while offset < incremental.incrementalTextLength {
            offset = incremental.advanceIncrementalLayout(from: offset)
            slices += 1
        }
        let height = incremental.finishIncrementalLayout(forWidth: 200)
        #expect(slices > 1)
        #expect(height == reference.measuredHeight(forWidth: 200))
        #expect(height > reference.measuredHeight(forWidth: 640))
    }

    @Test func incrementalTextLayoutMatchesFullTextKitMeasurement() {
        let source = String(
            repeating: "A **formatted** line with `code`, combining e\u{301}, and emoji 👩‍💻.\n", count: 1_000)
        let reference = NativeMarkdownTextSectionView()
        reference.update(markdown: source, kind: .prose)
        let expected = reference.measuredHeight(forWidth: 320)
        let incremental = NativeMarkdownTextSectionView()
        incremental.update(markdown: source, kind: .prose)
        incremental.beginIncrementalLayout(forWidth: 320)
        var offset = 0
        while offset < incremental.incrementalTextLength {
            offset = incremental.advanceIncrementalLayout(from: offset)
        }
        let measured = incremental.finishIncrementalLayout(forWidth: 320)
        #expect(measured.height == expected)
    }

    @Test func adjacentLargeCodeBecomesReadyWithExactCachedHeight() async throws {
        _ = NSApplication.shared
        NativeMarkdownCompletedHeightCache.removeAll()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 400), styleMask: [.titled],
            backing: .buffered, defer: false)
        let scroll = NSScrollView(frame: window.contentView!.bounds)
        window.contentView?.addSubview(scroll)
        window.orderFrontRegardless()
        let controller = ConversationScrollController()
        controller.allowsOccludedPreparationForTesting = true
        controller.clipView = scroll.contentView
        let context = NativeMarkdownDocumentContainerView.MeasurementContext(
            width: 620, bodySize: DockTypography.size(.conversation), bodyWeight: .regular,
            themeRevision: DockThemeRuntime.revision, mentionRevision: BotMentions.revision,
            themeID: DockThemeRuntime.current)
        controller.markdownMeasurementContext = context
        let source = "```swift\n" + String(repeating: "let value = 42 // complete line\n", count: 6_000) + "```"
        var messages = (0..<24).map { _ in ChatMessage(role: .user, text: "fixture") }
        messages[7] = ChatMessage(role: .hermes, text: source)
        let prefetch = ConversationMarkdownPrefetch()
        defer {
            prefetch.cancel()
            window.orderOut(nil)
        }
        prefetch.update(
            messages: messages, range: 8..<20, sessionID: "large-code", streamingID: nil, controller: controller,
            isCurrent: { _, _ in true })
        let deadline = Date().addingTimeInterval(20)
        while !prefetch.isReady(messageIDs: [messages[7].id], context: context), Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(prefetch.isReady(messageIDs: [messages[7].id], context: context))
        let document = try #require(
            MarkdownRenderDocumentCache.cached(source: source, key: MarkdownMessageView.renderKey(for: source)))
        let section = try #require(document.sections.first)
        let key = NativeMarkdownDocumentContainerView.measurementKey(for: section, context: context)
        let reference = NativeMarkdownCodeView()
        reference.update(code: source, language: "swift")
        #expect(NativeMarkdownCompletedHeightCache.height(for: key) == reference.measuredHeight(forWidth: 620))
        controller.preparedPage = try #require(prefetch.preparedPage)
        NativeMarkdownCompletedHeightCache.removeAll()
        let mounted = NativeMarkdownDocumentContainerView()
        mounted.scrollController = controller
        mounted.apply(document: document)
        #expect(mounted.measuredHeight(forWidth: 620) == reference.measuredHeight(forWidth: 620))
        #expect(mounted.sectionMeasurementCount == 0)
    }

    @Test func adjacentTableRequiresStyledOutputEvenWithCachedHeight() async throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 400), styleMask: [.titled],
            backing: .buffered, defer: false)
        let scroll = NSScrollView(frame: window.contentView!.bounds)
        window.contentView?.addSubview(scroll)
        window.orderFrontRegardless()
        let controller = ConversationScrollController()
        controller.allowsOccludedPreparationForTesting = true
        controller.clipView = scroll.contentView
        let context = NativeMarkdownDocumentContainerView.MeasurementContext(
            width: 620, bodySize: DockTypography.size(.conversation), bodyWeight: .regular,
            themeRevision: DockThemeRuntime.revision, mentionRevision: BotMentions.revision,
            themeID: DockThemeRuntime.current)
        controller.markdownMeasurementContext = context
        let source =
            "| Header | Value |\n|---|---|\n"
            + (0..<100).map { "| \(UUID().uuidString) | row \($0) |" }.joined(separator: "\n")
        let document = MarkdownRenderDocumentBuilder.build(
            source: source, key: MarkdownMessageView.renderKey(for: source))
        let section = try #require(document.sections.first { $0.kind == .table })
        let key = NativeMarkdownDocumentContainerView.measurementKey(for: section, context: context)
        NativeMarkdownCompletedHeightCache.store(100, for: key)
        var messages = (0..<24).map { _ in ChatMessage(role: .user, text: "fixture") }
        messages[7] = ChatMessage(role: .hermes, text: source)
        let prefetch = ConversationMarkdownPrefetch()
        defer {
            prefetch.cancel()
            window.orderOut(nil)
        }
        prefetch.update(
            messages: messages, range: 8..<20, sessionID: "table-height-only", streamingID: nil,
            controller: controller, isCurrent: { _, _ in true })
        #expect(!prefetch.isReady(messageIDs: [messages[7].id], context: context))
        let deadline = Date().addingTimeInterval(20)
        while !prefetch.isReady(messageIDs: [messages[7].id], context: context), Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let page = try #require(prefetch.preparedPage)
        let output = try #require(page.tableOutputs[key])
        #expect(output.string.string.contains("row 99"))
        #expect(prefetch.preparationSlices > 1)
        prefetch.cancelRequest()
        #expect(prefetch.preparedPage == nil)
    }

    @Test func warmHistoryFramesYieldBeforePublishingALargeReply() async throws {
        let source = (0..<160)
            .map { "History paragraph \($0) with **formatted content**." }
            .joined(separator: "\n\n")
        let message = ChatMessage(role: .hermes, text: source)
        let key = MarkdownMessageView.renderKey(for: source)
        let document = MarkdownRenderDocumentBuilder.build(source: source, key: key)
        try #require(document.sections.count > 128)
        let context = NativeMarkdownDocumentContainerView.MeasurementContext(
            width: 622, bodySize: DockTypography.size(.conversation), bodyWeight: .regular,
            themeRevision: DockThemeRuntime.revision, mentionRevision: BotMentions.revision,
            themeID: DockThemeRuntime.current)
        MarkdownRenderDocumentCache.insert(document)
        for section in document.sections {
            NativeMarkdownCompletedHeightCache.store(
                24, for: NativeMarkdownDocumentContainerView.measurementKey(for: section, context: context))
        }

        let prefetch = ConversationMarkdownPrefetch()
        defer { prefetch.cancel() }
        var progress = 0
        prefetch.onProgress = { progress += 1 }
        prefetch.update(
            messages: [message, ChatMessage(role: .user, text: "Current message")],
            range: 1..<2, sessionID: "warm-frames", streamingID: nil, isCurrent: { _, _ in true })
        let deadline = Date().addingTimeInterval(5)
        while progress == 0, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(progress > 0)
        let first = prefetch.readyPrefix(messageIDs: [message.id], context: context)
        #expect(first.count == 0)
        #expect(first.page.layouts[key] == nil)

        // No more wheel callbacks arrive. The scheduled slices must finish the waiting page.
        while prefetch.preparedPage == nil, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        let frames = try #require(prefetch.preparedPage?.layouts[key]?.frames)
        #expect(frames.count == document.sections.count)
        #expect(frames.last?.maxY == CGFloat(32 * frames.count - 8))
    }

    @Test func coldAdjacentTableReadyHeightMatchesFullMeasurement() async throws {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 400), styleMask: [.titled],
            backing: .buffered, defer: false)
        let scroll = NSScrollView(frame: window.contentView!.bounds)
        window.contentView?.addSubview(scroll)
        window.orderFrontRegardless()
        let controller = ConversationScrollController()
        controller.allowsOccludedPreparationForTesting = true
        controller.clipView = scroll.contentView
        let context = NativeMarkdownDocumentContainerView.MeasurementContext(
            width: 620, bodySize: DockTypography.size(.conversation), bodyWeight: .regular,
            themeRevision: DockThemeRuntime.revision, mentionRevision: BotMentions.revision,
            themeID: DockThemeRuntime.current)
        controller.markdownMeasurementContext = context
        let source =
            "| Header | Value |\n|---|---|\n"
            + (0..<100).map { "| \(UUID().uuidString) | row \($0) |" }.joined(separator: "\n")
        let document = MarkdownRenderDocumentBuilder.build(
            source: source, key: MarkdownMessageView.renderKey(for: source))
        let section = try #require(document.sections.first { $0.kind == .table })
        let key = NativeMarkdownDocumentContainerView.measurementKey(for: section, context: context)
        #expect(NativeMarkdownCompletedHeightCache.height(for: key) == nil)
        var messages = (0..<24).map { _ in ChatMessage(role: .user, text: "fixture") }
        messages[7] = ChatMessage(role: .hermes, text: source)
        let prefetch = ConversationMarkdownPrefetch()
        defer {
            prefetch.cancel()
            window.orderOut(nil)
        }
        prefetch.update(
            messages: messages, range: 8..<20, sessionID: "cold-table", streamingID: nil,
            controller: controller, isCurrent: { _, _ in true })
        #expect(!prefetch.isReady(messageIDs: [messages[7].id], context: context))
        let deadline = Date().addingTimeInterval(20)
        while !prefetch.isReady(messageIDs: [messages[7].id], context: context), Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let page = try #require(prefetch.preparedPage)
        _ = try #require(page.tableOutputs[key])
        let height = try #require(page.measurements[key]?.height)
        let reference = NativeMarkdownTextSectionView()
        reference.update(
            markdown: section.source, kind: section.kind, bodySize: context.bodySize, bodyWeight: context.bodyWeight)
        #expect(height == reference.measuredHeight(forWidth: context.width))
    }

    @Test(arguments: [false, true]) func completionSurvivesInvalidation(changeStyle: Bool) async throws {
        let controller = ConversationScrollController()
        let context = NativeMarkdownDocumentContainerView.MeasurementContext(
            width: 620, bodySize: DockTypography.size(.conversation), bodyWeight: .regular,
            themeRevision: DockThemeRuntime.revision, mentionRevision: BotMentions.revision,
            themeID: DockThemeRuntime.current)
        controller.markdownMeasurementContext = context
        let source =
            "| Header | Value |\n|---|---|\n"
            + (0..<100).map { "| \(UUID().uuidString) | @fixture \($0) |" }.joined(separator: "\n")
        let key = MarkdownMessageView.renderKey(for: source)
        var slices = 0
        var revision = context.mentionRevision
        let document = await ConversationMarkdownPrefetch.prepareCompletion(
            source, key: key, controller: controller
        ) {
            revision
        } onTableSlice: {
            slices += 1
            if slices == 1 {
                if changeStyle {
                    revision &+= 1
                } else {
                    controller.markdownMeasurementContext = .init(
                        width: 500, bodySize: context.bodySize, bodyWeight: context.bodyWeight,
                        themeRevision: context.themeRevision, mentionRevision: context.mentionRevision,
                        themeID: context.themeID)
                }
            }
        }
        let section = try #require(document?.sections.first { $0.kind == .table })
        #expect(slices == 1)
        #expect(
            NativeMarkdownAttributedOutputCache.cachedOutput(
                markdown: section.source, kind: section.kind, themeRevision: context.themeRevision,
                bodySize: context.bodySize, bodyWeight: context.bodyWeight) == nil)
        let measurement = NativeMarkdownDocumentContainerView.measurementKey(for: section, context: context)
        #expect(NativeMarkdownCompletedHeightCache.height(for: measurement) == nil)
    }

    @Test func cancellationDuringTableSliceDoesNotPublish() async throws {
        let controller = ConversationScrollController()
        let context = NativeMarkdownDocumentContainerView.MeasurementContext(
            width: 620, bodySize: DockTypography.size(.conversation), bodyWeight: .regular,
            themeRevision: DockThemeRuntime.revision, mentionRevision: BotMentions.revision,
            themeID: DockThemeRuntime.current)
        controller.markdownMeasurementContext = context
        let source =
            "| Header | Value |\n|---|---|\n"
            + (0..<100).map { "| \(UUID().uuidString) | row \($0) |" }.joined(separator: "\n")
        let key = MarkdownMessageView.renderKey(for: source)
        var slices = 0
        let task = Task {
            await ConversationMarkdownPrefetch.prepareCompletion(
                source, key: key, controller: controller,
                onTableSlice: {
                    slices += 1
                    withUnsafeCurrentTask { $0?.cancel() }
                })
        }
        #expect(await task.value?.source == nil)
        #expect(slices == 1)
        let document = MarkdownRenderDocumentBuilder.build(source: source, key: key)
        let section = try #require(document.sections.first { $0.kind == .table })
        #expect(
            NativeMarkdownAttributedOutputCache.cachedOutput(
                markdown: section.source, kind: section.kind, themeRevision: context.themeRevision,
                bodySize: context.bodySize, bodyWeight: context.bodyWeight) == nil)
        let measurement = NativeMarkdownDocumentContainerView.measurementKey(for: section, context: context)
        #expect(NativeMarkdownCompletedHeightCache.height(for: measurement) == nil)
    }

    @Test func completionColdTableHeightMatchesFullMeasurement() async throws {
        let controller = ConversationScrollController()
        let context = NativeMarkdownDocumentContainerView.MeasurementContext(
            width: 620, bodySize: DockTypography.size(.conversation), bodyWeight: .regular,
            themeRevision: DockThemeRuntime.revision, mentionRevision: BotMentions.revision,
            themeID: DockThemeRuntime.current)
        controller.markdownMeasurementContext = context
        let source =
            "| Header | Value |\n|---|---|\n"
            + (0..<100).map { "| \(UUID().uuidString) | row \($0) |" }.joined(separator: "\n")
        let document = try #require(
            await ConversationMarkdownPrefetch.prepareCompletion(
                source, key: MarkdownMessageView.renderKey(for: source), controller: controller))
        let section = try #require(document.sections.first { $0.kind == .table })
        let measurement = NativeMarkdownDocumentContainerView.measurementKey(for: section, context: context)
        let height = try #require(NativeMarkdownCompletedHeightCache.height(for: measurement))
        let reference = NativeMarkdownTextSectionView()
        reference.update(
            markdown: section.source, kind: section.kind, bodySize: context.bodySize, bodyWeight: context.bodyWeight)
        #expect(height == reference.measuredHeight(forWidth: context.width))
    }

    @Test func completedCodeHeightIsCachedForEachWidth() {
        NativeMarkdownCompletedHeightCache.removeAll()
        let source = "```swift\nlet value = \(UUID().uuidString)\n```"
        let key = MarkdownMessageView.renderKey(for: source)
        let container = NativeMarkdownDocumentContainerView()
        container.apply(document: MarkdownRenderDocumentBuilder.build(source: source, key: key))
        let wideHeight = container.measuredHeight(forWidth: 640)
        let narrowHeight = container.measuredHeight(forWidth: 320)
        #expect(narrowHeight > wideHeight)

        let count = container.sectionMeasurementCount
        #expect(container.measuredHeight(forWidth: 640) == wideHeight)
        #expect(container.measuredHeight(forWidth: 320) == narrowHeight)
        #expect(container.sectionMeasurementCount == count)
    }
    @Test func idleMeasurementPopulatesTheExactCompletedHeightCache() throws {
        NativeMarkdownCompletedHeightCache.removeAll()
        let source = "Warm **section** \(UUID())"
        let key = MarkdownMessageView.renderKey(for: source)
        let document = MarkdownRenderDocumentBuilder.build(source: source, key: key)
        let section = try #require(document.sections.first)
        let context = NativeMarkdownDocumentContainerView.MeasurementContext(
            width: 620, bodySize: DockTypography.size(.conversation), bodyWeight: .regular,
            themeRevision: DockThemeRuntime.revision, mentionRevision: BotMentions.revision,
            themeID: DockThemeRuntime.current)
        NativeMarkdownDocumentContainerView.warmHeight(
            for: section, context: context, textMeasurer: NativeMarkdownTextSectionView(),
            codeMeasurer: NativeMarkdownCodeView())
        let container = NativeMarkdownDocumentContainerView()
        container.apply(document: document)
        #expect(container.measuredHeight(forWidth: context.width) > 0)
        #expect(container.sectionMeasurementCount == 0)
    }

    @Test func requestedMeasurementProgressesDuringScrollingAndCancelsWithItsOwner() async throws {
        _ = NSApplication.shared
        NativeMarkdownCompletedHeightCache.removeAll()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 400), styleMask: [.titled],
            backing: .buffered, defer: false)
        let scroll = NSScrollView(frame: window.contentView!.bounds)
        window.contentView?.addSubview(scroll)
        window.orderFrontRegardless()
        let controller = ConversationScrollController()
        controller.allowsOccludedPreparationForTesting = true
        controller.clipView = scroll.contentView
        controller.markdownMeasurementContext = .init(
            width: 620, bodySize: DockTypography.size(.conversation), bodyWeight: .regular,
            themeRevision: DockThemeRuntime.revision, mentionRevision: BotMentions.revision,
            themeID: DockThemeRuntime.current)
        controller.userScrollDidMove()
        let messages = (0..<24).map { ChatMessage(role: .hermes, text: "Unique \(UUID()) message \($0)") }
        let prefetch = ConversationMarkdownPrefetch()
        defer {
            prefetch.cancel()
            window.orderOut(nil)
        }
        prefetch.update(
            messages: messages, range: 8..<20, sessionID: "idle-warm", streamingID: nil, controller: controller,
            isCurrent: { _, _ in true })
        let deadline = Date().addingTimeInterval(5)
        while (prefetch.committedDocuments < 12 || prefetch.warmWait == nil) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(prefetch.committedDocuments == 12)
        #expect(NativeMarkdownCompletedHeightCache.misses == 0)
        let context = try #require(controller.markdownMeasurementContext)
        let requestedID = messages[7].id
        let speculativeWait = try #require(prefetch.warmWait)
        #expect(!prefetch.isReady(messageIDs: [requestedID], context: context))
        #expect(speculativeWait.isCancelled)
        while !prefetch.isReady(messageIDs: [requestedID], context: context) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(prefetch.isReady(messageIDs: [requestedID], context: context))
        #expect(controller.isUserScrolling)
        prefetch.cancelRequest()
        let missesWhileScrolling = NativeMarkdownCompletedHeightCache.misses
        try await Task.sleep(for: .milliseconds(100))
        #expect(NativeMarkdownCompletedHeightCache.misses == missesWhileScrolling)
        controller.userScrollDidSettle()
        while NativeMarkdownCompletedHeightCache.misses == missesWhileScrolling && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(NativeMarkdownCompletedHeightCache.misses > missesWhileScrolling)
        prefetch.cancel()
        let misses = NativeMarkdownCompletedHeightCache.misses
        try await Task.sleep(for: .milliseconds(100))
        #expect(NativeMarkdownCompletedHeightCache.misses == misses)
    }

    @Test func duplicateRequestedPageSurvivesMeasurementCacheEvictionWhileScrolling() async throws {
        _ = NSApplication.shared
        NativeMarkdownCompletedHeightCache.removeAll()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 400), styleMask: [.titled],
            backing: .buffered, defer: false)
        let scroll = NSScrollView(frame: window.contentView!.bounds)
        window.contentView?.addSubview(scroll)
        window.orderFrontRegardless()
        let controller = ConversationScrollController()
        controller.clipView = scroll.contentView
        controller.allowsOccludedPreparationForTesting = true
        let context = NativeMarkdownDocumentContainerView.MeasurementContext(
            width: 620, bodySize: DockTypography.size(.conversation), bodyWeight: .regular,
            themeRevision: DockThemeRuntime.revision, mentionRevision: BotMentions.revision,
            themeID: DockThemeRuntime.current)
        controller.markdownMeasurementContext = context
        controller.userScrollDidMove()
        let text = "# \(UUID())\n\n" + (0..<30).map { "Paragraph \($0) **text**.\n\n" }.joined()
        var messages = (0..<24).map { _ in ChatMessage(role: .user, text: "fixture") }
        messages[7] = ChatMessage(role: .hermes, text: text)
        messages[20] = ChatMessage(role: .hermes, text: text)
        let prefetch = ConversationMarkdownPrefetch()
        defer {
            prefetch.cancel()
            window.orderOut(nil)
        }
        prefetch.update(
            messages: messages, range: 8..<20, sessionID: "duplicate", streamingID: nil,
            controller: controller, isCurrent: { _, _ in true })
        let deadline = Date().addingTimeInterval(10)
        while !prefetch.isReady(messageIDs: [messages[20].id], context: context), Date() < deadline {
            NativeMarkdownCompletedHeightCache.removeAll()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(prefetch.isReady(messageIDs: [messages[20].id], context: context))
        #expect(controller.isUserScrolling)
        #expect(prefetch.preparationSlices > 0)
        #expect(prefetch.maximumPreparationSliceNanoseconds > 0)
    }

    @Test func completedRemountReusesHeightsButStreamingNeverSharesMeasurements() {
        NativeMarkdownCompletedHeightCache.removeAll()
        let key = MarkdownRenderKey(messageID: UUID(), contentRevision: 1, themeRevision: DockThemeRuntime.revision)
        let source =
            "# Measurement \(UUID())\n\n" + String(repeating: "A **paragraph** with inline `code`.\n\n", count: 30)
        let document = MarkdownRenderDocumentBuilder.build(source: source, key: key)
        let cold = NativeMarkdownDocumentContainerView()
        cold.apply(document: document)
        let height = cold.measuredHeight(forWidth: 620)
        #expect(cold.sectionMeasurementCount > 0)
        let warm = NativeMarkdownDocumentContainerView()
        warm.apply(document: document)
        #expect(warm.measuredHeight(forWidth: 620) == height)
        #expect(warm.sectionMeasurementCount == 0)
        #expect(NativeMarkdownCompletedHeightCache.hits >= document.sections.count)
        _ = warm.measuredHeight(forWidth: 300)
        #expect(warm.sectionMeasurementCount > 0)
        let hits = NativeMarkdownCompletedHeightCache.hits
        let streaming = NativeMarkdownDocumentContainerView()
        streaming.applyStreaming(sections: document.sections, source: source)
        #expect(streaming.measuredHeight(forWidth: 620) == height)
        #expect(streaming.sectionMeasurementCount > 0)
        #expect(NativeMarkdownCompletedHeightCache.hits == hits)
    }

    @Test func streamingTailReusesPrefixGeometryAndRemeasuresAtNewWidth() throws {
        let source = "# Heading\n\nFirst paragraph.\n\nLast paragraph."
        let key = MarkdownMessageView.renderKey(for: source)
        let first = MarkdownRenderDocumentBuilder.build(source: source, key: key)
        let finalSource = source + String(repeating: " more text", count: 40)
        let last = MarkdownRenderDocumentBuilder.build(source: finalSource, key: key)
        try #require(first.sections.count > 1 && first.sections.count == last.sections.count)
        let streaming = NativeMarkdownDocumentContainerView()
        streaming.applyStreaming(sections: first.sections, source: source)
        _ = streaming.measuredHeight(forWidth: 400)
        streaming.applyStreaming(sections: last.sections, source: finalSource, retained: first.sections.count - 1)
        let fresh = NativeMarkdownDocumentContainerView()
        fresh.applyStreaming(sections: last.sections, source: finalSource)
        for width: CGFloat in [400, 220] {
            #expect(streaming.measuredHeight(forWidth: width) == fresh.measuredHeight(forWidth: width))
        }
    }

    @Test func shortMutableStreamingTailBypassesBothCompletedCaches() {
        NativeMarkdownCompletedHeightCache.removeAll()
        let source = "Short mutable tail \(UUID())"
        let key = MarkdownMessageView.renderKey(for: source)
        let container = NativeMarkdownDocumentContainerView()
        let host = NativeMarkdownDocumentHost.Coordinator()
        host.update(container, source: source, key: key, sections: nil, cacheResult: false)
        let height = container.measuredHeight(forWidth: 400)
        #expect(MarkdownRenderDocumentCache.cached(source: source, key: key) == nil)
        #expect(NativeMarkdownCompletedHeightCache.hits == 0)
        #expect(NativeMarkdownCompletedHeightCache.misses == 0)
        host.update(container, source: source, key: key, sections: nil, cacheResult: true)
        #expect(container.measuredHeight(forWidth: 400) == height)
        #expect(MarkdownRenderDocumentCache.cached(source: source, key: key) != nil)
    }

    @Test func allMeasurementInputsParticipateInCacheIdentity() {
        NativeMarkdownCompletedHeightCache.removeAll()
        func key(
            source: String = "Text", kind: MarkdownRenderSectionKind = .prose, width: CGFloat = 620,
            size: CGFloat = 14, weight: CGFloat = 0, theme: Int = 1, mentions: Int = 1
        ) -> NativeMarkdownCompletedHeightCache.Key {
            .init(
                source: source, kind: kind, width: width, bodySize: size, bodyWeight: weight,
                themeRevision: theme, mentionRevision: mentions, themeID: DockThemeRuntime.current)
        }
        NativeMarkdownCompletedHeightCache.store(40, for: key())
        #expect(NativeMarkdownCompletedHeightCache.height(for: key()) == 40)
        for changed in [
            key(source: "Other"), key(kind: .quote), key(width: 620.25), key(size: 15),
            key(weight: 0.5), key(theme: 2), key(mentions: 2),
        ] {
            #expect(NativeMarkdownCompletedHeightCache.height(for: changed) == nil)
        }
    }

    nonisolated private static func parseOnWorker(source: String, key: MarkdownRenderKey) -> (
        MarkdownRenderDocument, Bool
    ) {
        (MarkdownRenderDocumentBuilder.build(source: source, key: key), Thread.isMainThread)
    }

    @Test func sectionParserRunsOutsideTheMainActorAndPreservesExactSource() async {
        let source = "# Header\n\n| a | b |\n| - | - |\n| x | y |\n\n```swift\nlet n = 1\n```\n"
        let key = MarkdownRenderKey(messageID: UUID(), contentRevision: 1, themeRevision: 1)
        let (document, wasMainThread) = await Task.detached {
            Self.parseOnWorker(source: source, key: key)
        }.value
        #expect(!wasMainThread)
        #expect(document.source == source)
        #expect(document.sections.map(\.source).joined() == source)
        #expect(document.sections.contains { $0.kind == .table })
    }

    @Test func prefetchDiscardsCancelledAndObsoleteContent() async throws {
        let messages = (0..<30).map { ChatMessage(role: .hermes, text: "# Prefetch \(UUID())\n\nBody \($0)") }
        let prefetch = ConversationMarkdownPrefetch()
        prefetch.update(
            messages: messages, range: 10..<22, sessionID: "one", streamingID: nil, isCurrent: { _, _ in true })
        prefetch.cancel()
        try await Task.sleep(for: .milliseconds(80))
        #expect(prefetch.committedDocuments == 0)
        prefetch.update(
            messages: messages, range: 10..<22, sessionID: "two", streamingID: nil, isCurrent: { _, _ in false })
        try await Task.sleep(for: .milliseconds(80))
        #expect(prefetch.committedDocuments == 0)
        prefetch.cancel()
    }

    @Test func prefetchCoversBothAdjacentPagesWithoutPreparingMountedRows() async throws {
        let pageSize = ConversationMessageWindow.pageSize
        let mounted = pageSize..<(pageSize + ConversationMessageWindow.initialLimit)
        let messages = (0..<(mounted.upperBound + pageSize)).map {
            ChatMessage(role: .hermes, text: "\n    Adjacent \(UUID())\n\nBody \($0)  \n")
        }
        let prefetch = ConversationMarkdownPrefetch()
        defer { prefetch.cancel() }
        prefetch.update(
            messages: messages, range: mounted, sessionID: "adjacent", streamingID: nil,
            isCurrent: { _, _ in true })
        let deadline = Date().addingTimeInterval(5)
        while prefetch.committedDocuments < 2 * pageSize && Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(prefetch.committedDocuments == 2 * pageSize)
        for index in messages.indices {
            let text = messages[index].text.trimmingCharacters(in: .newlines)
            let cached = MarkdownRenderDocumentCache.cached(source: text, key: MarkdownMessageView.renderKey(for: text))
            #expect((cached != nil) == !mounted.contains(index))
        }
    }
}

extension MarkdownPreparationTests {
    @Test func bodyStyleChangesRetainContentWhenTheHostKeyDoesNotChange() {
        let key = MarkdownRenderKey(messageID: UUID(), contentRevision: 1, themeRevision: DockThemeRuntime.revision)
        let source = String(repeating: "A wrapping paragraph that must survive font changes. ", count: 20)
        let container = NativeMarkdownDocumentContainerView()
        let host = NativeMarkdownDocumentHost.Coordinator()
        host.update(container, source: source, key: key, sections: nil)
        let original = container.measuredHeight(forWidth: 400)
        container.setBodyStyle(size: 20, weight: .semibold)
        host.update(container, source: source, key: key, sections: nil)
        #expect(container.measuredHeight(forWidth: 400) > original)
    }
}
