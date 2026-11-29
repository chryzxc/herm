import SwiftUI

struct DockBuildBadge: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var build: HermBuildInfo = .current
    var includesCommit = false
    var animatesEntrance = true

    var body: some View {
        if let label = build.badge(includesCommit: includesCommit) {
            let tint: DockAccentColor = build.channel == .nightly ? .blue : .violet
            let wantsEntrance = animatesEntrance && DockMotion.isEnabled(reduceMotion: reduceMotion)
            HStack(spacing: 4) {
                DockIcon(build.channel == .nightly ? .moonStars : .terminal, size: 11, color: tint.color)
                    .scaleEffect(appeared || !wantsEntrance ? 1 : 0.65)
                    .opacity(appeared || !wantsEntrance ? 1 : 0.5)
                Text(label)
                    .dockFont(.metadata, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
            }
            .dockPadding(.horizontal, 2)
            .dockPill(tint: tint.fill)
            .overlay(Capsule().stroke(tint.color.opacity(0.3), lineWidth: DockLayout.hairline))
            .fixedSize()
            .accessibilityLabel("Herm \(label) build")
            .onAppear {
                guard wantsEntrance else { return }
                withAnimation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.35)) {
                    appeared = true
                }
            }
        }
    }
}

/// The sidebar toggle and history buttons beside the traffic lights, after the build badge's
/// slot. Every leftmost title row uses this so the badge and icons keep one rhythm on every page.
struct DockTitleLeadingControls<Toggle: View>: View {
    var showsBadge = true
    var showsHistory = true
    @ViewBuilder let toggle: () -> Toggle

    /// Badge edge to the toggle's 28pt box; with the glyph's own inset it matches the glyph-to-glyph gap.
    static var badgeGap: CGFloat { 6 }

    var body: some View {
        HStack(spacing: 0) {
            if showsBadge, HermBuildInfo.current.badge() != nil {
                DockBuildBadge(animatesEntrance: false)
                    .hidden()
                    .accessibilityHidden(true)
                    .dockPadding(.trailing, Self.badgeGap)
            }
            toggle()
            if showsHistory { DockHistoryButtons() }
        }
    }
}

/// The leading gutter is shell geometry. Child pages don't participate in placing the badge.
struct DockWindowBuildBadge: View {
    var coversNavigationRail = false

    var body: some View {
        DockBuildBadge()
            .frame(height: DockWindowChrome.titleRowHeight)
            .dockPadding(
                .leading,
                coversNavigationRail
                    ? DockWindowChrome.fullWidthTrafficLightClearance + 16 : DockWindowChrome.sidebarToggleLeading
            )
            .padding(.leading, coversNavigationRail ? 0 : DockWindowChrome.navigationRailWidth)
            .allowsHitTesting(false)
    }
}
