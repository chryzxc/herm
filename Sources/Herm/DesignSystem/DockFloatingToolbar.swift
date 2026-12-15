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
            .dockButtonSize(.compact)
            .accessibilityElement(children: .contain)
    }
}

/// One compact group over pannable content. Keep flexible space outside the
/// group so the gaps between tools still belong to the underlying workspace.
struct DockFloatingToolbar<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        DockToolGroup(content: content)
            .dockPadding(DockSpacing.micro)
            .dockHUDPanel()
            .dockSurfaceReveal()
    }
}

struct DockToolDivider: View {
    var body: some View {
        Color.dockBorder.frame(width: DockLayout.hairline, height: 16)
            .dockPadding(.horizontal, 3)
            .accessibilityHidden(true)
    }
}
