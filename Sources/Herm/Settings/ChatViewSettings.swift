import SwiftUI

struct ChatViewSettings: View {
    static let gridViewKey = "herm.chats.gridView"
    @AppStorage(gridViewKey) private var gridView = false
    @AppStorage(DockWorkspaceScale.preferenceKey) private var textSize = DockWorkspaceScale.defaultTextSize

    var body: some View {
        SettingsLayoutPreview(
            setting: .chat, gridView: gridView, textSize: textSize, apply: { gridView = $0 })
    }
}
