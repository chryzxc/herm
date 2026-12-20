import SwiftUI

struct BotAppearanceSettings: View {
    @ObservedObject private var store = BotAppearanceStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var compact = false

    var body: some View {
        VStack(spacing: 0) {
            BotAppearancePicker(selection: $store.standard)
                .dockPadding(.bottom, 8)
            Divider().overlay(Color.dockBorderLight)
            gestureRow(
                "Activity gestures", "Avatars hop, lean and nod as work changes. Status expressions stay visible.",
                isOn: $store.activityGestures)
            Divider().overlay(Color.dockBorderLight)
            gestureRow(
                "Hover gestures", "Avatars greet you or follow the pointer while keeping their current status.",
                isOn: $store.hoverGestures)
            if reduceMotion {
                Text("Reduce Motion is on in macOS. Bot gestures are paused.")
                    .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func gestureRow(_ title: String, _ detail: String, isOn: Binding<Bool>) -> some View {
        SettingsPreferenceRow(title: title, detail: compact ? "" : detail) {
            SettingsPreferenceSwitch(isOn: isOn)
                .help(detail)
        }
    }
}

/// The same three choices in quick settings, Appearance and the profile editor.
struct BotAppearancePicker: View {
    @Binding var selection: BotAppearance
    @State private var hovered: BotAppearance?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(BotAppearance.allCases, id: \.self) { preset in
                let selected = selection == preset
                DockTabSegment(isSelected: selected, showsSelectionMark: true, fillsWidth: true, height: 96, inset: 3) {
                    selection = preset
                } label: {
                    VStack(spacing: 6) {
                        BotFaceMark(
                            id: preset == .scout ? "example-92" : "face-preview", size: 54,
                            animated: (hovered ?? selection) == preset,
                            mood: preset == .herm ? .tool : .idle, showsToolRing: false, previewAppearance: preset
                        )
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                        Text(preset.title).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .topTrailing) {
                        if selected { DockIcon(.check, size: 11).accessibilityHidden(true) }
                    }
                }
                .accessibilityLabel(preset.title)
                .onHover { inside in
                    if inside { hovered = preset } else if hovered == preset { hovered = nil }
                }
            }
        }
        .dockTabTrack()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Bot appearance")
    }
}
