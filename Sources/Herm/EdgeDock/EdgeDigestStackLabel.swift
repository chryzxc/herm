import SwiftUI

struct EdgeDigestStackLabel: View {
    let title: String
    let profile: String
    let count: Int

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(profile).foregroundStyle(Color.dockSecondaryText)
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            Text("\(count) updates").monospacedDigit().foregroundStyle(Color.dockSecondaryText).fixedSize()
        }
        .accessibilityElement(children: .combine)
    }
}
