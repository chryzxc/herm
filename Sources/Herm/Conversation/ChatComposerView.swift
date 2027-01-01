import AppKit
import Combine
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

/// The chat composer, isolated from DockPopover so draft keystrokes re-render
/// only this view. The draft lives in ComposerText; DockPopover does not
/// observe it and keeps its conversation/sidebar render tree stable while
/// typing.
struct ChatComposerView: View {
    let model: DockModel
    @ObservedObject var composer: ComposerText
    @ObservedObject private var networkPath = HermNetworkPath.shared
    let speechInput: SpeechInput
    let botMode: BotModeModel
    var onStop: () -> Void
    var requiredContext: ChatContext? = nil
    var isFullscreen = false
    var metrics: ConversationWorkspaceMetrics = .resolve(isFullscreen: false)
    /// Nil hides the quota chip (previews and snapshots).
    var controlCenter: ControlCenterModel? = nil
    var openWorkflows: (() -> Void)?
    var openQuota: () -> Void = {}
    /// Set on a new chat with no session yet, to choose the project it starts in.
    var projectPicker: NewChatProjectPicker? = nil
    /// The session's folder and branch, shown in the tray under the input.
    var worktreeBar: WorktreePicker? = nil
    var returnApprovalID: UUID? = nil
    var generateFollowUp: (ComposerFollowUp.Context) async -> String? = OnDeviceAssist.suggestFollowUp

    @State private var composerHeight: CGFloat = ComposerLayout.minHeight
    @State private var presentationRevision = 0
    @State private var followUp: ComposerFollowUp?
    @State private var isComposerFirstResponder = false
    @AppStorage(ComposerTypingSettings.followUpSuggestionsKey) private var followUpSuggestionsEnabled = true
    @State private var contextCaret = 0
    @State private var convertedPaste: ComposerPasteRecovery?
    @State private var inspectingContext: ChatContext?
    @State private var contextPreviewOwner: String?
    @State private var showingSavedPrompts = false
    @State private var promptLink: LocalPromptLink?
    @State private var showingConversationContext = false
    @State private var lostTurnConfirmation: LostTurnConfirmation?
    @State private var refreshingConversation: SessionComposerDraft.Key?
    @State private var historyMonitor: Any?
    @State private var comparingImages = false
    @State private var showingAttachmentPopover = false
    @State private var showingFilePicker = false
    @State private var attachmentPicker: AttachmentPopoverFilePicker = .files
    /// Separate from voice mode's `speechInput`: dictation only fills the draft.
    @StateObject private var dictation = SpeechInput(isDictation: true)
    @State private var finishedDictation = ComposerDictation()
    @State private var activeRules = ""
    @State private var dictionaryOpen = false
    @AppStorage("herm.dictation.pause") private var pauseSeconds = 0
    @State private var liveDictation = ComposerDictation()
    @StateObject private var completions = ComposerCompletionController()
    @FocusState private var isComposerFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.composerReservesFolderBar) private var reservesFolderBar
    @Environment(\.dockHostVisible) private var hostVisible
    @Environment(\.chatContextRouter) private var chatRouter

    private struct LostTurnConfirmation: Equatable {
        let owner: SessionComposerDraft.Key
        let turn: HermesLostTurn
    }

    var body: some View {
        let _ = presentationRevision
        let _ = HermPerformanceRecorder.countBody("ChatComposerView")
        let request = followUpRequest
        let suggestion = followUp?.request == request ? followUp : nil
        composerContent(suggestion: suggestion)
            .onChange(of: model.composerDraftKey) { _, _ in
                lostTurnConfirmation = nil
                convertedPaste = nil
                promptLink = nil
            }
            .onReceive(model.composerPresentationChanges) { _ in presentationRevision &+= 1 }
            .onReceive(model.$messages) { messages in
                // @Published emits before the model stores the new transcript.
                if model.sessionTranscriptPreview == nil, canSuggestFollowUp,
                    ComposerFollowUp.context(in: messages) != ComposerFollowUp.context(in: model.messages)
                {
                    presentationRevision &+= 1
                }
            }
            .task(id: request) {
                guard let request, followUp?.request != request else { return }
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, followUpRequest == request,
                    let text = await generateFollowUp(request.context), !Task.isCancelled, followUpRequest == request,
                    model.followUpHistory.shouldOffer(text, for: request)
                else { return }
                followUp = ComposerFollowUp(request: request, text: text)
            }
            .onChange(of: followUpSuggestionsEnabled) { _, enabled in
                if !enabled { followUp = nil }
            }
            .onReceive(speechInput.$isRecording.removeDuplicates().dropFirst()) { _ in presentationRevision &+= 1 }
            .onReceive(speechInput.$errorMessage.removeDuplicates().dropFirst()) { _ in presentationRevision &+= 1 }
            .onReceive(botMode.$avatarImages.dropFirst()) { _ in
                if completions.isPresented { presentationRevision &+= 1 }
            }
            // A single importer owns presentation; stacked importers can shadow one another.
            .fileImporter(
                isPresented: $showingFilePicker,
                allowedContentTypes: attachmentPicker.allowedContentTypes,
                allowsMultipleSelection: attachmentPicker.allowsMultipleSelection
            ) { result in
                if case .success(let urls) = result {
                    if attachmentPicker == .folder {
                        if let url = urls.first {
                            composer.text = AttachmentPopoverPresentation.insertingPath(url, into: composer.text)
                            isComposerFocused = true
                        }
                    } else {
                        stageAttachmentFiles(urls)
                    }
                } else if case .failure(let error) = result,
                    let message = AttachmentPopoverPresentation.importerErrorMessage(error)
                {
                    model.reportAttachmentError(message)
                }
            }
            .onChange(of: model.composerFocusRequest) { _, _ in
                isComposerFocused = true
            }
            .onChange(of: dictation.isRecording) { _, isRecording in
                if !isRecording {
                    updateDictation()
                    finishedDictation = liveDictation
                    liveDictation = ComposerDictation()
                }
            }
            .onChange(of: dictation.transcript) { _, _ in
                updateDictation()
            }
            .onChange(of: model.sessionID) { _, _ in
                finishedDictation = ComposerDictation()
                dictionaryOpen = false
                comparingImages = false
                liveDictation = ComposerDictation()
                dictation.reset()
            }
            .onDisappear {
                liveDictation = ComposerDictation()
                dictation.reset()
            }
            .onChange(of: model.attachedContexts) { previous, _ in
                model.moveContextsToTray(previous: previous)
            }
            .onChange(of: model.composerIsEmptyForRecovery) { _, isEmpty in
                if isEmpty { model.restorePendingSendIfPossible(for: model.composerDraftKey) }
            }
            .dockSheet(item: $inspectingContext) { context in
                ComposerContextPreview(context: context) { text in
                    guard contextPreviewOwner == WorkspaceIdentity.session(model),
                        model.attachedContexts.contains(where: { $0.id == context.id })
                    else { return }
                    if let token = context.inlineToken, model.draft.contains(token) {
                        model.draft = model.draft.replacingOccurrences(of: token, with: text)
                    } else {
                        model.stageDraft(text)
                    }
                    model.attachedContexts.removeAll { $0.id == context.id }
                }
            }
            .dockSheet(isPresented: $showingSavedPrompts) { SavedPromptLibrary(model: model) }
            .dockPopover(item: $promptLink) { LocalPromptPreview(model: model, link: $0) }
            .dockSheet(isPresented: $showingConversationContext) { ConversationContextPicker(model: model) }
            .onAppear {
                DebugLog.write("composer: appeared")
                model.moveContextsToTray()
                completions.configure(
                    model: model, botMode: botMode,
                    text: { composer.text },
                    apply: { text, caret in
                        composer.pendingCaret = caret
                        composer.text = text
                        isComposerFocused = true
                    },
                    onOpenChanged: { composer.isCompletionOpen = $0 },
                    peerBotSources: {
                        guard requiredContext == nil else { return [] }
                        return GatewayWorkspaces.shared.peerBotSources(excluding: model.gatewaySettings.id)
                    },
                    onBotSelected: { mention in
                        composer.selectBot(mention.bot, range: mention.range, peerGateway: mention.peerGateway)
                    }
                )
                if historyMonitor == nil {
                    let dockModel = model
                    let composerText = composer
                    historyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                        let editingModifiers: NSEvent.ModifierFlags = [.shift, .command, .option, .control]
                        if Self.isQueueEditShortcut(event), dockModel.isComposerEditing,
                            composerText.atQueueEditBoundary,
                            event.window?.firstResponder === composerText.inputView,
                            let last = dockModel.currentSessionQueuedPrompts.last
                        {
                            dockModel.editQueuedPrompt(last.id)
                            return nil
                        }
                        // History navigation must not swallow Up/Down in other text fields.
                        if event.modifierFlags.intersection(editingModifiers).isEmpty,
                            dockModel.isComposerEditing,
                            let firstResponder = event.window?.firstResponder as? NSTextView
                        {
                            let direction: Int?
                            switch event.keyCode {
                            case 126: direction = -1  // Up arrow
                            case 125: direction = 1  // Down arrow
                            default: direction = nil
                            }
                            if let direction,
                                firstResponder.isEditable,
                                MainActor.assumeIsolated({ () -> Bool in
                                    guard !composerText.isCompletionOpen else { return false }
                                    // In a draft, arrows move the caret first; history only
                                    // takes over once the caret can't move further that way.
                                    if !composerText.isBrowsingHistory, !firstResponder.string.isEmpty {
                                        let before = firstResponder.selectedRange()
                                        if direction < 0 {
                                            firstResponder.moveUp(nil)
                                        } else {
                                            firstResponder.moveDown(nil)
                                        }
                                        if firstResponder.selectedRange() != before { return true }
                                    }
                                    return dockModel.navigateComposerHistory(direction: direction)
                                })
                            {
                                return nil
                            }
                        }

                        return event
                    }
                }
            }
            .onChange(of: composer.text) { _, text in
                // Sends and session switches clear the draft programmatically.
                if text.isEmpty { completions.close() }
                if liveDictation.owner != nil, !liveDictation.owns(text) {
                    liveDictation = ComposerDictation()
                    dictation.stop()
                }
            }
            .onDisappear {
                completions.close()
                isComposerFirstResponder = false
                if let historyMonitor {
                    NSEvent.removeMonitor(historyMonitor)
                    self.historyMonitor = nil
                }
            }
    }

    private var canSuggestFollowUp: Bool {
        let hasSavedHistory = model.sessionTranscriptPreview != nil || model.isShowingReadOnlyStoredTranscript
        // Session attachment can report working or offline while a saved exchange is already visible.
        let canReadSavedHistory =
            hasSavedHistory && !model.sessionActionsReady && model.streamingMessageID == nil
            && model.status.attentionStatus == nil
        let canReadLiveHistory = model.sessionActionsReady && !model.isRestoringSession && model.status == .idle
        return followUpSuggestionsEnabled && hostVisible && composer.text.isEmpty
            && model.composerIsEmptyForRecovery
            && model.sessionID != nil && (canReadSavedHistory || canReadLiveHistory)
            && returnApprovalID == nil && model.currentAttention(in: model.sessionAttention) == nil
            && !model.isSending && model.currentSessionQueuedPrompts.isEmpty
            && !completions.isPresented && !dictation.isRecording && !speechInput.isRecording
    }

    private var followUpRequest: ComposerFollowUp.Request? {
        guard canSuggestFollowUp, let context = ComposerFollowUp.context(in: model.displayedTranscriptMessages)
        else { return nil }
        return .init(owner: .session(model.composerDraftKey), context: context)
    }

    private func composerContent(suggestion: ComposerFollowUp?) -> some View {
        // Evaluate submission capabilities based on draft text, images, and steering state
        let draftIsEmpty = !ComposerLayout.hasSendableText(composer.text)
        let hasAttachments =
            !model.pendingImages.isEmpty || !model.pendingPDFURLs.isEmpty || !model.attachedContexts.isEmpty
        let hasComposerContent = !draftIsEmpty || hasAttachments
        let isStopping = model.interruptState == .requesting
        let isPaused = model.conversationQueue?.lostTurn != nil
        let isResponding =
            isStopping
            || (!isPaused && (model.status == .working || model.isSending))
        let canResumeLostTurn =
            model.sessionID != nil && !model.isRestoringSession && !isStopping
            && !model.isResolvingLostTurn
        // Mid-turn input redirects the turn, or queues when it can't (attachments, approvals).
        let isSteeringTurn = model.isSending && model.sessionID != nil
        let queuedPrompts = model.currentSessionQueuedPrompts
        let queuesAttachments =
            isSteeringTurn
            && (!model.pendingImages.isEmpty || !model.pendingPDFURLs.isEmpty
                || !model.attachedContexts.isEmpty || model.replyQuote != nil || requiredContext != nil)
        let submitLabel = composerSubmitLabel(
            hasContent: hasComposerContent, queuesAttachments: queuesAttachments, isSteering: isSteeringTurn)
        // An idle composer with a queue left by a stopped turn sends the next one.
        let canSubmit =
            !isPaused && !model.isGatewayNetworkOffline
            && (model.secondaryGatewaySettings == nil || model.isHermesConnected)
            && (hasComposerContent || (!model.isSending && !queuedPrompts.isEmpty))
        let showStop = isResponding && !hasComposerContent && !speechInput.isRecording
        let stopLabel = isStopping ? "Stopping Herm response…" : "Stop Herm response"
        let submitDisabled =
            isStopping || model.isSubmittingPeerBot || model.isRestoringSession || !model.sessionActionsReady
            || model.isUpdatingSessionModel
            || (!speechInput.isRecording
                && (!canSubmit || model.isUpdatingSessionFast || (!isSteeringTurn && model.isSending)))
        // Keep stop reachable while a steer draft is typed or Hermes waits on a
        // clarification; the submit button already shows stop when the draft is empty.
        let showsInterruptControl =
            (isResponding || (!isPaused && model.status == .needsClarification))
            && !speechInput.isRecording
            && !showStop
        // Leave room for TextEditor's native top and bottom insets.
        let minimumComposerHeight = ComposerLayout.minHeight
        let effectiveComposerHeight = max(
            minimumComposerHeight, composer.text.isEmpty ? ComposerLayout.minHeight : composerHeight)
        // One visual gutter shared by the native editor and placeholder. Do
        // not counteract TextEditor's internal padding with nested offsets:
        // those offsets made the caret look detached from the input edge.
        let textContentInset: CGFloat = 16
        let textTopPadding: CGFloat = 4

        return VStack(spacing: 6) {
            Group {
                if let trigger = completions.trigger, completions.isPresented {
                    ComposerCompletionPopover(
                        trigger: trigger,
                        items: completions.result.items,
                        selectedIndex: completions.index,
                        isLoading: completions.isLoading,
                        avatarImages: botMode.avatarImages,
                        notice: mentionRelayNotice(trigger),
                        onSelect: { completions.accept($0) }
                    )
                    .transition(DockMotion.reveal(from: .bottom, reduceMotion: reduceMotion))
                }
            }
            .animation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.16), value: completions.isPresented)

            // One tray joins the plan, queue and folder bar to the input. With
            // none of them showing, the input covers it completely.
            VStack(spacing: 0) {
                newChatBar
                DesktopActions(model: model)
                ComposerSessionControlView(model: model)
                PinnedWorkStrip(model: model)
                ConversationBranchReturn(model: model)
                if let controlCenter {
                    if let openWorkflows {
                        let scope = ChatWorkflows.scope(model, controlCenter)
                        ChatWorkflowStrip(
                            state: composer.workflows, control: controlCenter, scope: scope, open: openWorkflows
                        )
                        .id(scope)
                    }
                    RunningProcessesStrip(control: controlCenter, model: model, isTurnActive: isResponding)
                }

                if !queuedPrompts.isEmpty {
                    QueuedPromptList(model: model, prompts: queuedPrompts)
                        .dockPadding(.horizontal, 12)
                        .dockPadding(.vertical, 8)
                        .transition(DockMotion.composerTray(reduceMotion: reduceMotion))
                }

                pausedChatTray(canRecover: canResumeLostTurn && model.sessionActionsReady)

                if let quote = model.replyQuote {
                    if quote.sourceID != nil { ComposerQuoteSource(model: model, quote: quote) }
                    ReplyQuoteChip(quote: quote, showsAuthor: false) { model.replyQuote = nil }
                        .dockPadding(.horizontal, 12)
                        .dockPadding(.vertical, 6)
                        .transition(DockMotion.composerTray(reduceMotion: reduceMotion))
                }

                VStack(spacing: 6) {
                    if hasAttachments {
                        attachmentShelf.id(model.composerDraftKey).transition(.identity)
                            .dockPadding(.horizontal, 8).dockPadding(.top, 4)
                    }

                    if dictation.isRecording {
                        ComposerDictationRecordingBar(
                            reading: dictation.reading,
                            canSend: canSubmit && !model.isSubmittingPeerBot && !model.isRestoringSession
                                && model.sessionActionsReady
                                && !model.isUpdatingSessionModel && !model.isUpdatingSessionFast
                                && (isSteeringTurn || !model.isSending),
                            cancel: cancelDictation,
                            stop: stopDictation,
                            send: {
                                updateDictation()
                                submitComposerInput()
                            }
                        )
                    } else {
                        // Main multi-line text input area at top of card container.
                        ZStack(alignment: .topLeading) {
                            ComposerInputEditor(
                                text: $composer.text,
                                isFocused: isComposerFocused,
                                onSubmit: submitComposerInput,
                                onCompletionKey: completions.handleKey,
                                onInstallInput: { composer.inputView = $0 },
                                onEmptyReturn: {
                                    guard requiredContext == nil, let returnApprovalID else { return false }
                                    return model.allowOnceFromEmptyComposer(requestID: returnApprovalID)
                                },
                                onFollowUpSuggestion: {
                                    guard let suggestion, suggestion.request == followUpRequest else { return nil }
                                    return suggestion.text
                                },
                                onFirstResponderChanged: { isComposerFirstResponder = $0 },
                                onDropFiles: stageAttachmentFiles,
                                onPaste: {
                                    if !NSEvent.modifierFlags.contains(.shift),
                                        let value = NSPasteboard.general.string(forType: .string),
                                        let link = LocalPromptLink(value)
                                    {
                                        promptLink = link
                                        return true
                                    }
                                    if !NSEvent.modifierFlags.contains(.shift),
                                        model.stageLargePaste(onConvert: { id, text in
                                            convertedPaste = ComposerPasteRecovery(
                                                id: id, text: String(text.prefix(131073)), draft: composer.text,
                                                caret: composer.inputView?.selectedRange().location ?? contextCaret)
                                        })
                                    {
                                        return true
                                    }
                                    return model.pasteImageFromPasteboard()
                                },
                                onFocusChanged: { focused in
                                    isComposerFocused = focused
                                    model.isComposerEditing = focused
                                },
                                onCaretMoved: { text, caret in
                                    contextCaret = caret
                                    // Moving the caret retargets or closes an open popover; only typing opens one.
                                    completions.caretMoved(text: text, caret: caret)
                                },
                                takeSelection: {
                                    defer { composer.pendingSelection = nil }
                                    return composer.pendingSelection
                                },
                                takePendingCaret: {
                                    defer { composer.pendingCaret = nil }
                                    return composer.pendingCaret
                                },
                                onTextChanged: { text, caret in
                                    contextCaret = caret
                                    model.removeDeletedInlineContexts()
                                    completions.update(for: text, caret: caret)
                                },
                                onTextReplaced: { composer.noteEdit(range: $0, replacement: $1) },
                                onContentHeightChanged: { contentHeight in
                                    composerHeight = ComposerLayout.height(for: contentHeight)
                                },
                                contexts: model.attachedContexts,
                                onInspectContext: {
                                    contextPreviewOwner = WorkspaceIdentity.session(model)
                                    inspectingContext = $0
                                }
                            )
                            // The native scroll view remains bounded while its document
                            // grows, so wheel and trackpad scrolling stay inside the
                            // editor after the composer reaches its maximum height.
                            .frame(height: effectiveComposerHeight)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: effectiveComposerHeight)
                            .frame(maxWidth: .infinity)
                            .disabled(model.isRestoringSession)

                            // Placeholder text shares the editor's single visual gutter.
                            if composer.text.isEmpty {
                                ComposerFollowUpPlaceholder(placeholder: placeholderText, suggestion: suggestion?.text)
                                    .dockPadding(.leading, textContentInset)
                                    .allowsHitTesting(false)
                            }
                        }
                        // Move the native editor and the placeholder together; applying
                        // padding to only the placeholder would reintroduce caret drift.
                        .overlay(alignment: .topLeading) {
                            if DockSkinPresentation.current.showsComposerPrompt {
                                DockIcon(
                                    .terminal, size: 13,
                                    color: Color.dockAccent.opacity(
                                        isComposerFirstResponder && !model.isRestoringSession ? 1 : 0.72)
                                )
                                .dockPadding(.leading, 1)
                                .dockPadding(.top, 2)
                                .allowsHitTesting(false)
                            }
                        }
                        .dockPadding(.top, textTopPadding)
                        .frame(maxWidth: .infinity)
                        // Keep native text in its rectangular viewport; the outer card owns the decorative shape.
                        .clipped()
                    }

                    if let index = composer.historyIndex { ComposerRecallPreview(model: model, index: index) }
                    if let paste = convertedPaste,
                        let context = model.attachedContexts.first(where: { $0.id == paste.id })
                    {
                        ConvertedPastePreview(paste: paste, unchanged: paste.draft == composer.text) {
                            guard composer.text == paste.draft, let insertion = paste.insertion,
                                model.attachedContexts.contains(where: { $0.id == paste.id })
                            else { return }
                            composer.pendingCaret = insertion.caret
                            composer.text = insertion.text
                            model.removeAttachedContext(context)
                            convertedPaste = nil
                            model.requestComposerFocus()
                        }
                        .dockFont(.metadata).buttonStyle(.dockSecondary)
                    }
                    if !hasAttachments, model.messages.isEmpty, model.sessionTranscriptPreview == nil,
                        model.replyQuote == nil,
                        requiredContext == nil, !model.isRestoringSession, !isResponding, !dictation.isRecording,
                        queuedPrompts.isEmpty, model.status == .idle
                    {
                        ComposerStartActions(
                            attach: { handleAttachmentAction(.files) },
                            prompts: { handleAttachmentAction(.savedPrompts) })
                    }
                    peerBotDeliveryLine

                    ForEach([model.pendingPDFError, model.pendingAttachmentError].compactMap { $0 }, id: \.self) {
                        error in
                        HStack(spacing: 6) {
                            Text(error)
                                .dockFont(.metadata)
                                .foregroundStyle(Color.dockWarning)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button {
                                model.clearAttachmentErrors()
                            } label: {
                                DockIcon(.x)
                                    .dockFont(.compactStatus, weight: .bold)
                                    .foregroundStyle(Color.dockSecondaryText)
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.dockHover)
                            .help("Remove attachment")
                        }
                    }

                    if !dictation.isRecording {
                        ComposerToolbarLayout {
                            HStack(alignment: .center, spacing: 6) {
                                // Attachment popover keeps secondary actions discoverable
                                // without changing the composer's stable footprint.
                                Button {
                                    showingAttachmentPopover = true
                                } label: {
                                    ComposerControlLabel(icon: .plus)
                                }
                                .buttonStyle(.dockHover)
                                .help("Attach, insert or choose a workflow")
                                .accessibilityLabel("Attach")
                                .dockContextMenu {
                                    if let target = model.pendingImages.last?.captureTarget {
                                        Button("Capture same window again") {
                                            model.captureDesktopWindow(repeating: target)
                                        }
                                    }
                                    if model.pendingImages.count >= 2 {
                                        Button("Compare last two images") { comparingImages = true }
                                    }
                                    Button("Draft a reply") { insertSnippet("Draft a reply to the attached context.") }
                                    Button("Rewrite selection") { insertSnippet("Rewrite the attached selection.") }
                                }
                                .dockSheet(isPresented: $comparingImages) {
                                    VStack {
                                        HStack {
                                            ForEach(Array(model.pendingImages.suffix(2))) { item in
                                                Image(nsImage: item.image).resizable().scaledToFit().accessibilityLabel(
                                                    item.fileName)
                                            }
                                        }.frame(width: 760, height: 400)
                                        Button("Done") { comparingImages = false }.keyboardShortcut(.cancelAction)
                                            .buttonStyle(.dockSecondary)
                                    }.dockPadding(12).background(Color.dockCanvas)
                                }
                                .dockPopover(isPresented: $showingAttachmentPopover, arrowEdge: .bottom) {
                                    AttachmentPopover(
                                        pasteImageAvailable: pasteImageAvailable,
                                        onSelect: handleAttachmentAction,
                                        onSelectSnippet: insertSnippet,
                                        workflows: workflowMenu
                                    )
                                    .id(controlCenter.map { ChatWorkflows.storage(model, $0) })
                                }

                                composerModelPicker
                            }

                            HStack(alignment: .center, spacing: 0) {
                                if let controlCenter {
                                    ChatQuotaChip(
                                        control: controlCenter, openQuota: openQuota, selectedProvider: quotaProvider)
                                }
                                if !model.isRestoringSession && model.sessionActionsReady {
                                    SessionContextRing(
                                        model: model, controlCenter: controlCenter, modelOptionID: selectedModelOptionID
                                    )
                                }
                            }

                            HStack(alignment: .center, spacing: 8) {
                                if !speechInput.isRecording {
                                    Button {
                                        if dictation.isRecording { dictation.stop() } else { beginDictation() }
                                    } label: {
                                        ComposerControlLabel(
                                            icon: dictation.isRecording ? .stop : .microphone,
                                            isRecording: dictation.isRecording)
                                    }
                                    .buttonStyle(.dockHover)
                                    .dockToggleIndicator(dictation.isRecording, ink: .dockDestructive)
                                    .disabled(model.isRestoringSession || dictation.isStarting)
                                    .help(dictation.isRecording ? "Stop dictation" : "Dictate into draft")
                                    .accessibilityLabel(dictation.isRecording ? "Stop dictation" : "Dictate into draft")
                                    .dockContextMenu {
                                        if !dictation.isRecording,
                                            let original = finishedDictation.original(
                                                text: composer.text, owner: WorkspaceIdentity.session(model))
                                        {
                                            Button("Restore original dictation") {
                                                composer.text = original
                                                finishedDictation = ComposerDictation()
                                            }
                                        }
                                        Button("Dictation dictionary…") { dictionaryOpen = true }
                                        DockMenuSection("Stop after silence") {
                                            DockMenuChoices(selection: $pauseSeconds) {
                                                DockMenuOption("Never", value: 0)
                                                ForEach([30, 60, 120], id: \.self) {
                                                    DockMenuOption("\($0) seconds", value: $0)
                                                }
                                            }
                                        }
                                    }
                                    .dockSheet(isPresented: $dictionaryOpen) {
                                        DictationDictionary(projectKey: dictionaryKey)
                                    }
                                }

                                conversationRefreshButton

                                if showsInterruptControl {
                                    Button(action: { onStop() }) {
                                        Group {
                                            if isStopping {
                                                DockLoadingIndicator(size: 12)
                                            } else {
                                                DockIcon(.stop, weight: .fill)
                                                    .dockFont(.compactStatus, weight: .bold)
                                                    .foregroundStyle(Color.dockDestructive)
                                            }
                                        }
                                        .frame(width: isFullscreen ? 34 : 28, height: isFullscreen ? 34 : 28)
                                        .background(Circle().fill(Color.dockDestructiveFill.opacity(0.14)))
                                    }
                                    .buttonStyle(.dockHover)
                                    .disabled(!model.canRequestStop)
                                    .help(
                                        !isStopping && model.status == .needsClarification
                                            ? "Dismiss the question and interrupt Hermes"
                                            : stopLabel
                                    )
                                    .accessibilityLabel(
                                        !isStopping && model.status == .needsClarification
                                            ? "Dismiss clarification" : stopLabel)
                                }

                                // Submit and stop share one action, styled by the composer role.
                                Button(action: {
                                    if speechInput.isRecording {
                                        speechInput.stop()
                                        prepareRequiredContext()
                                        submitComposerInput()
                                    } else if showStop {
                                        onStop()
                                    } else {
                                        submitComposerInput()
                                    }
                                }) {
                                    ComposerSubmitLabel(
                                        isEnabled: !isStopping && canSubmit && !model.isRestoringSession,
                                        isFullscreen: isFullscreen
                                    ) {
                                        if showStop && isStopping {
                                            DockLoadingIndicator(size: 12)
                                        } else {
                                            ComposerSubmitMark(stop: speechInput.isRecording || showStop ? 1 : 0)
                                                .fill(
                                                    speechInput.isRecording
                                                        ? Color.dockPrimaryText
                                                        : showStop
                                                            ? Color.dockDestructive
                                                            : canSubmit
                                                                ? Color.dockOnAccentText
                                                                : Color.dockSecondaryText.opacity(0.5)
                                                )
                                                .frame(width: 14, height: 14)
                                                .animation(
                                                    DockMotion.animation(reduceMotion: reduceMotion, duration: 0.18),
                                                    value: speechInput.isRecording || showStop)
                                        }
                                    }
                                }
                                .buttonStyle(.dockHover)
                                .frame(width: 32, height: 32)
                                .disabled(showStop ? !model.canRequestStop : submitDisabled)
                                .dockContextMenu {
                                    if !showStop && !speechInput.isRecording {
                                        Button(submitLabel) { submitComposerInput() }.disabled(submitDisabled)
                                    }
                                    if let last = queuedPrompts.last {
                                        Button("Edit last queued (⌥⌘↑)") { model.editQueuedPrompt(last.id) }
                                            .disabled(!composer.atQueueEditBoundary)
                                    }
                                }
                                .accessibilityLabel(
                                    speechInput.isRecording
                                        ? "Send voice prompt" : showStop ? stopLabel : submitLabel
                                )
                                .keyboardShortcut(.return, modifiers: [.command])
                                .help(
                                    speechInput.isRecording
                                        ? "Send voice prompt"
                                        : (showStop
                                            ? stopLabel
                                            : model.isGatewayNetworkOffline
                                                ? "Network offline. Your draft is kept."
                                                : "\(submitLabel) (↩; ⇧↩ for newline)")
                                )
                            }
                        }
                        .composerToolbarInsets()
                    }

                    // Voice Recording & Steering Status Messages
                    if let error = speechInput.errorMessage ?? dictation.errorMessage {
                        HStack(spacing: 8) {
                            Text(error)
                                .dockFont(.metadata)
                                .foregroundStyle(Color.dockWarning)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button("Retry", action: beginDictation)
                                .buttonStyle(.dockCompact)
                                .disabled(model.isRestoringSession || dictation.isStarting)
                            Button {
                                speechInput.dismissError()
                                dictation.dismissError()
                            } label: {
                                DockIcon(.x, size: 12)
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.dockHover)
                            .accessibilityLabel("Dismiss speech recognition warning")
                        }
                        .dockPadding(.top, 2)
                    }
                    if let requestError = model.interruptState.failureMessage ?? model.steeringError {
                        HStack(spacing: 8) {
                            Text(requestError)
                                .dockFont(.metadata)
                                .foregroundStyle(Color.dockWarning)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button {
                                if model.interruptState.isFailed { model.interruptState = .idle }
                                model.steeringError = nil
                            } label: {
                                DockIcon(.x, size: 12)
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.dockHover)
                            .accessibilityLabel("Dismiss warning")
                        }
                        .dockPadding(.top, 2)
                    }
                    if let clarificationResponseError = model.clarificationResponseError {
                        Text(clarificationResponseError)
                            .dockFont(.metadata)
                            .foregroundStyle(Color.dockWarning)
                            .fixedSize(horizontal: false, vertical: true)
                            .dockPadding(.top, 2)
                    }
                }
                .composerCard(isFocused: isComposerFocused, isRecording: speechInput.isRecording)

                if let worktreeBar { worktreeBar.dockPadding(.vertical, 2) }
            }
            .composerTray()
            if worktreeBar == nil, reservesFolderBar { ComposerFolderBarSlot() }
        }
        .composerColumn(metrics)
    }

    @ViewBuilder
    private func pausedChatTray(canRecover: Bool) -> some View {
        let owner = model.composerDraftKey
        let queue = model.conversationQueue
        let target = queue?.lostTurn.map { LostTurnConfirmation(owner: owner, turn: $0) }
        let isResuming = model.isResolvingLostTurn && lostTurnConfirmation?.owner == owner
        if target != nil || isResuming {
            let confirmation = target == lostTurnConfirmation ? target : nil
            VStack(alignment: .leading, spacing: DockSpacing.control) {
                HStack(spacing: DockSpacing.control) {
                    DockIcon(.warningCircle, size: 14, color: .dockWarning)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: DockSpacing.micro) {
                        Text("Chat paused")
                            .dockFont(.metadata, weight: .semibold)
                            .foregroundStyle(Color.dockPrimaryText)
                        if let queuedCount = queue?.queuedCount, queuedCount > 0 {
                            Text("\(queuedCount) queued")
                                .dockFont(.metadata)
                                .foregroundStyle(Color.dockMetadataText)
                        }
                    }
                    Spacer(minLength: DockSpacing.control)
                    if isResuming || confirmation == nil {
                        Button {
                            lostTurnConfirmation = target
                        } label: {
                            DockActionLabel(title: "Resume chat…", pendingTitle: "Resuming…", isPending: isResuming)
                        }
                        .buttonStyle(.dockSecondary)
                        .disabled(!canRecover || isResuming)
                    }
                }
                if let confirmation, !isResuming {
                    resumeChatConfirmation(confirmation, canRecover: canRecover)
                }
            }
            .dockPadding(.horizontal, 12)
            .dockPadding(.vertical, 8)
        }
    }

    @ViewBuilder
    private var conversationRefreshButton: some View {
        let owner = model.composerDraftKey
        let isRefreshing = refreshingConversation == owner
        if model.shouldOfferConversationRefresh || isRefreshing {
            Button {
                refreshingConversation = owner
                Task {
                    defer { if refreshingConversation == owner { refreshingConversation = nil } }
                    guard model.composerDraftKey == owner, model.shouldOfferConversationRefresh else { return }
                    await model.refreshCurrentSession()
                }
            } label: {
                ComposerControlLabel(icon: .arrowClockwise, isBusy: isRefreshing)
            }
            .buttonStyle(.dockHover)
            .disabled(isRefreshing)
            .help(isRefreshing ? "Refreshing conversation…" : "Reload this conversation from Hermes")
            .accessibilityLabel(isRefreshing ? "Refreshing conversation" : "Refresh conversation")
        }
    }

    private func resumeChatConfirmation(_ confirmation: LostTurnConfirmation, canRecover: Bool) -> some View {
        VStack(alignment: .leading, spacing: DockSpacing.control) {
            Text("Resume this chat?")
                .dockFont(.navigation, weight: .semibold)
                .foregroundStyle(Color.dockPrimaryText)
            Text("Hermes couldn’t finish the previous reply and won’t retry it.")
                .dockFont(.body)
                .foregroundStyle(Color.dockSecondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Text("Any waiting messages may start.")
                .dockFont(.body, weight: .semibold)
                .foregroundStyle(Color.dockPrimaryText)
                .fixedSize(horizontal: false, vertical: true)
            DockCalloutActions(alignment: .trailing) {
                Button("Cancel", role: .cancel) { lostTurnConfirmation = nil }
                    .buttonStyle(.dockSecondary)
                Button("Resume chat") {
                    Task {
                        guard !model.isResolvingLostTurn else { return }
                        await model.resolveLostTurn(confirmation.turn, owner: confirmation.owner)
                        if lostTurnConfirmation == confirmation { lostTurnConfirmation = nil }
                    }
                }
                .buttonStyle(.dockPrimary)
                .disabled(!canRecover)
            }
        }
    }

    private var composerModelPicker: some View {
        ModelPickerView(
            options: model.runtimeModelOptions,
            selectedID: selectedModelOptionID,
            isRefreshing: model.isLoadingRuntimeModelOptions,
            refreshError: model.runtimeModelOptionsError,
            onRefresh: { model.refreshRuntimeModelOptions(sessionID: model.sessionID, keepingCatalog: true) },
            onSelect: { option in
                model.updateSessionModel(option)
            },
            effortModel: model,
            quotaControl: controlCenter,
            effortSelection: reasoningVariantSelection
        )
        .disabled(!model.sessionActionsReady)
        .dockFont(.control)
        .foregroundStyle(Color.dockSecondaryText)
        .dockPadding(.horizontal, 8)
        .frame(height: 28)
        .background(
            DockThemeShape(cornerRadius: DockLayout.controlRadius)
                .dockControlFace(DockSkinPresentation.current.composerControlFill)
        )
        .frame(height: 32)
        .help("Select model")
    }

    private var dictionaryKey: String? {
        guard
            let path = model.sessionWorkspace?.cwd ?? model.sessionID.flatMap({ model.createdSessionProjectPaths[$0] })
                ?? (model.sessionID == nil ? model.newSessionProjectPath : nil), !path.isEmpty
        else { return nil }
        let identity = model.workspaceIdentity(
            profileID: model.sessionProfileID ?? model.profileScopeID, sessionID: "dictionary:" + path)
        return "herm.dictionary." + SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func beginDictation() {
        speechInput.dismissError()
        finishedDictation = ComposerDictation()
        activeRules = (["herm.dictionary.personal"] + [dictionaryKey].compactMap { $0 }).compactMap {
            UserDefaults.standard.string(forKey: $0)
        }.joined(separator: "\n")
        liveDictation.begin(owner: WorkspaceIdentity.session(model), text: composer.text)
        dictation.startListening()
    }

    private func stopDictation() {
        updateDictation()
        dictation.stop()
    }

    private func cancelDictation() {
        let original = liveDictation.cancel(text: composer.text, owner: WorkspaceIdentity.session(model))
        liveDictation = ComposerDictation()
        dictation.stop()
        if let original { composer.text = original }
        isComposerFocused = true
    }

    private func updateDictation() {
        guard liveDictation.owner != nil else { return }
        guard
            let text = liveDictation.update(
                dictation.transcript, text: composer.text,
                owner: WorkspaceIdentity.session(model), rules: activeRules)
        else {
            liveDictation = ComposerDictation()
            dictation.stop()
            return
        }
        composer.text = text
        isComposerFocused = true
    }

    private func submitComposerInput() {
        guard model.interruptState != .requesting, !model.isSubmittingPeerBot, model.conversationQueue?.lostTurn == nil
        else { return }
        liveDictation = ComposerDictation()
        dictation.stop()
        completions.close()
        var expanded: (prompt: String, original: String, choice: ChatWorkflows.Choice)?
        if let choice = composer.workflows.selection, let openWorkflows, let controlCenter,
            choice.scope == ChatWorkflows.scope(model, controlCenter)
        {
            guard model.status != .needsClarification, composer.selectedBots.isEmpty, composer.peerBotMention == nil
            else {
                model.reportAttachmentError("Remove the workflow before answering a question or messaging another bot.")
                return
            }
            let draft = choice.draft.forChat(composer.text)
            if let prompt = draft.chatPrompt {
                expanded = (prompt, composer.text, choice)
                composer.text = prompt
            } else {
                guard model.pendingImages.isEmpty, model.pendingPDFURLs.isEmpty, model.attachedContexts.isEmpty,
                    requiredContext == nil
                else {
                    model.reportAttachmentError(
                        "Assigned workflows take text only. Remove attachments or the workflow.")
                    return
                }
                composer.workflows.request = .init(scope: choice.scope, draft: draft)
                composer.workflows.selection = nil
                openWorkflows()
                return
            }
            composer.workflows.selection = nil
        }
        prepareRequiredContext()
        model.submitComposerInput(bots: botMode.bots.filter { !$0.isHidden })
        // Every accepted submission takes the text. If it is still here, give back what was typed.
        if let expanded, composer.text == expanded.prompt {
            composer.text = expanded.original
            composer.workflows.selection = expanded.choice
        }
    }

    private func composerSubmitLabel(hasContent: Bool, queuesAttachments: Bool, isSteering: Bool) -> String {
        if let gateway = composer.peerBotMention?.peerGateway { return "Send to \(gateway.name)" }
        let selected = composer.selectedBots
        let recipients = selected.isEmpty ? botMode.bots.filter { !$0.isHidden } : selected
        if requiredContext == nil, model.attachedContexts.isEmpty, model.pendingImages.isEmpty,
            model.pendingPDFURLs.isEmpty, selected.count <= 1,
            let request = ComposerMentionPresentation.botRelayRequest(
                in: composer.text, profileIDs: recipients.map(\.id)),
            let bot = recipients.first(where: { $0.id == request.profileID })
        {
            if !model.hasQueuedOrRedirectingPrompt { return "Send to \(bot.name)" }
        } else if !selected.isEmpty {
            return "Review Bot message"
        }
        if model.status == .needsClarification { return "Answer clarification" }
        let count = model.currentSessionQueuedPrompts.count
        if !hasContent && count > 0 { return "Resume" }
        if model.hasQueuedOrRedirectingPrompt || queuesAttachments
            || (isSteering
                && (model.status != .working
                    || ComposerSlashCommand(composer.text.trimmingCharacters(in: .whitespacesAndNewlines)) != nil))
        {
            return count > 0 ? "Queue after \(count)" : "Queue message"
        }
        return isSteering ? "Steer now" : DockSkinPresentation.current.submitLabel
    }

    @ViewBuilder
    private var peerBotDeliveryLine: some View {
        if let delivery = composer.peerBotDelivery, delivery.owner.sessionID == nil,
            delivery.owner == model.composerDraftKey,
            let destination = delivery.destination, composer.text.isEmpty
        {
            HStack(spacing: 6) {
                Text("Sent to \(delivery.botName) on \(delivery.gateway.name)")
                    .lineLimit(1)
                Button("Open Agent Chat") {
                    if let id = destination.gatewayID, GatewayWorkspaces.shared.workspace(id) == nil {
                        model.reportAttachmentError("\(delivery.gateway.name) is no longer active.")
                    } else {
                        ConversationWindowStore.shared.open(destination)
                    }
                }
                .buttonStyle(.dockLink)
            }
            .dockFont(.metadata)
            .foregroundStyle(Color.dockSecondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if let mention = composer.peerBotMention, let gateway = mention.peerGateway {
            HStack(spacing: 6) {
                BotAvatarView(
                    bot: mention.bot,
                    imageData: GatewayWorkspaces.shared.botAvatar(
                        gatewayID: gateway.id, botID: mention.bot.id),
                    size: 16, orbits: false)
                Text(
                    model.isSubmittingPeerBot
                        ? "Sending to \(mention.bot.name) on \(gateway.name)…"
                        : "To \(mention.bot.name) on \(gateway.name) · Replies in Agent Chat"
                )
                .lineLimit(1)
            }
            .dockFont(.metadata)
            .foregroundStyle(Color.dockSecondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func prepareRequiredContext() {
        guard let requiredContext, !model.attachedContexts.contains(where: { $0.id == requiredContext.id }) else {
            return
        }
        model.attachedContexts.append(requiredContext)
    }

    private func mentionRelayNotice(_ trigger: ComposerCompletionTrigger) -> String? {
        guard case .mention = trigger, completions.result.items.contains(where: { $0.bot != nil }) else { return nil }
        let hasAttachments =
            !model.attachedContexts.isEmpty || !model.pendingImages.isEmpty
            || !model.pendingPDFURLs.isEmpty
        if completions.result.items.indices.contains(completions.index),
            let gateway = completions.result.items[completions.index].peerGateway
        {
            if hasAttachments || model.replyQuote != nil {
                return "Remove attachments, context, and quotes to send to another gateway."
            }
            return "Only this request is sent to \(gateway.name). Replies appear in the Agent’s chat."
        }
        return ComposerMentionPresentation.relayNotice(
            draft: composer.text,
            profileIDs: botMode.bots.filter { !$0.isHidden }.map(\.id),
            hasAttachments: hasAttachments,
            isQueued: model.hasQueuedOrRedirectingPrompt
        )
    }

    /// ⌥⌘↑, unless a registered command owns it. Typed steps, since as one condition with its
    /// caller this exceeded the type-checker's limit on CI.
    private static func isQueueEditShortcut(_ event: NSEvent) -> Bool {
        guard event.keyCode == 126, !event.isARepeat else { return false }
        let relevant: NSEvent.ModifierFlags = [.shift, .command, .option, .control]
        let expected: NSEvent.ModifierFlags = [.command, .option]
        let pressed: NSEvent.ModifierFlags = event.modifierFlags.intersection(relevant)
        guard pressed == expected else { return false }
        let upArrow: KeyEquivalent? = .upArrow
        let modifiers: EventModifiers = [.command, .option]
        for command in HermCommand.all where command.key == upArrow {
            if command.modifiers == modifiers { return false }
        }
        return true
    }

    private var pasteImageAvailable: Bool {
        DockModel.pasteboardHoldsImageOnly(.general)
    }

    private var canInsertImagePrompt: Bool {
        composer.text.isEmpty && !model.pendingImages.isEmpty && model.pendingPDFURLs.isEmpty
            && model.attachedContexts.isEmpty && model.replyQuote == nil && requiredContext == nil
            && !dictation.isRecording
    }

    private func insertImagePrompt(_ prompt: String) {
        guard canInsertImagePrompt else { return }
        composer.text = prompt
        isComposerFocused = true
    }

    /// Set while this chat can still change its gateway and bot.
    private var draftRouter: ChatContextRouter? {
        chatRouter.flatMap { $0.canMoveDraft(from: model) ? $0 : nil }
    }

    @ViewBuilder private var newChatBar: some View {
        let router = draftRouter
        if projectPicker != nil || router != nil {
            HStack(spacing: 0) {
                if let projectPicker { projectPicker } else { Spacer(minLength: 0) }
                if let router {
                    NewChatDestinationPicker(
                        router: router, gatewayID: model.gatewaySettings.id, gatewayName: model.gatewaySettings.name,
                        isLocal: model.sharesMacWorkspace,
                        profileID: model.sessionProfileID ?? model.profileScopeID ?? "default", bots: botMode
                    )
                    .layoutPriority(1)
                }
            }
        }
    }

    private var attachmentShelf: some View {
        let profile = model.sessionProfileID ?? model.profileScopeID ?? "Launch profile"
        return ComposerAttachmentShelf(
            images: model.pendingImages, contexts: model.attachedContexts, pdfs: model.pendingPDFURLs,
            destination: draftRouter == nil ? "\(model.gatewaySettings.name) · \(profile)" : nil,
            extracting: model.extractingImageTextIDs,
            insertPrompt: canInsertImagePrompt ? { insertImagePrompt($0) } : nil,
            inspect: { context in
                contextPreviewOwner = WorkspaceIdentity.session(model)
                inspectingContext = context
            },
            extract: { image in Task { await model.stageText(from: image) } },
            removeImage: model.removePendingImage, removeContext: model.removeAttachedContext,
            removePDF: model.removePendingPDF)
    }

    private var workflowMenu: ChatWorkflowMenu? {
        guard let openWorkflows, let controlCenter else { return nil }
        return ChatWorkflowMenu(
            model: model, control: controlCenter, open: openWorkflows, dismiss: { showingAttachmentPopover = false })
    }

    private func handleAttachmentAction(_ action: AttachmentPopoverAction) {
        showingAttachmentPopover = false
        switch action {
        case .savedPrompts:
            showingSavedPrompts = true
        case .conversation:
            showingConversationContext = true
        case .captureWindow:
            model.captureDesktopWindow()
        case .files:
            attachmentPicker = .files
            showingFilePicker = true
        case .images:
            attachmentPicker = .images
            showingFilePicker = true
        case .pasteImage:
            _ = model.pasteImageFromPasteboard()
            isComposerFocused = true
        case .folder:
            attachmentPicker = .folder
            showingFilePicker = true
        case .promptSnippets:
            break
        }
    }

    private func stageAttachmentFiles(_ urls: [URL]) {
        AttachmentPopoverFileSelection.process(
            urls,
            stageImage: model.stageImageFile,
            stagePDF: model.stagePDFFile,
            stageFile: model.stageFile,
            clearErrors: model.clearAttachmentErrors
        )
        isComposerFocused = true
    }

    private func insertSnippet(_ text: String) {
        composer.text = AttachmentPopoverPresentation.insertingSnippet(text, into: composer.text)
        showingAttachmentPopover = false
        isComposerFocused = true
    }

    private var placeholderText: String {
        if model.isRestoringSession { return DockSkinPresentation.current.restoringPlaceholder }
        if model.status == .needsClarification { return DockSkinPresentation.current.answerPlaceholder }
        return DockSkinPresentation.current.composerPlaceholder
    }

    private var sessionModelDisplayName: String {
        if let id = model.sessionModelOptionID,
            let option = model.runtimeModelOptions.first(where: { $0.id == id })
        {
            return option.displayName
        }
        if let value = model.sessionModelValue, !value.isEmpty {
            return value
        }
        let runtime = model.runtimeConfiguration
        if let provider = runtime?.provider, let modelName = runtime?.model {
            return "\(provider)  /  \(modelName)"
        }
        return "Loading…"
    }

    private var sessionReasoningDisplayName: String {
        let reasoning =
            model.sessionID == nil
            ? (model.draftReasoningVariant ?? model.defaultReasoningVariant)
            : model.sessionReasoningVariant
        return reasoning?.displayName ?? "Loading…"
    }

    private var selectedModelOptionID: String? {
        if let id = model.sessionModelOptionID { return id }
        guard model.sessionID == nil else { return nil }
        if let id = model.defaultModelOptionID { return id }
        guard let provider = model.runtimeConfiguration?.provider,
            let modelName = model.runtimeConfiguration?.model
        else { return nil }
        return HermesModelOption(provider: provider, model: modelName).id
    }

    var reasoningVariantSelection: Binding<HermesReasoningVariant?> { model.reasoningVariantSelection }
    var selectedReasoningVariant: HermesReasoningVariant? { reasoningVariantSelection.wrappedValue }

    private var quotaProvider: String? {
        guard !model.isRestoringSession, model.sessionActionsReady, !model.isUpdatingSessionModel,
            let id = selectedModelOptionID, let separator = id.firstIndex(of: "|"), separator != id.startIndex
        else { return nil }
        return String(id[..<separator])
    }

}

/// Context-window occupancy ring, matching Hermes desktop's context gauge.
/// It fills toward the reported window. The compaction trigger is shown separately.
/// Compaction replaces the context icon until Hermes reports completion.
private struct SessionContextRing: View {
    let model: DockModel
    let controlCenter: ControlCenterModel?
    /// "provider|model" of this chat's route; Hermes' trigger depends on both.
    let modelOptionID: String?
    @State private var presentationRevision = 0
    @State private var showingDetails = false
    @State private var confirmingCompaction = false
    @State private var details: SessionContextSummary?
    @State private var usage: SessionUsageSummary?
    @State private var loadingDetails = false
    @State private var dismissTask: Task<Void, Never>?

    var body: some View {
        let _ = presentationRevision
        let owner = model.contextOwner
        Group {
            if let context = model.sessionContextUsage, context.sessionID == model.sessionID,
                let capacity = ContextCapacity(used: context.used, window: context.max),
                model.contextObservations.last.map({ $0.owner == owner }) ?? true
            {
                let trigger = triggerTokens(window: context.max)
                let percent = capacity.percent
                let compacting = model.compactingSessionID == model.sessionID
                let tint: Color = compacting ? .dockAccent : capacity.nearLimit ? .dockWarning : .dockMetadataText
                Button {
                    dismissTask?.cancel()
                    showingDetails.toggle()
                } label: {
                    ContextCapacityLabel(
                        capacity: capacity, diameter: ComposerControlLabel.progressRingDiameter, tint: tint,
                        track: .dockBorderLight
                    ) {
                        if compacting {
                            DockLoadingIndicator(size: 12)
                        } else {
                            DockIcon(.stackSimple, size: 12, color: tint)
                        }
                    }
                    .dockFont(.metadata)
                    .frame(minHeight: ComposerControlLabel.hitSize)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.dockHover)
                .accessibilityLabel(
                    compacting
                        ? "Compacting context"
                        : "Context \(percent) percent full" + (capacity.nearLimit ? ", near limit" : "")
                )
                .onHover { hovering in updateHover(hovering) }
                .accessibilityAction(named: "Show context details") { showingDetails = true }
                .dockPopover(isPresented: $showingDetails, arrowEdge: .bottom) {
                    // Reserve the same popover size before and after the first details load.
                    ScrollView {
                        contextDetails(used: context.used, window: context.max, trigger: trigger, percent: percent)
                    }
                    .frame(width: 340, height: 440)
                    .dockPaneTint(Color.dockSurface)
                    .onExitCommand { showingDetails = false }
                    .onHover { hovering in updateHover(hovering) }
                    .task(id: [compacting ? 1 : 0, context.used]) {
                        loadingDetails = true
                        await model.refreshCompactionPolicy()
                        async let fetchedUsage = model.fetchSessionUsageDetails()
                        let result = await model.fetchSessionContextDetails()
                        let reading = await fetchedUsage
                        guard !Task.isCancelled, owner == model.contextOwner else { return }
                        details = result
                        usage = reading
                        loadingDetails = false
                    }
                }
            }
        }
        .onReceive(
            Publishers.MergeMany(
                DockModel.change(model.$sessionID), DockModel.change(model.$sessionContextUsage),
                DockModel.change(model.$sessionProfileID), DockModel.change(model.$profileScopeID),
                DockModel.change(model.$compactingSessionID), DockModel.change(model.compaction.$policy),
                DockModel.change(model.compaction.$last), DockModel.change(model.$status))
        ) { _ in presentationRevision &+= 1 }
        .task(id: owner) {
            model.refreshSessionTokenUsage()
            await model.refreshCompactionPolicy()
        }
        .onChange(of: showingDetails) { _, showing in if !showing { confirmingCompaction = false } }
        .onChange(of: owner) { _, _ in
            showingDetails = false
            details = nil
            usage = nil
            dismissTask?.cancel()
        }
        .onDisappear { dismissTask?.cancel() }
    }

    private func updateHover(_ hovering: Bool) {
        dismissTask?.cancel()
        if hovering {
            showingDetails = true
        } else {
            dismissTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled else { return }
                showingDetails = false
            }
        }
    }

    private var policy: HermesCompactionPolicy? {
        model.compaction.policy.flatMap { $0.sessionID == model.sessionID ? $0.policy : nil }
    }

    private var isAutoCompactionOff: Bool { (details?.compressionEnabled ?? policy?.enabled) == false }

    /// Hermes' own figure when it reports one, otherwise derived from its settings.
    private func triggerTokens(window: Int) -> Int? {
        guard !isAutoCompactionOff else { return nil }
        if let reported = details?.compressionThresholdTokens { return reported }
        guard let route = modelOptionID?.split(separator: "|", maxSplits: 1), route.count == 2 else { return nil }
        return policy?.triggerTokens(model: String(route[1]), provider: String(route[0]), window: window)
    }

    private func contextDetails(used: Int, window: Int, trigger: Int?, percent: Int) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            contextHeader(used: used, trigger: trigger, percent: percent)
            if let details {
                if details.categories.contains(where: { $0.tokens > 0 }) {
                    usageBar(details, scale: window)
                    ContextTreemap(
                        contributions: details.categories.map {
                            ContextContribution(
                                id: $0.id, label: $0.label, tokens: $0.tokens,
                                source: "Hermes category: \($0.label) · \($0.id)")
                        }, tint: segmentColor)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(details.categories.enumerated()), id: \.element.id) { index, category in
                            if category.tokens > 0 {
                                legendRow(
                                    category.label, tokens: category.tokens, of: details.contextUsed,
                                    color: segmentColor(index))
                            }
                        }
                        if details.unlistedTokens > 0 {
                            legendRow(
                                "Not itemized", tokens: details.unlistedTokens, of: details.contextUsed,
                                color: .dockMetadataText
                            )
                            .help("Measured in the last request but not covered by Hermes’ category estimates.")
                        }
                    }
                } else {
                    Text("Context breakdown is unavailable.").foregroundStyle(Color.dockMetadataText)
                }
            } else {
                Text(loadingDetails ? "Loading context details…" : "Context details are unavailable.")
                    .foregroundStyle(Color.dockMetadataText)
            }
            Divider().overlay(Color.dockBorderLight)
            if let files = details?.files, !files.isEmpty {
                DisclosureGroup("Context files") {
                    ContextTreemap(
                        contributions: files.filter(\.loaded).map {
                            ContextContribution(
                                id: $0.id, label: $0.label, tokens: $0.estimatedTokens,
                                source: [$0.path, $0.note].compactMap { $0 }.joined(separator: " · "))
                        }, tint: segmentColor)
                    ForEach(files.filter { !$0.loaded || $0.estimatedTokens <= 0 }) { file in
                        Text("\(file.path) · \(file.note ?? file.status)").textSelection(.enabled)
                    }
                }
            }
            DisclosureGroup("Observed growth and compactions") {
                let owner = model.contextOwner
                let history = model.contextObservations.filter { $0.owner == owner }
                if history.isEmpty { Text("No changes observed in this pane.") }
                ForEach(Array(history.reversed()), id: \.date) { entry in
                    DockLabeledRow(
                        entry.date.formatted(date: .abbreviated, time: .standard),
                        value: entry.compacted ? "Compacted" : "\(entry.tokens) tokens")
                }
            }
            compactionSection(used: used, window: window, trigger: trigger)
            if let usage, usage.calls > 0 || usage.totalTokens > 0 {
                Divider().overlay(Color.dockBorderLight)
                sessionUsage(usage)
            }
        }
        .dockFont(.body)
        .foregroundStyle(Color.dockPrimaryText)
        .dockPadding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func contextHeader(used: Int, trigger: Int?, percent: Int) -> some View {
        let compacting = model.compactingSessionID == model.sessionID
        let modelName = [usage?.model, details?.model].compactMap { $0 }.first { !$0.isEmpty }
        let status: String =
            if compacting {
                "Summarizing earlier messages"
            } else if let trigger {
                used >= trigger
                    ? "Compacts on the next step"
                    : "\(SessionTokenFormatting.formatCompact(trigger - used)) until compaction"
            } else {
                "of the model’s window"
            }
        return HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Context").dockFont(.body, weight: .semibold)
                if let modelName {
                    Text(modelName).dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 2) {
                Text(compacting ? "Compacting" : "\(percent)%").dockFont(.body, weight: .semibold).monospacedDigit()
                    .foregroundStyle(compacting ? Color.dockAccent : Color.dockPrimaryText)
                Text(status).dockFont(.metadata).monospacedDigit().foregroundStyle(Color.dockMetadataText)
            }
        }
    }

    /// Use the reported window, not the estimated compaction trigger.
    private func usageBar(_ details: SessionContextSummary, scale: Int) -> some View {
        GeometryReader { geometry in
            HStack(spacing: 1) {
                ForEach(Array(details.categories.enumerated()), id: \.element.id) { index, category in
                    if category.tokens > 0 {
                        segmentColor(index)
                            .frame(width: max(2, geometry.size.width * share(category.tokens, of: scale)))
                    }
                }
                if details.unlistedTokens > 0 {
                    Color.dockMetadataText
                        .frame(width: max(2, geometry.size.width * share(details.unlistedTokens, of: scale)))
                }
            }
            .frame(width: geometry.size.width, alignment: .leading)
            .background(Color.dockMetadataText.opacity(0.25))
            .clipShape(Capsule())
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }

    private func share(_ tokens: Int, of total: Int) -> Double {
        total > 0 ? min(1, Double(tokens) / Double(total)) : 0
    }

    private func percentText(_ tokens: Int, of total: Int) -> String {
        let percent = share(tokens, of: total) * 100
        return percent > 0 && percent < 1 ? "<1%" : "\(Int(percent.rounded()))%"
    }

    private func segmentColor(_ index: Int) -> Color {
        DockAccentColor.allCases[index % DockAccentColor.allCases.count].fill
    }

    private func legendRow(_ label: String, tokens: Int, of total: Int, color: Color) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(label).foregroundStyle(Color.dockSecondaryText)
            Spacer(minLength: 12)
            Text(SessionTokenFormatting.formatCompact(tokens)).monospacedDigit()
            Text(percentText(tokens, of: total)).monospacedDigit().foregroundStyle(Color.dockMetadataText)
                .frame(width: 40, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private func compactionSection(used: Int, window: Int, trigger: Int?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Compaction").dockFont(.body, weight: .semibold).dockPadding(.bottom, 2)
            if isAutoCompactionOff {
                detailRow("Automatic", "Off")
            } else if let trigger {
                detailRow("Starts near", "\(SessionTokenFormatting.formatCompact(trigger)) tokens")
            } else {
                detailRow("Starts near", "Not reported")
            }
            detailRow(
                "Model window",
                "\(SessionTokenFormatting.formatCompact(used)) / \(SessionTokenFormatting.formatCompact(window)) (\(percentText(used, of: window)))"
            )
            if let details { detailRow("Reading", details.contextEstimated ? "Estimated" : "Reported by provider") }
            if let usage, usage.compactions > 0 { detailRow("Compactions so far", usage.compactions.formatted()) }
            if let last = model.compaction.last, last.sessionID == model.sessionID, let completed = last.completedAt,
                let change = last.confirmedReduction
            {
                detailRow(
                    last.isManual ? "Last, manual" : "Last, automatic",
                    completed.formatted(date: .omitted, time: .shortened))
                detailRow(
                    "Reduced",
                    "\(SessionTokenFormatting.formatCompact(change.before)) → \(SessionTokenFormatting.formatCompact(change.after))"
                )
            }
            if trigger != nil, details?.compressionThresholdTokens == nil {
                Text("Start point is estimated from your Hermes compression settings.")
                    .dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            compactAction
        }
    }

    /// Hidden when this chat is not the one the control center would act on (split columns).
    @ViewBuilder private var compactAction: some View {
        if let controlCenter, controlCenter.conversationModel === model {
            let busy = model.compactingSessionID == model.sessionID || model.status == .working || model.isSending
            HStack(spacing: 8) {
                if confirmingCompaction {
                    DockAsyncButton("Summarize now") {
                        if await controlCenter.compressActiveSession() { model.refreshSessionTokenUsage() }
                        confirmingCompaction = false
                    }
                    .buttonStyle(.dockPrimary)
                    Button("Cancel") { confirmingCompaction = false }.buttonStyle(.dockSecondary)
                } else {
                    Button("Compact now…") { confirmingCompaction = true }.buttonStyle(.dockSecondary)
                }
            }
            .disabled(busy)
            .help(busy ? "Available when Hermes finishes this turn." : "Replace earlier messages with a summary.")
            .dockPadding(.top, 4)
        }
    }

    private func sessionUsage(_ usage: SessionUsageSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Session usage").dockFont(.body, weight: .semibold).dockPadding(.bottom, 2)
            detailRow("Input", SessionTokenFormatting.formatCompact(usage.inputTokens))
            detailRow("Output", SessionTokenFormatting.formatCompact(usage.outputTokens))
            if usage.reasoningTokens > 0 {
                detailRow("Reasoning", SessionTokenFormatting.formatCompact(usage.reasoningTokens))
            }
            detailRow("API calls", usage.calls.formatted())
            if let hit = usage.cacheHitPercent { detailRow("Cache hit", "\(hit)%") }
            if let speed = SessionTokenFormatting.speed(
                tokensPerSecond: usage.tokensPerSecond, latency: usage.averageLatencySeconds)
            {
                detailRow("Speed", speed)
            }
            Text("Main conversation totals; background tasks like titles and compaction aren’t included.")
                .dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
        }
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(Color.dockSecondaryText)
            Spacer(minLength: 12)
            Text(value).monospacedDigit()
        }
    }
}

enum SessionTokenFormatting {
    static func format(_ tokens: Int) -> String {
        tokens < 1_000 ? "\(tokens) tokens" : "\(formatCompact(tokens)) tokens"
    }

    /// Hermes' rolling average over recent API calls; nil when it reported neither.
    static func speed(tokensPerSecond: Double?, latency: Double?) -> String? {
        let parts = [
            tokensPerSecond.map { String(format: "%.0f tok/s", $0) },
            latency.map { String(format: "%.1fs avg", $0) },
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func formatCompact(_ tokens: Int) -> String {
        switch tokens {
        case ..<1_000: "\(tokens)"
        case ..<1_000_000: String(format: "%.1fk", Double(tokens) / 1_000)
        default: String(format: "%.2fM", Double(tokens) / 1_000_000)
        }
    }
}

/// Stacked response choices for an active Hermes clarification. The composer
/// remains available for a custom response.
/// Prompts parked until the active turn settles; not yet submitted, so removable.
private struct QueuedPromptList: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: DockModel
    let prompts: [QueuedPrompt]
    @State private var dropTargetID: UUID?
    @State private var presentationRevision = 0

    var body: some View {
        let _ = presentationRevision
        VStack(alignment: .leading, spacing: 6) {
            let paused = prompts.contains(where: \.isLocallyPaused)
            HStack {
                LocalOutboxHeading(
                    count: prompts.count, paused: paused, held: prompts.first?.requiresExplicitSend == true,
                    accepted: model.queuedPromptSessionID.flatMap { model.redirectingPrompts[$0] }?.isQueuedByHermes
                        == true
                        || model.pendingSessionSends.contains {
                            $0.owner == model.composerDraftKey && $0.isQueuedAtGateway
                        }
                )
                .dockFont(.body, weight: .medium).foregroundStyle(Color.dockMetadataText)
                Spacer()
                Button(paused ? "Resume" : "Pause") { model.setLocalPause(!paused) }
                    .buttonStyle(.dockSecondary)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(prompts.enumerated()), id: \.element.id) { index, prompt in
                        HStack(spacing: 8) {
                            Text("\(index + 1)").monospacedDigit().dockFont(.metadata)
                            ForEach(prompt.images.prefix(1)) { image in
                                image.composerThumbnail(maximumPixelSize: 84)
                                    .frame(width: 28, height: 28)
                                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    .help(image.fileName)
                            }
                            if prompt.images.count > 1 {
                                Text("+\(prompt.images.count - 1)").dockFont(.metadata)
                                    .accessibilityLabel(
                                        prompt.images.count == 2
                                            ? "1 more image" : "\(prompt.images.count - 1) more images")
                            }
                            Text(label(for: prompt))
                                .dockFont(.body, weight: .medium)
                                .foregroundStyle(Color.dockPrimaryText)
                                .lineLimit(2)
                                .truncationMode(.tail)
                            Spacer(minLength: 0)
                            if !paused && !prompt.requiresExplicitSend {
                                Text(queueStatus.label).dockStatusPill(tint: nil, compact: true)
                                    .fixedSize().help(queueStatus.detail).accessibilityLabel(queueStatus.detail)
                            }
                            rowButton(.pencilSimple, label: "Edit in composer") { model.editQueuedPrompt(prompt.id) }
                            if !paused && model.canSteerQueuedPrompt(prompt) {
                                rowButton(.arrowBendDownRight, label: "Steer into the running turn") {
                                    model.steerQueuedPrompt(prompt.id)
                                }
                            } else if !paused && model.canSendQueuedPromptNow(prompt) {
                                rowButton(.arrowUp, label: "Stop the running turn and send this now") {
                                    model.sendQueuedPromptNow(prompt.id)
                                }
                            }
                            rowButton(.x, label: "Remove queued message") {
                                model.removeQueuedPrompt(prompt.id)
                            }
                        }
                        .draggable(prompt.id.uuidString)
                        .padding(.top, dropTargetID == prompt.id ? 14 : 0)
                        .contentShape(Rectangle())
                        .dropDestination(for: String.self) { items, _ in
                            dropTargetID = nil
                            guard let value = items.first, let id = UUID(uuidString: value),
                                id != prompt.id, prompts.contains(where: { $0.id == id })
                            else { return false }
                            model.reorderQueuedPrompt(id, before: prompt.id)
                            return true
                        } isTargeted: { targeted in
                            if targeted {
                                dropTargetID = prompt.id
                            } else if dropTargetID == prompt.id {
                                dropTargetID = nil
                            }
                        }
                        .dockContextMenu {
                            Button("Edit in composer") { model.editQueuedPrompt(prompt.id) }
                            Button("Move up", icon: .arrowUp) { model.moveQueuedPrompt(prompt.id, offset: -1) }
                            Button("Move down", icon: .arrowDown) { model.moveQueuedPrompt(prompt.id, offset: 1) }
                        }
                        .transition(
                            DockMotion.reveal(from: .bottom, reduceMotion: reduceMotion)
                        )
                        .dockPadding(.leading, 10)
                        .dockPadding(.trailing, 8)
                        .dockPadding(.vertical, 7)
                        .background(
                            DockThemeShape(cornerRadius: DockLayout.controlRadius)
                                .fill(Color.dockControlSurface)
                                .overlay {
                                    DockThemeShape(cornerRadius: DockLayout.controlRadius)
                                        .stroke(Color.dockBorderLight, lineWidth: DockLayout.hairline)
                                }
                        )
                        .overlay(alignment: .topLeading) {
                            Capsule()
                                .fill(Color.dockAccent)
                                .frame(height: 2)
                                .scaleEffect(x: dropTargetID == prompt.id ? 1 : 0, y: 1, anchor: .leading)
                                .animation(
                                    DockMotion.animation(reduceMotion: reduceMotion, duration: 0.14),
                                    value: dropTargetID == prompt.id
                                )
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                        .animation(DockMotion.disclosure(reduceMotion: reduceMotion), value: dropTargetID)
                    }
                }
            }
            .frame(maxHeight: 144)
            .fixedSize(horizontal: false, vertical: true)
        }
        .animation(DockMotion.disclosure(reduceMotion: reduceMotion), value: prompts.map(\.id))
        .onReceive(
            Publishers.MergeMany(
                DockModel.change(model.$sessionID), DockModel.change(model.$sessionStorageID),
                DockModel.change(model.$sessionTranscriptLoadState), DockModel.change(model.$status),
                DockModel.changed(model.$isHermesConnected), model.conversationQueueChanges.eraseToAnyPublisher(),
                DockModel.changed(model.$isSending),
                DockModel.change(model.$interruptState), DockModel.change(model.$redirectingPrompts),
                DockModel.change(model.$pendingSessionSends))
        ) { _ in presentationRevision &+= 1 }
    }

    private var queueStatus: (label: String, detail: String) {
        if model.status == .needsApproval { return ("Approval", "Waiting for approval") }
        if !model.isHermesConnected || model.reconcilingGateway { return ("Waiting", "Waiting for gateway") }
        return model.isSending ? ("Waiting", "Waiting for current turn") : ("Queued", "Queued locally")
    }

    private func rowButton(_ icon: Ph, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            DockIcon(icon)
                .dockFont(.compactStatus, weight: .semibold)
                .foregroundStyle(Color.dockSecondaryText)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .help(label)
        .accessibilityLabel(label)
    }

    private func label(for prompt: QueuedPrompt) -> String {
        var parts: [String] = []
        parts.append(contentsOf: prompt.pdfURLs.map { "[PDF: \($0.lastPathComponent)]" })
        parts.append(contentsOf: prompt.contexts.map { "[\($0.title)]" })
        if !prompt.text.isEmpty {
            parts.append(
                prompt.contexts.reduce(prompt.text) { value, context in
                    context.inlineToken.map { value.replacingOccurrences(of: $0, with: "[" + context.title + "]") }
                        ?? value
                })
        }
        return parts.joined(separator: " ")
    }
}

enum ComposerCompletionKey {
    case up, down, tab, enter, escape

    init?(keyCode: UInt16) {
        switch keyCode {
        case 126: self = .up
        case 125: self = .down
        case 48: self = .tab
        case 36, 76: self = .enter
        case 53: self = .escape
        default: return nil
        }
    }
}

extension String {
    var markdownBullets: String { replacingOccurrences(of: "(?m)^• ", with: "- ", options: .regularExpression) }
    var displayBullets: String { replacingOccurrences(of: "(?m)^- ", with: "• ", options: .regularExpression) }
}

/// The AI's todo plan and running background tasks, pinned above the input.
private struct PinnedWorkStrip: View {
    let model: DockModel
    @State private var presentationRevision = 0

    var body: some View {
        let _ = presentationRevision
        content.onReceive(
            Publishers.MergeMany(
                DockModel.change(model.$sessionID), DockModel.change(model.$sessionStorageID),
                DockModel.change(model.$status), DockModel.change(model.$todoPlan),
                DockModel.change(model.$backgroundTasks), model.latestPlanPromptChanges)
        ) { _ in presentationRevision &+= 1 }
    }

    @ViewBuilder private var content: some View {
        let plan = model.currentTodoPlan
            .flatMap { model.status == .working && $0.done < $0.items.count ? $0 : nil }
        let tasks = model.currentSessionBackgroundTasks.filter { $0.status == .running }
        if plan != nil || !tasks.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if let plan {
                    ComposerTodoPlanView(plan: plan, isWorking: model.status == .working)
                        .id(plan.sessionID)
                }
                if !tasks.isEmpty {
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(tasks) { task in
                                HStack(spacing: 6) {
                                    DockActivityIndicator(state: .running)
                                    Text(task.prompt).lineLimit(1).truncationMode(.tail)
                                        .dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                                    Text("background").dockFont(.compactStatus, weight: .regular, design: .monospaced)
                                        .foregroundStyle(Color.dockMetadataText)
                                    Spacer(minLength: 0)
                                }
                                .dockPadding(.horizontal, 8)
                                .frame(minHeight: 28)
                            }
                        }
                    }
                    .frame(maxHeight: 96)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .dockPadding(4)
        }
    }
}

struct RunningProcessesPresentation {
    let count: String
    let preview: String?

    init(_ processes: [ProcessSummary]) {
        let running = processes.filter { $0.state == "running" }
        count = running.isEmpty ? "Finished" : "\(running.count) running"
        let output = running.last?.latestOutput
        preview = output?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? output : nil
    }
}

/// Hermes background terminal processes for the current session, with a stop button each.
struct RunningProcessesStrip: View {
    @Environment(\.dockHostVisible) private var hostVisible
    let model: DockModel
    @StateObject private var projection: SessionProcessProjection
    var isTurnActive = false
    @State private var isExpanded = false
    @State private var pending: ProcessStopConfirmation?
    @State private var presentationRevision = 0

    init(control: ControlCenterModel, model: DockModel, isTurnActive: Bool) {
        self.model = model
        self.isTurnActive = isTurnActive
        _projection = StateObject(wrappedValue: SessionProcessProjection(control: control, model: model))
    }

    var body: some View {
        let _ = presentationRevision
        content
            .onReceive(
                Publishers.Merge(
                    DockModel.change(model.$sessionID), DockModel.change(model.$isHermesConnected))
            ) { _ in presentationRevision &+= 1 }
            // A lost connection says nothing about what still runs.
            .onReceive(projection.$processes.combineLatest(model.$isHermesConnected)) { processes, connected in
                model.backgroundProcesses.update(connected ? processes : [])
            }
            .onAppear { if hostVisible { projection.startObserving() } }
            .onChange(of: hostVisible) { _, visible in
                if visible { projection.startObserving() } else { projection.stopObserving() }
            }
            .onDisappear { projection.stopObserving() }
            // Processes outlive the turn that started them, so poll while a turn runs or any are listed.
            .task(
                id: "\(model.sessionID ?? ""):\(model.isHermesConnected):\(hostVisible):"
                    + "\(isTurnActive || !projection.processes.isEmpty)"
            ) {
                projection.reset(for: model.sessionID)
                guard hostVisible else { return }
                await projection.poll()
                while !Task.isCancelled {
                    guard isTurnActive || !projection.processes.isEmpty else { return }
                    try? await Task.sleep(for: .seconds(5))
                    guard !Task.isCancelled else { return }
                    await projection.poll()
                }
            }
    }

    @ViewBuilder private var content: some View {
        if !projection.processes.isEmpty && model.sessionID == projection.sessionID {
            let presentation = RunningProcessesPresentation(projection.processes)
            DisclosureGroup(isExpanded: $isExpanded) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        processRows
                    }
                }
                .frame(maxHeight: 120)
                .fixedSize(horizontal: false, vertical: true)
            } label: {
                HStack(alignment: .top, spacing: 8) {
                    DockIcon(.terminal, size: 14, color: .dockSecondaryText)
                        .frame(width: 14, height: 14).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Background processes").dockFont(.body, weight: .semibold)
                            .foregroundStyle(Color.dockPrimaryText)
                        if !isExpanded, let preview = presentation.preview {
                            Text(preview).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                                .lineLimit(1).truncationMode(.tail).help(preview)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(presentation.count).dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                        .fixedSize()
                }
            }
            .disclosureGroupStyle(DockDisclosureGroupStyle(alignment: .top))
            .dockPadding(.horizontal, 12)
            .dockPadding(.vertical, 8)
            .dockConfirmation(
                "Stop Hermes Process?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })
            ) {
                if let confirmation = pending {
                    Button("Stop \(confirmation.process.name)", role: .destructive) {
                        Task {
                            _ = await projection.stop(confirmation)
                            pending = nil
                        }
                    }
                }
                Button("Cancel", role: .cancel) { pending = nil }
            }
        }
    }

    @ViewBuilder private var processRows: some View {
        ForEach(projection.processes) { process in
            HStack(alignment: .top, spacing: 8) {
                Group {
                    if process.state == "running" {
                        DockStatusDot(tone: .working, size: 7, pulses: true)
                    } else {
                        DockIcon(
                            process.state == "killed" ? .minusCircle : .checkCircle, size: 14,
                            color: .dockMetadataText)
                    }
                }.frame(width: 14, height: 14).accessibilityHidden(true)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 8) {
                        processText(process).frame(minWidth: 120, maxWidth: .infinity, alignment: .leading)
                        stopButton(process)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        processText(process)
                        stopButton(process)
                    }
                }
            }
        }
    }

    private func processText(_ process: ProcessSummary) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(process.name).lineLimit(1).truncationMode(.middle)
                .dockFont(.metadata, weight: .regular, design: .monospaced).foregroundStyle(Color.dockPrimaryText)
                .help(process.detail ?? process.name)
            Text(process.state.capitalized).dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
            if let latest = process.latestOutput {
                Text(latest).lineLimit(1).truncationMode(.tail)
                    .dockFont(.metadata).foregroundStyle(Color.dockMetadataText).help(latest)
            }
        }
    }

    @ViewBuilder private func stopButton(_ process: ProcessSummary) -> some View {
        if process.state == "running" {
            Button("Stop") { pending = projection.confirmation(for: process) }
                .buttonStyle(.dockCompact).dockFont(.metadata).foregroundStyle(Color.dockWarning)
                .accessibilityLabel("Stop \(process.name)")
        }
    }
}

/// The shoulders of the send arrow fold into the stop square. The button
/// and its hit target remain stationary when the action changes.
private struct ComposerSubmitMark: Shape {
    var stop: CGFloat

    var animatableData: CGFloat {
        get { stop }
        set { stop = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let t = min(1, max(0, stop))
        func point(_ x: CGFloat, _ y: CGFloat, _ endX: CGFloat, _ endY: CGFloat) -> CGPoint {
            CGPoint(
                x: rect.minX + rect.width * (x + (endX - x) * t),
                y: rect.minY + rect.height * (y + (endY - y) * t))
        }
        var path = Path()
        path.move(to: point(0.5, 0.03, 0.5, 0.12))
        path.addLine(to: point(0.96, 0.48, 0.88, 0.12))
        path.addLine(to: point(0.81, 0.63, 0.88, 0.5))
        path.addLine(to: point(0.59, 0.40, 0.88, 0.7))
        path.addLine(to: point(0.59, 0.97, 0.88, 0.88))
        path.addLine(to: point(0.41, 0.97, 0.12, 0.88))
        path.addLine(to: point(0.41, 0.40, 0.12, 0.7))
        path.addLine(to: point(0.19, 0.63, 0.12, 0.5))
        path.addLine(to: point(0.04, 0.48, 0.12, 0.12))
        path.closeSubpath()
        return path
    }
}

extension ImageAttachment {
    @MainActor @ViewBuilder func composerThumbnail(maximumPixelSize: Int) -> some View {
        AttachmentThumbnailView(
            url: fileURL, maximumPixelSize: maximumPixelSize, contentMode: .fill, placeholderIcon: .image,
            pasteThumbnail: pasteThumbnail, staging: staging)
    }
}
