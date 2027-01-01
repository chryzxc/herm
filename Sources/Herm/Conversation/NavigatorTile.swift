import SwiftUI

struct NavigatorTile: View {
    let title: String
    let status: String
    let metadata: String
    /// Short age such as "5m"; replaced by the split control while the pointer is over the row.
    let age: String
    let isOpen: Bool
    let active: Bool
    let targeted: Bool
    let showsControl: Bool
    @DockChromeTheme private var theme

    private var busy: Bool { status != "Other" }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).dockFont(.body, weight: isOpen || busy ? .semibold : .regular)
                    .foregroundStyle(Color.dockPrimaryText)
                if isOpen {
                    HStack(spacing: 6) {
                        state
                        Text(metadata)
                    }.dockFont(.metadata)
                }
            }.layoutPriority(1)
            Spacer(minLength: 0)
            if !isOpen {
                if busy || targeted { state.dockFont(.metadata) } else { Text(metadata).dockFont(.metadata) }
            }
            Text(age).dockFont(.metadata).monospacedDigit().opacity(showsControl ? 0 : 1)
                .frame(width: 28, alignment: .trailing)
        }
        .foregroundStyle(Color.dockSecondaryText)
        .lineLimit(1)
        .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
        .dockPadding(.horizontal, DockSpacing.group)
        .dockPadding(.vertical, isOpen ? DockSpacing.control : DockSpacing.micro)
        .dockSelectionBackground(
            DockThemeShape(theme: theme, delta: -1), active: active || targeted,
            fill: DockThemePalette(theme: theme).selectedFill, allowsInvert: false, theme: theme
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var state: some View {
        if targeted {
            DockIconLabel("Split beside", icon: .squareSplitHorizontal).fixedSize()
        } else if busy {
            Text(status).foregroundStyle(Color.dockAccent).fixedSize()
        }
    }
}

struct NavigatorEmpty: View {
    let title: String
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        DockEmptyState(title: title, icon: .magnifyingGlass) {
            Button(actionTitle, action: action).buttonStyle(.dockSecondary)
        }.dockPadding(.vertical, 8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct NavigatorLayoutGlyph: View {
    let shares: [CGFloat]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(shares.indices, id: \.self) { index in
                RoundedRectangle(cornerRadius: 2).frame(width: 38 * shares[index], height: 20)
                    .opacity(index == 0 ? 0.85 : 0.45)
            }
        }.accessibilityHidden(true)
    }
}
