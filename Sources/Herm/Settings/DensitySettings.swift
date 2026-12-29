import SwiftUI

struct DensitySettings: View {
    @AppStorage(DockWorkspaceScale.preferenceKey) private var textSize = DockWorkspaceScale.defaultTextSize
    @AppStorage(ChatViewSettings.gridViewKey) private var gridView = false

    var body: some View {
        SettingsLayoutPreview(
            setting: .density, gridView: gridView, textSize: textSize,
            apply: { textSize = $0 ? DockWorkspaceScale.compactTextSize : DockWorkspaceScale.defaultTextSize })
    }
}
