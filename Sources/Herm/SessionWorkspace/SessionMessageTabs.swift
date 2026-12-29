import AppKit
import Combine
import SwiftUI

/// Disposable reading copies only; transcript history remains in Hermes.
@MainActor
final class SessionMessageTabs {
    struct Snapshot {
        var tabs: [SessionPreviewTab] = []
        var selection: UUID?
    }

    @Observable
    final class Workspace {
        @ObservationIgnored let openRequests = PassthroughSubject<Void, Never>()
        fileprivate var snapshot = Snapshot()

        var tabs: [SessionPreviewTab] { snapshot.tabs }
        var selection: UUID? { snapshot.selection }
    }

    static let shared = SessionMessageTabs()
    private var workspaces: [String: Workspace] = [:]

    func workspace(_ key: String) -> Workspace {
        if let workspace = workspaces[key] { return workspace }
        let workspace = Workspace()
        workspaces[key] = workspace
        return workspace
    }

    func open(_ message: ChatMessage, in workspace: String) {
        open(.message(message), in: workspace)
    }

    func open(_ content: SessionPreviewContent, in workspace: String) {
        let state = self.workspace(workspace)
        var snapshot = state.snapshot
        if let index = snapshot.tabs.firstIndex(where: { $0.content.key == content.key }) {
            snapshot.tabs[index].content = content
            snapshot.selection = snapshot.tabs[index].id
        } else {
            let tab = SessionPreviewTab(content: content)
            snapshot.tabs.append(tab)
            snapshot.selection = tab.id
        }
        state.snapshot = snapshot
        state.openRequests.send()
    }

    /// Adds `context` to an open chat tab for the same conversation; false when there is none.
    func stage(_ context: ChatContext, for destination: QuickDestination, in workspace: String) -> Bool {
        for tab in self.workspace(workspace).tabs {
            guard case .chat(let chat) = tab.content, chat.shows(destination) else { continue }
            chat.stage(context)
            open(tab.content, in: workspace)
            return true
        }
        return false
    }

    func select(_ id: UUID?, in workspace: String) {
        let state = self.workspace(workspace)
        guard state.selection != id else { return }
        state.snapshot.selection = id
    }

    func close(_ id: UUID, in workspace: String) {
        guard let state = workspaces[workspace],
            let index = state.tabs.firstIndex(where: { $0.id == id })
        else { return }
        var snapshot = state.snapshot
        snapshot.tabs.remove(at: index).content.shutdown()
        if snapshot.selection == id { snapshot.selection = snapshot.tabs.last?.id }
        state.snapshot = snapshot
    }

    func forget(_ key: String) {
        guard let state = workspaces.removeValue(forKey: key) else { return }
        for tab in state.tabs { tab.content.shutdown() }
        state.snapshot = Snapshot()
    }
}

struct SessionPreviewTab: Identifiable {
    let id: UUID
    var content: SessionPreviewContent

    init(content: SessionPreviewContent) {
        self.content = content
        if case .message(let message) = content { id = message.id } else { id = UUID() }
    }
}

enum SessionPreviewContent {
    case message(SessionMessagePreview)
    case bot(BotSummary)
    /// The bot's profile editor (Settings › Bots' editor) as a tab.
    case botSettings(BotSummary)
    case dispatch(BotActivityRecord)
    case tool(ActiveToolCall)
    case activity(SessionActivityPreview, [ActiveToolCall])
    case output(ArtifactRecord)
    case file(URL)
    case pullRequest(GitHubItemReference)
    case subagents(SessionSubagentJournalRequest)
    /// A live chat beside this one, opened by forwarding a message to it.
    case chat(InspectorChat)

    @MainActor
    func shutdown() {
        if case .chat(let chat) = self { chat.shutdown() }
    }

    static func message(_ message: ChatMessage) -> Self { .message(SessionMessagePreview(message)) }

    static func activity(_ message: ChatMessage, _ calls: [ActiveToolCall]) -> Self {
        .activity(SessionActivityPreview(message), calls)
    }

    var key: String {
        switch self {
        case .message(let value): "message:" + value.id.uuidString
        case .bot(let value): "bot:" + value.id
        case .botSettings(let value): "botSettings:" + value.id
        case .dispatch(let value): "dispatch:" + value.id
        case .tool(let value): "tool:" + value.id
        case .activity(let message, _): "activity:" + message.id.uuidString
        case .output(let record): "output:" + record.id
        case .file(let url): "file:" + (url.isFileURL ? url.path : url.absoluteString)
        case .pullRequest(let reference): "pullRequest:" + reference.id
        case .subagents: "subagents"
        case .chat(let chat): "chat:" + chat.id.uuidString
        }
    }

    var title: String {
        switch self {
        case .message(let message): String(message.text.split(separator: "\n").first ?? "Message")
        case .bot(let bot): bot.name
        case .botSettings(let bot): bot.name + " settings"
        case .dispatch(let record): record.botName + " · Task"
        case .tool(let call): AgentActivityPresentation.toolActivityTitle(name: call.name, context: call.context)
        case .activity: "Activity"
        case .output(let record): record.label
        case .file(let url): url.scheme == "data" ? "Image" : url.lastPathComponent
        case .pullRequest(let reference): reference.title
        case .subagents: "Subagents"
        case .chat(let chat): chat.destination.title
        }
    }

    var icon: Ph {
        switch self {
        case .message: .chatText
        case .bot: .robot
        case .botSettings: .gear
        case .dispatch: .paperPlaneTilt
        case .tool(let call): TurnActivityView.icon(for: call.name)
        case .activity: .chartBarHorizontal
        case .output(let record): record.kind == .interactive ? .squaresFour : record.kind == .link ? .link : .file
        case .file: .file
        case .pullRequest: .gitPullRequest
        case .subagents: .usersThree
        case .chat: .chatCircle
        }
    }

    var isInspectorOnly: Bool {
        if case .subagents = self { return true }
        return false
    }

    /// The file this tab shows, so its tab can carry the file-type icon; nil for non-file content.
    var fileName: String? {
        switch self {
        case .file(let url): url.scheme == "data" ? "Image" : url.lastPathComponent
        case .output(let record) where record.kind == .file || record.kind == .image: record.label
        default: nil
        }
    }
}

/// Keep only the fields drawn by the preview, not the transcript row and all its tool payloads.
struct SessionMessagePreview {
    let id: UUID
    let role: ChatMessage.Role
    let text: String
    let images: [NSImage]
    let restoredImageURLs: [URL]
    let botDisplayName: String?
    let timeLabel: String
    let deliveredFiles: [String]

    init(_ message: ChatMessage) {
        id = message.id
        role = message.role
        text = message.text
        images = message.images
        restoredImageURLs = message.restoredImageURLs
        botDisplayName = message.botDisplayName
        timeLabel = message.timeLabel
        deliveredFiles = role == .user ? [] : ArtifactService.deliveredFiles(in: message.activity)
    }
}

struct SessionActivityPreview {
    let id: UUID
    let timeLabel: String
    let duration: TimeInterval?

    init(_ message: ChatMessage) {
        id = message.id
        timeLabel = message.timeLabel
        duration = message.responseDuration
    }
}

private struct SessionPreviewWorkspaceKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

private struct ChatSharesMacFilesKey: EnvironmentKey {
    static let defaultValue = GatewayConnectionStore.isLocalBackend
}

private struct ChatGatewayFilesKey: EnvironmentKey {
    static let defaultValue: GatewayFiles? = nil
}

extension EnvironmentValues {
    /// Reads delivered files that are not on this Mac; nil when no gateway can serve them.
    var chatGatewayFiles: GatewayFiles? {
        get { self[ChatGatewayFilesKey.self] }
        set { self[ChatGatewayFilesKey.self] = newValue }
    }

    var chatSharesMacFiles: Bool {
        get { self[ChatSharesMacFilesKey.self] }
        set { self[ChatSharesMacFilesKey.self] = newValue }
    }

    var sessionPreviewWorkspace: String? {
        get { self[SessionPreviewWorkspaceKey.self] }
        set { self[SessionPreviewWorkspaceKey.self] = newValue }
    }
}

/// A chat message in its own tab. Annotate swaps the rich rendering (images,
/// attachment cards) for the shared text annotator over the message text.
struct SessionMessageTabView: View {
    let message: SessionMessagePreview
    let model: DockModel
    @State private var isAnnotating = false
    @State private var imagePreview: ChatImagePreview?

    private var text: String {
        message.role == .user ? GenerativeUIIntegration.displayUserText(message.text) : message.text
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let author = message.role == .user ? "You" : message.botDisplayName {
                    Text(author).dockFont(.body, weight: .semibold).lineLimit(1)
                }
                Text(message.timeLabel).dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                Spacer(minLength: 0)
                AnnotateToggle(isOn: $isAnnotating).dockTabTrack()
                DockCopyButton(message.text, accessibilityLabel: "Copy message", presentation: .toolbarIcon)
                    .buttonStyle(.dockHover)
            }
            .foregroundStyle(Color.dockPrimaryText)
            .dockPadding(.horizontal, DockSpacing.inspectorInset)
            .frame(height: 48)
            .dockButtonSize(.compact)
            .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }
            if isAnnotating {
                TextAnnotator(
                    source: .message(id: message.id, text: text), text: text,
                    isMarkdown: message.role != .user, isAnnotating: $isAnnotating, model: model)
            } else {
                richContent
            }
        }
        .onAppear {
            isAnnotating = FilePreviewCenter.shared.hasDrafts(AnnotationSource.message(id: message.id, text: "").key)
        }
        .id(message.id)
        .dockSheet(item: $imagePreview) { ChatImagePreviewModal(image: $0.image) }
    }

    private var richContent: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                RestoredMessageImages(urls: message.restoredImageURLs) { imagePreview = ChatImagePreview(image: $0) }
                ForEach(message.images.indices, id: \.self) { index in
                    Image(nsImage: message.images[index]).resizable().scaledToFit()
                }
                if message.role == .user {
                    Text(GenerativeUIIntegration.displayUserText(message.text))
                        .dockFont(.body).textSelection(.enabled)
                } else {
                    ForEach(
                        Array(
                            ChatMediaSegment.split(
                                message.text, delivered: message.deliveredFiles
                            ).enumerated()), id: \.offset
                    ) { _, segment in
                        switch segment {
                        case .markdown(let text): MarkdownMessageView(markdown: text).equatable()
                        case .media(let path): ChatMediaAttachmentCard(path: path)
                        }
                    }
                }
            }
            .foregroundStyle(Color.dockPrimaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dockPadding(DockSpacing.inspectorInset)
        }
    }
}
