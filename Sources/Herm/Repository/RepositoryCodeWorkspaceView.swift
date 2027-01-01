import AppKit
import CryptoKit
import SwiftUI

struct RepositoryEditorDraft: Equatable {
    var text: String
    private(set) var savedContents: String

    init(_ contents: String) {
        text = contents
        savedContents = contents
    }

    var isDirty: Bool { text != savedContents }

    mutating func receive(_ contents: String) {
        guard !isDirty else { return }
        text = contents
        savedContents = contents
    }

    mutating func didSave(_ snapshot: String) { savedContents = snapshot }
}

@MainActor
final class RepositoryEditorDraftStore {
    static let shared = RepositoryEditorDraftStore()
    struct Key: Hashable {
        let repositoryPath: String
        let filePath: String
    }
    private var drafts: [Key: RepositoryEditorDraft] = [:]

    func draft(for key: Key) -> RepositoryEditorDraft? { drafts[key] }
    func save(_ draft: RepositoryEditorDraft, for key: Key) {
        drafts[key] = draft.isDirty ? draft : nil
    }
}

/// Single-file code viewer/editor used by the Explorer and Changes surfaces:
/// breadcrumb header with editor actions, a gutter with line numbers and
/// toggleable git blame, inline blame for the caret line, and a status bar.
struct RepositoryCodeWorkspaceView: View {
    let repositoryPath: String
    let document: RepositoryFileDocument
    let onClose: () -> Void
    let onSave: (String, String) async -> Bool
    /// Standalone panes fill their container and omit the card chrome and back button.
    var isStandalonePane = false

    @AppStorage("codeWorkspace.showsBlame") private var showsBlame = true
    private let startingLine: Int?
    @AppStorage private var wrapsLines: Bool
    @AppStorage private var readingLine: Int
    @State private var draft: RepositoryEditorDraft
    @State private var blameState: BlameState = .loading
    @State private var hover: CodeEditorBlameHover?
    @State private var cursor = CodeEditorCursor()
    @AppStorage private var prefersSource: Bool
    @State private var forceSource: Bool
    private var previewKind: FilePreviewKind? { FilePreviewKind(path: document.path) }
    private var isPreviewing: Bool { previewKind?.hasSourceToggle == true && !(prefersSource || forceSource) }
    @State private var findRequest = 0
    @State private var githubRemote: GitHubRepositoryReference?
    @State private var isSaving = false
    @State private var saveError: String?
    @State private var showsDiscardConfirmation = false

    private enum BlameState: Equatable {
        case loading
        case loaded(RepositoryBlameDocument)
        case unavailable(String)
    }

    init(
        repositoryPath: String, document: RepositoryFileDocument, startingLine: Int? = nil, readingScope: String? = nil,
        onClose: @escaping () -> Void,
        onSave: @escaping (String, String) async -> Bool, isStandalonePane: Bool = false
    ) {
        self.startingLine = startingLine
        let key = SHA256.hash(data: Data(((readingScope ?? repositoryPath) + "\0" + document.path).utf8)).map {
            String(format: "%02x", $0)
        }.joined()
        _wrapsLines = AppStorage(
            wrappedValue: UserDefaults.standard.object(forKey: "codeWorkspace.wrapsLines") as? Bool ?? true,
            "codeWorkspace.wrap.\(key)")
        _readingLine = AppStorage(wrappedValue: 0, "codeWorkspace.line.\(key)")
        _prefersSource = AppStorage(wrappedValue: false, "codeWorkspace.source.\(key)")
        _forceSource = State(initialValue: startingLine != nil)
        self.repositoryPath = repositoryPath
        self.document = document
        self.onClose = onClose
        self.onSave = onSave
        self.isStandalonePane = isStandalonePane
        _draft = State(initialValue: RepositoryEditorDraft(document.contents))
    }

    private var draftKey: RepositoryEditorDraftStore.Key {
        .init(repositoryPath: repositoryPath, filePath: document.path)
    }
    private var hasUnsavedChanges: Bool { draft.isDirty }
    private var language: CodeLanguage { CodeLanguage(path: document.path) }

    /// Blame maps saved line numbers, so it pauses while the draft diverges.
    private var activeBlame: RepositoryBlameDocument? {
        guard !hasUnsavedChanges, case .loaded(let blame) = blameState else { return nil }
        return blame
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Color.dockBorderLight.frame(height: DockLayout.hairline)
            FileDocumentPreview(
                kind: previewKind, text: draft.text,
                showsSource: Binding(
                    get: { prefersSource || forceSource },
                    set: {
                        forceSource = false
                        prefersSource = $0
                    })
            ) {
                editor
            }.id(document.path)
            if let saveError {
                DockIconLabel(saveError, icon: .warning)
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockWarning)
                    .dockPadding(.horizontal, 12)
                    .dockPadding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.dockWarning.opacity(0.08))
            }
            Color.dockBorderLight.frame(height: DockLayout.hairline)
            if !isPreviewing { statusBar }
        }
        .background(Color.dockCanvas)
        .clipShape(RoundedRectangle(cornerRadius: isStandalonePane ? 0 : DockLayout.paneRadius + 4, style: .continuous))
        .overlay {
            if !isStandalonePane {
                RoundedRectangle(cornerRadius: DockLayout.paneRadius + 4, style: .continuous)
                    .stroke(Color.dockBorderStrong, lineWidth: DockLayout.hairline)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .confirmationDialog("Discard unsaved changes?", isPresented: $showsDiscardConfirmation) {
            Button("Discard Changes", role: .destructive) {
                draft.text = draft.savedContents
                RepositoryEditorDraftStore.shared.save(draft, for: draftKey)
                onClose()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your edits to \(document.path) have not been saved.")
        }
        .task(id: document.id) {
            if let saved = RepositoryEditorDraftStore.shared.draft(for: draftKey) { draft = saved }
            await loadBlame()
            githubRemote = await RepositoryService.githubRemote(path: repositoryPath)
        }
        .onChange(of: document.contents) { _, contents in
            draft.receive(contents)
        }
        .onChange(of: draft) { _, value in RepositoryEditorDraftStore.shared.save(value, for: draftKey) }
        .onDisappear {
            if !isPreviewing { readingLine = cursor.line }
            RepositoryEditorDraftStore.shared.save(draft, for: draftKey)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 2) {
            if !isStandalonePane {
                toolbarButton(.caretLeft, help: "Back to files (Esc)", tipEdge: .trailing, action: requestClose)
                    .keyboardShortcut(.escape, modifiers: [])
            }
            ExplorerFileIcon(path: document.path, size: 13)
                .dockPadding(.leading, isStandalonePane ? 6 : 0)
                .dockPadding(.trailing, 6)
            breadcrumbs
            if hasUnsavedChanges {
                Circle()
                    .fill(Color.dockPrimaryText.opacity(0.75))
                    .frame(width: 7, height: 7)
                    .dockPadding(.leading, 6)
                    .help("Unsaved changes")
                    .accessibilityLabel("Unsaved changes")
            }
            Spacer(minLength: 8)
            if !isPreviewing {
                toolbarButton(
                    .gitCommit, help: showsBlame ? "Hide git blame" : "Show git blame (who last changed each line)",
                    isOn: showsBlame
                ) {
                    showsBlame.toggle()
                }
                .accessibilityValue(showsBlame ? "On" : "Off")
                toolbarButton(
                    .textAlignLeft, help: wrapsLines ? "Turn off word wrap" : "Wrap long lines", isOn: wrapsLines
                ) {
                    wrapsLines.toggle()
                }
                toolbarButton(.magnifyingGlass, help: "Find in file (⌘F)") { findRequest += 1 }
            }
            moreMenu
            toolbarButton(
                isSaving ? .dotsThree : .floppyDisk, help: isSaving ? "Saving…" : "Save (⌘S)",
                tint: hasUnsavedChanges ? .dockAccent : nil, action: save
            )
            .keyboardShortcut("s", modifiers: .command)
            .disabled(!hasUnsavedChanges || isSaving)
        }
        .dockPadding(.horizontal, 6)
        .frame(height: ExplorerWorkspaceMetrics.headerHeight)
    }

    private var breadcrumbs: some View {
        let components = document.path.split(separator: "/").map(String.init)
        return HStack(spacing: 3) {
            ForEach(Array(components.enumerated()), id: \.offset) { index, component in
                if index > 0 {
                    DockIcon(.caretRight)
                        .dockFont(size: 8, weight: .semibold)
                        .foregroundStyle(Color.dockMetadataText)
                }
                Text(component)
                    .dockFont(.body, weight: index == components.count - 1 ? .semibold : .regular)
                    .foregroundStyle(index == components.count - 1 ? Color.dockPrimaryText : Color.dockSecondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(index == components.count - 1 ? 1 : 0)
            }
        }
        .help(document.path)
    }

    private var moreMenu: some View {
        DockMenu {
            Button("Copy Relative Path", icon: .copy) { copy(document.path) }
            Button("Copy Path", icon: .copy) { copy(absoluteURL?.path ?? document.path) }
            Divider()
            Button("Reveal in Finder", icon: .folderOpen) { absoluteURL.map { ExternalOpen.reveal([$0]) } }
            Button("Open in Default App", icon: .arrowSquareOut) { absoluteURL.map(ExternalOpen.open) }
            if let githubRemote {
                Button("Open on GitHub", icon: .githubLogo) { ExternalOpen.open(githubFileURL(githubRemote)) }
            }
            Divider()
            Toggle("Git blame", isOn: $showsBlame)
            Button("Reload Blame", icon: .arrowClockwise) { Task { await loadBlame() } }
            if hasUnsavedChanges {
                Button("Revert Unsaved Changes", icon: .arrowCounterClockwise, role: .destructive) {
                    draft.text = draft.savedContents
                }
            }
        } label: {
            ExplorerToolbarIcon(icon: .dotsThree)
        }
        // `.borderlessButton` drops custom-shape labels on macOS.
        .buttonStyle(.dockHover)
        .fixedSize()
        .dockHoverTip("More file actions", edge: .leading)
        .accessibilityLabel("More file actions")
    }

    private func toolbarButton(
        _ icon: Ph, help: String, isOn: Bool? = nil, tint: Color? = nil, tipEdge: Edge = .leading,
        action: @escaping () -> Void
    ) -> some View {
        ExplorerToolbarButton(icon: icon, help: help, isOn: isOn, tint: tint, tipEdge: tipEdge, action: action)
    }

    // MARK: Editor

    private var editor: some View {
        GeometryReader { proxy in
            CodeEditor(
                text: $draft.text,
                filePath: document.path,
                blame: activeBlame,
                showsBlameGutter: showsBlame,
                wrapsLines: wrapsLines,
                findRequest: findRequest, startingLine: startingLine ?? readingLine,
                onCursorChange: { cursor = $0 },
                onHoverBlame: { hover = $0 },
                commitURL: { commit in githubRemote.map { $0.webURL.appendingPathComponent("commit/\(commit.hash)") } }
            )
            .overlay(alignment: .topLeading) {
                if let hover {
                    blameCard(hover.line)
                        .offset(
                            x: CodeGutterView.blameWidth + 6,
                            y: hover.y > proxy.size.height - 150 ? max(0, hover.y - 130) : hover.y + 20
                        )
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
        }
        .frame(minHeight: isStandalonePane ? nil : 240)
    }

    private func blameCard(_ line: RepositoryBlameLine) -> some View {
        let commit = line.commit
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(commit.isUncommitted ? "?" : String(commit.author.prefix(1)).uppercased())
                    .dockFont(.metadata, weight: .bold)
                    .foregroundStyle(Color.dockOnAccentText)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(commit.isUncommitted ? DockCategoryTone.modified.fill : Color.dockAccent))
                VStack(alignment: .leading, spacing: 1) {
                    Text(commit.isUncommitted ? "Not committed yet" : commit.author)
                        .dockFont(.body, weight: .semibold)
                        .foregroundStyle(Color.dockPrimaryText)
                    if let date = commit.authoredAt, !commit.isUncommitted {
                        Text(
                            "\(HumanDateFormatting.relative(date)) · \(date.formatted(date: .abbreviated, time: .shortened))"
                        )
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockSecondaryText)
                    }
                }
            }
            if !commit.isUncommitted {
                Text(commit.summary)
                    .dockFont(.body)
                    .foregroundStyle(Color.dockPrimaryText)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    DockIcon(.gitCommit).dockFont(.metadata)
                    DockCommitIdentifier(revision: commit.hash, length: 8)
                    Spacer(minLength: 0)
                    Text("Right-click for actions").dockFont(.compactStatus, weight: .regular)
                }
                .foregroundStyle(Color.dockMetadataText)
            }
        }
        .dockPadding(12)
        .frame(width: 280, alignment: .leading)
        .dockHUDPanel()
    }

    // MARK: Status bar

    private var statusBar: some View {
        HStack(spacing: 14) {
            blameStatus
            Spacer(minLength: 8)
            Text(
                cursor.selectedCharacters > 0
                    ? "Ln \(cursor.line), Col \(cursor.column) (\(cursor.selectedCharacters) selected)"
                    : "Ln \(cursor.line), Col \(cursor.column)")
            Text("\(cursor.lineCount) lines")
            Text(ByteCountFormatter.string(fromByteCount: Int64(document.byteCount), countStyle: .file))
            Text("UTF-8")
            Text(language.name)
        }
        .dockFont(.metadata)
        .foregroundStyle(Color.dockMetadataText)
        .lineLimit(1)
        .dockPadding(.horizontal, 12)
        .frame(height: 26)
        .dockPaneTint(Color.dockSurface2.opacity(0.5))
    }

    @ViewBuilder
    private var blameStatus: some View {
        switch blameState {
        case .loading:
            HStack(spacing: 5) {
                DockLoadingIndicator().controlSize(.mini)
                Text("Loading blame…")
            }
        case .unavailable(let reason):
            DockIconLabel("No blame", icon: .gitCommit).help(reason)
        case .loaded(let blame):
            if hasUnsavedChanges {
                DockIconLabel("Blame paused while editing", icon: .gitCommit)
            } else {
                DockIconLabel("\(Set(blame.lines.map(\.commit.hash)).count) commits", icon: .gitCommit)
                    .help("Hover the blame column for details")
            }
        }
    }

    // MARK: Actions

    private var absoluteURL: URL? {
        RepositoryService.documentURL(repositoryPath: repositoryPath, filePath: document.path)
    }

    private func githubFileURL(_ remote: GitHubRepositoryReference) -> URL {
        remote.webURL.appendingPathComponent("blob/HEAD/\(document.path)")
    }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    private func loadBlame() async {
        blameState = .loading
        let requested = document.id
        let result = await RepositoryService.blame(path: repositoryPath, filePath: document.path)
        guard requested == document.id else { return }
        switch result {
        case .available(let blame): blameState = .loaded(blame)
        case .unavailable(let reason): blameState = .unavailable(reason)
        }
    }

    private func save() {
        guard hasUnsavedChanges, !isSaving else { return }
        isSaving = true
        saveError = nil
        let snapshot = draft.text
        let expected = draft.savedContents
        Task {
            let succeeded = await onSave(snapshot, expected)
            isSaving = false
            if succeeded {
                draft.didSave(snapshot)
                await loadBlame()
            } else {
                saveError = "Could not save: the file changed on disk or is unavailable. Your edits are preserved."
            }
        }
    }

    private func requestClose() {
        if hasUnsavedChanges { showsDiscardConfirmation = true } else { onClose() }
    }
}

/// File-type glyph with a language tint, shared by the tree and editor header.
struct ExplorerFileIcon: View {
    let path: String
    var size: CGFloat = 13

    var body: some View {
        let (icon, color) = Self.style(for: path)
        DockIcon(icon)
            .dockFont(size: size, weight: .medium)
            .foregroundStyle(color)
    }

    static func style(for path: String) -> (Ph, Color) {
        let url = URL(fileURLWithPath: path)
        let name = url.lastPathComponent.lowercased()
        switch url.pathExtension.lowercased() {
        case "swift": return (.fileCode, DockAccentColor.orange.color)
        case "ts", "mts": return (.fileTs, DockAccentColor.blue.color)
        case "tsx": return (.fileTsx, DockAccentColor.blue.color)
        case "js", "mjs", "cjs": return (.fileJs, DockAccentColor.amber.color)
        case "jsx": return (.fileJsx, DockAccentColor.cyan.color)
        case "py": return (.filePy, DockAccentColor.blue.color)
        case "rs": return (.fileRs, DockAccentColor.coral.color)
        case "c", "h": return (.fileC, DockAccentColor.blue.color)
        case "cpp", "cc", "hpp": return (.fileCpp, DockAccentColor.blue.color)
        case "css", "scss", "less": return (.fileCss, DockAccentColor.indigo.color)
        case "html", "htm": return (.fileHtml, DockAccentColor.orange.color)
        case "md", "markdown", "mdx": return (.fileMd, DockAccentColor.blue.color)
        case "sql": return (.fileSql, DockAccentColor.amber.color)
        case "json", "jsonc": return (.bracketsCurly, DockAccentColor.amber.color)
        case "yml", "yaml", "toml", "ini", "plist", "xcconfig": return (.gear, DockAccentColor.violet.color)
        case "png", "jpg", "jpeg", "gif", "svg", "webp", "icns", "ico": return (.fileImage, DockAccentColor.pink.color)
        case "lock", "resolved": return (.fileLock, .dockMetadataText)
        case "go", "rb", "java", "kt", "sh", "zsh", "bash", "m", "mm", "dart", "vue":
            return (.fileCode, .dockSecondaryText)
        default:
            if name.hasPrefix(".env") || name.hasPrefix(".git") { return (.gear, .dockMetadataText) }
            return (.fileText, .dockSecondaryText)
        }
    }
}

/// Icon-only toolbar control for the Explorer and code workspace headers,
/// with hover feedback and a hover tip (`.help` never shows in Herm's panels).
struct ExplorerToolbarButton: View {
    let icon: Ph
    let help: String
    var isOn: Bool? = nil
    var tint: Color? = nil
    var tipEdge: Edge = .leading
    var isBusy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ExplorerToolbarIcon(icon: icon, isOn: isOn == true, tint: tint, isBusy: isBusy)
        }
        .buttonStyle(.dockHover)
        .dockToggleIndicator(isOn)
        .dockHoverTip(help, edge: tipEdge)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isOn == true ? .isSelected : [])
    }
}

struct ExplorerToolbarIcon: View {
    let icon: Ph
    var isOn = false
    var tint: Color? = nil
    var isBusy = false
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        Group {
            if isBusy {
                DockLoadingIndicator().controlSize(.small)
            } else {
                DockIcon(icon, size: 15)
            }
        }
        .foregroundStyle(tint ?? (isOn || isHovered ? Color.dockPrimaryText : Color.dockSecondaryText))
        .frame(width: 28, height: 28)
        .background(
            RoundedRectangle(cornerRadius: DockLayout.controlRadius - 2, style: .continuous)
                .fill(
                    isOn
                        ? Color.dockAccentMuted
                        : isHovered && isEnabled ? Color.dockSurface4.opacity(0.72) : Color.clear)
        )
        .contentShape(Rectangle())
        .opacity(isEnabled ? 1 : 0.35)
        .onHover { isHovered = $0 }
    }
}
