import SwiftUI

struct NavigatorTile: View {
    let title: String
    let status: String
    let metadata: String
    let isOpen: Bool
    let active: Bool
    let targeted: Bool
    let selectable: Bool

    var body: some View {
        HStack(spacing: 10) {
            DockIcon(isOpen ? .columns : .chatCircle, size: 15)
                .foregroundStyle(Color.dockSecondaryText).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).dockFont(.rowTitle, weight: .medium).foregroundStyle(Color.dockPrimaryText)
                HStack(spacing: 6) {
                    if targeted {
                        DockIconLabel("Split beside", icon: .squareSplitHorizontal).layoutPriority(1)
                    } else if status != "Other" {
                        Text(status).foregroundStyle(Color.dockAccent).layoutPriority(1)
                    }
                    Text(metadata)
                }.dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, selectable ? 28 : 0)
        .dockListRow(isHighlighted: active || targeted)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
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
