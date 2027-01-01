import AppKit
import SwiftUI

/// Used by local Git, PRs, and attachment review; never exposes save callbacks.
struct SharedDiffView: View {
    let patch: String
    let path: String
    var preferredSplit = false
    var wraps = true
    var wordDiffs = true
    var onComment: ((DiffLine) -> Void)?
    var reviewAccessory: AnyView?
    var contextLoader: ((Int) async throws -> String)?
    var blameLoader: ((DiffDocument) async -> DiffBlame)?
    var projectPath: String?
    var reveal: DiffSearchMatch?
    @State private var hunkTarget: DiffSearchMatch?
    @State private var workingHTML: String?
    @State private var expanded = false
    @State private var availableWidth: CGFloat = 0
    var comparison: DiffComparisonIdentity?
    var owningSession: HermesSession?
    var expandedPresentation = false
    @StateObject private var state: DiffReviewState

    init(
        patch: String, path: String, preferredSplit: Bool = false, wraps: Bool = true, wordDiffs: Bool = true,
        onComment: ((DiffLine) -> Void)? = nil, contextLoader: ((Int) async throws -> String)? = nil,
        projectPath: String? = nil, reveal: DiffSearchMatch? = nil, expandedPresentation: Bool = false,
        owningSession: HermesSession? = nil, comparison: DiffComparisonIdentity? = nil,
        revisionNotes: RevisionNoteStore? = nil, state: DiffReviewState? = nil, reviewAccessory: AnyView? = nil,
        blameLoader: ((DiffDocument) async -> DiffBlame)? = nil
    ) {
        self.patch = patch
        self.path = path
        self.preferredSplit = preferredSplit
        self.wraps = wraps
        self.wordDiffs = wordDiffs
        self.onComment = onComment
        self.reviewAccessory = reviewAccessory
        self.contextLoader = contextLoader
        self.blameLoader = blameLoader
        self.projectPath = projectPath
        self.reveal = reveal
        self.expandedPresentation = expandedPresentation
        self.owningSession = owningSession
        self.comparison = comparison
        _state = StateObject(wrappedValue: state ?? DiffReviewState(revisionNotes: revisionNotes))
    }
    @Environment(\.dismiss) private var dismiss
    @Environment(\.expandedReviewRouter) private var expandedRouter
    @Environment(\.chatContextRouter) private var router
    @Environment(\.revisionNotesInHeader) private var notesInHeader
    private var sourceIdentity: String {
        let document = state.document(path: path, patch: patch)
        return comparison?.documentID(document) ?? document.identity
    }
    /// Narrowest pane where two wrapped code columns stay readable.
    static let minimumSplitWidth: CGFloat = 520
    private var rulerWidth: CGFloat {
        guard hunks.count > 1 else { return 0 }
        return availableWidth >= 640 && workingHTML == nil ? 76 : 24
    }
    private var canSplit: Bool {
        let width = availableWidth - rulerWidth
        return document.supportsSplitView && (workingHTML == nil ? width : width / 2) >= Self.minimumSplitWidth
    }

    private var document: DiffDocument { state.document(path: path, patch: state.contextPatch ?? patch) }

    private var viewportIdentity: String {
        let owner = owningSession ?? state.owner
        let session =
            owner.map { WorkspaceIdentity.session(profileID: $0.profileID, sessionID: $0.id) } ?? router?.model.map {
                WorkspaceIdentity.session($0)
            } ?? "local"
        return session + ":diff:" + (projectPath ?? "") + ":" + path
    }
    var body: some View {
        Group {
            if expandedPresentation {
                DockExpandedPage(
                    title: (path as NSString).lastPathComponent, subtitle: (path as NSString).deletingLastPathComponent,
                    help: path
                ) {
                    if let expandedRouter { expandedRouter.close() } else { dismiss() }
                } content: {
                    review
                }
            } else {
                review
            }
        }
        .background(Color.dockCanvas)
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            availableWidth = $0
        }
        .onAppear {
            if state.owner == nil { state.owner = owningSession ?? router?.model?.workflowSession }
            state.activeSourceIdentity = sourceIdentity
            state.revisionNotes.register(path: path, identity: sourceIdentity)
        }
        .onChange(of: sourceIdentity) { _, value in
            workingHTML = nil
            state.resetBlame()
            state.activeSourceIdentity = value
            state.contextPatch = nil
            state.contextLines = 3
            state.contextError = nil
            state.revisionNotes.register(path: path, identity: value)
        }
        .task(id: viewportIdentity) {
            let identity = viewportIdentity
            if state.viewport.activeKey != identity {
                state.viewport.activeKey = identity
                if let saved = WorkspacePresentationStore.shared.loadReferences(
                    DiffViewportMetadata.self, identity: identity), saved.comparison == document.identity
                {
                    state.viewport.restore(saved)
                    state.objectWillChange.send()
                }
            }
            state.viewport.changed = { metadata in
                WorkspacePresentationStore.shared.saveReferences(metadata, identity: identity)
            }
        }
        .onDisappear {
            WorkspacePresentationStore.shared.saveReferences(state.viewport.metadata, identity: viewportIdentity)
        }
        .onChange(of: preferredSplit) { _, _ in state.splitOverride = nil }
        .onChange(of: reveal) { _, _ in hunkTarget = nil }
        .onChange(of: document.identity) { _, _ in hunkTarget = nil }
        .onChange(of: state.revisionNotes.revisit, initial: true) { _, id in
            guard let id, let note = state.notes.first(where: { $0.id == id && $0.path == path }) else { return }
            state.revisionNotes.revisit = nil
            guard !document.isTruncated,
                let match = note.anchorWindow?.unique(note.selection, in: document.lines), let first = match.first
            else {
                state.contextError =
                    "No unique location. Select new lines to re-anchor this note:\n" + note.selection.excerpt
                return
            }
            state.contextError = nil
            jump(first.index)
        }
        .onChange(of: patch) { _, _ in
            state.contextPatch = nil
            state.contextLines = 3
            state.contextError = nil
        }
        .dockSheet(isPresented: $expanded) { expandedContent.modifier(ReviewSheetContext()) }
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 0) {
            toolbar(isExpanded: expandedPresentation)
            if let notice = document.fileNotice {
                Text(notice).dockFont(.body).foregroundStyle(Color.dockSecondaryText).dockPadding(12)
            }
            HStack(spacing: 0) {
                canvas
                if rulerWidth > 0 {
                    DiffOverviewRuler(
                        document: document, notes: Set(noteMarks.flatMap(\.lineIndexes)),
                        target: activeReveal?.lineIndex, jump: jump
                    ).frame(width: rulerWidth).id(document.identity)
                }
                if let workingHTML {
                    VStack {
                        Text("Working copy · scripts and network disabled").dockFont(.metadata)
                        WorkingCopyPreview(html: workingHTML).id(workingHTML)
                    }.frame(maxWidth: .infinity)
                }
            }
            .frame(
                minHeight: expandedPresentation
                    ? (reviewAccessory == nil ? 400 : 120)
                    : min(520, max(100, CGFloat(document.lines.count) * 21 + 20)),
                maxHeight: expandedPresentation
                    ? .infinity : min(520, max(100, CGFloat(document.lines.count) * 21 + 20)))
            if let reviewAccessory {
                if expandedPresentation {
                    ViewThatFits(in: .vertical) {
                        reviewAccessory
                        ScrollView { reviewAccessory }
                    }.frame(maxHeight: 320).layoutPriority(1)
                } else {
                    reviewAccessory
                }
            }
            if document.isTruncated {
                Text("Partial diff · search covers loaded content only").dockFont(.metadata).foregroundStyle(
                    Color.dockWarning
                ).dockPadding(8)
            }
            if document.missingFinalNewline {
                Text("Missing final newline").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                    .dockPadding(8)
            }
            if let contextError = state.contextError {
                Text(contextError).dockFont(.body).foregroundStyle(Color.dockWarning).dockPadding(8)
            }
        }
    }

    private var expandedContent: some View {
        SharedDiffView(
            patch: patch, path: path, preferredSplit: preferredSplit, wraps: wraps, wordDiffs: wordDiffs,
            onComment: onComment, contextLoader: contextLoader, projectPath: projectPath, reveal: reveal,
            expandedPresentation: true, owningSession: owningSession, comparison: comparison, state: state,
            reviewAccessory: reviewAccessory, blameLoader: blameLoader)
    }
    private var toolbarStyle: DockThemePalette { DockThemePalette(theme: DockThemeRuntime.current) }

    private func toolbar(isExpanded: Bool = false) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                reviewControls
                Spacer(minLength: 0)
                noteButton
                expandControl(isExpanded: isExpanded)
            }
            DockChipFlow(spacing: 8) {
                reviewControls
                noteButton
                expandControl(isExpanded: isExpanded)
            }
        }.dockFont(.body)
            .dockPadding(.horizontal, 12).dockPadding(.vertical, 6)
            .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: DockLayout.hairline) }
    }
    @ViewBuilder private var reviewControls: some View {
        HStack(spacing: 2) {
            DockTabButton(title: "Unified", isSelected: !canSplit || !(state.splitOverride ?? preferredSplit)) {
                state.splitOverride = false
            }
            DockTabButton(title: "Split", isSelected: canSplit && (state.splitOverride ?? preferredSplit)) {
                state.splitOverride = true
            }
            .disabled(!canSplit)
            .help(
                !document.supportsSplitView
                    ? "This diff has only one side to display"
                    : canSplit ? "Compare before and after side by side" : "Widen the review to compare side by side")
        }
        .dockTabTrack()
        .accessibilityElement(children: .contain).accessibilityLabel("Diff layout")
        Color.dockBorderLight.frame(width: DockLayout.hairline, height: 18)
        DockIconButton(
            icon: .textAlignLeft, label: "Wrap long lines", isOn: state.wrapsOverride ?? wraps,
            style: toolbarStyle
        ) {
            state.wrapsOverride = !(state.wrapsOverride ?? wraps)
        }
        DockIconButton(
            icon: .gitCommit, label: state.showsBlame ? "Hide git blame" : "Show git blame",
            isOn: state.showsBlame, isBusy: state.loadingBlame, style: toolbarStyle
        ) {
            let captured = document
            state.toggleBlame(loader: blameLoader.map { loader in { await loader(captured) } })
        }
        if state.showsBlame, let reason = state.blame.reason {
            Text(reason).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
        }
        if hunks.count > 1 {
            HStack(spacing: 2) {
                ForEach([false, true], id: \.self) { forward in
                    DockIconButton(
                        icon: forward ? .caretDown : .caretUp, label: forward ? "Next hunk" : "Previous hunk",
                        style: toolbarStyle
                    ) {
                        step(forward)
                    }
                }
            }

        }
        DockIconButton(icon: .magnifyingGlass, label: "Find in diff", style: toolbarStyle) {
            state.findRequest += 1
        }
        if let projectPath, projectPath.hasPrefix("/"),
            ["html", "htm"].contains((path as NSString).pathExtension.lowercased())
        {
            WorkingCopyControl(root: projectPath, path: path, preview: $workingHTML).id(projectPath + "/" + path)
        }
        if let contextLoader {
            DockIconButton(
                icon: .rowsPlusTop, label: state.contextLines >= 200 ? "Context limit reached" : "Load more context",
                isBusy: state.loadingContext, style: toolbarStyle
            ) {
                state.loadingContext = true
                let count = min(200, state.contextLines + 20)
                let captured = sourceIdentity
                Task { @MainActor in
                    defer { state.loadingContext = false }
                    do {
                        let loaded = try await contextLoader(count)
                        guard state.activeSourceIdentity == captured else { return }
                        state.contextPatch = loaded
                        state.contextLines = count
                        state.contextError = nil
                    } catch { state.contextError = error.localizedDescription }
                }
            }.disabled(state.loadingContext || state.contextLines >= 200)
            if state.contextPatch != nil {
                DockIconButton(icon: .arrowsInLineVertical, label: "Collapse extra context", style: toolbarStyle) {
                    state.contextPatch = nil
                    state.contextLines = 3
                    state.contextError = nil
                }.disabled(state.loadingContext)
            }
        }
    }
    @ViewBuilder private func expandControl(isExpanded: Bool) -> some View {
        if !isExpanded {
            DockIconButton(icon: .arrowsOutSimple, label: "Expand review", style: toolbarStyle) {
                if expandedRouter?.present(expandedContent) != true { expanded = true }
            }
        }
    }

    private var hunks: [DiffHunkMap.Hunk] { document.hunkMap.hunks }

    private var activeReveal: DiffSearchMatch? {
        if let hunkTarget, hunkTarget.path == path { return hunkTarget }
        return reveal
    }

    private func step(_ forward: Bool) {
        let current = document.hunkMap.containing(activeReveal?.lineIndex)
        if let hunk = reviewStep(hunks, current: current, forward: forward) { jump(hunk.id) }
    }

    private func jump(_ line: Int) {
        guard state.pendingNote == nil else { return }
        hunkTarget = DiffSearchMatch(
            path: path, lineIndex: line, range: NSRange(location: 0, length: 0), request: UUID())
        if let hunk = document.hunkMap.containing(line), hunk.id == line {
            AccessibilityNotification.Announcement("Change \(hunk.number) of \(hunks.count)").post()
        }
    }

    private var canvas: some View {
        GeometryReader { geometry in
            NativeDiffCanvas(
                document: document,
                split: (state.splitOverride ?? preferredSplit) && geometry.size.width >= Self.minimumSplitWidth,
                wraps: state.wrapsOverride ?? wraps, wordDiffs: wordDiffs, findRequest: state.findRequest,
                reveal: activeReveal, viewport: state.viewport,
                blame: state.showsBlame ? state.blame : DiffBlame(),
                onNote: { selection in
                    state.beginNote(
                        selection: selection, documentID: sourceIdentity, path: path, comparison: comparison,
                        lines: document.lines)
                }, onComment: commentAction,
                noteMarks: noteMarks,
                stepChange: step,
                onEditNote: { id in
                    guard let note = state.notes.first(where: { $0.id == id }) else { return false }
                    state.editNote(note)
                    return true
                },
                noteEditor: { close in
                    let generation = state.noteGeneration
                    return DiffNoteEditor(
                        view: AnyView(RevisionNotePopover(state: state, close: close)),
                        dismissed: { state.cancelNote(generation: generation) })
                }
            ).clipped()
        }
    }

    private var commentAction: ((DiffLine) -> Void)? {
        guard let onComment else { return nil }
        let captured = sourceIdentity
        return { line in
            guard state.activeSourceIdentity == captured else {
                state.contextError = "The comparison changed. Select a line in the refreshed diff before commenting."
                return
            }
            let original = state.document(path: path, patch: patch)
            guard
                original.lines.contains(where: { candidate in
                    (line.newLine != nil && candidate.newLine == line.newLine)
                        || (line.newLine == nil && line.oldLine != nil && candidate.oldLine == line.oldLine)
                })
            else {
                state.contextError = "Only lines in the captured diff can receive GitHub review comments."
                return
            }
            onComment(line)
        }
    }

    /// Notes drawn on this file's lines. Expanded context renumbers rows, so marks wait for the captured patch.
    private var noteMarks: [DiffNoteMark] {
        guard state.contextPatch == nil else { return [] }
        return state.notes.filter { $0.path == path && $0.documentID == sourceIdentity }.map {
            DiffNoteMark(id: $0.id, lineIndexes: Set($0.selection.lines.map(\.index)), side: $0.selection.side)
        }
    }

    @ViewBuilder private var noteButton: some View {
        if !notesInHeader {
            RevisionNotesButton(store: state.revisionNotes, canSend: router?.model != nil, locate: nil) { destination in
                guard let router else { return }
                router.attachRevisionNotes(
                    state.revisionNotes.chatContext(
                        repository: comparison?.repository ?? projectPath ?? "Captured comparison",
                        projectPath: projectPath), store: state.revisionNotes, currentSession: state.owner,
                    destination: destination)
            }
        }
    }
}
