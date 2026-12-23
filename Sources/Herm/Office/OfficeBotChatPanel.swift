import SwiftUI

/// A bot's persistent chat shown in the Office side panel, so chatting never leaves the page.
/// It opens the chat in the workspace conversation, the same path the sidebar's Bot Chat
/// uses, and renders that conversation with the split pane's transcript and composer.
struct OfficeBotChatPanel: View {
    let bot: BotSummary
    let runtime: DockModel
    let control: ControlCenterModel
    let bots: BotModeModel
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            OfficeInspectorHeader(title: bot.name, onClose: onClose) {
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
        .onAppear { runtime.resumeBotChat(bot) }
    }
}
