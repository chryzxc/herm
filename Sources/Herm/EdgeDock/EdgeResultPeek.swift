import SwiftUI
import Translation

/// A captured destination, independent of whichever workspace is selected next.
struct EdgeResultTarget: Identifiable {
    let task: EdgeNotchTask
    let session: HermesSession
    var id: String {
        QuickDestination(profileID: session.profileID, sessionID: session.id, gatewayID: task.gatewayID).sessionKey
    }
}

struct EdgeResultContent: Equatable, Sendable {
    let text: String
    let artifacts: [ArtifactRecord]
    var loadedAt = Date()
    var revisionID: String? = nil
    var preview: RichResultPreview?

    /// Consume the immutable gateway response on the cooperative pool. Only the
    /// bounded excerpt, file references and passive dataset return to the panel.
    nonisolated static func prepare(
        _ snapshot: UncheckedTranscriptValue<[String: Any]>, session: HermesSession
    ) async throws -> Self? {
        try Task.checkCancellation()
        let content = try parse(snapshot.value, session: session, includePreview: true)
        try Task.checkCancellation()
        return content
    }

    /// Read the most recent saved answer and only files from its own user turn.
    /// Never substitute the session-list preview or ask the agent for a summary.
    static func parse(_ result: [String: Any], session: HermesSession, includePreview: Bool = false) throws -> Self? {
        if let owner = result["session_id"] as? String, owner != session.id {
            throw HermesGateway.GatewayError.malformedResponse
        }
        if let owner = result["profile"] as? String, owner != (session.profileID ?? "default") {
            throw HermesGateway.GatewayError.malformedResponse
        }
        guard let messages = result["data"] as? [[String: Any]],
            messages.allSatisfy({ $0["role"] is String })
        else {
            throw HermesGateway.GatewayError.malformedResponse
        }
        let start = messages.lastIndex { $0["role"] as? String == "user" } ?? messages.startIndex
        let turn = messages.dropFirst(start).compactMap { row -> [String: Any]? in
            guard row["display_kind"] as? String != "hidden" else { return nil }
            guard row["role"] as? String == "assistant", let visible = row["display_content"] as? String else {
                return row
            }
            var display = row
            display["content"] = visible
            return display
        }
        let reply = turn.last {
            guard $0["role"] as? String == "assistant" else { return false }
            if let encoded = $0["tool_calls"] as? String, !encoded.isEmpty {
                let calls = try? JSONSerialization.jsonObject(with: Data(encoded.utf8))
                return (calls as? [Any])?.isEmpty == true
            }
            return ($0["tool_calls"] as? [Any] ?? []).isEmpty
        }
        guard let reply else { return nil }
        let text: String
        if let value = reply["content"] as? String ?? reply["text"] as? String {
            text = value
        } else if let blocks = reply["content"] as? [[String: Any]] {
            text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                .joined(separator: "\n")
        } else {
            text = ""
        }
        let source = GenerativeUIIntegration.displayUserText(text)
        let document = RichDocument(source)
        let artifacts = ArtifactService.extract(session: session, messages: turn, includeInteractive: false) { raw in
            // Earlier tool preambles may contain links, but their generated blocks aren't the saved answer.
            let visible = GenerativeUIIntegration.displayUserText(raw)
            return visible == source ? document : RichDocument(visible, decodeClosedSurface: { _ in .pending })
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !artifacts.isEmpty else {
            return nil
        }
        let preview =
            includePreview && source.utf8.count <= RichResultPreview.byteLimit
            ? RichResultPreview.make(document) : nil
        return Self(
            text: String(document.plainText.prefix(12_000)),
            artifacts: Array(artifacts.prefix(12)),
            revisionID: (TranscriptHistoryPaging.rowID(reply, key: "row_id") ?? TranscriptHistoryPaging.rowID(reply))
                .map(String.init) ?? (reply["id"] as? String),
            preview: preview)
    }
}

struct EdgeResultPeek: View {
    let target: EdgeResultTarget
    let load: (HermesSession) async throws -> EdgeResultContent?
    let back: () -> Void
    let reply: () -> Void
    let openSession: () -> Void
    var reviewed: () -> Void = {}
    var refresh: () -> Void = {}
    var hasNewerResult = false
    @Binding var showingComparison: Bool
    @AppStorage(GenerativeUIIntegration.preferenceKey) private var visualReplies = true
    @State private var content: EdgeResultContent?
    @State private var error: String?
    @State private var isLoading = true
    @State private var translating = false
    @State private var revision = 0
    @State private var previousContent: EdgeResultContent?
    @State private var comparison: ResultTextComparison?
    @State private var localComparison: ObservedRequestComparison?
    var reviewInWorkspace: ((ObservedRequestComparison?) -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    if showingComparison { showingComparison = false } else { back() }
                } label: {
                    // A glyph-only label hits only its strokes; give it a full 28pt target.
                    DockIcon(.caretLeft, size: 12, color: .dockSecondaryText)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.dockHover)
                .accessibilityLabel(showingComparison ? "Back to current result" : "Back to tasks")
                VStack(alignment: .leading, spacing: 2) {
                    Text(target.session.displayTitle).dockFont(.body, weight: .semibold).lineLimit(1)
                    Text(showingComparison ? "Compared with previous read" : "Latest completed reply").dockFont(
                        .metadata
                    ).foregroundStyle(
                        Color.dockSecondaryText)
                }
                Spacer(minLength: 4)
                if isLoading { DockLoadingIndicator().controlSize(.mini) }
                DockMenu {
                    Button(hasNewerResult ? "Update saved reply" : "Refresh saved reply", icon: .arrowClockwise) {
                        refresh()
                        showingComparison = false
                        revision += 1
                    }
                    Button("Compare with previous read", icon: .gitDiff) { showingComparison = true }
                        .disabled(previousContent == nil || comparison == nil)
                    if #available(macOS 15.0, *) {
                        Button("Translate reply", icon: .translate) { translating = true }.disabled(
                            content?.text.isEmpty ?? true)
                    }
                } label: {
                    DockIcon(hasNewerResult ? .arrowClockwise : .dotsThree, size: 16, color: .dockSecondaryText)
                        .frame(width: 28, height: 28)
                }.modifier(ReplyTranslation(isPresented: $translating, text: content?.text ?? ""))
                    .fixedSize().disabled(isLoading)
                    .help(hasNewerResult ? "Update available" : "More actions")
                    .accessibilityLabel("Result actions")
                if let content, !content.text.isEmpty {
                    DockCopyButton(
                        content.text, label: "Copy", accessibilityLabel: "Copy excerpt", iconSize: 12
                    )
                    .buttonStyle(.dockCompact)
                }
            }
            .dockPadding(10)
            .frame(height: 48)
            Divider().overlay(Color.dockBorderLight)
            EdgePreviewScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if showingComparison, let previousContent, let content, let comparison {
                        EdgeResultComparison(
                            previous: previousContent, current: content, comparison: comparison)
                    } else if let content {
                        let preview = visualReplies ? content.preview : nil
                        if let preview {
                            RichResultPreviewView(preview: preview).id(content.loadedAt)
                        }
                        let excerpt = preview?.caption ?? content.text
                        if !excerpt.isEmpty {
                            MarkdownMessageView(markdown: excerpt, bodySize: 12)
                                .equatable()
                                .textSelection(.enabled)
                        }
                        if let error {
                            Text("Update failed. Still showing the loaded excerpt.")
                                .dockFont(.body, weight: .semibold)
                            Text(error).dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                        }
                        ForEach(content.artifacts) { artifact in
                            artifactRow(artifact)
                        }
                    } else if let error {
                        Text("Couldn’t load the reply").dockFont(.body, weight: .semibold)
                        Text(error).dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                        Button("Retry") { revision += 1 }.buttonStyle(.dockCompact)
                    } else if !isLoading {
                        Text("No saved reply yet").dockFont(.body, weight: .semibold)
                        Text("Open the session to review its activity.").dockFont(.body)
                            .foregroundStyle(Color.dockSecondaryText)
                    }
                }
                .dockPadding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider().overlay(Color.dockBorderLight)
            HStack {
                Button("Reply", action: reply).buttonStyle(.dockCompact)
                if let captured = localComparison, reviewInWorkspace != nil {
                    Button("This turn") {
                        Task {
                            let verified = await ObservedRequestChanges.shared.current(
                                for: target.session, replyID: content?.revisionID)
                            guard localComparison?.id == captured.id else { return }
                            guard let verified, verified.id == captured.id else {
                                localComparison = nil
                                error = "The working copy changed. Review current Git changes instead."
                                return
                            }
                            reviewInWorkspace?(verified)
                        }
                    }.buttonStyle(.dockCompact).help("Verified local interval, including edits outside Herm")
                }
                if localComparison == nil, reviewInWorkspace != nil,
                    GatewayConnectionStore.isLocalBackend,
                    DeveloperWorkflowModel.shared.turnBaselines[
                        QuickDestination(profileID: target.session.profileID, sessionID: target.session.id).sessionKey]
                        != nil
                {
                    Button("Current Git changes") { reviewInWorkspace?(nil) }.buttonStyle(.dockCompact)
                }
                Spacer()
                Button("Open session", action: openSession).buttonStyle(.dockCompact)
            }
            .dockFont(.body, weight: .medium)
            .dockPadding(10)
        }
        .foregroundStyle(Color.dockPrimaryText)
        .onDisappear { showingComparison = false }
        .task(id: revision) {
            isLoading = true
            error = nil
            do {
                let loaded = try await load(target.session)
                guard !Task.isCancelled else { return }
                if let old = content, let loaded {
                    let oldText = old.text
                    let newText = loaded.text
                    let result = await Task.detached(priority: .userInitiated) {
                        ResultTextComparison.make(previous: oldText, current: newText)
                    }.value
                    guard !Task.isCancelled else { return }
                    previousContent = old
                    comparison = result
                    content = loaded
                } else if content != nil, loaded == nil {
                    error = "No completed reply is available yet. Still showing the loaded excerpt."
                } else {
                    content = loaded
                }
                if let loaded {
                    localComparison = await ObservedRequestChanges.shared.current(
                        for: target.session, replyID: loaded.revisionID)
                    guard !Task.isCancelled else { return }
                    reviewed()
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.error = DockModel.safeUserDiagnostic(error.localizedDescription)
            }
            isLoading = false
        }
    }

    private func artifactRow(_ artifact: ArtifactRecord) -> some View {
        let url = ArtifactOpener.url(artifact.value)
        let absolute =
            artifact.value.hasPrefix("/") || artifact.value.hasPrefix("~/")
            || artifact.value.hasPrefix("file://") || url?.scheme == "https" || url?.scheme == "http"
        let exists =
            url?.isFileURL == false
            || (absolute && url.map { FileManager.default.fileExists(atPath: $0.path) } == true)
        return HStack(spacing: 6) {
            if artifact.kind == .image, exists, absolute, let url, url.isFileURL {
                AttachmentThumbnailView(url: url).frame(width: 24, height: 24)
            }
            if artifact.kind != .image, let icon = ArtifactFileIcon.image(for: artifact.label) {
                Image(nsImage: icon).renderingMode(.original)
                    .resizable().interpolation(.high).scaledToFit()
                    .frame(width: 14, height: 14).accessibilityHidden(true)
            }
            Text(artifact.label).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            if !absolute {
                Button("Open session", action: openSession).buttonStyle(.dockCompact)
            } else if exists {
                Button("Open") { ArtifactOpener.open(artifact.value) }.buttonStyle(.dockCompact)
                if url?.isFileURL == true {
                    Button("Reveal") { ArtifactOpener.reveal(artifact.value) }.buttonStyle(.dockCompact)
                }
            } else {
                Text("File not found").foregroundStyle(Color.dockSecondaryText)
            }
        }
        .dockFont(.metadata)
        .dockPadding(8)
        .dockChrome { view, theme in
            view.background(Color.dockSurface4.opacity(0.5), in: DockThemeShape(theme: theme))
        }
    }
}

/// Apple's on-device Translation sheet for a reply; a no-op before macOS 15.
private struct ReplyTranslation: ViewModifier {
    @Binding var isPresented: Bool
    let text: String

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.translationPresentation(isPresented: $isPresented, text: text)
        } else {
            content
        }
    }
}
