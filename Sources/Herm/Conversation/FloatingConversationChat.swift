import SwiftUI

/// The open chat while the session inspector fills the workspace: a pill at the bottom
/// right that expands into a compact transcript and composer for the same conversation.
struct FloatingConversationChat: View {
    /// Not observed: only the title and sending state are read, through their publishers.
    let model: DockModel
    let controlCenter: ControlCenterModel
    let botMode: BotModeModel
    let onRestore: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var speech = SpeechInput()
    @StateObject private var voice = VoiceOutput()
    @StateObject private var actions = ConversationMessageActionState()
    @State private var expanded = false
    @State private var searching = false
    @State private var jumpID: UUID?
    @State private var image: ChatImagePreview?
    @State private var sessionTitle: String?
    @State private var isSending = false
    private let metrics = ConversationWorkspaceMetrics.resolve(isFullscreen: false, usesContextChatInsets: true)
    private var style: DockThemePalette { DockThemePalette(theme: DockThemeRuntime.current) }
    private var title: String {
        let title = sessionTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? "Chat" : title
    }

    var body: some View {
        VStack(spacing: 0) {
            if expanded {
                HStack(spacing: 8) {
                    DockIcon(.chatCircleText, size: 16, color: .dockSecondaryText)
                    Text(title).dockFont(.body, weight: .semibold).lineLimit(1)
                    Spacer(minLength: 0)
                    DockIconButton(
                        icon: .arrowsIn, label: "Restore chat", help: "Return to the chat beside the workspace",
                        size: 28, style: style, action: onRestore)
                    DockIconButton(icon: .caretDown, label: "Minimize chat", size: 28, style: style) {
                        expanded = false
                    }
                }
                .dockPadding(.horizontal, 14).dockPadding(.vertical, 10)
                Color.dockBorderLight.frame(height: DockLayout.hairline)
                ConversationTranscriptView(
                    model: model, controlCenter: controlCenter, botMode: botMode, messageActionState: actions,
                    voiceOutput: voice, conversationMetrics: metrics, conversationHermFaceID: nil,
                    isShowingMessageSearch: $searching, pinnedMessageJumpID: $jumpID, selectedChatImage: $image
                )
                .equatable()
                .environment(\.chatTabHost, .none)
                .frame(height: 360)
                ChatComposerView(
                    model: model, composer: model.composer, speechInput: speech, botMode: botMode,
                    onStop: { model.stop() }, metrics: metrics)
            } else {
                Button {
                    expanded = true
                    model.requestComposerFocus()
                } label: {
                    HStack(spacing: 8) {
                        DockIcon(.chatCircleText, size: 14, color: .dockSecondaryText)
                        Text(title).dockFont(.body, weight: .semibold).lineLimit(1)
                        DockIcon(.caretUp, size: 12, color: .dockSecondaryText)
                    }
                }
                .buttonStyle(.dockSecondary)
                .accessibilityLabel("Show chat")
                .help("Show the chat over the workspace")
            }
        }
        .frame(width: expanded ? 440 : nil)
        .frame(maxWidth: expanded ? 440 : 260)
        // The collapsed pill is a secondary button with its own capsule; only the card gets a frame.
        .background {
            if expanded {
                DockThemeShape(cornerRadius: DockLayout.paneRadius).dockSurfaceFill(Color.dockCanvas)
            }
        }
        .clipShape(DockThemeShape(cornerRadius: DockLayout.paneRadius))
        .overlay {
            if expanded {
                DockThemeShape(cornerRadius: DockLayout.paneRadius).stroke(
                    Color.dockBorder, lineWidth: DockLayout.hairline)
            }
        }
        .shadow(color: Color.dockPrimaryText.opacity(0.08), radius: 16, y: 4)
        .animation(reduceMotion ? nil : .dockEase(duration: 0.2), value: expanded)
        // A resubscription replays the current value, so open only when a send starts.
        .onReceive(model.$isSending.removeDuplicates()) { isSending = $0 }
        .onChange(of: isSending) { was, sending in if sending && !was { expanded = true } }
        .onReceive(model.$currentSessionTitle.removeDuplicates()) { sessionTitle = $0 }
        .dockSheet(item: $image) { ChatImagePreviewModal(image: $0.image) }
    }
}
