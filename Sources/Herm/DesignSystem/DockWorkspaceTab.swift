import SwiftUI

extension View {
    /// Chat and inspector tabs keep their own native click and drag handling.
    func dockWorkspaceTab(selected: Bool, hovered: Bool) -> some View {
        dockChrome { view, theme in
            let shape = DockThemeShape(theme: theme)
            let style = DockThemePalette(theme: theme)
            view
                .foregroundStyle(selected || hovered ? Color.dockPrimaryText : Color.dockSecondaryText)
                .dockSelectionBackground(
                    shape, active: selected, fill: style.selectedFill, allowsInvert: false, theme: theme
                )
                .background(
                    shape.fill(!selected && hovered ? style.surface4.opacity(0.6) : .clear).dockHighlight(
                        !selected && hovered)
                )
                .clipShape(shape)
        }
    }
}

/// Keep the close target in place, even when another tab has focus.
struct DockTabCloseButton: View {
    let title: String
    let compact: Bool
    let action: () -> Void
    @DockChromeTheme private var theme
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            DockIcon(.x, size: compact ? 10 : 11, color: hovered ? .dockPrimaryText : .dockSecondaryText)
                .frame(width: 18, height: 18)
                .background(
                    DockThemeShape(cornerRadius: 5, geometry: theme.style.geometry).fill(
                        hovered ? Color.dockSurface6 : .clear)
                )
                .frame(width: compact ? 22 : 28, height: compact ? 26 : 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .onHover { hovered = $0 }
        .help("Close \(title)")
        .accessibilityLabel("Close \(title)")
    }
}
