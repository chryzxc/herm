import SwiftUI

/// Keep the title and preview on one reading edge, including when actions replace the time.
struct SidebarConversationLines<Title: View, Detail: View>: View {
    let selected: Bool
    let hovered: Bool
    let focused: Bool
    let style: DockThemePalette
    @ViewBuilder let title: () -> Title
    @ViewBuilder let detail: () -> Detail
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: DockSidebarListMetrics.titleToPreview) {
            title().frame(minHeight: DockButtonSize.inline.height)
            HStack(spacing: 5) { detail() }
                .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
        }
        .dockPadding(.horizontal, DockSidebarListMetrics.sessionInset)
        .dockPadding(.vertical, 4)
        .frame(minHeight: DockSidebarListMetrics.sessionRowHeight)
        .background(alignment: .leading) {
            if selected || hovered || focused {
                DockThemeShape(theme: style.theme)
                    .fill(style.selectedFill.opacity(selected ? 1 : 0.4))
                    .overlay(alignment: .leading) {
                        if selected {
                            Rectangle().fill(style.accent).frame(width: 3, height: 24)
                                .padding(.leading, 1)
                        }
                    }
                    .animation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.16), value: selected)
            }
        }
        .contentShape(Rectangle())
        .dockPadding(.vertical, DockSidebarListMetrics.rowGap)
    }
}

/// Never let a folder or model mark displace a live request. Fit optional metadata only
/// when there is still room for the start of the message; identifiers remain in the hover tip.
struct SidebarConversationDetail<Badges: View>: View {
    let text: String?
    let status: SidebarSessionStatus
    let style: DockThemePalette
    @ViewBuilder let badges: () -> Badges

    var body: some View {
        HStack(spacing: 5) {
            if let text {
                Text(text)
                    .dockFont(.body, weight: status.requiresInput ? .medium : .regular)
                    .foregroundStyle(status.requiresInput ? Color.dockWarning : style.secondaryText)
                    .lineLimit(1)
                    .frame(minWidth: 80, maxWidth: .infinity, alignment: .leading)
            }
            if !status.requiresInput {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 2) { badges() }.fixedSize()
                    Color.clear.frame(width: 0, height: 0)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
