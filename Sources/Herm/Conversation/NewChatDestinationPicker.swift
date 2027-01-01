import SwiftUI

/// Chooses the gateway and bot of a chat with nothing sent yet. The draft moves along.
struct NewChatDestinationPicker: View {
    let router: ChatContextRouter
    let gatewayID: String
    let gatewayName: String
    let isLocal: Bool
    let profileID: String
    @ObservedObject var bots: BotModeModel

    var body: some View {
        let bot = bots.bots.first { $0.id == profileID }
        HStack(spacing: 2) {
            if router.hasSeveralGateways {
                DockMenu {
                    NewChatGatewayRows(router: router)
                } label: {
                    label(gatewayName) {
                        DockIcon(isLocal ? .desktop : .globe, size: 13)
                    }
                }
                .help("Choose the gateway this chat starts on")
                .accessibilityLabel("Choose gateway").accessibilityValue(gatewayName)
            }
            DockMenu {
                NewChatBotRows(router: router, gatewayID: gatewayID, profileID: profileID)
            } label: {
                label(bot?.name ?? profileID) {
                    if let bot {
                        BotAvatarView(bot: bot, imageData: bots.avatarImages[bot.id], size: 16, animated: false)
                    }
                }
            }
            .help("Choose the bot this chat starts with")
            .accessibilityLabel("Choose bot").accessibilityValue(bot?.name ?? profileID)
        }
        .dockPadding(.horizontal, 8)
        .frame(height: 28)
    }

    private func label(_ title: String, @ViewBuilder icon: () -> some View) -> some View {
        HStack(spacing: 6) {
            icon().accessibilityHidden(true)
            Text(title).lineLimit(1).truncationMode(.middle)
            DockIcon(.caretDown, size: 10).accessibilityHidden(true)
        }
        .dockFont(.metadata)
        .foregroundStyle(Color.dockSecondaryText)
        .dockPadding(.horizontal, 6)
        .frame(maxWidth: 160)
        .fixedSize(horizontal: true, vertical: false)
        .frame(height: 24)
    }
}

/// Its own view, so connected gateways are read when the menu opens.
private struct NewChatGatewayRows: View {
    let router: ChatContextRouter

    var body: some View {
        let current = router.model?.gatewaySettings.id
        ForEach(router.draftGateways, id: \.id) { option in
            DockMenuCheckRow(
                title: option.title, isSelected: option.id == current,
                leading: AnyView(DockIcon(option.icon, size: 13, color: .dockSecondaryText)), detail: nil
            ) {
                if let id = option.id, id != current { router.moveDraft(toGatewayID: id) }
            }
        }
    }
}

private struct NewChatBotRows: View {
    let router: ChatContextRouter
    let gatewayID: String
    let profileID: String

    var body: some View {
        let choices = router.currentGatewayBotChoices
        if choices.isEmpty {
            DockEmptyState(title: "No bots available", detail: "Reconnect this gateway to choose a bot.")
                .dockPadding(12)
                .frame(width: 240)
        } else {
            BotChatPickerRows(rows: choices) { choice in
                DockMenuCheckRow(
                    title: choice.bot.name, isSelected: choice.bot.id == profileID,
                    leading: AnyView(
                        BotAvatarView(bot: choice.bot, imageData: choice.avatar, size: 18, animated: false)),
                    detail: nil
                ) {
                    if choice.bot.id != profileID {
                        router.moveDraft(toGatewayID: gatewayID, profileID: choice.bot.id)
                    }
                }
            }
            .frame(width: 214)
        }
    }
}
