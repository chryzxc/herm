import SwiftUI

/// Shared motion policy for controls and one-shot surface effects.
enum DockMotion {
    static func isEnabled(reduceMotion: Bool, theme: DockThemeID = DockThemeRuntime.current) -> Bool {
        !reduceMotion && theme.style.animates
    }

    static func animation(reduceMotion: Bool, duration: TimeInterval = 0.2) -> Animation? {
        isEnabled(reduceMotion: reduceMotion) ? .dockEase(duration: duration) : nil
    }

    /// Only explicit, already mounted destinations should glide. History replacement,
    /// live tail tracking and user-driven scrolling keep their native timing.
    static func scroll(reduceMotion: Bool, mounted: Bool = true) -> Animation? {
        guard mounted, isEnabled(reduceMotion: reduceMotion) else { return nil }
        switch DockThemeStyle.current.motion {
        case .mechanical, .snap: return .easeOut(duration: 0.15)
        case .float: return .smooth(duration: 0.25)
        case .glide, .bouncy: return .smooth(duration: 0.21)
        }
    }

    static func disclosure(reduceMotion: Bool) -> Animation? {
        guard isEnabled(reduceMotion: reduceMotion) else { return nil }
        switch DockThemeStyle.current.motion {
        case .float: return .smooth(duration: 0.28)
        case .bouncy: return .spring(duration: 0.30, bounce: 0.10)
        case .glide: return .smooth(duration: 0.22)
        case .snap, .mechanical: return .dockEase(duration: 0.16)
        }
    }

    static func composerTray(reduceMotion: Bool) -> AnyTransition {
        guard let motion = disclosure(reduceMotion: reduceMotion) else { return .identity }
        return .dockPanelReveal.animation(motion)
    }

    static func pressScale(isPressed: Bool, isEnabled: Bool, reduceMotion: Bool) -> CGFloat {
        isPressed && isEnabled && Self.isEnabled(reduceMotion: reduceMotion) ? DockThemeStyle.current.pressScale : 1
    }

    static func hoverOffset(isHovered: Bool, isPressed: Bool, isEnabled: Bool, reduceMotion: Bool) -> CGFloat {
        0
    }

    /// Small travel from the control that opened a surface. Dismiss in place so
    /// content underneath is readable as soon as the surface closes.
    static func reveal(from edge: Edge, reduceMotion: Bool) -> AnyTransition {
        guard isEnabled(reduceMotion: reduceMotion) else { return .identity }
        let distance = revealDistance
        let offset: AnyTransition
        switch edge {
        case .top: offset = .offset(y: -distance)
        case .bottom: offset = .offset(y: distance)
        case .leading: offset = .offset(x: -distance)
        case .trailing: offset = .offset(x: distance)
        }
        return .asymmetric(insertion: .opacity.combined(with: offset), removal: .opacity)
    }

    static var revealDistance: CGFloat {
        switch DockThemeStyle.current.motion {
        case .float: 5
        case .bouncy: 7
        case .glide: 3
        case .snap, .mechanical: 0
        }
    }
}

/// Suppress inherited explicit animations as well as local implicit animations.
struct DockMotionAccessibility: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.transaction { transaction in
            if !DockMotion.isEnabled(reduceMotion: reduceMotion) {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
    }
}

private struct DockSurfaceReveal: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasAppeared = false

    func body(content: Content) -> some View {
        let settled = hasAppeared || !DockMotion.isEnabled(reduceMotion: reduceMotion)
        content
            // Animate only this compositing effect, never the child's layout or live data.
            .animation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.22)) { view in
                view.opacity(settled ? 1 : 0.85).offset(y: settled ? 0 : DockMotion.revealDistance)
            }
            .onAppear { hasAppeared = true }
    }
}

extension View {
    /// Attach to the paint layer alone so simultaneous content changes never animate layout.
    func dockHighlight(_ active: Bool) -> some View {
        modifier(DockHighlight(active: active))
    }

    func dockSurfaceReveal() -> some View {
        modifier(DockSurfaceReveal())
    }

    func dockToggleMotion(_ isOn: Bool) -> some View {
        modifier(DockToggleMotion(isOn: isOn))
    }
}

private struct DockHighlight: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let active: Bool

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : .dockFeedback(active, duration: active ? 0.10 : 0.15), value: active)
    }
}

private struct DockToggleMotion: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    let isOn: Bool

    func body(content: Content) -> some View {
        let motion = DockMotion.animation(reduceMotion: reduceMotion, duration: 0.18)
        content.animation(isEnabled ? motion : nil, value: isOn)
    }
}
