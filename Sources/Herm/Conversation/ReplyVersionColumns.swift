import SwiftUI

struct ReplyVersionColumns: View {
    let earlier: String
    let latest: String
    let isOriginal: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            column(isOriginal ? "Original" : "Earlier", text: earlier)
            Divider()
            column("Latest", text: latest)
        }
        .textSelection(.enabled)
    }

    private func column(_ title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).fontWeight(.medium).accessibilityAddTraits(.isHeader)
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
