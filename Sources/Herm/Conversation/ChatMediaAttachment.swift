import AppKit
import SwiftUI
import os

/// Splits an assistant reply so each line-level `MEDIA:<path>` delivery renders
/// as a download card in place, like Hermes Desktop, instead of raw text.
enum ChatMediaSegment: Equatable, Sendable {
    case markdown(String)
    case media(String)

    /// The prefetch worker and rendered rows share one bounded, revision-checked projection.
    static func prepared(
        messageID: UUID, revision: Int, text: String, activity: [ActiveToolCall]
    ) -> [Self] {
        prepared(cacheKey: "\(messageID):\(revision)", text: text, activity: activity)
    }

    static func prepared(cacheKey: String, text: String, activity: [ActiveToolCall]) -> [Self] {
        let key = cacheKey as NSString
        if let entry = cache.withLockUnchecked({ $0.object(forKey: key) }),
            entry.text == text, entry.activity == activity
        {
            return entry.segments
        }
        let segments = split(text, delivered: ArtifactService.deliveredFiles(in: activity))
        let entry = Prepared(text: text, activity: activity, segments: segments)
        cache.withLockUnchecked { $0.setObject(entry, forKey: key, cost: entry.cost) }
        return segments
    }

    private final class Prepared: Sendable {
        let text: String
        let activity: [ActiveToolCall]
        let segments: [ChatMediaSegment]
        let cost: Int

        init(text: String, activity: [ActiveToolCall], segments: [ChatMediaSegment]) {
            self.text = text
            self.activity = activity
            self.segments = segments
            cost =
                text.utf8.count
                + segments.reduce(0) { cost, segment in
                    switch segment {
                    case .markdown(let value), .media(let value): cost + value.utf8.count
                    }
                }
                + activity.reduce(0) { cost, call in
                    cost + 256 + call.input.utf8.count + call.context.utf8.count
                        + (call.result?.utf8.count ?? 0) + (call.diffPreview?.utf8.count ?? 0)
                }
        }
    }

    private static let cache = OSAllocatedUnfairLock(
        uncheckedState: {
            let cache = NSCache<NSString, Prepared>()
            cache.countLimit = 256
            cache.totalCostLimit = 8 * 1024 * 1024
            return cache
        }())

    /// `delivered` are files tools produced (e.g. image_generate), which rarely
    /// repeat a MEDIA: tag in the reply; they follow the text.
    static func split(_ text: String, delivered: [String] = []) -> [ChatMediaSegment] {
        let (segments, inlineWidgets) = splitText(text)
        var seen = inlineWidgets
        return (segments + delivered.map { .media($0) }).filter {
            if case .media(let path) = $0 { return seen.insert(identity(path)).inserted }
            return true
        }
    }

    private static func identity(_ path: String) -> String {
        if let url = ArtifactOpener.url(path), url.isFileURL { return url.standardizedFileURL.path }
        return path
    }

    private static func splitText(_ text: String) -> ([ChatMediaSegment], Set<String>) {
        let source = text as NSString
        guard
            source.range(of: "MEDIA:", options: .literal).location != NSNotFound
                || source.range(of: "![", options: .literal).location != NSNotFound
                || source.range(of: "::preview{", options: .literal).location != NSNotFound
        else { return ([.markdown(text)], []) }
        var segments: [ChatMediaSegment] = []
        var inlineWidgets: Set<String> = []
        var buffer: [Substring] = []
        var fence: MarkdownFence?
        func flush() {
            let chunk = buffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !chunk.isEmpty { segments.append(.markdown(chunk)) }
            buffer.removeAll()
        }
        for line in text.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                buffer.append(line)
                if open.isClosed(by: trimmed) { fence = nil }
                continue
            }
            if let opening = MarkdownFence(opening: trimmed) {
                fence = opening
                buffer.append(line)
                continue
            }
            if let file = RichDocument.previewFile(trimmed) {
                if HermesInlinePreview.htmlURL(file) != nil {
                    inlineWidgets.insert(identity(file))
                    buffer.append(line)
                } else {
                    flush()
                    segments.append(.media(file))
                }
            } else if trimmed.hasPrefix("!["),
                let image = trimmed.range(of: #"^!\[[^\]]*\]\(([^)\s]+)\)$"#, options: .regularExpression)
            {
                flush()
                let destination = String(trimmed[image]).replacingOccurrences(
                    of: #"^!\[[^\]]*\]\("#, with: "", options: .regularExpression
                ).dropLast().description
                // Markdown writes spaces in a bare path as %20; the file on disk has the space.
                let isPath = destination.hasPrefix("/") || destination.hasPrefix("~/")
                segments.append(.media(isPath ? destination.removingPercentEncoding ?? destination : destination))
            } else if trimmed.drop(while: { "`\"'".contains($0) }).hasPrefix("MEDIA:"),
                let path = ArtifactService.mediaValues(trimmed).first, !path.isEmpty
            {
                flush()
                segments.append(.media(path))
            } else {
                buffer.append(line)
            }
        }
        flush()
        return (segments, inlineWidgets)
    }
}

/// The readable body of a completed reply, shared by session and room transcripts.
struct ConversationReplyBody: View {
    let segments: [ChatMediaSegment]
    let changes: [ConversationChangeSummary.File]
    var onImagePreview: ((NSImage) -> Void)?
    @Environment(\.chatSharesMacFiles) private var sharesMacFiles
    @Environment(\.chatGatewayFiles) private var gatewayFiles
    @Environment(\.sessionPreviewWorkspace) private var previewWorkspace

    var body: some View {
        let delivered = segments.compactMap { segment -> String? in
            guard case .media(let path) = segment, !rendersInline(path) else { return nil }
            return path
        }
        let files = ConversationChangeSummary.merge(files: changes, delivered: delivered)
        if segments.count == 1, case .markdown(let text) = segments[0], files.isEmpty {
            markdown(text)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                    switch segment {
                    case .markdown(let text):
                        markdown(text)
                    case .media(let path) where rendersInline(path):
                        ChatMediaAttachmentCard(path: path, onImagePreview: onImagePreview)
                            .id(path)
                    case .media:
                        EmptyView()
                    }
                }
                if !files.isEmpty { ConversationChangesCard(files: files) }
            }
        }
    }

    private func rendersInline(_ path: String) -> Bool {
        let url = ArtifactOpener.url(path)
        if url?.isFileURL == true, !sharesMacFiles, previewWorkspace == nil, gatewayFiles == nil { return false }
        return ArtifactService.kind(for: path) == .image || url.map(ChatVideoPreview.supports) == true
    }

    private func markdown(_ source: String) -> some View {
        GenerativeUIIntegration.renderReply(source.trimmingCharacters(in: .newlines))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Separates Herm's pending labels and Hermes' persisted file references from message text.
enum UserMessageAttachments {
    struct File {
        let name: String
        let url: URL?
        let isPendingLabel: Bool
    }

    static func split(_ text: String) -> (text: String, names: [String], files: [File]) {
        var files: [File] = []
        var lines: [String] = []
        for line in text.components(separatedBy: .newlines) {
            let value = line.trimmingCharacters(in: .whitespaces)
            var path: String?
            var persisted = false
            if value.hasPrefix("[PDF: ") || value.hasPrefix("[File: "), value.hasSuffix("]") {
                path = String(value.dropFirst(value.hasPrefix("[PDF: ") ? 6 : 7).dropLast())
            } else if value.hasPrefix("@file:") {
                persisted = true
                var reference = String(value.dropFirst(6))
                if reference.count >= 2, let first = reference.first, first == reference.last,
                    "`\"'".contains(first)
                {
                    reference.removeFirst()
                    reference.removeLast()
                } else if reference.contains(where: \.isWhitespace) {
                    lines.append(line)
                    continue
                }
                path = reference
            }
            if let path, !path.isEmpty {
                let url = persisted && path.hasPrefix("/") ? URL(fileURLWithPath: path) : nil
                files.append(File(name: (path as NSString).lastPathComponent, url: url, isPendingLabel: !persisted))
            } else {
                lines.append(line)
            }
        }
        if !files.isEmpty { lines.removeAll { $0 == "[document]" || $0 == "[attachments]" } }
        return (lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), files.map(\.name), files)
    }
}

enum ArtifactOpener {
    static func url(_ value: String) -> URL? {
        if value.hasPrefix("http://") || value.hasPrefix("https://") || value.hasPrefix("data:image/") {
            return URL(string: value)
        }
        if value.hasPrefix("file://") { return URL(string: value) }
        return URL(fileURLWithPath: (value as NSString).expandingTildeInPath)
    }

    static func open(_ value: String) {
        guard let url = url(value) else { return }
        // Artifact paths come from agent output; opening an app bundle or an
        // executable would run it. Reveal those in Finder instead.
        var isDirectory: ObjCBool = false
        if url.isFileURL, FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
            isDirectory.boolValue
                ? NSWorkspace.shared.isFilePackage(atPath: url.path)
                : FileManager.default.isExecutableFile(atPath: url.path)
        {
            ExternalOpen.reveal([url])
            return
        }
        ExternalOpen.open(url)
    }

    static func reveal(_ value: String) {
        guard let url = url(value), url.isFileURL else { return }
        ExternalOpen.reveal([url])
    }

    /// Copies a local file into ~/Downloads under a free name and returns it.
    static func download(_ value: String) throws -> URL {
        guard let source = url(value), source.isFileURL else { throw CocoaError(.fileNoSuchFile) }
        let downloads = try FileManager.default.url(
            for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let base = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension
        var destination = downloads.appendingPathComponent(source.lastPathComponent)
        var counter = 1
        while FileManager.default.fileExists(atPath: destination.path) {
            let name = "\(base) (\(counter))" + (ext.isEmpty ? "" : ".\(ext)")
            destination = downloads.appendingPathComponent(name)
            counter += 1
        }
        try FileManager.default.copyItem(at: source, to: destination)
        return destination
    }
}

struct ChatMediaAttachmentCard: View {
    let path: String
    /// Rendered as a row inside a shared container, which supplies the chrome.
    var grouped = false
    var onImagePreview: ((NSImage) -> Void)?
    @State private var status: String?
    @State private var changes: RepositoryAttachmentChanges?
    @State private var detectedImageURL: URL?
    @State private var imagePreviewRequest: UUID?
    @Environment(\.chatSharesMacFiles) private var sharesMacFiles
    @Environment(\.chatGatewayFiles) private var gatewayFiles
    @Environment(\.sessionPreviewWorkspace) private var previewWorkspace

    private var url: URL? { ArtifactOpener.url(path) }
    private var name: String { url?.scheme == "data" ? "Image" : (url?.lastPathComponent ?? path) }
    private var isLocal: Bool { url?.isFileURL == true }
    private var exists: Bool { !isLocal || url.map { FileManager.default.fileExists(atPath: $0.path) } == true }

    private var isImage: Bool {
        ArtifactService.kind(for: path) == .image || (detectedImageURL != nil && detectedImageURL == url)
    }

    private func openDelivery() {
        if onImagePreview != nil, isImage, url?.isFileURL == true || url?.scheme == "data" {
            imagePreviewRequest = UUID()
        } else if let detectedImageURL, detectedImageURL == url, let previewWorkspace {
            SessionMessageTabs.shared.open(.file(detectedImageURL), in: previewWorkspace)
        } else {
            Self.openAttachment(path, workspace: previewWorkspace)
        }
    }

    /// Tabs hold file URLs, which would expand the gateway's `~` to this Mac's home folder.
    private var openInTab: (() -> Void)? {
        guard let url, let previewWorkspace, path.hasPrefix("/") || path.hasPrefix("file:///") else { return nil }
        return { SessionMessageTabs.shared.open(.file(url), in: previewWorkspace) }
    }

    static func openAttachment(_ path: String, workspace: String?, tabs: SessionMessageTabs = .shared) {
        if let url = ArtifactOpener.url(path), let workspace, FilePreviewKind(url: url) != nil {
            tabs.open(.file(url), in: workspace)
        } else {
            ArtifactOpener.open(path)
        }
    }

    var body: some View {
        if !sharesMacFiles, isLocal {
            let file = gatewayFiles?.file(path)
            let open = openInTab
            if file != nil || open != nil {
                VStack(alignment: .leading, spacing: 8) {
                    if let file {
                        if isImage {
                            GatewayChatImage(
                                file: file,
                                open: open.map { open in { _ in open() } }
                                    ?? onImagePreview.map { preview in
                                        { preview(NSImage(cgImage: $0, size: .zero)) }
                                    })
                        } else if url.map(ChatVideoPreview.supports) == true {
                            GatewayChatVideo(file: file)
                        }
                    }
                    HStack(spacing: 8) {
                        if let open {
                            Button(name, action: open).buttonStyle(.dockLink)
                        } else {
                            Text(name).textSelection(.enabled)
                        }
                        if let file { GatewayDownloadButton(file: file) }
                    }
                }
            } else {
                Text(path).textSelection(.enabled)
            }
        } else {
            attachment
        }
    }

    private var attachment: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isImage, exists, let url {
                imagePreview(url)
            } else if let url, ChatVideoPreview.supports(url), exists {
                ChatVideoPreview(url: url)
                    .id(url)
            }
            card
        }
        .task(id: path) {
            changes = nil
            detectedImageURL = nil
            guard ArtifactService.kind(for: path) != .image, let url else { return }
            if url.isFileURL, url.pathExtension.isEmpty,
                await AttachmentThumbnailLoader.shared.extensionlessImage(at: url) != nil
            {
                guard !Task.isCancelled else { return }
                detectedImageURL = url
                return
            }
            let resolved = await RepositoryService.attachmentChanges(url: url)
            guard !Task.isCancelled else { return }
            changes = resolved
        }
        .task(id: imagePreviewRequest) {
            guard imagePreviewRequest != nil, let url, let onImagePreview else { return }
            let image = await AttachmentThumbnailLoader.shared.image(at: url, maximumPixelSize: 1_800)
            guard !Task.isCancelled else { return }
            if let image {
                onImagePreview(NSImage(cgImage: image, size: .zero))
            } else {
                status = "Image preview unavailable"
            }
        }
    }

    @ViewBuilder
    private func imagePreview(_ url: URL) -> some View {
        let shape = RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous)
        if url.isFileURL || url.scheme == "data" {
            Button(action: openDelivery) {
                AttachmentThumbnailView(url: url)
                    .frame(maxWidth: 420, maxHeight: 420, alignment: .topLeading)
                    .clipShape(shape)
            }
            .buttonStyle(.dockHover)
            .accessibilityLabel("Open image \(name)")
        } else if RichResourcePolicy.url(url.absoluteString, image: true) == url {
            RichGalleryImage(url: url, title: name, open: { Self.openAttachment(path, workspace: previewWorkspace) })
                .frame(maxWidth: 420, alignment: .leading)
                .clipShape(shape)
                .id(url)
        }
    }

    private var card: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                FileTypeIcon(fileName: name)
                VStack(alignment: .leading, spacing: 2) {
                    Text(changes?.files.first?.path ?? name)
                        .dockFont(.body, weight: .medium)
                        .foregroundStyle(Color.dockPrimaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let subtitle = status
                        ?? (changes.map {
                            "\($0.files.first?.status.rawValue.capitalized ?? "Changed") · Current Git changes"
                        } ?? (exists ? nil : "File not found"))
                    {
                        Text(subtitle)
                            .dockFont(.metadata)
                            .foregroundStyle(Color.dockSecondaryText)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
            }
            HStack(spacing: 8) {
                if isLocal {
                    DockIconButton(icon: .downloadSimple, label: "Download \(name)") {
                        do {
                            let saved = try ArtifactOpener.download(path)
                            status = "Saved to Downloads"
                            ExternalOpen.reveal([saved])
                        } catch {
                            status = "Download failed: \(error.localizedDescription)"
                        }
                    }
                    .disabled(!exists)
                }
                Button("Open", action: openDelivery)
                    .buttonStyle(.dockSecondary)
                    .disabled(!exists)
                if let changes {
                    Button("Open diff", icon: .gitBranch) {
                        FilePreviewCenter.shared.openDiff(changes)
                    }
                    .buttonStyle(.dockSecondary)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .dockPadding(.vertical, 10)
        .dockPadding(.leading, 12)
        .dockPadding(.trailing, 14)
        .background(
            Color.dockSurface2.opacity(grouped ? 0 : 0.55),
            in: RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous)
        )
        .overlay {
            if !grouped {
                RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous).stroke(
                    Color.dockBorderLight, lineWidth: 0.5)
            }
        }
        .dockContextMenu {
            if isLocal { Button("Reveal in Finder", icon: .folderOpen) { ArtifactOpener.reveal(path) } }
            Button("Copy Path", icon: .copy) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
            }
        }
        .help(path)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Attachment \(name)")
    }

}

/// "Open with" rows for a local file: its default app, the other apps macOS
/// registers for it in a submenu, then Reveal in Finder. Rows for a `DockMenu`.
struct FileOpenWithItems: View {
    let url: URL

    var body: some View {
        let workspace = NSWorkspace.shared
        let preferred = workspace.urlForApplication(toOpen: url)
        let others = workspace.urlsForApplications(toOpen: url).filter { $0 != preferred }
            .sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
        if let preferred { appRow(preferred) }
        if !others.isEmpty {
            DockMenu("Open With", icon: .arrowSquareOut) {
                ForEach(others, id: \.self, content: appRow)
            }
        }
        Button("Reveal in Finder") { ExternalOpen.reveal([url]) }
    }

    private func name(_ app: URL) -> String { app.deletingPathExtension().lastPathComponent }

    private func appRow(_ app: URL) -> some View {
        Button {
            ExternalOpen.open(url, with: app)
        } label: {
            Label {
                Text(name(app))
            } icon: {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 16, height: 16)
            }
        }
    }
}

struct SessionAttachmentDiffTab: View {
    let changes: RepositoryAttachmentChanges
    @State private var diffs: [String: RepositoryDiff] = [:]
    @State private var isLoading = true

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(changes.files) { file in
                    if file.isStaged {
                        Text("Staged changes")
                            .dockFont(.body, weight: .semibold)
                            .foregroundStyle(Color.dockSecondaryText)
                            .dockPadding(.horizontal, 14)
                    }
                    SessionChangeDiffPreview(file: file, diff: diffs[file.id], isLoading: isLoading)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.dockCanvas)
        .task(id: changes.id) {
            diffs = [:]
            isLoading = true
            for file in changes.files {
                let diff = await RepositoryService.diff(path: changes.repositoryPath, file: file)
                guard !Task.isCancelled else { return }
                diffs[file.id] = diff
            }
            isLoading = false
        }
    }
}
