import SwiftUI

struct BotAppearanceSettings: View {
    @ObservedObject private var store = BotAppearanceStore.shared

    var body: some View {
        BotAppearancePicker(selection: $store.standard)
    }
}

extension BotAppearance {
    // Fixed examples keep the three silhouettes and colors distinct across launches.
    fileprivate var previewSeed: String {
        switch self {
        case .herm: "example-835"
        case .scout: "example-92"
        case .puff: "example-148"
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
                let greeting = preset == .herm && hovered == preset
                DockTabSegment(isSelected: selected, showsSelectionMark: true, fillsWidth: true, height: 88, inset: 3) {
                    selection = preset
                } label: {
                    VStack(spacing: 4) {
                        BotFaceMark(
                            id: preset.previewSeed, size: 54,
                            animated: (hovered ?? selection) == preset,
                            mood: greeting ? .happy : .idle, showsToolRing: false, previewAppearance: preset
                        )
                        .modifier(
                            BotHoverReaction(
                                id: preset.previewSeed, size: 54, mood: .idle, enabled: preset == .herm,
                                intensity: preset.motion, hovered: greeting)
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
        .accessibilityLabel("Agent appearance")
    }
}
