import SwiftUI

enum OfficeChatTarget {
    case main(BotSummary)
    case session(BotSummary, HermesSession)
    case group(String)

    var id: ProfileScopedID {
        switch self {
        case .main(let bot): ProfileScopedID(profileID: bot.id, resourceID: "main")
        case .session(let bot, let session): ProfileScopedID(profileID: bot.id, resourceID: "session:" + session.id)
        case .group(let id): ProfileScopedID(profileID: nil, resourceID: "group:" + id)
        }
    }
}

struct OfficeBotChatPanel: View {
    let target: OfficeChatTarget
    let runtime: DockModel
    let control: ControlCenterModel
    let bots: BotModeModel
    let onClose: () -> Void

    var body: some View {
        switch target {
        case .main(let bot):
            conversation(bot, session: nil)
        case .session(let bot, let session):
            conversation(bot, session: session)
        case .group(let id):
            GroupChatView(
                store: bots.groupChats, botMode: bots, roomID: id,
                metrics: ConversationWorkspaceMetrics.resolve(isFullscreen: false),
                quotaControl: control, gatewaySharesMacFiles: runtime.sharesMacWorkspace,
                toolbar: { identity, actions in
                    AnyView(
                        HStack(spacing: 4) {
                            DockIconButton(icon: .arrowLeft, label: "Back to Office chats", action: onClose)
                            identity
                            Spacer(minLength: 0)
                            actions
                        }.dockPadding(8))
                }, onDisbanded: onClose, onPopOut: nil)
        }
    }

    private func conversation(_ bot: BotSummary, session: HermesSession?) -> some View {
        VStack(spacing: 0) {
            OfficeInspectorHeader(
                title: session?.displayTitle ?? bot.name, subtitle: session == nil ? "Main chat" : bot.name,
                onClose: onClose
            ) {
                BotAvatarView(bot: bot, imageData: bots.avatarImages[bot.id], size: 34)
            }
            Divider()
            SessionPaneChat(
                model: runtime, control: control, bots: bots,
                metrics: ConversationWorkspaceMetrics.resolve(isFullscreen: false),
                accessories: SessionPaneChatAccessories(isStandalone: true)
            )
            .environment(\.composerReservesFolderBar, false)
            .environment(\.chatTabHost, .none)
        }
        .onAppear {
            if let session { runtime.resumeSession(session, profileID: bot.id) } else { runtime.resumeBotChat(bot) }
        }
    }
}
