import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Geometry of the window's unified title row (see DockWindowController).
enum DockWindowChrome {
    static let titleRowHeight: CGFloat = 52
    static let navigationRailWidth: CGFloat = 52
    /// Space the session list keeps clear of the traffic lights, measured from its leading edge beside the 52pt rail.
    static let trafficLightClearance: CGFloat = 28
    /// Full-width overlays start before the 52pt navigation rail.
    static let fullWidthTrafficLightClearance: CGFloat = navigationRailWidth + trafficLightClearance
    /// Leading inset of the sidebar toggle in every title row, so it never moves as panes collapse.
    static let sidebarToggleLeading: CGFloat = trafficLightClearance + 16
    /// Divider under the title row, drawn by each column so it runs the full window width.
    /// Drawn only on flat skins; the rounded card's own edge divides the row everywhere else.
    static var titleRowSeparator: some View {
        Color.dockBorder.frame(height: DockLayout.paneDivider).opacity(DockShell.isFlat ? 1 : 0)
    }
}

extension View {
    /// Clears the titlebar strip; the strip itself drags and zooms the window.
    /// The sidebar passes `separator: false` so its strip flows into the list like a native sidebar.
    func underTitlebar(_ inset: CGFloat, separator: Bool = true) -> some View {
        padding(.top, inset)
            .overlay(alignment: .top) {
                if inset > 0 {
                    TitlebarDoubleClickArea().frame(height: inset)
                        .dockShellChrome()
                        .overlay(alignment: .bottom) { if separator { DockWindowChrome.titleRowSeparator } }
                }
            }
    }
}

extension View {
    /// Keep every gateway's activity inside the session pane, including during transitions.
    func sessionActivityBanners<Banners: View>(@ViewBuilder _ banners: () -> Banners) -> some View {
        overlay {
            VStack(alignment: .leading, spacing: 4, content: banners)
                .fixedSize(horizontal: false, vertical: true)
                .dockPadding(.horizontal, 8)
                .dockPadding(.top, 16)
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
                .allowsHitTesting(false)
        }
    }
}

/// The short-lived activity pills in the session navigation.
struct BotActivityBanner: View {
    @ObservedObject var roster: BotModeModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let events = roster.activityPresentation.banner
        VStack(alignment: .leading, spacing: 4) {
            ForEach(events) { event in
                if let bot = roster.botsByID[event.botID], !bot.isHidden, let state = event.status.activityState {
                    HStack(spacing: 6) {
                        DockActivityIndicator(state: state)
                        BotAvatarView(bot: bot, imageData: roster.avatarImages[bot.id], size: 18, animated: false)
                        Text(event.name).lineLimit(1)
                        Text(event.statusText)
                            .lineLimit(2)
                            .layoutPriority(1)
                    }
                    .foregroundStyle(Color.dockPrimaryText)
                    .dockPill(tint: .dockOpaqueCanvas, solid: true, outline: .dockBorderLight)
                    .shadow(
                        color: .black.opacity(DockThemeStyle.current.material == .glass ? 0 : 0.12), radius: 6, y: 2
                    )
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(event.text)
                    .transition(DockMotion.reveal(from: .top, reduceMotion: reduceMotion))
                }
            }
        }
        .animation(DockMotion.animation(reduceMotion: reduceMotion), value: events)
    }
}

/// Full-width toolbar strip plus a rounded card below it, inset on the trailing and bottom edges.
/// Used as a mask so the toolbar row stays flat while the content below is a card.
struct ToolbarRowAndCardShape: Shape {
    let toolbarHeight: CGFloat
    let margin: CGFloat
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: toolbarHeight))
        let card = CGRect(
            x: rect.minX, y: rect.minY + toolbarHeight,
            width: rect.width - margin, height: rect.height - toolbarHeight - margin)
        path.addPath(Path(roundedRect: card, cornerRadius: radius, style: .continuous))
        return path
    }
}
