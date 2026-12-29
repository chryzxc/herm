import SwiftUI

struct SidebarResultPreview: View, Hashable {
    var reason: String?
    var result: String?
    var artifact: String?

    var lines: [String] { [reason, result, artifact].compactMap { $0 } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let reason { Text(reason).fontWeight(.medium).lineLimit(1).help(reason) }
            if let result { Text(result).lineLimit(4).fixedSize(horizontal: false, vertical: true) }
            if let artifact {
                Text("File: \(artifact)").foregroundStyle(Color.dockSecondaryText).lineLimit(1).truncationMode(.middle)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
