import SwiftUI

extension EnvironmentValues {
    @Entry var dockInToolGroup = false
}

/// Related icon controls share spacing and selection without a box per button.
struct DockToolGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 2, content: content)
            .environment(\.dockInToolGroup, true)
            .accessibilityElement(children: .contain)
    }
}

/// One compact group over pannable content. Keep flexible space outside the
/// group so the gaps between tools still belong to the underlying workspace.
struct DockFloatingToolbar<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        // Large panel radii can make a short continuous outline double back
        // at the sides. Keep the corners clear of the outer buttons' hover fill.
        let shape = DockThemeShape(cornerRadius: min(DockControlMetrics.paneRadius + 2, 12), role: .pane)
        DockToolGroup(content: content)
            .dockPadding(DockSpacing.micro)
            .clipShape(shape)
            .dockRaisedPanel(shape)
            .transition(.opacity)
            .dockSurfaceReveal()
    }
}

extension View {
    /// Text, text menus and status labels in a tool group get the same breathing
    /// room as the icon buttons beside them instead of touching the panel edge.
    func dockToolInset() -> some View { dockPadding(.horizontal, DockSpacing.tight) }
}

struct DockToolDivider: View {
    var body: some View {
        Color.dockBorder.frame(width: DockLayout.hairline, height: 16)
            .dockPadding(.horizontal, 3)
            .accessibilityHidden(true)
    }
}
