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

    static let waveHint = "Open Edit Profile to choose\naccessories like glasses or a scarf."
    static var wavePreview: DockHoverTipPreview {
        DockHoverTipPreview(
            contentID: waveHint,
            content: AnyView(
                Text(waveHint)
                    .dockFont(.control)
                    .foregroundStyle(Color.dockPrimaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            ))
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(BotAppearance.allCases, id: \.self) { preset in
                let selected = selection == preset
                let isWave = preset == .herm
                let greeting = isWave && hovered == preset
                let hint = isWave ? Self.waveHint : ""
                DockTabSegment(isSelected: selected, showsSelectionMark: true, fillsWidth: true, height: 88, inset: 3) {
                    selection = preset
                } label: {
                    VStack(spacing: 4) {
                        BotFaceMark(
                            id: preset.previewSeed, size: 54,
                            animated: (hovered ?? selection) == preset,
                            mood: greeting ? .happy : .idle, showsToolRing: false, source: .preview(preset)
                        )
                        .modifier(
                            BotHoverReaction(
                                id: preset.previewSeed, size: 54, mood: .idle, enabled: isWave,
                                intensity: preset.motion, hovered: greeting)
                        )
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                        HStack(spacing: 3) {
                            Text(preset.title).lineLimit(1)
                            if isWave {
                                DockIcon(.info, size: 12, color: DockAccentColor.orange.color)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .topTrailing) {
                        if selected { DockIcon(.check, size: 11).accessibilityHidden(true) }
                    }
                }
                .accessibilityLabel(preset.title)
                .accessibilityHint(hint)
                .dockHoverTip(hint, preview: isWave ? Self.wavePreview : nil)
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
