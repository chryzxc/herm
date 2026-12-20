import SwiftUI

/// A material, typography and Herm Faces specimen, never a projection of
/// session activity. Explicit theme inputs let every tile render without
/// changing the global theme.
struct DockSkinSpecimen: View {
    let theme: DockThemeID
    /// Sample Bots in states that show each skin's face tone, ring and badges.
    static let faces: [(id: String, mood: BotMood)] = [
        ("herm", .idle), ("rook", .tool), ("comms", .approval), ("aster", .done),
    ]
    @Environment(\.colorScheme) private var colorScheme

    private var palette: DockThemePalette { DockThemePalette(theme: theme) }
    private var style: DockThemeStyle { theme.style }
    private var panel: DockThemeShape {
        DockThemeShape(cornerRadius: style.paneRadius, role: .pane, geometry: style.geometry)
    }

    var body: some View {
        DockSkinSpecimenHost(theme: theme, colorScheme: colorScheme) {
            specimen
        }
        .frame(height: 148)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private var specimen: some View {
        HStack(spacing: 0) {
            VStack(spacing: 10) {
                selection
                Circle().fill(palette.secondaryText.opacity(0.3)).frame(width: 6, height: 6)
                Circle().fill(palette.secondaryText.opacity(0.3)).frame(width: 6, height: 6)
                Spacer(minLength: 0)
                DockSkinSwitch(theme: theme, isOn: true)
                    .frame(width: 38, height: 22)
                    .scaleEffect(0.65)
                    .frame(width: 25, height: 15)
            }
            .padding(.vertical, 14)
            .frame(width: 38)
            .frame(maxHeight: .infinity)
            .dockShellChrome(palette: palette)

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 3) {
                    Text("Herm")
                        .dockFont(.pageTitle, weight: .semibold, design: style.fontDesign)
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                    Spacer(minLength: 0)
                    origin
                }
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    if theme.presentation.showsComposerPrompt {
                        DockIcon(.terminal, size: 13, color: palette.accent)
                        Text("pwd")
                            .dockFont(.metadata, weight: .medium, design: .monospaced)
                            .foregroundStyle(palette.primaryText)
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                typeSample
                                Text("012")
                                    .dockFont(.metadata, weight: .regular, design: .monospaced)
                                    .foregroundStyle(palette.secondaryText)
                            }
                            typeSample
                        }
                    }
                    Spacer(minLength: 0)
                    action
                }
                .padding(8)
                .background { surface }
                Spacer(minLength: 4)
                HStack(spacing: 0) {
                    ForEach(Self.faces, id: \.id) { face in
                        if face.id != Self.faces.first?.id {
                            Spacer(minLength: 0)
                        }
                        BotFaceMark(id: face.id, size: 24, mood: face.mood, theme: theme)
                    }
                }
                .frame(maxWidth: 128)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(height: 148)
        // Native-material tokens are translucent; the specimen needs a solid base.
        .background(palette.windowBackground.overlay(DockBackdrop(style: style, accent: palette.accent)))
        .background(
            theme.appearance == .dark || (theme.appearance == .system && colorScheme == .dark)
                ? Color.black : Color.white
        )
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    /// Built-in or Imported, in the skin's own ink and surface so it reads on any specimen.
    private var origin: some View {
        // The skin's own ink and outline, not the app's: the pill must read on every specimen.
        Text(theme.originLabel)
            .dockFont(.compactStatus, weight: .medium)
            .foregroundStyle(palette.secondaryText)
            .fixedSize()
            .dockPill(tint: palette.surface2, solid: true, outline: palette.divider)
    }

    private var typeSample: some View {
        Text("Aa")
            .dockFont(.pageTitle, weight: .semibold, design: style.fontDesign)
            .foregroundStyle(palette.primaryText)
    }

    private var action: some View {
        DockIcon(.arrowUp, size: 14, color: DockPrimaryButtonStyle.foregroundColor(theme))
            .frame(width: 28, height: 24)
            .background {
                if theme.usesNativeMaterial {
                    DockThemeShape.action(theme: theme).fill(palette.accent)
                } else {
                    DockActionSurface(
                        theme: theme, tint: palette.accent, pressed: false, hovered: false, destructive: false)
                }
            }
    }

    private var selection: some View {
        let shape = DockThemeShape(cornerRadius: style.controlRadius, geometry: style.geometry)
        return Text("H")
            .dockFont(.body, weight: .semibold, design: style.fontDesign)
            .foregroundStyle(style.selection == .invert ? palette.background : palette.primaryText)
            .frame(width: 26, height: 26)
            .dockSelectionBackground(shape, active: true, fill: palette.selectedFill, theme: theme)
    }

    @ViewBuilder private var surface: some View {
        if style.chrome == .open {
            Color.clear.overlay(alignment: .bottom) { palette.accent.frame(height: 2) }
        } else {
            panel.fill(palette.surface.opacity(theme.usesNativeMaterial ? 1 : style.cardFill))
                .overlay {
                    if style.material == .glass {
                        panel.stroke(
                            LinearGradient(
                                colors: [palette.primaryText.opacity(0.18), palette.divider.opacity(0.08)],
                                startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: DockLayout.hairline)
                    } else if style.outlineWidth > 0 {
                        panel.stroke(
                            palette.divider.opacity(style.outlineWidth > 1 ? 1 : 0.6), lineWidth: style.outlineWidth)
                    }
                }
                .dockStickerShadow(panel, theme: theme)
                .dockEmboss(panel, theme: theme)
                .dockFoldCrease(theme: theme)
                .dockBevel(enabled: style.bevel)
                .dockCardMarks(theme: theme)
                .shadow(color: palette.accent.opacity(style.glow > 0 ? 0.12 : 0), radius: style.glow)
                .shadow(color: .black.opacity(style.cardShadow > 0 ? 0.12 : 0), radius: style.cardShadow / 2, y: 2)
        }
    }
}
