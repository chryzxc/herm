import Foundation
import Observation

@MainActor
@Observable
final class WorkspaceGeometry {
    @ObservationIgnored private(set) var width: CGFloat = 1200
    private(set) var expandedConversationMinimum = DesktopWorkspaceFractions.minimumConversationWidth(
        isFullscreen: true)

    func updateWidth(_ newWidth: CGFloat, hidesChatList: () -> Bool) -> Bool {
        let previouslyHidden = hidesChatList()
        width = newWidth
        let minimum = min(
            DesktopWorkspaceFractions.minimumConversationWidth(isFullscreen: true),
            max(360, newWidth - 52 - 2 - 360))
        if expandedConversationMinimum != minimum {
            expandedConversationMinimum = minimum
        }
        return previouslyHidden != hidesChatList()
    }
}
