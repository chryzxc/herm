import AppKit
import SwiftUI

/// Central presentation contract for Dock-owned interfaces. Feature views use
/// these semantic roles rather than introducing near-duplicate font sizes,
/// row heights, and compact control treatments.
enum DockTypography {
    enum Role {
        case pageTitle, sectionLabel, rowTitle, body, control, metadata, machineMetadata, compactStatus, metric,
            navigation, conversation, code
    }

    /// Compact point sizes. Window sizing is applied once by the caller's environment.
    nonisolated static func size(_ role: Role, scale: CGFloat = 1) -> CGFloat {
        let points: CGFloat =
            switch role {
            case .pageTitle: 16
            case .sectionLabel, .compactStatus: 10
            case .rowTitle, .body, .control: 12
            case .metadata, .machineMetadata: 11
            case .metric: 20
            case .navigation: 13
            case .conversation: 14
            case .code: 12.5
            }
        return DockWorkspaceScale.points(points, scale: scale)
    }

    nonisolated static func markdownHeadingSize(_ level: Int) -> CGFloat {
        switch level {
        case 1: 18
        case 2: size(.pageTitle)
        case 3: 14.5
        default: size(.conversation)
        }
    }

    static func font(
        _ role: Role, scale: CGFloat = 1, weight: Font.Weight? = nil, design overrideDesign: Font.Design? = nil
    ) -> Font {
        let defaultWeight: Font.Weight =
            switch role {
            case .pageTitle, .sectionLabel, .compactStatus: .semibold
            case .rowTitle, .control: .medium
            default: .regular
            }
        let design: Font.Design =
            switch role {
            case .sectionLabel, .machineMetadata, .compactStatus, .code: .monospaced
            case .metric: .rounded
            default: DockThemeStyle.current.fontDesign
            }
        let font = Font.system(
            size: size(role, scale: scale), weight: weight ?? defaultWeight, design: overrideDesign ?? design)
        return role == .metric ? font.monospacedDigit() : font
    }

    static var pageTitle: Font { font(.pageTitle) }
    static var sectionLabel: Font { font(.sectionLabel) }
    static var rowTitle: Font { font(.rowTitle) }
    static var body: Font { font(.body) }
    static var control: Font { font(.control) }
    static var metadata: Font { font(.metadata) }
    static var machineMetadata: Font { font(.machineMetadata) }
    static var compactStatus: Font { font(.compactStatus) }
    static var metric: Font { font(.metric) }
}
enum DockSpacing {
    static let micro: CGFloat = 4
    static let tight: CGFloat = 6
    static let control: CGFloat = 8
    static let inspectorInset: CGFloat = 16
    static let group: CGFloat = 12
    static let section: CGFloat = 16
    static let page: CGFloat = 20
}

/// Spacing for the sidebar's chat rows. The Recents session list and the Bots list both use
/// it, so a session, a bot and a group chat sit with the same insets and the same gaps.
enum DockSidebarListMetrics {
    /// Space between the list's edge and its rows.
    static let listInset: CGFloat = 6
    /// Extra lead for a gateway section's folders and rows, so they read as that gateway's contents.
    static let gatewayContentInset: CGFloat = 12
    /// Breathing room above and below each row's highlight; adjacent rows sit `2 × rowGap` apart.
    static let rowGap: CGFloat = 2
    /// The Recents `List` adds this above and below each row on top of `rowGap`.
    static let listRowInset: CGFloat = 1
    /// What separates two row highlights in the Recents list; the Bots list stacks rows by this.
    static let rowSpacing: CGFloat = 2 * (rowGap + listRowInset)
    /// Inside the highlight, above and below the content.
    static let rowVertical: CGFloat = 5
    /// Gap between a row's title line and its last-message preview.
    static let titleToPreview: CGFloat = 2
    /// Inset for rows with a leading bookmark or drop marker.
    static let rowLeading: CGFloat = 2
    static let rowLeadingWithAvatar: CGFloat = 6
    static let rowTrailing: CGFloat = 4
    /// Align session titles with the section heading and reserve two lines.
    static let sessionInset: CGFloat = 8
    static let sessionRowHeight: CGFloat = 52
    /// One footprint for every status mark (spinner, approval, question, failure, done,
    /// unread count), so states swap in place without one reading smaller than another.
    static let statusMark: CGFloat = 14
    /// Leading bookmark column in pinned messages.
    static let statusSlotWidth: CGFloat = 24
}

enum DockControlMetrics {
    static let compactHeight: CGFloat = 28
    static let standardHeight: CGFloat = 36
    static let hitTarget: CGFloat = 44
    static var cornerRadius: CGFloat { DockThemeStyle.current.controlRadius }
    static var paneRadius: CGFloat { DockThemeStyle.current.paneRadius }
    static let rowHeight: CGFloat = 44
    static let denseRowHeight: CGFloat = 36
}

// MARK: - Status vocabulary

/// The single status vocabulary shared by the office scene, its HUD, and the
/// notch. Hue communicates state only; every use pairs it with a text label.
enum DockStatusTone: CaseIterable, Hashable {
    case attention, working, review, queued, complete, inactive

    private var accent: DockAccentColor? {
        switch self {
        case .attention: .orange
        case .working: .blue
        case .review: .violet
        case .queued: .indigo
        case .complete: .green
        case .inactive: nil
        }
    }

    /// Office signage always has a dark backing, independent of the window theme.
    var signageColor: NSColor {
        accent?.signageColor ?? NSColor(white: 0.60, alpha: 1)
    }

    var nsColor: NSColor { NSColor(color) }
    var color: Color { color(in: DockThemeRuntime.current) }

    func color(in theme: DockThemeID) -> Color {
        let palette = DockThemePalette(theme: theme)
        return accent.map { palette.color($0) } ?? palette.metadataText
    }
    var pillTint: Color? { accent?.fill }
    var fill: Color { accent?.fill ?? .dockMetadataText }

    /// Live states breathe; attention breathes faster. Settled states hold still.
    var pulseDuration: Double? {
        switch self {
        case .attention: 0.7
        case .working: 1.1
        default: nil
        }
    }
}

/// Status dot with the office's soft glow. Pulsing is opt-in for rows that
/// represent live work and always stops under Reduce Motion.
struct DockStatusDot: View {
    let tone: DockStatusTone
    var size: CGFloat = 7
    var pulses = false
    /// Theme ink without the glow, for chrome that should read as plain UI.
    var muted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var fill: Color {
        guard muted else { return tone.fill }
        return tone == .attention ? .dockWarning : .dockSecondaryText
    }

    var body: some View {
        let glow = muted ? nil : tone.color.opacity(0.6)
        Group {
            if pulses, !reduceMotion, let duration = tone.pulseDuration {
                DockLayerMotion(kind: .breathe(period: duration * 2), color: fill, glow: glow)
            } else {
                Circle().fill(fill).shadow(color: glow ?? .clear, radius: 3)
            }
        }
        .frame(width: size, height: size)
        .animation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.18), value: tone)
        .accessibilityHidden(true)
    }
}

/// Capsule status label: symbol or dot in the tone hue, text in primary ink.
struct DockStatusPill: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tone: DockStatusTone
    let text: String
    var symbol: Ph?

    var body: some View {
        HStack(spacing: 6) {
            if let symbol {
                DockIcon(symbol).dockFont(size: 10, weight: .semibold)
                    .foregroundStyle(tone.color)
            } else {
                DockStatusDot(tone: tone, size: 6)
            }
            Text(text)
                .foregroundStyle(Color.dockPrimaryText)
                .lineLimit(1)
                .contentTransition(.opacity)
                .animation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.16), value: text)
        }
        .dockStatusPill(tint: tone.pillTint)
    }
}

/// Uppercase monospaced section label with an optional live count.
struct DockSectionLabel: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    var count: Int?

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .dockFont(.body, weight: .semibold)
                .foregroundStyle(Color.dockSectionText)
            if let count {
                Text("\(count)")
                    .dockFont(.metadata).monospacedDigit()
                    .fixedSize()
                    .contentTransition(.numericText())
                    .animation(DockMotion.animation(reduceMotion: reduceMotion), value: count)
                    .foregroundStyle(Color.dockMetadataText)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Indeterminate progress track drawn along the bottom of a live card. It
/// never implies a measured percentage and holds still under Reduce Motion.
struct DockShimmerTrack: View {
    let tone: DockStatusTone
    /// A plain theme-ink segment instead of the glowing tone gradient.
    var muted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Capsule().fill(Color.dockPrimaryText.opacity(0.08))
            .overlay {
                DockLayerMotion(
                    kind: .sweep(period: 1.6, fraction: 0.4, clamp: 0...80, solid: muted),
                    color: muted ? Color.dockSecondaryText.opacity(0.55) : tone.color, paused: reduceMotion)
            }
            .clipShape(Capsule())
            .frame(height: 2)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Click handler for a row or tile that cannot be a `Button` (it nests controls, drags, or
    /// carries a context menu). VoiceOver gets a button with the same default action.
    func dockTapAction(perform action: @escaping () -> Void) -> some View {
        onTapGesture(perform: action)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { action() }
    }
}

extension View {
    /// One raised surface for menus, navigators, tool palettes and overlay panels.
    func dockHUDPanel() -> some View {
        let shape = DockThemeShape(cornerRadius: DockControlMetrics.paneRadius + 2, role: .pane)
        return clipShape(shape).dockRaisedPanel(shape).transition(.opacity)
    }

    func dockRaisedPanel<S: Shape>(_ shape: S) -> some View {
        dockFloatingSurface(shape, tint: .dockSurface, stroke: .dockBorder)
            .dockFoldCrease()
            .shadow(color: .black.opacity(DockThemeStyle.current.material == .glass ? 0 : 0.18), radius: 10, y: 4)
    }

    /// Signage card: the SwiftUI counterpart of an office task bubble. A raised
    /// surface with a hairline border tinted by status; emphasized cards (the
    /// current session) and cards that need attention use a stronger border.
    func dockSignageCard(tone: DockStatusTone, emphasized: Bool = false, highlighted: Bool = false) -> some View {
        let strong = emphasized || tone == .attention
        let shape = DockThemeShape(cornerRadius: DockControlMetrics.paneRadius, role: .pane)
        return
            self
            .background(shape.fill(highlighted ? Color.dockSurface4 : Color.dockSurface))
            .overlay(
                shape.stroke(
                    tone.color.opacity(strong ? 0.9 : highlighted ? 0.6 : 0.35),
                    lineWidth: max(emphasized ? 1.5 : 1, DockLayout.outline))
            )
            .dockStickerShadow(shape)
            .dockFoldCrease()
    }
}

/// A navigation destination row: icon and label, a hover fill, and the
/// theme's selected fill with an accent bar and icon. Rows share one geometry
/// so the primary, Tools, and footer groups line up.
struct DockNavRow: View {
    let title: String
    let icon: Ph
    let isSelected: Bool
    var showsUpdateBadge = false
    /// Category ink for the icon (for example, a project's identity color). Inverted selection
    /// still wins so the icon stays readable on the solid fill.
    var iconTint: Color? = nil
    let style: DockThemePalette
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    var body: some View {
        let shape = DockThemeShape(theme: style.theme)
        let inverted = isSelected && style.theme.style.selection == .invert
        Button(action: action) {
            HStack(spacing: 10) {
                DockIcon(
                    icon, size: 15, weight: isSelected ? .fill : .regular,
                    color: inverted
                        ? style.background
                        : iconTint ?? (isSelected || isHovering ? style.primaryText : style.secondaryText)
                )
                .frame(width: 18)
                Text(title)
                    .dockFont(
                        size: 13, weight: isSelected ? .semibold : .regular, design: style.theme.style.fontDesign
                    )
                    .foregroundStyle(
                        inverted ? style.background : isSelected || isHovering ? style.primaryText : style.secondaryText
                    )
                    .lineLimit(1)
                Spacer(minLength: 0)
                if isSelected && style.theme.style.strongFocus {
                    DockIcon(.check, size: 14, color: style.background).accessibilityHidden(true)
                }
                if showsUpdateBadge {
                    Text("Update")
                        .foregroundStyle(inverted ? style.background : style.warning)
                        .dockPill(tint: style.warning, compact: true)
                        .accessibilityLabel("Update available")
                }
            }
            .dockPadding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .dockSelectionBackground(shape, active: isSelected, fill: style.selectedFill, theme: style.theme)
            .background(shape.fill(!isSelected && isHovering ? style.surface4.opacity(0.6) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .animation(reduceMotion ? nil : .dockFeedback(isHovering), value: isHovering)
        .animation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.18), value: isSelected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Icon-only destination for the narrow primary rail. The label lives in the
/// tooltip and accessibility name; selection uses the same fill as DockNavRow.
struct DockRailButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let icon: Ph
    let isSelected: Bool
    var showsUpdateBadge = false
    /// A font glyph drawn in place of `icon`, such as a Desktop plugin's own icon.
    var glyph: Text? = nil
    let style: DockThemePalette
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        let shape = DockThemeShape(theme: style.theme)
        let color =
            isSelected && style.theme.style.selection == .invert
            ? style.background : isSelected || isHovering ? style.primaryText : style.secondaryText
        Button(action: action) {
            Group {
                if let glyph {
                    glyph.foregroundStyle(color)
                } else {
                    DockIcon(icon, size: 17, weight: isSelected ? .fill : .regular, color: color)
                }
            }
            .frame(width: 38, height: 38)
            .dockSelectionBackground(shape, active: isSelected, fill: style.selectedFill, theme: style.theme)
            .background(shape.fill(!isSelected && isHovering ? style.surface4.opacity(0.6) : .clear))
            .overlay(alignment: .topTrailing) {
                if showsUpdateBadge {
                    Circle().fill(style.warning).frame(width: 7, height: 7).dockPadding(7)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .animation(reduceMotion ? nil : .dockFeedback(isHovering), value: isHovering)
        .animation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.18), value: isSelected)
        .help(title)
        .accessibilityLabel(showsUpdateBadge ? "\(title), update available" : title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Square icon action for sidebar headers: quiet until hovered; prominent
/// actions keep an accent tint so the primary action reads at a glance.
struct DockIconButton: View {
    let icon: Ph
    let label: String
    /// Hover text that explains the action; the short `label` stays the accessibility name.
    var help: String? = nil
    @DockChromeTheme private var theme
    var isProminent = false
    var isOn: Bool? = nil
    var isBusy = false
    /// Toolbars draw bare icons; the background belongs to icon buttons inside content.
    var hasBackground = true
    var size: CGFloat? = nil
    var style: DockThemePalette? = nil
    @Environment(\.dockInToolGroup) private var grouped
    let action: () -> Void

    var body: some View {
        let style = style ?? DockThemePalette(theme: theme)
        let selectedTool = grouped && (isOn == true || isProminent)
        Button(action: action) {
            DockIconButtonLabel(
                icon: icon, isProminent: isProminent || selectedTool, isBusy: isBusy,
                hasBackground: selectedTool || (!grouped && hasBackground), size: size, style: style
            )
        }
        .buttonStyle(.dockHover)
        .dockToggleIndicator(
            grouped ? nil : isOn, ink: isProminent && hasBackground ? style.onAccent : style.primaryText
        )
        .disabled(isBusy)
        .help(help ?? label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn == true ? .isSelected : [])
        .accessibilityValue(isOn.map { $0 ? "On" : "Off" } ?? "")
    }
}

/// The glyph, frame and fill of a `DockIconButton`, for triggers that cannot be a plain button
/// (links, menus) so every icon in a row looks identical.
struct DockIconButtonLabel: View {
    @Environment(\.dockWorkspaceScale) private var workspaceScale
    @Environment(\.isEnabled) private var enabled
    let icon: Ph
    var weight: DockIcon.Weight = .regular
    var isProminent = false
    var isBusy = false
    var hasBackground = true
    var size: CGFloat? = nil
    var style: DockThemePalette? = nil
    @DockChromeTheme private var theme
    @State private var isHovering = false
    @Environment(\.dockActionSize) private var actionSize
    @Environment(\.dockInToolGroup) private var grouped

    var body: some View {
        let size = self.size ?? actionSize.height
        let style = style ?? DockThemePalette(theme: theme)
        // A tool group draws bare icons; only a selected or prominent tool keeps its face.
        let hasBackground = hasBackground && (!grouped || isProminent)
        let shape = DockThemeShape.action(theme: style.theme)
        let hovered = enabled && isHovering
        let ink =
            isProminent && hasBackground
            ? style.onAccent : hovered || isProminent ? style.primaryText : style.secondaryText
        Group {
            if isBusy {
                DockLoadingIndicator().controlSize(.mini)
            } else {
                DockIcon(icon, size: size * 0.5, weight: weight, color: ink)
            }
        }
        .frame(
            width: DockWorkspaceScale.points(size, scale: workspaceScale),
            height: DockWorkspaceScale.points(size, scale: workspaceScale)
        )
        .background(
            shape.dockControlFace(
                !hasBackground
                    ? style.selectedFill.opacity(hovered ? 0.6 : 0)
                    : isProminent
                        ? style.accent.opacity(hovered ? 0.9 : 1)
                        : style.surface4.opacity(hovered ? 0.9 : 0.6),
                outlined: hasBackground && !isProminent)
        )
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
    }
}

/// A copy action with consistent, in-place success feedback. Both states stay
/// in the layout so changing from Copy to Copied never shifts nearby controls.
/// Callers can apply the button style that belongs to their surface.
struct DockCopyButton: View {
    enum Presentation {
        case icon
        case toolbarIcon
        case text
        case iconAndText
    }

    let label: String
    let accessibilityLabel: String
    var presentation: Presentation = .iconAndText
    var iconSize: CGFloat = 14
    var color: Color = .dockSecondaryText
    var confirmationColor: Color = .dockSuccess
    private let action: () -> Bool

    @Environment(\.dockWorkspaceScale) private var workspaceScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dockActionSize) private var actionSize
    @State private var didCopy = false
    @State private var resetTask: Task<Void, Never>?

    init(
        _ value: String,
        label: String = "Copy",
        accessibilityLabel: String,
        presentation: Presentation = .iconAndText,
        iconSize: CGFloat = 14,
        color: Color = .dockSecondaryText,
        confirmationColor: Color = .dockSuccess
    ) {
        self.label = label
        self.accessibilityLabel = accessibilityLabel
        self.presentation = presentation
        self.iconSize = iconSize
        self.color = color
        self.confirmationColor = confirmationColor
        self.action = {
            NSPasteboard.general.clearContents()
            return NSPasteboard.general.setString(value, forType: .string)
        }
    }

    init(
        label: String = "Copy",
        accessibilityLabel: String,
        presentation: Presentation = .iconAndText,
        iconSize: CGFloat = 14,
        color: Color = .dockSecondaryText,
        confirmationColor: Color = .dockSuccess,
        action: @escaping () -> Void
    ) {
        self.label = label
        self.accessibilityLabel = accessibilityLabel
        self.presentation = presentation
        self.iconSize = iconSize
        self.color = color
        self.confirmationColor = confirmationColor
        self.action = {
            let previous = NSPasteboard.general.changeCount
            action()
            return NSPasteboard.general.changeCount != previous && !(NSPasteboard.general.types ?? []).isEmpty
        }
    }

    var body: some View {
        Button(action: copy) {
            ZStack {
                buttonLabel(isConfirmation: false)
                    .opacity(didCopy ? 0 : 1)

                buttonLabel(isConfirmation: true)
                    .opacity(didCopy ? 1 : 0)
            }
            .contentShape(Rectangle())
        }
        .help(didCopy ? "Copied" : accessibilityLabel)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(didCopy ? "Copied" : "")
        .onDisappear {
            resetTask?.cancel()
            didCopy = false
        }
    }

    @ViewBuilder
    private func buttonLabel(isConfirmation: Bool) -> some View {
        let icon: Ph = isConfirmation ? .check : .copy
        let title = isConfirmation ? "Copied" : label
        let foreground = isConfirmation ? confirmationColor : color

        switch presentation {
        case .toolbarIcon:
            let size = DockWorkspaceScale.points(actionSize.height, scale: workspaceScale)
            confirmationAwareIcon(icon, isConfirmation: isConfirmation, color: foreground)
                .frame(width: size, height: size)
        case .icon:
            confirmationAwareIcon(icon, isConfirmation: isConfirmation, color: foreground)
        case .text:
            HStack(spacing: 5) {
                if isConfirmation { DockIcon(icon, size: iconSize, color: foreground) }
                Text(title)
            }
            .foregroundStyle(foreground)
        case .iconAndText:
            HStack(spacing: 6) {
                confirmationAwareIcon(icon, isConfirmation: isConfirmation, color: foreground)
                Text(title)
            }
            .foregroundStyle(foreground)
        }
    }

    @ViewBuilder
    private func confirmationAwareIcon(_ icon: Ph, isConfirmation: Bool, color: Color) -> some View {
        if isConfirmation {
            DockDrawOnIcon(icon: icon, size: iconSize, color: color, isDrawn: didCopy)
        } else {
            DockIcon(icon, size: iconSize, color: color)
        }
    }

    private func copy() {
        resetTask?.cancel()
        guard action() else { return setCopied(false) }
        setCopied(true)
        resetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            setCopied(false)
        }
    }

    private func setCopied(_ copied: Bool) {
        if !DockMotion.isEnabled(reduceMotion: reduceMotion) {
            didCopy = copied
        } else {
            withAnimation(.dockEase(duration: 0.18)) { didCopy = copied }
        }
    }
}

/// One header for every sidebar group: a quiet uppercase label, a count pill,
/// a rotating disclosure chevron when collapsible, and trailing actions.
struct DockSectionHeader<Actions: View>: View {
    let title: String
    var count: Int?
    var isExpanded: Binding<Bool>?
    let style: DockThemePalette
    @FocusState private var labelFocused: Bool
    var isContentHeader = false
    var titleRole: DockTypography.Role = .body
    /// A tinted lead icon marks a prominent, scannable group title.
    var icon: Ph? = nil
    var tint: Color = .dockAccent
    /// A muted lead icon and default-weight label: the icon, not a heavier weight,
    /// separates the group from the session rows under it.
    var isQuiet = false
    @ViewBuilder var actions: () -> Actions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @DockChromeTheme private var theme
    @State private var isHovering = false

    private func toggle() {
        guard isEnabled else { return }
        withAnimation(DockMotion.disclosure(reduceMotion: reduceMotion)) {
            isExpanded?.wrappedValue.toggle()
        }
    }

    var body: some View {
        HStack(spacing: 2) {
            if let isExpanded {
                // A tap gesture, not a Button: a Button swallows the mouse-down and blocks a drag on the header.
                label(isExpanded: isExpanded.wrappedValue)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: toggle)
                    // Keyboard focus only, like a native button: a click must not leave the focus underline behind.
                    .focusable(isEnabled, interactions: .activate)
                    .focusEffectDisabled()
                    .focused($labelFocused)
                    .onKeyPress(keys: [.space, .return]) { _ in
                        toggle()
                        return .handled
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction(.default, toggle)
                    .accessibilityLabel("\(isExpanded.wrappedValue ? "Collapse" : "Expand") \(title)")
            } else {
                label(isExpanded: nil)
            }
            actions().dockButtonSize(.inline)
        }
        .dockPadding(.leading, isContentHeader ? 0 : 8)
        .dockPadding(.trailing, isContentHeader ? 0 : 2)
        .frame(minHeight: 30)
        .onHover { isHovering = $0 }
    }

    /// Hermes Desktop sets sidebar group labels (PINNED, SESSIONS) as tracked caps.
    private var capsLabel: Bool { theme.style.flatShell && !isContentHeader && icon == nil }

    private var prominentTitle: Bool { !isQuiet && (isContentHeader || icon != nil || titleRole == .navigation) }

    private func label(isExpanded: Bool?) -> some View {
        HStack(spacing: 6) {
            if let icon {
                DockIcon(icon, size: 12, color: isQuiet ? style.metadataText : tint)
            }
            Text(title)
                .dockFont(titleRole, weight: prominentTitle ? .semibold : .medium)
                .underline(labelFocused && !isHovering)
                .textCase(capsLabel ? .uppercase : nil)
                .tracking(capsLabel ? 1 : 0)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
                .foregroundStyle(
                    prominentTitle
                        ? style.primaryText
                        : (isQuiet || (isHovering && isExpanded != nil) ? style.secondaryText : style.metadataText))
            if let count {
                Text(count > 99 ? "99+" : "\(count)")
                    .monospacedDigit()
                    .foregroundStyle(style.secondaryText)
                    .dockPill(tint: icon == nil || isQuiet ? nil : tint, compact: true)
                    .fixedSize()
            }
            if let isExpanded {
                DockIcon(.caretRight, size: 10, color: style.metadataText)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .opacity(isHovering || !isExpanded ? 1 : 0.5)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
        .contentShape(Rectangle())
    }
}

extension DockSectionHeader where Actions == EmptyView {
    init(
        title: String, count: Int? = nil, isExpanded: Binding<Bool>? = nil, style: DockThemePalette,
        isContentHeader: Bool = false, titleRole: DockTypography.Role = .body, icon: Ph? = nil,
        tint: Color = .dockAccent, isQuiet: Bool = false
    ) {
        self.init(
            title: title, count: count, isExpanded: isExpanded, style: style, isContentHeader: isContentHeader,
            titleRole: titleRole, icon: icon, tint: tint, isQuiet: isQuiet
        ) { EmptyView() }
    }
}

/// The one clock behind every decorative animation. Ticks land on shared
/// 30fps instants, so any number of animated views cost one window render per
/// tick: separate `.animation` timelines each kept their own phase, and
/// `repeatForever` ran at the display's full 120Hz, so a working turn rendered
/// the whole window several times per frame. Occluded windows drop to 1Hz.
struct DockMotionSchedule: TimelineSchedule {
    /// Ticks per second. A rate that divides 30 lands on a subset of the 30fps
    /// instants, so slower clocks share those renders instead of adding their own.
    var rate = 30
    var paused = false

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        if paused { return AnyIterator([startDate].makeIterator()) }
        let rate = Double(mode == .lowFrequency ? 1 : rate)
        // Whole ticks divided by the rate: correctly rounded, so every view and
        // every dividing rate computes bit-identical instants.
        var tick = (startDate.timeIntervalSinceReferenceDate * rate).rounded(.down)
        let metric = "motionTick@\(Int(rate))Hz"
        return AnyIterator {
            defer { tick += 1 }
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    // Profiling only: publication-free seconds that still drop frames
                    // are often these ticks re-rendering the window.
                    HermPerformanceRecorder.mark(metric)
                    tick = Self.tick(
                        tick, rate: rate, now: Date().timeIntervalSinceReferenceDate,
                        heldFor: DockMotionBudgetMonitor.shared.budget.hold)
                }
            }
            return Date(timeIntervalSinceReferenceDate: tick / rate)
        }
    }

    /// An occluded clock rechecks on the same tick grid as the visible clocks.
    static func tick(_ tick: Double, rate: Double, now: TimeInterval, heldFor hold: TimeInterval) -> Double {
        guard hold > 0 else { return tick }
        return max(tick, ((now + hold) * rate).rounded(.up))
    }

    /// 0...1 progress through a loop of `period` seconds.
    static func loop(_ date: Date, period: Double) -> Double {
        date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
    }

    /// 0...1...0, eased, over `period` seconds: an autoreversing easeInOut.
    static func breath(_ date: Date, period: Double) -> Double {
        (1 - cos(2 * .pi * loop(date, period: period))) / 2
    }
}

extension TimelineSchedule where Self == DockMotionSchedule {
    static func dockMotion(rate: Int = 30, paused: Bool = false) -> DockMotionSchedule {
        DockMotionSchedule(rate: rate, paused: paused)
    }
}
