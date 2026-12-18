import SwiftUI

/// Hover card for a sidebar session row, styled like the bot rail's profile tip:
/// identity up top, reported metadata as pills, then the latest preview.
struct SessionRowHoverCard: View {
    let session: HermesSession
    var ownerBot: BotSummary?
    var ownerAvatar: Data?
    var gatewayName: String?
    var isLocalGateway = false
    var repositoryName: String?
    var status: SidebarSessionStatus = .none

    var body: some View {
        let source = session.sourceBadgeTitle
        let preview = Self.nonEmpty(session.displayPreview)
        let repository = Self.nonEmpty(repositoryName)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                if let ownerBot {
                    BotAvatarView(bot: ownerBot, imageData: ownerAvatar, size: 36, animated: false, mood: .idle)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.displayTitle)
                        .dockFont(.navigation, weight: .semibold)
                        .foregroundStyle(Color.dockPrimaryText)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail {
                        Text(detail)
                            .dockFont(.metadata)
                            .foregroundStyle(Color.dockSecondaryText)
                            .lineLimit(1)
                    }
                }
            }
            if gatewayName != nil || ownerBot != nil || source != nil || repository != nil {
                HStack(spacing: 6) {
                    if let gatewayName { GatewaySessionPill(name: gatewayName, isLocal: isLocalGateway) }
                    if let ownerBot { SessionProfilePill(bot: ownerBot, imageData: ownerAvatar) }
                    if let source { SessionSourcePill(title: source, showsName: true) }
                    if let repository {
                        HStack(spacing: 4) {
                            DockIcon(.folder, size: 11)
                            Text(repository).dockFont(.metadata, weight: .medium).lineLimit(1)
                        }
                        .foregroundStyle(Color.dockSecondaryText)
                        .dockPill(tint: .dockSecondaryText)
                    }
                }
            }
            if let preview {
                Color.dockBorderLight.frame(height: DockLayout.hairline)
                Text(preview)
                    .dockFont(.body)
                    .foregroundStyle(Color.dockPrimaryText)
                    .lineSpacing(2)
                    .lineLimit(8)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Status, last update, and message count: only what Hermes reported.
    private var detail: String? {
        var parts: [String] = []
        if status != .none { parts.append(status.label) }
        if let date = session.lastUpdatedAt { parts.append(SidebarSessionTime.short(date)) }
        if session.messageCount > 0 {
            parts.append("\(session.messageCount) \(session.messageCount == 1 ? "message" : "messages")")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}
