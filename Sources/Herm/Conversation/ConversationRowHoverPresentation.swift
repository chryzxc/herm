import Combine
import Observation
import SwiftUI

/// Kept in row state for identity, but observed only by decorative leaves.
@MainActor @Observable
final class ConversationRowHoverPresentation {
    var isHovering = false
}

struct ConversationRowHoverTimestamp: View {
    let text: String
    let hover: ConversationRowHoverPresentation
    var alwaysVisible = false
    #if DEBUG
        @Environment(\.conversationRowEvaluation) private var evaluation
    #endif

    var body: some View {
        let opacity: Double = hover.isHovering || alwaysVisible ? 1 : 0
        #if DEBUG
            let _ = evaluation?("timestamp", opacity)
        #endif
        Text(text).opacity(opacity)
    }
}

struct ConversationRowHoverBackground: View {
    let hover: ConversationRowHoverPresentation
    let isExpanded: Bool
    #if DEBUG
        @Environment(\.conversationRowEvaluation) private var evaluation
    #endif

    var body: some View {
        let opacity = hover.isHovering || isExpanded ? 0.05 : 0
        #if DEBUG
            let _ = evaluation?("background", opacity)
        #endif
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.dockPrimaryText.opacity(opacity))
    }
}

#if DEBUG
    /// Hosted tests record production evaluations without global mutable hooks.
    private struct ConversationRowEvaluationKey: EnvironmentKey {
        static let defaultValue: (@MainActor @Sendable (String, Double) -> Void)? = nil
    }

    extension EnvironmentValues {
        var conversationRowEvaluation: (@MainActor @Sendable (String, Double) -> Void)? {
            get { self[ConversationRowEvaluationKey.self] }
            set { self[ConversationRowEvaluationKey.self] = newValue }
        }
    }
#endif

/// The metadata and action line under a message, shared by user and assistant rows so their
/// order and gaps stay in one place. `anchor` is the side the bubble hugs: always-shown actions
/// sit there, status next to them, and hover-only metadata at the outer edge, so its hidden slot
/// never opens a gap between visible items.
struct ConversationMessageFooter<HoverOnly: View, Status: View, Actions: View>: View {
    enum Anchor { case leading, trailing }

    let anchor: Anchor
    @ViewBuilder let hoverOnly: () -> HoverOnly
    @ViewBuilder let status: () -> Status
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 0) {
            switch anchor {
            case .trailing:
                HStack(spacing: ConversationMessageFooterMetrics.itemSpacing) {
                    hoverOnly()
                    status()
                }
                actions()
            case .leading:
                actions()
                HStack(spacing: ConversationMessageFooterMetrics.itemSpacing) {
                    status()
                    hoverOnly()
                }
            }
        }
    }
}

enum ConversationMessageFooterMetrics {
    /// Gap between footer metadata items. Action buttons sit flush beside them: their 24pt
    /// boxes already inset a 12pt glyph by this much, so every visible gap reads the same.
    static let itemSpacing: CGFloat = 6
    static let actionWidth: CGFloat = 24
    static let disabledOpacity = 0.42
}

/// The transcript suspends hit testing during a user scroll. Only footers first
/// mounted then can skip building buttons, help and menus. Keep existing controls
/// alive across later gestures so focus and copy feedback survive.
/// Activate visible footers at rest and others as they enter the viewport, so
/// stopping never has to build a whole window of offscreen controls.
struct ConversationHistoryActions<Content: View>: View {
    let scroll: ConversationScrollController?
    let content: (Bool) -> Content
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @State private var deferred: Bool
    @State private var visible = false

    init(scroll: ConversationScrollController?, @ViewBuilder content: @escaping (Bool) -> Content) {
        self.scroll = scroll
        self.content = content
        _deferred = State(initialValue: scroll?.isUserScrolling == true)
    }

    var body: some View {
        if deferred, let scroll, !voiceOver, !switchControl, NSApp?.isFullKeyboardAccessEnabled != true {
            HStack(spacing: 0) { content(true) }
                .accessibilityHidden(true)
                .onGeometryChange(for: Bool.self) { proxy in
                    guard let viewport = proxy.bounds(of: .scrollView) else { return true }
                    return viewport.intersects(CGRect(origin: .zero, size: proxy.size))
                } action: { inViewport in
                    visible = inViewport
                    if inViewport && !scroll.isUserScrolling { deferred = false }
                }
                .onReceive(scroll.userScrollPhase.receive(on: DispatchQueue.main)) { scrolling in
                    if !scrolling && visible && !scroll.isUserScrolling { deferred = false }
                }
        } else {
            content(false)
        }
    }
}

/// Keep the entire footer slot clickable while only highlighting the hovered glyph.
struct MessageActionButtonStyle: ButtonStyle {
    var width: CGFloat = ConversationMessageFooterMetrics.actionWidth
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = DockThemeShape(cornerRadius: DockLayout.controlRadius - 2)
        configuration.label
            .frame(width: width, height: DockControlMetrics.compactHeight)
            .contentShape(Rectangle())
            .background {
                shape.fill(
                    configuration.isPressed
                        ? Color.dockSurface6
                        : enabled && (hovered || focused) ? Color.dockSurface4 : .clear
                ).padding(.vertical, 3)
            }
            .opacity(enabled ? 1 : ConversationMessageFooterMetrics.disabledOpacity)
            .onHover { hovered = $0 }
    }
}
