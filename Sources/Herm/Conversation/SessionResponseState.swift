import CoreFoundation
import Foundation

struct SessionStopAttempt {
    enum Outcome { case requesting, accepted, failed }
    let id: UUID
    var outcome: Outcome
    var tailPending = true
    var queueResumed = false

    var holdsQueue: Bool { outcome != .failed && !queueResumed }
}

struct SessionPendingSend {
    enum Phase { case preparing, submitting, acknowledged, uncertain, notSent }
    let id: UUID
    var owner: SessionComposerDraft.Key
    let snapshot: SessionComposerDraft
    let message: ChatMessage
    let baselineRowID: Int?
    var submittedText: String? = nil
    var phase: Phase = .preparing
    var acceptedStatus: String? = nil
    var admissionID: String? = nil
    var visibleMessageID: UUID? = nil
    var queuedTurnStartedAt: Date? = nil
    var recoveryAttemptID: UUID? = nil

    var historyText: String {
        submittedText.flatMap {
            DockModel.parseMessages([["role": "user", "content": $0]]).messages.first?.text
        } ?? message.text
    }

    func matchesHistoryRow(_ rowID: Int, in transcript: RestoredTranscript, text: String) -> Bool {
        if let baselineRowID, rowID <= baselineRowID { return false }
        guard let id = transcript.rowIDs[rowID],
            let index = transcript.messages.firstIndex(where: { $0.id == id })
        else { return false }
        let row = transcript.messages[index]
        guard row.role == .user, row.text == text else { return false }
        // Background sends have no open transcript. Never use the parser's fallback
        // timestamp to claim an older copy of the same prompt.
        return baselineRowID != nil
            || (transcript.timestampedMessageIndices.contains(index) && row.timestamp >= message.timestamp)
    }

    var isQueuedAtGateway: Bool { phase == .acknowledged && acceptedStatus == "queued" }
    var cancellableAdmissionID: String? {
        guard isQueuedAtGateway, let admissionID, !admissionID.isEmpty else { return nil }
        return admissionID
    }

    mutating func markQueuedTurnStarted(at date: Date) {
        acceptedStatus = "started"
        queuedTurnStartedAt = date
    }

    var deliveryStatus: MessageDeliveryStatus? {
        switch phase {
        case .preparing, .submitting: .sending
        case .acknowledged: acceptedStatus == "started" ? nil : isQueuedAtGateway ? .queued : .accepted
        case .uncertain: .unconfirmed
        case .notSent: nil
        }
    }
}

enum MessageDeliveryStatus: Equatable {
    case sending, accepted, queued, unconfirmed

    var label: String {
        switch self {
        case .sending: "Waiting for gateway"
        case .accepted: "Accepted"
        case .queued: "Queued"
        case .unconfirmed: "Delivery unconfirmed"
        }
    }
}

struct SessionPendingSendReconciliation {
    struct Resolution {
        let sendID: UUID
        let messageID: UUID
        let rowID: Int
    }
    var unmatchedSends: [SessionPendingSend] = []
    var resolved: [Resolution] = []

    var queuedMessages: [ChatMessage] {
        unmatchedSends.filter { $0.isQueuedAtGateway && $0.visibleMessageID == nil }.map(\.message)
    }

    func mergingUnmatchedSends(into restored: RestoredTranscript) -> [ChatMessage] {
        let submitted = unmatchedSends.filter { !$0.isQueuedAtGateway }
        guard !submitted.isEmpty else { return restored.messages }
        let indices = Dictionary(
            restored.messages.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        var insertions: [Int: [ChatMessage]] = [:]
        for send in submitted {
            let baseline = send.baselineRowID.flatMap { restored.rowIDs[$0] }.flatMap { indices[$0] }
            let start = baseline.map { $0 + 1 } ?? 0
            let timestamp = send.queuedTurnStartedAt ?? send.message.timestamp
            // Keep the server's sequence, even when compaction leaves its timestamps out of order.
            let index =
                restored.timestampedMessageIndices.first {
                    $0 >= start && restored.messages[$0].timestamp > timestamp
                } ?? restored.messages.endIndex
            insertions[index, default: []].append(send.message)
        }
        var messages = restored.messages
        for index in insertions.keys.sorted(by: >) {
            messages.insert(contentsOf: insertions[index, default: []], at: index)
        }
        return messages
    }
}

extension DockModel {
    func deleteQueuedMessage(_ messageID: UUID, owner: SessionComposerDraft.Key, generation: Int) async {
        guard composerDraftKey == owner, sessionResumeGeneration == generation, sessionActionsReady,
            !isRestoringSession, let sessionID,
            let pending = pendingSessionSends.first(where: {
                $0.owner == owner && ($0.visibleMessageID ?? $0.message.id) == messageID
            }),
            let admissionID = pending.cancellableAdmissionID
        else { return }
        do {
            let result = try await HermesControlRPC(client: sessionRPCClient).cancelQueuedPrompt(
                sessionID: sessionID, admissionID: admissionID, profileID: sessionProfileID ?? profileScopeID
            ) {
                self.sessionResumeGeneration == generation && self.composerDraftKey == owner
                    && self.pendingSessionSends.contains {
                        $0.id == pending.id && $0.cancellableAdmissionID == admissionID
                    }
            }
            switch result {
            case .cancelled:
                removeCancelledSend(admissionID: admissionID, owner: owner)
            case .alreadyStarted:
                if let index = pendingSessionSends.firstIndex(where: { $0.id == pending.id && $0.isQueuedAtGateway }) {
                    pendingSessionSends[index].markQueuedTurnStarted(at: .now)
                    markSendRecoveryStarted(pendingSessionSends[index])
                }
                actionErrors.report("Could not delete queued message", message: "Hermes already started this message.")
            }
        } catch {
            actionErrors.report("Could not delete queued message", error: error)
        }
    }

    func removeCancelledSend(admissionID: String, owner: SessionComposerDraft.Key) {
        guard
            let index = pendingSessionSends.firstIndex(where: {
                $0.owner == owner && $0.cancellableAdmissionID == admissionID
            })
        else { return }
        let pending = pendingSessionSends.remove(at: index)
        clearSendRecovery(pending)
        let messageID = pending.visibleMessageID ?? pending.message.id
        if composerDraftKey == owner, messages.contains(where: { $0.id == messageID }) {
            messages.removeAll { $0.id == messageID }
        }
        if let storageID = owner.sessionID {
            let key = ProfileScopedID(profileID: owner.profileID, resourceID: storageID)
            unconfirmedUserMessagesBySessionID[key]?.removeAll { $0.id == messageID }
            sessionTranscriptCache.remove(workspaceIdentity(profileID: owner.profileID, sessionID: storageID))
        }
    }

    func resolveLostTurn(_ turn: HermesLostTurn, owner: SessionComposerDraft.Key) async {
        guard !isResolvingLostTurn, sessionActionsReady, !isRestoringSession, let sessionID,
            composerDraftKey == owner, conversationQueue?.lostTurn == turn
        else { return }
        let generation = sessionResumeGeneration
        isResolvingLostTurn = true
        defer { isResolvingLostTurn = false }
        do {
            try await HermesControlRPC(client: sessionRPCClient)
                .resolveLostTurn(turn, sessionID: sessionID, profileID: sessionProfileID ?? profileScopeID)
            guard generation == sessionResumeGeneration, composerDraftKey == owner else { return }
            await refreshCurrentSession()
        } catch {
            guard generation == sessionResumeGeneration, composerDraftKey == owner else { return }
            actionErrors.report("Could not clear lost turn", error: error)
        }
    }

    func observeQueuedSendStart(admissionID: String?) {
        let owner = composerDraftKey
        if let admissionID, !admissionID.isEmpty {
            guard
                let index = pendingSessionSends.firstIndex(where: {
                    $0.owner == owner && $0.isQueuedAtGateway && $0.admissionID == admissionID
                })
            else { return }
            pendingSessionSends[index].markQueuedTurnStarted(at: .now)
            markSendRecoveryStarted(pendingSessionSends[index])
            return
        }
        // Older gateways don't identify the prompt on message.start. Re-read the
        // stored tail instead of assuming this start belongs to a queued bubble.
        let candidates = Set(pendingSessionSends.filter { $0.owner == owner && $0.isQueuedAtGateway }.map(\.id))
        guard !candidates.isEmpty else { return }
        let generation = sessionResumeGeneration
        Task { await checkDeliveryStatus(owner: owner, generation: generation, startedCandidates: candidates) }
    }

    var canResendPendingMessage: Bool {
        !isGatewayNetworkOffline && (secondaryGatewaySettings == nil || isHermesConnected)
            && sessionID != nil && sessionStorageID != nil && sessionActionsReady
            && !isRestoringSession && !isSending && !isUpdatingSessionModel && !isUpdatingSessionFast
            && !hasQueuedOrRedirectingPrompt && conversationQueue?.lostTurn == nil
            && (conversationQueue?.queuedCount ?? 0) == 0
            && interruptState != .requesting && pendingWorktreeDirectory == nil
            && (status == .idle || status == .offline)
    }

    func resendPendingMessage(_ messageID: UUID, owner: SessionComposerDraft.Key, generation: Int) async {
        guard owner == composerDraftKey, generation == sessionResumeGeneration, canResendPendingMessage,
            let original = pendingSessionSends.first(where: {
                $0.owner == owner && ($0.visibleMessageID ?? $0.message.id) == messageID && $0.phase == .uncertain
            })
        else { return }
        guard await checkDeliveryStatus(owner: owner, generation: generation, resendID: original.id) else { return }
        guard owner == composerDraftKey, generation == sessionResumeGeneration, canResendPendingMessage,
            let pending = pendingSessionSends.first(where: {
                $0.id == original.id && $0.owner == owner && $0.phase == .uncertain
                    && ($0.visibleMessageID ?? $0.message.id) == messageID
                    && $0.recoveryAttemptID == original.recoveryAttemptID
            })
        else { return }
        guard let directory = sendRecoveryDirectory(for: owner, id: pending.id),
            let attemptID = pending.recoveryAttemptID
        else {
            send(retry: pending)
            return
        }
        guard !SessionSendRecovery.active.contains(directory.path) else { return }
        do {
            let saved = try SessionSendRecovery.load(from: directory)
            guard saved.attemptID == attemptID, !saved.isQueued, saved.started != true else {
                actionErrors.report("Could not resend message", message: "Delivery changed. Refresh this conversation.")
                return
            }
            var retry = saved.pending(for: owner)
            retry.visibleMessageID = pending.visibleMessageID
            send(retry: retry, recovery: saved)
        } catch {
            actionErrors.report(
                "Could not resend message", message: "The recovery copy is unavailable. Refresh this conversation.")
        }
    }

    @discardableResult
    func checkDeliveryStatus(
        owner: SessionComposerDraft.Key? = nil, generation expectedGeneration: Int? = nil,
        startedCandidates: Set<UUID>? = nil, resendID: UUID? = nil
    ) async -> Bool {
        let owner = owner ?? composerDraftKey
        guard owner == composerDraftKey,
            expectedGeneration == nil || expectedGeneration == sessionResumeGeneration
        else { return false }
        guard let storageID = sessionStorageID, !deliveryChecksInFlight.contains(owner) else { return false }
        let generation = sessionResumeGeneration
        let outstanding = pendingSessionSends.filter { pending in
            pending.owner == owner && pending.phase != .notSent && (startedCandidates?.contains(pending.id) ?? true)
        }
        guard !outstanding.isEmpty else { return false }
        deliveryChecksInFlight.insert(owner)
        if startedCandidates == nil { deliveryCheckNotes[owner] = nil }
        defer { deliveryChecksInFlight.remove(owner) }
        do {
            let page = try await fetchEarlierTranscriptRows(
                from: TranscriptHistoryCursor(
                    storageSessionID: storageID, profileID: sessionProfileID ?? profileScopeID),
                limit: TranscriptHistoryPaging.pageRowLimit, minimumDisplayRows: Int.max,
                maximumPages: startedCandidates == nil ? TranscriptHistoryPaging.maximumPagesPerLoad : 1)
            // Hermes can persist a queue entry before running it. Such a row
            // does not prove the message left the queue.
            let (parsed, _) = await Self.parseMessagesOffMain(
                page.rows, defaultBotProfileID: sessionProfileID, defaultBotDisplayName: nil)
            guard generation == sessionResumeGeneration, owner == composerDraftKey, storageID == sessionStorageID
            else { return false }
            let result = reconcilePendingSends(
                for: owner, transcript: parsed, restrictedTo: Set(outstanding.map(\.id)))
            for match in result.resolved {
                if let current = messages.firstIndex(where: { $0.id == match.messageID }),
                    !messages[current].restoredImageURLs.isEmpty || !messages[current].attachmentURLs.isEmpty,
                    let restoredID = parsed.rowIDs[match.rowID],
                    let row = parsed.messages.first(where: { $0.id == restoredID })
                {
                    var stored = row
                    stored.id = match.messageID
                    messages[current] = stored
                }
                storedMessageReferences[match.messageID] = StoredMessageReference(rowID: match.rowID, uid: nil)
                setTranscriptRowID(match.rowID, message: match.messageID)
            }
            if let resendID, let send = outstanding.first(where: { $0.id == resendID }),
                parsed.queuedRowIDs.contains(where: { send.matchesHistoryRow($0, in: parsed, text: send.historyText) })
            {
                deliveryCheckNotes[owner] = "A matching message is queued in Hermes"
                actionErrors.report(
                    "Could not resend message", message: "A matching message is already queued in Hermes.")
                return false
            }
            if startedCandidates == nil,
                pendingSessionSends.contains(where: { $0.owner == owner && $0.phase == .uncertain })
            {
                deliveryCheckNotes[owner] = "Still unconfirmed"
            }
            return true
        } catch {
            if startedCandidates == nil, generation == sessionResumeGeneration, owner == composerDraftKey {
                deliveryCheckNotes[owner] = "Status check unavailable"
                if resendID != nil {
                    actionErrors.report("Could not check message delivery", error: error)
                }
            }
            return false
        }
    }

    func confirmPendingSend(_ id: UUID, owner: SessionComposerDraft.Key, receipt: [String: Any]) {
        guard let value = receipt["user_row_id"] as? NSNumber,
            CFGetTypeID(value) != CFBooleanGetTypeID(),
            !CFNumberIsFloatType(value as! CFNumber),
            let rowID = Int(exactly: value.int64Value), rowID > 0,
            let index = pendingSessionSends.firstIndex(where: { $0.id == id && $0.owner == owner })
        else { return }
        guard deliveryRowClaims[owner]?[rowID] == nil || deliveryRowClaims[owner]?[rowID] == id else { return }
        deliveryRowClaims[owner, default: [:]][rowID] = id
        let pending = pendingSessionSends.remove(at: index)
        clearSendRecovery(pending)
        let messageID = pending.visibleMessageID ?? pending.message.id
        if owner == composerDraftKey {
            storedMessageReferences[messageID] = StoredMessageReference(rowID: rowID, uid: nil)
            setTranscriptRowID(rowID, message: messageID)
        }
    }

    var composerIsEmptyForRecovery: Bool {
        draft.isEmpty && pendingImages.isEmpty && pendingPDFURLs.isEmpty && attachedContexts.isEmpty
            && replyQuote == nil
    }

    static func interruptWasAccepted(_ response: [String: Any]) -> Bool {
        let status = response["status"] as? String
        let accepted = status == "interrupted" || (response["status"] == nil && response["accepted"] as? Bool == true)
        return accepted && response["interrupted"] as? Bool != false
    }

    func recoverPendingSend(_ id: UUID) {
        guard let index = pendingSessionSends.firstIndex(where: { $0.id == id }) else { return }
        let pending = pendingSessionSends[index]
        pendingSessionSends[index].phase = .notSent
        if pending.owner == composerDraftKey, let row = messages.firstIndex(where: { $0.id == pending.message.id }) {
            messages.remove(at: row)
        }
        restorePendingSendIfPossible(for: pending.owner)
    }

    func restorePendingSendIfPossible(for owner: SessionComposerDraft.Key) {
        guard let index = pendingSessionSends.firstIndex(where: { $0.owner == owner && $0.phase == .notSent }) else {
            return
        }
        if owner == composerDraftKey {
            guard composerIsEmptyForRecovery else { return }
            composerDrafts[owner] = pendingSessionSends.remove(at: index).snapshot
            restoreComposerDraft(for: owner)
        } else if composerDrafts[owner] == nil {
            composerDrafts[owner] = pendingSessionSends.remove(at: index).snapshot
        }
    }

    func reconcilePendingSends(
        for owner: SessionComposerDraft.Key, transcript: RestoredTranscript,
        restrictedTo: Set<UUID>? = nil, replacingTranscript: Bool = false, visibleHistory: Bool = false
    ) -> SessionPendingSendReconciliation {
        let restored = transcript.messages
        let rowIDs = transcript.rowIDs
        let queuedRowIDs = transcript.queuedRowIDs
        var claims = deliveryRowClaims[owner] ?? [:]
        var result = SessionPendingSendReconciliation()
        var confirmed: [SessionPendingSend] = []
        pendingSessionSends.removeAll { pending in
            guard pending.owner == owner, pending.phase != .notSent,
                restrictedTo?.contains(pending.id) ?? true
            else { return false }
            // Preparation has not sent a prompt that stored history can confirm.
            if pending.phase == .preparing {
                result.unmatchedSends.append(pending)
                return false
            }
            let parsedText = pending.historyText
            let match = rowIDs.keys.sorted().first { rowID in
                !queuedRowIDs.contains(rowID) && claims[rowID] == nil
                    && pending.matchesHistoryRow(rowID, in: transcript, text: parsedText)
            }
            if let match {
                claims[match] = pending.id
                confirmed.append(pending)
                result.resolved.append(
                    .init(sendID: pending.id, messageID: pending.visibleMessageID ?? pending.message.id, rowID: match))
                return true
            }
            let legacyMatch = restored.contains { row in
                row.role == .user && row.text == parsedText && !rowIDs.values.contains(row.id)
            }
            if !legacyMatch {
                result.unmatchedSends.append(pending)
            }
            return false
        }
        for index in pendingSessionSends.indices
        where pendingSessionSends[index].owner == owner
            && pendingSessionSends[index].phase != .preparing
            && pendingSessionSends[index].phase != .notSent
            && (restrictedTo?.contains(pendingSessionSends[index].id) ?? true)
        {
            let pending = pendingSessionSends[index]
            let parsedText = pending.historyText
            var alias = restored.first {
                $0.role == .user && $0.text == parsedText && !rowIDs.values.contains($0.id)
            }?.id
            if replacingTranscript, pending.isQueuedAtGateway || pending.acceptedStatus == "started" {
                alias =
                    queuedRowIDs.sorted().compactMap { rowID -> UUID? in
                        guard let id = rowIDs[rowID],
                            !pendingSessionSends.contains(where: { $0.id != pending.id && $0.visibleMessageID == id }),
                            pending.matchesHistoryRow(rowID, in: transcript, text: parsedText)
                        else { return nil }
                        return id
                    }.first ?? alias
                if alias != nil {
                    result.unmatchedSends.removeAll { $0.id == pending.id }
                } else if let index = result.unmatchedSends.firstIndex(where: { $0.id == pending.id }) {
                    result.unmatchedSends[index].visibleMessageID = nil
                }
            }
            if replacingTranscript || (visibleHistory && pending.visibleMessageID == nil && alias != nil) {
                pendingSessionSends[index].visibleMessageID = alias
            }
            if pending.phase == .acknowledged && !pending.isQueuedAtGateway && pending.acceptedStatus != "started" {
                pendingSessionSends[index].phase = .uncertain
            }
        }
        for pending in confirmed { clearSendRecovery(pending) }
        deliveryRowClaims[owner] = claims
        return result
    }
}
