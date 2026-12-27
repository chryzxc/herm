import SwiftUI

struct EdgePreviewEmptyState: View {
    let icon: Ph
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: DockSpacing.tight) {
            DockIcon(icon, size: 24, color: .dockMetadataText)
                .accessibilityHidden(true)
                .dockPadding(.bottom, 4)
            Text(title)
                .dockFont(.body, weight: .semibold)
            Text(detail)
                .dockFont(.body)
                .foregroundStyle(Color.dockSecondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 260)
        .dockPadding(.horizontal, 10)
        .dockPadding(.vertical, 12)
        .frame(maxWidth: .infinity)
    }
}
