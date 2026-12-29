import AppKit
import Combine
import Foundation
import SwiftUI

/// Reusable conversation-only presentation primitives. They render DockModel
/// state but deliberately do not own transport, session, or input state.
struct ThinkingDots: View {
    var body: some View {
        DockLayerMotion(kind: .thinkingRelay, color: .dockAccent)
            .frame(width: 26, height: 6)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct AgentAvatar: View {
    let identity: String
    let statusColor: Color

    var body: some View {
        ZStack {
            Circle()
                .fill(statusColor.opacity(0.12))
                .overlay {
                    DockIcon(.user)
                        .dockFont(.metadata, weight: .medium)
                        .foregroundStyle(statusColor)
                }
                .overlay {
                    Circle().stroke(Color.dockBorder, lineWidth: 0.5)
                }
            Circle()
                .fill(statusColor)
                .frame(width: 6, height: 6)
                .overlay(Circle().stroke(Color.dockCanvas, lineWidth: 1))
                .offset(x: 8, y: -8)
        }
        .accessibilityLabel("Agent avatar")
    }
}

struct MessageBubbleShape: Shape {
    let isUser: Bool

    func path(in rect: CGRect) -> Path {
        let b: CGFloat = 18
        let s: CGFloat = 6
        let br = isUser ? s : b
        let bl = isUser ? b : s
        return Path { p in
            p.move(to: CGPoint(x: rect.minX + b, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX - b, y: rect.minY))
            p.addArc(
                center: CGPoint(x: rect.maxX - b, y: rect.minY + b), radius: b, startAngle: .degrees(-90),
                endAngle: .degrees(0), clockwise: false)
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - br))
            p.addArc(
                center: CGPoint(x: rect.maxX - br, y: rect.maxY - br), radius: br, startAngle: .degrees(0),
                endAngle: .degrees(90), clockwise: false)
            p.addLine(to: CGPoint(x: rect.minX + bl, y: rect.maxY))
            p.addArc(
                center: CGPoint(x: rect.minX + bl, y: rect.maxY - bl), radius: bl, startAngle: .degrees(90),
                endAngle: .degrees(180), clockwise: false)
            p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + b))
            p.addArc(
                center: CGPoint(x: rect.minX + b, y: rect.minY + b), radius: b, startAngle: .degrees(180),
                endAngle: .degrees(270), clockwise: false)
            p.closeSubpath()
        }
    }
}

/// Long live replies combine their chunks in one persistent section host.
/// Completed assistant replies use that section renderer at every length.
enum StreamingMarkdownRendererPolicy {
    static let nativeThresholdBytes = 8_192

    static func usesNativeRenderer(for markdown: String) -> Bool {
        markdown.utf8.count >= nativeThresholdBytes
    }
}

@MainActor
struct NativeMarkdownMessageView: NSViewRepresentable, Equatable {
    @Environment(\.dockWorkspaceScale) private var workspaceScale
    let markdown: String
    let themeRevision: Int
    /// Hug the widest laid-out line instead of filling the proposed width, so a
    /// short message in a bubble doesn't stretch to the bubble's max width.
    var hugsContent = false

    init(
        markdown: String,
        themeRevision: Int = DockThemeRuntime.revision,
        hugsContent: Bool = false
    ) {
        self.markdown = markdown
        self.themeRevision = themeRevision
        self.hugsContent = hugsContent
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.markdown == rhs.markdown && lhs.themeRevision == rhs.themeRevision
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NativeMarkdownTextSectionView {
        let view = NativeMarkdownTextSectionView()
        view.markdownOpenURL = context.environment.markdownOpenURL
        view.update(
            markdown: markdown, kind: .prose, bodySize: DockTypography.size(.conversation, scale: workspaceScale))
        return view
    }

    func updateNSView(_ nsView: NativeMarkdownTextSectionView, context: Context) {
        nsView.markdownOpenURL = context.environment.markdownOpenURL
        nsView.update(
            markdown: markdown, kind: .prose, bodySize: DockTypography.size(.conversation, scale: workspaceScale))
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: NativeMarkdownTextSectionView,
        context: Context
    ) -> CGSize? {
        let width: CGFloat
        if let proposed = proposal.width, proposed.isFinite, proposed > 1 {
            width = proposed
        } else if nsView.bounds.width > 1 {
            width = nsView.bounds.width
        } else {
            width = NativeMarkdownDocumentSizing.fallbackWidth
        }
        guard hugsContent else { return CGSize(width: width, height: nsView.measuredHeight(forWidth: width)) }
        // Measure height at the hugged width: SwiftUI lays the view out at the width
        // returned here, so a taller wrap at that width must be counted or it spills out of the bubble.
        let hugged = min(width, nsView.usedWidth(forWidth: width))
        return CGSize(width: hugged, height: nsView.measuredHeight(forWidth: hugged))
    }

    @MainActor
    final class Coordinator {
        static func attributedString(for markdown: String) -> NSAttributedString {
            NativeMarkdownAttributedTextBuilder.document(markdown, palette: NativeMarkdownPalette()).string
        }

        static func attributedString(for chunks: [StreamingPresentationChunk]) -> NSAttributedString {
            let result = NSMutableAttributedString()
            for (index, chunk) in chunks.enumerated() {
                if index > 0 { result.append(NSAttributedString(string: "\n")) }
                result.append(attributedString(for: source(for: chunk)))
            }
            return result
        }

        private static func source(for chunk: StreamingPresentationChunk) -> String {
            switch chunk.context {
            case .markdown, .paragraph, .list, .quote, .table, .inline:
                return chunk.text
            case .fencedCode(let marker, let length, let language):
                let fence = String(repeating: String(marker), count: length)
                return "\(fence)\(language.map { $0.isEmpty ? "" : "\($0)" } ?? "")\n\(chunk.text)\n\(fence)"
            }
        }

    }
}

final class NativeMarkdownTextView: NSTextView {
    var markdownOpenURL = OpenURLAction {
        ExternalOpen.open($0)
        return .handled
    }
    init() {
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        let layout = NSLayoutManager()
        let storage = NSTextStorage()
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        super.init(frame: .zero, textContainer: container)
        isEditable = false
        isSelectable = true
        isRichText = true
        drawsBackground = false
        isVerticallyResizable = false
        isHorizontallyResizable = false
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textContainerInset = NSSize(width: 0, height: 0)
        // SwiftUI owns the frame; TextKit sizing probes must not resize it.
        textContainer?.widthTracksTextView = false
        textContainer?.lineFragmentPadding = 0
        allowsUndo = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticTextCompletionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func clicked(onLink link: Any, at charIndex: Int) {
        guard let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:)) else { return }
        MainActor.assumeIsolated { markdownOpenURL(url) }
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addMarkdownLinkCursorRects()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        installMarkdownCursorTracking()
    }

    override func mouseMoved(with event: NSEvent) {
        // NSTextView's own handling sets an I-beam, so it only runs when the
        // text (not a neighbouring button) is what the mouse is over.
        // Mid-scroll moves only chase text sliding under a still pointer;
        // the claim below re-hit-tests the whole window.
        guard !DockScrollActivity.isScrolling(in: window, at: event.timestamp), claimsMarkdownCursor(for: event)
        else { return }
        super.mouseMoved(with: event)
        markdownCursor(for: event).set()
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        DockPointerCursor.textExited(self)
    }

    override var intrinsicContentSize: NSSize {
        guard bounds.width > 1 else { return NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }
        guard let textContainer, let layoutManager else { return NSSize(width: NSView.noIntrinsicMetric, height: 0) }
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        return NSSize(width: NSView.noIntrinsicMetric, height: ceil(used.height))
    }

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(frame.width - newSize.width) > 0.5
        super.setFrameSize(newSize)
        if newSize.width > 1 {
            textContainer?.size = NSSize(width: newSize.width, height: .greatestFiniteMagnitude)
        }
        if widthChanged {
            // TextKit must recompute wrapping after a transcript resize, but an
            // ordinary scroll/layout pass must not continuously invalidate the
            // intrinsic height.
            invalidateIntrinsicContentSize()
        }
    }
}

/// Content bounds from the restored SwiftUI transcript. This has one purpose:
/// determine whether the reader is at the real tail so streaming never steals
/// their position while they browse older messages.
struct ConversationContentBounds: Equatable {
    var topMinY: CGFloat
    var bottomMaxY: CGFloat
}

struct ConversationContentBoundsPreferenceKey: PreferenceKey {
    static let defaultValue = ConversationContentBounds(topMinY: 0, bottomMaxY: 0)

    static func reduce(value: inout ConversationContentBounds, nextValue: () -> ConversationContentBounds) {
        value = nextValue()
    }
}

/// Viewport geometry in top-origin document coordinates, matching the SwiftUI
/// "conversation-document" coordinate space used by row frames.
struct ConversationScrollGeometry: Equatable {
    var visibleTop: CGFloat
    var visibleHeight: CGFloat
    var documentHeight: CGFloat

    var distanceToBottom: CGFloat { max(0, documentHeight - visibleTop - visibleHeight) }

    /// A frame resize can occur without a bounds notification. Compare native
    /// origins so the next gesture is not discarded merely because sizes differ.
    func userScrollDelta(from previous: Self, isFlipped: Bool) -> CGFloat {
        let rawDelta = visibleTop - previous.visibleTop
        guard rawDelta != 0 else { return 0 }
        guard documentHeight != previous.documentHeight || visibleHeight != previous.visibleHeight else {
            return rawDelta
        }
        let previousOrigin =
            isFlipped
            ? previous.visibleTop : previous.documentHeight - previous.visibleHeight - previous.visibleTop
        let newMaximum = max(0, documentHeight - visibleHeight)
        let clampedOrigin = min(max(0, previousOrigin), newMaximum)
        let stationaryTop = isFlipped ? clampedOrigin : documentHeight - visibleHeight - clampedOrigin
        let delta = visibleTop - stationaryTop
        return abs(delta) < 0.5 ? 0 : delta
    }
}

private struct ConversationScrollControllerKey: EnvironmentKey {
    static let defaultValue: ConversationScrollController? = nil
}

extension EnvironmentValues {
    var conversationScrollController: ConversationScrollController? {
        get { self[ConversationScrollControllerKey.self] }
        set { self[ConversationScrollControllerKey.self] = newValue }
    }
}

/// Direct, non-publishing access to the transcript's native clip view. Used
/// to hold the reader's position while history pages mount above them, in
/// the same layout pass, instead of a SwiftUI state round trip (a visible
/// jump followed by a correction).
@MainActor
final class ConversationScrollController {
    weak var clipView: NSClipView? { didSet { applyConcealment() } }
    weak var resizeObserver: ConversationScrollEventObserver.Coordinator?
    var isHostResizing: Bool { resizeObserver?.hostResizing ?? false }
    /// Hides the transcript while a restored position lands, so the reader
    /// sees one frame already in place instead of the window top, then a jump.
    var isConcealed = false {
        didSet {
            guard isConcealed != oldValue else { return }
            applyConcealment()
            finishDeferredMountsIfReady()
            resizeObserver?.rebaseScrollReporting()
        }
    }
    var allowsOccludedPreparationForTesting = false
    var markdownMeasurementContext: NativeMarkdownDocumentContainerView.MeasurementContext?
    var preparedPage: ConversationPreparedPage?
    // Opening a transcript and prepending history both lay out an intermediate
    // viewport. Measure immediately, but attach TextKit views at the final offset.
    var isLandingHistoryPage = false {
        didSet {
            if oldValue && !isLandingHistoryPage { finishDeferredMountsIfReady() }
        }
    }
    private let deferredDocuments = NSHashTable<NativeMarkdownDocumentContainerView>.weakObjects()

    private func finishDeferredMountsIfReady() {
        guard !isConcealed, !isLandingHistoryPage else { return }
        let documents = deferredDocuments.allObjects
        deferredDocuments.removeAllObjects()
        for document in documents where document.window != nil && document.scrollController === self {
            document.historyPageDidLand()
        }
    }

    func deferSectionMounts(in document: NativeMarkdownDocumentContainerView) -> Bool {
        guard isConcealed || isLandingHistoryPage else { return false }
        deferredDocuments.add(document)
        return true
    }
    private var adjustmentGeneration: UInt64 = 0
    private(set) var isAdjustingScroll = false
    private let scrollPhase = CurrentValueSubject<Bool, Never>(false)
    var isUserScrolling: Bool { scrollPhase.value }
    var userScrollPhase: AnyPublisher<Bool, Never> { scrollPhase.eraseToAnyPublisher() }
    let userScrollSettled = PassthroughSubject<Void, Never>()

    func userScrollDidMove() {
        guard !isUserScrolling else { return }
        scrollPhase.send(true)
    }

    private func applyConcealment() { clipView?.enclosingScrollView?.alphaValue = isConcealed ? 0 : 1 }

    func userScrollDidSettle() {
        guard isUserScrolling else { return }
        scrollPhase.send(false)
        userScrollSettled.send()
    }

    var geometry: ConversationScrollGeometry? {
        guard let clipView, let documentView = clipView.documentView else { return nil }
        let visible = clipView.documentVisibleRect
        let documentHeight = documentView.bounds.height
        let top = documentView.isFlipped ? visible.minY : documentHeight - visible.maxY
        return ConversationScrollGeometry(
            visibleTop: top,
            visibleHeight: visible.height,
            documentHeight: documentHeight
        )
    }

    func scrollToBottom() {
        guard let geometry else { return }
        shiftVisibleTop(by: max(0, geometry.documentHeight - geometry.visibleHeight) - geometry.visibleTop)
    }

    /// Moves the viewport by a document-space delta relative to wherever it
    /// is now, so in-flight momentum keeps its progress. If the hosting
    /// document has not adopted its new height yet, the clamped remainder is
    /// applied once on the next run-loop turn.
    func cancelPendingAdjustments() { adjustmentGeneration &+= 1 }

    func shiftVisibleTop(by delta: CGFloat, completion: (@MainActor () -> Void)? = nil) {
        cancelPendingAdjustments()
        let generation = adjustmentGeneration
        let owningClip = clipView
        let remaining = delta - applyShift(delta)
        guard abs(remaining) > 0.5 else {
            completion?()
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.adjustmentGeneration == generation, self.clipView === owningClip else { return }
            _ = self.applyShift(remaining)
            completion?()
        }
    }

    private func applyShift(_ delta: CGFloat) -> CGFloat {
        guard abs(delta) > 0.5, let clipView, let documentView = clipView.documentView else { return delta }
        isAdjustingScroll = true
        defer { isAdjustingScroll = false }
        let sign: CGFloat = documentView.isFlipped ? 1 : -1
        let current = clipView.bounds.origin.y
        let maxY = max(0, documentView.bounds.height - clipView.bounds.height)
        let target = min(max(0, current + sign * delta), maxY)
        clipView.scroll(to: NSPoint(x: clipView.bounds.origin.x, y: target))
        (clipView.superview as? NSScrollView)?.reflectScrolledClipView(clipView)
        return (target - current) * sign
    }
}

/// Observes the native clip view without publishing its live bounds through
/// SwiftUI. Trackpad scrolling can produce dozens of bounds changes per frame;
/// `onScroll` receives them synchronously for cheap edge checks, and only the
/// settled transition is reported through `onScrollSettled`.
struct ConversationScrollEventObserver: NSViewRepresentable {
    @Environment(\.dockHostResizing) private var hostResizing
    var controller: ConversationScrollController
    var onScroll: (ConversationScrollGeometry, _ deltaTop: CGFloat) -> Void
    var onScrollSettled: (ConversationScrollGeometry) -> Void
    var onScrollAwayFromBottom: () -> Void = {}
    /// Called after AppKit applies a document or viewport size change.
    var onContentResize: () -> Void = {}

    init(
        controller: ConversationScrollController,
        onScroll: @escaping (ConversationScrollGeometry, CGFloat) -> Void,
        onScrollSettled: @escaping (ConversationScrollGeometry) -> Void,
        onScrollAwayFromBottom: @escaping () -> Void = {},
        onContentResize: @escaping () -> Void = {}
    ) {
        self.controller = controller
        self.onScroll = onScroll
        self.onScrollSettled = onScrollSettled
        self.onScrollAwayFromBottom = onScrollAwayFromBottom
        self.onContentResize = onContentResize
    }

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator(
            controller: controller, onScroll: onScroll, onScrollSettled: onScrollSettled,
            onScrollAwayFromBottom: onScrollAwayFromBottom, onContentResize: onContentResize)
        coordinator.hostResizing = hostResizing
        return coordinator
    }

    func makeNSView(context: Context) -> NSView {
        let view = WindowAttachView(frame: .zero)
        view.isHidden = true
        // Attach in the same turn the scroll view enters the window, so a
        // restored position lands before its first frame instead of after it.
        view.onMoveToWindow = { [weak view, coordinator = context.coordinator] in
            guard let view else { return }
            coordinator.attachIfNeeded(from: view)
        }
        return view
    }

    final class WindowAttachView: NSView {
        var onMoveToWindow: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { onMoveToWindow?() }
        }
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.hostResizing = hostResizing
        coordinator.onScroll = onScroll
        coordinator.onScrollSettled = onScrollSettled
        coordinator.onScrollAwayFromBottom = onScrollAwayFromBottom
        coordinator.onContentResize = onContentResize
        guard coordinator.clipView == nil else { return }
        DispatchQueue.main.async {
            coordinator.attachIfNeeded(from: nsView)
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject {
        static let settleDelayNanoseconds: UInt64 = 80_000_000

        let controller: ConversationScrollController
        var hostResizing = false
        var onScroll: (ConversationScrollGeometry, CGFloat) -> Void
        var onScrollSettled: (ConversationScrollGeometry) -> Void
        var onScrollAwayFromBottom: () -> Void
        var onContentResize: () -> Void
        weak var clipView: NSClipView?
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
        private var lastBoundsChange: UInt64 = 0
        private var lastGeometry: ConversationScrollGeometry?
        private var lastViewportSize: CGSize?
        private var lastDocumentSize: CGSize?
        private var settleTask: Task<Void, Never>?
        private let selectionToolbar = TranscriptSelection()

        init(
            controller: ConversationScrollController,
            onScroll: @escaping (ConversationScrollGeometry, CGFloat) -> Void,
            onScrollSettled: @escaping (ConversationScrollGeometry) -> Void,
            onScrollAwayFromBottom: @escaping () -> Void = {},
            onContentResize: @escaping () -> Void = {}
        ) {
            self.controller = controller
            self.onScroll = onScroll
            self.onScrollSettled = onScrollSettled
            self.onScrollAwayFromBottom = onScrollAwayFromBottom
            self.onContentResize = onContentResize
        }

        func attachIfNeeded(from view: NSView) {
            guard clipView == nil else { return }
            var candidate: NSView? = view
            while let current = candidate {
                if let scrollView = current as? NSScrollView {
                    attach(to: scrollView.contentView)
                    return
                }
                candidate = current.superview
            }
        }

        func detach() {
            selectionToolbar.detach()
            settleTask?.cancel()
            settleTask = nil
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers.removeAll()
            if controller.resizeObserver === self {
                controller.resizeObserver = nil
                if controller.clipView === clipView {
                    controller.cancelPendingAdjustments()
                    controller.clipView = nil
                    controller.userScrollDidSettle()
                }
            }
            clipView = nil
            lastViewportSize = nil
            lastDocumentSize = nil
        }

        private func attach(to clipView: NSClipView) {
            self.clipView = clipView
            selectionToolbar.attach(to: clipView)
            controller.resizeObserver = self
            controller.clipView = clipView
            observers.append(
                NotificationCenter.default.addObserver(
                    forName: NSView.boundsDidChangeNotification,
                    object: clipView,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.boundsDidChange() }
                })
            clipView.postsBoundsChangedNotifications = true
            let sizedViews: [NSView?] = [clipView, clipView.documentView]
            for view in sizedViews.compactMap({ $0 }) {
                view.postsFrameChangedNotifications = true
                observers.append(
                    NotificationCenter.default.addObserver(
                        forName: NSView.frameDidChangeNotification, object: view, queue: .main
                    ) { [weak self] _ in
                        MainActor.assumeIsolated { self?.contentSizeDidChange() }
                    })
            }
            reportSettled()
            contentSizeDidChange()
        }

        private func contentSizeDidChange() {
            guard let clipView, controller.clipView === clipView else { return }
            let viewport = clipView.bounds.size
            let document = clipView.documentView?.bounds.size
            // Frame notifications also fire when only a view's origin changes.
            guard viewport != lastViewportSize || document != lastDocumentSize else { return }
            selectionToolbar.hide()
            lastViewportSize = viewport
            lastDocumentSize = document
            HermPerformanceRecorder.mark("transcript.resize")
            onContentResize()
        }

        private func boundsDidChange() {
            selectionToolbar.hide()
            // A session's outgoing scroll view must not report as reader movement.
            // The viewport can also clamp an old offset while the new session lands in the same clip.
            guard controller.clipView === clipView, !controller.isConcealed,
                let geometry = controller.geometry, geometry != lastGeometry
            else { return }
            let previous = lastGeometry
            lastGeometry = geometry
            lastBoundsChange = DispatchTime.now().uptimeNanoseconds
            // Layout and anchor corrections still move the navigator's visible markers.
            defer { scheduleSettle() }
            guard !controller.isAdjustingScroll, let previous else { return }
            let delta = geometry.userScrollDelta(from: previous, isFlipped: clipView?.documentView?.isFlipped ?? true)
            guard delta != 0 else { return }
            controller.userScrollDidMove()
            // Yield to the reader before a queued tail scroll can fire.
            if delta < 0, geometry.distanceToBottom > 1 {
                onScrollAwayFromBottom()
            }
            onScroll(geometry, delta)
        }

        /// One sleeping task per gesture instead of one per bounds change:
        /// the task re-arms itself until the clip view has been still for the
        /// settle delay.
        private func scheduleSettle() {
            guard settleTask == nil else { return }
            settleTask = Task { @MainActor [weak self] in
                var remaining = Self.settleDelayNanoseconds
                while true {
                    try? await Task.sleep(nanoseconds: remaining)
                    guard let self, !Task.isCancelled else { return }
                    let elapsed = DispatchTime.now().uptimeNanoseconds &- self.lastBoundsChange
                    if elapsed >= Self.settleDelayNanoseconds {
                        self.settleTask = nil
                        self.reportSettled()
                        return
                    }
                    remaining = Self.settleDelayNanoseconds - elapsed
                }
            }
        }

        func rebaseScrollReporting() {
            settleTask?.cancel()
            settleTask = nil
            lastGeometry = controller.geometry
            controller.userScrollDidSettle()
            // The destination still needs a visible-row report, even without a new gesture.
            guard lastGeometry != nil, !controller.isConcealed else { return }
            lastBoundsChange = DispatchTime.now().uptimeNanoseconds
            scheduleSettle()
        }

        private func reportSettled() {
            controller.userScrollDidSettle()
            guard let geometry = controller.geometry else { return }
            lastGeometry = geometry
            if !controller.isConcealed { onScrollSettled(geometry) }
        }

        deinit {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
        }
    }
}

/// Unknown profiles use the live step glyph in place of the working Bot.
struct SignalTrace: View {
    enum Phase {
        case thinking, tool, compacting

        init(activity: [ActiveToolCall]) {
            switch activity.last(where: { !$0.isComplete })?.name {
            case ActiveToolCall.thinkingName?, nil: self = .thinking
            case ActiveToolCall.compactionName?: self = .compacting
            default: self = .tool
            }
        }

        /// One theme-accent colour for every phase, so the emblem never flips
        /// between blue and grey as the live step changes.
        var color: Color { .dockAccent }
    }

    let phase: Phase
    let activity: [ActiveToolCall]

    static let size: CGFloat = 56

    private var liveStep: ActiveToolCall? { activity.last(where: { !$0.isComplete }) }
    private var liveGlyph: Ph { Self.glyph(for: liveStep) }

    var body: some View {
        SignalGlyph(icon: liveGlyph, color: phase.color)
            .frame(width: 32, height: 32)
            .accessibilityHidden(true)
    }

    static func glyph(for step: ActiveToolCall?) -> Ph {
        switch step?.name {
        case ActiveToolCall.thinkingName?, nil: return .brain
        case ActiveToolCall.compactionName?: return .arrowsInSimple
        default: return step.map { TurnActivityView.icon(for: $0.name) } ?? .wrench
        }
    }

    static func botActivity(
        _ activity: [ActiveToolCall], override: BotMood?, phase: ConversationActivityPhase
    ) -> BotChatActivity {
        let current = activity.last { !$0.isComplete }
        let mood: BotMood
        if let override {
            mood = override
        } else if let current {
            switch current.name {
            case ActiveToolCall.thinkingName: mood = .thinking
            case ActiveToolCall.compactionName: mood = .compressing
            default: mood = glyph(for: current) == .usersThree ? .subagent : .tool
            }
        } else {
            mood = phase == .responding ? .replying : .thinking
        }
        return BotChatActivity(
            mood: mood,
            steps: activity.map { .init(id: $0.id, icon: glyph(for: $0), isComplete: $0.isComplete) })
    }
}

/// A steady halo carries across tool changes while each new glyph draws once.
private struct SignalGlyph: View {
    let icon: Ph
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            DockLayerMotion(
                kind: .breathe(period: 2.4), color: color.opacity(0.18)
            )
            .frame(width: 28, height: 28)
            TracingGlyph(icon: icon, color: color)
                .id(icon)
                .transition(DockMotion.reveal(from: .bottom, reduceMotion: reduceMotion))
        }
        .animation(DockMotion.animation(reduceMotion: reduceMotion), value: icon)
    }
}

private struct TracingGlyph: View {
    let icon: Ph
    let color: Color
    @State private var drawn = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let visible = drawn || !DockMotion.isEnabled(reduceMotion: reduceMotion)
        ZStack {
            PhosphorShape(icon: icon).fill(color.opacity(visible ? 0.95 : 0.45))
            PhosphorShape(icon: icon)
                .trim(from: 0, to: visible ? 1 : 0)
                .stroke(color, style: StrokeStyle(lineWidth: 0.35, lineCap: .round, lineJoin: .round))
        }
        .frame(width: 13, height: 13)
        .animation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.32), value: visible)
        .onAppear { drawn = true }
    }
}

/// Bots this session messaged that are still working after the turn that
/// sent them ended: the huddle with the finished lead dimmed.
struct BotCrewRow: View {
    let from: BotSummary
    let partners: [BotSummary]
    let since: Date
    var avatars: [String: Data] = [:]
    /// The lead is answering the user's @mention rather than watching others.
    var repliesToUser = false
    /// Each Bot's newest step, read from its own session, keyed by Bot id.
    var steps: [String: String] = [:]
    var moods: [String: BotMood] = [:]

    var activitySteps: [(bot: BotSummary, step: String)] {
        (repliesToUser ? [from] + partners : partners).compactMap { bot in
            steps[bot.id].map { (bot: bot, step: $0) }
        }
    }

    var body: some View {
        let stepped = activitySteps
        let mood = moods[from.id] ?? .replying
        let icon: Ph =
            switch mood {
            case .thinking: .brain
            case .tool: .wrench
            case .subagent: .usersThree
            case .compressing: .arrowsInSimple
            default: .chatCircleDots
            }
        let lead = BotChatActivity(
            mood: mood, steps: steps[from.id].map { [.init(id: $0, icon: icon)] } ?? [])
        DockLiveActivityDecoration {
            // Activity sits under the huddle so the thought bubbles never cover it.
            VStack(alignment: .leading, spacing: 4) {
                BotHuddle(
                    lead: from, partners: partners, avatars: avatars, leadDone: !repliesToUser,
                    leadActivity: repliesToUser ? lead : nil, partnerMoods: moods, lines: steps)
                VStack(alignment: .leading, spacing: 2) {
                    let names = (repliesToUser ? [from] + partners : partners).map(\.name).formatted(.list(type: .and))
                    (Text(names).foregroundStyle(Color.dockPrimaryText)
                        + Text(repliesToUser ? " replying to you" : " messaged by \(from.name)").fontWeight(.regular)
                        .foregroundStyle(Color.dockMetadataText))
                        .dockFont(.body, weight: .semibold)
                        .lineLimit(1)
                    ConversationRoughElapsedTime(since: since) { elapsed in
                        Text("Working for about \(elapsed)")
                            .dockFont(.metadata)
                            .foregroundStyle(Color.dockMetadataText)
                    }
                    ForEach(stepped, id: \.bot.id) { item in
                        (Text(stepped.count > 1 ? "\(item.bot.name): " : "").fontWeight(.medium) + Text(item.step))
                            .dockFont(.metadata)
                            .foregroundStyle(Color.dockSecondaryText)
                            .lineLimit(1).truncationMode(.tail)
                            .modifier(WorkingTitleShimmer(isActive: true, color: Color.dockAccent))
                            .id(item.step)
                            .transition(
                                .asymmetric(insertion: .offset(y: 6).combined(with: .opacity), removal: .opacity))
                    }
                }
                .dockPadding(.leading, BotHuddle.leadInset)
                .animation(.easeOut(duration: 0.25), value: stepped.map(\.step))
            }
            .dockPadding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Consecutive Bot DMs in a turn's steps, one row per Bot with its task and
/// live status. A finished row expands to the start of the Bot's reply.
struct BotDispatchCard: View {
    let records: [BotActivityRecord]
    /// Records that are Kanban cards assigned to the Bot rather than DMs.
    var assignedIDs: Set<String> = []
    var botsByID: [String: BotSummary] = [:]
    var avatars: [String: Data] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var openIDs: Set<String> = []
    @Environment(\.sessionPreviewWorkspace) private var previewWorkspace

    var body: some View {
        VStack(alignment: .center, spacing: 6) {
            ForEach(records) { row($0) }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func row(_ record: BotActivityRecord) -> some View {
        let bot =
            botsByID[record.botID]
            ?? botsByID.values.first { $0.name.caseInsensitiveCompare(record.botName) == .orderedSame }
        let reply = record.result.flatMap { $0.isEmpty ? nil : $0 }
        let canOpen = reply != nil && !record.isLive
        let isOpen = canOpen && openIDs.contains(record.id)
        DockLiveActivityDecoration(active: record.isLive) {
            VStack(alignment: .center, spacing: isOpen ? DockSpacing.group : DockSpacing.micro) {
                Button {
                    if let previewWorkspace {
                        SessionMessageTabs.shared.open(.dispatch(record), in: previewWorkspace)
                        return
                    }
                    guard canOpen else { return }
                    withAnimation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.18)) {
                        if isOpen { openIDs.remove(record.id) } else { openIDs.insert(record.id) }
                    }
                } label: {
                    HStack(spacing: 8) {
                        HStack(spacing: 5) {
                            Text(assignedIDs.contains(record.id) ? "Assigned" : "Messaged")
                                .foregroundStyle(Color.dockSecondaryText)
                            if let bot {
                                BotAvatarView(
                                    bot: bot, imageData: avatars[bot.id], size: 16,
                                    mood: BotMood(activity: record.state)
                                )
                                .frame(width: 16, height: 16)
                            }
                            (Text(bot?.name ?? record.botName).underline(previewWorkspace != nil).fontWeight(
                                .semibold
                            )
                            .foregroundStyle(Color.dockPrimaryText)
                                + Text(record.summary.isEmpty ? "" : "  \(record.summary)").foregroundStyle(
                                    Color.dockMetadataText))
                                .lineLimit(1).truncationMode(.tail)
                        }
                        .dockFont(.body)
                        status(record)
                        if previewWorkspace == nil, canOpen {
                            DockIcon(.caretRight, size: 9, color: Color.dockMetadataText)
                                .rotationEffect(.degrees(isOpen ? 90 : 0))
                        }
                    }
                    .dockPadding(.horizontal, 12)
                    .dockPadding(.vertical, 5)
                    .background(Capsule().fill(Color.dockSurface2))
                    .contentShape(Capsule())
                }
                .buttonStyle(.dockHover)
                .help(record.state == .failed ? (reply ?? "Failed") : record.linkedCardID.map { "Kanban \($0)" } ?? "")
                .accessibilityLabel(
                    previewWorkspace != nil
                        ? "Preview task for \(bot?.name ?? record.botName)"
                        : canOpen ? (isOpen ? "Hide reply" : "Show reply") : "Messaged \(bot?.name ?? record.botName)")
                if !isOpen, !record.isLive, let reply, let line = Self.preview(reply) {
                    Text(line)
                        .dockFont(.metadata)
                        .foregroundStyle(record.state == .failed ? Color.dockDestructive : Color.dockMetadataText)
                        .lineLimit(1).truncationMode(.tail)
                        .dockPadding(.horizontal, DockSpacing.group)
                }
                if isOpen, let reply {
                    Text(DockModel.botReply(from: reply).reply)
                        .dockFont(.body)
                        .foregroundStyle(Color.dockSecondaryText)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .dockCard(padding: DockSpacing.group)
                        .transition(.opacity)
                }
            }
            .dockPadding(.vertical, DockSpacing.control)
        }
    }

    @ViewBuilder
    private func status(_ record: BotActivityRecord) -> some View {
        Group {
            switch record.state {
            case .working, .queued:
                TimelineView(.dockMotion(rate: 1)) { context in
                    Text(
                        "\(record.state == .queued && record.linkedCardID != nil ? "queued" : "working") · \(Self.clock(context.date.timeIntervalSince(record.createdAt)))"
                    )
                    .contentTransition(.numericText())
                }
                .transition(.opacity)
            case .waiting:
                HStack(spacing: 4) {
                    DockIcon(.pauseCircle, size: 10, color: Color.dockWarning)
                    Text(record.linkedCardID != nil ? "blocked" : "waiting on you")
                }
                .transition(DockMotion.reveal(from: .bottom, reduceMotion: reduceMotion))
            case .failed:
                HStack(spacing: 4) {
                    DockIcon(.x, size: 10, color: Color.dockDestructive)
                    Text("failed")
                }
                .transition(DockMotion.reveal(from: .bottom, reduceMotion: reduceMotion))
            case .canceled:
                Text("canceled").transition(.opacity)
            case .completed:
                HStack(spacing: 4) {
                    DockIcon(.check, size: 10, color: Color.dockSuccess)
                    Text(Self.clock(record.updatedAt.timeIntervalSince(record.createdAt)))
                }
                .transition(DockMotion.reveal(from: .bottom, reduceMotion: reduceMotion))
            }
        }
        .dockFont(.metadata).monospacedDigit()
        .foregroundStyle(Color.dockMetadataText)
        // The clock settles into a check (or ×) when the Bot finishes.
        .animation(DockMotion.animation(reduceMotion: reduceMotion), value: record.state)
    }

    /// First line of the reply, or why it failed, so the answer shows without opening it.
    static func preview(_ reply: String) -> String? {
        let line = DockModel.botReply(from: reply).reply.split(whereSeparator: \.isNewline)
            .lazy.map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return line.map { DockModel.safeUserDiagnostic(String($0.prefix(200))) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// "45s", "2m 14s", "1h 5m".
    static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \(s % 3600 / 60)m"
    }
}

extension BotActivityRecord {
    var isLive: Bool { state == .working || state == .queued || state == .waiting }
}

/// The tool calls behind one response, shown above its bubble. While the
/// response streams the list stays open and grows per call; once complete it
/// collapses to a "Worked for …" summary when there is a visible reply.
struct TurnActivitySegment: Identifiable, Equatable {
    var calls: [ActiveToolCall]
    var records: [BotActivityRecord]
    var id: String { calls[0].id }
}

@MainActor
final class TurnActivityPreparation {
    private var previousActivity: [ActiveToolCall]?
    private var previousDispatches: [String: BotActivityRecord] = [:]
    private var projection: [TurnActivitySegment] = []
    private(set) var preparationCount = 0
    private var digested: (activity: [ActiveToolCall], digest: TurnActivityDigest)?

    func digest(_ activity: [ActiveToolCall]) -> TurnActivityDigest {
        if let digested, digested.activity == activity { return digested.digest }
        let digest = TurnActivityDigest(activity)
        digested = (activity, digest)
        return digest
    }

    func value(activity: [ActiveToolCall], dispatches: [String: BotActivityRecord]) -> [TurnActivitySegment] {
        guard previousActivity != activity || previousDispatches != dispatches else { return projection }
        preparationCount += 1
        var segments: [TurnActivitySegment] = []
        segments.reserveCapacity(activity.count)
        for call in activity {
            let record = dispatches[call.id]
            if let record {
                if !segments.isEmpty, !segments[segments.count - 1].records.isEmpty {
                    segments[segments.count - 1].calls.append(call)
                    segments[segments.count - 1].records.append(record)
                } else {
                    segments.append(.init(calls: [call], records: [record]))
                }
            } else {
                segments.append(.init(calls: [call], records: []))
            }
        }
        previousActivity = activity
        previousDispatches = dispatches
        projection = segments
        return projection
    }
}

private struct EquatableActivityStep<Content: View>: View, Equatable {
    let segment: TurnActivitySegment
    let workers: [HermesSubagent]
    let thoughtOpen: Bool
    let diffOpen: Bool
    let rosterRevision: Int
    let workspace: String?
    let reasoningID: ObjectIdentifier?
    let motionEnabled: Bool
    let themeRevision: Int
    let content: Content

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.segment == rhs.segment && lhs.workers == rhs.workers && lhs.thoughtOpen == rhs.thoughtOpen
            && lhs.diffOpen == rhs.diffOpen
            && lhs.rosterRevision == rhs.rosterRevision && lhs.workspace == rhs.workspace
            && lhs.reasoningID == rhs.reasoningID && lhs.motionEnabled == rhs.motionEnabled
            && lhs.themeRevision == rhs.themeRevision
    }
    var body: some View { content }
}

struct TurnActivityView: View, Equatable {
    #if DEBUG
        @Environment(\.conversationRowEvaluation) private var evaluation
    #endif
    let activity: [ActiveToolCall]
    /// Turn start while streaming; nil once the response is complete.
    let runningSince: Date?
    let duration: TimeInterval?
    /// Sits under its reply, whose footer already shows the duration.
    var isAttached = false
    /// The chat's last message, whose line also says what is happening now.
    var isLatest = false
    /// What the chat left running; read by its own line, so excluded from `==`.
    var backgroundProcesses: SessionBackgroundProcesses? = nil
    var expandsByDefault = false
    var bot: BotSummary? = nil
    var botAvatar: Data? = nil
    var streamingMood: BotMood?
    var streamingPhase: ConversationActivityPhase = .idle
    /// Bot DMs keyed by the tool call that sent them; those calls render as a card.
    var dispatches: [String: BotActivityRecord] = [:]
    /// Workers keyed by the tool call that started them; they list under that step.
    var workers: [String: [HermesSubagent]] = [:]

    static func liveWorkers(_ groups: [String: [HermesSubagent]]) -> [String: [HermesSubagent]] {
        var live: [String: [HermesSubagent]] = [:]
        for (callID, workers) in groups {
            let running = workers.filter { $0.isRunning && ($0.spawnCallID ?? callID) == callID }
            if !running.isEmpty { live[callID] = running }
        }
        return live
    }

    /// What each working DM's Bot is doing, keyed by record id.
    var botLiveSteps: [String: String] = [:]
    /// Bots this session messaged that are still working, shown in the huddle.
    var crew: [BotSummary] = []
    var crewSteps: [String: String] = [:]
    var crewMoods: [String: BotMood] = [:]
    var botsByID: [String: BotSummary] = [:]
    var avatars: [String: Data] = [:]
    /// Stands in for `botsByID`, `avatars` and `botAvatar` in `==`.
    var rosterRevision = 0
    /// Live reasoning for an open, unfinished thought row; excluded from `==`.
    var liveReasoning: LiveReasoningText? = nil
    @Environment(\.sessionPreviewWorkspace) private var previewWorkspace
    @State private var expansionOverride: Bool?
    @State private var expandedThoughtIDs: Set<String> = []
    @State private var expandedDiffIDs: Set<String> = []
    @State private var preparation = TurnActivityPreparation()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dockHostVisible) private var hostVisible

    /// The transcript re-renders on every DockModel publication; unchanged
    /// turns skip their body instead of re-laying out each tool row.
    nonisolated static func == (lhs: TurnActivityView, rhs: TurnActivityView) -> Bool {
        lhs.activity == rhs.activity && lhs.runningSince == rhs.runningSince
            && lhs.duration == rhs.duration && lhs.isAttached == rhs.isAttached
            && lhs.expandsByDefault == rhs.expandsByDefault && lhs.isLatest == rhs.isLatest
            && lhs.bot == rhs.bot && lhs.crew == rhs.crew && lhs.crewSteps == rhs.crewSteps
            && lhs.streamingMood == rhs.streamingMood && lhs.streamingPhase == rhs.streamingPhase
            && lhs.crewMoods == rhs.crewMoods
            && lhs.dispatches == rhs.dispatches && lhs.botLiveSteps == rhs.botLiveSteps
            && lhs.workers == rhs.workers
            && lhs.rosterRevision == rhs.rosterRevision
    }

    var body: some View {
        let _ = HermPerformanceRecorder.countBody("TurnActivityView")
        #if DEBUG
            let _ = evaluation?("turn-activity", 0)
        #endif
        let segments = preparation.value(activity: activity, dispatches: dispatches)
        let isExpanded = expansionOverride ?? expandsByDefault
        return VStack(alignment: .leading, spacing: 2) {
            if let runningSince {
                steps(segments)
                let phase = SignalTrace.Phase(activity: activity)
                let crew = bot.map { lead in self.crew.filter { $0.id != lead.id } } ?? []
                DockLiveActivityDecoration {
                    // With a crew the text drops under the huddle, clear of the thought
                    // bubbles; AnyLayout keeps the lead's identity across the switch.
                    let layout =
                        crew.isEmpty
                        ? AnyLayout(HStackLayout(spacing: 10))
                        : AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                    layout {
                        // One view for the lead with or without a crew, so Bots join and
                        // leave beside it without the lead jumping or resizing.
                        if let bot {
                            BotHuddle(
                                lead: bot, partners: crew,
                                avatars: avatars.merging(botAvatar.map { [bot.id: $0] } ?? [:]) { a, _ in a },
                                leadActivity: SignalTrace.botActivity(
                                    activity, override: streamingMood, phase: streamingPhase),
                                partnerMoods: crewMoods, lines: crewSteps)
                        } else {
                            SignalTrace(phase: phase, activity: activity)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            // Live tool steps have their own row above; live compaction is named here instead.
                            if bot != nil || phase == .compacting {
                                (Text(
                                    [bot?.name, phase == .compacting ? "Compacting context" : nil].compactMap { $0 }
                                        .joined(separator: " · ")
                                )
                                .foregroundStyle(Color.dockPrimaryText)
                                    + Text(crew.isEmpty ? "" : " with \(crew.map(\.name).formatted(.list(type: .and)))")
                                    .fontWeight(.regular).foregroundStyle(Color.dockMetadataText))
                                    .dockFont(.body, weight: .semibold)
                                    .lineLimit(1)
                            }
                            HStack(spacing: DockSpacing.group) {
                                ConversationRoughElapsedTime(since: runningSince) { elapsed in
                                    Text(
                                        "Running for about \(elapsed)"
                                            + (crew.isEmpty
                                                ? "" : " · \(crew.count + 1) Agents working")
                                    )
                                    .dockFont(.metadata)
                                    .foregroundStyle(Color.dockMetadataText)
                                    .lineLimit(1)
                                }
                                // Same line as the time, so a new step never changes the height.
                                ViewThatFits(in: .horizontal) {
                                    LiveStepCounts(counts: TurnActivityDigest.counts(activity))
                                    Color.clear.frame(width: 0, height: 0)
                                }
                            }
                        }
                        .dockPadding(.leading, crew.isEmpty ? 0 : BotHuddle.leadInset)
                    }
                    .dockPadding(.vertical, 6)
                }
            } else {
                // Bot messages are part of the conversation, so they never fold in with the steps.
                let messages = segments.filter { !$0.records.isEmpty }
                let folded = segments.filter { $0.records.isEmpty }
                let foldedCalls = messages.isEmpty ? activity : folded.flatMap(\.calls)
                let outcomes = TurnOutcomes(foldedCalls)
                // Once a turn folds, a running worker stays under the step that started it only.
                let openWorkers = Self.liveWorkers(workers)
                ForEach(messages) { card($0).dockPadding(.vertical, DockSpacing.micro) }
                if !folded.isEmpty {
                    HStack {
                        Button {
                            expansionOverride = !isExpanded
                        } label: {
                            HStack(spacing: 6) {
                                Text(summary(outcomes, of: foldedCalls)).dockFont(.metadata).monospacedDigit()
                                    .lineLimit(1)
                                    .layoutPriority(1)
                                if isLatest, let backgroundProcesses {
                                    TurnCurrentStep(
                                        activity: foldedCalls, showsLast: !isExpanded,
                                        processes: backgroundProcesses)
                                }
                                DockIcon(.caretRight, size: 10)
                                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                                    .animation(disclosureMotion, value: isExpanded)
                            }
                            .foregroundStyle(Color.dockMetadataText)
                            .dockPadding(.vertical, 3)
                            .dockPadding(.horizontal, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.dockHover)
                        // The hover pill reaches past the text, which stays in line with the reply.
                        .dockPadding(.leading, -10)
                        .accessibilityLabel(isExpanded ? "Hide activity" : "Show activity")
                        .accessibilityValue(summary(outcomes, of: foldedCalls))
                    }
                    if !isExpanded && (foldedCalls.count > 1 || foldedCalls.contains(where: \.didFail)) {
                        Button {
                            expansionOverride = true
                        } label: {
                            RecentActivityRibbon(
                                steps: foldedCalls.map {
                                    .init(name: $0.name, failed: $0.didFail, running: !$0.isComplete)
                                }
                            )
                            .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                        }
                        .buttonStyle(.dockLink).accessibilityHint("Show the full trace")
                    }
                    if isExpanded {
                        if foldedCalls.count >= 3 { TurnActivityRibbon(digest: preparation.digest(foldedCalls)) }
                        if !outcomes.isEmpty { TurnOutcomesCard(outcomes: outcomes) }
                        executionGroups(segments)
                            .transition(.dockPanelReveal)
                    }
                }
                // Unfinished workers stay visible while collapsed; one a Bot message started always does.
                ForEach(segments.filter { openWorkers[$0.id] != nil && (!isExpanded || !$0.records.isEmpty) }) {
                    SubagentWorkerList(workers: openWorkers[$0.id] ?? [], botsByID: botsByID, avatars: avatars)
                }
            }
            toolCards
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .transaction(value: runningSince != nil) { transaction in
            // Commit the finished height without springing the viewport through intermediate sizes.
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
    }

    private var toolCards: some View {
        // Keep tool cards visible whether activity is expanded or collapsed.
        ForEach(
            activity.filter {
                (runningSince == nil && $0.app != nil) || HermesDesktopCardReceipt.tools.contains($0.name)
            }
        ) {
            call in
            if runningSince == nil, let app = call.app { MCPAppCard(callID: call.id, appID: app) }
            if call.isComplete, let receipt = HermesDesktopCardReceipt.from(tool: call.name, result: call.result) {
                DockCallout(tone: .info, icon: .listChecks, title: receipt.title) {
                    DockExpandableText(
                        DockModel.safeUserDiagnostic(receipt.lines.joined(separator: "\n")), lineLimit: 3)
                }
                .dockPadding(.vertical, DockSpacing.micro)
            }
        }
    }

    /// Whole units only: "45 seconds", "3 minutes", "2 hours".
    static func roughDuration(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        let (value, unit) = s < 60 ? (s, "second") : s < 3600 ? (s / 60, "minute") : (s / 3600, "hour")
        return "\(value) \(unit)\(value == 1 ? "" : "s")"
    }

    /// Precise step time: "65ms", "3.3s", "1m 17s".
    static func stepDuration(_ seconds: TimeInterval) -> String {
        let s = max(0, seconds)
        if s < 1 { return "\(Int(s * 1000))ms" }
        if s < 60 { return String(format: "%.1fs", s) }
        return BotDispatchCard.clock(s)
    }

    /// The one line a finished turn shows until it is opened.
    private func summary(_ outcomes: TurnOutcomes, of activity: [ActiveToolCall]) -> String {
        // Failures stay plain text here: the reply says whether they mattered.
        let failed = activity.filter(\.didFail).count
        let crew = workers.values.reduce(0) { $0 + $1.count }
        let count = [
            "\(activity.count) step\(activity.count == 1 ? "" : "s")",
            outcomes.summary, crew > 0 ? "\(crew) subagent\(crew == 1 ? "" : "s")" : nil,
            failed > 0 ? "\(failed) failed step\(failed == 1 ? "" : "s")" : nil,
        ].compactMap { $0 }.joined(separator: " · ")
        if isAttached { return count }
        return duration.map { "Worked for \(Self.roughDuration($0)) · \(count)" } ?? "Worked · \(count)"
    }

    private var motionEnabled: Bool { !reduceMotion && DockThemeStyle.current.animates }
    private var liveStepTransition: AnyTransition {
        guard runningSince != nil, hostVisible, motionEnabled else { return .identity }
        // Only the inserted row fades. A tool update must not animate the turn's height.
        return .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.22)), removal: .identity)
    }
    private var disclosureMotion: Animation? { DockMotion.disclosure(reduceMotion: !motionEnabled) }
    private func card(_ segment: TurnActivitySegment) -> some View {
        let assigned = zip(segment.calls, segment.records).filter { $0.0.name == "kanban_create" }.map(\.1.id)
        return BotDispatchCard(
            records: segment.records, assignedIDs: Set(assigned), botsByID: botsByID, avatars: avatars)
    }

    private func executionGroups(_ segments: [TurnActivitySegment]) -> some View {
        let groups = ConversationExecutionGroup.make(segments, workerIDs: Set(workers.keys))
        return LazyVStack(alignment: .leading, spacing: 6) {
            ForEach(groups) { group in
                if group.steps.count > 1, let last = group.steps.last?.calls.first {
                    let kind = TurnActivityDigest.Kind(last.name)
                    ExecutionDisclosure(
                        title: kind.label(group.steps.count),
                        detail: AgentActivityPresentation.toolActivityTitle(name: last.name, context: last.context),
                        icon: Self.icon(for: last.name)
                    ) {
                        stepRows(group.steps)
                    }
                } else {
                    stepRows(group.steps)
                }
            }
        }
        .dockPadding(.vertical, 4)
    }

    private func steps(_ segments: [TurnActivitySegment]) -> some View {
        LazyVStack(alignment: .leading, spacing: 6) {
            stepRows(segments)
        }
        .dockPadding(.vertical, 4)
    }

    private func stepRows(_ segments: [TurnActivitySegment]) -> some View {
        Group {
            ForEach(segments) { segment in
                let call = segment.calls[0]
                EquatableActivityStep(
                    segment: segment, workers: workers[call.id] ?? [],
                    thoughtOpen: expandedThoughtIDs.contains(call.id),
                    diffOpen: expandedDiffIDs.contains(call.id), rosterRevision: rosterRevision,
                    workspace: previewWorkspace, reasoningID: liveReasoning.map(ObjectIdentifier.init),
                    motionEnabled: motionEnabled, themeRevision: DockThemeRuntime.revision,
                    content: Group {
                        if !segment.records.isEmpty {
                            card(segment)
                        } else if call.name == ActiveToolCall.thinkingName {
                            thoughtRow(call)
                        } else if call.name == ActiveToolCall.compactionName {
                            if call.isComplete { CompactionStepRow(call: call) }
                        } else if call.diffPreview == nil, let previewWorkspace {
                            Button {
                                SessionMessageTabs.shared.open(.tool(call), in: previewWorkspace)
                            } label: {
                                toolLabel(call)
                            }
                            .buttonStyle(.dockHover)
                            .help("Preview full activity details")
                        } else {
                            toolRow(call)
                        }
                        // Detail belongs to a turn someone opened, not to steps streaming past.
                        if runningSince == nil, let evidence = call.evidence,
                            !evidence.sources.isEmpty || !evidence.failureTail.isEmpty
                        {
                            ToolEvidenceDetail(evidence: evidence).dockPadding(.leading, 24)
                        }
                        if let started = workers[call.id] {
                            SubagentWorkerList(workers: started, botsByID: botsByID, avatars: avatars)
                                .dockPadding(.leading, 24)
                        }
                    }
                )
                .equatable()
                .frame(maxWidth: .infinity, alignment: .leading)
                .transition(liveStepTransition)
            }
        }
    }

    private func thoughtRow(_ call: ActiveToolCall) -> some View {
        let isOpen = expandedThoughtIDs.contains(call.id)
        let seconds = call.completedAt.map { $0.timeIntervalSince(call.startedAt) }
        let title =
            call.isComplete
            ? seconds.map { "Thought for \(Self.roughDuration($0))" } ?? "Thought"
            : "Thinking"
        return VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(disclosureMotion) {
                    if isOpen { expandedThoughtIDs.remove(call.id) } else { expandedThoughtIDs.insert(call.id) }
                }
            } label: {
                HStack(spacing: 8) {
                    stepIcon(.brain)
                    Text(title).dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                    if !call.isComplete { DockLoadingIndicator().controlSize(.mini) }
                    DockIcon(.caretRight, size: 9, color: Color.dockMetadataText)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .accessibilityLabel(isOpen ? "Hide thinking" : "Show thinking")
            if isOpen {
                Group {
                    if !call.isComplete, let liveReasoning {
                        LiveThoughtText(source: liveReasoning)
                    } else {
                        Text((call.result ?? "").isEmpty ? "…" : call.result ?? "")
                    }
                }
                .dockFont(.body)
                .foregroundStyle(Color.dockMetadataText)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .dockPadding(.leading, 28)
                .transition(.dockPanelReveal)
            }
        }
    }

    private func stepIcon(_ icon: Ph) -> some View {
        DockIcon(icon, size: 13, color: Color.dockSecondaryText).frame(width: 16, height: 16)
    }

    @ViewBuilder
    private func toolRow(_ call: ActiveToolCall) -> some View {
        if let diff = call.diffPreview, let stats = call.diffStats {
            // Edits carry their diff, collapsed until asked for.
            let isOpen = expandedDiffIDs.contains(call.id)
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    withAnimation(disclosureMotion) {
                        if isOpen { expandedDiffIDs.remove(call.id) } else { expandedDiffIDs.insert(call.id) }
                    }
                } label: {
                    HStack(spacing: 8) {
                        toolLabel(call)
                        Text("+\(stats.added)").foregroundStyle(Color.dockSuccess)
                        Text("−\(stats.removed)").foregroundStyle(Color.dockDestructive)
                        DockIcon(.caretRight, size: 9, color: Color.dockMetadataText)
                            .rotationEffect(.degrees(isOpen ? 90 : 0))
                    }
                    .dockFont(.metadata, weight: .medium, design: .monospaced)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.dockHover)
                .accessibilityLabel(isOpen ? "Hide changes" : "Show changes")
                if isOpen {
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(PullRequestDiffPresentation.lines(diff)) { line in
                                PullRequestDiffLineView(line: line, wraps: true)
                            }
                        }
                        .dockFont(.body, design: .monospaced)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 280)
                    .background(
                        RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous).dockSurfaceFill(
                            Color.dockCanvas)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous).stroke(
                            Color.dockBorderLight, lineWidth: 0.5)
                    )
                    .dockPadding(.leading, 24)
                    .transition(.dockPanelReveal)
                }
            }
        } else {
            toolLabel(call)
        }
    }

    private func toolLabel(_ call: ActiveToolCall) -> some View {
        // A reported percentage replaces the indeterminate sweep on the same line.
        let percent = call.isComplete ? nil : call.progress?.percent
        return DockLiveActivityDecoration(active: !call.isComplete && percent == nil) {
            HStack(spacing: 8) {
                if Self.isFileTool(call.name), let image = ArtifactFileIcon.inlineImage(forPath: call.context, size: 14)
                {
                    Image(nsImage: image).frame(width: 16, height: 16)
                } else if let artwork = ToolArtwork(tool: call.name, context: call.context) {
                    artwork.frame(width: 16, height: 16)
                } else {
                    stepIcon(Self.icon(for: call.name))
                }
                let title = Text(
                    (workers[call.id] == nil ? nil : SubagentWorkerList.managedTitle(call))
                        ?? AgentActivityPresentation.toolActivityTitle(name: call.name, context: call.context)
                )
                .dockFont(.body)
                .foregroundStyle(call.isComplete ? Color.dockSecondaryText : Color.dockPrimaryText)
                .lineLimit(1).truncationMode(.tail)
                title
                if call.isComplete, let note = call.resultNote {
                    Text(note).dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                        .lineLimit(1).truncationMode(.tail).layoutPriority(-1)
                } else if !call.isComplete, let progress = call.progress {
                    Text(progress.label).dockFont(.metadata).monospacedDigit()
                        .foregroundStyle(Color.dockMetadataText)
                        .lineLimit(1).truncationMode(.tail).layoutPriority(-1)
                }
                Spacer(minLength: 8)
                if let risk = call.outputRisk {
                    Text(risk.label).foregroundStyle(Color.dockWarning).dockPill(tint: .dockWarning)
                        .help(risk.detail).accessibilityLabel("\(risk.label). \(risk.detail)")
                }
                if call.didFail {
                    Text("Failed").dockFont(.metadata).foregroundStyle(Color.dockDestructive).fixedSize()
                }
                if call.isComplete {
                    if let completedAt = call.completedAt {
                        Text(Self.stepDuration(completedAt.timeIntervalSince(call.startedAt)))
                            .dockFont(.metadata).monospacedDigit()
                            .foregroundStyle(Color.dockMetadataText)
                    }
                } else {
                    // Real elapsed time is independent of the decorative block clock.
                    TimelineView(.dockMotion(rate: 1)) { context in
                        Text("running · \(BotDispatchCard.clock(context.date.timeIntervalSince(call.startedAt)))")
                            .contentTransition(.numericText())
                    }
                    .dockFont(.metadata).monospacedDigit()
                    .foregroundStyle(Color.dockMetadataText)
                }
            }
            .help(Self.tooltip(for: call))
        }
        .overlay(alignment: .bottom) {
            if let percent {
                DockProgressBar(fraction: Double(percent) / 100, height: 2, minFill: 2)
                    .offset(y: 2)
                    .allowsHitTesting(false)
            }
        }
    }

    /// Readable hover text: the tool's context, then its unwrapped output, capped so it stays a tooltip.
    static func tooltip(for call: ActiveToolCall) -> String {
        var output = call.result ?? ""
        if let data = output.data(using: .utf8),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            if let error = json["error"] as? String, !error.isEmpty {
                output = "Error: \(error)"
            } else if let text = json["output"] as? String {
                output = text
            }
        }
        output = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count > 12 { output = lines.prefix(12).joined(separator: "\n") + "\n…" }
        if output.count > 800 { output = String(output.prefix(800)) + "…" }
        let head =
            call.context.isEmpty
            ? AgentActivityPresentation.toolActivityTitle(name: call.name, context: call.context) : call.context
        let body = output.isEmpty ? call.input : output
        return body.isEmpty ? head : "\(head)\n\n\(body)"
    }

    /// Tools whose context is one file path, so the row can show its type icon.
    static func isFileTool(_ toolName: String) -> Bool {
        ["read_file", "write_file", "edit_file", "patch", "apply_patch"]
            .contains(toolName.lowercased().replacingOccurrences(of: "-", with: "_"))
    }

    static func icon(for toolName: String) -> Ph {
        let name = toolName.lowercased().replacingOccurrences(of: "-", with: "_")
        switch name {
        case "terminal", "shell", "exec", "exec_command", "process": return .terminal
        case "patch", "apply_patch", "edit_file", "write_file": return .pencilSimple
        case "read_file": return .fileText
        case "search_files", "search", "grep": return .magnifyingGlass
        case "view_image", "vision_analyze": return .image
        case "todo": return .listChecks
        default:
            if name.contains("delegate") || name.contains("subagent") { return .usersThree }
            if name.contains("browser") || name.contains("web") || name.contains("fetch") { return .globe }
            if name.contains("memory") || name.contains("skill") { return .brain }
            return .wrench
        }
    }
}

/// Observes reasoning flushes so only an expanded thought row re-renders.
@MainActor
final class LiveReasoningText: ObservableObject {
    @Published var text = ""
}

private struct LiveThoughtText: View {
    @ObservedObject var source: LiveReasoningText

    var body: some View {
        Text(source.text.isEmpty ? "…" : source.text)
    }
}

extension ActiveToolCall {
    /// Added and removed line counts of `diffPreview`, ignoring file headers.
    var diffStats: (added: Int, removed: Int)? {
        guard let diffPreview, !diffPreview.isEmpty else { return nil }
        var added = 0
        var removed = 0
        for line in diffPreview.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("+"), !line.hasPrefix("+++") { added += 1 }
            if line.hasPrefix("-"), !line.hasPrefix("---") { removed += 1 }
        }
        return (added, removed)
    }
}

/// Live compaction step: transcript lines squeeze into one while a shimmer
/// sweeps the label, settling into a static "Compacted context" step.
private struct CompactionStepRow: View {
    let call: ActiveToolCall
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            if call.isComplete {
                DockIcon(.arrowsInLineVertical, size: 13, color: Color.dockSecondaryText).frame(width: 16, height: 16)
                    .transition(.scale.combined(with: .opacity))
                Text(title).dockFont(.body).foregroundStyle(Color.dockSecondaryText)
            } else {
                DockLayerMotion(kind: .compactLines, color: .dockAccent)
                    .frame(width: 16, height: 16)
                    .accessibilityHidden(true)
                Text("Compacting context")
                    .dockFont(.body, weight: .medium)
                    .foregroundStyle(Color.dockAccent)
                    .overlay {
                        if !reduceMotion {
                            DockLayerMotion(
                                kind: .sweep(period: 1.4, fraction: 0.5, clamp: 0...(.infinity)),
                                color: .white.opacity(0.55)
                            )
                            .mask(Text("Compacting context").dockFont(.body, weight: .medium))
                            .allowsHitTesting(false)
                        }
                    }
            }
        }
        .animation(DockMotion.animation(reduceMotion: reduceMotion), value: call.isComplete)
        .help("Hermes summarizes older turns to free context")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(call.isComplete ? title : "Compacting context")
    }

    private var title: String {
        call.completedAt.map {
            "Compacted context in \(TurnActivityView.roughDuration($0.timeIntervalSince(call.startedAt)))"
        }
            ?? "Compacted context"
    }
}

/// Copies one fenced block and briefly confirms it in place.
private struct MarkdownCodeCopyButton: View {
    let code: String

    var body: some View {
        DockCopyButton(code, accessibilityLabel: "Copy code", presentation: .text)
            .dockFont(.control)
            .buttonStyle(.dockCompact)
    }
}
