import AppKit
import Combine
import SwiftUI

struct FilePreviewZoom {
    static let minimum = 0.25
    static let maximum = 4.0
    private(set) var scale = 1.0

    mutating func increase() { scale = min(Self.maximum, scale * 2) }
    mutating func decrease() { scale = max(Self.minimum, scale / 2) }
    /// Double-click: enlarge, or return to fit from any enlarged scale.
    mutating func toggle() { scale = scale > 1 ? 1 : 2 }

    static func fittedSize(image: CGSize, viewport: CGSize, scale: CGFloat) -> CGSize {
        guard image.width > 0, image.height > 0 else { return .zero }
        let fit = min(max(1, viewport.width) / image.width, max(1, viewport.height) / image.height)
        return CGSize(width: image.width * fit * scale, height: image.height * fit * scale)
    }
}

/// Covers an image inside a scroll view: drag to pan, double-click to zoom at the pointer.
/// Trackpad scrolling still goes to the scroll view itself.
struct ImagePanSurface: NSViewRepresentable {
    let onDoubleClick: () -> Void

    func makeNSView(context: Context) -> ImagePanView { ImagePanView() }
    func updateNSView(_ view: ImagePanView, context: Context) { view.onDoubleClick = onDoubleClick }
}

final class ImagePanView: NSView {
    var onDoubleClick: () -> Void = {}
    private var drag: (pointer: NSPoint, origin: NSPoint)?
    /// The clicked spot as a fraction of the image, and where it sat in the viewport.
    private var zoomAnchor: (fraction: CGPoint, inViewport: CGPoint)?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private var canPan: Bool {
        guard let scroll = enclosingScrollView, let document = scroll.documentView else { return false }
        let viewport = scroll.contentView.bounds.size
        return document.frame.width > viewport.width + 1 || document.frame.height > viewport.height + 1
    }

    override func mouseDown(with event: NSEvent) {
        guard let clip = enclosingScrollView?.contentView else { return }
        if event.clickCount == 2, bounds.width > 0, bounds.height > 0 {
            drag = nil
            let point = convert(event.locationInWindow, from: nil)
            let inClip = convert(point, to: clip)
            zoomAnchor = (
                CGPoint(x: point.x / bounds.width, y: point.y / bounds.height),
                CGPoint(x: inClip.x - clip.bounds.minX, y: inClip.y - clip.bounds.minY)
            )
            onDoubleClick()
        } else if canPan {
            drag = (event.locationInWindow, clip.bounds.origin)
            NSCursor.closedHand.set()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag, let clip = enclosingScrollView?.contentView else { return }
        let dx = event.locationInWindow.x - drag.pointer.x
        let dy = event.locationInWindow.y - drag.pointer.y
        scroll(to: NSPoint(x: drag.origin.x - dx, y: drag.origin.y + (clip.isFlipped ? dy : -dy)))
    }

    override func mouseUp(with event: NSEvent) {
        drag = nil
        cursorUpdate(with: event)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        guard changed, zoomAnchor != nil else { return }
        // The scroll view's content takes its new size in the same layout pass, after this view.
        DispatchQueue.main.async { [weak self] in self?.restoreZoomAnchor() }
    }

    private func restoreZoomAnchor() {
        guard let anchor = zoomAnchor, let clip = enclosingScrollView?.contentView else { return }
        zoomAnchor = nil
        let point = convert(
            CGPoint(x: anchor.fraction.x * bounds.width, y: anchor.fraction.y * bounds.height), to: clip)
        scroll(to: NSPoint(x: point.x - anchor.inViewport.x, y: point.y - anchor.inViewport.y))
        (canPan ? NSCursor.openHand : .arrow).set()
    }

    private func scroll(to origin: NSPoint) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
        scroll.reflectScrolledClipView(clip)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeAlways, .inVisibleRect], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { (canPan ? NSCursor.openHand : .arrow).set() }
}

private struct FilePreviewImage: View {
    let url: URL
    @Binding var zoom: FilePreviewZoom
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        GeometryReader { geometry in
            ScrollView([.horizontal, .vertical]) {
                if let image {
                    let size = FilePreviewZoom.fittedSize(
                        image: CGSize(width: image.width, height: image.height),
                        viewport: CGSize(width: geometry.size.width - 32, height: geometry.size.height - 32),
                        scale: zoom.scale)
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .frame(width: size.width, height: size.height)
                        .overlay { ImagePanSurface { zoom.toggle() } }
                        .dockPadding(16)
                } else if failed {
                    VStack {
                        Text("Image preview unavailable")
                        if url.scheme == "https" {
                            Button("Open image in browser") { InAppBrowser.open(url) }
                                .buttonStyle(.dockLink)
                        }
                    }
                    .foregroundStyle(Color.dockSecondaryText)
                    .dockPadding(16)
                }
            }
        }
        .task(id: url) {
            image = nil
            failed = false
            let loaded =
                if url.isFileURL || url.scheme == "data" {
                    await AttachmentThumbnailLoader.shared.image(at: url, maximumPixelSize: 2_400)
                } else {
                    await AttachmentThumbnailLoader.shared.galleryImage(at: url, loadRequested: true)
                }
            guard !Task.isCancelled else { return }
            image = loaded
            failed = loaded == nil
        }
    }
}

/// Reserve the same header slot while a document loads, gains a plan or changes progress.
struct FilePreviewHeader: View {
    typealias Progress = (done: Int, total: Int, blocked: Int, fromTaskList: Bool)

    let url: URL
    let zoom: Binding<FilePreviewZoom>?
    let progress: Progress?
    let isLinked: Bool
    let trackProgress: (() -> Void)?
    let toggleLink: (() -> Void)?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(compact: false)
            row(compact: true)
            if toggleLink != nil { row(compact: true, more: true) }
        }
        .dockPadding(.horizontal, DockSpacing.inspectorInset)
        .frame(minHeight: 48)
        .dockButtonSize(.compact)
        .dockPaneTint(Color.dockSurface2)
        .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: DockLayout.hairline) }
    }

    private func row(compact: Bool, more: Bool = false) -> some View {
        let name = url.scheme == "data" ? "Image" : url.lastPathComponent
        return HStack(spacing: DockSpacing.control) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(idealWidth: 116, alignment: .leading)
                    .help(name)
                if let progress { progressSummary(progress) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let trackProgress {
                Button("Track progress", action: trackProgress)
                    .buttonStyle(.dockSecondary)
                    .fixedSize()
                    .help("Ask Hermes to track these steps in the task list. This adds a request to the composer.")
            }
            if !more, let toggleLink {
                Button(linkLabel, action: toggleLink)
                    .buttonStyle(.dockSecondary)
                    .fixedSize()
                    .help(
                        isLinked
                            ? "Remove this plan from the session rail. The file stays unchanged."
                            : "Show this plan and its progress in the session rail.")
            }
            if let zoom {
                DockToolGroup {
                    DockIconButton(icon: .minus, label: "Zoom out") { zoom.wrappedValue.decrease() }
                        .disabled(zoom.wrappedValue.scale <= FilePreviewZoom.minimum)
                    Text("\(Int(zoom.wrappedValue.scale * 100))%").dockFont(.body).monospacedDigit()
                        .fixedSize().accessibilityLabel("Zoom relative to fit")
                        .accessibilityValue("\(Int(zoom.wrappedValue.scale * 100)) percent")
                    DockIconButton(icon: .plus, label: "Zoom in") { zoom.wrappedValue.increase() }
                        .disabled(zoom.wrappedValue.scale >= FilePreviewZoom.maximum)
                }
                .fixedSize()
            }
            if url.isFileURL {
                openInMenu(compact: compact, more: more).fixedSize()
            }
        }
    }

    private var linkLabel: String { isLinked ? "Remove from rail" : "Add to rail" }

    private func openInMenu(compact: Bool, more: Bool) -> some View {
        let label = more ? "More file actions" : "Open \(url.lastPathComponent) in another app"
        return DockMenu(outlined: !compact) {
            if more, let toggleLink {
                Button(linkLabel, action: toggleLink)
                Divider()
            }
            FileOpenWithItems(url: url)
        } label: {
            if compact {
                DockIconButtonLabel(icon: more ? .dotsThree : .arrowSquareOut)
            } else {
                HStack(spacing: DockSpacing.tight) {
                    DockIcon(.arrowSquareOut, size: 13)
                    Text("Open in")
                    DockIcon(.caretDown, size: 10)
                }
            }
        }
        .dockFont(.body)
        .help(label)
        .accessibilityLabel(label)
    }

    /// The plan's state in both views.
    private func progressSummary(_ progress: Progress) -> some View {
        HStack(spacing: 6) {
            Text("\(progress.done)/\(progress.total) done").foregroundStyle(Color.dockMetadataText)
            if progress.blocked > 0 {
                Text("\(progress.blocked) blocked").foregroundStyle(DockStatusTone.attention.color)
            }
            if progress.fromTaskList {
                Text("from task list").foregroundStyle(Color.dockMetadataText)
            }
        }
        .help(
            progress.fromTaskList
                ? "The plan has no checkboxes, so this counts the session’s Hermes task list where tasks name the plan’s steps."
                : "Counted from the plan’s own checkboxes."
        )
        .dockFont(.metadata)
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// Inline file preview for a session inspector tab: Markdown rendered, other
/// text monospaced, images scaled. Text files carry the shared `TextAnnotator`
/// and reload live, so sent notes show as addressed once Hermes edits the file.
struct FilePreviewPane: View {
    let url: URL
    let model: DockModel
    @State private var planRevision = 0
    @Environment(\.chatContextRouter) private var contextRouter

    @ObservedObject private var center = FilePreviewCenter.shared
    @State private var content: ArtifactTextPreview.Content?
    @State private var fileRevision: PlanFileRevision?
    @State private var watchedURL: URL?
    /// Off by default so the tab reads as a plain preview until review starts.
    @State private var isAnnotating = false
    /// Derived from the loaded text on every reload; nil for non-Markdown.
    @State private var specMap: SpecMap?
    @State private var showsMap = false
    /// Linked to this session's rail as a plan; a local preference.
    @State private var isLinked = false
    @State private var focus: SpecMapFocus?
    @State private var showsFullScreen = false
    @State private var showsSource = false
    @State private var zoom = FilePreviewZoom()
    @State private var mapSelection: String?
    /// Titles Hermes changed since they were last seen; cleared per node on selection.
    @State private var updatedTitles: Set<String> = []
    @State private var sync = SpecMapDocumentSync()
    /// Recomputed only when its inputs change, never on the token stream that re-runs body.
    @State private var mapOverlay = SpecMapOverlay()
    @Environment(\.sessionPreviewWorkspace) private var previewWorkspace
    @Environment(\.dockHostVisible) private var hostVisible

    @State private var detectedImageURL: URL?
    private var kind: FilePreviewKind? { detectedImageURL == url ? .image : FilePreviewKind(url: url) }
    private var path: String { url.path }
    private var text: String? {
        if case .text(let text, _) = content { return text }
        return nil
    }
    private var usefulMap: SpecMap? { specMap?.isUseful == true ? specMap : nil }
    private var isShowingMap: Bool { showsMap && usefulMap != nil }

    var body: some View {
        let _ = planRevision
        let localPath = url.isFileURL ? path : nil
        VStack(spacing: 0) {
            header
            bodyContent
        }
        .background(Color.dockCanvas)
        .onReceive(
            Publishers.MergeMany(
                DockModel.change(model.$todoPlan), model.latestPlanPromptChanges,
                DockModel.changed(model.$sessionID), DockModel.changed(model.$sessionStorageID),
                model.kanbanAttributionChanges.eraseToAnyPublisher()
            ).debounce(for: .milliseconds(1), scheduler: DispatchQueue.main)
        ) { planRevision &+= 1 }
        .onAppear { isAnnotating = center.hasDrafts(path) }
        .onChange(of: [model.navigationSessionID, localPath], initial: true) { _, _ in
            isLinked = localPath.map { model.isPlanLinked($0) } ?? false
        }
        .onReceive(LinkedPlans.changes(sessionID: model.navigationSessionID, path: localPath)) { isLinked = $0 }
        .onChange(of: center.planRequest, initial: true) { _, request in
            guard request == path else { return }
            center.planRequest = nil
            showsMap = true
        }
        .task(id: hostVisible ? url : nil) {
            if hostVisible { await watch() }
        }
        .task(id: hostVisible && watchedURL == url ? fileRevision : nil) {
            guard hostVisible, watchedURL == url, fileRevision != nil, let content else { return }
            await center.reconcile(path, preview: content)
        }
    }

    private var header: some View {
        let progress = headerProgress
        let isHermesPlan = usefulMap != nil && path.contains("/.hermes/plans/")
        let canLink = usefulMap != nil && !isHermesPlan && model.navigationSessionID != nil
        let trackTitle = progress == nil && (isHermesPlan || isLinked) ? usefulMap?.title : nil
        return FilePreviewHeader(
            url: url, zoom: kind == .image ? $zoom : nil, progress: progress, isLinked: isLinked,
            trackProgress: trackTitle.map { title in
                { model.attachChatContext(SessionPlans.trackProgressContext(path: path, title: title)) }
            },
            toggleLink: canLink ? { isLinked = model.setPlan(path, linked: !isLinked) } : nil)
    }

    /// The file's own checkboxes, else the session's task list where it names plan steps.
    private var headerProgress: FilePreviewHeader.Progress? {
        guard let map = usefulMap else { return nil }
        if let progress = map.progress { return (progress.done, progress.total, progress.blocked, false) }
        return map.taskListProgress(model.planTasks.map { ($0.content, $0.status) }).map {
            ($0.done, $0.total, 0, true)
        }
    }

    private var canAnnotate: Bool { kind != .image && text != nil }

    /// Document | Plan float over the content's bottom edge, beside the thing they change.
    @ViewBuilder
    private var viewControls: some View {
        if usefulMap != nil {
            DockFloatingToolbar {
                modeTab("Document", icon: .fileText, showsMap: false)
                modeTab("Plan", icon: .treeStructure, showsMap: true)
                    .help(
                        "Show this Markdown as a plan: phases, steps, dependencies and progress, read from the file each time it changes."
                    )
            }
            .fixedSize()
            .dockPadding(.bottom, 12)
        }
    }

    /// The document's own tools, top right like the map's: Annotate, then full screen.
    @ViewBuilder private func documentControls(expanded: Bool) -> some View {
        if canAnnotate || !expanded {
            DockFloatingToolbar {
                if canAnnotate {
                    DockIconAction(
                        icon: .highlighter,
                        label: isAnnotating ? "Stop annotating" : "Annotate: select text to add notes",
                        help: isAnnotating
                            ? "Stop annotating and return to the rich view. Your unsent notes are kept."
                            : "Annotate: select text to add notes on it. Notes collect as a review you can send to Hermes in one message.",
                        isOn: isAnnotating
                    ) {
                        isAnnotating.toggle()
                    }
                }
                if !expanded {
                    DockIconAction(
                        icon: .arrowsOut, label: "Open document full screen",
                        help:
                            "Open this document in a full-window view for easier reading and annotating. Close it to return here."
                    ) {
                        showsFullScreen = true
                    }
                }
            }
            .dockPadding(10)
        }
    }

    private func modeTab(_ title: String, icon: Ph, showsMap value: Bool) -> some View {
        DockTabButton(title: title, icon: icon, isSelected: showsMap == value, height: 28) {
            switchMode(toMap: value)
        }
    }

    /// The map and the document follow each other: the document scrolls to the
    /// selected node, and the map selects the section the document was reading.
    private func switchMode(toMap: Bool) {
        guard toMap != showsMap else { return }
        if toMap, let map = usefulMap, case let offset = sync.readTopOffset(), offset > 0,
            let node = map.node(atRenderedOffset: offset, in: sync.rendered)
        {
            mapSelection = node.id
        } else if !toMap, let node = mapSelection.flatMap({ usefulMap?.node($0) }) {
            focus = .reveal(node.title)
        }
        withAnimation(.dockEase(duration: 0.2)) { showsMap = toMap }
    }

    @ViewBuilder
    private var bodyContent: some View {
        if kind == .image {
            FilePreviewImage(url: url, zoom: $zoom)
        } else if kind == .quickLook || kind == .pdf {
            FileQuickLook(url: url)
        } else {
            switch content {
            case .text(let text, let truncated):
                if isShowingMap, let usefulMap {
                    SpecMapView(
                        map: usefulMap, selectedID: $mapSelection, storageKey: path,
                        overlay: mapOverlay, actions: mapActions
                    )
                    .equatable()
                    .overlay(alignment: .bottom) { viewControls }
                    .onChange(of: overlayInputs(usefulMap), initial: true) { _, inputs in
                        mapOverlay = overlay(inputs)
                    }
                } else {
                    document(text, truncated: truncated, expanded: false)
                        .dockSheet(isPresented: $showsFullScreen) {
                            DockExpandedPage(
                                title: url.lastPathComponent, subtitle: "Document", close: { showsFullScreen = false }
                            ) {
                                document(text, truncated: truncated, expanded: true)
                            }
                            .frame(minWidth: 900, minHeight: 640)
                            .modifier(ReviewSheetContext())
                        }
                }
            case .missing:
                SessionSurfacePreviewPlaceholder(icon: .warning, title: "File not found", detail: path)
            case .binary:
                SessionSurfacePreviewPlaceholder(
                    icon: .file, title: "No inline preview", detail: "Open it in its default app.")
            case nil:
                DockLoadingIndicator().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func document(_ text: String, truncated: Bool, expanded: Bool) -> some View {
        // Markdown already has a document/plan viewer and annotation mode.
        let preview = kind == .html && !truncated && !isAnnotating
        let controls = AnyView(documentControls(expanded: expanded))
        return FileDocumentPreview(
            kind: kind, text: text, showsSource: $showsSource, sourceOnly: !preview, tools: preview ? controls : nil
        ) {
            TextAnnotator(
                source: .file(url), text: text, isMarkdown: kind == .markdown,
                notice: truncated ? "Preview truncated — open the file to see the rest." : nil,
                isAnnotating: $isAnnotating, model: model, focus: expanded ? .constant(nil) : $focus,
                sync: expanded ? nil : sync,
                accessory: expanded || usefulMap == nil ? nil : AnyView(viewControls),
                controls: preview ? nil : controls
            )
            .id(path)
        }
    }

    private func open(_ request: SpecMapFocus) {
        focus = request
        showsMap = false
    }

    private var mapActions: SpecMapActions {
        SpecMapActions(
            reveal: { open(.reveal($0.title)) },
            comment: { open(.comment($0.title)) },
            send: send,
            openNote: { open(.note($0)) },
            seen: { updatedTitles.remove($0.title) },
            openFile: { url in
                if let previewWorkspace {
                    SessionMessageTabs.shared.open(.file(url), in: previewWorkspace)
                } else {
                    ArtifactOpener.open(url.path)
                }
            },
            resolveFile: resolve)
    }

    /// Compared on every body pass. Cheap without a version counter: the map and the
    /// annotations are unchanged values between reloads, and `Array ==` returns early on
    /// shared storage, so the walk over every node runs only when something changed.
    private struct OverlayInputs: Equatable {
        let map: SpecMap
        let notes: [FileAnnotation]
        let plan: TodoPlan?
        let updated: Set<String>
    }

    private func overlayInputs(_ map: SpecMap) -> OverlayInputs {
        OverlayInputs(
            map: map, notes: center.review(AnnotationSource.file(url).key).annotations,
            plan: model.currentTodoPlan, updated: updatedTitles)
    }

    private func overlay(_ inputs: OverlayInputs) -> SpecMapOverlay {
        var notes: [String: [UUID]] = [:]
        for note in inputs.notes where note.sentAt == nil {
            guard let quote = note.quote, let node = inputs.map.node(quoting: quote) else { continue }
            notes[node.id, default: []].append(note.id)
        }
        let live = inputs.plan.map { plan in
            inputs.map.liveStatuses(plan.items.map { ($0.content, $0.status) })
        }
        return SpecMapOverlay(updated: inputs.updated, notes: notes, live: live ?? [:])
    }

    /// A path written in the plan, found relative to the plan or any folder above it.
    /// ponytail: existence checks on the main thread, only for the expanded node's few paths.
    private func resolve(_ relative: String) -> URL? {
        var folder = url.deletingLastPathComponent()
        for _ in 0..<8 {
            let candidate = folder.appending(path: relative)
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            guard folder.path != "/" else { return nil }
            folder.deleteLastPathComponent()
        }
        return nil
    }

    private func send(_ nodes: [SpecMapNode], destination: ChatDestination?) {
        guard let first = nodes.first else { return }
        let title = nodes.count == 1 ? "Spec node · \(first.title)" : "Spec nodes · \(nodes.count) steps"
        let body = ([path] + nodes.map { "## \($0.title)\n\n\($0.detail)" }).joined(separator: "\n\n")
        let context = ChatContext(
            id: "spec:\(path):\(nodes.map { String($0.line) }.joined(separator: ","))", title: title, body: body)
        if let destination {
            contextRouter?.attach(context, toBot: destination.bot, chat: destination.chat)
        } else {
            model.attachChatContext(context)
        }
    }

    /// ponytail: 1s revision poll (Hermes writes atomically, which breaks fd
    /// watches); switch to FSEvents like RepositoryWatchService if needed.
    private func watch() async {
        if watchedURL != url {
            watchedURL = url
            content = nil
            fileRevision = nil
            specMap = nil
            mapSelection = nil
            updatedTitles = []
        }
        if url.isFileURL, url.pathExtension.isEmpty {
            let image = await AttachmentThumbnailLoader.shared.extensionlessImage(at: url)
            guard !Task.isCancelled else { return }
            detectedImageURL = image == nil ? nil : url
            if image != nil { return }
        }
        guard kind?.usesNativeViewer != true else { return }
        let url = url
        let format = kind
        var delay = WorkspaceRefreshDelay(seconds: 1, maximum: 4)
        while !Task.isCancelled {
            let previous = fileRevision
            let worker = Task.detached(priority: .utility) {
                PlanFileCache.shared.preview(at: url, kind: format, after: previous)
            }
            let update = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            if let update {
                if fileRevision != update.revision { fileRevision = update.revision }
                if content != update.content { content = update.content }
                if specMap != update.map {
                    if let old = specMap, let map = update.map {
                        updatedTitles.formUnion(map.changedTitles(since: old))
                    }
                    specMap = update.map
                }
            }
            try? await Task.sleep(for: delay.next(changed: update != nil), tolerance: .milliseconds(200))
        }
    }
}

/// The document's reading position, shared with the map without re-rendering either.
/// The band under tools floating at a scrolling surface's top edge: solid behind the
/// tool row, then a short fade, so the icons never sit on content. Surfaces start their
/// content `reserved` points down so nothing begins hidden under the tools.
struct ToolsTopFade: View {
    static let reserved: CGFloat = 44

    var body: some View {
        LinearGradient(
            stops: [
                .init(color: Color.dockCanvas, location: 0),
                .init(color: Color.dockCanvas, location: 0.62),
                .init(color: Color.dockCanvas.opacity(0), location: 1),
            ], startPoint: .top, endPoint: .bottom
        )
        .frame(height: 76)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

@MainActor
final class SpecMapDocumentSync {
    var readTopOffset: @MainActor () -> Int = { 0 }
    var rendered = ""
}

/// The Annotate toggle every annotatable tab uses: a highlighter tab that stays lit while on.
struct AnnotateToggle: View {
    @Binding var isOn: Bool

    var body: some View {
        DockTabButton(
            title: "Annotate", icon: .highlighter, isSelected: isOn, height: 28, font: .control, isToggle: true
        ) {
            isOn.toggle()
        }
        .fixedSize()
        .help(
            isOn
                ? "Stop annotating and return to the rich view. Your unsent notes are kept."
                : "Select text to add notes on it. Notes collect as a review you can send to Hermes in one message."
        )
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityHint("Select text to add a note. Saved notes are kept when you finish.")
    }
}

/// Shared annotator for any tab showing text (files, chat messages). With
/// Annotate on, selecting text opens a note popover at the selection; notes
/// stay highlighted in place and are sent to the tab's session chat as one
/// revision request.
struct TextAnnotator: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let source: AnnotationSource
    let text: String
    let isMarkdown: Bool
    var notice: String?
    @Binding var isAnnotating: Bool
    let model: DockModel
    /// A Spec Map action to carry out once the document has rendered.
    var focus: Binding<SpecMapFocus?> = .constant(nil)
    /// Where the document is reading, for the map to pick up; never drives a render.
    var sync: SpecMapDocumentSync?
    /// Controls floated over the document's bottom edge; the text scrolls clear of them.
    var accessory: AnyView?
    /// Tools floated at the document's top-right corner.
    var controls: AnyView?

    @ObservedObject private var center = FilePreviewCenter.shared
    /// Rendered document text; highlights are located in this, not the source.
    @State private var rendered = ""
    @State private var preparedMarkdown: PreparedReviewMarkdown?
    @State private var scrollTarget: NSRange?
    /// The note being written or viewed: from a selection, a highlight click,
    /// the notes list, or "General note" (no quote, edited in the bottom bar).
    @State private var composing: FileAnnotation?
    @State private var anchor: AnnotationAnchor?
    @State private var showsNotes = false
    @State private var hoveredNote: FileAnnotation.ID?
    @State private var showsChanges = false
    @State private var changes: [FileAnnotationText.DiffLine] = []

    private struct ReviewDiffInput: Equatable, Sendable {
        let baseline: String
        let current: String
    }

    private var key: String { source.key }
    private var review: FileReview { center.review(key) }
    private var drafts: [FileAnnotation] { review.annotations.filter { $0.sentAt == nil } }
    private var sent: [FileAnnotation] { review.annotations.filter { $0.sentAt != nil } }
    private var reviewDiffInput: ReviewDiffInput? {
        guard showsNotes, let baseline = review.baseline, baseline != text else { return nil }
        return ReviewDiffInput(baseline: baseline, current: text)
    }

    var body: some View {
        VStack(spacing: 0) {
            document
                .overlay(alignment: .bottom) { accessory }
                .overlay(alignment: .top) {
                    // Text scrolling under the top tools fades out instead of colliding with them.
                    if controls != nil { ToolsTopFade() }
                }
                .overlay(alignment: .topTrailing) { controls }
            if let notice {
                Text(notice)
                    .dockFont(.compactStatus, weight: .regular)
                    .foregroundStyle(Color.dockMetadataText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .dockPadding(.horizontal, 16)
                    .dockPadding(.vertical, 6)
            }
            if isAnnotating {
                Group {
                    if let composing, composing.quote == nil {
                        AnnotationEditor(
                            annotation: composingBinding,
                            isSaved: isSaved(composing),
                            onSave: commitNote,
                            onCancel: { cancelNote() },
                            onDelete: deleteComposing
                        )
                        .transition(DockMotion.reveal(from: .bottom, reduceMotion: reduceMotion))
                    } else {
                        reviewBar
                    }
                }
                .dockPaneTint(Color.dockSurface2)
                .overlay(alignment: .top) { Color.dockBorderLight.frame(height: 0.5) }
            }
        }
        .animation(.dockEase(duration: 0.15), value: composing?.quote == nil && composing != nil)
        // Turning Annotate off keeps saved notes; it only drops the unsaved one.
        .onChange(of: isAnnotating) { _, on in
            if !on {
                cancelNote()
                showsNotes = false
            }
        }
        .onChange(of: rendered) { applyFocus() }
        .onChange(of: focus.wrappedValue) { applyFocus() }
        .task(id: isMarkdown ? text : nil) {
            guard isMarkdown, preparedMarkdown?.source != text else { return }
            let source = text
            let worker = Task.detached(priority: .userInitiated) { PreparedReviewMarkdown.prepare(source) }
            let prepared = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            preparedMarkdown = prepared
        }
        .task(id: reviewDiffInput) {
            changes = []
            guard let input = reviewDiffInput else { return }
            let result = await Task.detached(priority: .utility) {
                FileAnnotationText.lineDiff(old: input.baseline, new: input.current)
            }.value
            guard !Task.isCancelled else { return }
            changes = result
        }
    }

    // MARK: Document

    private var document: some View {
        AnnotatableDocumentView(
            text: text,
            isMarkdown: isMarkdown,
            preparedMarkdown: preparedMarkdown,
            highlights: isAnnotating ? highlights : [],
            anchor: $anchor,
            onSelect: { range, quote in if isAnnotating { select(range, quote) } },
            onOpenAnnotation: openAnnotation,
            onDismiss: popoverDismissed,
            onRendered: { text in
                rendered = text
                sync?.rendered = text
            },
            scrollTarget: scrollTarget,
            bottomInset: accessory == nil ? 0 : 56,
            topInset: controls == nil ? 0 : ToolsTopFade.reserved,
            exposeVisibleOffset: sync.map { sync in { sync.readTopOffset = $0 } },
            editor: {
                AnnotationEditor(
                    annotation: composingBinding,
                    isSaved: composing.map(isSaved) ?? false,
                    onSave: commitNote,
                    onCancel: { cancelNote() },
                    onDelete: deleteComposing
                )
                .frame(width: 320)
            }
        )
    }

    /// Drafts are numbered in document order; the same numbers label the
    /// margin markers and the notes list.
    private var numbered: [(annotation: FileAnnotation, range: NSRange)] {
        drafts.compactMap { annotation in range(of: annotation).map { (annotation, $0) } }
            .sorted { $0.range.location < $1.range.location }
    }

    private func number(of annotation: FileAnnotation) -> Int? {
        numbered.firstIndex { $0.annotation.id == annotation.id }.map { $0 + 1 }
    }

    private var highlights: [AnnotationHighlight] {
        var result = numbered.enumerated().map { index, item in
            AnnotationHighlight(
                id: item.annotation.id, range: item.range,
                style: item.annotation.id == composing?.id ? .active : .draft, number: index + 1)
        }
        for annotation in sent where !annotation.resolved {
            guard let range = range(of: annotation) else { continue }
            result.append(
                AnnotationHighlight(
                    id: annotation.id, range: range, style: annotation.id == composing?.id ? .active : .sent))
        }
        // A fresh selection being written has no saved range yet.
        if let composing, !isSaved(composing), let anchor {
            result.append(AnnotationHighlight(id: composing.id, range: anchor.range, style: .active))
        }
        return result
    }

    private func range(of annotation: FileAnnotation) -> NSRange? {
        guard let quote = annotation.quote, !rendered.isEmpty else { return nil }
        return FileAnnotationText.range(of: quote, in: rendered, near: annotation.location)
    }

    // MARK: Interaction

    private var composingBinding: Binding<FileAnnotation> {
        Binding(
            get: { composing ?? FileAnnotation(note: "") },
            // A closing popover's editor can still write back after Cancel;
            // only accept edits to the note actually being composed.
            set: { if composing?.id == $0.id { composing = $0 } }
        )
    }

    private func isSaved(_ annotation: FileAnnotation) -> Bool {
        review.annotations.contains { $0.id == annotation.id }
    }

    private func select(_ range: NSRange, _ quote: String) {
        keepComposingDraft()
        composing = FileAnnotation(quote: quote, location: range.location, note: "")
        anchor = AnnotationAnchor(range: range, annotationID: nil)
    }

    /// Finds the node's title in the rendered text: it differs from the source,
    /// so source lines can't be used. ponytail: first match wins for repeated titles.
    private func applyFocus() {
        guard let request = focus.wrappedValue, !rendered.isEmpty else { return }
        focus.wrappedValue = nil
        let string = rendered as NSString
        switch request {
        case .note(let id):
            guard let annotation = review.annotations.first(where: { $0.id == id }) else { return }
            isAnnotating = true
            // Let the highlights lay out before the popover anchors on one.
            DispatchQueue.main.async { revealNow(annotation) }
        case .reveal(let title), .comment(let title):
            let range = string.range(of: title, options: .caseInsensitive)
            guard range.location != NSNotFound else { return }
            if case .comment = request {
                isAnnotating = true
                select(range, String(string.substring(with: range).prefix(500)))
            } else {
                scrollTarget = range
            }
        }
    }

    private func openAnnotation(_ id: UUID, _ range: NSRange) {
        guard let annotation = review.annotations.first(where: { $0.id == id }) else { return }
        keepComposingDraft()
        composing = annotation
        anchor = AnnotationAnchor(range: range, annotationID: id)
    }

    /// List rows scroll to their highlight and open the popover there.
    private func reveal(_ annotation: FileAnnotation) {
        showsNotes = false
        // Let the list popover finish closing before the note's opens.
        DispatchQueue.main.async { revealNow(annotation) }
    }

    private func revealNow(_ annotation: FileAnnotation) {
        guard annotation.quote != nil else {
            keepComposingDraft()
            composing = annotation
            anchor = nil
            return
        }
        guard let range = range(of: annotation) else { return }
        openAnnotation(annotation.id, range)
    }

    private func startGeneralNote() {
        showsNotes = false
        keepComposingDraft()
        anchor = nil
        composing = FileAnnotation(note: "")
    }

    /// Click-away keeps what was typed: a non-empty note is saved as a draft.
    private func popoverDismissed() {
        keepComposingDraft()
        composing = nil
        anchor = nil
    }

    /// Empty notes are never kept.
    private func keepComposingDraft() {
        guard var annotation = composing, annotation.sentAt == nil else { return }
        annotation.note = annotation.note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !annotation.note.isEmpty else { return }
        if isSaved(annotation) { center.update(annotation, in: key) } else { center.add(annotation, to: key) }
    }

    private func commitNote() {
        keepComposingDraft()
        cancelNote()
    }

    private func cancelNote() {
        composing = nil
        anchor = nil
    }

    private func deleteComposing() {
        if let composing { center.remove(composing.id, from: key) }
        cancelNote()
    }

    // MARK: Review bar

    private var reviewBar: some View {
        HStack(spacing: 8) {
            Button {
                showsNotes.toggle()
            } label: {
                HStack(spacing: 6) {
                    DockIcon(
                        .chatCircleText, size: 14,
                        color: review.annotations.isEmpty ? Color.dockMetadataText : Color.dockAccent)
                    Text(barSummary)
                        .dockFont(.metadata, weight: .medium)
                        .foregroundStyle(review.annotations.isEmpty ? Color.dockMetadataText : Color.dockSecondaryText)
                        .lineLimit(1)
                    DockIcon(.caretUp, size: 9, color: Color.dockMetadataText)
                }
            }
            .buttonStyle(.dockSecondary)
            .help("All notes")
            .dockPopover(isPresented: $showsNotes, arrowEdge: .top) { notesList }
            Spacer(minLength: 8)
            if drafts.isEmpty {
                Button(action: addToChat) {
                    Label("Add to chat", systemImage: "arrowshape.turn.up.left")
                }
                .buttonStyle(.dockSecondary)
                .help("Reference this in the chat composer")
            } else {
                Button("Send \(drafts.count) to chat", action: sendDrafts)
                    .buttonStyle(.dockPrimary)
                    .help("Attach these notes to the chat as one revision request")
            }
        }
        .dockButtonSize(.compact)
        .dockPadding(.horizontal, 10)
        .dockPadding(.vertical, 8)
        .frame(minHeight: 44)
    }

    private var barSummary: String {
        if review.annotations.isEmpty { return "Select text to add a note" }
        var parts: [String] = []
        if !drafts.isEmpty { parts.append("\(drafts.count) note\(drafts.count == 1 ? "" : "s")") }
        if !sent.isEmpty { parts.append("\(sent.filter(\.resolved).count)/\(sent.count) addressed") }
        return parts.joined(separator: " · ")
    }

    // MARK: Notes list

    private var notesList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if review.annotations.isEmpty {
                        Text(
                            "Select any text in the document to leave a note on it. Notes collect here until you send them to the chat."
                        )
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockMetadataText)
                        .fixedSize(horizontal: false, vertical: true)
                        .dockPadding(8)
                    }
                    if !drafts.isEmpty {
                        sectionLabel("Not sent", count: drafts.count)
                        ForEach(drafts.sorted { (number(of: $0) ?? .max) < (number(of: $1) ?? .max) }) { noteRow($0) }
                    }
                    if !sent.isEmpty {
                        HStack {
                            sectionLabel("Sent", count: sent.count)
                            Spacer()
                            Button("Clear") { center.clearSent(key) }
                                .buttonStyle(.dockCompact)
                                .dockFont(.compactStatus, weight: .regular)
                                .foregroundStyle(Color.dockSecondaryText)
                                .dockPadding(.trailing, 8)
                        }
                        ForEach(sent) { noteRow($0) }
                    }
                    if !changes.isEmpty { changesSection }
                }
                .dockPadding(6)
            }
            .frame(maxHeight: 360)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Button(action: startGeneralNote) {
                    DockIconLabel("Add general note", icon: .plus)
                }
                .buttonStyle(.dockSecondary)
                Spacer()
            }
            .dockButtonSize(.compact)
            .dockPadding(10)
        }
        .frame(width: 340)
    }

    private func sectionLabel(_ title: String, count: Int? = nil) -> some View {
        DockSectionLabel(title: title, count: count)
            .dockPadding(.horizontal, 8)
            .dockPadding(.top, 8)
            .dockPadding(.bottom, 2)
    }

    /// The quote leads as a citation (what the note is about), the note follows in body type.
    private func noteRow(_ annotation: FileAnnotation) -> some View {
        let isHovered = hoveredNote == annotation.id
        let isComposing = annotation.id == composing?.id
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            noteMarker(annotation)
                .frame(width: 16, alignment: .trailing)
            VStack(alignment: .leading, spacing: 4) {
                if let quote = annotation.quote {
                    Text(quote)
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockMetadataText)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .dockPadding(.leading, 8)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(Color.dockBorderStrong).frame(width: 1)
                        }
                } else {
                    Text("General note")
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockMetadataText)
                }
                Text(annotation.note)
                    .dockFont(.body)
                    .foregroundStyle(annotation.resolved ? Color.dockSecondaryText : Color.dockPrimaryText)
                    .strikethrough(annotation.resolved, color: Color.dockMetadataText)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if annotation.sentAt == nil {
                Button {
                    center.remove(annotation.id, from: key)
                } label: {
                    DockIcon(.trash, size: 13, color: Color.dockMetadataText)
                }
                .buttonStyle(.dockHover)
                .help("Delete note")
                .accessibilityLabel("Delete note")
            }
        }
        .dockPadding(.horizontal, 8)
        .dockPadding(.vertical, 8)
        .background(
            isComposing ? Color.dockAccent.opacity(0.12) : isHovered ? Color.dockSurface2 : Color.clear,
            in: RoundedRectangle(cornerRadius: DockLayout.controlRadius - 1, style: .continuous)
        )
        .contentShape(Rectangle())
        .onHover { hoveredNote = $0 ? annotation.id : (hoveredNote == annotation.id ? nil : hoveredNote) }
        .dockTapAction { reveal(annotation) }
        .help(annotation.quote == nil ? "Edit note" : "Show in document")
    }

    /// Draft numbers match the marks in the document; sent notes show whether they were addressed.
    @ViewBuilder
    private func noteMarker(_ annotation: FileAnnotation) -> some View {
        if let number = number(of: annotation) {
            Text("\(number)")
                .dockFont(.metadata, weight: .semibold)
                .monospacedDigit()
                .foregroundStyle(Color.dockAccent)
        } else if annotation.sentAt != nil {
            DockIcon(
                annotation.resolved ? .checkCircle : .clock, size: 13,
                color: annotation.resolved ? Color.dockAccent : Color.dockMetadataText
            )
            .help(
                annotation.resolved
                    ? "Addressed: the text this note quoted has changed since you sent it."
                    : "Sent to Hermes. The quoted text hasn’t changed yet.")
        } else {
            DockIcon(.notePencil, size: 13, color: Color.dockMetadataText)
        }
    }

    private var changesSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                showsChanges.toggle()
            } label: {
                HStack(spacing: 6) {
                    Text("CHANGES SINCE REVIEW · \(changes.count) LINES").dockFont(.sectionLabel)
                    DockIcon(showsChanges ? .caretDown : .caretRight, size: 9, color: Color.dockMetadataText)
                }
                .foregroundStyle(Color.dockMetadataText)
            }
            .buttonStyle(.dockHover)
            .dockPadding(.horizontal, 8)
            .dockPadding(.top, 8)
            if showsChanges {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(changes.enumerated()), id: \.offset) { _, line in
                        Text("\(String(line.sign)) \(line.text)")
                            .dockFont(.compactStatus, weight: .regular, design: .monospaced)
                            .foregroundStyle(line.sign == "+" ? Color.dockSuccess : Color.dockDestructive)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .textSelection(.enabled)
                .dockPadding(.horizontal, 8)
            }
        }
    }

    // MARK: Sending

    private func sendDrafts() {
        keepComposingDraft()
        cancelNote()
        guard !drafts.isEmpty else { return }
        attach(
            ChatContext(
                id: "review:\(key):\(UUID().uuidString)",
                title: "\(drafts.count) note\(drafts.count == 1 ? "" : "s") · \(source.title)",
                body: source.prompt(drafts)
            ))
        center.markSent(key, baseline: text)
    }

    private func addToChat() {
        attach(ChatContext(id: "ref:\(key)", title: source.title, body: source.referenceBody))
    }

    /// Preview tabs belong to the session they were opened in, so notes go to its chat.
    private func attach(_ context: ChatContext) { model.attachChatContext(context) }
}

extension DockModel {
    /// Adds a context chip to the composer once and focuses it; never sends.
    func attachChatContext(_ context: ChatContext) {
        if !attachedContexts.contains(where: { $0.id == context.id }) { attachedContexts.append(context) }
        requestComposerFocus()
    }
}

/// The note editor shown in the selection popover (and the bottom bar for
/// general notes). Sent notes are read-only: they're already with Hermes.
private struct AnnotationEditor: View {
    @Binding var annotation: FileAnnotation
    let isSaved: Bool
    let onSave: () -> Void
    let onCancel: () -> Void
    let onDelete: () -> Void
    @FocusState private var isFocused: Bool

    private var isSent: Bool { annotation.sentAt != nil }
    private var canSave: Bool { !annotation.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            quoteHeader
            if isSent {
                sentBody
            } else {
                noteField
                footer
            }
        }
        .dockPadding(14)
        .onAppear {
            // Popover content attaches to its window a beat after appearing.
            DispatchQueue.main.async { isFocused = !isSent }
        }
    }

    @ViewBuilder
    private var quoteHeader: some View {
        if let quote = annotation.quote {
            HStack(alignment: .top, spacing: 8) {
                DockIcon(.quotes, size: 12, color: .dockAccent)
                    .dockPadding(.top, 1)
                Text(quote)
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .dockPadding(10)
            .background(
                Color.dockAccent.opacity(0.07),
                in: RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous))
        } else {
            Text("GENERAL NOTE").dockFont(.sectionLabel).foregroundStyle(Color.dockMetadataText)
        }
    }

    private var sentBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(annotation.resolved ? "Addressed" : "Sent")
                .dockFont(.compactStatus, weight: .regular)
                .foregroundStyle(Color.dockMetadataText)
            if !annotation.note.isEmpty {
                Text(annotation.note)
                    .dockFont(.body)
                    .foregroundStyle(Color.dockPrimaryText)
                    .textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button("Done", action: onCancel).buttonStyle(.dockSecondary)
            }
            .dockButtonSize(.compact)
        }
    }

    private var noteField: some View {
        TextField(placeholder, text: $annotation.note, axis: .vertical)
            .textFieldStyle(.plain)
            .dockFont(.body)
            .foregroundStyle(Color.dockPrimaryText)
            .lineLimit(3...8)
            .focused($isFocused)
            .dockPadding(10)
            .dockWell(stroke: isFocused ? Color.dockBorderStrong : nil)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if isSaved {
                Button(action: onDelete) {
                    DockIcon(.trash, size: 13, color: .dockDestructive)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.dockHover)
                .help("Delete note")
                .accessibilityLabel("Delete note")
            } else {
                Text("⌘↩ to save")
                    .dockFont(.compactStatus, weight: .regular)
                    .foregroundStyle(Color.dockMetadataText)
            }
            Spacer()
            Button("Cancel", action: onCancel)
                .buttonStyle(.dockSecondary)
                .keyboardShortcut(.cancelAction)
            Button(isSaved ? "Save" : "Add note", action: onSave)
                .buttonStyle(.dockPrimary)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!canSave)
        }
        .dockButtonSize(.compact)
    }

    private var placeholder: String {
        annotation.quote == nil
            ? "What should change overall?"
            : "e.g. remove this, add a step here, change it to…"
    }
}
