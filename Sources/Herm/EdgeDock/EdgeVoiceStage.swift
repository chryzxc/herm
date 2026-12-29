import AppKit
import SwiftUI

/// Where a live voice conversation shows outside the Talk tab: the voice widget at the
/// top of the screen, whichever edge the dock lives on, unless a Talk tab already shows it.
enum EdgeVoiceStagePlacement: Equatable {
    case hidden
    /// The fixed-look widget at the top of the screen: it grows out of the camera
    /// notch and hangs below the menu bar on a screen without one.
    case island

    static func resolve(voiceActive: Bool, talkTabShowing: Bool) -> Self {
        voiceActive && !talkTabShowing ? .island : .hidden
    }
}

/// Drives the widget's grow-in and melt-away, so hiding can animate before the panel leaves.
@MainActor
private final class EdgeVoiceIslandPresence: ObservableObject {
    @Published var shown = false
    /// The camera housing the widget grows out of; zero on a screen without one.
    @Published var housing = CGSize.zero
}

/// The floating voice widget: dark glass like the notch, whatever Herm's skin, and
/// always at the top of the screen whichever edge the dock lives on. On a Mac with a
/// camera housing it grows straight out of the notch; elsewhere it hangs below the menu bar.
@MainActor
final class EdgeVoiceIsland {
    private let model: DockModel
    private let presence = EdgeVoiceIslandPresence()
    private(set) var panel: NSPanel?
    private let sizer = EdgeVoicePanelSizer(width: EdgeVoiceIsland.width)
    private let preview: EdgeVoicePreviewPanel
    var previewPanel: NSPanel? { preview.panel }
    private var attached = false
    private var wantsWidget = false
    /// The widget body's real height, so the preview floats just below it, not below the panel's headroom.
    private var bodyHeight: CGFloat = 0
    /// The widget's width; its light stays inside the body, so the panel needs no margin.
    static let width: CGFloat = 580
    init(model: DockModel) {
        self.model = model
        preview = EdgeVoicePreviewPanel(model: model)
    }

    func show(_ visible: Bool, attachedTo attachment: EdgeVoicePreviewPlacement? = nil) {
        let wasShowingWidget = wantsWidget
        attached = visible && attachment != nil
        wantsWidget = visible && !attached
        guard wantsWidget else {
            if attached || wasShowingWidget { hideWidget(immediately: attached) }
            preview.show(at: visible ? attachment : nil, includesClarification: false)
            return
        }
        let panel =
            self.panel
            ?? makeEdgeVoicePanel(
                EdgeVoiceIslandView(model: model, mic: model.voiceMic, presence: presence) { [weak self] size in
                    guard let self else { return }
                    self.bodyHeight = size.height
                    self.sizer.fit(size) { [weak self] in self?.place() }
                    self.placePreview()
                })
        self.panel = panel
        place()
        placePreview()
        guard !presence.shown else { return }
        panel.orderFrontRegardless()
        // Next pass, so the folded state renders first and the widget springs open from it.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.wantsWidget else { return }
            self.presence.shown = true
        }
    }

    func moveAttachedPreview(to placement: EdgeVoicePreviewPlacement) {
        if attached { preview.show(at: placement, includesClarification: false) }
    }

    private func hideWidget(immediately: Bool) {
        let wasShown = presence.shown
        if wasShown { presence.shown = false }
        if immediately {
            panel?.orderOut(nil)
        } else if wasShown {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self, !self.wantsWidget else { return }
                self.panel?.orderOut(nil)
            }
        } else {
            panel?.orderOut(nil)
        }
    }

    private var top: CGFloat? {
        guard let screen = NSScreen.screens.first else { return nil }
        let housing = EdgeNotchMetrics.hasCameraHousing(screen) ? EdgeNotchMetrics.notchSize(for: screen) : .zero
        if presence.housing != housing { presence.housing = housing }
        // Flush with the screen top around a notch; below the menu bar elsewhere.
        return housing.height > 0 ? screen.frame.maxY : screen.visibleFrame.maxY - 8
    }

    private func place() {
        guard let panel, let top, let screen = NSScreen.screens.first else { return }
        panel.setFrame(sizer.frame(midX: screen.frame.midX, top: top), display: true)
    }

    /// Hangs the preview below the widget's visible body. Empty, it leaves the screen.
    private func placePreview() {
        guard wantsWidget, bodyHeight > 0, let top, let screen = NSScreen.screens.first else { return }
        let widget = NSRect(
            x: screen.frame.midX - Self.width / 2, y: top - bodyHeight, width: Self.width, height: bodyHeight)
        preview.show(
            at: EdgeVoicePreviewPlacement(widget: widget, side: .top, visibleFrame: screen.visibleFrame),
            includesClarification: true)
    }

    /// The panel height for a content height: rounded up so small changes never resize the window.
    static func paddedHeight(_ content: CGFloat) -> CGFloat { (content / 40).rounded(.up) * 40 }

}

@MainActor
private func makeEdgeVoicePanel(_ root: some View) -> NSPanel {
    let panel = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    // One above the dock's own panel, which shares the notch when it sits on the top edge.
    panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    panel.isReleasedWhenClosed = false
    panel.appearance = DockThemeStore.notchAppearance
    panel.contentView = EdgeVoiceHostingView(rootView: root)
    panel.contentView?.layoutSubtreeIfNeeded()
    return panel
}

@MainActor
private final class EdgeVoicePreviewPresence: ObservableObject {
    struct Card: Equatable {
        let size: CGSize
        let includesClarification: Bool
    }

    @Published var card: Card?
}

/// One result panel per voice model, reused when the widget moves between the notch and the desktop.
@MainActor
private final class EdgeVoicePreviewPanel {
    private let model: DockModel
    private let presence = EdgeVoicePreviewPresence()
    private let sizer = EdgeVoicePanelSizer(width: EdgeVoicePreviewPlacement.preferredWidth)
    private var placement: EdgeVoicePreviewPlacement?
    private(set) var panel: NSPanel?

    init(model: DockModel) { self.model = model }

    func show(at placement: EdgeVoicePreviewPlacement?, includesClarification: Bool) {
        guard let placement, placement.contentSize.width > 40, placement.contentSize.height > 40 else {
            guard presence.card != nil else { return }
            presence.card = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self, self.presence.card == nil else { return }
                self.panel?.orderOut(nil)
            }
            return
        }
        self.placement = placement
        if panel == nil {
            panel = makeEdgeVoicePanel(
                EdgeVoicePreviewView(model: model, presence: presence) { [weak self] size in
                    guard let self else { return }
                    self.sizer.fit(size, delay: 0.6) { [weak self] in self?.place() }
                })
        }
        let card = EdgeVoicePreviewPresence.Card(
            size: placement.contentSize, includesClarification: includesClarification)
        if card != presence.card { presence.card = card }
        place()
    }

    private func place() {
        guard let panel, let placement else { return }
        guard sizer.height > 0 else {
            panel.orderOut(nil)
            return
        }
        guard presence.card != nil else { return }
        let frame = placement.frame(height: sizer.height)
        if panel.frame.size != frame.size {
            panel.setFrame(frame, display: true)
        } else if panel.frame.origin != frame.origin {
            panel.setFrameOrigin(frame.origin)
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
}

/// The widget's panel never becomes key, so without this every click is swallowed as
/// the window's activating "first mouse" and End voice, Mute and the orb never fire.
private final class EdgeVoiceHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Window size for a springing SwiftUI body. A window resize is expensive and a spring
/// passes through many sizes, so growth jumps once to room for the whole spring and
/// shrinking waits until it settles; the body animates inside the panel meanwhile.
@MainActor
private final class EdgeVoicePanelSizer {
    let width: CGFloat
    private(set) var height: CGFloat = 0
    private var shrink: DispatchWorkItem?

    init(width: CGFloat) { self.width = width }

    func fit(_ content: CGSize, delay: TimeInterval = 0.45, apply: @escaping () -> Void) {
        shrink?.cancel()
        let target = content.height < 1 ? 0 : EdgeVoiceIsland.paddedHeight(content.height)
        if target > height {
            height = EdgeVoiceIsland.paddedHeight(content.height + 160)
            apply()
        }
        // Always trim back once the body settles; growth alone leaves the spring's headroom.
        if target < height {
            let work = DispatchWorkItem { [weak self] in
                self?.height = target
                apply()
            }
            shrink = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    func frame(midX: CGFloat, top: CGFloat) -> NSRect {
        NSRect(x: midX - width / 2, y: top - max(height, 1), width: width, height: max(height, 1)).integral
    }
}

private struct EdgeVoiceIslandView: View {
    /// Passed through only; the widget below observes the voice stage itself.
    let model: DockModel
    @ObservedObject var mic: MicLevelMeter
    @ObservedObject var presence: EdgeVoiceIslandPresence
    let onSize: (CGSize) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shown = presence.shown
        let housing = presence.housing
        let onNotch = housing.height > 0
        // Around a notch the body is the notch itself: flat to the screen edge with concave shoulders.
        let shape = onNotch ? AnyShape(EdgeNotchShape(side: .top)) : AnyShape(RoundedRectangle(cornerRadius: 28))
        let folded = CGSize(width: onNotch ? housing.width / EdgeVoiceIsland.width : 0.3, height: 0.12)
        EdgeVoiceWidget(model: model, mic: mic, bots: model.botMode, shown: shown)
            .dockPadding(.top, housing.height)
            .dockPadding(.horizontal, onNotch ? EdgeVoiceWidget.shoulder : 0)
            .frame(width: EdgeVoiceIsland.width)
            .fixedSize(horizontal: false, vertical: true)
            .background { EdgeVoiceGlass(shape: shape, housing: housing.height) }
            .clipShape(shape)
            .onGeometryChange(for: CGSize.self) {
                $0.size
            } action: {
                onSize($0)
            }
            // The one authored moment: folded to the camera housing, it springs open out of the notch.
            .scaleEffect(
                x: shown || reduceMotion ? 1 : folded.width, y: shown || reduceMotion ? 1 : folded.height,
                anchor: .top
            )
            .opacity(shown || !reduceMotion ? 1 : 0)
            .animation(
                reduceMotion
                    ? .easeOut(duration: 0.15)
                    : shown
                        ? .spring(response: 0.5, dampingFraction: 0.78) : .spring(response: 0.28, dampingFraction: 1),
                value: shown
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .dockThemedRoot(surface: .cameraNotch).dockPreferredTextSize()
    }
}

/// The reply's visual (charts, tables, previews; never its prose, which is spoken and
/// captioned) as its own floating glass panel below the notch widget. It drops out of the
/// widget like a bead of liquid, reshapes as the visual changes, and draws back up when done.
private struct EdgeVoicePreviewView: View {
    let model: DockModel
    /// Redraws on voice changes only; the body still reads the model.
    @ObservedObject private var stage: VoiceStageState
    @ObservedObject var presence: EdgeVoicePreviewPresence
    let onSize: (CGSize) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(model: DockModel, presence: EdgeVoicePreviewPresence, onSize: @escaping (CGSize) -> Void) {
        self.model = model
        _stage = ObservedObject(wrappedValue: model.voiceStage)
        self.presence = presence
        self.onSize = onSize
    }

    var body: some View {
        let card = presence.card
        let question = stage.snapshot.clarificationPreview
        let clarification = card?.includesClarification == true ? question : nil
        let visual =
            card != nil && question == nil && model.voicePreview(on: .floating) == .visual
            ? model.voiceGenerativeReply : nil
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        VStack(spacing: 0) {
            if let card, clarification != nil || visual != nil {
                Group {
                    if let clarification {
                        VoiceClarificationChoices(preview: clarification)
                    } else if let visual {
                        VoiceGenerativeCard(
                            model: model, message: visual, maxWidth: card.size.width - 40, floating: false,
                            maxHeight: card.size.height - 40)
                    }
                }
                .dockPadding(20)
                .frame(width: card.size.width)
                .fixedSize(horizontal: false, vertical: true)
                .background { EdgeVoiceGlass(shape: AnyShape(shape), housing: 0) }
                .clipShape(shape)
                .transition(drop)
            }
        }
        .onGeometryChange(for: CGSize.self) {
            $0.size
        } action: {
            onSize($0)
        }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : EdgeVoiceWidget.liquid, value: visual?.id)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : EdgeVoiceWidget.liquid, value: clarification?.key)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .dockThemedRoot(surface: .cameraNotch).dockPreferredTextSize()
    }

    /// Out of the widget above: squeezed and lifted toward it, then springing to full size.
    private var drop: AnyTransition {
        reduceMotion
            ? .opacity
            : .scale(scale: 0.4, anchor: .top).combined(with: .offset(y: -36)).combined(with: .opacity)
    }
}

/// One material for the embedded stage and floating panels. Only the camera band is black.
struct EdgeVoiceGlass: View {
    let shape: AnyShape
    let housing: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @DockChromeTheme private var theme

    var body: some View {
        let tint = DockThemePalette(theme: theme).opaqueBackground
        ZStack(alignment: .top) {
            if reduceTransparency {
                tint
            } else {
                if #available(macOS 26.0, *) {
                    NativeLiquidGlassBackground()
                } else {
                    NativePopoverBackground(material: .hudWindow)
                }
                tint.opacity(theme == .island ? 0.72 : 0.5)
            }
            if housing > 0 {
                VStack(spacing: 0) {
                    Rectangle().fill(.black).frame(height: housing)
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 28)
                }
            }
        }
        .overlay {
            shape.stroke(
                LinearGradient(
                    colors: [Color.dockGlassHighlight, .clear, Color.dockGlassHighlight.opacity(0.7)],
                    startPoint: .bottomLeading, endPoint: .topTrailing),
                lineWidth: DockLayout.hairline
            )
        }
        .clipShape(shape)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The voice widget's content: a living orb beside one quiet status and one large line,
/// a caption, and a band of light along the bottom. The reply's visual
/// floats in its own panel below. The notch can minimize the widget during a call.
struct EdgeVoiceWidget: View {
    let model: DockModel
    /// Redraws on voice changes only; the body still reads the model.
    @ObservedObject private var stage: VoiceStageState
    @ObservedObject var mic: MicLevelMeter
    @ObservedObject var bots: BotModeModel
    let shown: Bool
    /// Embedded clarification choices stay with the question. Reply visuals always float separately.
    var inNotch = false
    let onMinimize: (() -> Void)?
    @State private var heldCue: (generation: Int, text: String)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        model: DockModel, mic: MicLevelMeter, bots: BotModeModel, shown: Bool, inNotch: Bool = false,
        onMinimize: (() -> Void)? = nil
    ) {
        self.model = model
        _stage = ObservedObject(wrappedValue: model.voiceStage)
        self.mic = mic
        self.bots = bots
        self.shown = shown
        self.inNotch = inNotch
        self.onMinimize = onMinimize
    }

    /// Shell and preview changes settle with a little give so the glass reads as liquid.
    static let liquid = Animation.spring(response: 0.5, dampingFraction: 0.74)
    /// The notch shape's concave top corners; content stays inside them.
    static let shoulder: CGFloat = 18

    var body: some View {
        let stage = VoiceStagePresentation(model: model)
        VStack(alignment: .leading, spacing: 14) {
            header(stage)
            if inNotch, let clarification = self.stage.snapshot.clarificationPreview {
                VoiceClarificationChoices(preview: clarification)
                    .transition(unfold)
            }
        }
        .dockPadding(.horizontal, 16)
        .dockPadding(.top, 10)
        .dockPadding(.bottom, 12)
        // Content arrives just after the body opens and leaves before it folds.
        // Opacity and a short lift only: a blur over the whole content costs frames on the open.
        .opacity(shown ? 1 : 0)
        .offset(y: shown || reduceMotion ? 0 : -6)
        .animation(shown ? .easeOut(duration: 0.28).delay(0.1) : .easeIn(duration: 0.1), value: shown)
        .animation(reduceMotion ? .easeOut(duration: 0.15) : Self.liquid, value: self.stage.screenContext)
        .onChange(of: model.voiceSpokenCaption, initial: true) { _, cue in
            guard model.voiceState == .speaking, let cue else { return }
            heldCue = (model.voicePlaybackGeneration, cue)
        }
        .onChange(of: model.voiceState) { _, state in
            if state != .speaking { heldCue = nil }
        }
    }

    private var handoff: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .scale(scale: 0.4).combined(with: .opacity),
                removal: .scale(scale: 1.4).combined(with: .opacity))
    }

    private var unfold: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.94, anchor: .top).combined(with: .opacity)
    }

    private func header(_ stage: VoiceStagePresentation) -> some View {
        let pendingPrompt: String? =
            if stage.hasApproval { model.voicePromptSpeech } else if stage.hasQuestion {
                model.clarificationQuestion
            } else if stage.hasValuePrompt { "Open the conversation to enter the requested information securely." } else
            { nil }
        let said = pendingPrompt ?? model.messages.last(where: { $0.role == .user })?.text
        let heldSpeech = heldCue?.generation == model.voicePlaybackGeneration ? heldCue?.text : nil
        let quietLine =
            model.isNotchVoiceConversation && !model.isVoiceMicMuted && model.voiceState == .listening
            ? model.voiceSpokenCaption : nil
        let line =
            stage.widgetCaption(
                heard: mic.transcript, said: said, caption: model.voiceSpokenCaption, heldSpeech: heldSpeech)
            ?? (quietLine ?? pendingPrompt).map { VoiceWidgetCaption($0) }
        let bot = model.voiceBot
        let needsCapture = stage.orbMode == .listening || stage.wakesByVoice
        let preparingSpeech = needsCapture && mic.isPreparingSpeech
        let waitingForCapture = needsCapture && (mic.isStarting || mic.isPreparingSpeech)
        let status =
            if preparingSpeech {
                "Preparing speech recognition…"
            } else if waitingForCapture {
                "Starting microphone…"
            } else if stage.orbMode == .thinking, model.status == .working, !model.activeToolCalls.isEmpty {
                "Using tools"
            } else if stage.orbMode == .transcribing {
                "Processing speech"
            } else {
                stage.widgetStatus
            }
        let failure =
            model.voiceState == .paused && !model.isVoiceMicMuted
            ? (model.isNotchVoiceConversation ? model.voiceSpokenCaption : nil)
                ?? model.messages.last.flatMap { $0.isError ? $0.text : nil } : nil
        // An uploaded avatar shows as itself; a saved Herm face is drawn live instead.
        let avatar = bot.flatMap { bot in
            bots.avatarImages[bot.id].flatMap { BotAvatarView.showsHermFace($0, id: bot.id) ? nil : (bot, $0) }
        }
        let error = mic.errorMessage
        let caption = waitingForCapture || error != nil || failure != nil ? nil : line
        let showSignal =
            shown && error == nil && failure == nil && !waitingForCapture
            && !model.isVoiceMicMuted && stage.orbMode != .idle
        return VStack(spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    _ = model.voiceOrbTapped()
                } label: {
                    EdgeVoiceWidgetOrb(
                        level: mic.reading, mode: stage.orbMode, tint: stage.statusTint,
                        faceID: bot?.id ?? model.defaults.string(forKey: DockModel.voiceBotFaceKey),
                        avatar: avatar, active: shown
                    )
                    .frame(width: EdgeVoiceWidgetOrb.side, height: EdgeVoiceWidgetOrb.side)
                    // A Bot switch mid-call swaps the face: the old one spins away, the new one lands.
                    .id(bot?.id)
                    .transition(handoff)
                    .contentShape(Circle())
                }
                .buttonStyle(.dockHover)
                .animation(reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.72), value: bot?.id)
                .help(stage.orbHelp)
                .accessibilityLabel("Talk to Herm. " + stage.orbHelp)
                .frame(width: controlWidth, alignment: .leading)
                VStack(spacing: 4) {
                    Text("Talk to Herm").dockFont(.metadata)
                    Text(error == nil ? status : "Voice input unavailable")
                        .dockFont(
                            size: caption == nil && error == nil && status.count < 15 ? 18 : 13, weight: .semibold
                        )
                        .foregroundStyle(error != nil ? Color.dockWarning : Color.dockPrimaryText)
                        .lineLimit(2)
                        .contentTransition(.opacity)

                    if showSignal {
                        EdgeVoiceSignal(level: mic.reading, mode: stage.orbMode, tint: stage.statusTint)
                            .transition(.opacity)
                    }
                    EdgeVoiceHelperFaces(agents: model.activeSubagents.filter(\.isRunning))
                }
                .frame(maxWidth: .infinity)
                controls
            }
            if let problem = error ?? failure {
                Text(problem)
                    .dockFont(.body)
                    .foregroundStyle(Color.dockSecondaryText)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try again") {
                    if error != nil {
                        mic.stop()
                        model.syncVoiceCapture()
                    } else {
                        model.resumeVoiceListening(force: true)
                    }
                }
                .buttonStyle(.dockLink)
            } else if let caption {
                captionView(caption)
            }
            if let seen = self.stage.screenContext {
                VoiceScreenChip(context: seen).transition(unfold)
            }
        }
        .multilineTextAlignment(.center)
        .animation(DockMotion.animation(reduceMotion: reduceMotion), value: status)
        .animation(DockMotion.animation(reduceMotion: reduceMotion), value: error)
    }

    private func captionView(_ caption: VoiceWidgetCaption) -> some View {
        let handoff: AnyTransition =
            reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .opacity.combined(with: .offset(y: 4)),
                removal: .opacity.combined(with: .offset(y: -3)))
        return ZStack(alignment: .top) {
            Text(caption.text)
                .dockFont(size: 18, weight: .medium)
                .foregroundStyle(Color.dockPrimaryText)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .id(caption.handoff)
                .transition(handoff)
        }
        .clipped()
        .animation(reduceMotion ? .easeOut(duration: 0.14) : .dockEase(duration: 0.23), value: caption.handoff)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(caption.text))
    }

    private static let actionSide: CGFloat = 32
    private static let actionGap: CGFloat = 4

    /// Equal side columns keep the signal centered even without Minimize.
    private var controlWidth: CGFloat {
        let count: CGFloat = onMinimize == nil ? 2 : 3
        return count * Self.actionSide + (count - 1) * Self.actionGap
    }

    private var controls: some View {
        HStack(spacing: Self.actionGap) {
            voiceAction(
                model.isVoiceMicMuted ? .microphoneSlash : .microphone,
                label: model.isVoiceMicMuted ? "Unmute mic" : "Mute mic",
                action: model.toggleVoiceMicMuted)
            if let onMinimize {
                voiceAction(.minus, label: "Minimize voice", action: onMinimize)
            }
            voiceAction(.phoneDisconnect, label: "End voice", destructive: true, action: model.stopVoiceConversation)
        }
        .fixedSize()
    }

    private func voiceAction(
        _ icon: Ph, label: String, destructive: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            DockIcon(icon, size: 16, color: destructive ? .dockDestructive : .dockPrimaryText)
                .frame(width: Self.actionSide, height: Self.actionSide)
                .dockWell(.raised, radius: Self.actionSide / 2)
                .clipShape(Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.dockHover)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// A small living light: three soft colors drifting inside a sphere, breathing with
/// your voice, racing while the agent thinks, settling while it waits.
struct EdgeVoiceWidgetOrb: View {
    static let side: CGFloat = 56
    @ObservedObject var level: VoiceMeterReading
    let mode: VoiceOrbMode
    let tint: Color
    /// The bot you're talking to, or the last one voice used while the roster loads. Nil only
    /// before voice has ever resolved a bot; the light stands alone then.
    var faceID: String?
    /// The bot's uploaded picture, when it has one instead of a drawn face.
    var avatar: (bot: BotSummary, data: Data)?
    /// False while the widget is folded away, so nothing keeps animating off screen.
    var active = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let avatar {
            BotAvatarView(
                bot: avatar.bot, imageData: avatar.data, size: 44, animated: active,
                mood: VoiceOrbView.faceMood(for: mode)
            )
            .clipShape(Circle())
            .frame(width: Self.side, height: Self.side)
            .allowsHitTesting(false)
        } else if let faceID {
            face(faceID)
        } else {
            sphere
        }
    }

    /// The bot's own face on a faint disc, its mood following the conversation and
    /// leaning in a little as you speak.
    private func face(_ id: String) -> some View {
        let loud = mode == .idle ? 0 : min(1, Double(level.level) * 1.6)
        return ZStack {
            Circle().fill(Color.white.opacity(mode == .idle ? 0.06 : 0.1))
            BotFaceMark(
                id: id, size: 38, animated: !reduceMotion && active, busy: mode != .idle,
                mood: VoiceOrbView.faceMood(for: mode), theme: .glass)
        }
        .scaleEffect(reduceMotion ? 1 : 1 + 0.08 * loud)
        .animation(.smooth(duration: 0.15), value: loud)
        .frame(width: Self.side, height: Self.side)
        .allowsHitTesting(false)
    }

    private var sphere: some View {
        DockMotionTimeline(paused: reduceMotion || mode == .idle || !active) { context in
            let time = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            let turn = time * (mode == .thinking ? 260 : 70)
            let loud = mode == .idle ? 0 : min(1, Double(level.level) * 1.6)
            ZStack {
                // Colored light turning inside the sphere.
                Circle().fill(
                    AngularGradient(
                        colors: [
                            DockAccentColor.cyan.fill, DockAccentColor.violet.fill, tint, DockAccentColor.cyan.fill,
                        ],
                        center: .center, angle: .degrees(turn)))
                // A soft core that brightens as you speak.
                Circle().fill(
                    RadialGradient(
                        colors: [Color.white.opacity(0.35 + 0.4 * loud), .clear], center: .center, startRadius: 0,
                        endRadius: 22))
                // Shade toward the rim so it reads as a sphere, not a disc.
                Circle().fill(
                    RadialGradient(
                        colors: [.clear, Color.black.opacity(0.45)], center: UnitPoint(x: 0.4, y: 0.35),
                        startRadius: 12, endRadius: 32))
            }
            .frame(width: 50, height: 50)
            .scaleEffect(0.9 + 0.14 * loud)
            .opacity(mode == .idle ? 0.5 : 1)
            .animation(.smooth(duration: 0.12), value: loud)
            .frame(width: Self.side, height: Self.side)
        }
        .allowsHitTesting(false)
    }
}

/// Only this small canvas and the orb observe audio levels. Listening follows
/// the microphone. Other modes show call activity, never a simulated input level.
private struct EdgeVoiceSignal: View {
    @ObservedObject var level: VoiceMeterReading
    let mode: VoiceOrbMode
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let moving = DockMotion.isEnabled(reduceMotion: reduceMotion)
        DockMotionTimeline(rate: 20, paused: !moving) { context in
            let time = moving ? context.date.timeIntervalSinceReferenceDate : 0
            let input = moving ? min(1, max(0, Double(level.level) * 1.6)) : 0
            Canvas { graphics, size in
                let count = max(2, Int(size.width / 5))
                for index in 0..<count {
                    let x = Double(index) / Double(count - 1)
                    let envelope = sin(.pi * x)
                    let wave = abs(sin(15 * x - time * 5) * cos(8 * x + time * 3))
                    let strength: Double
                    switch mode {
                    case .listening: strength = input * envelope * (0.3 + 0.7 * wave)
                    case .speaking: strength = envelope * (0.25 + 0.75 * wave)
                    case .thinking, .transcribing:
                        let distance = x - (0.5 - 0.45 * cos(time * 3))
                        strength = exp(-60 * distance * distance) * 0.75
                    case .idle: strength = 0
                    }
                    let height = 3 + 13 * strength
                    let bar = CGRect(x: Double(index) * 5, y: (size.height - height) / 2, width: 3, height: height)
                    graphics.fill(
                        Path(roundedRect: bar, cornerRadius: 1.5),
                        with: .color(tint.opacity(0.4 + 0.6 * min(1, envelope * 0.5 + strength))))
                }
            }
        }
        .frame(maxWidth: 180, maxHeight: 16)
        .frame(height: 16)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// Helper bots Hermes has running for this turn, as small still faces beside the status.
struct EdgeVoiceHelperFaces: View {
    let agents: [HermesSubagent]

    var body: some View {
        if !agents.isEmpty {
            HStack(spacing: 2) {
                ForEach(agents.prefix(4)) { agent in
                    BotFaceMark(id: agent.name ?? agent.id, size: 13, theme: .glass, source: .profile(agent.profileID))
                        .frame(width: 18, height: 18)
                        .help(agent.latestActivity ?? agent.goal)
                }
                if agents.count > 4 {
                    Text("+\(agents.count - 4)")
                        .dockFont(size: 11, weight: .medium)
                        .foregroundStyle(Color.dockSecondaryText)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(agents.count) helper\(agents.count == 1 ? "" : "s") working")
            .transition(.opacity)
        }
    }
}
