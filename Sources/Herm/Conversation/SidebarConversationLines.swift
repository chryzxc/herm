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
                    .fill(style.selectedFill.opacity(selected ? 1 : (focused ? 0.7 : 0.4)))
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
                    .dockFont(.metadata, weight: status.requiresInput ? .medium : .regular)
                    .foregroundStyle(status.requiresInput ? Color.dockWarning : style.metadataText)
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

/// Keeps the trailing status mounted so it can load, but takes no width until it has something to
/// show. The provider mark then ends on the same edge as the timestamp above it.
struct SidebarStatusSlot: Layout {
    var gap: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(.unspecified) ?? .zero
        return size.width > 0 ? CGSize(width: size.width + gap, height: size.height) : .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(
            at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
    }
}
