import AppKit
import Foundation

struct ConversationPreparedPage {
    let documents: [MarkdownRenderKey: MarkdownRenderDocument]
    let measurements: [NativeMarkdownCompletedHeightCache.Key: NativeMarkdownCompletedHeightCache.Measurement]
    let layouts: [MarkdownRenderKey: NativeMarkdownPreparedLayout]
    var tableOutputs: [NativeMarkdownCompletedHeightCache.Key: NativeMarkdownAttributedTextBuilder.Output] = [:]
}

@MainActor
final class ConversationMarkdownPrefetch {
    private struct Candidate: Sendable {
        let messageID: UUID
        let revision: Int
        let source: String
        let activity: [ActiveToolCall]
    }
    private struct Input: Sendable {
        let messageID: UUID
        let revision: Int
        let source: String
        let key: MarkdownRenderKey
    }
    private struct Identity: Equatable {
        let sessionID: String?
        let range: Range<Int>
        let themeRevision: Int
        let messages: [String]
        let context: NativeMarkdownDocumentContainerView.MeasurementContext?
    }
    private struct WarmJob {
        let input: Input
        let document: MarkdownRenderDocument
        let tables: [Int: MarkdownPreparedTable]
        var index = 0
        var context: NativeMarkdownDocumentContainerView.MeasurementContext?
        var offset: Int?
        var styler: NativeMarkdownTableStyler?
    }
    @MainActor private final class SectionMeasurers {
        lazy var text = NativeMarkdownTextSectionView()
        lazy var code = NativeMarkdownCodeView()
    }
    private enum WarmResult { case finished, waiting, worked, progressed }
    struct ForegroundBudget {
        private static let interval: UInt64 = 8_333_333
        private static let limit: UInt64 = 2_000_000
        private var start: UInt64 = 0
        private var work: UInt64 = 0

        mutating func waitNanoseconds(at now: UInt64) -> UInt64 {
            if now - start >= Self.interval {
                start = now
                work = 0
            }
            return work < Self.limit ? 0 : start + Self.interval - now
        }

        mutating func record(_ elapsed: UInt64) { work += elapsed }
    }

    // All visible chat panes share one main actor and one preparation budget.
    private static var foregroundBudget = ForegroundBudget()
    private var identity: Identity?
    private var task: Task<Void, Never>?
    private weak var activeController: ConversationScrollController?
    private var currentCheck: (@MainActor (UUID, Int) -> Bool)?
    private var warmTask: Task<Void, Never>?
    private(set) var warmWait: Task<Void, Never>?
    private var warmQueue: [WarmJob] = []
    private var generation: UInt64 = 0
    private var inputsByMessage: [UUID: [Input]] = [:]
    private var richMessages = Set<UUID>()
    private var pendingMessages: Set<UUID> = []
    private var requestedMessageIDs: Set<UUID> = []
    private var requestedOrder: [UUID] = []
    private var requestedContext: NativeMarkdownDocumentContainerView.MeasurementContext?
    private var readyCount = 0
    private var readyInput = 0
    private var readySection = 0
    private var requestedDocumentKeys: Set<MarkdownRenderKey> = []
    private var requestedDocuments: [MarkdownRenderKey: MarkdownRenderDocument] = [:]
    private var requestedMeasurements:
        [NativeMarkdownCompletedHeightCache.Key: NativeMarkdownCompletedHeightCache.Measurement] = [:]
    private var requestedLayouts: [MarkdownRenderKey: NativeMarkdownPreparedLayout] = [:]
    private var requestedTableOutputs:
        [NativeMarkdownCompletedHeightCache.Key: NativeMarkdownAttributedTextBuilder.Output] = [:]
    private var readyFrames: [CGRect] = []
    private var readyContinuation: Task<Void, Never>?
    private(set) var preparedPage: ConversationPreparedPage?
    var onProgress: (() -> Void)?
    private(set) var committedDocuments = 0
    private(set) var preparationSlices = 0
    private(set) var maximumPreparationSliceNanoseconds: UInt64 = 0

    /// Prepare the most recent ordinary replies without creating AppKit views.
    /// The document and inline caches are the same ones used by the visible row.
    static func prepareOpening(
        _ messages: [ChatMessage], canContinue: @MainActor () -> Bool
    ) async {
        var bytesLeft = 96 * 1024
        for message in messages.suffix(ConversationMessageWindow.mountSliceLimit).reversed() {
            guard !Task.isCancelled, canContinue() else { return }
            guard message.role == .hermes, !message.isError, message.systemEvent == nil,
                message.kanbanNotice == nil, message.text.utf8.count <= bytesLeft, !message.text.isEmpty
            else { continue }
            bytesLeft -= message.text.utf8.count
            let candidate = Candidate(
                messageID: message.id, revision: message.contentRevision, source: message.text,
                activity: message.activity)
            let source = await Task.detached(priority: .utility) { () -> String? in
                let segments = ChatMediaSegment.prepared(
                    messageID: candidate.messageID, revision: candidate.revision, text: candidate.source,
                    activity: candidate.activity)
                guard segments.count == 1, case .markdown(let text) = segments[0],
                    !RichDocument.mentionsSurface(text), !RichMarkdownPart.isCandidate(text)
                else { return nil }
                return text.trimmingCharacters(in: .newlines)
            }.value
            guard let source, !source.isEmpty else { continue }
            guard !Task.isCancelled, canContinue() else { return }
            let key = MarkdownMessageView.renderKey(for: source)
            guard MarkdownRenderDocumentCache.cached(source: source, key: key) == nil else { continue }
            let worker = Task.detached(priority: .utility) {
                let document = MarkdownRenderDocumentBuilder.build(source: source, key: key)
                return (document, Self.inlineBlocks(document))
            }
            let (document, blocks) = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, canContinue(), key.themeRevision == DockThemeRuntime.revision else { return }
            guard MarkdownRenderDocumentCache.cached(source: source, key: key) == nil else { continue }
            for (text, parsed) in blocks { MarkdownPreparedBlockCache.insert(parsed, for: text) }
            MarkdownRenderDocumentCache.insert(document, prefetched: true)
        }
    }

    nonisolated private static func inlineBlocks(_ document: MarkdownRenderDocument)
        -> [(String, [MarkdownPreparedBlock])]
    {
        var parsed: [(String, [MarkdownPreparedBlock])] = []
        for section in document.sections {
            guard !Task.isCancelled else { return [] }
            switch section.kind {
            case .code, .table: continue
            default:
                parsed.append((section.source, MarkdownRenderDocumentBuilder.preparedBlocks(for: section.source)))
            }
        }
        return parsed
    }

    static func prepareCompletion(
        _ source: String, key: MarkdownRenderKey, controller: ConversationScrollController?,
        mentionRevision: @MainActor () -> Int = { BotMentions.revision },
        onTableSlice: (@MainActor () -> Void)? = nil
    ) async -> MarkdownRenderDocument? {
        let cached = MarkdownRenderDocumentCache.cached(source: source, key: key)
        let worker = Task.detached(priority: .userInitiated) {
            let document = cached ?? MarkdownRenderDocumentBuilder.build(source: source, key: key)
            return (document, Self.prepareTables(document))
        }
        let (document, tables) = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        guard !Task.isCancelled else { return nil }
        if let controller, let context = controller.markdownMeasurementContext,
            context.themeRevision == key.themeRevision
        {
            let measurers = SectionMeasurers()
            func currentStyle() -> Bool {
                Self.styleIsCurrent(context) && mentionRevision() == context.mentionRevision
            }
            func resumePreparation() async -> Bool {
                while !Task.isCancelled {
                    if controller.isUserScrolling || controller.isHostResizing {
                        do { try await Task.sleep(for: .milliseconds(32)) } catch { return false }
                        continue
                    }
                    if DockScrollActivity.remainingInputSettle() > 0 {
                        guard await DockScrollActivity.waitForInputIdle() else { return false }
                        continue
                    }
                    let delay = Self.foregroundBudget.waitNanoseconds(at: DispatchTime.now().uptimeNanoseconds)
                    guard delay > 0 else { return true }
                    do { try await Task.sleep(for: .nanoseconds(delay)) } catch { return false }
                }
                return false
            }
            sections: for (index, section) in document.sections.enumerated() {
                guard await resumePreparation() else { return nil }
                guard controller.markdownMeasurementContext == context, currentStyle() else { break }
                let measurement = NativeMarkdownDocumentContainerView.measurementKey(for: section, context: context)
                if case .table = section.kind,
                    NativeMarkdownAttributedOutputCache.cachedOutput(
                        markdown: section.source, kind: section.kind, themeRevision: context.themeRevision,
                        bodySize: context.bodySize, bodyWeight: context.bodyWeight) == nil,
                    let prepared = tables[index]
                {
                    let styler = Self.performForegroundSlice {
                        NativeMarkdownTableStyler(
                            prepared,
                            palette: NativeMarkdownPalette(bodySize: context.bodySize, bodyWeight: context.bodyWeight))
                    }
                    while !styler.isFinished {
                        guard await resumePreparation() else { return nil }
                        guard controller.markdownMeasurementContext == context, currentStyle() else {
                            break sections
                        }
                        Self.performForegroundSlice { styler.advance() }
                        onTableSlice?()
                        await Task.yield()
                    }
                    guard await resumePreparation() else { return nil }
                    guard controller.markdownMeasurementContext == context, currentStyle() else { break }
                    Self.performForegroundSlice {
                        NativeMarkdownAttributedOutputCache.storeOutput(
                            styler.output(), markdown: section.source, kind: section.kind,
                            themeRevision: context.themeRevision, bodySize: context.bodySize,
                            bodyWeight: context.bodyWeight)
                    }
                }
                if NativeMarkdownCompletedHeightCache.height(for: measurement) != nil { continue }
                guard await resumePreparation() else { return nil }
                guard controller.markdownMeasurementContext == context, currentStyle() else { break }
                let height: CGFloat
                if case .code(let language) = section.kind {
                    let code = Self.performForegroundSlice {
                        let code = measurers.code
                        code.update(code: section.source, language: language, bodySize: context.bodySize)
                        code.beginIncrementalLayout(forWidth: context.width)
                        return code
                    }
                    var offset = 0
                    while offset < code.incrementalTextLength {
                        guard await resumePreparation() else { return nil }
                        guard controller.markdownMeasurementContext == context, currentStyle() else { break sections }
                        offset = Self.performForegroundSlice { code.advanceIncrementalLayout(from: offset) }
                    }
                    guard await resumePreparation() else { return nil }
                    guard controller.markdownMeasurementContext == context, currentStyle() else { break }
                    height = Self.performForegroundSlice { code.finishIncrementalLayout(forWidth: context.width) }
                } else {
                    let text = Self.performForegroundSlice {
                        let text = measurers.text
                        text.update(
                            markdown: section.source, kind: section.kind, bodySize: context.bodySize,
                            bodyWeight: context.bodyWeight)
                        text.beginIncrementalLayout(forWidth: context.width)
                        return text
                    }
                    var offset = 0
                    while offset < text.incrementalTextLength {
                        guard await resumePreparation() else { return nil }
                        guard controller.markdownMeasurementContext == context, currentStyle() else { break sections }
                        offset = Self.performForegroundSlice { text.advanceIncrementalLayout(from: offset) }
                    }
                    guard await resumePreparation() else { return nil }
                    guard controller.markdownMeasurementContext == context, currentStyle() else { break }
                    height = Self.performForegroundSlice {
                        text.finishIncrementalLayout(forWidth: context.width).height
                    }
                }
                NativeMarkdownCompletedHeightCache.store(height, for: measurement)
            }
        }
        while controller?.isUserScrolling == true {
            do { try await Task.sleep(for: .milliseconds(32)) } catch { return nil }
        }
        guard await DockScrollActivity.waitForInputIdle() else { return nil }
        if cached == nil { MarkdownRenderDocumentCache.insert(document, prefetched: true) }
        return document
    }

    private static func performForegroundSlice<T>(_ body: () -> T) -> T {
        let started = DispatchTime.now().uptimeNanoseconds
        defer { foregroundBudget.record(DispatchTime.now().uptimeNanoseconds - started) }
        return body()
    }

    private static func styleIsCurrent(_ context: NativeMarkdownDocumentContainerView.MeasurementContext) -> Bool {
        context.themeRevision == DockThemeRuntime.revision && context.themeID == DockThemeRuntime.current
            && context.mentionRevision == BotMentions.revision
    }

    func cancel() {
        generation &+= 1
        task?.cancel()
        task = nil
        warmTask?.cancel()
        warmTask = nil
        warmWait?.cancel()
        warmWait = nil
        warmQueue.removeAll()
        inputsByMessage.removeAll()
        richMessages.removeAll()
        pendingMessages.removeAll()
        cancelRequest()
        activeController = nil
        currentCheck = nil
        identity = nil
    }

    func update(
        messages: [ChatMessage], range: Range<Int>, sessionID: String?, streamingID: UUID?,
        controller: ConversationScrollController? = nil, indexOffset: Int = 0,
        isCurrent: @escaping @MainActor (UUID, Int) -> Bool
    ) {
        let range = ConversationMessageWindow.visibleRange(range, totalCount: messages.count)
        let page = ConversationMessageWindow.pageSize
        let indices =
            Array(max(0, range.lowerBound - page)..<range.lowerBound)
            + Array(range.upperBound..<min(messages.count, range.upperBound + page))
        var completed: [ChatMessage] = []
        for index in indices {
            let message = messages[index]
            guard message.id != streamingID, message.role == .hermes, !message.isError,
                message.systemEvent == nil, message.kanbanNotice == nil
            else { continue }
            completed.append(message)
        }
        let next = Identity(
            sessionID: sessionID, range: (range.lowerBound + indexOffset)..<(range.upperBound + indexOffset),
            themeRevision: DockThemeRuntime.revision,
            messages: completed.map { "\($0.id):\($0.contentRevision)" },
            context: controller?.markdownMeasurementContext)
        guard identity != next else { return }
        cancel()
        identity = next
        activeController = controller
        currentCheck = isCurrent
        let generation = generation
        let candidates = completed.map {
            Candidate(messageID: $0.id, revision: $0.contentRevision, source: $0.text, activity: $0.activity)
        }
        pendingMessages = Set(candidates.map(\.messageID))
        task = Task.detached(priority: .utility) { [weak self] in
            var segmented: [(Candidate, [String]?)] = []
            for candidate in candidates {
                guard !Task.isCancelled else { return }
                if RichDocument.mentionsSurface(candidate.source) {
                    segmented.append((candidate, nil))
                    continue
                }
                let segments = ChatMediaSegment.prepared(
                    messageID: candidate.messageID, revision: candidate.revision, text: candidate.source,
                    activity: candidate.activity)
                let sources = segments.compactMap { segment -> String? in
                    guard case .markdown(let text) = segment else { return nil }
                    // Preserve indentation and trailing spaces in the native layout key.
                    let source = text.trimmingCharacters(in: .newlines)
                    return source.isEmpty ? nil : source
                }
                segmented.append((candidate, sources))
            }
            let preparedSegments = segmented
            let preparedInputs = await MainActor.run { [weak self] in
                guard let self, self.generation == generation else { return [(Input, MarkdownRenderDocument?)]() }
                var inputs: [(Input, MarkdownRenderDocument?)] = []
                for (candidate, sources) in preparedSegments {
                    defer { self.pendingMessages.remove(candidate.messageID) }
                    guard isCurrent(candidate.messageID, candidate.revision) else { continue }
                    guard let sources else {
                        self.richMessages.insert(candidate.messageID)
                        continue
                    }
                    for source in sources {
                        let key = MarkdownMessageView.renderKey(for: source)
                        let input = Input(
                            messageID: candidate.messageID, revision: candidate.revision, source: source, key: key)
                        self.inputsByMessage[candidate.messageID, default: []].append(input)
                        let document = MarkdownRenderDocumentCache.cached(source: source, key: key)
                        inputs.append((input, document))
                    }
                }
                self.onProgress?()
                return inputs
            }
            var seen: Set<MarkdownRenderKey> = []
            var inputs = preparedInputs.filter { seen.insert($0.0.key).inserted }
            while !inputs.isEmpty {
                guard !Task.isCancelled else { return }
                let candidates = inputs
                let next = await MainActor.run { [weak self] in
                    candidates.indices.min {
                        (self?.priority(candidates[$0].0) ?? Int.max) < (self?.priority(candidates[$1].0) ?? Int.max)
                    } ?? 0
                }
                let (input, cached) = inputs.remove(at: next)
                let parseStarted = DispatchTime.now().uptimeNanoseconds
                let document = cached ?? MarkdownRenderDocumentBuilder.build(source: input.source, key: input.key)
                let blockParseTime = DispatchTime.now().uptimeNanoseconds - parseStarted
                let tables = Self.prepareTables(document)
                let inlineStarted = DispatchTime.now().uptimeNanoseconds
                let parsed = Self.inlineBlocks(document)
                guard !Task.isCancelled else { return }
                let inlineParseTime = DispatchTime.now().uptimeNanoseconds - inlineStarted
                await MainActor.run { [weak self] in
                    guard let self, self.generation == generation, isCurrent(input.messageID, input.revision) else {
                        return
                    }
                    DebugLog.writePerformance(
                        "markdown_prepare block_parse_ms=\(Double(blockParseTime) / 1_000_000) inline_parse_ms=\(Double(inlineParseTime) / 1_000_000) sections=\(document.sections.count)"
                    )
                    for (source, blocks) in parsed { MarkdownPreparedBlockCache.insert(blocks, for: source) }
                    if cached == nil {
                        MarkdownRenderDocumentCache.insert(document, prefetched: true)
                        self.committedDocuments += 1
                    }
                    self.enqueueWarm(
                        input, document: document, tables: tables, controller: controller, isCurrent: isCurrent)
                    self.onProgress?()
                }
            }
            await MainActor.run { [weak self] in
                guard let self, self.generation == generation else { return }
                self.task = nil
                self.onProgress?()
            }
        }
    }

    private func enqueueWarm(
        _ input: Input, document: MarkdownRenderDocument, tables: [Int: MarkdownPreparedTable],
        controller: ConversationScrollController?,
        isCurrent: @escaping @MainActor (UUID, Int) -> Bool
    ) {
        guard let controller else { return }
        warmQueue.append(WarmJob(input: input, document: document, tables: tables))
        guard warmTask == nil else { return }
        let generation = generation
        warmTask = Task { @MainActor [weak self, weak controller] in
            let measurers = SectionMeasurers()
            while !Task.isCancelled {
                guard let controller else { return }
                let workStarted = DispatchTime.now().uptimeNanoseconds
                let delay = Self.foregroundBudget.waitNanoseconds(at: workStarted)
                if delay > 0 {
                    do { try await Task.sleep(for: .nanoseconds(delay)) } catch { return }
                    continue
                }
                let result =
                    self?.warmNext(
                        controller: controller, generation: generation, isCurrent: isCurrent,
                        measurers: measurers) ?? .finished
                let elapsed = DispatchTime.now().uptimeNanoseconds &- workStarted
                if case .worked = result {
                    self?.recordPreparationSlice(elapsed)
                } else if case .progressed = result {
                    self?.recordPreparationSlice(elapsed)
                }
                switch result {
                case .finished:
                    self?.onProgress?()
                    return
                case .waiting:
                    let wait = Task<Void, Never> { try? await Task.sleep(for: .milliseconds(80)) }
                    self?.warmWait = wait
                    await wait.value
                    if self?.generation == generation { self?.warmWait = nil }
                case .worked, .progressed:
                    Self.foregroundBudget.record(elapsed)
                    if case .progressed = result { self?.onProgress?() }
                    await Task.yield()
                }
            }
        }
    }

    private func warmNext(
        controller: ConversationScrollController, generation: UInt64,
        isCurrent: @MainActor (UUID, Int) -> Bool, measurers: SectionMeasurers
    ) -> WarmResult {
        guard self.generation == generation else { return .finished }
        guard !warmQueue.isEmpty else {
            warmTask = nil
            return .finished
        }
        guard !controller.isHostResizing, let clipView = controller.clipView,
            !Self.isDraggingDivider(above: clipView), let window = clipView.window,
            window.isVisible, !window.isMiniaturized, !window.inLiveResize,
            window.occlusionState.contains(.visible) || controller.allowsOccludedPreparationForTesting,
            let context = controller.markdownMeasurementContext,
            Self.styleIsCurrent(context)
        else { return .waiting }
        let requested = warmQueue.indices.filter { isRequested(warmQueue[$0].input) }
            .min { priority(warmQueue[$0].input) < priority(warmQueue[$1].input) }
        guard !controller.isUserScrolling || requested != nil else { return .waiting }
        let next = requested ?? 0
        // Both scratch views are shared, so an interrupted section must restart
        // if a newly requested page takes over the measurer.
        for index in warmQueue.indices where index != next {
            warmQueue[index].offset = nil
            warmQueue[index].styler = nil
        }
        var job = warmQueue.remove(at: next)
        guard isCurrent(job.input.messageID, job.input.revision) else { return .worked }
        if job.context != context {
            job.context = context
            job.index = 0
            job.offset = nil
            job.styler = nil
        }
        guard job.index < job.document.sections.count else { return .worked }
        let section = job.document.sections[job.index]
        let key = NativeMarkdownDocumentContainerView.measurementKey(for: section, context: context)
        if case .table = section.kind {
            var output =
                requestedTableOutputs[key]
                ?? NativeMarkdownAttributedOutputCache.cachedOutput(
                    markdown: section.source, kind: section.kind, themeRevision: context.themeRevision,
                    bodySize: context.bodySize, bodyWeight: context.bodyWeight)
            if output == nil, let prepared = job.tables[job.index] {
                if job.styler == nil {
                    job.styler = NativeMarkdownTableStyler(
                        prepared,
                        palette: NativeMarkdownPalette(bodySize: context.bodySize, bodyWeight: context.bodyWeight))
                }
                job.styler?.advance()
                if job.styler?.isFinished == false {
                    warmQueue.insert(job, at: 0)
                    return .worked
                }
                output = job.styler?.output()
                job.styler = nil
            }
            if let output {
                NativeMarkdownAttributedOutputCache.storeOutput(
                    output, markdown: section.source, kind: section.kind, themeRevision: context.themeRevision,
                    bodySize: context.bodySize, bodyWeight: context.bodyWeight)
                if isRequested(job.input) { requestedTableOutputs[key] = output }
            }
        }
        if job.offset == nil, let measurement = NativeMarkdownCompletedHeightCache.measurement(for: key) {
            if isRequested(job.input) { requestedMeasurements[key] = measurement }
            job.index += 1
        } else if case .code(let language) = section.kind {
            let codeMeasurer = measurers.code
            if job.offset == nil {
                codeMeasurer.update(
                    code: section.source, language: language, bodySize: context.bodySize)
                codeMeasurer.beginIncrementalLayout(forWidth: context.width)
            }
            let offset = codeMeasurer.advanceIncrementalLayout(from: job.offset ?? 0)
            job.offset = offset
            if offset >= codeMeasurer.incrementalTextLength {
                let height = codeMeasurer.finishIncrementalLayout(forWidth: context.width)
                NativeMarkdownCompletedHeightCache.store(height, for: key)
                if isRequested(job.input) {
                    requestedMeasurements[key] = .init(height: height)
                }
                job.index += 1
                job.offset = nil
            }
        } else {
            let textMeasurer = measurers.text
            if job.offset == nil {
                textMeasurer.update(
                    markdown: section.source, kind: section.kind,
                    bodySize: context.bodySize, bodyWeight: context.bodyWeight)
                textMeasurer.beginIncrementalLayout(forWidth: context.width)
            }
            let offset = textMeasurer.advanceIncrementalLayout(from: job.offset ?? 0)
            job.offset = offset
            if offset >= textMeasurer.incrementalTextLength {
                let size = textMeasurer.finishIncrementalLayout(forWidth: context.width)
                NativeMarkdownCompletedHeightCache.store(size.height, for: key)
                if isRequested(job.input) {
                    requestedMeasurements[key] = .init(height: size.height)
                }
                job.index += 1
                job.offset = nil
            }
        }
        if job.index < job.document.sections.count { warmQueue.insert(job, at: 0) }
        return job.index < job.document.sections.count ? .worked : .progressed
    }

    /// Advances only through sections not already retained for this request.
    func readyPrefix(
        messageIDs: [UUID], context: NativeMarkdownDocumentContainerView.MeasurementContext
    ) -> (count: Int, page: ConversationPreparedPage) {
        guard Self.styleIsCurrent(context) else {
            cancelRequest()
            return (0, currentPage())
        }
        if requestedOrder != messageIDs || requestedContext != context {
            cancelRequest()
            requestedOrder = messageIDs
            requestedMessageIDs = Set(messageIDs)
            requestedContext = context
            // This work becomes eligible immediately, even during a scroll gesture.
            warmWait?.cancel()
        }
        requestedDocumentKeys = Set(messageIDs.flatMap { (inputsByMessage[$0] ?? []).map(\.key) })
        if readyContinuation == nil, preparedPage == nil { advanceReadyPrefix(context) }
        return (readyCount, preparedPage ?? currentPage())
    }

    /// Only completed native segments have exact frames. Other parts of the row add height.
    func preparedBodyHeight(for messageID: UUID) -> CGFloat {
        if richMessages.contains(messageID) { return .infinity }
        return (inputsByMessage[messageID] ?? []).reduce(0) { height, input in
            height + (requestedLayouts[input.key]?.frames.last?.maxY ?? 0)
        }
    }

    private func advanceReadyPrefix(_ context: NativeMarkdownDocumentContainerView.MeasurementContext) {
        let started = DispatchTime.now().uptimeNanoseconds
        let delay = Self.foregroundBudget.waitNanoseconds(at: started)
        if delay > 0 {
            continueReadyPrefix(context, after: delay)
            return
        }
        defer { Self.foregroundBudget.record(DispatchTime.now().uptimeNanoseconds - started) }
        var sectionCount = 0
        while readyCount < requestedOrder.count {
            let id = requestedOrder[readyCount]
            if pendingMessages.contains(id) { break }
            let inputs = inputsByMessage[id] ?? []
            while readyInput < inputs.count {
                let input = inputs[readyInput]
                guard
                    let document = requestedDocuments[input.key]
                        ?? MarkdownRenderDocumentCache.cached(source: input.source, key: input.key)
                else {
                    restartIfIdle()
                    return
                }
                requestedDocuments[input.key] = document
                while readySection < document.sections.count {
                    // Cached sections still hash their source and build exact frames.
                    // A rich page must not assemble all of them in a wheel callback.
                    if sectionCount >= 64 || DispatchTime.now().uptimeNanoseconds - started >= 2_000_000 {
                        continueReadyPrefix(context)
                        return
                    }
                    let section = document.sections[readySection]
                    let key = NativeMarkdownDocumentContainerView.measurementKey(for: section, context: context)
                    if case .table = section.kind {
                        guard
                            let output = requestedTableOutputs[key]
                                ?? NativeMarkdownAttributedOutputCache.cachedOutput(
                                    markdown: section.source, kind: section.kind, themeRevision: context.themeRevision,
                                    bodySize: context.bodySize, bodyWeight: context.bodyWeight)
                        else {
                            restartIfIdle()
                            return
                        }
                        requestedTableOutputs[key] = output
                    }
                    guard
                        let measurement = requestedMeasurements[key]
                            ?? NativeMarkdownCompletedHeightCache.measurement(for: key)
                    else {
                        restartIfIdle()
                        return
                    }
                    requestedMeasurements[key] = measurement
                    let spacing =
                        readySection == 0
                        ? 0
                        : NativeMarkdownDocumentContainerView.spacing(
                            after: document.sections[readySection - 1].source, before: section)
                    readyFrames.append(
                        NativeMarkdownPreparedLayout.frame(
                            after: readyFrames.last, width: context.width, height: measurement.height, spacing: spacing)
                    )
                    readySection += 1
                    sectionCount += 1
                }
                requestedLayouts[input.key] = NativeMarkdownPreparedLayout(context: context, frames: readyFrames)
                readyInput += 1
                readySection = 0
                readyFrames.removeAll()
            }
            readyCount += 1
            readyInput = 0
        }
        if readyCount == requestedOrder.count { preparedPage = currentPage() }
    }

    private func continueReadyPrefix(
        _ context: NativeMarkdownDocumentContainerView.MeasurementContext, after delay: UInt64 = 2_000_000
    ) {
        readyContinuation = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .nanoseconds(delay)) } catch { return }
            guard let self else { return }
            readyContinuation = nil
            guard requestedContext == context, Self.styleIsCurrent(context) else { return }
            let previousCount = readyCount
            advanceReadyPrefix(context)
            if readyCount != previousCount { onProgress?() }
        }
    }

    private func currentPage() -> ConversationPreparedPage {
        ConversationPreparedPage(
            documents: requestedDocuments, measurements: requestedMeasurements, layouts: requestedLayouts,
            tableOutputs: requestedTableOutputs)
    }

    func isReady(messageIDs: [UUID], context: NativeMarkdownDocumentContainerView.MeasurementContext) -> Bool {
        readyPrefix(messageIDs: messageIDs, context: context).count == messageIDs.count
    }

    func cancelRequest() {
        readyContinuation?.cancel()
        readyContinuation = nil
        requestedMessageIDs.removeAll()
        requestedOrder.removeAll()
        requestedContext = nil
        readyCount = 0
        readyInput = 0
        readySection = 0
        requestedDocumentKeys.removeAll()
        requestedDocuments.removeAll()
        requestedMeasurements.removeAll()
        requestedLayouts.removeAll()
        requestedTableOutputs.removeAll()
        readyFrames.removeAll()
        preparedPage = nil
    }

    private func isRequested(_ input: Input) -> Bool {
        requestedMessageIDs.contains(input.messageID) || requestedDocumentKeys.contains(input.key)
    }

    private func priority(_ input: Input) -> Int {
        requestedOrder.firstIndex { id in
            id == input.messageID || (inputsByMessage[id] ?? []).contains { $0.key == input.key }
        } ?? Int.max
    }

    private func recordPreparationSlice(_ nanoseconds: UInt64) {
        preparationSlices += 1
        maximumPreparationSliceNanoseconds = max(maximumPreparationSliceNanoseconds, nanoseconds)
    }

    private func restartIfIdle() {
        guard task == nil, warmTask == nil, let controller = activeController, let isCurrent = currentCheck else {
            return
        }
        let inputs = inputsByMessage.values.flatMap { $0 }.filter { isRequested($0) }
            .sorted { priority($0) < priority($1) }
        var seen: Set<MarkdownRenderKey> = []
        let work = inputs.filter { seen.insert($0.key).inserted }.map { input in
            (
                input,
                requestedDocuments[input.key]
                    ?? MarkdownRenderDocumentCache.cached(source: input.source, key: input.key)
            )
        }
        guard !work.isEmpty else { return }
        let generation = generation
        task = Task.detached(priority: .utility) { [weak self, weak controller] in
            for (input, cached) in work {
                guard !Task.isCancelled, let controller else { return }
                let document = cached ?? MarkdownRenderDocumentBuilder.build(source: input.source, key: input.key)
                let tables = Self.prepareTables(document)
                await MainActor.run { [weak self] in
                    guard let self, self.generation == generation, isCurrent(input.messageID, input.revision) else {
                        return
                    }
                    if cached == nil { MarkdownRenderDocumentCache.insert(document, prefetched: true) }
                    self.enqueueWarm(
                        input, document: document, tables: tables, controller: controller, isCurrent: isCurrent)
                }
            }
            await MainActor.run { [weak self] in
                guard let self, self.generation == generation else { return }
                self.task = nil
                self.onProgress?()
            }
        }
    }

    nonisolated private static func prepareTables(_ document: MarkdownRenderDocument) -> [Int: MarkdownPreparedTable] {
        var tables: [Int: MarkdownPreparedTable] = [:]
        for (index, section) in document.sections.enumerated() {
            guard !Task.isCancelled else { break }
            if case .table = section.kind { tables[index] = MarkdownPreparedTable.prepare(section.source) }
        }
        return tables
    }

    private static func isDraggingDivider(above view: NSView) -> Bool {
        var ancestor: NSView? = view
        while let current = ancestor {
            if let split = current as? FractionPreservingSplitView, split.isDraggingDivider { return true }
            ancestor = current.superview
        }
        return false
    }

    deinit {
        task?.cancel()
        warmTask?.cancel()
        warmWait?.cancel()
    }
}
