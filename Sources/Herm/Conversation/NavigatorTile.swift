import SwiftUI

/// Content of both the overview button and its drag preview. The host supplies card and ink roles.
struct NavigatorTile: View {
    let title: String
    let host: String
    let project: String?
    let status: String
    let metadata: String
    let preview: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(host).truncationMode(.middle)
                Spacer(minLength: 2)
                Text(status).fontWeight(.medium)
            }.font(.caption).lineLimit(1)
            Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            if let project { Text(project).font(.caption).lineLimit(1).truncationMode(.middle) }
            if let preview {
                Text(preview).font(.system(size: 12)).lineLimit(2).foregroundStyle(Color.dockSecondaryText)
            }
            Spacer(minLength: 0)
            Text(metadata).font(.caption).lineLimit(1).foregroundStyle(Color.dockSecondaryText)
        }
        .frame(maxWidth: .infinity, minHeight: 116, maxHeight: 116, alignment: .topLeading)
        .padding(10)
        .accessibilityElement(children: .combine)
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
