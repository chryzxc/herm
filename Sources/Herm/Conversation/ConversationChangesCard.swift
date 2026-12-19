import AppKit
import SwiftUI

/// The runtime supplies bounded edit previews, which may omit files or lines.
struct ConversationChangesCard: View {
    let files: [ConversationChangeSummary.Row]
    @State private var expanded: Set<String> = []
    @State private var saved: [String: URL] = [:]
    @State private var failures: [String: String] = [:]
    @Environment(\.chatSharesMacFiles) private var sharesMacFiles
    @Environment(\.sessionPreviewWorkspace) private var previewWorkspace

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(files) { file in
                let isOpen = expanded.contains(file.path)
                let fileName = (file.path as NSString).lastPathComponent
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        if file.previews.isEmpty {
                            fileLabel(file, name: fileName, isOpen: isOpen)
                        } else {
                            Button {
                                if isOpen { expanded.remove(file.path) } else { expanded.insert(file.path) }
                            } label: {
                                fileLabel(file, name: fileName, isOpen: isOpen)
                            }
                            .buttonStyle(.dockHover)
                            .accessibilityLabel("\(isOpen ? "Hide" : "Show") diff preview for \(fileName)")
                            .accessibilityHint("Line counts reflect the available diff preview.")
                        }
                        if let path = file.delivery, let url = ArtifactOpener.url(path) {
                            let remoteFile = url.isFileURL && !sharesMacFiles
                            let exists =
                                !url.isFileURL || remoteFile || FileManager.default.fileExists(atPath: url.path)
                            if url.isFileURL, sharesMacFiles {
                                if let copy = savedFile(for: path) {
                                    Button {
                                        if let copy = savedFile(for: path) {
                                            ExternalOpen.reveal([copy])
                                        } else {
                                            saved[path] = nil
                                        }
                                    } label: {
                                        actionLabel("Show", icon: .folderOpen)
                                    }
                                    .buttonStyle(.dockSecondary)
                                    .help("Show \(copy.lastPathComponent) in Finder")
                                    .accessibilityLabel("Show downloaded \(fileName) in Finder")
                                } else {
                                    Button {
                                        do {
                                            let url = try ArtifactOpener.download(path)
                                            saved[path] = url
                                            failures[path] = nil
                                            ExternalOpen.reveal([url])
                                        } catch {
                                            failures[path] =
                                                "Download failed: \(HermesDiagnosticsService.safeSummary(error.localizedDescription))"
                                        }
                                    } label: {
                                        actionLabel("Download", icon: .downloadSimple)
                                    }
                                    .buttonStyle(.dockSecondary)
                                    .disabled(!exists)
                                }
                            }
                            Button {
                                if let previewWorkspace, remoteFile || FilePreviewKind(url: url) != nil {
                                    SessionMessageTabs.shared.open(.file(url), in: previewWorkspace)
                                } else if !remoteFile {
                                    ArtifactOpener.open(path)
                                }
                            } label: {
                                actionLabel("Open", icon: .arrowSquareOut)
                            }
                            .buttonStyle(.dockSecondary)
                            .disabled(
                                !exists
                                    || (remoteFile
                                        && (previewWorkspace == nil
                                            || !path.hasPrefix("/") && !path.hasPrefix("file:///")))
                            )
                        }
                    }
                    .dockButtonSize(.inline)
                    // Actions sit as far from the trailing edge as the file name does from the leading one.
                    .dockPadding(.trailing, file.delivery == nil ? 0 : 4)

                    if isOpen {
                        ScrollView(.vertical) {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(file.previews.enumerated()), id: \.offset) { _, preview in
                                    ForEach(PullRequestDiffPresentation.lines(preview)) { line in
                                        PullRequestDiffLineView(line: line, wraps: true)
                                    }
                                }
                            }
                            .dockFont(.body, design: .monospaced)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 280)
                        .dockPadding(4)
                        .clipShape(DockThemeShape(cornerRadius: DockLayout.controlRadius, role: .control))
                        .dockWell()
                    }
                }
            }
        }
        .dockFont(.body)
        .foregroundStyle(Color.dockSecondaryText)
        .dockPadding(.horizontal, 4)
        .dockPadding(.vertical, 6)
        .dockWell()
    }

    private func fileLabel(_ file: ConversationChangeSummary.Row, name: String, isOpen: Bool) -> some View {
        HStack(spacing: 8) {
            PullRequestFileIcon(path: file.path, size: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .dockFont(.conversation)
                    .foregroundStyle(Color.dockPrimaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let notice = notice(for: file.delivery) {
                    HStack(spacing: 4) {
                        if let icon = notice.icon { DockIcon(icon, size: 11, color: notice.tint) }
                        Text(notice.text).foregroundStyle(notice.tint)
                    }
                    .dockFont(.metadata)
                    .lineLimit(1)
                    .help(notice.text)
                }
            }
            Spacer(minLength: 8)
            if !file.previews.isEmpty {
                let lines = file.previews.flatMap { $0.components(separatedBy: "\n") }
                let added = lines.filter { $0.hasPrefix("+") && !$0.hasPrefix("+++") }.count
                let removed = lines.filter { $0.hasPrefix("-") && !$0.hasPrefix("---") }.count
                HStack(spacing: 6) {
                    Text("+\(added)").foregroundStyle(Color.dockSuccess)
                    Text("−\(removed)").foregroundStyle(Color.dockDestructive)
                }
                .dockFont(.metadata, weight: .medium)
                .monospacedDigit()
                .fixedSize()
                DockIcon(isOpen ? .caretDown : .caretRight, size: 10, color: Color.dockMetadataText)
            }
        }
        .dockPadding(.horizontal, 8)
        .dockPadding(.vertical, 6)
        .contentShape(Rectangle())
    }

    private func savedFile(for path: String) -> URL? {
        guard let url = saved[path], FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// One line under the file name: download result first, then availability.
    private func notice(for path: String?) -> (text: String, icon: Ph?, tint: Color)? {
        guard let path else { return nil }
        if let failure = failures[path] { return (failure, .warningCircle, Color.dockDestructive) }
        if savedFile(for: path) != nil { return ("Saved to Downloads", .checkCircle, Color.dockSuccess) }
        guard let url = ArtifactOpener.url(path), url.isFileURL else { return nil }
        if sharesMacFiles, !FileManager.default.fileExists(atPath: url.path) {
            return ("File not found", nil, Color.dockSecondaryText)
        }
        if !sharesMacFiles, previewWorkspace == nil {
            return ("File unavailable on this Mac", nil, Color.dockSecondaryText)
        }
        return nil
    }

    private func actionLabel(_ title: String, icon: Ph) -> some View {
        ZStack {
            DockIconLabel("Download", icon: .downloadSimple).hidden().accessibilityHidden(true)
            DockIconLabel(title, icon: icon)
        }
        .fixedSize()
    }
}
