import SwiftUI

/// One drag language for every reorderable surface: the picked-up item pops up with a
/// shadow, the drop target slides aside to open a slot, and drag images look lifted.
extension DockMotion {
    /// The pick-up pop and the settle back into place.
    static func lift(reduceMotion: Bool) -> Animation? {
        guard isEnabled(reduceMotion: reduceMotion) else { return nil }
        switch DockThemeStyle.current.motion {
        case .snap, .mechanical: return .dockEase(duration: 0.14)
        case .float, .glide: return .spring(duration: 0.3, bounce: 0.22)
        case .bouncy: return .spring(duration: 0.32, bounce: 0.38)
        }
    }
}

/// Raises an item a custom drag gesture is moving: it pops above its neighbours and
/// casts a shadow, then springs back when released.
private struct DockDragLift: ViewModifier {
    let isLifted: Bool
    let scale: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let raised = isLifted && DockMotion.isEnabled(reduceMotion: reduceMotion)
        content
            .scaleEffect(raised ? scale : 1)
            .shadow(color: .black.opacity(isLifted ? 0.22 : 0), radius: raised ? 10 : 0, y: raised ? 5 : 0)
            .zIndex(isLifted ? 1 : 0)
            .animation(DockMotion.lift(reduceMotion: reduceMotion), value: isLifted)
    }
}

/// The drop slot shown where a dragged row will land. The target row slides away from
/// the insertion edge, so a gap opens with an accent bar in it. Only the drawing moves:
/// the drop frame stays put, so the before/after half the pointer is in cannot flip.
private struct DockDropSlot: ViewModifier {
    let active: Bool
    let after: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let shift: CGFloat = 5

    func body(content: Content) -> some View {
        let moves = active && DockMotion.isEnabled(reduceMotion: reduceMotion)
        content
            .offset(y: moves ? (after ? -Self.shift : Self.shift) : 0)
            .overlay(alignment: after ? .bottom : .top) {
                // Only the targeted row draws the bar: a hidden one on every row costs each scroll frame.
                if active {
                    HStack(spacing: 0) {
                        Circle().strokeBorder(Color.dockAccent, lineWidth: 2).frame(width: 7, height: 7)
                        Capsule().fill(Color.dockAccent).frame(height: 2)
                    }
                    .offset(y: after ? Self.shift - 3.5 : 3.5 - Self.shift)
                    .transition(.scale(scale: 0.4, anchor: .leading).combined(with: .opacity))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .animation(DockMotion.lift(reduceMotion: reduceMotion), value: active)
            .animation(DockMotion.lift(reduceMotion: reduceMotion), value: after)
    }
}

extension View {
    /// Pops the item a custom drag gesture is moving. Pair it with the gesture's own offset.
    func dockDragLift(_ isLifted: Bool, scale: CGFloat = 1.04) -> some View {
        modifier(DockDragLift(isLifted: isLifted, scale: scale))
    }

    /// Marks where a dragged row will land, before or after this one.
    func dockDropSlot(active: Bool, after: Bool = false) -> some View {
        modifier(DockDropSlot(active: active, after: after))
    }

    /// Chrome for a system drag image: room for the shadow so the image reads as lifted.
    func dockDragPreviewChrome() -> some View {
        shadow(color: .black.opacity(0.24), radius: 9, y: 5).dockPadding(14)
    }
}
