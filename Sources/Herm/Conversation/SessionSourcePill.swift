import SwiftUI

/// A session's reported origin, shared by conversation list rows.
struct SessionSourcePill: View {
    let title: String
    /// Rows show the brand mark alone in its pill; hover cards add its name beside it.
    var showsName = false

    private var brandMark: String? { Self.brandMark(for: title) }

    /// Bundled brand mark (Resources/ProviderIcons) for a source title from
    /// `HermesSession.sourceTitle`; nil keeps the labeled pill. `-color` marks
    /// keep their brand colors, the rest follow the theme.
    static func brandMark(for title: String) -> String? {
        switch title {
        case "Slack": "slack-color"
        case "Discord": "discord-color"
        case "Telegram": "telegram-color"
        case "WhatsApp": "whatsapp-color"
        case "Signal": "signal-color"
        case "BlueBubbles": "imessage-color"
        case "Google Chat": "googlechat-color"
        case "Microsoft Teams": "teams-color"
        case "Mattermost": "mattermost-color"
        case "Matrix": "matrix"
        case "LINE": "line-color"
        case "ntfy": "ntfy-color"
        case "SimpleX": "simplex"
        case "Home Assistant": "homeassistant-color"
        case "QQ": "qq-color"
        case "WeChat": "wechat-color"
        default: nil
        }
    }

    /// Generic glyph for sources without a brand mark.
    static func icon(for title: String) -> Ph {
        switch title {
        case "Email": .envelope
        case "SMS": .chatText
        case "IRC": .hash
        case "Webhook", "Microsoft Graph": .webhooksLogo
        case "API server", "A2A", "Relay": .plugsConnected
        case "Cron", "Cron output", "Automation": .clock
        default: .chatCenteredText
        }
    }

    var body: some View { label.dockPill(compact: true).fixedSize() }

    private var label: some View {
        Group {
            if let name = brandMark, let image = ProviderMark.image(named: name) {
                // Messaging platforms are recognizable by their mark alone; an icon-only pill keeps the row's width for the preview.
                HStack(spacing: 4) {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .foregroundStyle(Color.dockPrimaryText)
                        .frame(width: 12, height: 12)
                    if showsName {
                        Text(title).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).lineLimit(1)
                    }
                }
            } else {
                HStack(spacing: 4) {
                    DockIcon(Self.icon(for: title), size: 12)
                    Text(title)
                }
                .foregroundStyle(Color.dockSecondaryText)
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Source: \(title)")
        .help("Session from \(title)")
    }
}

/// The bot that owns a conversation in the all-profiles list: avatar and
/// name, the same identity a bot reply shows in the chat.
struct SessionProfilePill: View {
    let bot: BotSummary
    let imageData: Data?

    var body: some View {
        HStack(spacing: 4) {
            BotAvatarView(bot: bot, imageData: imageData, size: 14, animated: false, orbits: false)
            Text(bot.name)
                .dockFont(.metadata, weight: .medium)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(Color.dockSecondaryText)
        .dockPill(compact: true)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Bot: \(bot.name)")
    }
}
