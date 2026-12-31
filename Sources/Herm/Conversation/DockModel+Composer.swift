import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

extension DockModel {
    var reasoningVariantSelection: Binding<HermesReasoningVariant?> {
        Binding(
            get: {
                self.sessionID == nil
                    ? self.draftReasoningVariant ?? self.defaultReasoningVariant : self.sessionReasoningVariant
            },
            set: { variant in
                guard let variant else { return }
                if self.sessionID == nil {
                    self.updateDefaultReasoning(variant)
                } else {
                    self.updateSessionReasoning(variant)
                }
            })
    }

    /// Sends the composer draft, or a queued prompt without touching the draft.
    /// The optional callback reports RPC submission, not completion of the turn.
    func send(
        _ queued: QueuedPrompt? = nil, queueRuntimeID: String? = nil,
        retry: SessionPendingSend? = nil, recovery: SessionSendRecovery.Record? = nil,
        onSubmission: ((String?) -> Void)? = nil
    ) {
        let fromComposer = queued == nil && retry == nil
        if fromComposer, composer.peerBotMention != nil {
            submitPeerBotMessage()
            return
        }
        guard !isGatewayNetworkOffline, secondaryGatewaySettings == nil || isHermesConnected else { return }
        let queueOwner = queueRuntimeID.flatMap { _ in queued?.sessionID }
        let isForeground = queueRuntimeID == nil || queueRuntimeID == sessionID
        let originalText = retry?.snapshot.text ?? queued?.text ?? draft
        let prompt = originalText.trimmingCharacters(in: .whitespacesAndNewlines)
        let attachedImages = retry?.snapshot.images ?? queued?.images ?? pendingImages
        let attachedPDFs = retry?.snapshot.pdfURLs ?? (queued == nil ? pendingPDFURLs : queued?.pdfURLs ?? [])
        let contexts = retry?.snapshot.contexts ?? (queued == nil ? attachedContexts : queued?.contexts ?? [])
        let quote = retry == nil ? (queued == nil ? replyQuote : queued?.replyQuote) : retry?.snapshot.replyQuote
        let botMentions = ComposerBotMention.rebasing(
            retry?.snapshot.botMentions ?? queued?.botMentions ?? composer.botMentions, from: originalText, to: prompt)
        guard !prompt.isEmpty || !attachedImages.isEmpty || !attachedPDFs.isEmpty || !contexts.isEmpty,
            !isForeground
                || (conversationQueue?.lostTurn == nil && !isSending && sessionActionsReady
                    && !isUpdatingSessionModel && !isUpdatingSessionFast
                    && !isRestoringSession && interruptState != .requesting
                    && (sessionID != nil || (newSessionCreationAuthorized && !isCreatingSession)))
        else { return }

        if fromComposer, hasQueuedOrRedirectingPrompt {
            queueDraft(resumePausedQueue: true)
            return
        }

        if let queued, let bot = queued.botRecipient,
            let request = ComposerMentionPresentation.botRelayRequest(in: prompt, profileIDs: [bot.id])
        {
            sendDirectBotRequest(
                profileID: bot.id, displayName: bot.name, text: request.text,
                chatSessionID: bot.chat?.sessionID, quote: queued.replyQuote, originalText: prompt,
                botMentions: botMentions, clearsComposer: false)
            return
        }

        // A slash command takes a forwarded message as part of its argument.
        let commandLine = ChatContext.prompt(prompt, contexts: contexts)
        if retry == nil, attachedImages.isEmpty, attachedPDFs.isEmpty,
            contexts.allSatisfy({ $0.kind == .forwarded }), ComposerSlashCommand(prompt) != nil,
            let command = ComposerSlashCommand(commandLine)
        {
            if queued == nil {
                draft = ""
                attachedContexts = []
                replyQuote = nil
                clearAttachmentErrors()
            }
            runSlashCommand(command, echo: commandLine)
            return
        }

        let text: String
        let imageIDs = attachedImages.map(\.id)
        let isAttachmentOnly = prompt.isEmpty && contexts.isEmpty
        if !isAttachmentOnly {
            let quoted = quote?.composing(prompt)
            text = ChatContext.prompt(
                ComposerCompletion.pathifyingBareRefs(quoted ?? prompt), contexts: contexts, imageIDs: imageIDs)
        } else if !attachedPDFs.isEmpty {
            text = attachedImages.isEmpty && attachedPDFs.count == 1 ? "[document]" : "[attachments]"
        } else {
            text = "[image]"
        }
        let isVoiceTurn =
            recovery?.voiceTurn
            ?? (isForeground && voiceState.isNativeConversationActive && voiceSessionID == sessionID)
        let capturedDestination = queueOwner.map {
            QuickDestination(
                profileID: queued?.profileID, sessionID: $0,
                title: (isForeground ? currentSessionTitle : nil) ?? "Session")
        }
        let mentionProfiles =
            recovery?.mentionProfiles ?? (queueOwner == nil ? composerMentionProfiles : queued?.mentionProfiles ?? [])
        let sessionBeforeSend = queueRuntimeID ?? sessionID
        let sendOwner =
            isForeground
            ? composerDraftKey : SessionComposerDraft.Key(profileID: queued?.profileID, sessionID: queueOwner)
        let profile = queueOwner == nil ? sessionProfileID ?? profileScopeID : queued?.profileID
        let browserOwner = (queueOwner ?? navigationSessionID).map {
            SessionBrowserKey(profileID: profile, sessionID: $0)
        }
        let sharedBrowserTabs = contexts.compactMap(\.sharedBrowserTab)
        func scoped(_ params: [String: Any]) -> [String: Any] {
            guard let profile else { return params }
            return params.merging(["profile": profile]) { _, captured in captured }
        }

        let botActivityID = sessionBeforeSend.flatMap { eventSessionID in
            inFlightBotActivities.values.first { $0.botChatSessionID == eventSessionID }?.activityID
        }
        let sendGeneration = sessionResumeGeneration
        guard retry != nil || pendingSessionSends.count < 256 else {
            if let queued { queuedPrompts.insert(queued, at: 0) }
            let message = "Too many messages await confirmation. Check your conversations before sending."
            if isForeground {
                messages.append(ChatMessage(role: .hermes, text: message))
            } else {
                actionErrors.report("Could not send queued message", message: message)
            }
            onSubmission?(message)
            return
        }
        let retryDirectory = retry.flatMap { sendRecoveryDirectory(for: $0.owner, id: $0.id) }
        if let retryDirectory, !SessionSendRecovery.active.insert(retryDirectory.path).inserted { return }
        sessionStopAttempts[sendOwner] = nil
        if isForeground, interruptState.isFailed { interruptState = .idle }
        let snapshot = SessionComposerDraft(
            text: originalText, images: attachedImages, pdfURLs: attachedPDFs, contexts: contexts,
            replyQuote: quote, attachmentError: fromComposer ? pendingAttachmentError : nil,
            pdfError: fromComposer ? pendingPDFError : nil, botMentions: botMentions)
        if fromComposer {
            draft = ""
            pendingImages = []
            pendingPDFURLs = []
            attachedContexts = []
            replyQuote = nil
            clearAttachmentErrors()
            restorePendingSendIfPossible(for: sendOwner)
        }
        let sendID = retry?.id ?? UUID()
        let attemptID = UUID()
        if retry != nil, let index = pendingSessionSends.firstIndex(where: { $0.id == sendID }) {
            pendingSessionSends[index].phase = .preparing
        } else {
            let visibleContexts = contexts.filter { $0.attachmentURL == nil }
            let visibleText =
                isAttachmentOnly
                ? ""
                : ChatContext.prompt(
                    ComposerCompletion.pathifyingBareRefs(quote?.composing(prompt) ?? prompt),
                    contexts: visibleContexts,
                    imageIDs: imageIDs
                )
            let attachmentLabels =
                contexts.compactMap { context in context.attachmentURL.map { "[File: \($0.lastPathComponent)]" } }
                + attachedPDFs.map { "[PDF: \($0.lastPathComponent)]" }
            let transcriptText = (attachmentLabels + [visibleText]).filter { !$0.isEmpty }.joined(separator: "\n")
            var message = ChatMessage(
                role: .user, text: transcriptText, images: attachedImages.map(\.image),
                botMentions: ComposerBotMention.rebasing(botMentions, from: prompt, to: transcriptText),
                attachmentURLs: contexts.compactMap(\.attachmentURL) + attachedPDFs)
            if !contexts.isEmpty || !attachedPDFs.isEmpty || quote != nil {
                message.recall = ComposerRecall(text: prompt, contexts: contexts, quote: quote)
            }
            if isForeground { appendChatMessage(message) }
            pendingSessionSends.append(
                SessionPendingSend(
                    id: sendID, owner: sendOwner, snapshot: snapshot, message: message,
                    baselineRowID: isForeground ? transcriptMessageIDsByRowID.keys.max() ?? 0 : nil))
        }
        if let queueOwner { queuedSubmissions[queueOwner] = sendID }

        if isForeground {
            status = .working
            isSending = true
            if let sessionID { turnStartedAtBySession[sessionID] = Date() }
            if voiceState.isNativeConversationActive, !isVoicePromptActive {
                nativeVoiceCapture.receivedTranscript(hasText: true)
                voiceState = .thinking
            }
        }
        DebugLog.write("model: send started (\(prompt.count) characters, images: \(attachedImages.count))")

        Task {
            @MainActor func ownsForeground(_ runtimeID: String?) -> Bool {
                self.sessionResumeGeneration == sendGeneration && self.sessionID == runtimeID
            }
            @MainActor func canSubmit(to runtimeID: String?) -> Bool {
                guard !hasShutDown else { return false }
                if isForeground, conversationQueue?.lostTurn != nil { return false }
                if let queueOwner { return queuedSubmissions[queueOwner] == sendID }
                return ownsForeground(runtimeID)
            }
            var submissionReported = false
            var recoveryDirectory = retryDirectory
            var record = recovery
            var retainRecovery = retry != nil
            @MainActor func recoverUnsubmittedPrompt() {
                if let retry {
                    guard let index = pendingSessionSends.firstIndex(where: { $0.id == sendID }) else { return }
                    if let recovery, let recoveryDirectory, record?.attemptID != recovery.attemptID {
                        do { try SessionSendRecovery.save(recovery, in: recoveryDirectory) } catch {
                            actionErrors.report("Could not save pending message recovery", error: error)
                            pendingSessionSends[index].phase = .uncertain
                            return
                        }
                    }
                    pendingSessionSends[index] = retry
                } else {
                    retainRecovery = false
                    recoverPendingSend(sendID)
                }
            }
            defer {
                if let queueOwner, queuedSubmissions[queueOwner] == sendID { queuedSubmissions[queueOwner] = nil }
                if !submissionReported {
                    if pendingSessionSends.contains(where: { $0.id == sendID && $0.phase == .preparing }) {
                        recoverUnsubmittedPrompt()
                        if ownsForeground(sessionID) {
                            isSending = false
                            if status == .working && streamingMessageID == nil { status = .idle }
                        }
                    }
                    onSubmission?("The selected conversation changed. Check Activity before retrying.")
                }
                if let recoveryDirectory {
                    SessionSendRecovery.active.remove(recoveryDirectory.path)
                    if !retainRecovery {
                        do { try SessionSendRecovery.remove(recoveryDirectory) } catch {
                            actionErrors.report("Could not clear pending message recovery", error: error)
                        }
                    }
                }
                if !sharesMacWorkspace,
                    let pending = pendingSessionSends.first(where: { $0.id == sendID && $0.phase == .uncertain }),
                    pending.owner == composerDraftKey, sessionResumeGeneration == sendGeneration
                {
                    let owner = pending.owner
                    Task { await checkDeliveryStatus(owner: owner, generation: sendGeneration) }
                }
            }
            do {
                if record == nil {
                    for image in attachedImages { try await image.waitForStaging() }
                    guard canSubmit(to: sessionBeforeSend) else { return }
                }
                try await sessionRPCClient.connect()
                guard canSubmit(to: sessionBeforeSend) else { return }
                var targetSessionID = sessionBeforeSend
                if ownsForeground(sessionBeforeSend), sessionID == nil || pendingWorktreeDirectory != nil {
                    targetSessionID = try await createAuthorizedSession(source: HermesFeatureIDs.sessionSource)
                }
                guard let promptSessionID = targetSessionID else {
                    throw HermesGateway.GatewayError.malformedResponse
                }
                guard canSubmit(to: promptSessionID) else { return }
                if sessionBeforeSend == nil, let index = pendingSessionSends.firstIndex(where: { $0.id == sendID }) {
                    pendingSessionSends[index].owner = composerDraftKey
                }
                touchSession(sessionID: promptSessionID, at: Date(), preview: text)
                if record == nil,
                    let pending = pendingSessionSends.first(where: { $0.id == sendID }),
                    let directory = sendRecoveryDirectory(for: pending.owner, id: sendID)
                {
                    recoveryDirectory = directory
                    SessionSendRecovery.active.insert(directory.path)
                    record = try await SessionSendRecovery.stage(
                        .init(
                            id: sendID, messageID: pending.message.id, timestamp: pending.message.timestamp,
                            text: snapshot.text, displayText: pending.message.text, quote: snapshot.replyQuote,
                            imageURLs: attachedImages.map(\.fileURL), pdfURLs: attachedPDFs, contexts: contexts,
                            imageIDs: contexts.contains { $0.browserReviewImages != nil } ? imageIDs : nil,
                            mentionProfiles: mentionProfiles, baselineRowID: pending.baselineRowID,
                            voiceTurn: isVoiceTurn, attemptID: attemptID
                        ),
                        in: directory)
                    guard canSubmit(to: promptSessionID) else { return }
                }

                let files = (record?.contexts ?? contexts).compactMap(\.attachmentURL)
                let pdfs = record?.pdfURLs ?? attachedPDFs
                let images = record?.imageURLs ?? attachedImages.map(\.fileURL)
                let limits = try await AttachmentPayload.preflight(
                    files.map { ($0, AttachmentPayload.contextLimit) } + pdfs.map { ($0, AttachmentPayload.pdfLimit) }
                        + images.map { ($0, AttachmentPayload.imageLimit) })
                guard canSubmit(to: promptSessionID) else { return }
                var fileReferences: [String] = []
                if !attachedPDFs.isEmpty || contexts.contains(where: { $0.attachmentURL != nil }) {
                    let capabilities = try await sessionRPCClient.request(
                        HermesFeatureIDs.ID.gatewayCapabilities.rawValue, params: [:])
                    guard capabilities["per_session_exclusive_submit"] as? Bool == true else {
                        throw QuickDraftError.message(
                            "This Hermes runtime cannot confirm protected file attachments. Your files are retained; text files can also be inserted using Paste as text."
                        )
                    }
                }
                for url in files {
                    let encoded = try await AttachmentPayload.encoded(at: url, maximumBytes: limits[url] ?? 0)
                    guard canSubmit(to: promptSessionID) else { return }
                    let attached = try await sessionRPCClient.request(
                        HermesFeatureIDs.ID.fileAttach.rawValue,
                        params: scoped([
                            "session_id": promptSessionID,
                            "data_url": "data:application/octet-stream;base64," + encoded,
                            "name": url.lastPathComponent,
                        ]))
                    guard attached["attached"] as? Bool == true,
                        let reference = attached["ref_text"] as? String, reference.hasPrefix("@file:"),
                        !reference.contains("\n")
                    else {
                        throw QuickDraftError.message(
                            "Hermes could not attach the file. The draft context is retained for retry.")
                    }
                    fileReferences.append(reference)
                }
                for attachedPDF in pdfs {
                    let encoded = try await AttachmentPayload.encoded(
                        at: attachedPDF, maximumBytes: limits[attachedPDF] ?? 0)
                    guard canSubmit(to: promptSessionID) else { return }
                    let result = try await sessionRPCClient.request(
                        HermesFeatureIDs.ID.fileAttach.rawValue,
                        params: scoped([
                            "session_id": promptSessionID,
                            "data_url": "data:application/pdf;base64," + encoded,
                            "name": attachedPDF.lastPathComponent,
                        ]))
                    guard result["attached"] as? Bool == true,
                        let reference = result["ref_text"] as? String, reference.hasPrefix("@file:"),
                        !reference.contains("\n")
                    else {
                        throw QuickDraftError.message(
                            "Hermes could not attach the PDF. The draft is retained for retry.")
                    }
                    fileReferences.append(reference)
                }
                let material = fileReferences.isEmpty ? text : text + "\n\n" + fileReferences.joined(separator: "\n")
                let annotated = ComposerMentionPresentation.annotatedPrompt(material, profileIDs: mentionProfiles)
                var promptImages: [HermesPromptImage] = []
                for url in images {
                    let base64 = try await AttachmentPayload.encoded(at: url, maximumBytes: limits[url] ?? 0)
                    guard canSubmit(to: promptSessionID) else { return }
                    let attachResult = try await sessionRPCClient.request(
                        HermesFeatureIDs.ID.imageAttachBytes.rawValue,
                        params: scoped([
                            "session_id": promptSessionID,
                            "content_base64": base64,
                            "filename": url.lastPathComponent,
                        ])
                    )
                    promptImages.append(
                        try HermesPromptImage(receipt: attachResult, requiresReference: sessionRPCClient.nativeVerified)
                    )
                }
                let imageFields = try HermesPromptImage.submissionFields(promptImages, sendID: attemptID)

                guard canSubmit(to: promptSessionID) else { return }
                let baselineAttempt = UUID()
                let baselineOrigin =
                    capturedDestination
                    ?? QuickDestination(
                        profileID: sessionProfileID, sessionID: navigationSessionID ?? promptSessionID,
                        title: currentSessionTitle ?? "Session")
                var baselineDirectory =
                    (ownsForeground(promptSessionID) ? sessionWorkspace?.cwd : nil)
                    ?? createdSessionProjectPaths[promptSessionID]
                if secondaryGatewaySettings == nil, sharesMacWorkspace, baselineDirectory == nil {
                    let origin = HermesSession(
                        id: baselineOrigin.sessionID ?? promptSessionID, profileID: baselineOrigin.profileID,
                        title: baselineOrigin.title, preview: "", startedAt: nil, messageCount: 0,
                        source: HermesFeatureIDs.sessionSource)
                    baselineDirectory = try? await HermesWorkflowRPC(
                        client: controlRPCClient, profileID: baselineOrigin.profileID
                    ).sessionDirectory(origin)
                    guard canSubmit(to: promptSessionID) else { return }
                }
                if secondaryGatewaySettings == nil, sharesMacWorkspace, let directory = baselineDirectory {
                    await DeveloperWorkflowModel.shared.captureTurnBaseline(
                        origin: baselineOrigin, path: directory, attemptID: baselineAttempt)
                    guard canSubmit(to: promptSessionID) else { return }
                }
                var outgoingText = isVoiceTurn ? VoicePrompts.conversationPrompt(annotated) : annotated
                if !isVoiceTurn, secondaryGatewaySettings == nil, sharesMacWorkspace {
                    let localProfile = profile ?? "default"
                    let designSession = storageIDsByRuntimeID[promptSessionID] ?? promptSessionID
                    let file = DesignFile(profile: localProfile, session: designSession)
                    try await designDrafts.savePending(to: file)
                    guard canSubmit(to: promptSessionID) else { return }
                    outgoingText = DesignCommand.prompt(outgoingText, file: file)
                    if outgoingText != annotated, !FileManager.default.fileExists(atPath: file.url.path) {
                        try await Task.detached(priority: .userInitiated) {
                            try file.prepare(profile: localProfile, session: designSession, runtime: promptSessionID)
                        }.value
                        guard canSubmit(to: promptSessionID) else { return }
                    }
                }
                guard !contexts.contains(where: BrowserPageContext.needsReattachment),
                    sharedBrowserTabs.allSatisfy({ $0.owner == browserOwner })
                else { throw PromptAdmissionError.sharedBrowserUnavailable }
                guard let index = pendingSessionSends.firstIndex(where: { $0.id == sendID }) else { return }
                if var saved = record, let recoveryDirectory {
                    saved.attemptID = attemptID
                    saved.submittedText = outgoingText
                    try SessionSendRecovery.save(saved, in: recoveryDirectory)
                    record = saved
                    pendingSessionSends[index].recoveryAttemptID = attemptID
                    retainRecovery = true
                }
                pendingSessionSends[index].phase = .submitting
                pendingSessionSends[index].submittedText = outgoingText
                let submitParams = scoped(
                    imageFields.merging([
                        "session_id": promptSessionID,
                        "text": outgoingText,
                        "voice_turn": isVoiceTurn, "queued": queued != nil,
                    ]) { _, prompt in prompt })
                let acknowledgment: [String: Any]
                do {
                    acknowledgment = try await sessionRPCClient.request(
                        HermesFeatureIDs.ID.promptSubmit.rawValue, params: submitParams,
                        sharedBrowserTabs: sharedBrowserTabs)
                } catch let refusal as NSError
                    where !sharesMacWorkspace
                    && HermesGateway.promptRefusalRequiresResume(refusal)
                {
                    guard let pendingIndex = pendingSessionSends.firstIndex(where: { $0.id == sendID }),
                        pendingSessionSends[pendingIndex].phase == .submitting
                    else { throw refusal }
                    pendingSessionSends[pendingIndex].phase = .preparing
                    guard canSubmit(to: promptSessionID) else { return }
                    let storedID = capturedDestination?.sessionID ?? sessionStorageID ?? promptSessionID
                    let resumed = try await sessionRPCClient.request(
                        HermesFeatureIDs.ID.sessionResume.rawValue,
                        params: scoped([
                            "session_id": storedID, "source": HermesFeatureIDs.sessionSource,
                            "defer_history": true, "omit_messages": true,
                        ]))
                    guard canSubmit(to: promptSessionID) else { return }
                    let info = resumed["info"] as? [String: Any] ?? resumed
                    let resumedProfiles = [resumed["profile"], info["profile_name"], info["profile"]]
                        .compactMap { Self.normalizedProfileID($0 as? String) }
                    // A different runtime needs the normal session-open path to rebind its transcript and inputs.
                    guard resumed["session_id"] as? String == promptSessionID,
                        Self.resumeResponseProvesSessionOwnership(
                            requestedSessionID: storedID, resolvedSessionID: promptSessionID, result: resumed),
                        resumedProfiles.allSatisfy({ $0 == (Self.normalizedProfileID(profile) ?? "default") }),
                        let retryIndex = pendingSessionSends.firstIndex(where: { $0.id == sendID })
                    else { throw refusal }
                    pendingSessionSends[retryIndex].phase = .submitting
                    acknowledgment = try await sessionRPCClient.request(
                        HermesFeatureIDs.ID.promptSubmit.rawValue, params: submitParams,
                        sharedBrowserTabs: sharedBrowserTabs)
                }
                if secondaryGatewaySettings == nil, sharesMacWorkspace,
                    acknowledgment["status"] as? String == "streaming"
                {
                    DeveloperWorkflowModel.shared.acknowledgeTurnBaseline(
                        origin: baselineOrigin, attemptID: baselineAttempt)
                }
                let accepted =
                    ["streaming", "queued", "redirected", "steered"].contains(acknowledgment["status"] as? String ?? "")
                    || acknowledgment["voice_stopped"] as? Bool == true
                if let index = pendingSessionSends.firstIndex(where: { $0.id == sendID }) {
                    pendingSessionSends[index].phase = accepted ? .acknowledged : .uncertain
                    pendingSessionSends[index].acceptedStatus = acknowledgment["status"] as? String
                    pendingSessionSends[index].admissionID = acknowledgment["admission_id"] as? String
                    let owner = pendingSessionSends[index].owner
                    if owner == composerDraftKey, ownsForeground(promptSessionID),
                        currentTurnRuntimeID == promptSessionID, let admissionID = currentTurnAdmissionID,
                        pendingSessionSends[index].isQueuedAtGateway,
                        pendingSessionSends[index].admissionID == admissionID
                    {
                        pendingSessionSends[index].markQueuedTurnStarted(at: streamingResponseStartedAt ?? .now)
                        markSendRecoveryStarted(pendingSessionSends[index])
                    } else if pendingSessionSends[index].isQueuedAtGateway, var saved = record, let recoveryDirectory {
                        saved.queued = true
                        saved.queuedAdmissionID = pendingSessionSends[index].admissionID
                        do { try SessionSendRecovery.save(saved, in: recoveryDirectory) } catch {
                            actionErrors.report("Could not save queued message status", error: error)
                        }
                    }
                    confirmPendingSend(sendID, owner: owner, receipt: acknowledgment)
                }
                if accepted { cleanupImageAttachments(attachedImages) }
                submissionReported = true
                onSubmission?(
                    accepted ? nil : "Herm could not confirm submission. Check the conversation before retrying.")
                guard ownsForeground(promptSessionID) else { return }

                if acknowledgment["voice_stopped"] as? Bool == true { finishVoiceStopSubmission() }
                if !accepted, streamingMessageID == nil {
                    isSending = false
                    if status == .working { status = .idle }
                }
                DebugLog.write("model: prompt submitted")
            } catch {
                if sessionBeforeSend == nil, self.sessionResumeGeneration == sendGeneration, self.sessionID != nil,
                    let index = pendingSessionSends.firstIndex(where: { $0.id == sendID })
                {
                    pendingSessionSends[index].owner = composerDraftKey
                }
                if !(error is PromptAdmissionError),
                    sharesMacWorkspace || !HermesGateway.promptRefusalRequiresResume(error as NSError),
                    let index = pendingSessionSends.firstIndex(where: { $0.id == sendID }),
                    pendingSessionSends[index].phase == .submitting
                {
                    pendingSessionSends[index].phase = .uncertain
                } else if pendingSessionSends.contains(where: { $0.id == sendID }) {
                    recoverUnsubmittedPrompt()
                }
                // A request from a previous session must not publish its error
                // into whichever conversation the user opened meanwhile.
                guard self.sessionResumeGeneration == sendGeneration,
                    sessionBeforeSend == nil || self.sessionID == sessionBeforeSend
                else {
                    if queueOwner != nil { actionErrors.report("Could not send queued message", error: error) }
                    return
                }
                DebugLog.write("model: send failed: \(Self.safeUserDiagnostic(error.localizedDescription))")

                let transportFailure: Bool
                if let gatewayError = error as? HermesGateway.GatewayError {
                    switch gatewayError {
                    case .backendUnavailable, .disconnected, .httpError:
                        transportFailure = true
                    case .malformedResponse, .imageAttachFailed, .httpRefused:
                        transportFailure = false
                    }
                } else {
                    let nsError = error as NSError
                    transportFailure = nsError.domain == NSURLErrorDomain || nsError.domain == NSPOSIXErrorDomain
                }
                let message =
                    (error as? PromptAdmissionError)?.errorDescription
                    ?? (transportFailure
                        ? "I couldn’t connect to Hermes: \(Self.safeUserDiagnostic(error.localizedDescription))"
                        : "Hermes couldn’t process this request: \(Self.safeUserDiagnostic(error.localizedDescription))")
                if retry != nil {
                    actionErrors.report("Could not resend message", message: message)
                } else if !pendingSessionSends.contains(where: { $0.id == sendID && $0.phase == .uncertain }) {
                    messages.append(ChatMessage(role: .hermes, text: message, modelName: currentModelName))
                }
                if let botActivityID {
                    markBotActivityFailed(id: botActivityID, result: message)
                }
                status = transportFailure ? .offline : .idle
                isSending = false
                submissionReported = true
                onSubmission?(message)
                if let queueOwner, queuedSubmissions[queueOwner] == sendID { queuedSubmissions[queueOwner] = nil }
                if !transportFailure { drainQueuedPromptIfIdle() }
            }
        }
    }

    /// Mid-turn input: plain text with no earlier queued input redirects the
    /// live turn (`session.redirect`) and lands in the transcript at once as an
    /// ordinary user message. Anything a redirect can't carry (attachments,
    /// slash commands, a turn parked on an approval) or a redirect Hermes
    /// refuses because the turn already ended goes to `queuedPrompts` instead.
    func steerDraft() {
        if composer.peerBotMention != nil {
            submitPeerBotMessage()
            return
        }
        guard !isGatewayNetworkOffline, sessionActionsReady, interruptState != .requesting else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sessionID, !sessionID.isEmpty else { return }
        guard !hasQueuedOrRedirectingPrompt,
            pendingImages.isEmpty, pendingPDFURLs.isEmpty, attachedContexts.isEmpty, replyQuote == nil,
            !text.isEmpty, status == .working, ComposerSlashCommand(text) == nil
        else {
            queueDraft()
            return
        }
        draft = ""
        clearAttachmentErrors()
        redirectTurn(with: text, sessionID: sessionID)
    }

    /// Sends `text` into the running turn; if Hermes refuses, it becomes the next turn.
    func redirectTurn(with text: String, sessionID: String) {
        guard sessionActionsReady else { return }
        steeringError = nil
        let submittedText = ComposerMentionPresentation.annotatedPrompt(text, profileIDs: composerMentionProfiles)
        let steeringGeneration = sessionResumeGeneration
        let queueSessionID = queuedPromptSessionID ?? sessionID
        let queueProfile = Self.normalizedProfileID(sessionProfileID ?? profileScopeID)
        let stopOwner = composerDraftKey
        let previousStop = sessionStopAttempts[stopOwner]?.id
        let mentionProfiles = composerMentionProfiles
        // The shared gateway refuses steer/redirect without the running turn's generation.
        var correctionParams: [String: Any] = ["session_id": sessionID, "text": submittedText]
        correctionParams["profile"] = queueProfile
        // Not native-gated: a legacy-attached local gateway serves the same fenced handler
        // (missing generation = `invalid_params`), and the classic gateway ignores the key.
        if currentTurnRuntimeID == sessionID, let generation = currentTurnExecutionGeneration {
            correctionParams["execution_generation"] = generation
        }
        if interruptState == .requesting {
            requeueRedirect(text, sessionID: queueSessionID, profileID: queueProfile, mentionProfiles: mentionProfiles)
            return
        }

        // Redirect cancels the model request, so its completion can race the
        // RPC response: record the correction first, below what already
        // streamed, and let the resumed output continue in a fresh row under it.
        let hadLiveStream = streamingMessageID != nil
        let correction = ChatMessage(role: .user, text: text)
        redirectingPrompts[queueSessionID] = RedirectingPrompt(
            runtimeSessionID: sessionID, profileID: queueProfile, correctionID: correction.id)
        if hadLiveStream, streamingMessageBuffer.isEmpty, streamingTurnActivity.isEmpty {
            discardStreamingMessage()
            messages.append(correction)
            beginStreamingMessage()
        } else if hadLiveStream {
            // Activity already shown stays above the correction; only calls
            // still running follow into the new row.
            splitLiveTurn { messages.append(correction) }
        } else {
            messages.append(correction)
        }
        let resumedRowID = hadLiveStream ? streamingMessageID : nil

        Task {
            var failure: Error?
            var result: [String: Any]?
            if sessionStopAttempts[stopOwner]?.id == previousStop {
                do {
                    result = try await sessionRPCClient.request(
                        HermesFeatureIDs.ID.sessionRedirect.rawValue, params: correctionParams)
                } catch { failure = error }
            }
            var redirectStatus = (result?["status"] as? String)?.lowercased()
            var hermesHasNoLiveTurn = false
            // Redirect is refused between model requests (or on an agent without it)
            // while the turn is still live; steer lands on the next tool result.
            if redirectStatus != "redirected", redirectStatus != "queued",
                sessionStopAttempts[stopOwner]?.id == previousStop,
                self.sessionResumeGeneration == steeringGeneration, self.sessionID == sessionID, self.status == .working
            {
                var steered: [String: Any]?
                do {
                    steered = try await sessionRPCClient.request(
                        HermesFeatureIDs.ID.sessionSteer.rawValue, params: correctionParams)
                } catch { failure = error }
                let steerStatus = (steered?["status"] as? String)?.lowercased()
                if steerStatus == "queued" { redirectStatus = "redirected" }
                // Hermes rejects steer only when no turn is running.
                hermesHasNoLiveTurn = steerStatus == "rejected"
            }
            guard var redirect = self.redirectingPrompts[queueSessionID],
                redirect.runtimeSessionID == sessionID, redirect.profileID == queueProfile,
                redirect.correctionID == correction.id
            else { return }
            if redirectStatus == "queued", redirect.completedTurns < 2, !redirect.wasInterrupted {
                redirect.isQueuedByHermes = true
                self.redirectingPrompts[queueSessionID] = redirect
            } else {
                self.redirectingPrompts.removeValue(forKey: queueSessionID)
            }
            let isForeground = self.sessionResumeGeneration == steeringGeneration && self.sessionID == sessionID
            if !isForeground {
                if redirectStatus != "redirected", redirectStatus != "queued" {
                    requeueRedirect(
                        text, sessionID: queueSessionID, profileID: queueProfile, mentionProfiles: mentionProfiles)
                }
                let recoveryKey = ProfileScopedID(profileID: queueProfile, resourceID: queueSessionID)
                let awaitsCompletion =
                    (redirectStatus == "redirected" && redirect.completedTurns == 0)
                    || (redirectStatus == "queued" && redirect.completedTurns < 2)
                if !awaitsCompletion || redirect.wasInterrupted {
                    self.releaseBackgroundRedirectCorrection(correction.id, for: recoveryKey)
                }
                if redirect.completedTurns > 0, !redirect.wasInterrupted {
                    if queuedPromptSessionID == queueSessionID {
                        drainQueuedPromptIfIdle()
                    } else {
                        drainBackgroundQueuedPrompt(runtimeID: sessionID)
                    }
                }
                return
            }
            switch redirectStatus {
            case "redirected":
                DebugLog.write("model: turn redirected")
                drainQueuedPromptAfterRedirect(redirect)
            case "queued":
                // Build window or compaction: Hermes runs it as the next turn.
                // The row stays where it was typed so the transcript keeps time order.
                if status == .idle, redirect.completedTurns < 2, !redirect.wasInterrupted {
                    status = .working
                    isSending = true
                }
                drainQueuedPromptAfterRedirect(redirect)
                break
            default:
                // Refused (turn ended first) or failed: keep the words as the next turn.
                messages.removeAll {
                    $0.id == correction.id
                        || ($0.id == resumedRowID && $0.id != streamingMessageID && $0.text.isEmpty
                            && $0.activity.isEmpty)
                }
                requeueRedirect(
                    text, sessionID: queueSessionID, profileID: queueProfile, mentionProfiles: mentionProfiles)
                // An expired target leaves the follow-up visible in the queue until the live turn settles.
                let rpcFailure = failure.map { $0 as NSError }
                let reason = rpcFailure?.userInfo["HermesReason"] as? String
                let targetNoLongerAcceptsSteering =
                    rpcFailure?.domain == "Hermes" && (reason == "not_found" || reason == "stale_generation")
                if !hermesHasNoLiveTurn, !targetNoLongerAcceptsSteering {
                    steeringError =
                        "Couldn't steer the running turn; kept in the queue."
                        + (failure.map { " " + HermesDiagnosticsService.safeSummary($0.localizedDescription) } ?? "")
                }
                // Replies share the event stream, so a turn end would already have
                // landed: still working here means the end was missed. Settle it so
                // the prompt sends now instead of waiting on a turn that is gone.
                if hermesHasNoLiveTurn, status == .working {
                    commitStreamingMessage()
                    endLocalTurn(eventSessionID: sessionID)
                }
                drainQueuedPromptAfterRedirect(redirect)
            }
        }
    }

    private func requeueRedirect(_ text: String, sessionID: String, profileID: String?, mentionProfiles: [String]) {
        let index = queuedPrompts.firstIndex { $0.sessionID == sessionID } ?? queuedPrompts.endIndex
        queuedPrompts.insert(
            QueuedPrompt(
                sessionID: sessionID, text: text, images: [], profileID: profileID, mentionProfiles: mentionProfiles,
                isLocallyPaused: queuedPrompts.contains {
                    $0.sessionID == sessionID && $0.profileID == profileID && $0.isLocallyPaused
                }),
            at: index)
    }

    /// A stopped turn keeps its queue, except a Send now held back by this redirect.
    private func drainQueuedPromptAfterRedirect(_ redirect: RedirectingPrompt) {
        guard !redirect.wasInterrupted || sendQueuedPromptAfterInterrupt, interruptState != .requesting else { return }
        let resumePausedQueue = sendQueuedPromptAfterInterrupt
        sendQueuedPromptAfterInterrupt = false
        drainQueuedPromptIfIdle(resumePausedQueue: resumePausedQueue)
    }

    var isRedirectInFlight: Bool {
        queuedPromptSessionID.map { redirectingPrompts[$0] != nil } == true
    }

    /// Queue prompts a redirect can carry: text only, no slash command (desktop `isSteerableEntry`).
    func canSteerQueuedPrompt(_ prompt: QueuedPrompt) -> Bool {
        guard !prompt.isLocallyPaused, ownsLocalPrompt(session: prompt.sessionID, profile: prompt.profileID) else {
            return false
        }
        let text = prompt.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !isGatewayNetworkOffline && sessionActionsReady && status == .working && sessionID != nil
            && !isRedirectInFlight
            && interruptState != .requesting
            && !text.isEmpty
            && prompt.images.isEmpty && prompt.pdfURLs.isEmpty && prompt.contexts.isEmpty
            && prompt.replyQuote == nil && ComposerSlashCommand(text) == nil
            && prompt.botRecipient == nil
    }

    /// Delivers a queued prompt into the live turn. A refused redirect re-queues it.
    func steerQueuedPrompt(_ id: UUID) {
        guard let index = queuedPrompts.firstIndex(where: { $0.id == id }),
            canSteerQueuedPrompt(queuedPrompts[index]), let sessionID
        else { return }
        let text = queuedPrompts.remove(at: index).text.trimmingCharacters(in: .whitespacesAndNewlines)
        redirectTurn(with: text, sessionID: sessionID)
    }

    /// Prompts a steer can't carry (attachments, slash commands) jump the queue
    /// and stop the turn; the settled turn sends them (desktop `sendQueuedNow`).
    func canSendQueuedPromptNow(_ prompt: QueuedPrompt) -> Bool {
        !prompt.isLocallyPaused && ownsLocalPrompt(session: prompt.sessionID, profile: prompt.profileID)
            && !isGatewayNetworkOffline && sessionActionsReady && status == .working && sessionID != nil
            && interruptState != .requesting
            && !canSteerQueuedPrompt(prompt)
    }

    func sendQueuedPromptNow(_ id: UUID) {
        guard let index = queuedPrompts.firstIndex(where: { $0.id == id }),
            canSendQueuedPromptNow(queuedPrompts[index])
        else { return }
        queuedPrompts.insert(queuedPrompts.remove(at: index), at: 0)
        sendQueuedPromptAfterInterrupt = stop() != nil
    }

    /// Parks the whole composer payload until the active turn settles.
    func queueDraft(resumePausedQueue: Bool = false) {
        guard composer.peerBotMention == nil else { return }
        guard sessionActionsReady, let sessionID = queuedPromptSessionID else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isGatewayNetworkOffline else { return }
        guard !text.isEmpty || !pendingImages.isEmpty || !pendingPDFURLs.isEmpty || !attachedContexts.isEmpty else {
            return
        }
        let request = ComposerMentionPresentation.botRelayRequest(in: text, profileIDs: composerMentionBots.map(\.id))
        let recipient =
            pendingImages.isEmpty && pendingPDFURLs.isEmpty && attachedContexts.isEmpty
            ? composerMentionBots.first(where: { $0.id == request?.profileID }) : nil
        queuedPrompts.append(
            QueuedPrompt(
                sessionID: sessionID, text: text, images: pendingImages, pdfURLs: pendingPDFURLs,
                contexts: attachedContexts, replyQuote: replyQuote,
                botMentions: ComposerBotMention.rebasing(composer.botMentions, from: draft, to: text),
                botRecipient: recipient, profileID: Self.normalizedProfileID(sessionProfileID ?? profileScopeID),
                mentionProfiles: composerMentionProfiles,
                isLocallyPaused: currentSessionQueuedPrompts.contains(where: \.isLocallyPaused)))
        draft = ""
        pendingImages = []
        pendingPDFURLs = []
        attachedContexts = []
        replyQuote = nil
        clearAttachmentErrors()
        restorePendingSendIfPossible(for: composerDraftKey)
        drainQueuedPromptIfIdle(resumePausedQueue: resumePausedQueue)
    }

    func removeQueuedPrompt(_ id: UUID) {
        guard let index = queuedPrompts.firstIndex(where: { $0.id == id }) else { return }
        cleanupImageAttachments(queuedPrompts.remove(at: index).images)
    }

    func holdQueuedPromptsForExternalNavigation(sessionID: String, profileID: String?) {
        let profile = Self.normalizedProfileID(profileID) ?? "default"
        for index in queuedPrompts.indices
        where queuedPrompts[index].sessionID == sessionID
            && (Self.normalizedProfileID(queuedPrompts[index].profileID) ?? "default") == profile
            && !queuedPrompts[index].requiresExplicitSend
        {
            queuedPrompts[index].requiresExplicitSend = true
        }
    }

    func holdQueueForNetworkLoss() {
        guard HermNetworkPath.requiresNetwork(gatewaySettings),
            queuedPrompts.contains(where: { !$0.requiresExplicitSend })
        else { return }
        var held = queuedPrompts
        for index in held.indices { held[index].requiresExplicitSend = true }
        queuedPrompts = held
        sendQueuedPromptAfterInterrupt = false
    }

    func drainQueuedPromptIfIdle(resumePausedQueue: Bool = false) {
        guard !isGatewayNetworkOffline else {
            holdQueueForNetworkLoss()
            return
        }
        guard sessionActionsReady, !isSending, status == .idle, !isRestoringSession, !isUpdatingSessionModel,
            !isUpdatingSessionFast, conversationQueue?.lostTurn == nil,
            pendingBotMentions.isEmpty,
            !nativeVoiceCapture.isAwaitingPlaybackDrain,
            let sessionID, let owner = queuedPromptSessionID
        else { return }
        guard resumePausedQueue || sessionStopAttempts[composerDraftKey]?.holdsQueue != true else { return }
        drainQueuedPrompt(owner: owner, runtimeID: sessionID, resumePausedQueue: resumePausedQueue)
    }

    func drainBackgroundQueuedPrompt(runtimeID: String) {
        let owner = rowSessionID(runtimeID)
        guard owner != queuedPromptSessionID,
            !sessionStopAttempts.contains(where: { key, attempt in
                key.sessionID == owner && attempt.holdsQueue
            }),
            !inFlightBotActivities.values.contains(where: { $0.originSessionID == owner })
        else { return }
        drainQueuedPrompt(owner: owner, runtimeID: runtimeID)
    }

    private func drainQueuedPrompt(owner: String, runtimeID: String, resumePausedQueue: Bool = false) {
        guard !hasShutDown, queuedSubmissions[owner] == nil, redirectingPrompts[owner] == nil,
            let index = queuedPrompts.firstIndex(where: {
                $0.sessionID == owner
                    && (runtimeID != sessionID || ownsLocalPrompt(session: owner, profile: $0.profileID))
            })
        else { return }
        guard !isGatewayNetworkOffline else {
            holdQueueForNetworkLoss()
            return
        }
        guard secondaryGatewaySettings == nil || isHermesConnected else { return }
        let prompt = queuedPrompts[index]
        guard !prompt.isLocallyPaused,
            resumePausedQueue || !prompt.requiresExplicitSend
        else { return }
        let usesSelectedConversation =
            prompt.botRecipient != nil
            || (prompt.images.isEmpty && prompt.pdfURLs.isEmpty && prompt.contexts.isEmpty
                && ComposerSlashCommand(prompt.text) != nil)
        if usesSelectedConversation, runtimeID != sessionID { return }
        if resumePausedQueue { sessionStopAttempts[composerDraftKey]?.queueResumed = true }
        queuedPrompts.remove(at: index)
        send(prompt, queueRuntimeID: usesSelectedConversation ? nil : runtimeID)
    }

    /// Appends outside text (Services menu) to the composer without sending it.
    func stageDraft(_ text: String) {
        draft = [draft.trimmingCharacters(in: .whitespacesAndNewlines), text].filter { !$0.isEmpty }.joined(
            separator: "\n\n")
    }

    func moveIntoComposer(_ prompt: QueuedPrompt) {
        let text = prompt.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = [current, text].filter { !$0.isEmpty }.joined(separator: "\n")
        let mentions = ComposerBotMention.rebasing(prompt.botMentions, from: prompt.text, to: text)
        composer.botMentions += mentions.map { mention in
            var mention = mention
            mention.range.location += current.isEmpty ? 0 : current.utf16.count + 1
            return mention
        }
        pendingImages.append(contentsOf: prompt.images)
        pendingPDFURLs.append(contentsOf: prompt.pdfURLs.filter { !pendingPDFURLs.contains($0) })
        attachedContexts.append(contentsOf: prompt.contexts)
        if replyQuote == nil { replyQuote = prompt.replyQuote }
    }

    /// Pulls a queued prompt back into the composer, attachments included.
    /// Sending it again re-queues it at the tail.
    func editQueuedPrompt(_ id: UUID) {
        guard let index = queuedPrompts.firstIndex(where: { $0.id == id }),
            ownsLocalPrompt(session: queuedPrompts[index].sessionID, profile: queuedPrompts[index].profileID)
        else { return }
        moveIntoComposer(queuedPrompts.remove(at: index))
        requestComposerFocus()
    }

    func moveQueuedPrompt(_ id: UUID, offset: Int) {
        guard let index = queuedPrompts.firstIndex(where: { $0.id == id }),
            let destination = queuedPromptSessionID, queuedPrompts[index].sessionID == destination
        else { return }
        let peers = queuedPrompts.indices.filter {
            ownsLocalPrompt(session: queuedPrompts[$0].sessionID, profile: queuedPrompts[$0].profileID)
        }
        guard let position = peers.firstIndex(of: index), peers.indices.contains(position + offset) else { return }
        queuedPrompts.swapAt(index, peers[position + offset])
    }

    func reorderQueuedPrompt(_ source: UUID, before target: UUID) {
        guard source != target, let from = queuedPrompts.firstIndex(where: { $0.id == source }),
            let to = queuedPrompts.firstIndex(where: { $0.id == target }),
            queuedPrompts[from].sessionID == queuedPrompts[to].sessionID
        else { return }
        let item = queuedPrompts.remove(at: from)
        queuedPrompts.insert(item, at: from < to ? to - 1 : to)
    }

    func submitComposerInput(mentionProfiles: [String]? = nil) {
        guard !isGatewayNetworkOffline, sessionActionsReady, interruptState != .requesting,
            conversationQueue?.lostTurn == nil
        else { return }
        if composer.peerBotMention != nil {
            submitPeerBotMessage()
            return
        }
        if let mentionProfiles { composerMentionProfiles = mentionProfiles }
        if status == .needsClarification {
            respondToClarification(draft)
        } else if isSending, sessionID != nil {
            steerDraft()
        } else if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, pendingImages.isEmpty,
            pendingPDFURLs.isEmpty, attachedContexts.isEmpty
        {
            if currentSessionQueuedPrompts.contains(where: \.isLocallyPaused) {
                setLocalPause(false)
            } else {
                drainQueuedPromptIfIdle(resumePausedQueue: true)
            }
        } else {
            send()
        }
    }
}
