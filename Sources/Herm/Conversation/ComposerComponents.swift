import SwiftUI

struct ComposerControlLabel: View {
    @DockChromeTheme private var theme
    static let hitSize = DockControlMetrics.compactHeight + 4
    static let progressRingDiameter: CGFloat = 22

    let icon: Ph
    var isBusy = false
    var isRecording = false
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Group {
            if isBusy {
                DockLoadingIndicator(size: 12)
            } else {
                DockIcon(
                    icon, size: 14,
                    color: isRecording ? .dockDestructive : hovered && enabled ? .dockPrimaryText : .dockSecondaryText)
            }
        }
        .frame(width: DockControlMetrics.compactHeight, height: DockControlMetrics.compactHeight)
        .background(
            DockThemeShape.action(theme: theme)
                .dockControlFace(
                    isRecording
                        ? Color.dockDestructiveFill.opacity(0.14)
                        : hovered && enabled ? .dockSurface4 : .clear, outlined: !isRecording)
        )
        .frame(width: Self.hitSize, height: Self.hitSize)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
    }
}

struct ComposerSubmitLabel<Content: View>: View {
    @DockChromeTheme private var theme
    let isEnabled: Bool
    var isFullscreen = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        ZStack {
            (theme.presentation.composer != .floating
                ? AnyShape(DockThemeShape.action(theme: theme))
                : AnyShape(Circle()))
                .fill(isEnabled ? Color.dockAccent : Color.dockSurface6)
                .frame(width: isFullscreen ? 36 : 32, height: isFullscreen ? 36 : 32)
            content()
        }
    }
}

/// Keeps the model, readings and actions mounted while the toolbar reflows.
struct ComposerToolbarLayout: Layout {
    private let spacing = DockSpacing.control
    static let readingSpacing: CGFloat = 5

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrangement(width: proposal.width, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrangement(width: bounds.width, subviews: subviews).frames
        for (subview, frame) in zip(subviews, frames) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrangement(width proposedWidth: CGFloat?, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        guard subviews.count == 3 else { return (.zero, []) }
        let ideal = subviews.map { $0.sizeThatFits(.unspecified) }
        let readingsGap: CGFloat = ideal[1].width > 0 ? Self.readingSpacing : 0
        let fixedWidth = ideal[0].width + spacing + readingsGap + ideal[2].width
        let width = proposedWidth.flatMap { $0.isFinite ? $0 : nil } ?? (fixedWidth + ideal[1].width)
        // Collapse optional text before wrapping the model and actions onto separate rows.
        let readings = subviews[1].sizeThatFits(ProposedViewSize(width: max(0, width - fixedWidth), height: nil))
        let trailingWidth = readings.width + readingsGap + ideal[2].width
        let inlineWidth = fixedWidth + readings.width
        let leading = subviews[0].sizeThatFits(ProposedViewSize(width: min(width, ideal[0].width), height: nil))
        let actions = ideal[2]
        let trailingHeight = max(readings.height, actions.height)
        let actionsX = max(0, width - actions.width)
        let leadingY: CGFloat
        let readingsY: CGFloat
        let actionsY: CGFloat
        let readingsX: CGFloat
        if inlineWidth <= width {
            let rowHeight = max(leading.height, trailingHeight)
            leadingY = (rowHeight - leading.height) / 2
            readingsY = (rowHeight - readings.height) / 2
            actionsY = (rowHeight - actions.height) / 2
            readingsX = width - trailingWidth
        } else {
            leadingY = 0
            readingsX = 0
            let nextRow = leading.height + spacing
            if trailingWidth <= width {
                readingsY = nextRow + (trailingHeight - readings.height) / 2
                actionsY = nextRow + (trailingHeight - actions.height) / 2
            } else {
                readingsY = nextRow
                actionsY = nextRow + readings.height + readingsGap
            }
        }
        let frames = [
            CGRect(origin: CGPoint(x: 0, y: leadingY), size: leading),
            CGRect(origin: CGPoint(x: readingsX, y: readingsY), size: readings),
            CGRect(origin: CGPoint(x: actionsX, y: actionsY), size: actions),
        ]
        return (CGSize(width: width, height: frames.map(\.maxY).max() ?? 0), frames)
    }
}

struct ComposerInputSurface: ViewModifier {
    @DockChromeTheme private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isFocused: Bool
    var isRecording = false

    init(isFocused: Bool, isRecording: Bool = false) {
        self.isFocused = isFocused
        self.isRecording = isRecording
    }

    func body(content: Content) -> some View {
        content.background {
            let skin = theme.presentation
            let shape = DockThemeShape(cornerRadius: skin.composerRadius, role: .pane, geometry: theme.style.geometry)
            if skin.composer == .line {
                Rectangle()
                    .fill(
                        isRecording ? Color.dockDestructiveFill : isFocused ? Color.dockAccent : Color.dockPrimaryText
                    )
                    .frame(height: isFocused ? 2 : 1)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            } else {
                // Glass already draws its own rim, so only state strokes (focus, recording) go on top.
                let style = theme.style
                let isGlass = style.material == .glass
                let showsNeutralOutline = theme.style.outlineWidth > 0 && !isGlass
                let focusInk = Color.dockBorderStrong
                let activeWidth = max(theme.style.outlineWidth, isFocused && style.emphasizesOutlines ? 1.5 : 1)
                shape.dockInputFill()
                    .overlay {
                        if isRecording && !reduceMotion && theme.style.animates {
                            DockMotionTimeline { timeline in
                                shape.stroke(
                                    Color.dockDestructive.opacity(
                                        ComposerRecordingPulse.opacity(at: timeline.date, animates: true)),
                                    lineWidth: max(1, theme.style.outlineWidth))
                            }
                        } else {
                            shape.stroke(
                                isRecording
                                    ? Color.dockDestructive.opacity(
                                        ComposerRecordingPulse.opacity(at: .now, animates: false))
                                    : (isFocused ? focusInk : Color.dockBorder),
                                lineWidth: isFocused || isRecording ? activeWidth : theme.style.outlineWidth
                            )
                            .opacity(showsNeutralOutline || isFocused || isRecording ? 1 : 0)
                        }
                    }
                    .overlay {
                        if theme.style.finish == .machined {
                            shape.stroke(Color.dockBorderStrong, lineWidth: 1).padding(2)
                        } else if isFocused && theme.style.strongFocus {
                            shape.stroke(isRecording ? Color.dockDestructive : Color.dockPrimaryText, lineWidth: 3)
                                .padding(-2)
                        }
                    }
                    .dockStickerShadow(shape)
                    .dockFoldCrease()
                    .dockEmboss(shape)
                    .dockBevel(pressed: true)
                    .dockCardMarks()
                    .shadow(
                        color: Color.black.opacity(style.emphasizesOutlines ? 0.05 : 0.10), radius: skin.composerShadow,
                        y: skin.composerShadow == 0 ? 0 : 2)
            }
        }
    }
}

enum ComposerRecordingPulse {
    static func opacity(at date: Date, animates: Bool) -> Double {
        animates ? 0.28 + 0.37 * DockMotionSchedule.breath(date, period: 1.6) : 0.65
    }
}

/// Composer chrome shared by the main chat and group chats so both inputs sit
/// in the same spot with the same card, tray and column insets.
extension View {
    func composerToolbarInsets() -> some View {
        dockPadding(.horizontal, DockSpacing.tight)
            .dockPadding(.bottom, DockSpacing.micro)
    }

    /// The input card: its insets and themed surface.
    func composerCard(isFocused: Bool, isRecording: Bool = false) -> some View {
        dockPadding(.leading, 6)
            .dockPadding(.trailing, 8)
            .dockPadding(.top, 6)
            .dockPadding(.bottom, 6)
            .modifier(ComposerInputSurface(isFocused: isFocused, isRecording: isRecording))
    }

    /// The sunken tray that joins strips (plan, queue, quote, folder bar) to the card.
    func composerTray() -> some View {
        dockChrome { view, theme in
            view.background {
                if theme.presentation.composer != .line {
                    Color.clear.dockWell(
                        .sunken, radius: theme.presentation.composerRadius, role: .pane, stroke: .dockBorderLight)
                }
            }
        }
    }

    /// The composer's place in the conversation column.
    func composerColumn(_ metrics: ConversationWorkspaceMetrics) -> some View {
        dockPadding(.horizontal, metrics.composerInset)
            .dockPadding(.top, metrics.composerTopInset)
            .dockPadding(.bottom, metrics.composerBottomInset)
            .frame(maxWidth: metrics.composerMaxWidth)
            .frame(maxWidth: .infinity)
    }
}

/// Holds the folder bar's 32pt (28 + 2×2) when there is none, so the input sits
/// at the same height everywhere, e.g. across split columns and group chats.
struct ComposerFolderBarSlot: View {
    var body: some View {
        Color.clear.frame(height: 28).dockPadding(.vertical, 2).accessibilityHidden(true)
    }
}

/// Whether the composer holds the empty folder-bar slot. Split columns and group chats keep it
/// so inputs line up side by side; a lone pop-out window has nothing to line up with.
private struct ComposerReservesFolderBarKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var composerReservesFolderBar: Bool {
        get { self[ComposerReservesFolderBarKey.self] }
        set { self[ComposerReservesFolderBarKey.self] = newValue }
    }
}

struct ComposerFollowUpPlaceholder: View {
    @DockChromeTheme private var theme
    let placeholder: String
    let suggestion: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DockSpacing.tight) {
            Text(suggestion ?? placeholder)
                .dockFont(.conversation, weight: .regular, design: theme.style.fontDesign)
                .lineLimit(suggestion == nil ? nil : 1)
            if suggestion != nil {
                Text("Tab")
                    .dockFont(.metadata, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                    .dockPill(compact: true)
                    .fixedSize()
            }
        }
        .foregroundStyle(Color.dockSecondaryText)
        .dockPadding(.trailing, suggestion == nil ? 0 : 16)
        .accessibilityHidden(suggestion != nil)
    }
}

struct ComposerAttachmentRemoveButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        DockIconButton(icon: .x, label: label, hasBackground: false, size: 22, action: action)
    }
}

extension View {
    func composerAttachment() -> some View {
        dockPadding(.leading, DockSpacing.control)
            .dockPadding(.trailing, DockSpacing.micro)
            .dockPadding(.vertical, DockSpacing.micro)
            .dockWell()
    }
}
