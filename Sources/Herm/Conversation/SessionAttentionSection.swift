import SwiftUI

struct SessionAttentionSection<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let count: Int
    @Binding var expanded: Bool
    let style: DockThemePalette
    var priorityReason: String?
    var nextDecision: DockIconButton? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        let amber = style.color(.amber)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: DockSpacing.micro) {
                Button {
                    expanded.toggle()
                } label: {
                    HStack(spacing: 8) {
                        DockIcon(.warning, size: 16, weight: .fill, color: amber)
                            .frame(width: 20)
                            .accessibilityHidden(true)
                        Text("Needs you").dockFont(.navigation, weight: .semibold).layoutPriority(1)
                        Text("\(count)").monospacedDigit()
                            .dockStatusPill(tint: style.fill(.amber), compact: true)
                            .contentTransition(.numericText())
                            .animation(DockMotion.animation(reduceMotion: reduceMotion), value: count)
                        Spacer(minLength: 0)
                        if !expanded, let priorityReason {
                            Text(priorityReason).dockFont(.metadata).foregroundStyle(style.metadataText)
                        }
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
                .help(expanded ? "Collapse requests from all agents" : "Show requests from all agents")
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                if expanded { nextDecision }
            }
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
                        Text("·").accessibilityHidden(true)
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
