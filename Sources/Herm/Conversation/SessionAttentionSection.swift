import SwiftUI

struct SessionAttentionSection<Content: View>: View {
    let count: Int
    @Binding var expanded: Bool
    let style: DockThemePalette
    var priorityReason: String?
    @ViewBuilder let content: () -> Content

    var body: some View {
        let amber = style.color(.amber)
        VStack(alignment: .leading, spacing: 4) {
            Button {
                expanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    DockIcon(.warning, size: 16, weight: .fill, color: amber)
                        .frame(width: 20)
                        .accessibilityHidden(true)
                    Text("Needs you").dockFont(.navigation, weight: .semibold)
                    Text("\(count)").monospacedDigit()
                        .dockStatusPill(tint: style.fill(.amber), compact: true)
                    Spacer(minLength: 0)
                    Text(expanded ? "All agents" : priorityReason ?? "All agents")
                        .dockFont(.metadata).foregroundStyle(style.metadataText)
                    DockIcon(.caretRight, size: 10, color: style.metadataText)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                }
                .lineLimit(1)
                .foregroundStyle(style.primaryText)
                .dockPadding(.horizontal, 4)
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if expanded {
                ScrollView {
                    VStack(spacing: 0) { content() }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: CGFloat(min(count, 2)) * SessionAttentionRow.height)
            }
            Divider().dockPadding(.top, 4)
        }
        .dockPadding(.horizontal, 8)
        .dockPadding(.top, 4)
        .dockPadding(.bottom, 8)
    }
}

struct SessionAttentionRow: View {
    static let height: CGFloat = 52
    let title: String
    let reason: String
    let owner: String
    let bot: BotSummary?
    let avatar: Data?
    let style: DockThemePalette
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Group {
                    if let bot {
                        BotAvatarView(bot: bot, imageData: avatar, size: 20, animated: false, orbits: false)
                    } else {
                        DockIcon(.info, size: 15, color: style.color(.amber))
                    }
                }
                .frame(width: 20)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).dockFont(.rowTitle).foregroundStyle(style.primaryText)
                    HStack(spacing: 5) {
                        Text(reason).layoutPriority(1)
                        Text("·")
                        Text(owner).foregroundStyle(style.metadataText)
                    }
                    .dockFont(.metadata)
                    .foregroundStyle(style.secondaryText)
                }
            }
            .lineLimit(1)
            .dockPadding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .help("\(title)\n\(reason) · \(owner)")
    }
}
