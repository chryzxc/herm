import AppKit
import SwiftUI

private func dockAdaptiveColor(light: NSColor, dark: NSColor) -> Color {
    Color(
        nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
}

extension Color {
    // The notch is an extension of the workspace and follows its global palette.
    static var dockNotchText: Color { dockPrimaryText }
    static var dockNotchSecondaryText: Color { dockSecondaryText }

    // Shared appearance-aware palette for the Dock popover and its supporting
    // panels. These roles intentionally follow the system Light/Dark mode.
    static var dockOnAccentText: Color { DockThemePalette(theme: DockThemeRuntime.current).onAccent }
    // Match the cool navy tint of macOS menu-bar popovers instead of allowing
    // the host window's warm/black material to determine the panel palette.
    static var dockCanvas: Color { DockThemePalette(theme: DockThemeRuntime.current).background }
    /// Navigation rail and window title rows share this, so the chrome reads as one frame.
    static var dockSidebar: Color { DockThemePalette(theme: DockThemeRuntime.current).sidebarBackground }
    static var dockSurface: Color { DockThemePalette(theme: DockThemeRuntime.current).surface }
    static var dockSurface2: Color { DockThemePalette(theme: DockThemeRuntime.current).surface2 }
    static var dockSurface4: Color { DockThemePalette(theme: DockThemeRuntime.current).surface4 }
    static var dockSurface6: Color { DockThemePalette(theme: DockThemeRuntime.current).surface6 }
    static var dockSurface8: Color { DockThemePalette(theme: DockThemeRuntime.current).surface8 }
    static var dockMessageBubble: Color { dockSurface }
    static var dockUserMessageBubble: Color {
        DockThemeStyle.current.neutralUserBubble ? dockSurface4 : dockAccent.opacity(0.12)
    }
    /// Opaque themed canvas for presentations; never inherit AppKit's warm window fill.
    static var dockOpaqueCanvas: Color {
        DockThemePalette(theme: DockThemeRuntime.current).opaqueBackground
    }
    static var dockControlSurface: Color { dockSurface4 }
    static var dockBorderStrong: Color { DockThemePalette(theme: DockThemeRuntime.current).divider.opacity(0.95) }
    static var dockBorder: Color { DockThemePalette(theme: DockThemeRuntime.current).divider.opacity(0.72) }
    static var dockBorderLight: Color { DockThemePalette(theme: DockThemeRuntime.current).divider.opacity(0.48) }
    static var dockAccent: Color { DockThemePalette(theme: DockThemeRuntime.current).accent }
    static var dockAccentMuted: Color { dockAccent.opacity(0.14) }
    static let dockAccentGlow = Color.clear
    /// Highlighter yellow for Notebook's selection swipe and tape; unlike `dockWarning` it never carries text.
    static let dockMarker = Color(red: 1, green: 0.85, blue: 0.2)
    static var dockPrimaryText: Color { DockThemePalette(theme: DockThemeRuntime.current).primaryText }
    // Messages are what people came to read, so their text is never softer than the chrome around it.
    static var dockMarkdownText: Color { dockPrimaryText }
    static var dockSecondaryText: Color { DockThemePalette(theme: DockThemeRuntime.current).secondaryText }
    static var dockMetadataText: Color { DockThemePalette(theme: DockThemeRuntime.current).metadataText }
    static var dockSectionText: Color { dockSecondaryText }
    // Kanban lifecycle accents shared by board and session-kanban surfaces.
    static var dockKanbanRunning: Color { DockStatusTone.working.color }
    static var dockKanbanReview: Color { DockStatusTone.review.color }
    // Solid fill roles are distinct from readable semantic ink.
    static var dockInfoFill: Color { DockAccentColor.blue.fill }
    static var dockReviewFill: Color { DockAccentColor.teal.fill }
    static var dockMergedFill: Color { DockAccentColor.violet.fill }
    static var dockSuccessFill: Color { DockAccentColor.green.fill }
    static var dockWarningFill: Color { DockAccentColor.orange.fill }
    static var dockDestructiveFill: Color { DockAccentColor.coral.fill }
    static var dockInfo: Color { DockThemePalette(theme: DockThemeRuntime.current).info }
    static var dockReview: Color { DockThemePalette(theme: DockThemeRuntime.current).review }
    static var dockMerged: Color { DockThemePalette(theme: DockThemeRuntime.current).merged }
    static var dockSuccess: Color { DockThemePalette(theme: DockThemeRuntime.current).success }
    static var dockWarning: Color { DockThemePalette(theme: DockThemeRuntime.current).warning }
    static var dockFolder: Color { dockSecondaryText }
    static var dockDestructive: Color { DockThemePalette(theme: DockThemeRuntime.current).destructive }
}

/// Layout values shared by the compact popover and its inspectors. Keeping
/// these few measurements together prevents individual surfaces from slowly
/// drifting into almost-the-same gutters and control heights.
enum DockLayout {
    static let hairline: CGFloat = 0.5
    /// Structural dividers need a full point so fractional pane positions still render a visible line.
    static let paneDivider: CGFloat = 1
    static let tight: CGFloat = 6
    static let controlGap: CGFloat = 8
    static let contentInset: CGFloat = 16
    static let compactInset: CGFloat = 12
    static let controlHeight: CGFloat = 36
    static let iconControlSize: CGFloat = 28
    /// Glyph size for every icon control in a title row or toolbar.
    static let toolbarIconSize: CGFloat = 14
    static var controlRadius: CGFloat { DockThemeStyle.current.controlRadius }
    static var paneRadius: CGFloat { DockThemeStyle.current.paneRadius }
    static var outline: CGFloat { DockThemeStyle.current.outlineWidth }
    /// Matches AppKit's corner radius for a window with a unified toolbar, so
    /// the borderless floating panel reads like Herm's titled window.
    static let windowRadius: CGFloat = {
        if #available(macOS 26, *) { return 26 }
        return 10
    }()
}

enum DockThemeShapeRole {
    case control
    case pane

    var foldSize: CGFloat {
        return self == .control ? 6 : 10
    }
    /// Corner cut for chamfered panels.
    var cut: CGFloat { self == .control ? 5 : 10 }
    /// One stair step of a pixel corner (each corner has two).
    var step: CGFloat { self == .control ? 2 : 3 }
}

/// One shared silhouette for themed controls and surfaces. Rounded themes use
/// the existing continuous rectangle; Origami clips opposing corners so the
/// component geometry changes without special-casing individual screens.
struct DockThemeShape: Shape {
    let cornerRadius: CGFloat
    var role: DockThemeShapeRole = .control
    var geometry: DockThemeGeometry = DockThemeStyle.current.geometry

    func path(in rect: CGRect) -> Path {
        switch geometry {
        case .leaf:
            let radius = min(min(rect.width, rect.height) / 2, cornerRadius + 4)
            return UnevenRoundedRectangle(
                topLeadingRadius: radius, bottomLeadingRadius: 3,
                bottomTrailingRadius: radius, topTrailingRadius: 3
            ).path(in: rect)
        case .capsule:
            // Controls are pills up to the 44pt accessible height; taller control-role
            // wells (lists, scrollers) keep a fixed radius instead of becoming stadiums.
            let radius = role == .control ? min(22, rect.height / 2) : min(26, rect.height / 3)
            return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
        case .facet, .clipped:
            let cut = min(role.cut, min(rect.width, rect.height) / 4)
            let other = geometry == .facet ? cut : 0
            var p = Path()
            p.addLines([
                CGPoint(x: rect.minX + other, y: rect.minY), CGPoint(x: rect.maxX - cut, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.minY + cut), CGPoint(x: rect.maxX, y: rect.maxY - other),
                CGPoint(x: rect.maxX - other, y: rect.maxY), CGPoint(x: rect.minX + other, y: rect.maxY),
                CGPoint(x: rect.minX, y: rect.maxY - other), CGPoint(x: rect.minX, y: rect.minY + other),
            ])
            p.closeSubpath()
            return p
        case .pixel: return pixelPath(in: rect)
        case .sketch: return sketchPath(in: rect)
        case .chamfered: return chamferPath(in: rect)
        case .rounded, .folded: break
        }
        let fold = geometry == .folded ? min(role.foldSize, min(rect.width, rect.height) * 0.38) : 0
        guard fold > 0 else {
            return RoundedRectangle(cornerRadius: max(0, cornerRadius), style: .continuous).path(in: rect)
        }

        var path = Path()
        path.move(to: CGPoint(x: rect.minX + fold * 0.55, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - fold, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + fold))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - fold * 0.55))
        path.addLine(to: CGPoint(x: rect.maxX - fold * 0.55, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + fold, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - fold))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + fold * 0.55))
        path.closeSubpath()
        return path
    }
}

extension DockThemeShape {
    /// Keep a straight edge on compact actions, even in skins with pill-shaped fields.
    static func action(theme: DockThemeID) -> Self {
        let style = theme.style
        return Self(
            cornerRadius: min(style.controlRadius, style.geometry == .leaf ? 4 : 8),
            geometry: style.geometry == .capsule ? .rounded : style.geometry)
    }

    /// `theme`'s control or pane silhouette; `delta` adjusts the radius for nested or enclosing shapes.
    init(theme: DockThemeID, role: DockThemeShapeRole = .control, delta: CGFloat = 0) {
        let style = theme.style
        let radius = role == .control ? style.controlRadius : style.paneRadius
        self.init(cornerRadius: radius == 0 ? 0 : max(0, radius + delta), role: role, geometry: style.geometry)
    }

    private func pixelPath(in r: CGRect) -> Path {
        let s = min(role.step, min(r.width, r.height) / 5)
        let d = s * 2
        var p = Path()
        p.addLines([
            CGPoint(x: r.minX + d, y: r.minY), CGPoint(x: r.maxX - d, y: r.minY),
            CGPoint(x: r.maxX - d, y: r.minY + s), CGPoint(x: r.maxX - s, y: r.minY + s),
            CGPoint(x: r.maxX - s, y: r.minY + d), CGPoint(x: r.maxX, y: r.minY + d),
            CGPoint(x: r.maxX, y: r.maxY - d), CGPoint(x: r.maxX - s, y: r.maxY - d),
            CGPoint(x: r.maxX - s, y: r.maxY - s), CGPoint(x: r.maxX - d, y: r.maxY - s),
            CGPoint(x: r.maxX - d, y: r.maxY), CGPoint(x: r.minX + d, y: r.maxY),
            CGPoint(x: r.minX + d, y: r.maxY - s), CGPoint(x: r.minX + s, y: r.maxY - s),
            CGPoint(x: r.minX + s, y: r.maxY - d), CGPoint(x: r.minX, y: r.maxY - d),
            CGPoint(x: r.minX, y: r.minY + d), CGPoint(x: r.minX + s, y: r.minY + d),
            CGPoint(x: r.minX + s, y: r.minY + s), CGPoint(x: r.minX + d, y: r.minY + s),
        ])
        p.closeSubpath()
        return p
    }

    /// Top-leading and bottom-trailing corners are cut; the others stay square.
    private func chamferPath(in r: CGRect) -> Path {
        let c = min(role.cut, min(r.width, r.height) * 0.3)
        var p = Path()
        p.addLines([
            CGPoint(x: r.minX + c, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
            CGPoint(x: r.maxX, y: r.maxY - c), CGPoint(x: r.maxX - c, y: r.maxY),
            CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.minY + c),
        ])
        p.closeSubpath()
        return p
    }

    /// A smoothed closed curve through jittered edge points. The jitter is a
    /// pure function of the rect size, so a shape never shimmers on redraw.
    private func sketchPath(in rect: CGRect) -> Path {
        // Reserve room for the jitter and Notebook's centered pencil stroke.
        let margin = min(2.1, min(rect.width, rect.height) / 4)
        let r = rect.insetBy(dx: margin, dy: margin)
        let inset = min(max(cornerRadius, 6), min(r.width, r.height) / 2)
        let amp: CGFloat = 1.3
        func jitter(_ i: Int) -> CGFloat {
            let v = sin(Double(i) * 12.9898 + Double(Int(r.width)) * 0.37 + Double(Int(r.height)) * 0.71) * 43758.5453
            return CGFloat(v - v.rounded(.down)) * 2 - 1
        }
        let base = [
            CGPoint(x: r.minX + inset, y: r.minY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX - inset, y: r.minY),
            CGPoint(x: r.maxX, y: r.minY + inset), CGPoint(x: r.maxX, y: r.midY), CGPoint(x: r.maxX, y: r.maxY - inset),
            CGPoint(x: r.maxX - inset, y: r.maxY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.minX + inset, y: r.maxY),
            CGPoint(x: r.minX, y: r.maxY - inset), CGPoint(x: r.minX, y: r.midY), CGPoint(x: r.minX, y: r.minY + inset),
        ]
        let pts = base.enumerated().map { CGPoint(x: $1.x + jitter($0 * 2) * amp, y: $1.y + jitter($0 * 2 + 1) * amp) }
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        var p = Path()
        p.move(to: mid(pts[pts.count - 1], pts[0]))
        for i in pts.indices { p.addQuadCurve(to: mid(pts[i], pts[(i + 1) % pts.count]), control: pts[i]) }
        p.closeSubpath()
        return p
    }
}

/// L-shaped brackets in the four corners of a rect (HUD cards).
private struct DockCornerBrackets: Shape {
    var length: CGFloat = 10
    func path(in r: CGRect) -> Path {
        var p = Path()
        for (corner, dx, dy) in [
            (CGPoint(x: r.minX, y: r.minY), 1.0, 1.0), (CGPoint(x: r.maxX, y: r.minY), -1.0, 1.0),
            (CGPoint(x: r.minX, y: r.maxY), 1.0, -1.0), (CGPoint(x: r.maxX, y: r.maxY), -1.0, -1.0),
        ] {
            p.move(to: CGPoint(x: corner.x + dx * length, y: corner.y))
            p.addLine(to: corner)
            p.addLine(to: CGPoint(x: corner.x, y: corner.y + dy * length))
        }
        return p
    }
}

/// Small details inside the panel margin, independent of the content's height.
private struct DockPanelRules: Shape {
    let finish: DockPanelFinish

    func path(in rect: CGRect) -> Path {
        guard rect.width >= 60, rect.height >= 24 else { return Path() }
        var path = Path()
        switch finish {
        case .bound:
            path.move(to: CGPoint(x: rect.minX + 5, y: rect.minY + 10))
            path.addLine(to: CGPoint(x: rect.minX + 5, y: rect.maxY - 10))
        case .folio:
            for inset: CGFloat in [3, 5] {
                path.move(to: CGPoint(x: rect.minX + inset + 2, y: rect.maxY - inset))
                path.addLine(to: CGPoint(x: rect.maxX - inset - 2, y: rect.maxY - inset))
            }
        case .phosphor:
            for x in [rect.minX + 3, rect.maxX - 13] {
                path.move(to: CGPoint(x: x, y: rect.minY + 3))
                path.addLine(to: CGPoint(x: x + 10, y: rect.minY + 3))
            }
        default: break
        }
        return path
    }
}

private struct DockInvertIf: ViewModifier {
    let active: Bool
    func body(content: Content) -> some View {
        if active { content.colorInvert() } else { content }
    }
}

/// Static material patterns shared by the workspace and skin specimens.
struct DockBackdrop: View {
    var style: DockThemeStyle = .current
    var accent: Color = .dockAccent
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let kind = style.backdrop
        if kind == .etching, let art = DockAppBrand.backdrop {
            // Mirrors the Hermes desktop: inverted in light, plain in dark, difference-blended at a whisper.
            GeometryReader { proxy in
                Image(nsImage: art)
                    .resizable()
                    .scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height * 1.6, alignment: .topLeading)
                    .clipped()
                    .modifier(DockInvertIf(active: colorScheme == .light))
            }
            // Hermes Desktop's Backdrop.tsx value (opacity-[0.025]).
            .opacity(0.025)
            .blendMode(.difference)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        } else if kind == .leaf {
            Canvas { original, size in
                var context = original
                // A single frond at the lower right leaves the reading column clear.
                let scale = min(1, min(size.width / 240, size.height / 180))
                context.translateBy(x: size.width, y: size.height)
                context.scaleBy(x: scale, y: scale)
                var frond = Path()
                frond.move(to: .zero)
                frond.addQuadCurve(to: CGPoint(x: -100, y: -130), control: CGPoint(x: -84, y: -66))
                for index in 1...5 {
                    let t = CGFloat(index) / 6
                    let x = -168 * t + 68 * t * t
                    let y = -132 * t + 2 * t * t
                    for side: CGFloat in [-1, 1] {
                        let root = CGPoint(x: x, y: y)
                        let tip = CGPoint(x: x + side * 23 - 9, y: y - 18 + side * 9)
                        frond.move(to: root)
                        frond.addQuadCurve(to: tip, control: CGPoint(x: tip.x, y: y))
                        frond.addQuadCurve(to: root, control: CGPoint(x: x, y: tip.y))
                    }
                }
                context.stroke(frond, with: .color(accent.opacity(0.15)), lineWidth: 1)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        } else if kind != .none && kind != .etching {
            Canvas { context, size in
                let step: CGFloat =
                    switch kind {
                    case .none, .grid: style.geometry == .pixel ? 16 : 32
                    case .ruled: 28
                    case .dots: 16
                    case .scanlines: 4
                    case .crosshairs: 40
                    case .rain: 24
                    case .leaf, .etching: 0
                    }
                var path = Path()
                if kind == .rain {
                    // Sparse slanted streaks; a fixed lattice hash keeps them static.
                    for (row, y) in stride(from: 0, to: size.height, by: step).enumerated() {
                        for (column, x) in stride(from: 0, to: size.width, by: step).enumerated()
                        where (row * 7 + column * 3) % 5 == 0 {
                            let x = x + CGFloat((row * 11) % 17)
                            let length = CGFloat(6 + (column * 5 + row) % 9)
                            path.move(to: CGPoint(x: x, y: y))
                            path.addLine(to: CGPoint(x: x - length * 0.3, y: y + length))
                        }
                    }
                } else if kind == .dots || kind == .crosshairs {
                    for y in stride(from: step / 2, to: size.height, by: step) {
                        for x in stride(from: step / 2, to: size.width, by: step) {
                            if kind == .dots {
                                path.addEllipse(in: CGRect(x: x, y: y, width: 1, height: 1))
                            } else {
                                path.move(to: CGPoint(x: x - 3, y: y))
                                path.addLine(to: CGPoint(x: x + 3, y: y))
                                path.move(to: CGPoint(x: x, y: y - 3))
                                path.addLine(to: CGPoint(x: x, y: y + 3))
                            }
                        }
                    }
                } else {
                    for y in stride(from: step, to: size.height, by: step) {
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: size.width, y: y))
                    }
                    if kind == .grid {
                        for x in stride(from: step, to: size.width, by: step) {
                            path.move(to: CGPoint(x: x, y: 0))
                            path.addLine(to: CGPoint(x: x, y: size.height))
                        }
                    }
                }
                if kind == .rain {
                    // Night city: horizon haze and a low skyline with a few lit windows.
                    let horizon = size.height * 0.45
                    context.fill(
                        Path(CGRect(x: 0, y: horizon, width: size.width, height: size.height - horizon)),
                        with: .linearGradient(
                            Gradient(colors: [accent.opacity(0), accent.opacity(0.07)]),
                            startPoint: CGPoint(x: 0, y: horizon), endPoint: CGPoint(x: 0, y: size.height)))
                    var towers = Path()
                    var windows = Path()
                    var x: CGFloat = 0
                    var index = 0
                    // Tall enough that the roofline clears the floating chat composer.
                    let maxHeight = min(380, size.height * 0.5)
                    while x < size.width {
                        // Scattered heights and open lots keep it a skyline, not a wall.
                        let width = CGFloat(22 + (index * 29) % 26)
                        let height = maxHeight * CGFloat(30 + (index * 37) % 71) / 100
                        defer {
                            x += width + CGFloat(8 + (index * 13) % 40)
                            index += 1
                        }
                        if index % 3 == 2 { continue }
                        towers.addRect(CGRect(x: x, y: size.height - height, width: width - 2, height: height))
                        for wy in stride(from: size.height - height + 6, to: size.height - 4, by: 7) {
                            for wx in stride(from: x + 4, to: x + width - 6, by: 6)
                            where (Int(wx) * 3 + Int(wy) * 7 + index) % 9 == 0 {
                                windows.addRect(CGRect(x: wx, y: wy, width: 2, height: 3))
                            }
                        }
                    }
                    context.fill(towers, with: .color(.black.opacity(0.22)))
                    context.fill(windows, with: .color(accent.opacity(0.28)))
                }
                let opacity: Double =
                    kind == .scanlines ? 0.045 : kind == .crosshairs ? 0.18 : kind == .rain ? 0.16 : 0.09
                context.stroke(path, with: .color(accent.opacity(opacity)), lineWidth: kind == .dots ? 1 : 0.5)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

private struct DockFoldCrease: Shape {
    let size: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.maxX - size, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - size, y: rect.minY + size))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + size))
        path.closeSubpath()
        return path
    }
}

/// Only selection artwork moves between controls; labels, hit targets and content stay mounted.
private struct DockSelectionSurface<S: Shape>: View {
    let shape: S
    let fill: Color
    let allowsInvert: Bool
    let explicit: DockThemeID?
    @DockChromeTheme private var chrome

    var body: some View {
        let theme = explicit ?? chrome
        let mode = theme.style.selection
        let palette = DockThemePalette(theme: theme)
        Color.clear.background {
            switch mode {
            case .underline:
                if theme.style.finish == .pearl {
                    shape.fill(fill)
                }
            case .bar:
                shape.fill(fill)
                    .overlay(alignment: .leading) {
                        bar(style: theme.style, accent: palette.accent)
                    }
                    .clipShape(shape)
            case .invert where allowsInvert:
                shape.fill(palette.invertedFill)
            case .invert:
                // Rich rows keep their own text and status inks. Give selection an ink contour.
                shape.fill(fill)
                    .overlay(shape.stroke(palette.invertedFill, lineWidth: max(1, theme.style.outlineWidth)))
            case .highlight:
                // Keep the marker behind the text even in multi-line rows.
                shape.fill(palette.selectedFill)
                    .overlay(alignment: .bottom) {
                        Color.dockMarker.opacity(0.44).frame(height: 5)
                            .rotationEffect(.degrees(-0.6)).padding(.bottom, 3)
                    }
                    .clipShape(shape)
            case .neon where !palette.neonHues.isEmpty:
                shape.fill(
                    LinearGradient(
                        colors: [palette.neonHues[0].opacity(0.24), palette.neonHues[1].opacity(0.06)],
                        startPoint: .leading, endPoint: .trailing)
                )
                .overlay(shape.stroke(palette.neonHues[0].opacity(0.22), lineWidth: 0.5))
            default:
                shape.fill(fill)
                    .overlay {
                        if theme.style.emphasizesOutlines {
                            shape.stroke(palette.divider, lineWidth: theme.style.outlineWidth)
                        } else if theme.style.stickerShadow > 0 {
                            shape.stroke(palette.primaryText, lineWidth: 1.5)
                        } else if theme.style.material == .glass {
                            shape.stroke(palette.primaryText.opacity(0.16), lineWidth: 0.5)
                        } else {
                            shape.stroke(palette.accent.opacity(0.34), lineWidth: 1)
                        }
                    }
            }
        }
        .overlay(alignment: .bottom) {
            if mode == .underline {
                palette.accent.frame(height: 2).padding(.horizontal, theme.style.geometry == .facet ? 5 : 0)
            }
        }
    }

    @ViewBuilder
    private func bar(style: DockThemeStyle, accent: Color) -> some View {
        switch style.geometry {
        case .folded, .chamfered:
            accent.frame(width: 2).padding(.vertical, 6).padding(.leading, 2)
        case .clipped:
            accent.frame(width: 3)
        default:
            if style.backdrop == .rain {
                Capsule().fill(accent).frame(width: 3).padding(.vertical, 5).padding(.leading, 2)
            } else if style.finish == .machined {
                accent.frame(width: 3).padding(.vertical, 3)
            } else {
                accent.frame(width: 2)
            }
        }
    }
}

extension Animation {
    static func dockEase(duration: TimeInterval = 0.3) -> Animation {
        switch DockThemeStyle.current.motion {
        case .glide: .timingCurve(0.2, 0.8, 0.2, 1, duration: duration)
        case .snap: .timingCurve(0.16, 1, 0.3, 1, duration: duration * 0.6)
        case .mechanical: .timingCurve(0.4, 0, 0.2, 1, duration: duration * 0.7)
        case .bouncy: .spring(duration: duration * 1.4, bounce: 0.28)
        case .float: .spring(duration: duration * 1.3, bounce: 0)
        }
    }

    /// Hover and press feedback. Snap skins paint the active state in the
    /// current frame and ease only the return, like the Hermes desktop.
    static func dockFeedback(_ active: Bool, duration: TimeInterval = 0.16) -> Animation? {
        guard DockThemeStyle.current.animates else { return nil }
        return DockThemeStyle.current.motion == .snap && active ? nil : .dockEase(duration: duration)
    }
}

extension View {
    /// Keeps compact glass controls visually light while preserving the 44pt
    /// hit area specified by the Dock design system.
    func dockHitTarget() -> some View {
        frame(minWidth: 44, minHeight: 44)
    }

    fileprivate func dockActionFocus(_ active: Bool, theme: DockThemeID) -> some View {
        overlay(alignment: .bottom) {
            if active {
                Capsule().fill(DockThemePalette(theme: theme).primaryText)
                    .frame(width: 12, height: theme.style.strongFocus ? 3 : 2)
                    .offset(y: 3).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    /// Applies the selected Dock theme at a hosting root. Nested
    /// `NSHostingView`s do not inherit the parent SwiftUI environment, so each
    /// root sets the themed default text and control tint itself; unstyled
    /// `Text`, hierarchical styles, toggles, and links then follow the theme.
    /// `surface` is the root's one theme decision: `.cameraNotch` dresses every
    /// shared component inside in Onyx chrome (see `DockThemeSurface`).
    func dockThemedRoot(surface: DockThemeSurface = .app) -> some View {
        foregroundStyle(Color.dockPrimaryText)
            .focusEffectDisabled()
            .tint(Color.dockAccent)
            .buttonStyle(.dockCompact)
            .toggleStyle(.dockCheckbox)
            .textFieldStyle(.dockGlass)
            .disclosureGroupStyle(DockDisclosureGroupStyle())
            .fontDesign((surface.chromeTheme ?? DockThemeRuntime.current).style.fontDesign)
            // Native controls (placeholders, carets, menus) follow the colour
            // scheme, not our tokens; pin it so a light skin under dark macOS
            // (or vice versa) doesn't get invisible placeholder text.
            .modifier(DockPinnedColorScheme(theme: surface.chromeTheme))
            .environment(\.dockChromeThemeOverride, surface.chromeTheme)
            .modifier(DockMotionAccessibility())
    }

    /// Marks an active/hovered tab, row, or control per the theme's selection
    /// style: tinted fill, inverted ink, or an accent underline. `allowsInvert`
    /// is false for containers whose children set their own text colors.
    func dockSelectionBackground<S: Shape>(
        _ shape: S, active: Bool, fill: Color, allowsInvert: Bool = true, theme: DockThemeID? = nil,
        namespace: Namespace.ID? = nil
    ) -> some View {
        background {
            let surface = DockSelectionSurface(shape: shape, fill: fill, allowsInvert: allowsInvert, explicit: theme)
            if let namespace {
                if active { surface.matchedGeometryEffect(id: "dock-selection", in: namespace) }
            } else {
                ZStack {
                    if active { surface.transition(.opacity) }
                }
                .dockHighlight(active)
            }
        }
    }

    /// Clay look: paired light and dark soft shadows behind the shape. Pressing
    /// flattens them so the control reads as pushed in.
    func dockEmboss<S: Shape>(_ shape: S, pressed: Bool = false, theme: DockThemeID? = nil) -> some View {
        dockChrome { view, chrome in
            let theme = theme ?? chrome
            let depth = theme.style.emboss * (pressed ? 0.3 : 1)
            view.background {
                if depth > 0 {
                    shape.fill(DockThemePalette(theme: theme).background)
                        .shadow(color: .white.opacity(0.6), radius: depth * 0.7, x: -depth / 3, y: -depth / 3)
                        .shadow(color: .black.opacity(0.08), radius: depth * 0.7, x: depth / 3, y: depth / 3)
                }
            }
        }
    }

    /// Retro look: two-pixel light/dark edges. `pressed` (also used for inset fields) swaps them.
    func dockBevel(pressed: Bool = false, enabled: Bool? = nil) -> some View {
        overlay(DockBevel(pressed: pressed, enabled: enabled))
    }

    /// Corner brackets (HUD) or a strip of tape (Notebook) on cards.
    func dockCardMarks(theme: DockThemeID? = nil) -> some View {
        dockChrome { view, chrome in view.dockCardMarks(resolved: theme ?? chrome) }
    }

    private func dockCardMarks(resolved theme: DockThemeID) -> some View {
        let geometry = theme.style.geometry
        let neon = DockThemePalette(theme: theme).neonHues
        return overlay {
            if theme.style.finish == .pearl {
                let palette = DockThemePalette(theme: theme)
                DockThemeShape(cornerRadius: theme.style.paneRadius, role: .pane, geometry: geometry)
                    .stroke(
                        LinearGradient(
                            colors: [
                                palette.divider, palette.surface, palette.accent.opacity(0.55), palette.surface,
                                palette.divider,
                            ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.5
                    )
                    .allowsHitTesting(false)
            } else if theme.style.finish == .machined {
                Canvas { context, size in
                    guard size.width >= 60, size.height >= 20 else { return }
                    var ticks = Path()
                    for index in 0..<9 {
                        let x = size.width - 12 - CGFloat(index) * 3
                        ticks.move(to: CGPoint(x: x, y: size.height - 2))
                        ticks.addLine(to: CGPoint(x: x, y: size.height - (index % 4 == 0 ? 6 : 4)))
                    }
                    context.stroke(
                        ticks, with: .color(DockThemePalette(theme: theme).accent.opacity(0.65)), lineWidth: 1)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            } else if theme.style.finish == .horizon {
                DockThemeShape(theme: theme, role: .pane)
                    .stroke(
                        LinearGradient(
                            colors: [DockThemePalette(theme: theme).accent.opacity(0.6), .clear],
                            startPoint: .topLeading, endPoint: .center), lineWidth: 1.5
                    )
                    .allowsHitTesting(false)
            } else if [.bound, .folio, .phosphor].contains(theme.style.finish) {
                DockPanelRules(finish: theme.style.finish)
                    .stroke(
                        DockThemePalette(theme: theme).accent.opacity(theme.style.finish == .bound ? 0.32 : 0.64),
                        lineWidth: 1
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else if !neon.isEmpty {
                // Neon rim: a faint gradient outline with a brighter lit top edge.
                let rim = DockThemeShape(cornerRadius: theme.style.paneRadius, role: .pane, geometry: geometry)
                rim.stroke(
                    LinearGradient(
                        colors: neon.map { $0.opacity(0.35) }, startPoint: .topLeading, endPoint: .bottomTrailing),
                    lineWidth: 1
                )
                .overlay {
                    rim.stroke(LinearGradient(colors: neon, startPoint: .leading, endPoint: .trailing), lineWidth: 1)
                        .mask(
                            LinearGradient(
                                colors: [.white, .clear], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.25)))
                }
                .allowsHitTesting(false)
            }
        }
        .overlay {
            if geometry == .chamfered {
                DockCornerBrackets().stroke(DockThemePalette(theme: theme).accent, lineWidth: 1.5).allowsHitTesting(
                    false)
            }
        }
        .overlay(alignment: .top) {
            if geometry == .sketch {
                Color.dockMarker.opacity(0.4)
                    .frame(width: 34, height: 10)
                    .rotationEffect(.degrees(-3))
                    .offset(y: -5)
                    .allowsHitTesting(false)
            }
        }
    }

    /// Cartoon-style hard shadow: an ink copy of `shape` offset behind the
    /// view. Themes without a sticker shadow draw nothing. An opaque canvas
    /// copy sits between the ink and the view so translucent fills don't
    /// blend with the shadow into a muddy tone.
    func dockStickerShadow<S: Shape>(_ shape: S, pressed: Bool = false, theme: DockThemeID? = nil) -> some View {
        dockChrome { view, chrome in
            let theme = theme ?? chrome
            let offset = theme.style.stickerShadow * (pressed ? 0.35 : 1)
            view.background {
                if offset > 0 {
                    ZStack {
                        shape.fill(DockThemePalette(theme: theme).divider).offset(x: offset, y: offset)
                        shape.fill(DockThemePalette(theme: theme).background)
                    }
                }
            }
        }
    }

    /// A quiet crease on larger Origami surfaces. It uses existing semantic
    /// colors and does not add content, state, or a new elevation level.
    func dockFoldCrease(theme: DockThemeID? = nil) -> some View {
        dockChrome { view, chrome in view.dockFoldCrease(resolved: theme ?? chrome) }
    }

    private func dockFoldCrease(resolved theme: DockThemeID) -> some View {
        overlay {
            if theme.style.geometry == .folded {
                let crease = DockFoldCrease(size: DockThemeShapeRole.pane.foldSize)
                crease
                    .fill(DockThemePalette(theme: theme).background.opacity(0.72))
                    .overlay(
                        crease.stroke(
                            DockThemePalette(theme: theme).divider.opacity(0.75), lineWidth: DockLayout.hairline)
                    )
                    .allowsHitTesting(false)
            }
        }
    }
}

/// AppKit's popover material — the same heavy backdrop blur macOS uses for menu-bar extras like
/// Battery and Wi-Fi. Keeping this as a view instead of approximating it with
/// layered SwiftUI colors gives the panel the real appearance-aware blur.
struct NativePopoverBackground: NSViewRepresentable {
    /// Glass uses the lighter window-under material so a bright wallpaper
    /// reads as frosted light/dark glass instead of the popover's gray cast.
    var material: NSVisualEffectView.Material = .popover

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = .behindWindow
        nsView.state = .active
    }
}

/// AppKit's own Liquid Glass (macOS 26): frosts what is behind the window the
/// way system panels do, without an extra blur material graying it out.
@available(macOS 26.0, *)
struct NativeLiquidGlassBackground: NSViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme

    static func style(for colorScheme: ColorScheme) -> NSGlassEffectView.Style {
        colorScheme == .light ? .clear : .regular
    }

    func makeNSView(context: Context) -> NSGlassEffectView {
        let view = NSGlassEffectView()
        view.style = Self.style(for: colorScheme)
        return view
    }

    func updateNSView(_ nsView: NSGlassEffectView, context: Context) {
        nsView.style = Self.style(for: colorScheme)
    }
}

/// The workspace's base layer. Native macOS uses the real system popover
/// material under the shared palette; authored Herm themes keep their solid
/// canvas so selecting a theme never changes its intended color treatment.
struct DockWindowBackground: View {
    static func frostOpacity(for colorScheme: ColorScheme) -> Double {
        colorScheme == .light ? 0.60 : 1
    }

    // Observed so the canvas repaints on theme switch; it has no other inputs.
    @ObservedObject private var themeStore = DockThemeStore.shared
    @Environment(\.colorScheme) private var colorScheme
    @DockChromeTheme private var theme
    /// Clip the native material to the panel silhouette, including attached notches.
    var shape = AnyShape(Rectangle())

    /// Glass samples the real backdrop with the system Liquid Glass effect
    /// (macOS 26+); older systems and System skin use the blur material.
    @ViewBuilder private var glassOrPopover: some View {
        if theme == .glass, #available(macOS 26.0, *) {
            NativeLiquidGlassBackground()
                // Blend in less frost in light mode so the desktop remains visible.
                .background {
                    NativePopoverBackground(material: .underWindowBackground)
                        .opacity(Self.frostOpacity(for: colorScheme))
                }
                // A second full-window glass effect adds a broad specular reflection over the transcript.
                .clipShape(shape)
        } else {
            NativePopoverBackground(material: theme == .glass ? .underWindowBackground : .popover)
        }
    }

    var body: some View {
        if theme.usesNativeMaterial {
            glassOrPopover
                .id(DockThemeRuntime.revision)
                .overlay(DockThemePalette(theme: theme).windowBackground)
        } else {
            Color.dockCanvas.overlay(DockBackdrop(style: theme.style))
        }
    }
}

/// Layered sheets and panes need a stable canvas independent of the material beneath them.
struct DockPaneBackground: View {
    var body: some View {
        Color.dockOpaqueCanvas
    }
}

/// Shared interaction and input treatments derived from DESIGN.md's glass
/// button and input specifications. Keeping them here prevents native control
/// styles from leaking into individual Control, chat, or Activity views.
/// Low-level chrome for icons and content rows; text actions use dockPrimary/dockSecondary.
struct DockPressButtonStyle: ButtonStyle {
    @Environment(\.dockWorkspaceScale) private var workspaceScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dockPreservesControlSize) private var preservesControlSize
    @DockChromeTheme private var theme
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = DockThemeShape.action(theme: theme)
        let palette = DockThemePalette(theme: theme)
        configuration.label
            .dockFont(.control)
            .foregroundStyle(configuration.role == .destructive ? palette.destructive : palette.primaryText)
            .padding(DockWorkspaceScale.points(3, scale: workspaceScale))
            .background {
                if theme.style.material == .glass {
                    Color.clear.dockLiquidGlass(shape)
                        .overlay(shape.fill(palette.primaryText.opacity(isHovering && isEnabled ? 0.07 : 0)))
                } else {
                    shape.fill(palette.surface4.opacity(isHovering && isEnabled ? 0.9 : 0.55))
                        .overlay(shape.stroke(palette.divider.opacity(0.72), lineWidth: DockLayout.hairline))
                }
            }
            .contentShape(shape)
            .scaleEffect(
                DockMotion.pressScale(
                    isPressed: configuration.isPressed && !preservesControlSize,
                    isEnabled: isEnabled, reduceMotion: reduceMotion)
            )
            .opacity(!isEnabled ? 0.42 : configuration.isPressed ? 0.86 : 1)
            .animation(reduceMotion ? nil : .dockFeedback(configuration.isPressed), value: configuration.isPressed)
            .animation(reduceMotion ? nil : .dockFeedback(isHovering), value: isHovering)
            .onHover { isHovering = $0 }
            .dockPointerCursor(isEnabled)
    }
}

/// Reusable hover affordance: a faint accent fill while the pointer is over the
/// view and a stronger one while `isPressed`. Use `.dockHoverable()` on any
/// clickable non-Button (tap-gesture rows, icons); buttons get it via `.dockHover`.
struct DockHoverModifier: ViewModifier {
    /// Nil uses the chrome theme's control radius.
    var cornerRadius: CGFloat?
    var isPressed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @DockChromeTheme private var theme
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .overlay {
                // Only lit rows draw a shape; long scrolling lists stay free of invisible overlays.
                if isPressed || (isHovering && isEnabled) {
                    Group {
                        if let cornerRadius {
                            DockThemeShape(cornerRadius: cornerRadius, geometry: theme.style.geometry)
                        } else {
                            DockThemeShape(theme: theme, delta: -1)
                        }
                    }
                    .foregroundStyle(Color.dockAccent.opacity(isPressed ? 0.16 : 0.09))
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .dockFeedback(isHovering, duration: 0.12), value: isHovering)
            .onHover { isHovering = $0 }
            .dockPointerCursor(isEnabled)
    }
}

/// Highlight the card surface without changing the contrast of its contents.
struct DockCardButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let active = isEnabled && (hovering || isFocused || configuration.isPressed)
        let edge = Color.dockAccent.opacity(configuration.isPressed ? 1 : 0.65)
        configuration.label
            .dockCard(isActive: active, tint: active ? edge : nil)
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.42)
            .dockHighlight(active)
            .onHover { hovering = $0 }
            .dockPointerCursor(isEnabled)
    }
}

/// Keep label, badge and artwork colors intact when the pointer moves over a control.
struct DockHoverButtonStyle: ButtonStyle {
    @DockChromeTheme private var theme
    @Environment(\.dockWorkspaceScale) private var workspaceScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dockPreservesControlSize) private var preservesControlSize
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .dockFont(.control)
            .foregroundStyle(configuration.role == .destructive ? Color.dockDestructive : Color.dockPrimaryText)
            .background {
                if isEnabled && (isHovering || configuration.isPressed) {
                    DockThemeShape(theme: theme, delta: -1)
                        .fill(Color.dockAccent.opacity(configuration.isPressed ? 0.16 : 0.09))
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .opacity(isEnabled ? 1 : 0.42)
            // Squash on press, spring back on release.
            .scaleEffect(
                DockMotion.pressScale(
                    isPressed: configuration.isPressed && !preservesControlSize,
                    isEnabled: isEnabled, reduceMotion: reduceMotion)
            )
            .offset(
                y: DockMotion.hoverOffset(
                    isHovered: isHovering, isPressed: configuration.isPressed,
                    isEnabled: isEnabled, reduceMotion: reduceMotion)
            )
            .animation(
                reduceMotion ? nil : .dockFeedback(configuration.isPressed, duration: 0.2),
                value: configuration.isPressed
            )
            .animation(reduceMotion ? nil : .dockFeedback(isHovering, duration: 0.12), value: isHovering)
            .onHover { isHovering = $0 }
            .dockPointerCursor(isEnabled)
    }
}

extension View {
    /// Apply inside text and row labels so the hover fill and hit area share the same inset.
    func dockHoverInset() -> some View {
        dockPadding(.horizontal, DockSpacing.control)
            .dockPadding(.vertical, DockSpacing.micro)
            .contentShape(Rectangle())
    }

    /// Lets a control's hover fill reach into the gutter so its text and icons line up with the content
    /// above and below. Apply to any borderless control that pads its own label with `dockHoverInset`.
    func dockEdgeAligned() -> some View {
        dockPadding(.horizontal, -DockSpacing.control)
    }

    func dockHoverable(cornerRadius: CGFloat? = nil) -> some View {
        modifier(DockHoverModifier(cornerRadius: cornerRadius))
    }

    /// Pointing hand over clickable chrome. Set on every move (not via cursor
    /// rects) so it also wins in the non-activating panel and popovers, where
    /// AppKit never resets an I-beam left behind by a text view.
    func dockPointerCursor(_ isActive: Bool = true) -> some View {
        modifier(DockPointerCursorModifier(isActive: isActive))
    }
}

private struct DockPointerCursorModifier: ViewModifier {
    let isActive: Bool
    @State private var id = UUID()

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            // Native pointer styles ride SwiftUI's own cursor updates, so they
            // never race the hosting view's reset on hover-region entry.
            content.pointerStyle(isActive ? .link : nil)
        } else {
            legacy(content)
        }
    }

    private func legacy(_ content: Content) -> some View {
        content
            .onContinuousHover { phase in
                switch phase {
                case .active: DockPointerCursor.hover(id, pointer: isActive)
                case .ended: DockPointerCursor.leave(id)
                }
            }
            .onDisappear { DockPointerCursor.leave(id) }
    }
}

/// One arbiter for the app's cursor, so nested hover regions (an icon button
/// inside a hoverable row) and read-only text views never fight on the same
/// mouse move and make the cursor flicker.
@MainActor
enum DockPointerCursor {
    private static var regions = Set<UUID>()
    /// A text view under the mouse owns the cursor (I-beam or link hand).
    private static weak var textOwner: NSView?

    static func hover(_ id: UUID, pointer: Bool) {
        if pointer { regions.insert(id) } else { regions.remove(id) }
        apply()
    }

    static func leave(_ id: UUID) {
        guard regions.remove(id) != nil else { return }
        // Defer so a parent or sibling entered by the same move registers first.
        DispatchQueue.main.async { apply() }
    }

    static func textEntered(_ view: NSView) { textOwner = view }

    static func textExited(_ view: NSView) {
        guard textOwner === view else { return }
        textOwner = nil
        apply()
    }

    private static func apply() {
        guard textOwner?.window == nil else { return }
        (regions.isEmpty ? NSCursor.arrow : NSCursor.pointingHand).set()
    }
}

/// Drawn inside the action's existing bounds. Key travel changes the visible lip,
/// while the printed treatments keep the baseline and target stationary.
struct DockActionSurface: View {
    let theme: DockThemeID
    let tint: Color
    let pressed: Bool
    let hovered: Bool
    let destructive: Bool

    var body: some View {
        let style = theme.style
        let palette = DockThemePalette(theme: theme)
        let shape = DockThemeShape.action(theme: theme)
        let wash = pressed ? 0.30 : hovered ? 0.24 : 0.14
        switch style.actionFace {
        case .ink where !destructive:
            shape.fill(style.backdrop == .scanlines ? palette.accent : palette.primaryText)
                .opacity(pressed ? 0.84 : hovered ? 0.92 : 1)
        case .rule:
            shape.fill(tint.opacity(pressed ? 0.18 : hovered ? 0.12 : 0.05))
                .overlay(alignment: .bottom) { tint.frame(height: pressed ? 3 : 2) }
                .clipShape(shape)
        case .marker:
            Rectangle().fill(tint.opacity(wash + 0.08))
                .rotationEffect(.degrees(-1.5)).padding(.vertical, pressed ? 2 : 4)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(tint).frame(height: 1).padding(.horizontal, 4).padding(.bottom, 3)
                }
                .clipShape(shape)
        case .keycap:
            let lip: CGFloat = pressed ? 0 : (style.stickerShadow > 0 || style.bevel ? 3 : 2)
            shape.fill(palette.divider)
                .overlay {
                    shape.fill(palette.surface)
                        .overlay(shape.fill(tint.opacity(wash)))
                        .overlay {
                            if style.emboss > 0 && !pressed {
                                shape.fill(
                                    LinearGradient(
                                        colors: [palette.primaryText.opacity(0.13), .clear],
                                        startPoint: .top, endPoint: .center))
                            }
                        }
                        .overlay(
                            shape.stroke(tint.opacity(hovered ? 0.78 : 0.5), lineWidth: max(1, style.outlineWidth))
                        )
                        .padding(.bottom, lip)
                }
                .clipShape(shape)
        default:
            shape.fill(tint.opacity(wash))
                .background(shape.fill(palette.background))
                .overlay(shape.stroke(tint.opacity(hovered ? 0.6 : 0.35), lineWidth: style.outlineWidth))
                .overlay {
                    if style.accentGradient {
                        shape.fill(
                            LinearGradient(colors: [.white.opacity(0.16), .clear], startPoint: .top, endPoint: .center))
                    }
                }
        }
    }
}

/// The single accent-tinted action treatment from DESIGN.md. Use it only for the
/// primary action in a section; secondary actions keep a neutral outline.
struct DockPrimaryButtonStyle: ButtonStyle {
    /// Split actions keep the shared fill readable while their selector is enabled.
    var dimsWhenDisabled = true
    static func foregroundColor(_ theme: DockThemeID) -> Color {
        let palette = DockThemePalette(theme: theme)
        if theme.style.actionFace == .ink {
            return theme.style.backdrop == .scanlines ? palette.onAccent : palette.background
        }
        return theme.style.material == .glass || !palette.neonHues.isEmpty ? palette.onAccent : palette.primaryText
    }
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @DockChromeTheme private var theme
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = DockThemeShape.action(theme: theme)
        let palette = DockThemePalette(theme: theme)
        let tint = configuration.role == .destructive ? palette.destructive : palette.accent
        let highlighted = isHovering && isEnabled
        // Dense actions share shadowless glass in both appearances.
        let isGlass = theme.style.material == .glass
        let neon = palette.neonHues
        configuration.label
            .foregroundStyle(
                configuration.role == .destructive && theme.style.actionFace == .ink
                    ? palette.primaryText : Self.foregroundColor(theme)
            )
            .dockButtonMetrics()
            .background {
                if isGlass {
                    Color.clear.dockLiquidGlass(
                        shape, tint: tint.opacity(configuration.isPressed ? 0.86 : highlighted ? 0.94 : 1),
                        interactive: true,
                        elevated: false)
                } else if !neon.isEmpty {
                    // Neon skins: a solid accent-to-magenta fill that glows brighter on hover.
                    shape.fill(
                        LinearGradient(
                            colors: configuration.role == .destructive ? [tint, tint] : [neon[0], neon[1]],
                            startPoint: .leading, endPoint: .trailing)
                    )
                    .brightness(configuration.isPressed ? -0.08 : highlighted ? 0.05 : 0)
                    .shadow(
                        color: (configuration.role == .destructive ? tint : neon[1]).opacity(highlighted ? 0.55 : 0.3),
                        radius: highlighted ? 10 : 6)
                } else {
                    DockActionSurface(
                        theme: theme, tint: tint, pressed: configuration.isPressed, hovered: highlighted,
                        destructive: configuration.role == .destructive)
                }
            }
            .dockStickerShadow(shape, pressed: configuration.isPressed)
            .dockEmboss(shape, pressed: configuration.isPressed)
            .dockBevel(pressed: configuration.isPressed)
            .dockActionFocus(isFocused && !isHovering, theme: theme)
            .contentShape(shape)
            .opacity(isEnabled || !dimsWhenDisabled ? 1 : 0.42)
            .scaleEffect(
                DockMotion.pressScale(
                    isPressed: configuration.isPressed, isEnabled: isEnabled, reduceMotion: reduceMotion)
            )
            .offset(
                y: DockMotion.hoverOffset(
                    isHovered: isHovering, isPressed: configuration.isPressed,
                    isEnabled: isEnabled, reduceMotion: reduceMotion)
            )
            .animation(reduceMotion ? nil : .dockFeedback(configuration.isPressed), value: configuration.isPressed)
            .animation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.16), value: highlighted)
            .onHover { isHovering = $0 }
            .dockPointerCursor(isEnabled)
    }
}

/// The outlined companion to the primary action (Cancel, Remove, Copy). A
/// destructive role tints the label instead of filling the control.
struct DockSecondaryButtonStyle: ButtonStyle {
    /// Keep the button face and edge separate from the fill of an inset well.
    var onWell = false

    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dockPreservesControlSize) private var preservesControlSize
    @DockChromeTheme private var theme
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = DockThemeShape.action(theme: theme)
        let palette = DockThemePalette(theme: theme)
        let highlighted = isHovering && isEnabled
        configuration.label
            .foregroundStyle(configuration.role == .destructive ? palette.destructive : palette.primaryText)
            .dockButtonMetrics()
            .background {
                // Keep actions distinct without stacking native drop shadows.
                if theme.style.material == .glass {
                    Color.clear.dockLiquidGlass(shape, interactive: !preservesControlSize)
                        .overlay(
                            shape.fill(
                                palette.primaryText.opacity(
                                    !isEnabled ? 0 : configuration.isPressed ? 0.12 : isHovering ? 0.07 : 0))
                        )
                } else {
                    let restingFill = onWell ? palette.surface2 : palette.surface4.opacity(0.6)
                    let hoverFill = onWell ? palette.surface : palette.surface4
                    shape.fill(
                        configuration.isPressed ? palette.surface6 : highlighted ? hoverFill : restingFill
                    )
                    .overlay(
                        shape.stroke(
                            onWell ? palette.metadataText : palette.divider.opacity(0.72),
                            lineWidth: max(DockLayout.hairline, theme.style.outlineWidth)))
                }
            }
            .dockStickerShadow(shape, pressed: configuration.isPressed)
            .dockEmboss(shape, pressed: configuration.isPressed)
            .dockBevel(pressed: configuration.isPressed)
            .dockActionFocus(isFocused && !isHovering, theme: theme)
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.42)
            .scaleEffect(
                DockMotion.pressScale(
                    isPressed: configuration.isPressed && !preservesControlSize,
                    isEnabled: isEnabled, reduceMotion: reduceMotion)
            )
            .offset(
                y: DockMotion.hoverOffset(
                    isHovered: isHovering, isPressed: configuration.isPressed,
                    isEnabled: isEnabled, reduceMotion: reduceMotion)
            )
            .animation(reduceMotion ? nil : .dockFeedback(configuration.isPressed), value: configuration.isPressed)
            .animation(reduceMotion ? nil : .dockFeedback(isHovering), value: isHovering)
            .onHover { isHovering = $0 }
            .dockPointerCursor(isEnabled)
    }
}

/// Compact toggle treatment for labeled presentation controls. This keeps
/// native macOS switch chrome out of the sci-fi glass system while retaining
/// a clear on/off state through the label, track, and thumb position.
struct DockToggleStyle: ToggleStyle {
    @DockChromeTheme private var theme

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 8) {
                configuration.label
                DockSkinSwitch(theme: theme, isOn: configuration.isOn)
                    .frame(width: 38, height: 22)
            }
            .foregroundStyle(Color.dockSecondaryText)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

/// A mechanical slider has a short slot and a ridged key. Paper prints the outline;
/// soft materials retain the full track. All use the same end positions.
struct DockSkinSwitch: View {
    let theme: DockThemeID
    let isOn: Bool
    @Environment(\.layoutDirection) private var direction

    var body: some View {
        let style = theme.style
        let palette = DockThemePalette(theme: theme)
        let mechanical =
            (style.motion == .mechanical && style.actionFace != .rule) || style.bevel || style.geometry == .pixel
        let paper = style.actionFace == .ink || style.actionFace == .rule || style.actionFace == .marker
        let track = DockThemeShape(theme: theme)
        let progress: CGFloat = isOn == (direction == .leftToRight) ? 1 : 0
        ZStack {
            track.fill(isOn ? palette.accent.opacity(0.22) : palette.surface4)
                .overlay(track.stroke(paper || mechanical ? palette.secondaryText : palette.divider, lineWidth: 1))
                .frame(height: mechanical ? 9 : paper ? 18 : 22)
            DockSwitchThumb(position: progress, geometry: style.geometry, radius: mechanical ? 2 : style.controlRadius)
                .fill(isOn ? palette.accent : palette.secondaryText)
                .overlay {
                    Group {
                        if mechanical {
                            HStack(spacing: 2) {
                                Rectangle().frame(width: 1)
                                Rectangle().frame(width: 1)
                            }
                            .foregroundStyle(isOn ? palette.onAccent : palette.background)
                            .frame(height: 8)
                        } else {
                            DockIcon(.check, size: 10, color: palette.onAccent)
                                .opacity(isOn ? 1 : 0)
                        }
                    }
                    .offset(x: (progress - 0.5) * 18)
                }
        }
        .dockToggleMotion(isOn)
        .accessibilityHidden(true)
    }
}

/// One end leads the other during travel. The thumb rounds back into a
/// circle at either stop, including when a toggle reverses mid-flight.
struct DockSwitchThumb: Shape {
    var position: CGFloat
    var geometry: DockThemeGeometry = .rounded
    var radius: CGFloat = 16

    var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let progress = min(1, max(0, position))
        let diameter = min(16, rect.height, rect.width)
        let travel = max(0, rect.width - diameter - 4)
        let stretch = min(4, travel / 2) * 4 * progress * (1 - progress)
        let center = rect.midX + (progress - 0.5) * travel
        let thumb = CGRect(
            x: center - (diameter + stretch) / 2, y: rect.midY - diameter / 2,
            width: diameter + stretch, height: diameter)
        return DockThemeShape(cornerRadius: radius, geometry: geometry).path(in: thumb)
    }
}

/// Themed checkbox: a rounded square that fills with a check when on. Replaces
/// the native macOS checkbox for every unstyled `Toggle`.
struct DockCheckboxStyle: ToggleStyle {
    @DockChromeTheme private var theme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                let shape = DockThemeShape(
                    cornerRadius: min(5, theme.style.controlRadius), geometry: theme.style.geometry)
                shape.fill(configuration.isOn ? Color.dockPrimaryText : Color.dockSurface4)
                    .overlay(shape.stroke(Color.dockBorderStrong, lineWidth: DockLayout.hairline))
                    .overlay {
                        // The Glass canvas is transparent. The check needs solid contrasting ink.
                        DockIcon(.check, size: 10, color: .dockOpaqueCanvas)
                            .mask(alignment: .leading) {
                                Rectangle().scaleEffect(x: configuration.isOn ? 1 : 0, anchor: .leading)
                            }
                            .accessibilityHidden(true)
                    }
                    .frame(width: 16, height: 16)
                    .dockToggleMotion(configuration.isOn)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
                configuration.label
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

struct DockGlassTextFieldStyle: TextFieldStyle {
    @Environment(\.dockWorkspaceScale) private var workspaceScale
    var compact = false
    var trailingInset: CGFloat = 0
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .textFieldStyle(.plain)
            .font(.system(size: DockTypography.size(compact ? .control : .navigation, scale: workspaceScale)))
            .foregroundStyle(Color.dockPrimaryText)
            .dockPadding(.horizontal, 10)
            .dockPadding(.trailing, trailingInset)
            .dockPadding(.vertical, compact ? 4 : 8)
            .frame(minHeight: compact ? DockWorkspaceScale.points(28, scale: workspaceScale) : DockLayout.controlHeight)
            // The shared canvas keeps inputs consistent across panes; the
            // plain field style removes the warm native field fill.
            .background(DockFieldBackground())
            .overlay(DockBevel(pressed: true))
    }
}

/// A View so the glass branch runs main-actor isolated (TextFieldStyle bodies are not).
private struct DockFieldBackground: View {
    @DockChromeTheme private var theme

    var body: some View {
        let shape = DockThemeShape(theme: theme)
        if theme.style.material == .glass {
            Color.clear.dockLiquidGlass(shape)
        } else {
            shape.fill(Color.dockControlSurface).stroke(Color.dockBorder, lineWidth: theme.style.outlineWidth)
        }
    }
}

/// The consistent title treatment for full workspace destinations. Keeping it
/// shared prevents individual pages from inventing competing title bars.
struct DockPageHeader<Trailing: View>: View {
    @DockChromeTheme private var theme
    private var palette: DockThemePalette { DockThemePalette(theme: theme) }
    let title: String
    let subtitle: String
    let onRefresh: (() -> Void)?
    let isRefreshing: Bool
    let horizontalPadding: CGFloat
    let windowBottomPadding: CGFloat
    /// Pages with a list column pass this to get the sidebar toggle before the title.
    let sidebarCollapsed: Binding<Bool>?
    /// Pages that replace a list column (chat tiles) get an action that brings it back instead of a toggle.
    let onShowList: (() -> Void)?
    /// A static label right after the title, such as a pill naming the page's kind.
    let titleAccessory: AnyView?
    @ViewBuilder let trailing: () -> Trailing

    init(
        title: String,
        subtitle: String,
        titleAccessory: AnyView? = nil,
        onRefresh: (() -> Void)? = nil,
        isRefreshing: Bool = false,
        sidebarCollapsed: Binding<Bool>? = nil,
        onShowList: (() -> Void)? = nil,
        horizontalPadding: CGFloat = 16,
        windowBottomPadding: CGFloat = 10,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.onRefresh = onRefresh
        self.isRefreshing = isRefreshing
        self.horizontalPadding = horizontalPadding
        self.windowBottomPadding = windowBottomPadding
        self.sidebarCollapsed = sidebarCollapsed
        self.onShowList = onShowList
        self.titleAccessory = titleAccessory
        self.trailing = trailing
    }

    @ViewBuilder private var sidebarToggle: some View {
        if let onShowList {
            DockIconButton(
                icon: .chatsCircle, label: "Show chat list", hasBackground: false,
                action: onShowList)
        } else if let sidebarCollapsed {
            DockSidebarToggle(isCollapsed: sidebarCollapsed)
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: DockSpacing.tight) {
                Text(title)
                    .dockFont(.pageTitle)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                    .foregroundStyle(palette.primaryText)
                titleAccessory
            }
            if !subtitle.isEmpty {
                Text(subtitle)
                    .dockFont(.metadata)
                    .foregroundStyle(palette.metadataText)
                    .lineLimit(1)
            }
        }
    }

    private var refreshButton: some View {
        Group {
            if let onRefresh {
                DockIconButton(
                    icon: .arrowsClockwise, label: "Refresh", isBusy: isRefreshing, hasBackground: false,
                    action: onRefresh)
            }
        }
    }

    var body: some View {
        if let titleRow {
            windowTitleRow(titleRow)
        } else {
            panelHeader
        }
    }

    @Environment(\.dockTitleRow) private var titleRow

    /// In a window the header is the title row beside the traffic lights: one
    /// line, title then status, actions trailing, like a native toolbar.
    private func windowTitleRow(_ row: DockTitleRow) -> some View {
        HStack(spacing: 8) {
            // Only the leftmost title row; GitHub's detail header sits beside its own navigation.
            DockTitleLeadingControls(
                showsBadge: row.leadingClearance > 0, showsHistory: row.leadingClearance > 0 && row.showsHistory
            ) {
                sidebarToggle
            }
            Text(title)
                .dockFont(.navigation, weight: .semibold, design: theme.style.fontDesign)
                .foregroundStyle(palette.primaryText)
                .lineLimit(1)
                .layoutPriority(1)
                .accessibilityAddTraits(.isHeader)
            titleAccessory?.fixedSize()
            if !subtitle.isEmpty {
                Text(subtitle)
                    .dockFont(.body)
                    .foregroundStyle(palette.metadataText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 12)
                .frame(maxHeight: .infinity)
                .background { TitlebarDoubleClickArea() }
            refreshButton
            trailing().fixedSize()
        }
        // Titles and sidebar controls share Calendar’s gutter beside the traffic lights.
        .dockPadding(.leading, 16 + row.leadingClearance)
        .dockPadding(.trailing, 12)
        .frame(height: row.height)
        .dockShellChrome()
        .overlay(alignment: .bottom) { DockWindowChrome.titleRowSeparator }
        // Same gap under the line as the panel header, so every page's content sits alike.
        .dockPadding(.bottom, windowBottomPadding)
    }

    private var panelHeader: some View {
        // One row when it fits; in the minimized panel the trailing controls
        // drop to their own row instead of truncating.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: DockSpacing.control) {
                sidebarToggle
                titleBlock.frame(maxWidth: 360, alignment: .leading)
                Spacer(minLength: 0)
                HStack(spacing: DockSpacing.micro) {
                    refreshButton
                    trailing()
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 12) {
                    sidebarToggle
                    titleBlock
                    Spacer(minLength: 12)
                    refreshButton
                }
                HStack(spacing: 8) { trailing() }
            }
        }
        .dockPadding(.bottom, 10)
        .overlay(alignment: .bottom) { palette.divider.opacity(0.48).frame(height: DockLayout.hairline) }
        .dockPadding(.bottom, 10)
        .dockPadding(.horizontal, horizontalPadding)
        .dockPadding(.top, 16)
    }
}

/// Set by the window shell when a page's header should fill the window's title row.
struct DockTitleRow: Equatable {
    var height: CGFloat
    var leadingClearance: CGFloat
    /// Off while nothing is navigable yet, such as the startup screen.
    var showsHistory = true
}

extension EnvironmentValues {
    @Entry var dockTitleRow: DockTitleRow? = nil
}

extension DockPageHeader where Trailing == EmptyView {
    init(
        title: String, subtitle: String, onRefresh: (() -> Void)? = nil, isRefreshing: Bool = false,
        sidebarCollapsed: Binding<Bool>? = nil, onShowList: (() -> Void)? = nil, horizontalPadding: CGFloat = 16,
        windowBottomPadding: CGFloat = 10
    ) {
        self.init(
            title: title, subtitle: subtitle, onRefresh: onRefresh, isRefreshing: isRefreshing,
            sidebarCollapsed: sidebarCollapsed, onShowList: onShowList, horizontalPadding: horizontalPadding,
            windowBottomPadding: windowBottomPadding
        ) { EmptyView() }
    }
}

/// Every full-window (expanded) presentation: a `DockPageHeader` with Close, then
/// the content. The header owns the window title row, so nothing draws under the
/// traffic lights; content below gets a plain panel context. See docs/expanded-pages.md.
struct DockExpandedPage<Trailing: View, Content: View>: View {
    let title: String
    let subtitle: String
    var help: String? = nil
    var onRefresh: (() -> Void)? = nil
    var isRefreshing = false
    /// Pages beside a list column get its toggle before the title.
    var sidebarCollapsed: Binding<Bool>? = nil
    var onShowList: (() -> Void)? = nil
    var titleAccessory: AnyView? = nil
    let windowBottomPadding: CGFloat
    var showsClose = true
    var close: (() -> Void)? = nil
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    // A required closure preserves legacy close/content trailing-closure resolution.
    init(
        title: String, subtitle: String, help: String? = nil, onRefresh: (() -> Void)? = nil,
        isRefreshing: Bool = false, sidebarCollapsed: Binding<Bool>? = nil, onShowList: (() -> Void)? = nil,
        titleAccessory: AnyView? = nil, windowBottomPadding: CGFloat = 10, showsClose: Bool = true,
        close: @escaping () -> Void,
        @ViewBuilder trailing: @escaping () -> Trailing, @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.help = help
        self.onRefresh = onRefresh
        self.isRefreshing = isRefreshing
        self.sidebarCollapsed = sidebarCollapsed
        self.onShowList = onShowList
        self.titleAccessory = titleAccessory
        self.windowBottomPadding = windowBottomPadding
        self.showsClose = showsClose
        self.close = close
        self.trailing = trailing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DockPageHeader(
                title: title, subtitle: subtitle, titleAccessory: titleAccessory, onRefresh: onRefresh,
                isRefreshing: isRefreshing, sidebarCollapsed: sidebarCollapsed, onShowList: onShowList,
                windowBottomPadding: windowBottomPadding
            ) {
                HStack(spacing: 8) {
                    trailing()
                    if showsClose, let close {
                        Button("Close", action: close).buttonStyle(.dockCompact).keyboardShortcut(.cancelAction)
                    }
                }
            }
            .help(help ?? "")
            content()
                .dockSurfaceReveal()
                .environment(\.dockTitleRow, nil)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Color.dockCanvas)
    }
}

extension DockExpandedPage where Trailing == EmptyView {
    init(
        title: String, subtitle: String, help: String? = nil, onRefresh: (() -> Void)? = nil,
        isRefreshing: Bool = false,
        close: @escaping () -> Void, @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            title: title, subtitle: subtitle, help: help, onRefresh: onRefresh, isRefreshing: isRefreshing,
            close: close, trailing: { EmptyView() }, content: content)
    }

    init(title: String, subtitle: String, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, subtitle: subtitle, close: {}, content: content)
        self.close = nil
    }
}

/// Shows or hides a page's first column (session list, PR list, settings
/// categories). Sits right after the traffic lights, like a native sidebar toggle.
struct DockSidebarToggle: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    enum Edge { case leading, trailing }

    let isCollapsed: Bool
    var edge: Edge = .leading
    var panel: String?
    let action: () -> Void

    init(isCollapsed: Binding<Bool>) {
        self.isCollapsed = isCollapsed.wrappedValue
        self.action = { isCollapsed.wrappedValue.toggle() }
    }

    /// Open panels retain their selected glyph even when the pointer leaves.
    init(isCollapsed: Bool, edge: Edge, panel: String? = nil, action: @escaping () -> Void) {
        self.isCollapsed = isCollapsed
        self.edge = edge
        self.panel = panel
        self.action = action
    }

    private var noun: String { panel ?? (edge == .leading ? "sidebar" : "workspace") }

    var body: some View {
        let button = Button {
            withAnimation(DockMotion.animation(reduceMotion: reduceMotion)) { action() }
        } label: {
            // The collapsed glyph shows the hidden panel's rows; trailing panels mirror it.
            DockIcon(
                isCollapsed ? .sidebar : .sidebarSimple, size: DockLayout.toolbarIconSize,
                weight: isCollapsed ? .regular : .fill
            )
            .scaleEffect(x: edge == .trailing ? -1 : 1)
            .foregroundStyle(isCollapsed ? Color.dockSecondaryText : Color.dockPrimaryText)
            .frame(width: DockLayout.iconControlSize, height: DockLayout.iconControlSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .accessibilityLabel(isCollapsed ? "Show \(noun)" : "Hide \(noun)")
        .accessibilityAddTraits(isCollapsed ? [] : .isSelected)
        if edge == .leading, panel == nil {
            button
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .help(isCollapsed ? "Show sidebar (⇧⌘S)" : "Hide sidebar (⇧⌘S)")
        } else {
            button.help(isCollapsed ? "Show \(noun)" : "Hide \(noun)")
        }
    }
}

/// A compact in-place pending treatment for actions that call Hermes. The
/// button retains its footprint so the surrounding control surface never jumps.
struct DockActionLabel: View {
    @Environment(\.dockActionSize) private var size
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let pendingTitle: String
    let isPending: Bool
    var tint: Color? = nil
    var icon: Ph? = nil

    var body: some View {
        let distance = DockMotion.isEnabled(reduceMotion: reduceMotion) ? DockMotion.revealDistance : 0
        ZStack {
            HStack(spacing: DockSpacing.tight) {
                if let icon { DockIcon(icon, size: 14) }
                Text(title)
            }
            .opacity(isPending ? 0 : 1)
            .offset(y: isPending ? -distance : 0)
            HStack(spacing: DockSpacing.tight) {
                ZStack {
                    if isPending {
                        DockLoadingIndicator(size: 12, color: tint)
                    }
                }
                .frame(width: 12, height: 12)
                if size != .inline { Text(pendingTitle) }
            }
            .opacity(isPending ? 1 : 0)
            .offset(y: isPending ? 0 : distance)
        }
        .lineLimit(1)
        .clipped()
        .animation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.16), value: isPending)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isPending ? pendingTitle : title)
    }
}

/// The standard inline notice: errors, warnings, and questions Hermes is
/// waiting on. Keep the header compact and give forms and actions the full width.
struct DockCallout<Content: View>: View {
    enum Tone {
        case info, warning, danger

        var color: Color {
            switch self {
            case .info: .dockAccent
            case .warning: .dockWarning
            case .danger: .dockDestructive
            }
        }
    }

    let tone: Tone
    let icon: Ph
    let title: String
    var message: String?
    var badge: String?
    @ViewBuilder var content: () -> Content

    var body: some View {
        let tint = tone.color
        VStack(alignment: .leading, spacing: DockSpacing.control) {
            HStack(spacing: DockSpacing.control) {
                DockIcon(icon, size: 14, weight: .fill, color: tint)
                Text(title)
                    .dockFont(.navigation, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: DockSpacing.control)
                if let badge { statusPill(badge, tint: tint) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            let hasMessage = !(message ?? "").isEmpty
            if hasMessage || Content.self != EmptyView.self {
                VStack(alignment: .leading, spacing: DockSpacing.group) {
                    if let message, hasMessage {
                        DockExpandableText(message, lineLimit: 4, prominent: true)
                    }
                    content()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dockCard(padding: DockSpacing.group)
        .accessibilityElement(children: .contain)
    }

    private func statusPill(_ badge: String, tint: Color) -> some View {
        HStack(spacing: DockSpacing.micro) {
            Circle().fill(tint).frame(width: 5, height: 5)
            Text(badge)
        }
        .dockStatusPill(tint: tint)
        .fixedSize()
    }
}

/// A labelled, collapsed-by-default block for supporting detail (scope, limits,
/// stack traces) so the decision and its buttons stay above the fold.
struct DockCalloutDisclosure: View {
    @DockChromeTheme private var theme
    private var palette: DockThemePalette { DockThemePalette(theme: theme) }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let text: String
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: DockSpacing.tight) {
            Button {
                withAnimation(DockMotion.disclosure(reduceMotion: reduceMotion)) { isOpen.toggle() }
            } label: {
                HStack(spacing: DockSpacing.tight) {
                    DockIcon(.caretRight, size: 11, color: .dockMetadataText)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                    Text(title)
                        .dockFont(.body, weight: .medium)
                        .foregroundStyle(palette.secondaryText)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isButton)
            if isOpen {
                ScrollView(.vertical) {
                    Text(text)
                        .dockFont(.body)
                        .foregroundStyle(palette.secondaryText)
                        .lineSpacing(2)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
                .fixedSize(horizontal: false, vertical: true)
                .transition(.dockPanelReveal)
            }
        }
        .dockPadding(.horizontal, 10)
        .dockPadding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            DockThemeShape(theme: theme)
                .dockSurfaceFill(palette.surface2.opacity(0.6), stroke: palette.divider.opacity(0.48))
        )
    }
}

/// Secondary text that collapses to a few lines with a Show more toggle, so a
/// long scope or error never pushes the actions off screen. Short text renders
/// as plain text with no toggle.
struct DockExpandableText: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let text: String
    var lineLimit = 4
    var monospaced = false
    var prominent = false

    @State private var isExpanded = false

    init(_ text: String, lineLimit: Int = 4, monospaced: Bool = false, prominent: Bool = false) {
        self.text = text
        self.lineLimit = lineLimit
        self.monospaced = monospaced
        self.prominent = prominent
    }

    // ponytail: length/newline heuristic instead of measuring rendered lines.
    private var isLong: Bool {
        text.count > lineLimit * 70 || text.split(separator: "\n", omittingEmptySubsequences: false).count > lineLimit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DockSpacing.tight) {
            Text(text)
                .dockFont(.body, weight: .regular, design: monospaced ? .monospaced : .default)
                .foregroundStyle(prominent ? Color.dockPrimaryText : Color.dockSecondaryText)
                .lineSpacing(2)
                .lineLimit(isExpanded || !isLong ? nil : lineLimit)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if isLong {
                Button(isExpanded ? "Show less" : "Show more") {
                    withAnimation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.18)) {
                        isExpanded.toggle()
                    }
                }
                .buttonStyle(.dockLink)
            }
        }
    }
}

/// Keep related decisions together, stacking when the pane cannot fit them.
struct DockCalloutActions<Content: View>: View {
    var alignment: Alignment = .leading
    var spacing: CGFloat = DockSpacing.control
    var note: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: DockSpacing.group) {
            Rectangle().fill(Color.dockBorderLight).frame(height: DockLayout.hairline)
            actions
        }
    }

    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: spacing) {
                if let note {
                    noteLabel(note).fixedSize()
                    Spacer(minLength: 0)
                }
                HStack(spacing: spacing, content: content)
                    .fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: alignment.horizontal, spacing: DockSpacing.control) {
                if let note {
                    noteLabel(note).frame(maxWidth: .infinity, alignment: .leading)
                }
                content()
            }
        }
        .frame(maxWidth: .infinity, alignment: alignment)
        .controlSize(.small)
    }

    private func noteLabel(_ note: String) -> some View {
        Text(note)
            .dockFont(.body)
            .foregroundStyle(Color.dockMetadataText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension DockCallout where Content == EmptyView {
    init(tone: Tone, icon: Ph, title: String, message: String? = nil, badge: String? = nil) {
        self.init(tone: tone, icon: icon, title: title, message: message, badge: badge) { EmptyView() }
    }
}

/// Placeholder for a page or panel whose first load is still in flight, so it
/// never renders blank or a false "nothing here" state while Hermes answers.
struct DockLoadingState: View {
    let title: String
    var detail: String? = nil
    var minHeight: CGFloat = 120

    var body: some View {
        VStack(spacing: 10) {
            DockLoadingIndicator()
                .controlSize(.regular)
            Text(title)
                .dockFont(.navigation, weight: .semibold)
                .foregroundStyle(Color.dockPrimaryText)
            if let detail {
                Text(detail)
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 360)
            }
        }
        .dockPadding(24)
        .frame(maxWidth: .infinity, minHeight: minHeight, maxHeight: .infinity)
        .dockSurfaceReveal()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
    }
}

/// Compact "nothing here" state for a list, panel or section that loaded and is empty:
/// 12pt semibold title over 12pt secondary detail, an optional leading icon, and an optional
/// recovery action. Layout around it (padding, centering) belongs to the caller's container.
struct DockEmptyState<Actions: View>: View {
    let title: String
    var detail: String? = nil
    var icon: Ph? = nil
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DockSpacing.control) {
            if let icon {
                DockIcon(icon, size: 14, color: .dockSecondaryText)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: DockSpacing.micro) {
                Text(title)
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .dockFont(.body)
                        .foregroundStyle(Color.dockSecondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if Actions.self != EmptyView.self {
                    DockChipFlow(spacing: DockSpacing.control, hugsContent: true) { actions() }
                        .dockPadding(.top, DockSpacing.micro)
                }
            }
        }
        .multilineTextAlignment(.leading)
        .dockSurfaceReveal()
    }
}

extension DockEmptyState where Actions == EmptyView {
    init(title: String, detail: String? = nil, icon: Ph? = nil) {
        self.init(title: title, detail: detail, icon: icon) { EmptyView() }
    }
}

extension EnvironmentValues {
    @Entry var dockPreservesControlSize = false
}

extension View {
    /// A persistent state mark inside the control's existing footprint.
    func dockToggleIndicator(_ isOn: Bool?, ink: Color = .dockPrimaryText) -> some View {
        overlay(alignment: .bottom) {
            if let isOn {
                DockToggleIndicator(isOn: isOn, ink: ink)
            }
        }
        .environment(\.dockPreservesControlSize, isOn != nil)
    }
}

private struct DockToggleIndicator: View {
    @Environment(\.isEnabled) private var isEnabled
    @DockChromeTheme private var theme
    let isOn: Bool
    let ink: Color

    var body: some View {
        DockThemeShape(cornerRadius: 1, geometry: theme.style.geometry)
            .fill(ink)
            .frame(width: 9, height: 2)
            .opacity(isOn ? (isEnabled ? 1 : 0.42) : 0)
            .dockToggleMotion(isOn)
            .padding(.bottom, 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// An icon-only action, with an optional on/off state.
/// Square at the group's `dockButtonSize`, so it matches labeled actions in the same row.
struct DockIconAction: View {
    let icon: Ph
    let label: String
    /// Hover text that explains the action; `label` stays the accessibility name.
    var help: String? = nil
    var isOn: Bool? = nil
    var iconSize: CGFloat = 14
    let action: () -> Void
    @Environment(\.dockInToolGroup) private var grouped

    var body: some View {
        if grouped {
            DockIconButton(icon: icon, label: label, help: help, isOn: isOn, action: action)
        } else {
            standalone
        }
    }

    private var standalone: some View {
        Button(action: action) {
            DockIcon(icon, size: iconSize)
        }
        .buttonStyle(.dockSecondary)
        .dockIconOnlyAction()
        .dockToggleIndicator(isOn)
        .help(help ?? label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn == true ? .isSelected : [])
        .accessibilityValue(isOn.map { $0 ? "On" : "Off" } ?? "")
    }
}

extension ButtonStyle where Self == DockPressButtonStyle {
    static var dockPress: Self { Self() }
}

extension ButtonStyle where Self == DockHoverButtonStyle {
    static var dockHover: Self { Self() }
}

extension ButtonStyle where Self == DockPrimaryButtonStyle {
    static var dockPrimary: Self { Self() }
}

extension ButtonStyle where Self == DockSecondaryButtonStyle {
    static var dockSecondary: Self { Self() }
    /// Compatibility alias. Size is inherited from the enclosing action group.
    static var dockCompact: Self { Self() }
}

/// Inline navigation and disclosure stay recognizable in monochrome themes too.
struct DockLinkButtonStyle: ButtonStyle {
    var isPagination = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dockWorkspaceScale) private var workspaceScale
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        let linkColor = isPagination ? (isHovering ? Color.dockPrimaryText : Color.dockMetadataText) : Color.dockAccent
        let tint = configuration.role == .destructive ? Color.dockDestructive : linkColor
        configuration.label
            .dockFont(isPagination ? .metadata : .control)
            .foregroundStyle(tint)
            .underline(true, color: tint)
            .frame(
                minHeight: isPagination
                    ? DockWorkspaceScale.points(DockButtonSize.compact.height, scale: workspaceScale) : nil
            )
            .contentShape(Rectangle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : isHovering ? 0.85 : 1) : 0.42)
            .animation(reduceMotion ? nil : .dockFeedback(isHovering), value: isHovering)
            .animation(reduceMotion ? nil : .dockFeedback(configuration.isPressed), value: configuration.isPressed)
            .onHover { isHovering = $0 }
            .dockPointerCursor(isEnabled)
    }
}

extension ButtonStyle where Self == DockLinkButtonStyle {
    static var dockLink: Self { Self() }
    static var dockPaginationLink: Self { Self(isPagination: true) }
}

extension TextFieldStyle where Self == DockGlassTextFieldStyle {
    static var dockGlass: Self { Self() }
}

extension ToggleStyle where Self == DockToggleStyle {
    static var dockSwitch: Self { Self() }
}

extension ToggleStyle where Self == DockCheckboxStyle {
    static var dockCheckbox: Self { Self() }
}

extension Shape {
    /// A filled compact control whose rim follows the skin without changing its hit target.
    @MainActor
    func dockControlFace(_ fill: Color, outlined: Bool = true) -> some View {
        dockChrome { shape, theme in
            shape.fill(fill).overlay {
                if outlined && theme.style.emphasizesOutlines {
                    shape.stroke(
                        DockThemePalette(theme: theme).divider.opacity(0.72), lineWidth: theme.style.outlineWidth)
                }
            }
        }
    }

    /// Theme-aware box/control fill: Liquid Glass on the glass skin, else `fallback`.
    /// Use it for any card, field, chip or segmented track instead of `fill(Color.dockSurface…)`.
    /// Neutral outlines are dropped on glass (native glass has its own rim);
    /// pass `strokeOnGlass` for strokes that carry state such as focus or tint.
    @MainActor
    func dockSurfaceFill(
        _ fallback: Color, interactive: Bool = false, stroke: Color? = nil, lineWidth: CGFloat = DockLayout.hairline,
        strokeOnGlass: Bool = false
    ) -> some View {
        dockChrome { shape, theme in
            if theme.style.material == .glass {
                Color.clear.dockLiquidGlass(shape, interactive: interactive)
                    .overlay { if strokeOnGlass, let stroke { shape.stroke(stroke, lineWidth: lineWidth) } }
            } else {
                shape.fill(fallback).overlay { if let stroke { shape.stroke(stroke, lineWidth: lineWidth) } }
            }
        }
    }

    /// Rich rows retain their own text inks. Selection follows the skin's material or mark.
    @MainActor
    func dockSelectionFill(_ isSelected: Bool, fallback: Color) -> some View {
        dockChrome { shape, theme in
            if isSelected && theme.style.material == .glass {
                Color.clear.dockLiquidGlass(shape, interactive: true)
                    .overlay(shape.stroke(Color.dockGlassSelectionEdge, lineWidth: 1))
            } else if isSelected {
                DockSelectionSurface(shape: shape, fill: fallback, allowsInvert: false, explicit: theme)
            } else {
                shape.fill(fallback)
            }
        }
    }

    /// Input/composer background.
    @MainActor
    func dockInputFill() -> some View { dockSurfaceFill(Color.dockSurface2) }
}

extension View {
    /// Theme-aware full-width tint for headers, list columns and footers: clear on
    /// the glass skin (the window glass is the only layer), else `color`.
    /// One modifier chain for every skin: branching on `self` would change the view's
    /// identity and rebuild the whole pane (scroll offsets, selection) on a glass switch.
    @MainActor
    func dockPaneTint(_ color: Color) -> some View {
        dockChrome { view, theme in view.background(theme.style.material == .glass ? Color.clear : color) }
    }
}

extension View {
    /// Liquid Glass surface. `elevated` (floating panels, buttons) uses native
    /// `glassEffect` on macOS 26, which casts a drop shadow; inline surfaces and
    /// older systems get a blurred body with a specular rim and top sheen, so
    /// rows of chips and cards never smear their shadows together.
    @ViewBuilder
    func dockLiquidGlass<S: Shape>(_ shape: S, tint: Color? = nil, interactive: Bool = false, elevated: Bool = false)
        -> some View
    {
        if elevated, #available(macOS 26.0, *) {
            self.background(shape.fill(Color.dockLightGlassLift)).glassEffect(
                {
                    var g = Glass.regular
                    if let tint { g = g.tint(tint) }
                    return interactive ? g.interactive() : g
                }(), in: shape)
        } else {
            // Tint above the blur so the system material cannot mute the authored surface.
            self
                .background(shape.fill(tint ?? .clear))
                .background(shape.fill(Color.dockSurface))
                .background(shape.fill(.thinMaterial))
                .overlay(shape.stroke(Color.dockLightGlassEdge, lineWidth: 1))
                .overlay(
                    shape.stroke(
                        LinearGradient(
                            colors: [.dockGlassHighlight, .clear, .dockGlassHighlight.opacity(0.3)],
                            startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: DockLayout.hairline
                    )
                )
                .clipShape(shape)
        }
    }

    /// Floating panels (menus, popovers, navigators): Liquid Glass on the glass
    /// skin; elsewhere an opaque canvas so content beneath never bleeds through.
    func dockFloatingSurface<S: Shape>(
        _ shape: S, tint: Color = .clear, stroke: Color = .dockBorder, lineWidth: CGFloat = DockLayout.hairline
    ) -> some View {
        dockChrome { view, theme in
            if theme.style.material == .glass {
                view.dockLiquidGlass(shape, elevated: true)
            } else {
                view.background(shape.fill(tint)).background(shape.fill(Color.dockOpaqueCanvas)).overlay(
                    shape.stroke(stroke, lineWidth: lineWidth))
            }
        }
    }

    /// Level 1 glass pane: reserved for a focused, interactive unit of work.
    func dockGlassPane() -> some View {
        self
            .background(Color.clear)
            .overlay(alignment: .bottom) {
                Color.dockBorderLight.frame(height: 0.5)
            }
    }

    /// Divider-led rows keep operational lists dense without turning each item
    /// into a separate card.
    func dockListRow(isHighlighted: Bool = false) -> some View {
        dockChrome { view, theme in
            view.dockListRow(isHighlighted: isHighlighted, theme: theme)
        }
    }

    private func dockListRow(isHighlighted: Bool, theme: DockThemeID) -> some View {
        self
            .dockButtonSize(.inline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dockPadding(.horizontal, DockSpacing.group)
            .dockPadding(.vertical, DockSpacing.control)
            .dockSelectionBackground(
                DockThemeShape(theme: theme, delta: -1), active: isHighlighted,
                fill: DockThemePalette(theme: theme).selectedFill, allowsInvert: false, theme: theme
            )
            .overlay(alignment: .bottom) {
                Color.dockBorderLight
                    .opacity(isHighlighted ? 0 : 1)
                    .dockHighlight(isHighlighted)
                    .frame(height: DockLayout.hairline)
                    .dockPadding(.horizontal, DockSpacing.group)
            }
            .contentShape(Rectangle())
    }

    /// Shared compact surface for secondary inspectors and detail groups.
    /// It uses the same low-contrast treatment as the main Control panel.
    /// `isActive` marks a hovered, focused or selected card: raised fill, strong border.
    /// `tint` washes the fill and rims the card for a selection that carries a hue (canvas nodes).
    /// `isSolid` is for cards drawn over other content (canvas nodes over wires, panels
    /// floating over a scroll view): typographic skins then keep a canvas fill and rule
    /// instead of their usual open, boxless grouping.
    func dockCard(
        padding: CGFloat = DockSpacing.group, isActive: Bool = false, tint: Color? = nil, isSolid: Bool = false
    )
        -> some View
    {
        modifier(DockCardModifier(padding: padding, isActive: isActive, tint: tint, isSolid: isSolid))
    }

    @ViewBuilder
    fileprivate func dockCard(padding: CGFloat, isActive: Bool, tint: Color?, isSolid: Bool, theme: DockThemeID)
        -> some View
    {
        let shape = DockThemeShape(theme: theme, role: .pane)
        let style = theme.style
        let edgeWidth = tint == nil && !isActive ? style.outlineWidth : max(style.outlineWidth, 1)
        if style.chrome == .open, !isSolid, tint == nil {
            // Typographic skins: spacing and type group content, not boxes.
            self.dockPadding(padding)
        } else if style.chrome == .open {
            // No raised fill or depth; the canvas-colored fill reads as open while hiding what
            // sits beneath, and the rule matches their wells and outlined controls.
            self
                .dockPadding(padding)
                .background(shape.fill(Color.dockCanvas).overlay(shape.fill(tint?.opacity(0.08) ?? .clear)))
                .overlay(
                    shape.stroke(
                        tint ?? (isActive ? Color.dockBorderStrong : Color.dockBorder),
                        lineWidth: tint == nil ? 1 : 1.5
                    )
                    .dockHighlight(isActive))
        } else if style.material == .glass {
            self
                .dockPadding(padding)
                .dockLiquidGlass(shape)
                .overlay(shape.stroke(tint ?? (isActive ? Color.dockGlassSelectionEdge : .clear), lineWidth: 1))
        } else {
            self
                .dockPadding(padding)
                .background(
                    shape.fill(
                        isActive && style.outlineWidth > 1
                            ? Color.dockSurface2 : Color.dockSurface.opacity(isActive ? 1 : style.cardFill)
                    )
                    .overlay(shape.fill(tint?.opacity(0.12) ?? .clear))
                    .dockHighlight(isActive)
                )
                // A 0-width stroke still draws a hairline, so outline-free skins skip it.
                .overlay(
                    shape.stroke(
                        tint
                            ?? (isActive || style.outlineWidth > 1
                                ? Color.dockBorderStrong
                                : style.emphasizesOutlines ? Color.dockBorder : Color.dockBorderLight.opacity(0.55)),
                        lineWidth: edgeWidth
                    ).opacity(edgeWidth > 0 ? 1 : 0)
                        .dockHighlight(isActive)
                )
                .dockStickerShadow(shape, theme: theme)
                .dockFoldCrease(theme: theme)
                .dockEmboss(shape, theme: theme)
                .dockBevel(enabled: style.bevel)
                .dockCardMarks(theme: theme)
                .dockCardDepth(theme: theme)
        }
    }

    /// Inset surface for tiles, notices and fields inside a card or panel. Not a card:
    /// no padding or shadow, control radius. `.raised` sits above its parent, `.sunken` is a field.
    /// `radius` nil uses the chrome theme's radius for `role`.
    @MainActor
    func dockWell(
        _ tone: DockWellTone = .raised, radius: CGFloat? = nil,
        role: DockThemeShapeRole = .control, stroke: Color? = nil
    ) -> some View {
        dockChrome { view, theme in
            view.background(
                (radius.map { DockThemeShape(cornerRadius: $0, role: role, geometry: theme.style.geometry) }
                    ?? DockThemeShape(theme: theme, role: role))
                    .dockSurfaceFill(
                        tone.fill, stroke: stroke ?? tone.stroke,
                        lineWidth: theme.style.emphasizesOutlines ? theme.style.outlineWidth : DockLayout.hairline))
        }
    }

    /// Use reference fills for the wash and reserve contrast-adjusted accent ink for symbols.
    @MainActor
    func dockStatusPill(tint: Color?, compact: Bool = false) -> some View {
        foregroundStyle(Color.dockPrimaryText)
            .dockPill(tint: tint, compact: compact, outline: tint?.opacity(DockPillPalette.outlineOpacity))
    }

    /// Compact label capsule: neutral by default, or washed with `tint` for status and identity.
    /// On Glass a wash reads as a muddy stain over the translucent canvas, so pills
    /// become frosted chips: white lift, light wash, and a tinted (or neutral) rim.
    @MainActor
    func dockPill(
        tint: Color? = nil, solid: Bool = false, compact: Bool = false, outline: Color? = nil
    ) -> some View {
        dockChrome { view, theme in
            view.dockPill(
                tint: tint, solid: solid, compact: compact, outline: outline, theme: theme)
        }
    }

    /// Equal insets around a square icon keep the compact capsule circular at every density.
    @MainActor
    func dockIconBadge(size: CGFloat) -> some View {
        frame(width: size, height: size).dockChrome { view, theme in
            view.dockPill(
                tint: nil, solid: false, compact: true, outline: nil, theme: theme, circular: true)
        }
    }

    @MainActor
    private func dockPill(
        tint: Color?, solid: Bool, compact: Bool, outline: Color?, theme: DockThemeID,
        circular: Bool = false
    ) -> some View {
        let glassChip = !solid && theme.usesNativeMaterial
        let metrics = DockPillMetrics(compact: compact)
        return dockFont(DockPillMetrics.role, weight: .regular, design: .default)
            .environment(\.dockPillMetrics, metrics)
            .dockPadding(.horizontal, circular ? metrics.vertical : metrics.horizontal)
            .dockPadding(.vertical, metrics.vertical)
            .background {
                if glassChip {
                    // Neutral pills share the chip so tinted and neutral pills match side by side.
                    let rim = tint ?? Color.dockSecondaryText
                    Capsule().fill(Color.dockLightGlassLift)
                        .overlay(Capsule().fill(rim.opacity(tint == nil ? 0.05 : DockPillPalette.washOpacity)))
                        .overlay(
                            Capsule().strokeBorder(
                                rim.opacity(tint == nil ? 0.16 : 0.22), lineWidth: 0.75))
                } else {
                    let fill = tint.map { solid ? $0 : $0.opacity(DockPillPalette.washOpacity) }
                    Capsule().fill(fill ?? Color.dockSurface4)
                        .overlay {
                            if let outline { Capsule().strokeBorder(outline, lineWidth: DockLayout.hairline) }
                        }
                }
            }
    }

    /// Floating tinted surface for the voice HUD and its activity pills.
    @MainActor
    func dockHUDSurface(tint: Color = .dockAccent) -> some View {
        background(
            RoundedRectangle(cornerRadius: DockLayout.paneRadius + 4, style: .continuous)
                .dockSurfaceFill(
                    Color.dockSurface6.opacity(0.94), stroke: tint.opacity(0.3), lineWidth: 0.6, strokeOnGlass: true)
        )
        .shadow(color: tint.opacity(0.08), radius: 8)
    }

    /// Soft drop shadow and accent halo for themes that opt in; both are 0 by default.
    func dockCardDepth(theme: DockThemeID? = nil) -> some View {
        dockChrome { view, chrome in view.dockCardDepth(style: (theme ?? chrome).style) }
    }

    private func dockCardDepth(style: DockThemeStyle) -> some View {
        shadow(
            color: Color.black.opacity(style.cardShadow > 0 ? 0.07 : 0), radius: style.cardShadow * 0.6,
            y: style.cardShadow / 5
        )
        .shadow(color: Color.dockAccent.opacity(style.glow > 0 ? 0.22 : 0), radius: style.glow)
    }
}

// The modifier keeps theme branches from expanding the caller's view type four times in release builds.
private struct DockCardModifier: ViewModifier {
    @DockChromeTheme private var theme
    let padding: CGFloat
    let isActive: Bool
    let tint: Color?
    let isSolid: Bool

    func body(content: Content) -> some View {
        content.dockCard(padding: padding, isActive: isActive, tint: tint, isSolid: isSolid, theme: theme)
    }
}

/// The standard tab control for mutually exclusive scopes on every page.
struct DockTabButton: View {
    let title: String
    /// A leading glyph, for tabs that also stand alone as toggles (view modes, Annotate).
    var icon: Ph? = nil
    let isSelected: Bool
    var showsSelectionMark = false
    var selectionNamespace: Namespace.ID? = nil
    /// Shares a track's width equally with its siblings.
    var fillsWidth = false
    var height: CGFloat = 30
    /// `.control` when the tab stands beside text buttons, so both read at one size.
    var font: DockTypography.Role = .metadata
    var isToggle = false
    let action: () -> Void
    @DockChromeTheme private var theme

    var body: some View {
        DockTabSegment(
            isSelected: isSelected, showsSelectionMark: showsSelectionMark, selectionNamespace: selectionNamespace,
            fillsWidth: fillsWidth, height: height, inset: showsSelectionMark ? DockSpacing.tight : DockSpacing.control,
            font: font,
            isToggle: isToggle, action: action
        ) {
            HStack(spacing: 4) {
                if showsSelectionMark && isSelected && !isToggle {
                    DockIcon(
                        .check, size: 11,
                        color: theme.style.selection == .invert ? Color.dockCanvas : Color.dockPrimaryText)
                }
                if let icon { DockIcon(icon, size: 13, weight: isSelected && !isToggle ? .fill : .regular) }
                Text(title)
            }
        }
    }
}

struct DockTabSegment<Label: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isSelected: Bool
    var showsSelectionMark = false
    var selectionNamespace: Namespace.ID? = nil
    var fillsWidth = false
    var height: CGFloat = 30
    var inset: CGFloat = 10
    var font: DockTypography.Role = .metadata
    var isToggle = false
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @DockChromeTheme private var theme

    var body: some View {
        let style = theme.style
        let selected = isSelected && !isToggle
        let shape = DockThemeShape(theme: theme, delta: -1)
        Button(action: action) {
            label()
                .dockFont(font, weight: selected ? .medium : .regular)
                .foregroundStyle(
                    selected
                        ? (style.selection == .invert ? Color.dockCanvas : Color.dockPrimaryText)
                        : Color.dockSecondaryText
                )
                .dockPadding(.horizontal, inset)
                .frame(maxWidth: fillsWidth ? .infinity : nil)
                .frame(height: height)
                .contentShape(Rectangle())
                .dockSelectionBackground(
                    shape, active: selected,
                    fill: style.material == .glass
                        ? (colorScheme == .light ? Color.white.opacity(0.9) : Color.dockPrimaryText.opacity(0.14))
                        : DockThemePalette(theme: theme).selectedFill,
                    theme: theme, namespace: selectionNamespace
                )
                .overlay(
                    shape.stroke(
                        selected && style.material != .glass && !style.emphasizesOutlines
                            && (showsSelectionMark || style.outlineWidth > 1) ? Color.dockBorderStrong : .clear,
                        lineWidth: style.outlineWidth)
                )
        }
        .buttonStyle(.dockHover)
        .dockToggleIndicator(isToggle ? isSelected : nil)
        .animation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.18), value: selected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A row of `DockTabButton`s bound to a selection, replacing segmented pickers.
struct DockTabBar<Option: Hashable>: View {
    @Namespace private var selectionNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                DockTabButton(
                    title: title(option), isSelected: selection == option, selectionNamespace: selectionNamespace
                ) { selection = option }
            }
        }
        .dockTabTrack()
        .animation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.22), value: selection)
    }
}

extension View {
    /// Seats a row of `DockTabButton`s in the shared segmented track.
    func dockTabTrack() -> some View {
        dockChrome { view, theme in
            view.dockPadding(2)
                .background(
                    DockThemeShape(theme: theme, delta: 1).dockSurfaceFill(
                        Color.dockSurface4.opacity(0.5),
                        stroke: theme.style.emphasizesOutlines ? Color.dockBorderLight : nil,
                        lineWidth: theme.style.outlineWidth))
        }
    }
}

/// A native floating tip stays above sibling views and outside scroll clipping.
struct DockHoverTip: ViewModifier {
    let text: String
    let edge: Edge
    var gap: CGFloat = 6
    var preview: DockHoverTipPreview? = nil
    @State private var hovering = false

    /// The anchor is an NSView; mounting it only while hovered keeps lazy lists
    /// from inserting one per row as they scroll. Unmounting dismisses the tip.
    func body(content: Content) -> some View {
        content
            .onHover { hovering = $0 }
            .background {
                if hovering {
                    DockHoverTipAnchor(text: text, edge: edge, gap: gap, hovering: true, preview: preview)
                }
            }
    }
}

extension View {
    func dockHoverTip(
        _ text: String, edge: Edge = .bottom, gap: CGFloat = 6, preview: DockHoverTipPreview? = nil
    ) -> some View {
        modifier(DockHoverTip(text: text, edge: edge, gap: gap, preview: preview))
    }

    /// Shadows SwiftUI's `.help`: native tooltips only show in the key window, so
    /// they fail in Herm's non-activating panels. Every `.help("…")` uses our floating tip.
    func help(_ text: String) -> some View { dockHoverTip(text) }
}

/// Pins the SwiftUI colour scheme for fixed light/dark skins; system skins follow macOS.
/// A surface override pins its own theme's scheme: a dark pin keeps the notch's
/// window appearance, so tokens still resolve its camera-black roles.
private struct DockPinnedColorScheme: ViewModifier {
    let theme: DockThemeID?
    @Environment(\.colorScheme) private var systemColorScheme

    func body(content: Content) -> some View {
        let colorScheme: ColorScheme =
            switch (theme ?? DockThemeRuntime.current).appearance {
            case .light: .light
            case .dark: .dark
            case .system: systemColorScheme
            }
        // Keep content identity stable so skin changes preserve navigation and drafts.
        return content.environment(\.colorScheme, colorScheme)
    }
}

struct DockBevel: View {
    let pressed: Bool
    /// Nil follows the chrome theme's bevel.
    var enabled: Bool?
    @DockChromeTheme private var chrome

    var body: some View {
        if enabled ?? chrome.style.bevel {
            Canvas { context, size in
                let w = size.width
                let h = size.height
                let light = Color.white
                let dark = Color.black.opacity(0.55)
                func edge(_ points: [CGPoint], _ color: Color) {
                    var path = Path()
                    path.addLines(points)
                    context.stroke(path, with: .color(color), lineWidth: 2)
                }
                edge([CGPoint(x: 1, y: h - 1), CGPoint(x: 1, y: 1), CGPoint(x: w - 1, y: 1)], pressed ? dark : light)
                edge(
                    [CGPoint(x: w - 1, y: 1), CGPoint(x: w - 1, y: h - 1), CGPoint(x: 1, y: h - 1)],
                    pressed ? light : dark)
            }
            .allowsHitTesting(false)
        }
    }
}

/// A text field whose placeholder follows the theme. The system placeholder
/// color ignores theme tokens and can vanish on themed surfaces.
struct DockTextField: View {
    let placeholder: String
    @Binding var text: String
    var axis: Axis = .horizontal

    init(_ placeholder: String, text: Binding<String>, axis: Axis = .horizontal) {
        self.placeholder = placeholder
        self._text = text
        self.axis = axis
    }

    var body: some View {
        TextField("", text: $text, prompt: Text(placeholder).foregroundColor(Color.dockMetadataText), axis: axis)
    }
}

/// Search input shared by list and inspector toolbars.
struct DockSearchField: View {
    let placeholder: String
    @Binding var text: String
    var accessibilityDescription: String? = nil
    var accessibilityID: String = ""
    var resultLabel: String? = nil
    var focus: FocusState<Bool>.Binding? = nil
    var onEscape: (() -> Void)? = nil
    @DockChromeTheme private var theme
    @Environment(\.dockWorkspaceScale) private var scale
    @FocusState private var localFocus: Bool

    var body: some View {
        let fieldFocus = focus ?? $localFocus
        HStack(spacing: DockSpacing.tight) {
            DockIcon(.magnifyingGlass, size: 13, color: .dockMetadataText)
            TextField("", text: $text)
                .focused(fieldFocus)
                .textFieldStyle(.plain)
                // Native prompts dim the supplied color a second time inside the well.
                .overlay(alignment: .leading) {
                    if text.isEmpty {
                        Text(placeholder)
                            .foregroundStyle(Color.dockMetadataText)
                            .lineLimit(1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .dockFont(.body)
                .foregroundStyle(Color.dockPrimaryText)
                .accessibilityLabel(accessibilityDescription ?? placeholder)
                .accessibilityIdentifier(accessibilityID)
                .onExitCommand {
                    if let onEscape { return onEscape() }
                    text = ""
                    focus?.wrappedValue = false
                }
            if !text.isEmpty {
                if let resultLabel {
                    Text(verbatim: resultLabel)
                        .dockFont(.metadata).monospacedDigit().foregroundStyle(Color.dockMetadataText)
                        .fixedSize()
                }
                DockIconButton(
                    icon: .xCircle, label: "Clear search", hasBackground: false, size: 24,
                    style: DockThemePalette(theme: theme)
                ) {
                    text = ""
                    fieldFocus.wrappedValue = true
                }
            }
        }
        .dockPadding(.horizontal, DockSpacing.control)
        .frame(minHeight: DockWorkspaceScale.points(32, scale: scale))
        .dockWell(.sunken, stroke: fieldFocus.wrappedValue ? .dockBorderStrong : nil)
    }
}

enum DockWellTone {
    case raised, sunken

    var fill: Color { self == .raised ? .dockSurface2 : .dockSurface4 }
    var stroke: Color { self == .raised ? .dockBorderLight : .dockBorder }
}

/// Thin capsule meter: `fraction` (0...1) of the track filled with `tint`.
struct DockProgressBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    let fraction: Double
    var tint: Color = .dockAccent
    var height: CGFloat = 4
    var track: Color = .dockBorderLight
    /// Keeps a non-zero value visible at tiny fractions.
    var minFill: CGFloat = 0
    /// Grows from empty when first shown, for meters that report a reading rather than progress.
    var fillsOnAppear = false
    var animationDuration: TimeInterval = 0.22
    @State private var hasAppeared = false

    var body: some View {
        let isEmptyForEntrance = fillsOnAppear && !hasAppeared
        Capsule().fill(track)
            .overlay {
                DockProgressFill(
                    fraction: isEmptyForEntrance ? 0 : min(1, max(0, fraction)),
                    minimum: isEmptyForEntrance ? 0 : minFill, rightToLeft: direction == .rightToLeft
                )
                .fill(tint)
                .animation(
                    DockMotion.animation(reduceMotion: reduceMotion, duration: animationDuration), value: fraction
                )
                .animation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.6), value: hasAppeared)
            }
            .frame(height: height)
            .accessibilityHidden(true)
            .task {
                // After the first frame, so the entrance animates instead of starting full.
                if fillsOnAppear, !hasAppeared { hasAppeared = true }
            }
    }
}

/// One capsule mark in a plotted track, such as a range or a centered bar. The caller places it;
/// use `DockProgressBar` for a plain start-to-value meter.
struct DockMeterMark: View {
    var tint: Color = .dockAccent
    var body: some View { Capsule().fill(tint) }
}

private struct DockProgressFill: Shape {
    var fraction: Double
    let minimum: CGFloat
    let rightToLeft: Bool

    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let width = min(rect.width, max(0, minimum, rect.width * fraction))
        guard width > 0 else { return Path() }
        let x = rightToLeft ? rect.maxX - width : rect.minX
        return Capsule().path(in: CGRect(x: x, y: rect.minY, width: width, height: rect.height))
    }
}
