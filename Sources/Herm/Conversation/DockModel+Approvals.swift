import AppKit
import Combine
import Foundation
import LocalAuthentication
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

extension DockModel {
    /// The visible card supplies the identity. An empty composer never approves a replacement request.
    func allowOnceFromEmptyComposer(requestID: UUID) -> Bool {
        guard sessionActionsReady, composerIsEmptyForRecovery, composer.selectedBots.isEmpty,
            !composer.isCompletionOpen, !isRespondingToApproval,
            let record = currentConversationApproval, record.id == requestID, !record.resolved,
            record.approval.choices.contains(ApprovalChoice.once)
        else { return false }
        let answer = record.target.flatMap { attentionAnswers[$0] } ?? record.legacyAnswer
        guard answer?.blocksSubmission != true else { return false }
        respondToApproval(ApprovalChoice.once)
        return true
    }

    func respondToApproval(_ choice: String) {
        guard sessionActionsReady, let sessionID else { return }
        guard !isRespondingToApproval else { return }
        guard let record = currentConversationApproval, !record.resolved,
            let pending = pendingApprovalsBySessionID[sessionID], pending.responseTarget == record.target,
            pending.serverRequestID == record.serverRequestID, pending.presentation == record.approval
        else { return }
        if let request = pending.responseTarget {
            submitAttention(request, choice: choice, freeText: false, inlineApproval: true)
            return
        }
        respondToLegacyApproval(record, sessionID: sessionID, choice: choice)
    }

    /// The notch's one-tap answer for any session's approval or single clarify question.
    /// `freeText` lets a typed reply (notification quick-reply) answer a clarify question outside its listed choices.
    func answerAttention(_ request: AttentionRequest, choice: String, freeText: Bool = false) {
        guard let (chat, target) = chatShowing(request),
            let sent = chat.submitAttention(target, choice: choice, freeText: freeText, inlineApproval: false)
        else {
            submitAttention(request, choice: choice, freeText: freeText, inlineApproval: false)
            return
        }
        // A pane or window projection owns the visible card; answering there updates its transcript,
        // and this runtime's notch row settles from the result.
        attentionAnswers[request] = .sending(choice)
        Task {
            let delivered = await sent.value
            guard sessionAttention[request.sessionID]?.responseTarget == request else { return }
            // A closed or answered request leaves the chat; only a retryable failure keeps it there.
            if delivered || !chat.sessionAttention.values.contains(where: { $0.responseTarget == target }) {
                settleAnsweredAttention(request)
            } else {
                attentionAnswers[request] = chat.attentionAnswers[target]
            }
        }
    }

    /// Another live chat on this gateway that shows the same request in its open conversation.
    func chatShowing(_ request: AttentionRequest) -> (DockModel, AttentionRequest)? {
        guard let attention = sessionAttention[request.sessionID], attention.responseTarget == request else {
            return nil
        }
        // Projections borrow their runtime's client, so the same client means the same gateway connection.
        for chat in Self.liveModels.allObjects
        where chat !== self && !chat.hasShutDown && chat.sessionRPCClient === sessionRPCClient {
            for owner in chat.promptSessionIDs {
                guard let shown = chat.sessionAttention[owner], shown.status == attention.status,
                    let target = shown.responseTarget, target.requestID == request.requestID,
                    target.profileID == nil || request.profileID == nil || target.profileID == request.profileID
                else { continue }
                return (chat, target)
            }
        }
        return nil
    }

    /// The open chat's card shows this exact request, even when Hermes named the session by a runtime alias.
    func showsClarification(_ request: AttentionRequest) -> Bool {
        clarificationRequestID == request.requestID
            && (currentSessionIDs.contains(request.sessionID) || activeClarification?.responseTarget == request
                || pendingClarificationAliasesBySessionID[request.sessionID]?.isDisjoint(with: promptSessionIDs)
                    == false)
    }

    private func settleAnsweredAttention(_ request: AttentionRequest) {
        if sessionAttention[request.sessionID]?.status == .needsApproval {
            resolveApproval(for: request.sessionID, requestID: request.requestID)
        } else {
            markClarificationResolved(request.requestID)
            _ = removePendingClarification(for: request.sessionID, requestID: request.requestID)
        }
    }

    /// Returns a task that reports whether Hermes acknowledged the exact request.
    @discardableResult
    func submitAttention(
        _ request: AttentionRequest, choice: String, freeText: Bool, inlineApproval: Bool,
        expectedApproval: ConversationApproval? = nil, isCurrent: @escaping () -> Bool = { true }
    ) -> Task<Bool, Never>? {
        guard let attention = sessionAttention[request.sessionID], attention.responseTarget == request else {
            return nil
        }
        func matchesExpectedApproval() -> Bool {
            guard let expectedApproval else { return true }
            guard let pending = pendingApprovalsBySessionID[request.sessionID],
                let id = conversationApprovalID(sessionID: request.sessionID, pending: pending),
                id == expectedApproval.id,
                let current = conversationApprovals.first(where: { $0.id == id })
            else { return false }
            return current == expectedApproval
        }
        guard isCurrent(), matchesExpectedApproval() else { return nil }
        let allowed: Bool
        if freeText {
            allowed =
                attention.status == .needsClarification
                && (pendingClarificationsBySessionID[request.sessionID]?.batch.count ?? 0) <= 1
        } else if inlineApproval && attention.status == .needsApproval {
            allowed = pendingApprovalsBySessionID[request.sessionID]?.presentation.choices.contains(choice) == true
        } else {
            allowed = attention.choices.contains(choice)
        }
        guard allowed, attentionAnswers[request]?.blocksSubmission != true
        else { return nil }
        if currentSessionIDs.contains(request.sessionID) || rowSessionID(request.sessionID) == navigationSessionID
            || showsClarification(request)
        {
            guard sessionActionsReady, !isRespondingToApproval, !isRespondingToClarification else { return nil }
        }
        attentionAnswers[request] = .sending(choice)
        let responseGeneration = sessionResumeGeneration
        return Task {
            do {
                guard await ApprovalAuthGate.allows(choice) else {
                    attentionAnswers[request] = .failed(choice, "Authentication was cancelled.")
                    return false
                }
                guard sessionAttention[request.sessionID]?.responseTarget == request else { return false }
                guard isCurrent(), matchesExpectedApproval() else {
                    attentionAnswers[request] = .failed(choice, "Approval changed before submission.")
                    return false
                }
                var params: [String: Any] = [:]
                if let profile = request.profileID { params["profile"] = profile }
                if attention.status == .needsClarification {
                    if sessionRPCClient.nativeVerified { params["session_id"] = request.sessionID }
                    let result = try await sendClarifyAnswer(
                        choice, requestID: request.requestID,
                        questionID: pendingClarificationsBySessionID[request.sessionID]?.current?.id,
                        target: request, scope: params)
                    return try settleNotchClarification(
                        request, choice: choice, result: result, responseGeneration: responseGeneration)
                }
                let method = HermesFeatureIDs.ID.approvalRespond.rawValue
                params["session_id"] = request.sessionID
                params["request_id"] = request.requestID
                params["choice"] = choice
                if let generation = request.executionGeneration {
                    params["execution_generation"] = generation
                    if expectedApproval != nil, request.profileID == nil { params["profile"] = "default" }
                }
                let result: [String: Any]
                if gatewaySettings.mode == .ssh, !sessionRPCClient.nativeVerified,
                    request.executionGeneration != nil
                        || HermesNativePromptRecovery.isTranslatedApproval(
                            pendingApprovalsBySessionID[request.sessionID]?.serverRequestID,
                            requestID: request.requestID)
                {
                    var scope: [String: Any] = ["session_id": request.sessionID, "omit_messages": true]
                    scope["profile"] = params["profile"]
                    let snapshot = try await sessionRPCClient.request(
                        HermesFeatureIDs.ID.sessionResume.rawValue, params: scope)
                    guard sessionAttention[request.sessionID]?.responseTarget == request else { return false }
                    guard isCurrent(), matchesExpectedApproval(),
                        !inlineApproval || sessionResumeGeneration == responseGeneration
                    else {
                        attentionAnswers[request] = .failed(choice, "Approval changed before submission.")
                        return false
                    }
                    if let generation = try HermesNativePromptRecovery.pendingApprovalGeneration(
                        in: snapshot, session: request.sessionID, profile: params["profile"] as? String,
                        promptID: request.requestID, expectedGeneration: request.executionGeneration)
                    {
                        result = try await HermesNativePromptRecovery.respond(
                            using: sessionRPCClient, approval: true, session: request.sessionID,
                            profile: params["profile"] as? String, promptID: request.requestID,
                            generation: generation, value: choice)
                    } else {
                        result = ["resolved": 0]
                    }
                } else if let generation = request.executionGeneration, !sessionRPCClient.nativeVerified {
                    result = try await HermesNativePromptRecovery.respond(
                        using: sessionRPCClient, approval: true,
                        session: request.sessionID, profile: params["profile"] as? String, promptID: request.requestID,
                        generation: generation, value: choice)
                } else {
                    result = try await sessionRPCClient.request(method, params: params)
                }
                guard sessionAttention[request.sessionID]?.responseTarget == request else {
                    // A settlement event can remove the card before the matching reply arrives.
                    return expectedApproval != nil && result["resolved"] as? Int == 1
                }
                guard let resolved = result["resolved"] as? Int, resolved >= 0 else {
                    throw HermesGateway.GatewayError.malformedResponse
                }
                resolveApproval(for: request.sessionID, requestID: request.requestID, resumesWork: resolved > 0)
                return resolved > 0
            } catch {
                guard sessionAttention[request.sessionID]?.responseTarget == request else { return false }
                if attention.status == .needsClarification, Self.clarificationIsClosed(error) {
                    closeClarification(request.requestID, sessionID: request.sessionID)
                    return false
                }
                attentionAnswers[request] = .failure(error, choice: choice)
                DebugLog.write("model: notch answer failed: \(Self.safeUserDiagnostic(error.localizedDescription))")
                return false
            }
        }
    }

    /// The one wire path for a clarify answer: chat card, voice, notch and notification quick-reply.
    /// A question id locks that question (`clarify.lock`; the last lock resolves the request). A canonical
    /// prompt answers through `clarify.respond`. Otherwise the server request gets `{answers}`.
    func sendClarifyAnswer(
        _ answer: String, requestID: String, questionID: String?, target: AttentionRequest?, scope: [String: Any]
    ) async throws -> [String: Any] {
        if let questionID {
            return try await sessionRPCClient.request(
                HermesFeatureIDs.ID.clarifyLock.rawValue,
                params: scope.merging(["request_id": requestID, "question_id": questionID, "answer": answer]) {
                    _, new in new
                })
        }
        if let target, target.requestID == requestID, let generation = target.executionGeneration,
            !sessionRPCClient.nativeVerified
        {
            return try await HermesNativePromptRecovery.respond(
                using: sessionRPCClient, approval: false, session: target.sessionID, profile: target.profileID,
                promptID: requestID, generation: generation, value: answer)
        }
        return try await sessionRPCClient.request(
            HermesFeatureIDs.ID.clarifyRespond.rawValue,
            params: scope.merging(["id": requestID, "result": ClarifyQuestion.responseResult(answer)]) { _, new in new }
        )
    }

    /// A notch answer to the request's only question settled it; mirror that into the open chat card.
    private func settleNotchClarification(
        _ request: AttentionRequest, choice: String, result: [String: Any], responseGeneration: Int
    ) throws -> Bool {
        guard sessionAttention[request.sessionID]?.responseTarget == request else { return false }
        guard let answerStatus = result["status"] as? String, ["ok", "expired"].contains(answerStatus) else {
            throw HermesGateway.GatewayError.malformedResponse
        }
        let expired = answerStatus == "expired"
        markClarificationResolved(request.requestID)
        _ = removePendingClarification(for: request.sessionID, requestID: request.requestID)
        guard showsClarification(request) else { return false }
        guard sessionResumeGeneration == responseGeneration else {
            clearAnsweredClarification()
            return !expired
        }
        let shownChoice = clarificationChoices.contains(choice) ? ClarifyQuestion.undecoratedAnswer(choice) : choice
        showClarification(nil)
        if !expired {
            appendClarificationAnswer(ChatMessage(role: .user, text: shownChoice))
            resumeClarifiedTurn()
            setInFlightBotActivityWorking(for: request.sessionID)
        } else {
            status = .idle
            isSending = false
            clarificationResponseError = "This question expired before Hermes received an answer."
        }
        return !expired
    }

    /// Only a fresh authoritative pending-request read permits retry after a lost acknowledgment.
    func recheckAttention(_ request: AttentionRequest) {
        guard let attention = sessionAttention[request.sessionID], attention.responseTarget == request,
            let previous = attentionAnswers[request], case .uncertain = previous
        else { return }
        attentionAnswers[request] = .checking(previous.choice)
        let responseGeneration = sessionResumeGeneration
        Task {
            do {
                var params: [String: Any] = ["session_id": request.sessionID]
                if let profile = request.profileID { params["profile"] = profile }
                let isApproval = attention.status == .needsApproval
                let canonical = request.executionGeneration != nil && !sessionRPCClient.nativeVerified
                let method: HermesFeatureIDs.ID
                if canonical {
                    method = .sessionResume
                    params["omit_messages"] = true
                } else {
                    method = isApproval ? .approvalPending : .sessionEventsSince
                    if !isApproval { params["last_seen"] = 0 }
                }
                let result = try await sessionRPCClient.request(method.rawValue, params: params)
                guard sessionAttention[request.sessionID]?.responseTarget == request else { return }
                let stillPending: Bool
                if canonical {
                    let frames = try HermesNativePromptRecovery.frames(
                        result, session: request.sessionID, profile: request.profileID)
                    stillPending = frames.contains { frame in
                        frame["id"] as? String == request.requestID
                            && frame["method"] as? String == (isApproval ? "approval" : "clarify")
                            && (frame["params"] as? [String: Any]).flatMap(HermesNativePromptRecovery.generation)
                                == request.executionGeneration
                    }
                } else if isApproval {
                    guard let pending = result["approvals"] as? [[String: Any]],
                        pending.allSatisfy({ ($0["request_id"] as? String)?.isEmpty == false })
                    else {
                        throw HermesGateway.GatewayError.malformedResponse
                    }
                    stillPending = pending.contains { $0["request_id"] as? String == request.requestID }
                } else {
                    guard let pending = result["open_requests"] as? [[String: Any]],
                        pending.allSatisfy({
                            ($0["id"] as? String)?.isEmpty == false && $0["method"] is String
                                && $0["params"] is [String: Any]
                        })
                    else {
                        throw HermesGateway.GatewayError.malformedResponse
                    }
                    stillPending = pending.contains {
                        $0["id"] as? String == request.requestID && $0["method"] as? String == "clarify"
                    }
                }
                if stillPending {
                    attentionAnswers.removeValue(forKey: request)
                } else if isApproval {
                    resolveApproval(for: request.sessionID, requestID: request.requestID, resumesWork: false)
                } else {
                    markClarificationResolved(request.requestID)
                    _ = removePendingClarification(for: request.sessionID, requestID: request.requestID)
                    guard sessionResumeGeneration == responseGeneration,
                        currentSessionIDs.contains(request.sessionID), clarificationRequestID == request.requestID
                    else { return }
                    showClarification(nil)
                    status = .idle
                    isSending = false
                    clarificationResponseError =
                        "This question is no longer pending. Open the session to review the result."
                }
            } catch {
                guard sessionAttention[request.sessionID]?.responseTarget == request else { return }
                attentionAnswers[request] = previous
            }
        }
    }

    private func appendClarificationAnswer(_ answer: ChatMessage) {
        if streamingMessageID != nil, streamingMessageBuffer.isEmpty, streamingTurnActivity.isEmpty {
            discardStreamingMessage()
        }
        appendBelowLiveTurn(answer)
    }

    /// Hermes ties a question to the turn that asked it, so these refusals can never succeed on retry.
    static func clarificationIsClosed(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == "Hermes"
            && (error.code == 410 || error.userInfo["HermesReason"] as? String == "stale_generation")
    }

    /// Drops a question Hermes no longer accepts answers for and reloads what actually happened.
    func closeClarification(_ requestID: String, sessionID: String) {
        markClarificationResolved(requestID)
        _ = removePendingClarification(for: sessionID, requestID: requestID)
        // Request IDs are unique; a runtime alias of the open chat still names its card.
        guard clarificationRequestID == requestID else { return }
        removePendingClarificationResumeMessage()
        showClarification(nil)
        let turnIsLive = streamingMessageID != nil
        status = turnIsLive ? .working : .idle
        isSending = turnIsLive
        conversationActivityPhase = turnIsLive ? .thinking : .idle
        clarificationResponseError = "This question is no longer open. Check the conversation for the result."
        conversationReplayNeedsRefresh = true
    }

    /// A resume that finished while the answer was in flight shows the question again.
    private func clearAnsweredClarification() {
        showClarification(nil)
        clarificationResponseError = nil
        if status == .needsClarification { resumeClarifiedTurn() }
    }

    func resumeClarifiedTurn() {
        if streamingMessageID == nil { beginStreamingMessage(continuingTurn: true) }
        isAwaitingClarificationResume = true
        status = .working
        isSending = true
        conversationActivityPhase = .thinking
    }

    @discardableResult
    func respondToClarification(
        _ response: String, displayText: String? = nil, fromVoice: Bool = false, fromCard: Bool = false
    ) -> Bool {
        guard sessionActionsReady else { return false }
        let trimmed = response.trimmingCharacters(in: .whitespacesAndNewlines)
        let usesDraft = !fromVoice && !fromCard
        let images = usesDraft ? pendingImages : []
        guard !trimmed.isEmpty || !images.isEmpty, !isRespondingToClarification else { return false }
        guard let responseSessionID = sessionID, !responseSessionID.isEmpty else { return false }
        if let request = sessionAttention[responseSessionID]?.responseTarget,
            attentionAnswers[request]?.blocksSubmission == true
        {
            return false
        }
        let responseGeneration = sessionResumeGeneration
        guard let requestID = clarificationRequestID, !requestID.isEmpty else {
            clarificationResponseError = "Hermes did not provide an ID for this question. Please ask it again."
            return false
        }
        let batchQuestion = activeClarification?.requestID == requestID ? activeClarification?.current : nil
        let responseTarget = activeClarification?.responseTarget
        var responseScope: [String: Any] = [:]
        if sessionRPCClient.nativeVerified {
            guard let profile = sessionProfileID ?? profileScopeID else { return false }
            responseScope = ["profile": profile, "session_id": responseSessionID]
        }
        let call = voiceConversationGeneration
        let answerIsCurrent = { [self] in
            sessionResumeGeneration == responseGeneration && sessionID == responseSessionID
                && clarificationRequestID == requestID && activeClarification?.current?.id == batchQuestion?.id
        }
        if usesDraft {
            draft = ""
            pendingImages = []
        }
        let shownAnswer: String
        if clarificationMultiSelect, displayText != nil,
            let choices = (try? JSONSerialization.jsonObject(with: Data(trimmed.utf8))) as? [String]
        {
            shownAnswer = choices.map(ClarifyQuestion.undecoratedAnswer).joined(separator: ", ")
        } else if clarificationChoices.contains(trimmed) {
            shownAnswer = ClarifyQuestion.undecoratedAnswer(displayText ?? trimmed)
        } else {
            shownAnswer = displayText ?? trimmed
        }
        let submittedAnswer = ChatMessage(role: .user, text: shownAnswer, images: images.map(\.image))
        appendClarificationAnswer(submittedAnswer)
        let typedAnswer = usesDraft && displayText == nil && !clarificationChoices.contains(trimmed) ? trimmed : ""
        let restoreTypedAnswer = { [self] in
            if draft.isEmpty, !typedAnswer.isEmpty { draft = typedAnswer }
        }
        let showVoiceFailure = { [self] in
            guard fromVoice else { return }
            messages.removeAll { $0.id == submittedAnswer.id }
            guard voiceConversationGeneration == call, isVoicePromptActive else { return }
            voiceSpokenCaption =
                "Couldn’t send that answer. "
                + VoicePrompts.clarificationHint(choices: clarificationChoices, multiSelect: clarificationMultiSelect)
        }
        // Returns true when the failure settled the question, so the card must not come back.
        let closeIfSettled = { [self] (error: Error) -> Bool in
            if Self.clarificationIsClosed(error) {
                if answerIsCurrent() {
                    messages.removeAll { $0.id == submittedAnswer.id }
                    restoreTypedAnswer()
                    pendingImages.insert(contentsOf: images, at: 0)
                }
                closeClarification(requestID, sessionID: responseSessionID)
                return true
            }
            // `clarify.settled` arrived but the acknowledgment was lost with the connection.
            guard resolvedClarificationRequestIDs.contains(requestID) else { return false }
            cleanupImageAttachments(images)
            if clarificationRequestID == requestID, sessionID == responseSessionID {
                clearAnsweredClarification()
                conversationReplayNeedsRefresh = true
            }
            return true
        }
        let closeExpiredVoiceQuestion = { [self] (result: [String: Any]) -> Bool in
            guard fromVoice, result["status"] as? String == "expired", answerIsCurrent() else { return false }
            messages.removeAll { $0.id == submittedAnswer.id }
            removePendingClarificationResumeMessage()
            markClarificationResolved(requestID)
            _ = removePendingClarification(for: responseSessionID, requestID: requestID)
            showClarification(nil)
            status = .idle
            isSending = false
            conversationActivityPhase = .idle
            let message = "This question expired. Ask Herm to ask it again."
            clarificationResponseError = message
            if voiceConversationGeneration == call, isVoicePromptActive {
                presentVoicePrompt(nil)
                voiceSpokenCaption = message
            }
            return true
        }
        if let batchQuestion, var batch = activeClarification, batch.remainingCount > 1 {
            // Earlier batch answers are locked one by one; the last lock resumes the turn.
            isRespondingToClarification = true
            clarificationResponseError = nil
            Task {
                defer {
                    if self.sessionResumeGeneration == responseGeneration,
                        self.sessionID == responseSessionID
                    {
                        self.isRespondingToClarification = false
                    }
                }
                do {
                    let answerText = try await clarificationAnswer(
                        trimmed, images: images, sessionID: responseSessionID)
                    let result = try await sendClarifyAnswer(
                        answerText, requestID: requestID, questionID: batchQuestion.id, target: responseTarget,
                        scope: responseScope)
                    if closeExpiredVoiceQuestion(result) { return }
                    if result["status"] as? String == "expired" {
                        throw NSError(
                            domain: "Hermes", code: 410,
                            userInfo: [
                                NSLocalizedDescriptionKey: "This question expired before Hermes received an answer."
                            ])
                    }
                    if fromVoice, result["status"] as? String != "ok" {
                        throw HermesGateway.GatewayError.malformedResponse
                    }
                    cleanupImageAttachments(images)
                    batch.lockedAnswers[batchQuestion.id] = answerText
                    for alias in pendingClarificationAliasesBySessionID[responseSessionID] ?? [responseSessionID]
                    where pendingClarificationsBySessionID[alias]?.requestID == requestID {
                        pendingClarificationsBySessionID[alias] = batch
                    }
                    guard answerIsCurrent() else { return }
                    showClarification(batch)
                    presentClarificationQuestion(batch.transcriptText)
                } catch {
                    if closeIfSettled(error) { return }
                    guard answerIsCurrent() else { return }
                    messages.removeAll { $0.id == submittedAnswer.id }
                    restoreTypedAnswer()
                    pendingImages.insert(contentsOf: images, at: 0)
                    showVoiceFailure()
                    let diagnostic = Self.safeUserDiagnostic(error.localizedDescription)
                    clarificationResponseError = diagnostic
                    DebugLog.write("model: clarification lock failed: \(diagnostic)")
                }
            }
            return true
        }
        resumeClarifiedTurn()
        isRespondingToClarification = true
        clarificationResponseError = nil
        Task {
            defer {
                if self.sessionResumeGeneration == responseGeneration,
                    self.sessionID == responseSessionID
                {
                    self.isRespondingToClarification = false
                }
            }
            do {
                let answerText = try await clarificationAnswer(trimmed, images: images, sessionID: responseSessionID)
                // The last batch lock resolves the whole request with every answer.
                let answer = try await sendClarifyAnswer(
                    answerText, requestID: requestID, questionID: batchQuestion?.id, target: responseTarget,
                    scope: responseScope)
                if closeExpiredVoiceQuestion(answer) { return }
                if answer["status"] as? String == "expired" {
                    throw NSError(
                        domain: "Hermes", code: 410,
                        userInfo: [NSLocalizedDescriptionKey: "This question expired before Hermes received an answer."]
                    )
                }
                if fromVoice, answer["status"] as? String != "ok" {
                    throw HermesGateway.GatewayError.malformedResponse
                }
                cleanupImageAttachments(images)
                markClarificationResolved(requestID)
                _ = removePendingClarification(for: responseSessionID, requestID: requestID)
                guard answerIsCurrent() else {
                    if clarificationRequestID == requestID, sessionID == responseSessionID {
                        clearAnsweredClarification()
                    }
                    return
                }
                showClarification(nil)
                setInFlightBotActivityWorking(for: responseSessionID)
            } catch {
                if closeIfSettled(error) { return }
                guard answerIsCurrent() else { return }
                // Each retry adds its own row; keeping failed ones stacks duplicates.
                messages.removeAll { $0.id == submittedAnswer.id }
                restoreTypedAnswer()
                removePendingClarificationResumeMessage()
                pendingImages.insert(contentsOf: images, at: 0)
                status = .needsClarification
                isSending = false
                conversationActivityPhase = .idle
                let diagnostic = Self.safeUserDiagnostic(error.localizedDescription)
                clarificationResponseError = diagnostic
                showVoiceFailure()
                DebugLog.write("model: clarification response failed: \(diagnostic)")
            }
        }
        return true
    }

    /// A clarify answer is text only, so staged images are stored in Hermes'
    /// session images dir and referenced by path for `vision_analyze`. Each is
    /// detached again so it doesn't also ride along with the next prompt.
    func clarificationAnswer(_ text: String, images: [ImageAttachment], sessionID: String) async throws -> String {
        var lines = text.isEmpty ? [] : [text]
        let generation = sessionResumeGeneration
        for image in images { try await image.waitForStaging() }
        guard generation == sessionResumeGeneration else { throw CancellationError() }
        let limits = try await AttachmentPayload.preflight(images.map { ($0.fileURL, AttachmentPayload.imageLimit) })
        for image in images {
            let base64 = try await AttachmentPayload.encoded(
                at: image.fileURL, maximumBytes: limits[image.fileURL] ?? 0)
            let result = try await sessionRPCClient.request(
                HermesFeatureIDs.ID.imageAttachBytes.rawValue,
                params: scopedSessionParams([
                    "session_id": sessionID,
                    "content_base64": base64,
                    "filename": image.fileName,
                ])
            )
            guard result["attached"] as? Bool == true, let path = result["path"] as? String else {
                throw HermesGateway.GatewayError.imageAttachFailed(
                    (result["message"] as? String) ?? "Hermes could not attach the image."
                )
            }
            _ = try? await sessionRPCClient.request(
                HermesFeatureIDs.ID.imageDetach.rawValue,
                params: scopedSessionParams(["session_id": sessionID, "path": path])
            )
            lines.append("[User attached image: \(path) — view it with vision_analyze]")
        }
        return lines.joined(separator: "\n")
    }

    /// Answers the open sudo / secret / vault prompt; an empty value skips it.
    /// The value is never logged or kept after the request is sent.
    func respondToValuePrompt(_ value: String) {
        guard sessionActionsReady, let sessionID, let prompt = valuePrompt, !isRespondingToValuePrompt else { return }
        let generation = sessionResumeGeneration
        isRespondingToValuePrompt = true
        valuePromptError = nil
        Task {
            let ownsResponse = { self.sessionResumeGeneration == generation && self.sessionID == sessionID }
            guard ownsResponse() else { return }
            defer { if ownsResponse() { isRespondingToValuePrompt = false } }
            guard valuePrompt?.requestID == prompt.requestID else { return }
            do {
                try await sessionRPCClient.answerServerRequest(id: prompt.requestID, result: ["value": value])
                guard ownsResponse(), valuePrompt?.requestID == prompt.requestID else { return }
                valuePrompt = nil
            } catch {
                guard ownsResponse(), valuePrompt?.requestID == prompt.requestID else { return }
                let diagnostic = Self.safeUserDiagnostic(error.localizedDescription)
                valuePromptError = diagnostic
                DebugLog.write("model: value prompt response failed: \(diagnostic)")
            }
        }
    }

    /// Hermes dropped pending approvals after a stop or teardown. The frame is broadcast to every
    /// client, so only a request this window actually holds is withdrawn. `request_ids` can omit
    /// entries that `cancelled_count` includes; an empty list covers the whole session.
    func cancelApprovals(_ payload: [String: Any]) {
        let owners = ["session_id", "stored_session_id"].compactMap { payload[$0] as? String }.filter { !$0.isEmpty }
        let ids = payload["request_ids"] as? [String] ?? []
        guard let owner = owners.first(where: { pendingApprovalsBySessionID[$0] != nil }),
            let pending = pendingApprovalsBySessionID[owner],
            ids.isEmpty
                || ids.contains(where: { $0 == pending.presentation.requestID || $0 == pending.serverRequestID })
        else { return }
        let isOpen = !promptSessionIDs.isDisjoint(with: pendingApprovalAliasesBySessionID[owner] ?? [owner])
        resolveApproval(for: owner, resumesWork: false)
        guard isOpen else { return }
        let cause = payload["reason"] as? String == "interrupt" ? "the turn was stopped" : "the session ended"
        appendSystemEvent(
            SystemEvent(label: "Approval cancelled", tone: .attention),
            text: "\(pending.title) was not run because \(cause).")
    }

    /// Reconciles an approval answered through another surface, such as Inbox.
    /// Responses for other sessions clear their retained request without
    /// altering the visible conversation.
    func resolveApproval(
        for resolvedSessionID: String, requestID: String? = nil, resumesWork: Bool = true, recordID: UUID? = nil
    ) {
        if let requestID {
            guard let pending = pendingApprovalsBySessionID[resolvedSessionID],
                pending.presentation.requestID == requestID || pending.serverRequestID == requestID
            else { return }
        }
        if let recordID {
            guard let pending = pendingApprovalsBySessionID[resolvedSessionID],
                conversationApprovalID(sessionID: resolvedSessionID, pending: pending) == recordID
            else { return }
        }
        if let pending = pendingApprovalsBySessionID[resolvedSessionID] {
            resolveConversationApproval(sessionID: resolvedSessionID, pending: pending, recordID: recordID)
        }
        // A direct Bot relay can pause in its own Bot Chat session while the
        // foreground conversation remains selected. Resolve that activity by
        // its exact event session before applying the foreground approval UI.
        setInFlightBotActivityWorking(for: resolvedSessionID)
        let activeSessionIDs = promptSessionIDs
        let resolvedAliases = removePendingApproval(for: resolvedSessionID)
        guard !activeSessionIDs.isDisjoint(with: resolvedAliases) else { return }
        for activeSessionID in activeSessionIDs {
            _ = removePendingApproval(for: activeSessionID)
        }
        approvalTitle = nil
        approvalText = nil
        approvalDetails = nil
        if status == .needsApproval {
            status = resumesWork ? .working : .idle
            setInFlightBotActivityWorking(for: resolvedSessionID)
            setInFlightBotActivityWorking(for: sessionID)
        }
        // Release the gate before a follow-up can be mistaken for another decision.
        if isVoicePromptActive, voicePromptSpeech == nil { presentVoicePrompt(nil) }
    }
}

/// Opt-in biometric check before broad approvals ("for session" / "always"). One-time approvals and denials never prompt.
enum ApprovalAuthGate {
    static let key = "herm.requireAuthForBroadApprovals.v1"

    static func requiresAuth(_ choice: String, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: key) && [ApprovalChoice.always, ApprovalChoice.session].contains(choice)
    }

    @MainActor
    static func allows(_ choice: String) async -> Bool {
        guard requiresAuth(choice) else { return true }
        let context = LAContext()
        var policyError: NSError?
        // No biometrics or password configured: fail closed rather than silently skipping the check.
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &policyError) else { return false }
        return
            (try? await context.evaluatePolicy(
                .deviceOwnerAuthentication, localizedReason: "Allow Herm to run this without asking again")) == true
    }
}
