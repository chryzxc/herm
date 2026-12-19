import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension DockPopover {
    func chatScroll(
        _ conversation: DockModel, trailingContentInset: CGFloat, centersWelcome: Bool, active: Bool,
        onOpenMarkdown: ((URL) -> OpenURLAction.Result)?
    ) -> some View {
        ConversationTranscriptView(
            model: conversation, controlCenter: controlCenter, botMode: botMode,
            messageActionState: messageActionState, voiceOutput: voiceOutput,
            conversationMetrics: conversationMetrics,
            conversationHermFaceID: botMode.orbHermFaceID(
                profileID: conversation.activeBotProfileID ?? conversation.sessionProfileID),
            isShowingMessageSearch: active ? $isShowingMessageSearch : .constant(false),
            pinnedMessageJumpID: active ? $pinnedMessageJumpID : .constant(nil),
            selectedChatImage: $selectedChatImage, trailingContentInset: trailingContentInset,
            latestJumpRequest: sessionRailReplyRequest, handlesLatestJumpRequest: active,
            // The welcome layer in ConversationComposerLayout animates the empty-chat orb.
            animatesEmptyState: !centersWelcome
        ).equatable()
            .environment(\.sessionPreviewWorkspace, WorkspaceIdentity.session(conversation))
            .environment(
                \.markdownOpenURL,
                OpenURLAction { onOpenMarkdown?($0) ?? openMarkdownURL($0, in: conversation) })
    }
    func reasoningBlock(_ reasoning: ReasoningState) -> some View {
        DisclosureGroup(
            isExpanded: Binding(get: { model.isShowingReasoning }, set: { model.isShowingReasoning = $0 })
        ) {
            Text(reasoning.text.isEmpty ? "…" : reasoning.text)
                .dockFont(.body)
                .textSelection(.enabled)
                .foregroundStyle(Color.dockSecondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .dockPadding(.vertical, 4)
        } label: {
            HStack(spacing: 5) {
                DockIcon(.brain)
                    .dockFont(.body)
                Text("Reasoning")
                    .dockFont(.body, weight: .medium)
                if !reasoning.isComplete {
                    DockLoadingIndicator()
                        .controlSize(.small)
                        .scaleEffect(0.6)
                }
            }
            .foregroundStyle(Color.dockSecondaryText)
        }
        .disclosureGroupStyle(DockDisclosureGroupStyle())
        .dockPadding(.horizontal, 10)
        .dockPadding(.vertical, 6)
        .dockWell()
    }

    func quickPromptChip(_ quickPrompt: QuickPrompt) -> some View {
        let requiredCapability = quickPrompt.requiredCapability
        let isAvailable = requiredCapability.map(controlCenter.capabilityAvailable) ?? true
        return Button(quickPrompt.label) {
            selectQuickPrompt(quickPrompt)
        }
        .buttonStyle(.dockCompact)
        .dockFont(.body, weight: .medium)
        .foregroundStyle(isAvailable ? Color.dockSecondaryText : Color.dockMetadataText)
        .dockPadding(.horizontal, 9)
        .frame(minHeight: 26)
        .fixedSize(horizontal: true, vertical: false)
        .background(Capsule().fill(Color.dockSurface4).stroke(Color.dockBorderLight, lineWidth: 0.5))
        .disabled(!isAvailable)
        .help(isAvailable ? quickPrompt.label : unavailableCapabilityDetail(requiredCapability))
    }

    var quickPromptOverflowMenu: some View {
        DockMenu {
            ForEach(QuickPrompt.allCases.dropFirst(2)) { quickPrompt in
                Button(quickPrompt.label, icon: .chatText) {
                    selectQuickPrompt(quickPrompt)
                }
                .disabled(quickPrompt.requiredCapability.map(controlCenter.capabilityAvailable) == false)
            }
        } label: {
            DockIconLabel("More", icon: .dotsThree)
                .dockFont(.body, weight: .medium)
                .foregroundStyle(Color.dockSecondaryText)
                .dockPadding(.horizontal, 9)
                .frame(minHeight: 26)
                .background(Capsule().fill(Color.dockSurface4).stroke(Color.dockBorderLight, lineWidth: 0.5))
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    func selectQuickPrompt(_ quickPrompt: QuickPrompt) {
        model.draft = quickPrompt.prompt
        model.requestComposerFocus()
    }

    func unavailableCapabilityDetail(_ id: String?) -> String {
        guard let id, let capability = controlCenter.capabilities.first(where: { $0.id == id }) else {
            return "This Hermes capability is unavailable. Open Settings and refresh capabilities."
        }
        return capability.recovery ?? capability.detail
    }
}
