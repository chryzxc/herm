import SwiftUI

struct DockStartupScreen: View {
    @DockChromeTheme private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false
    let usesWindowChrome: Bool
    let message: String

    var body: some View {
        let settled = appeared || !DockMotion.isEnabled(reduceMotion: reduceMotion)
        DockExpandedPage(title: "Herm", subtitle: "") {
            VStack(spacing: 12) {
                DockLayerMotion(
                    kind: .startupLogo, color: DockAccentColor.brandIvory, glow: DockAccentColor.brandMint,
                    rim: DockAccentColor.brandGraphite, paused: !theme.style.animates
                )
                .frame(width: 140, height: 140)
                .scaleEffect(settled ? 1 : 0.86)
                .opacity(settled ? 1 : 0)
                .accessibilityHidden(true)
                Text(message)
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText)
                    .opacity(settled ? 1 : 0)
                    .offset(y: settled ? 0 : 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .environment(
            \.dockTitleRow,
            usesWindowChrome
                ? DockTitleRow(
                    height: DockWindowChrome.titleRowHeight,
                    leadingClearance: DockWindowChrome.fullWidthTrafficLightClearance, showsHistory: false)
                : nil
        )
        .onAppear {
            withAnimation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.6)) { appeared = true }
        }
    }
}
