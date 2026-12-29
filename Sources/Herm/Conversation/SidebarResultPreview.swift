import SwiftUI

struct SidebarResultPreview: View, Hashable {
    var reason: String?
    var result: String?
    var artifact: String?

    var lines: [String] { [reason, result, artifact].compactMap { $0 } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let reason {
                Text(reason).fontWeight(.semibold).foregroundStyle(Color.dockWarning)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true).help(reason)
            }
            if let result { Text(result).lineLimit(4).fixedSize(horizontal: false, vertical: true) }
            if let artifact {
                HStack(spacing: 5) {
                    DockIcon(.paperclip, size: 12, color: .dockSecondaryText).accessibilityHidden(true)
                    Text(artifact).lineLimit(1).truncationMode(.middle)
                }
                .foregroundStyle(Color.dockSecondaryText)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("File: \(artifact)")
            }
        }
        .accessibilityElement(children: .combine)
    }
}
