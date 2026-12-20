import SwiftUI

/// Shared layout for Activity and item-specific status bar previews.
struct WorkspaceActivityTray: View {
    let preview: StatusBarLayout.Preview
    @ObservedObject var state: EdgeNotchState
    let perform: (StatusBarEntry.Action) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                DockIcon(preview.icon, size: 14, color: .dockSecondaryText).accessibilityHidden(true)
                Text(preview.title).dockFont(.rowTitle).accessibilityAddTraits(.isHeader)
            }
            .dockPadding(.horizontal, 16)
            .dockPadding(.vertical, 12)

            Color.dockBorder.frame(height: DockLayout.hairline)

            VStack(alignment: .leading, spacing: 8) {
                Text(preview.headline).dockFont(.body, weight: .medium)
                if let detail = preview.detail {
                    Text(detail).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(preview.rows) { row in
                    previewRow(row)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .dockPadding(.horizontal, 16)
            .dockPadding(.vertical, 12)

            if preview.footerAction != .none {
                Color.dockBorder.frame(height: DockLayout.hairline)
                Button {
                    perform(preview.footerAction)
                } label: {
                    HStack(spacing: 5) {
                        Text(preview.footerTitle)
                        DockIcon(.arrowRight, size: 11).accessibilityHidden(true)
                    }
                }
                .buttonStyle(.dockLink)
                .dockPadding(.horizontal, 16)
                .dockPadding(.vertical, 10)
            }
        }
        .dockButtonSize(.compact)
        .frame(width: 344)
        .foregroundStyle(Color.dockPrimaryText)
    }

    @ViewBuilder private func previewRow(_ row: StatusBarLayout.Preview.Row) -> some View {
        let label = HStack(alignment: .top, spacing: 8) {
            previewIcon(row)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(row.title).dockFont(.rowTitle).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if let name = row.task?.gatewayName { GatewaySessionPill(name: name) }
                }
                if !row.status.isEmpty {
                    Text(row.status).dockFont(.metadata).lineLimit(1)
                        .foregroundStyle(Color.dockSecondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if row.action != .none {
                DockIcon(.caretRight, size: 10, color: .dockSecondaryText)
                    .frame(height: 16)
                    .accessibilityHidden(true)
            }
        }
        if row.action == .none {
            label.accessibilityElement(children: .combine)
        } else {
            Button {
                perform(row.action)
            } label: {
                label.contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .help("Open \(row.title)")
        }
    }

    @ViewBuilder private func previewIcon(_ row: StatusBarLayout.Preview.Row) -> some View {
        if let avatar = row.avatar(in: state.bots, images: state.avatarImages) {
            BotAvatarView(bot: avatar.bot, imageData: avatar.imageData, size: 20, mood: row.botMood)
                .accessibilityLabel(avatar.bot.name)
        } else {
            DockIcon(row.icon, size: 13, color: .dockSecondaryText)
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
        }
    }
}

extension StatusBarLayout.Preview.Row {
    func avatar(in bots: [BotSummary], images: [String: Data]) -> BotAvatarSource? {
        // Only the extra working Bots from the primary activity board use a bare profile ID.
        if let task { return task.avatar(in: bots, images: images) }
        guard let botID, let bot = bots.first(where: { $0.id == botID }) else { return nil }
        return BotAvatarSource(bot: bot, imageData: images[botID])
    }

    var botMood: BotMood {
        guard let task else { return botID == nil ? .idle : .tool }
        guard let state = task.activityState else { return task.isStatusCurrent ? .idle : .offline }
        return state == .running && task.isQueued ? .queued : state.botMood
    }
}
