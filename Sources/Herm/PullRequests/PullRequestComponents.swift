import Foundation
import SwiftUI

struct PullRequestRowView: View {
    let pullRequest: PullRequestRecord
    let isSelected: Bool
    var isRefreshing = false
    var loadSummary: (() async -> Bool)? = nil
    @State private var isHovered = false
    @State private var summaryState = "Checking…"

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            DockStatusIcon(state: pullRequest.statusIconState, size: 16)
                .frame(width: 30, height: 30)
                .background(Circle().fill(pullRequest.presentationColor.opacity(0.12)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Text(pullRequest.repository.id).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text("#\(pullRequest.displayNumber)").foregroundStyle(Color.dockMetadataText).fixedSize()
                }.dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                Text(pullRequest.title)
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if pullRequest.headBranch != "unknown" {
                    Text(pullRequest.headBranch)
                        .dockFont(.machineMetadata)
                        .foregroundStyle(Color.dockSecondaryText)
                        .lineLimit(1).truncationMode(.middle)
                }
                if !pullRequest.labels.isEmpty {
                    DockChipFlow(spacing: 6) {
                        ForEach(Array(pullRequest.labels.prefix(3).enumerated()), id: \.offset) { _, label in
                            DockMetadataPill(text: label, compact: true)
                        }
                        if pullRequest.labels.count > 3 {
                            DockMetadataPill(text: "+\(pullRequest.labels.count - 3)", compact: true)
                                .help(pullRequest.labels.dropFirst(3).joined(separator: ", "))
                        }
                    }
                }
                HStack(spacing: 8) {
                    Text(pullRequest.readinessLabel)
                        .dockFont(.metadata)
                        .foregroundStyle(pullRequest.readinessColor)
                        .dockPill(tint: pullRequest.readinessColor)
                    if let progress = pullRequest.checkProgress, let icon = pullRequest.checkStatus.progressIcon {
                        HStack(spacing: 4) {
                            DockIcon(icon, size: 12, color: pullRequest.checkColor)
                                .accessibilityHidden(true)
                            Text(progress).monospacedDigit()
                        }
                        .dockFont(.metadata, weight: .medium)
                        .foregroundStyle(pullRequest.checkColor)
                        .dockPill(tint: pullRequest.checkColor)
                        .help(pullRequest.checksSummary)
                        .accessibilityLabel(pullRequest.checksSummary)
                    } else if pullRequest.checkStatus == .empty {
                        Text("No checks")
                            .dockFont(.metadata)
                            .foregroundStyle(Color.dockMetadataText)
                    } else if loadSummary != nil && !pullRequest.checksAvailable {
                        Text(summaryState)
                            .dockFont(.metadata)
                            .foregroundStyle(Color.dockMetadataText)
                    }
                    Spacer(minLength: 0)
                    if let adds = pullRequest.additions, let dels = pullRequest.deletions {
                        HStack(spacing: 6) {
                            Text("+\(adds)").foregroundStyle(Color.dockSuccess)
                            Text("−\(dels)").foregroundStyle(Color.dockDestructive)
                        }.dockFont(.machineMetadata).fixedSize()
                    }
                }
            }
        }
        .dockPadding(.horizontal, 12)
        .dockPadding(.vertical, 12)
        .background(
            DockThemeShape(cornerRadius: DockLayout.controlRadius + 1).dockSelectionFill(
                isSelected,
                fallback: isSelected
                    ? Color.dockAccent.opacity(0.12) : (isHovered ? Color.dockSurface4.opacity(0.5) : Color.clear))
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .task(id: isRefreshing) {
            guard !isRefreshing, let loadSummary else { return }
            summaryState = "Checking…"
            let loaded = await loadSummary()
            guard !Task.isCancelled else { return }
            summaryState = loaded ? "Checks unavailable" : "Checks unavailable · refresh to retry"
        }
    }
}

struct PullRequestDiffStat: View {
    let additions: Int
    let deletions: Int

    var body: some View {
        HStack(spacing: 5) {
            if additions > 0 { Text("+\(additions)").foregroundStyle(Color.dockSuccess) }
            if deletions > 0 { Text("−\(deletions)").foregroundStyle(Color.dockDestructive) }
        }
        .dockFont(.compactStatus, weight: .medium, design: .monospaced)
        .fixedSize()
    }
}

struct PullRequestFileTreeRow: View {
    let node: PullRequestFileTreeNode
    let file: PullRequestFile?
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                PullRequestFileIcon(path: node.isDirectory ? nil : node.title, size: 14)
                Text(node.title)
                    .dockFont(.body, weight: node.isDirectory ? .regular : .medium)
                    .foregroundStyle(
                        isSelected
                            ? Color.dockPrimaryText
                            : (node.isDirectory ? Color.dockMetadataText : Color.dockSecondaryText)
                    )
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                if let file { PullRequestDiffStat(additions: file.additions, deletions: file.deletions) }
            }
            .dockPadding(.leading, CGFloat(node.depth) * 12 + 8)
            .dockPadding(.trailing, 8)
            .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DockLayout.controlRadius - 2, style: .continuous)
                    .dockSelectionFill(
                        isSelected,
                        fallback: isSelected
                            ? Color.dockAccent.opacity(0.16)
                            : (isHovered && !node.isDirectory ? Color.dockSurface4.opacity(0.5) : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .disabled(node.isDirectory)
        .onHover { isHovered = $0 }
        .help(node.id)
    }
}

/// Same language-aware icons as the artifacts list; nil path draws a folder.
struct PullRequestFileIcon: View {
    let path: String?
    let size: CGFloat

    var body: some View {
        Group {
            if let path, let image = ArtifactFileIcon.image(for: (path as NSString).lastPathComponent) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                DockIcon(path == nil ? .folder : .fileText, size: size - 1, color: Color.dockMetadataText)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct PullRequestDiffLineView: View {
    let line: PullRequestDiffLine
    var counterpart: String? = nil
    var wordDiffsEnabled = false
    var wraps = false

    var body: some View {
        let tint: Color =
            line.kind == .addition
            ? .dockSuccess
            : (line.kind == .deletion ? .dockDestructive : (line.kind == .hunk ? .dockAccent : .dockSecondaryText))
        let fill: Color =
            line.kind == .addition
            ? Color.dockSuccess.opacity(0.13)
            : (line.kind == .deletion
                ? Color.dockDestructive.opacity(0.13)
                : (line.kind == .hunk ? Color.dockAccent.opacity(0.08) : Color.dockSurface2))
        let content = (line.kind == .addition || line.kind == .deletion) ? String(line.text.dropFirst()) : line.text
        let counterpartContent = counterpart.map { value in
            guard let first = value.first, first == "+" || first == "-" else { return value }
            return String(value.dropFirst())
        }
        HStack(alignment: .top, spacing: 0) {
            if line.kind == .addition || line.kind == .deletion {
                Text(String(line.text.prefix(1))).foregroundStyle(tint).fontWeight(.bold)
            }
            diffWords(content, counterpart: counterpartContent, tint: tint)
        }
        .fixedSize(horizontal: false, vertical: wraps)
        .frame(maxWidth: .infinity, minHeight: 19, alignment: .leading)
        .dockPadding(.horizontal, 10)
        .background(fill)
        .overlay(alignment: .leading) { if line.kind != .context { tint.frame(width: 2) } }
    }

    @ViewBuilder
    private func diffWords(_ content: String, counterpart: String?, tint: Color) -> some View {
        if wordDiffsEnabled, let counterpart, content.count < 500 {
            let otherWords = Set(counterpart.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init))
            let words = content.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
            HStack(spacing: 0) {
                ForEach(Array(words.enumerated()), id: \.offset) { _, word in
                    Text(word)
                        .foregroundStyle(Color.dockSecondaryText)
                        .background(
                            otherWords.contains(word.trimmingCharacters(in: .whitespacesAndNewlines))
                                ? Color.clear : tint.opacity(0.28))
                    if word != words.last { Text(" ") }
                }
            }
        } else {
            Text(content).foregroundStyle(Color.dockSecondaryText)
        }
    }
}
