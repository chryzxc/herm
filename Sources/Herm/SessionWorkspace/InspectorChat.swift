import SwiftUI

/// A chat open as an inspector tab: the same disposable projection split columns and detached
/// windows use. Closing the tab drops the view and its unsent draft; Hermes keeps the conversation.
@MainActor
final class InspectorChat {
    nonisolated let id = UUID()
    nonisolated let destination: QuickDestination
    let chat = EdgeQuickConversationModel(preservesTabDrafts: true)
    private let botChat: HermesSession?
    private weak var runtime: DockModel?
    private(set) weak var bots: BotModeModel?
    private(set) weak var gatewayControl: ControlCenterModel?

    init(
        destination: QuickDestination, botChat: HermesSession? = nil, runtime: DockModel, bots: BotModeModel?,
        control: ControlCenterModel? = nil
    ) {
        self.destination = destination
        self.botChat = botChat
        self.runtime = runtime
        self.bots = bots ?? runtime.botMode
        gatewayControl = control
        load()
    }

    func load() {
        guard let runtime else {
            chat.markGatewayUnavailable()
            return
        }
        if destination.sessionID == nil {
            chat.startNewChat(destination, runtime: runtime)
        } else {
            chat.startLoad(destination, runtime: runtime, botChat: botChat)
        }
    }

    /// A new chat matches once its first message gave it a session.
    func shows(_ other: QuickDestination) -> Bool {
        guard other.gatewayID == destination.gatewayID, let id = other.sessionID else { return false }
        if id == destination.sessionID { return other.profileID == destination.profileID }
        guard let conversation = chat.conversation else { return false }
        return conversation.currentSessionIDs.contains(id) && conversation.sessionProfileID == other.profileID
    }

    func stage(_ context: ChatContext) {
        guard let conversation = chat.conversation else { return }
        conversation.attachedContexts.removeAll { $0.id == context.id }
        conversation.attachedContexts.append(context)
        conversation.requestComposerFocus()
    }

    func shutdown() { chat.shutdown() }
}

/// Where a transcript's tabs open: beside its own chat, beside the chat hosting it, or nowhere.
enum ChatTabHost: Equatable {
    case own
    case workspace(String)
    case none

    @MainActor
    func workspace(for model: DockModel) -> String? {
        switch self {
        case .own: WorkspaceIdentity.session(model)
        case .workspace(let key): key
        case .none: nil
        }
    }
}

extension EnvironmentValues {
    @Entry var chatTabHost = ChatTabHost.own
}

struct InspectorChatView: View {
    let chat: InspectorChat
    let control: ControlCenterModel
    let fallbackBots: BotModeModel
    let workspace: String
    let isSameGateway: Bool

    var body: some View {
        SessionPaneChatContent(
            chat: chat.chat, control: chat.gatewayControl ?? control, bots: chat.bots ?? fallbackBots,
            metrics: .resolve(isFullscreen: false),
            accessories: SessionPaneChatAccessories(previewWorkspace: isSameGateway ? workspace : nil),
            onRetry: chat.load
        )
        .environment(\.chatTabHost, .workspace(workspace))
        // The composer only follows focus requests made while it is on screen.
        .task {
            await Task.yield()
            if chat.chat.conversation?.attachedContexts.isEmpty == false {
                chat.chat.conversation?.requestComposerFocus()
            }
        }
    }
}
