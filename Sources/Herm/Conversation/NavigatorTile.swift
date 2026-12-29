import SwiftUI

/// Mounted conversations show their actual speaker pattern; history never loads a transcript.
struct NavigatorTile<Thumbnail: View>: View {
    let title: String
    let host: String
    let project: String?
    let status: String
    let metadata: String
    let column: Int?
    let active: Bool
    let targeted: Bool
    let selectable: Bool
    @ViewBuilder let thumbnail: Thumbnail
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let column {
                    DockIcon(.columns)
                    Text("\(column)").monospacedDigit().accessibilityLabel("Column \(column)")
                    Text(host).truncationMode(.middle)
                } else {
                    DockIcon(.chatCircle)
                }
                if let project { Text(project).truncationMode(.middle) }
                Spacer(minLength: 0)
                if targeted {
                    DockIconLabel("Split beside", icon: .squareSplitHorizontal).layoutPriority(1)
                } else if status != "Other" {
                    Text(status).fontWeight(.medium).foregroundStyle(Color.dockAccent)
                }
            }
            .font(.system(size: 11)).foregroundStyle(Color.dockSecondaryText)
            .padding(.trailing, selectable ? 24 : 0)
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.dockPrimaryText)
            if column != nil {
                HStack(spacing: 12) {
                    thumbnail.frame(maxWidth: .infinity)
                    if targeted {
                        Divider()
                        DockIcon(.plus).frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 70).padding(10)
                .dockWell(.sunken, stroke: active || targeted ? .dockAccent : nil)
            }
            Text(metadata).font(.system(size: 11)).foregroundStyle(Color.dockSecondaryText)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dockListRow(isHighlighted: active || targeted)
        .scaleEffect(targeted && !reduceMotion ? 0.97 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: targeted)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct NavigatorEmpty: View {
    let title: String
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                DockIcon(.browsers, size: 44, color: .dockSecondaryText).padding(8)
                DockIcon(.magnifyingGlass, size: 26, color: .dockAccent)
            }.accessibilityHidden(true)
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.dockPrimaryText)
            Button(actionTitle, action: action).buttonStyle(.dockSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
