import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

extension DockModel {
    func subscribeSessionEvents(from router: HermesEventRouter, requestedSessionID: String?) -> UUID {
        let subscription = router.subscribeConversation(
            sessionIDs: sessionEventOwners(requestedSessionID: requestedSessionID),
            matchesWorker: { [weak self] event in
                guard let self, let owner = event.sessionID, let sessionID else { return false }
                return Self.eventBelongsToSession(
                    type: event.type, envelopeSessionID: event.envelopeSessionID, eventSessionID: owner,
                    payload: event.payload, currentSessionID: sessionID, agents: sessionAgents + activeSubagents)
            },
            handler: { [weak self] type, params in
                guard let self else { return }
                // The idle wake listener has no chat yet, so it doesn't need global runtime events.
                if isNotchVoiceConversation, !voiceState.isNativeConversationActive, sessionID == nil { return }
                let event = HermesEventRouter.Event(type: type, params: params)
                if let owner = event.sessionID,
                    backgroundTurnOwners.values.contains(where: { $0.runtimeID == owner }),
                    !sessionEventOwners(requestedSessionID: requestedSessionID, includeRecovery: false).contains(owner)
                {
                    if type == "message.complete" || type == "error" {
                        handleGatewayEvent(event, recoveryOnly: true)
                    }
                } else {
                    receiveGatewayEvent(type, params: params)
                }
            })
        sessionEventOwnersChanged = { [weak self, weak router] in
            guard let self else { return }
            router?.updateSessionIDs(sessionEventOwners(requestedSessionID: requestedSessionID), for: subscription)
        }
        return subscription
    }

    private func sessionEventOwners(requestedSessionID: String?, includeRecovery: Bool = true) -> Set<String> {
        var owners = currentSessionIDs
        if isRestoringSession, let requestedSessionID { owners.insert(requestedSessionID) }
        owners.formUnion(quickSessionOwners.keys)
        owners.formUnion(inFlightBotActivities.values.compactMap(\.botChatSessionID))
        if includeRecovery { owners.formUnion(backgroundTurnOwners.values.map(\.runtimeID)) }
        return owners
    }

    /// The command center consumes the global Hermes stream, while the
    /// conversation handler below intentionally filters events to its active
    /// session. Own unread state at this shared boundary so attention from a
    /// different session cannot appear in Control without reaching the menu bar.
    func receiveGatewayEvent(_ type: String, params: [String: Any]) {
        var params = params
        switch type {
        case "agent.terminal.output":
            guard params["seq"] is NSNumber, (params["session_id"] as? String)?.isEmpty == false,
                acceptGatewayEvent(type: type, params: params)
            else { return }
            // Replay can also deliver these frames with their original payload.
            params.removeValue(forKey: "payload")
            eventRouter.route(.init(type: type, params: params), includingGlobal: false)
            return
        case "approval.request", "clarify.request", "approval.settled", "clarify.settled":
            if var payload = params["payload"] as? [String: Any], let id = payload["prompt_id"] as? String {
                guard !id.isEmpty, payload["request_id"] == nil || payload["request_id"] as? String == id else {
                    return
                }
                payload["request_id"] = id
                params["payload"] = payload
            }
        default: break
        }
        let event = HermesEventRouter.Event(type: type, params: params)
        guard HermPerformanceRecorder.active else { return handleGatewayEvent(event) }
        // Profiling only: split main-thread event cost between the open chat and
        // the other running sessions, since every session's events land here.
        let metric = gatewayEventMetric(event)
        HermPerformanceRecorder.mark(metric)
        HermPerformanceRecorder.measure("gateway_event", as: metric) { handleGatewayEvent(event) }
    }

    private func gatewayEventMetric(_ event: HermesEventRouter.Event) -> String {
        guard let owner = event.sessionID else {
            return "events.unscoped"
        }
        return currentSessionIDs.contains(owner) ? "events.current" : "events.background"
    }

    private func handleGatewayEvent(_ event: HermesEventRouter.Event, recoveryOnly: Bool = false) {
        let type = event.type
        let params = event.params
        let noticePayload = event.payload
        let eventSessionID = event.sessionID
        if Self.isConversationPromptEvent(type), promptOwner(of: event) == nil { return }
        // The authority emits a completion for a cancelled queue admission with no execution.
        // It must not settle the active turn or release the local composer queue.
        if type == "message.complete", noticePayload["outcome"] as? String == "cancelled",
            params["execution_generation"] == nil, noticePayload["execution_generation"] == nil,
            let admissionID = params["admission_id"] as? String, !admissionID.isEmpty,
            noticePayload["admission_id"] as? String == admissionID
        {
            guard acceptGatewayEvent(type: type, params: params) else { return }
            eventRouter.route(event, includingGlobal: false)
            guard let sessionID, eventSessionID == sessionID,
                [params["profile"], noticePayload["profile"]].compactMap({ $0 as? String })
                    .allSatisfy({ Self.normalizedProfileID($0) == (sessionProfileID ?? profileScopeID) })
            else { return }
            removeCancelledSend(admissionID: admissionID, owner: composerDraftKey)
            return
        }
        let storedTip = transcriptHistoryCursor?.readOnlyResolvedSessionID
        let matchesSelection = eventSessionID.map { owner in
            currentSessionIDs.contains(owner) || owner == storedTip || rowSessionID(owner) == sessionStorageID
        }
        let isStoredSelection = storedTranscriptAttach != nil && matchesSelection == true
        let settlesTurn = type == "message.complete" || type == "error"
        let queueCompletionOwner =
            settlesTurn && (!isStoredSelection || storedTranscriptAttach == .publishing)
            ? eventSessionID.flatMap { owner -> String? in
                guard
                    Self.eventBelongsToSession(
                        type: type, envelopeSessionID: params["session_id"] as? String, eventSessionID: owner,
                        payload: noticePayload, currentSessionID: owner, agents: [])
                else { return nil }
                if let sequence = (params["seq"] as? NSNumber)?.intValue,
                    let latest = gatewayReplayHistory.highest(for: owner), sequence <= latest
                {
                    return nil
                }
                return owner
            } : nil
        guard acceptGatewayEvent(type: type, params: params) else { return }
        if type == "session.title", !recoveryOnly { observeAutomaticTitle(event) }
        if matchesSelection == true, let eventSessionID,
            Self.eventBelongsToSession(
                type: type, envelopeSessionID: params["session_id"] as? String, eventSessionID: eventSessionID,
                payload: noticePayload, currentSessionID: eventSessionID, agents: []),
            type == "message.start" || Self.isMidTurnEvent(type)
        {
            if type == "message.start" || currentTurnRuntimeID != eventSessionID {
                currentTurnAdmissionID = nil
                currentTurnExecutionID = nil
                currentTurnAuthorityEpoch = nil
                currentTurnExecutionGeneration = nil
            }
            currentTurnRuntimeID = eventSessionID
            currentTurnAdmissionID =
                (noticePayload["admission_id"] as? String) ?? (params["admission_id"] as? String)
                ?? currentTurnAdmissionID
            currentTurnExecutionID =
                (noticePayload["execution_id"] as? String) ?? (params["execution_id"] as? String)
                ?? currentTurnExecutionID
            currentTurnAuthorityEpoch =
                (noticePayload["authority_epoch"] as? Int) ?? (params["authority_epoch"] as? Int)
                ?? currentTurnAuthorityEpoch
            currentTurnExecutionGeneration =
                (noticePayload["execution_generation"] as? Int) ?? (params["execution_generation"] as? Int)
                ?? currentTurnExecutionGeneration
        }
        var recoveredOwner: ProfileScopedID?
        if type == "message.complete" || type == "error", let runtimeID = eventSessionID,
            matchesSelection != true, !hasShutDown
        {
            let matches = backgroundTurnOwners.filter { $0.value.runtimeID == runtimeID }
            let admissionID = (noticePayload["admission_id"] as? String) ?? (params["admission_id"] as? String)
            let executionID = (noticePayload["execution_id"] as? String) ?? (params["execution_id"] as? String)
            let authorityEpoch = (noticePayload["authority_epoch"] as? Int) ?? (params["authority_epoch"] as? Int)
            let executionGeneration =
                (noticePayload["execution_generation"] as? Int) ?? (params["execution_generation"] as? Int)
            let acceptedStop = sessionStopAttempts.contains { owner, attempt in
                guard let sessionID = owner.sessionID else { return false }
                return matches.keys.contains(ProfileScopedID(profileID: owner.profileID, resourceID: sessionID))
                    && attempt.outcome == .accepted && attempt.tailPending
            }
            if matches.count == 1, let (storageID, captured) = matches.first,
                type == "message.complete" || acceptedStop, captured.epoch == gatewayReplayEpoch,
                Self.eventBelongsToSession(
                    type: type, envelopeSessionID: params["session_id"] as? String, eventSessionID: runtimeID,
                    payload: noticePayload, currentSessionID: runtimeID, agents: []),
                admissionID == nil || captured.admissionID == nil || admissionID == captured.admissionID,
                executionID == nil || captured.executionID == nil || executionID == captured.executionID,
                authorityEpoch == nil || captured.authorityEpoch == nil || authorityEpoch == captured.authorityEpoch,
                executionGeneration == nil || captured.executionGeneration == nil
                    || executionGeneration == captured.executionGeneration,
                (admissionID != nil && admissionID == captured.admissionID)
                    || (executionID != nil && executionID == captured.executionID)
                    || (authorityEpoch != nil && authorityEpoch == captured.authorityEpoch
                        && executionGeneration != nil && executionGeneration == captured.executionGeneration)
                    || (captured.sequence.map { previous in
                        (params["seq"] as? NSNumber).map { $0.intValue > previous } ?? false
                    } ?? true),
                [params["profile"] as? String, noticePayload["profile"] as? String].compactMap({ $0 })
                    .allSatisfy({ Self.normalizedProfileID($0) == captured.profileID })
            {
                recoveredOwner = storageID
                inFlightTurnActivityBySessionID[storageID] = nil
                if let redirect = redirectingPrompts[storageID.resourceID], redirect.runtimeSessionID == runtimeID,
                    redirect.profileID == captured.profileID, let correctionID = redirect.correctionID
                {
                    unconfirmedUserMessagesBySessionID[storageID]?.removeAll { $0.id != correctionID }
                    backgroundTurnOwners[storageID] = BackgroundTurnOwner(
                        runtimeID: captured.runtimeID, profileID: captured.profileID, epoch: captured.epoch,
                        sequence: (params["seq"] as? NSNumber)?.intValue ?? captured.sequence,
                        admissionID: nil, executionID: nil, authorityEpoch: nil, executionGeneration: nil)
                } else {
                    unconfirmedUserMessagesBySessionID[storageID] = nil
                    backgroundTurnOwners[storageID] = nil
                }
            }
        }
        if let owner = recoveryOnly ? (recoveredOwner == nil ? nil : eventSessionID) : queueCompletionOwner {
            for (key, pending) in redirectingPrompts
            where pending.runtimeSessionID == owner
                && [params["profile"] as? String, noticePayload["profile"] as? String].compactMap({ $0 })
                    .allSatisfy({ Self.normalizedProfileID($0) == pending.profileID })
                && (recoveredOwner == nil
                    || (key == recoveredOwner?.resourceID && pending.profileID == recoveredOwner?.profileID))
            {
                var redirect = pending
                redirect.completedTurns += 1
                if sessionStopAttempts.contains(where: { stopOwner, attempt in
                    stopOwner.sessionID == key && attempt.outcome != .failed
                }) {
                    redirect.wasInterrupted = true
                }
                // Hermes owns one follow-up after the original turn.
                if redirect.isQueuedByHermes, redirect.completedTurns >= 2 || redirect.wasInterrupted {
                    redirectingPrompts.removeValue(forKey: key)
                    if let correctionID = redirect.correctionID {
                        releaseBackgroundRedirectCorrection(
                            correctionID, for: ProfileScopedID(profileID: redirect.profileID, resourceID: key))
                    }
                } else {
                    redirectingPrompts[key] = redirect
                }
            }
        }
        if recoveryOnly {
            if let recoveredOwner {
                let owner = SessionComposerDraft.Key(
                    profileID: recoveredOwner.profileID, sessionID: recoveredOwner.resourceID)
                if sessionStopAttempts[owner]?.outcome == .accepted { sessionStopAttempts[owner]?.tailPending = false }
            }
            return
        }
        let approvalID =
            type == "approval.request"
            ? eventSessionID.flatMap {
                pendingApprovalsBySessionID[$0]?.presentation.requestID
            } : nil
        if type == "approval.request", !capturePendingApproval(event) { return }
        if settlesTurn, matchesSelection == true {
            currentTurnRuntimeID = nil
            currentTurnAdmissionID = nil
            currentTurnExecutionID = nil
            currentTurnAuthorityEpoch = nil
            currentTurnExecutionGeneration = nil
        }
        let failed =
            type == "error" || type == "message.error"
            || (type == "message.complete" && Self.messageCompletionError(from: noticePayload) != nil)
        func acceptsCanonicalOwner(_ owner: String) -> Bool {
            let profiles = [
                params["profile"], params["profile_id"], noticePayload["profile"], noticePayload["profile_id"],
            ]
            .compactMap { $0 as? String }.filter { !$0.isEmpty }
            return Set(profiles).count <= 1
                && Self.eventBelongsToSession(
                    type: type, envelopeSessionID: params["session_id"] as? String,
                    eventSessionID: owner, payload: noticePayload, currentSessionID: owner, agents: [])
        }
        func canonicalProfile(_ owner: String) -> String? {
            [params["profile"], params["profile_id"], noticePayload["profile"], noticePayload["profile_id"]]
                .compactMap { $0 as? String }.first { !$0.isEmpty }
                ?? attentionProfile(sessionID: owner, params: params)
        }
        if type == "message.start", let owner = params["session_id"] as? String {
            if isBotModeLoaded && acceptsCanonicalOwner(owner) {
                botMode.canonicalChatActivity.record(
                    sessionID: rowSessionID(owner), profileID: canonicalProfile(owner),
                    state: .running)
            }
            let reference = interruptionNotice(.information, owner: owner)
            interruptionCoordinator?.clearFailure(
                owner: reference.sourceID, profileID: reference.profileID, gatewayID: reference.gatewayID)
        }
        if failed, let owner = (params["session_id"] as? String) ?? (noticePayload["session_id"] as? String) {
            if isBotModeLoaded && acceptsCanonicalOwner(owner) {
                botMode.canonicalChatActivity.record(
                    sessionID: rowSessionID(owner), profileID: canonicalProfile(owner),
                    state: nil)
            }
            let identity =
                (params["seq"] as? NSNumber).map { "\(gatewayReplayEpoch ?? "legacy"):\($0.stringValue)" }
                ?? UUID().uuidString
            completionNoticeIDs[rowSessionID(owner)] = identity
            let failure = interruptionNotice(
                .failure, owner: owner, eventID: identity, profileID: attentionProfile(sessionID: owner, params: params)
            )
            interruptionCoordinator?.recordFailure(failure)
            if interruptionCoordinator != nil, secondaryGatewaySettings != nil || matchesSelection != true {
                let detail = Self.messageCompletionError(from: noticePayload) ?? Self.eventText(noticePayload)
                notify(
                    title: failure.kind.title,
                    body: detail.isEmpty ? "Open the session to see what happened." : Self.safeUserDiagnostic(detail),
                    identifier: "failure:\(owner)", origin: failure)
            }
        }
        if type == "message.complete",
            let owner = (params["session_id"] as? String) ?? (noticePayload["session_id"] as? String)
        {
            let identity =
                (failed ? completionNoticeIDs[rowSessionID(owner)] : nil)
                ?? (params["seq"] as? NSNumber).map { "\(gatewayReplayEpoch ?? "legacy"):\($0.stringValue)" }
                ?? UUID().uuidString
            completionNoticeIDs[rowSessionID(owner)] = identity
            if completionNoticeIDs.count > 256 { completionNoticeIDs = [rowSessionID(owner): identity] }
            let matchingStops = sessionStopAttempts.filter { $0.key.sessionID == rowSessionID(owner) }
            let stoppedTail =
                matchingStops.count == 1
                && matchingStops.first?.value.outcome == .accepted && matchingStops.first?.value.tailPending == true
            let currentStoppedTail =
                isDiscardingStoppedTurn
                && sessionID.map {
                    Self.eventBelongsToSession(
                        type: type, envelopeSessionID: params["session_id"] as? String,
                        eventSessionID: owner, payload: noticePayload, currentSessionID: $0,
                        agents: sessionAgents + activeSubagents)
                } == true
            if !failed && !stoppedTail && !currentStoppedTail {
                if isBotModeLoaded && acceptsCanonicalOwner(owner) {
                    botMode.canonicalChatActivity.record(
                        sessionID: rowSessionID(owner), profileID: canonicalProfile(owner),
                        state: .finished)
                }
                let notice = interruptionNotice(
                    .completion, owner: owner, profileID: attentionProfile(sessionID: owner, params: params))
                interruptionCoordinator?.recordCompletion(notice)
                if secondaryGatewaySettings != nil, interruptionCoordinator != nil {
                    notify(
                        title: notice.kind.title, body: "Open the session to read the reply.",
                        identifier: "completed:\(owner)", origin: notice)
                }
            } else if isBotModeLoaded && acceptsCanonicalOwner(owner) {
                botMode.canonicalChatActivity.record(
                    sessionID: rowSessionID(owner), profileID: canonicalProfile(owner),
                    state: nil)
            }
        }
        if secondaryGatewaySettings == nil, sharesMacWorkspace, let owner = params["session_id"] as? String,
            type == "message.start" || type == "message.complete" || failed
        {
            let origin = interruptionNotice(.information, owner: owner)
            let receipt = params["persisted_turn"] as? [String: Any]
            let completionRow =
                receipt?["complete"] as? Bool == true
                ? receipt.flatMap { TranscriptHistoryPaging.rowID($0, key: "final_assistant_row_id") } : nil
            DeveloperWorkflowModel.shared.observeTurnBaseline(
                origin: QuickDestination(profileID: origin.profileID, sessionID: origin.sourceID),
                started: type == "message.start", completed: type == "message.complete", failed: failed,
                completionRowID: completionRow)
        }
        if storedTranscriptAttach == nil { captureObservedKanbanTaskIDs(type: type, params: params) }
        let asks = type == "clarification.request" || type == "clarify.request"
        let previousQuestion = asks ? eventSessionID.flatMap { pendingClarificationsBySessionID[$0] } : nil
        capturePendingClarification(type: type, params: params)
        eventRouter.route(event)
        if !isStoredSelection, secondaryGatewaySettings == nil, failed || type == "approval.request" || asks,
            let owner = eventSessionID, acceptsCanonicalOwner(owner), let profile = canonicalProfile(owner),
            !asks || previousQuestion != pendingClarificationsBySessionID[owner],
            approvalID == nil || approvalID != pendingApprovalsBySessionID[owner]?.presentation.requestID
        {
            var key = SidebarReminders.Key(
                gateway: gatewaySettings.id, scope: .init(profileID: profile, resourceID: rowSessionID(owner)))
            // Older launch-profile rows can lack a profile, unlike the event inventory.
            if profile == "default", profileScopeID == nil, SidebarReminders.shared.markers[key] == nil {
                key = .init(gateway: key.gateway, scope: .init(profileID: nil, resourceID: key.scope.resourceID))
            }
            SidebarReminders.shared.wakeForDecision(
                key, at: dateValue(params["timestamp"]) ?? dateValue(noticePayload["timestamp"]) ?? Date(),
                replayed: params["herm_trace_replayed"] as? Bool == true)
        }
        reconcileDirectBotLifecycle(type: type, params: params)
        if interruptionCoordinator != nil, let owner = eventSessionID,
            secondaryGatewaySettings != nil || matchesSelection != true
        {
            notifyPendingDecision(type, owner: owner)
        }
        if let eventSessionID {
            if type == "approval.expire" {
                let requestID = Self.nestedClarificationString(keys: ["request_id"], in: params)
                resolveApproval(for: eventSessionID, requestID: requestID)
            } else if type == "approval.settled", let id = noticePayload["request_id"] as? String,
                let generation = HermesNativePromptRecovery.generation(in: noticePayload),
                pendingApprovalsBySessionID[eventSessionID]?.responseTarget?.executionGeneration == generation
            {
                resolveApproval(for: eventSessionID, requestID: id)
            }
        }
        if type == "approval.cancelled" { cancelApprovals(noticePayload) }
        let changesRecency = type == "message.start" || type == "message.complete" || type == "sessions.changed"
        let provesWorking = type == "message.start" || Self.isMidTurnEvent(type)
        let changesUnread = Self.isUnreadUpdateEvent(type)
        let eventProfile =
            changesRecency || provesWorking || changesUnread
            ? eventSessionID.flatMap { attentionProfile(sessionID: $0, params: params) } : nil
        let touchedAt =
            changesRecency
            ? dateValue(params["timestamp"]) ?? dateValue(noticePayload["timestamp"]) ?? Date() : nil
        if changesRecency {
            invalidateSidebarProfile(
                eventProfile ?? noticePayload["profile"] as? String ?? params["profile"] as? String)
            if type == "sessions.changed", let touchedAt {
                touchSession(sessionID: eventSessionID, at: touchedAt, profileID: eventProfile)
            }
        }
        if let eventSessionID, provesWorking {
            let ownerID = rowSessionID(eventSessionID)
            let matchingOwners = sessionStopAttempts.keys.filter { $0.sessionID == ownerID }
            let stop = matchingOwners.count == 1 ? matchingOwners.first.flatMap { sessionStopAttempts[$0] } : nil
            let stoppedTail = stop?.outcome == .accepted && stop?.tailPending == true
            if type == "message.start"
                || !(stoppedTail || (isDiscardingStoppedTurn && currentSessionIDs.contains(eventSessionID)))
            {
                updateSessionActivity(
                    sessionID: eventSessionID, isWorking: true,
                    profileID: eventProfile, touchedAt: touchedAt)
            }
        }
        if let eventSessionID {
            updateSessionActivityLabel(sessionID: eventSessionID, type: type, payload: noticePayload)
            listAgentTab(
                type: type, params: params, sessionID: eventSessionID, isSelected: matchesSelection == true)
        }
        // `sessions.changed` is a notification, not a new session snapshot.
        // Re-read the authoritative index after a turn completes so titles,
        // previews, and project membership in the left navigation are current.
        // Coalescing keeps a busy stream from issuing an index request for
        // every event.
        if type == "message.complete" || type == "sessions.changed" {
            refreshSessionIndexAfterActivity()
        }
        if changesUnread {
            markUnreadUpdate()
            if let eventSessionID {
                let isCurrentLiveSession =
                    eventSessionID == sessionID && !isStoredSelection
                    && (eventProfile != nil || !sessionProfileIsAmbiguous(eventSessionID))
                    && (eventProfile == nil || eventProfile == (sessionProfileID ?? profileScopeID ?? "default"))
                updateSessionActivity(
                    sessionID: eventSessionID, isWorking: false, unread: !isCurrentLiveSession,
                    profileID: eventProfile, touchedAt: touchedAt)
                // A reply that lands in the chat being watched is read as it arrives.
                if isCurrentLiveSession { markVisibleSessionSeen(eventSessionID) }
            }
            trimInactiveGatewayReplayHistory()
        }
        if let eventSessionID = queueCompletionOwner {
            let owner = rowSessionID(eventSessionID)
            if let sendID = queuedSubmissions[owner],
                pendingSessionSends.contains(where: { $0.id == sendID && $0.phase == .submitting }),
                !sessionStopAttempts.contains(where: { key, attempt in
                    key.sessionID == owner && attempt.outcome == .accepted && attempt.tailPending
                })
            {
                queuedSubmissions[owner] = nil
            }
            if !isStoredSelection { drainBackgroundQueuedPrompt(runtimeID: eventSessionID) }
        }
        handleEvent(type, params: params)
        if !isStoredSelection, let eventSessionID {
            settleStoppedTurnTail(type, eventSessionID: eventSessionID)
        }
    }

    func releaseBackgroundRedirectCorrection(_ correctionID: UUID, for key: ProfileScopedID) {
        unconfirmedUserMessagesBySessionID[key]?.removeAll { $0.id == correctionID }
        if unconfirmedUserMessagesBySessionID[key]?.isEmpty == true {
            unconfirmedUserMessagesBySessionID[key] = nil
        }
        if inFlightTurnActivityBySessionID[key] == nil, unconfirmedUserMessagesBySessionID[key] == nil {
            backgroundTurnOwners[key] = nil
        }
    }

    private func settleStoppedTurnTail(_ type: String, eventSessionID: String) {
        guard type == "message.start" || type == "message.complete" || type == "error" else { return }
        let ownerID = rowSessionID(eventSessionID)
        let matchingOwners = sessionStopAttempts.keys.filter { $0.sessionID == ownerID }
        if matchingOwners.count == 1, let owner = matchingOwners.first,
            sessionStopAttempts[owner]?.outcome == .accepted
        {
            sessionStopAttempts[owner]?.tailPending = false
        }
    }

    /// Hermes frequently clears completed terminal rows before the next
    /// session-Kanban polling pass. Capture an exact task ID at the gateway
    /// boundary, while the command/result still exists, so a task whose
    /// database row lacks `session_id` can remain visible to its owner.
    func captureObservedKanbanTaskIDs(type: String, params: [String: Any]) {
        guard
            type == "tool.call" || type == "tool.start" || type == "tool.use" || type == "tool_use"
                || type == "tool.result" || type == "tool_result" || type == "tool.complete" || type == "tool_complete",
            let currentSessionID = sessionID
        else { return }
        let payload = params["payload"] as? [String: Any] ?? [:]
        let envelopeSessionID = params["session_id"] as? String
        let eventSessionID = envelopeSessionID ?? (payload["session_id"] as? String)
        guard
            Self.eventBelongsToSession(
                type: type,
                envelopeSessionID: envelopeSessionID,
                eventSessionID: eventSessionID,
                payload: payload,
                currentSessionID: currentSessionID,
                agents: sessionAgents + activeSubagents
            )
        else { return }

        guard let taskID = Self.kanbanCardReference(inToolPayload: payload) else { return }
        let taskIDs: Set<String> = [taskID]

        let aliases = [currentSessionID, sessionStorageID, kanbanAttributionSessionID, kanbanSessionID]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for alias in aliases {
            let existing = observedKanbanTaskIDsBySessionID[alias, default: []]
            let merged = existing.union(taskIDs)
            if merged != existing {
                observedKanbanTaskIDsBySessionID[alias] = merged
            }
        }
        // Preserve the trusted card reference so a null `task.session_id`
        // remains recoverable after app restart. The hidden reference is not
        // presented as Bot work; `kanban show` remains the source of its
        // lifecycle, title, assignee, and heartbeat.
        let originSessionID = sessionStorageID ?? currentSessionID
        for taskID in taskIDs
        where !botActivityBySessionID[originSessionID, default: []].contains(where: {
            $0.isKanbanReference && $0.linkedCardID == taskID
        }) {
            insertBotActivity(
                BotActivityRecord(
                    id: "kanban-reference:\(originSessionID):\(taskID)",
                    originSessionID: originSessionID,
                    botID: "kanban-reference",
                    botName: "Hermes Kanban",
                    summary: "Exact Hermes card reference",
                    state: .queued,
                    linkedCardID: taskID
                ))
        }
        // Repeated references can carry status changes for an existing card.
        // Notify Activity for those as well as newly discovered IDs.
        observedKanbanTaskRevision &+= 1
        DebugLog.write("kanban: observed exact task reference in session activity")
    }

    /// Direct mentions bind to the recipient before submission; only that
    /// session's events may update their activity or supply the inline reply.
    func reconcileDirectBotLifecycle(type: String, params: [String: Any]) {
        let payload = params["payload"] as? [String: Any] ?? [:]
        let eventSessionID = (params["session_id"] as? String) ?? (payload["session_id"] as? String)
        guard let eventSessionID, !eventSessionID.isEmpty else { return }
        let matching = inFlightBotActivities.values.filter {
            $0.botChatSessionID == eventSessionID
        }
        if !matching.isEmpty, let step = Self.botMentionActivity(type: type, payload: payload) {
            for activity in matching where activity.submissionStarted {
                activity.mood = step.mood
                if botLiveSteps[activity.activityID] != step.title { botLiveSteps[activity.activityID] = step.title }
            }
        }
        switch type {
        case "approval.request":
            setInFlightBotActivityWaiting(for: eventSessionID)
        case "clarification.request", "clarify.request":
            let requestID = Self.nestedClarificationString(keys: ["request_id", "id"], in: params)
            setInFlightBotActivityWaiting(for: eventSessionID, requestID: requestID)
        case "clarify.expire", "clarification.expire":
            let requestID = Self.nestedClarificationString(keys: ["request_id", "id"], in: params)
            if let requestID {
                updateInFlightBotActivity(
                    for: requestID, state: .canceled, result: "This question expired before Hermes received an answer.")
            }
        case "message.start":
            setInFlightBotActivityWorking(for: eventSessionID)
        case "message.delta":
            guard let delta = (payload["delta"] as? String) ?? (payload["text"] as? String), !delta.isEmpty
            else { return }
            for activity in matching { activity.replyText.append(contentsOf: delta) }
        case "message.complete", "message.error", "error":
            let rawError =
                Self.messageCompletionError(from: payload)
                ?? (type == "message.complete" ? nil : Self.eventText(payload))
            let error = rawError.map(Self.safeUserDiagnostic)
            for activity in matching {
                let completedText = Self.completedMessageText(from: payload).flatMap { $0.isEmpty ? nil : $0 }
                let reply = error ?? completedText ?? activity.replyText
                updateBotActivity(
                    id: activity.activityID, state: error == nil ? .completed : .failed,
                    result: reply.isEmpty ? nil : reply)
                if currentSessionIDs.contains(activity.originSessionID), !currentSessionIDs.contains(eventSessionID),
                    !reply.isEmpty,
                    let record = botActivityBySessionID[activity.originSessionID]?.first(where: {
                        $0.id == activity.activityID
                    })
                {
                    insertMentionReply(reply, for: record, isError: error != nil)
                }
                inFlightBotActivities.removeValue(forKey: activity.activityID)
            }
            if !currentSessionIDs.contains(eventSessionID),
                matching.contains(where: { $0.submissionStarted && currentSessionIDs.contains($0.originSessionID) })
            {
                drainQueuedPromptIfIdle()
            }
        default:
            break
        }
    }

    /// Accept both current Hermes events (which carry `seq`) and older
    /// gateways (which do not). Replayed events use this same boundary so
    /// de-duplication and ownership remain centralized.
    func acceptGatewayEvent(type: String, params: [String: Any]) -> Bool {
        guard !hasShutDown else { return false }
        if type == "gateway.ready",
            let payload = params["payload"] as? [String: Any],
            let epoch = payload["replay_epoch"] as? String,
            !epoch.isEmpty,
            epoch != gatewayReplayEpoch
        {
            gatewayReplayEpoch = epoch
            observedAutomaticTitle = nil
            pendingAttachedEvents.removeAll()
            gatewayReplayHistory = GatewayReplayHistory()
            if sessionID != nil { refreshDelegationStatus() }
            return true
        }

        guard let sequence = (params["seq"] as? NSNumber)?.intValue ?? params["seq"] as? Int,
            let eventSessionID = (params["session_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !eventSessionID.isEmpty
        else {
            return true
        }

        let count = gatewayReplayHistory.count
        let relayEpoch = sessionRPCClient.nativeVerified ? nil : params["replay_epoch"] as? String
        guard let previousHighest = gatewayReplayHistory.accept(sequence, for: eventSessionID, epoch: relayEpoch) else {
            return false
        }
        if gatewayReplayHistory.count != count { trimInactiveGatewayReplayHistory() }

        if previousHighest > 0, sequence > previousHighest, sequence - previousHighest > 1 {
            DebugLog.write("activity: gateway sequence gap detected")
            replayGatewayEvents(for: eventSessionID, after: previousHighest)
        }
        return true
    }

    func trimInactiveGatewayReplayHistory() {
        guard gatewayReplayHistory.count > GatewayReplayHistory.inactiveLimit else { return }
        let protected = sessionEventOwners(requestedSessionID: nil).union(gatewayReplayInFlight)
        gatewayReplayHistory.trimInactive { id in
            if protected.contains(id) { return true }
            let row = rowSessionID(id)
            if pendingApprovalsBySessionID[id] != nil || pendingApprovalsBySessionID[row] != nil
                || pendingClarificationsBySessionID[id] != nil || pendingClarificationsBySessionID[row] != nil
            {
                return true
            }
            if let index = recentIndexByID[row], sessions[index].isWorking { return true }
            if let index = pinnedIndexByID[row], pinnedSessions[index].isWorking { return true }
            if let index = allBotIndexByID[row] {
                switch allBotSessionsState {
                case .ready(let rows), .stale(let rows, _): return rows[index].isWorking
                default: break
                }
            }
            return false
        }
    }

    func replayTrackedGatewayEvents(includingSelectedTranscript: Bool = true) {
        gatewayReplayTask?.cancel()
        reconcilingGateway = true
        gatewayReplayTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.reconcilingGateway = false } }
            let selectedIDs = Set([self.sessionID, self.sessionStorageID].compactMap { $0 })
            let trackedIDs = selectedIDs.union([self.kanbanAttributionSessionID].compactMap { $0 })
            let ids = includingSelectedTranscript ? trackedIDs : trackedIDs.subtracting(selectedIDs)
            for id in ids where !id.isEmpty {
                guard !Task.isCancelled else { return }
                let last = self.gatewayReplayHistory.highest(for: id) ?? 0
                guard last > 0 || self.sessionRPCClient.nativeVerified else { continue }
                self.replayGatewayEvents(for: id, after: last)
            }
            if !Task.isCancelled, !self.sharesMacWorkspace,
                self.pendingSessionSends.contains(where: { $0.owner == self.composerDraftKey && $0.phase == .uncertain }
                )
            {
                await self.checkDeliveryStatus()
            }
        }
    }

    func replayGatewayEvents(for sessionID: String, after sequence: Int) {
        guard !hasShutDown, !gatewayReplayInFlight.contains(sessionID) else { return }
        gatewayReplayInFlight.insert(sessionID)
        let generation = sessionResumeGeneration
        let native = sessionRPCClient.nativeVerified
        let profile = attentionProfile(sessionID: sessionID, params: [:])
        let connectionEpoch = botSelectionConnectionEpoch
        let revision = messagesRevision
        let previousSequence = gatewayReplayHistory.highest(for: sessionID)
        let previousReplayEpoch = gatewayReplayEpoch
        let relayEpoch = gatewayReplayHistory.epoch(for: sessionID)
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.gatewayReplayInFlight.remove(sessionID) }
            @MainActor func ownsSelectedTranscript() -> Bool {
                self.sessionResumeGeneration == generation && self.botSelectionConnectionEpoch == connectionEpoch
                    && self.sessionID == sessionID && (self.sessionProfileID ?? self.profileScopeID) == profile
                    && !self.hasShutDown
            }
            do {
                var scope: [String: Any] = ["session_id": sessionID]
                if native, profile == nil { return }
                scope["profile"] = profile
                var cursor = scope
                cursor[native ? "last_sequence" : "last_seen"] = sequence
                if sequence > 0 { cursor["replay_epoch"] = native ? previousReplayEpoch : relayEpoch }
                var result = try await self.sessionRPCClient.request(
                    HermesFeatureIDs.ID.sessionEventsSince.rawValue, params: cursor)
                guard !self.hasShutDown, self.sessionResumeGeneration == generation,
                    self.botSelectionConnectionEpoch == connectionEpoch
                else { return }
                if native {
                    let snapshot = try await self.sessionRPCClient.request(
                        HermesFeatureIDs.ID.sessionResume.rawValue, params: scope)
                    guard
                        !self.hasShutDown, self.sessionResumeGeneration == generation,
                        self.botSelectionConnectionEpoch == connectionEpoch
                    else { return }
                    if result["snapshot_required"] as? Bool == true {
                        guard let profile,
                            let resolvedID = snapshot["session_id"] as? String, !resolvedID.isEmpty,
                            Self.resumeResponseProvesSessionOwnership(
                                requestedSessionID: sessionID,
                                resolvedSessionID: resolvedID, result: snapshot),
                            let storageID = Self.stableSessionID(from: snapshot), !storageID.isEmpty,
                            let replayEpoch = snapshot["replay_epoch"] as? String, !replayEpoch.isEmpty,
                            let lastSequence = snapshot["last_sequence"] as? Int, lastSequence >= 0
                        else { throw HermesGateway.GatewayError.malformedResponse }
                        if snapshot["running"] as? Bool == true {
                            // An active turn may be waiting on an answer. Restore
                            // its prompt even though the transcript isn't settled
                            // enough to replace the current projection.
                            guard self.sessionID == sessionID, self.sessionProfileID == profile,
                                self.sessionStorageID == nil || self.sessionStorageID == storageID
                            else { return }
                            self.restoreOpenConversationPrompts(from: snapshot, for: sessionID)
                            self.conversationReplayNeedsRefresh = true
                            return
                        }
                        let key = self.workspaceIdentity(profileID: profile, sessionID: storageID)
                        let path = TranscriptHistoryPaging.pagePath(
                            sessionID: storageID, profileID: profile,
                            limit: TranscriptHistoryPaging.conversationBufferRowLimit, offset: 0)
                        self.sessionTranscriptCache.invalidate(key, path: path, client: self.sessionRPCClient)
                        guard self.sessionID == sessionID, self.sessionStorageID == storageID,
                            self.sessionProfileID == profile, snapshot["running"] as? Bool == false
                        else { return }
                        let tail = try await self.readStoredTranscriptTail(
                            storageSessionID: storageID, profileID: profile, minimumRowCount: self.messages.count)
                        let (parsed, references) = await Self.parseMessagesOffMain(
                            tail.rows, defaultBotProfileID: nil, defaultBotDisplayName: nil)
                        guard !self.hasShutDown, self.sessionResumeGeneration == generation,
                            self.botSelectionConnectionEpoch == connectionEpoch,
                            self.sessionID == sessionID, self.sessionStorageID == storageID,
                            self.sessionProfileID == profile, self.messagesRevision == revision,
                            self.gatewayReplayEpoch == previousReplayEpoch,
                            self.gatewayReplayHistory.highest(for: sessionID) == previousSequence
                        else { return }
                        let stable = Self.keepingMessageIDs(
                            parsed, previous: self.transcriptRowIDs(for: self.messages),
                            previousMessages: self.messages)
                        let renamed = Dictionary(
                            parsed.rowIDs.compactMap { row, id in stable.rowIDs[row].map { (id, $0) } },
                            uniquingKeysWith: { first, _ in first })
                        let restored = RestoredTranscript(
                            messages: stable.messages, rowIDs: stable.rowIDs, queuedRowIDs: parsed.queuedRowIDs,
                            timestampedMessageIndices: parsed.timestampedMessageIndices,
                            trailingActivity: parsed.trailingActivity)
                        let pending = self.reconcilePendingSends(
                            for: self.composerDraftKey, transcript: restored, replacingTranscript: true)
                        let unconfirmed =
                            self.unconfirmedUserMessagesBySessionID[
                                ProfileScopedID(profileID: profile, resourceID: storageID)] ?? []
                        self.discardStreamingMessage()
                        self.messages = pending.mergingUnmatchedSends(into: restored) + pending.queuedMessages
                        self.messages.append(contentsOf: Self.missingUserMessages(unconfirmed, from: self.messages))
                        self.replaceTranscriptRowIDs(restored.rowIDs)
                        self.storedMessageReferences = Dictionary(
                            references.map { (renamed[$0.key] ?? $0.key, $0.value) },
                            uniquingKeysWith: { first, _ in first })
                        self.transcriptHistoryCursor = tail.cursor
                        self.endLocalTurn(eventSessionID: sessionID)
                        self.restoreOpenConversationPrompts(from: snapshot, for: sessionID)
                        if self.gatewayReplayEpoch != replayEpoch {
                            self.gatewayReplayEpoch = replayEpoch
                            self.pendingAttachedEvents.removeAll()
                            self.gatewayReplayHistory = GatewayReplayHistory()
                        }
                        _ = self.gatewayReplayHistory.accept(lastSequence, for: sessionID)
                        self.conversationReplayNeedsRefresh = false
                        return
                    }
                    result["open_requests"] = snapshot["open_requests"]
                }
                if !native, result["snapshot_required"] as? Bool == true,
                    let epoch = result["replay_epoch"] as? String, !epoch.isEmpty, self.sessionID == sessionID
                {
                    var resume = scope
                    resume["omit_messages"] = true
                    let snapshot = try await self.sessionRPCClient.request(
                        HermesFeatureIDs.ID.sessionResume.rawValue, params: resume)
                    guard !self.hasShutDown, self.sessionResumeGeneration == generation,
                        self.botSelectionConnectionEpoch == connectionEpoch, self.sessionID == sessionID,
                        snapshot["session_id"] as? String == sessionID,
                        self.attentionProfile(sessionID: sessionID, params: [:]) == profile
                    else { return }
                    self.restoreOpenConversationPrompts(from: snapshot, for: sessionID)
                    if ownsSelectedTranscript() { self.conversationReplayNeedsRefresh = true }
                    return
                }
                if native || result["replay_epoch"] == nil,
                    let epoch = result["epoch"] as? String, !epoch.isEmpty, epoch != self.gatewayReplayEpoch
                {
                    self.gatewayReplayEpoch = epoch
                    self.pendingAttachedEvents.removeAll()
                    self.gatewayReplayHistory = GatewayReplayHistory()
                }
                let frames = result["events"] as? [[String: Any]] ?? []
                for frame in frames.sorted(by: { lhs, rhs in
                    let left = (lhs["seq"] as? NSNumber)?.intValue ?? lhs["seq"] as? Int ?? 0
                    let right = (rhs["seq"] as? NSNumber)?.intValue ?? rhs["seq"] as? Int ?? 0
                    return left < right
                }) {
                    guard let type = frame["type"] as? String else { continue }
                    var replayed = frame
                    replayed["herm_trace_replayed"] = true
                    let event = HermesEventRouter.Event(type: type, params: replayed)
                    let borrowed =
                        event.sessionID.map { owner in
                            !self.sessionEventOwners(requestedSessionID: nil, includeRecovery: false).contains(owner)
                                && self.backgroundTurnOwners.values.contains { $0.runtimeID == owner }
                        } ?? false
                    if borrowed {
                        if type == "message.complete" || type == "error" {
                            self.handleGatewayEvent(event, recoveryOnly: true)
                        }
                    } else {
                        self.receiveGatewayEvent(type, params: replayed)
                    }
                }
                // Server requests are returned separately from the sequenced event history.
                for request in result["open_requests"] as? [[String: Any]] ?? [] {
                    guard let event = HermesGateway.event(forServerRequest: request),
                        Self.isConversationPromptEvent(event.type),
                        let owner = event.params["session_id"] as? String, owner == sessionID
                    else { continue }
                    self.receiveGatewayEvent(event.type, params: event.params)
                }
                if (result["truncated"] as? Bool) == true {
                    if ownsSelectedTranscript() { self.conversationReplayNeedsRefresh = true }
                    self.refreshDelegationStatus()
                }
            } catch {
                if sequence > 0, ownsSelectedTranscript(), !(error is CancellationError) {
                    self.conversationReplayNeedsRefresh = true
                }
                DebugLog.write(
                    "activity: gateway replay unavailable: \(Self.safeUserDiagnostic(error.localizedDescription))")
            }
        }
    }

    private static func isConversationPromptEvent(_ type: String) -> Bool {
        switch type {
        case "approval.request", "approval.expire", "approval.settled", "clarify.request", "clarification.request",
            "clarify.expire", "clarification.expire", "clarify.settled", "prompt.request", "prompt.expire",
            "connection.request", "connection.update", "desktop.card.request", "desktop.card.expire":
            true
        default: false
        }
    }

    /// Every prompt must name its session. A live or stored ID may identify the
    /// open conversation, but a conflicting profile or the shared title may not.
    private func promptOwner(of event: HermesEventRouter.Event) -> String? {
        guard let owner = event.sessionID, !owner.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            owner != BotService.canonicalBotChatTitle,
            Self.eventBelongsToSession(
                type: event.type, envelopeSessionID: event.envelopeSessionID, eventSessionID: owner,
                payload: event.payload, currentSessionID: owner, agents: [])
        else { return nil }
        let reported = Set(
            [
                event.params["profile"] as? String, event.payload["profile"] as? String,
                event.params["profile_id"] as? String, event.payload["profile_id"] as? String,
            ].compactMap(Self.normalizedProfileID))
        guard reported.count <= 1 else { return nil }
        if reported.isEmpty, event.type.hasPrefix("connection.") || event.type.hasPrefix("desktop.card."),
            sessionProfileIsAmbiguous(owner)
        {
            return nil
        }
        if promptSessionIDs.contains(owner), let profile = reported.first,
            profile != (sessionProfileID ?? profileScopeID ?? "default")
        {
            return nil
        }
        return owner
    }

    private func currentPromptOwner(of event: HermesEventRouter.Event) -> String? {
        guard let owner = promptOwner(of: event), promptSessionIDs.contains(owner) else { return nil }
        return owner
    }

    /// A disconnect can lose `clarify.settled`. A snapshot past the asking turn proves the question is over.
    private func dropFinishedClarification(from resume: [String: Any], for runtimeID: String) {
        guard resume["session_id"] as? String == runtimeID, resume["prompts"] is [[String: Any]],
            let generation = resume["execution_generation"] as? Int,
            let target = pendingClarificationsBySessionID[runtimeID]?.responseTarget,
            let asked = target.executionGeneration,
            generation > asked || (generation == asked && resume["running"] as? Bool == false)
        else { return }
        markClarificationResolved(target.requestID)
        _ = removePendingClarification(for: runtimeID, requestID: target.requestID)
        guard clarificationRequestID == target.requestID, !isRespondingToClarification else { return }
        showClarification(nil)
        clarificationResponseError = nil
        if status == .needsClarification { status = .idle }
    }

    func restoreOpenConversationPrompts(from resume: [String: Any], for runtimeID: String) {
        guard sessionID == runtimeID else { return }
        let profile = sessionProfileID ?? profileScopeID
        dropFinishedClarification(from: resume, for: runtimeID)
        if let pending = resume["pending_connection"] as? [String: Any] {
            receiveGatewayEvent(
                "connection.request",
                params: ["session_id": runtimeID, "profile": profile ?? "default", "payload": pending])
        }
        let frames =
            (try? HermesNativePromptRecovery.frames(resume, session: runtimeID, profile: profile))
            ?? (resume["open_requests"] as? [[String: Any]] ?? [])
        let requests = frames.compactMap(HermesGateway.event(forServerRequest:))
            .filter { currentPromptOwner(of: .init(type: $0.type, params: $0.params)) != nil }
        // The gateway can report a queued approval even when it has no open server request frame.
        if !requests.contains(where: { $0.type == "approval.request" }),
            let approval = resume["pending_approval"] as? [String: Any], !approval.isEmpty
        {
            let event = HermesEventRouter.Event(
                type: "approval.request",
                params: ["session_id": approval["session_id"] as? String ?? runtimeID, "payload": approval])
            if currentPromptOwner(of: event) != nil { receiveGatewayEvent(event.type, params: event.params) }
        }
        for request in requests { receiveGatewayEvent(request.type, params: request.params) }
    }

    private func capturePendingApproval(_ event: HermesEventRouter.Event) -> Bool {
        guard let owner = event.sessionID else { return false }
        let profile = attentionProfile(sessionID: owner, params: event.params)
        var aliases: Set<String> = [owner]
        if pendingApprovalsBySessionID[owner]?.profileID == profile || pendingApprovalsBySessionID[owner] == nil {
            aliases.formUnion(pendingApprovalAliasesBySessionID[owner] ?? [])
        }
        if promptSessionIDs.contains(owner) { aliases.formUnion(promptSessionIDs) }
        let approval = ApprovalPresentation.from(payload: event.payload)
        guard
            let record = captureConversationApproval(
                approval,
                target: attentionTarget(sessionID: owner, requestID: approval.requestID, params: event.params),
                serverRequestID: event.payload["server_request_id"] as? String, profileID: profile, aliases: aliases)
        else { return false }
        let pendingApproval = PendingApproval(
            title: record.approval.title, detail: record.approval.detail, presentation: record.approval,
            responseTarget: record.target, serverRequestID: record.serverRequestID, profileID: record.profileID)
        for alias in record.aliases {
            pendingApprovalsBySessionID[alias] = pendingApproval
            pendingApprovalAliasesBySessionID[alias] = record.aliases
        }
        return true
    }

    func restorePendingApproval(for sessionIDs: [String?]) {
        let identities =
            sessionIDs
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != BotService.canonicalBotChatTitle }
        addResolvedApprovalAliases(Set(identities))
        guard
            let approval = identities.compactMap({ pendingApprovalsBySessionID[$0] }).first(where: {
                isCurrentApprovalProfile($0.profileID)
            })
        else {
            approvalTitle = nil
            approvalText = nil
            approvalDetails = nil
            return
        }
        // A resume may reveal runtime and durable aliases for the same
        // conversation. Preserve that alias group so a response from another
        // surface clears the whole request even while this session is hidden.
        var aliases = Set(identities)
        for identity in identities {
            guard let pending = pendingApprovalsBySessionID[identity], isCurrentApprovalProfile(pending.profileID)
            else { continue }
            aliases.formUnion(pendingApprovalAliasesBySessionID[identity] ?? [])
        }
        addConversationApprovalAliases(aliases, pending: approval)
        for identity in aliases {
            pendingApprovalsBySessionID[identity] = approval
            pendingApprovalAliasesBySessionID[identity] = aliases
        }
        approvalTitle = approval.title
        approvalText = approval.detail
        approvalDetails = approval.presentation
        status = .needsApproval
    }

    @discardableResult
    func removePendingApproval(for sessionID: String) -> Set<String> {
        let aliases = pendingApprovalAliasesBySessionID[sessionID] ?? [sessionID]
        for alias in aliases {
            pendingApprovalsBySessionID.removeValue(forKey: alias)
            pendingApprovalAliasesBySessionID.removeValue(forKey: alias)
        }
        return aliases
    }

    func capturePendingClarification(type: String, params: [String: Any]) {
        guard
            type == "clarification.request" || type == "clarify.request"
                || type == "clarification.expire" || type == "clarify.expire" || type == "clarify.settled"
        else { return }
        let event = HermesEventRouter.Event(type: type, params: params)
        guard let ownerSessionID = event.sessionID else { return }

        if type == "clarify.settled" {
            guard let id = event.payload["request_id"] as? String,
                let generation = HermesNativePromptRecovery.generation(in: event.payload),
                let current = pendingClarificationsBySessionID[ownerSessionID]?.responseTarget,
                current.requestID == id, current.executionGeneration == generation
            else { return }
            markClarificationResolved(id)
            _ = removePendingClarification(for: ownerSessionID, requestID: id)
            return
        }
        if type == "clarification.expire" || type == "clarify.expire" {
            let requestID = Self.nestedClarificationString(keys: ["request_id"], in: params)
            if let requestID { markClarificationResolved(requestID) }
            _ = removePendingClarification(for: ownerSessionID, requestID: requestID)
            return
        }

        var clarification = Self.pendingClarification(from: params)
        clarification.responseTarget = attentionTarget(
            sessionID: ownerSessionID, requestID: clarification.requestID, params: params)
        clarification.profileID = attentionProfile(sessionID: ownerSessionID, params: params)
        if let requestID = clarification.requestID,
            isClarificationResolved(requestID)
        {
            return
        }
        var aliases: Set<String> = [ownerSessionID]
        if pendingClarificationsBySessionID[ownerSessionID]?.profileID == clarification.profileID
            || pendingClarificationsBySessionID[ownerSessionID] == nil
        {
            aliases.formUnion(pendingClarificationAliasesBySessionID[ownerSessionID] ?? [])
        }
        if promptSessionIDs.contains(ownerSessionID) { aliases.formUnion(promptSessionIDs) }
        for alias in aliases {
            pendingClarificationsBySessionID[alias] = clarification
            pendingClarificationAliasesBySessionID[alias] = aliases
        }
    }

    func restorePendingClarification(for sessionIDs: [String?]) {
        let identities =
            sessionIDs
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != BotService.canonicalBotChatTitle }
        let profile = sessionProfileID ?? profileScopeID
        guard
            let clarification = identities.compactMap({ pendingClarificationsBySessionID[$0] }).first(where: {
                $0.profileID == profile
            })
        else {
            showClarification(nil)
            clarificationResponseError = nil
            return
        }
        var aliases = Set(identities)
        for identity in identities where pendingClarificationsBySessionID[identity]?.profileID == profile {
            aliases.formUnion(pendingClarificationAliasesBySessionID[identity] ?? [])
        }
        for identity in aliases {
            pendingClarificationsBySessionID[identity] = clarification
            pendingClarificationAliasesBySessionID[identity] = aliases
        }
        showClarification(clarification)
        clarificationResponseError = nil
        presentClarificationQuestion(clarification.transcriptText, restoring: true)
        if let id = clarification.requestID { presentedClarificationRequestIDs.insert(id) }
        status = .needsClarification
    }

    @discardableResult
    func removePendingClarification(for sessionID: String, requestID: String? = nil) -> Set<String> {
        let aliases = pendingClarificationAliasesBySessionID[sessionID] ?? [sessionID]
        if let requestID,
            !aliases.compactMap({ pendingClarificationsBySessionID[$0]?.requestID }).contains(requestID)
        {
            return []
        }
        for alias in aliases {
            if requestID == nil || pendingClarificationsBySessionID[alias]?.requestID == requestID {
                pendingClarificationsBySessionID.removeValue(forKey: alias)
                pendingClarificationAliasesBySessionID.removeValue(forKey: alias)
            }
        }
        return aliases
    }

    func attentionTarget(sessionID: String, requestID: String?, params: [String: Any]) -> AttentionRequest? {
        guard let requestID, !requestID.isEmpty else { return nil }
        return AttentionRequest(
            sessionID: sessionID, profileID: attentionProfile(sessionID: sessionID, params: params),
            requestID: requestID,
            executionGeneration: HermesNativePromptRecovery.generation(
                in: params["payload"] as? [String: Any] ?? params))
    }

    func attentionProfile(sessionID: String, params: [String: Any]) -> String? {
        let payload = params["payload"] as? [String: Any] ?? [:]
        let reported =
            (params["profile"] as? String) ?? (payload["profile"] as? String)
            ?? (params["profile_id"] as? String) ?? (payload["profile_id"] as? String)
        // Native gateways multiplex profiles. A matching session ID alone
        // does not make an event belong to the currently displayed profile.
        if let reported { return reported }
        let profiles = sessionProfiles(sessionID)
        guard profiles.count <= 1 else { return nil }
        if let known = quickSessionOwners[sessionID]?.profileID { return known }
        if promptSessionIDs.contains(sessionID), let current = sessionProfileID ?? profileScopeID { return current }
        return profiles.first
    }

    private func sessionProfileIsAmbiguous(_ sessionID: String) -> Bool {
        sessionProfiles(sessionID).count > 1
    }

    func sessionProfiles(_ sessionID: String) -> Set<String> {
        let scanned: [HermesSession]
        switch allBotSessionsState {
        case .ready(let rows), .stale(let rows, _): scanned = rows
        case .loading, .empty, .unavailable, .failed: scanned = []
        }
        var profiles = Set<String>()
        let fallback = profileScopeID ?? "default"
        recentInventory.addProfiles(for: sessionID, rows: sessions, fallback: fallback, to: &profiles)
        pinnedInventory.addProfiles(for: sessionID, rows: pinnedSessions, fallback: fallback, to: &profiles)
        allBotInventory.addProfiles(for: sessionID, rows: scanned, fallback: fallback, to: &profiles)
        if let owner = quickSessionOwners[sessionID]?.profileID { profiles.insert(owner) }
        for key in allBotPendingActivity.keys where key.resourceID == sessionID {
            if let profile = key.profileID { profiles.insert(profile) }
        }
        for key in (allBotScanActivity ?? [:]).keys where key.resourceID == sessionID {
            if let profile = key.profileID { profiles.insert(profile) }
        }
        return profiles
    }

    static func pendingClarification(from params: [String: Any]) -> PendingClarification {
        let question =
            nestedClarificationString(keys: ["question", "prompt", "query"], in: params)
            ?? nestedClarificationString(keys: ["message", "description", "text", "detail"], in: params)
            ?? "Herm needs more information."
        let choices = nestedClarificationStrings(keys: ["choices", "options", "suggested_responses"], in: params)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let payload = params["payload"] as? [String: Any] ?? params
        return PendingClarification(
            question: question,
            choices: choices,
            requestID: nestedClarificationString(keys: ["request_id"], in: params),
            multiSelect: payload["multi_select"] as? Bool == true && !choices.isEmpty,
            batch: ClarifyQuestion.batch(from: payload),
            lockedAnswers: payload["answers"] as? [String: String] ?? [:]
        )
    }

    func showClarification(_ clarification: PendingClarification?) {
        activeClarification = clarification
        let current = clarification?.current
        clarificationQuestion = current?.question ?? clarification?.question
        // A batch question without its own choices falls back to the request's.
        clarificationChoices =
            current.map { $0.choices.isEmpty ? clarification?.choices ?? [] : $0.choices } ?? clarification?.choices
            ?? []
        clarificationMultiSelect =
            clarificationChoices.isEmpty ? false : current?.multiSelect ?? clarification?.multiSelect ?? false
        clarificationRequestID = clarification?.requestID
        if let clarification, let current, clarification.batch.count > 1,
            let index = clarification.batch.firstIndex(of: current)
        {
            clarificationProgress = "Question \(index + 1) of \(clarification.batch.count)"
        } else {
            clarificationProgress = nil
        }
    }

    func isClarificationResolved(_ requestID: String) -> Bool {
        resolvedClarificationRequestIDs.contains(HermesNativePromptRecovery.canonicalID(requestID))
    }

    func markClarificationResolved(_ requestID: String) {
        let requestID = HermesNativePromptRecovery.canonicalID(requestID)
        guard resolvedClarificationRequestIDs.insert(requestID).inserted else { return }
        resolvedClarificationRequestIDOrder.append(requestID)
        if resolvedClarificationRequestIDOrder.count > 256 {
            let expiredID = resolvedClarificationRequestIDOrder.removeFirst()
            resolvedClarificationRequestIDs.remove(expiredID)
        }
    }

    private func markVisibleSessionSeen(_ sessionID: String) {
        guard isPopoverVisible else { return }
        let rowID = rowSessionID(sessionID)
        let profileID = sessions.first { $0.id == rowID }?.profileID ?? sessionProfileID ?? profileScopeID
        sidebarSessionSeenStore.markSeen(profileID: profileID, sessionID: rowID)
    }

    func publishPendingAttachedEvents() {
        guard storedTranscriptAttach == .publishing else { return }
        // These frames already passed gateway deduplication and shared routing.
        let events = pendingAttachedEvents
        pendingAttachedEvents.removeAll()
        storedTranscriptAttach = nil
        for (type, params) in events {
            let payload = params["payload"] as? [String: Any] ?? [:]
            let owner = (params["session_id"] as? String) ?? (payload["session_id"] as? String)
            if let owner, owner == sessionID, Self.isUnreadUpdateEvent(type) {
                updateSessionActivity(sessionID: owner, unread: false)
                markVisibleSessionSeen(owner)
            }
            captureObservedKanbanTaskIDs(type: type, params: params)
            let receipt = (params["persisted_turn"] ?? payload["persisted_turn"]) as? [String: Any]
            let storedReplyID = receipt.flatMap { receipt -> UUID? in
                guard receipt["complete"] as? Bool == true,
                    let rowID = TranscriptHistoryPaging.rowID(receipt, key: "final_assistant_row_id")
                else { return nil }
                return transcriptMessageIDsByRowID[rowID]
            }
            if type == "message.complete", let storedReplyID, let rows = receipt?["row_ids"] as? [Int] {
                let payloadReusesReply =
                    payload["response_reused"] as? Bool == true || payload["response_previewed"] as? Bool == true
                reconcileReplayedInterims(rows: rows, finalID: storedReplyID, reusesFinal: payloadReusesReply)
            }
            handleEvent(type, params: params, storedReplyID: storedReplyID)
            if let owner { settleStoppedTurnTail(type, eventSessionID: owner) }
        }
    }

    private func reconcileReplayedInterims(rows: [Int], finalID: UUID, reusesFinal: Bool) {
        guard !turnInterimMessageIDs.isEmpty else { return }
        // Only a complete receipt can prove these saved replies belong to
        // this turn. Never deduplicate against similarly worded older replies.
        let savedIDs = Set(rows.compactMap { transcriptMessageIDsByRowID[$0] })
        var savedBodies: [String: Int] = [:]
        for message in messages
        where (reusesFinal || message.id != finalID) && savedIDs.contains(message.id) && message.role == .hermes
            && message.systemEvent == nil && message.kanbanNotice == nil
        {
            savedBodies[message.text.trimmingCharacters(in: .whitespacesAndNewlines), default: 0] += 1
        }
        var missing: [ChatMessage] = []
        var reconciled = messages.filter { message in
            guard message.id != finalID, turnInterimMessageIDs.contains(message.id), !savedIDs.contains(message.id)
            else { return true }
            let body = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let copies = savedBodies[body], copies > 0 {
                savedBodies[body] = copies - 1
            } else {
                if turnClarificationRows[body] == message.id { return true }
                missing.append(message)
            }
            return false
        }
        guard reconciled.count != messages.count, let index = reconciled.firstIndex(where: { $0.id == finalID })
        else { return }
        reconciled.insert(contentsOf: missing, at: index)
        messages = reconciled
    }

    func handleEvent(_ type: String, params: [String: Any], storedReplyID: UUID? = nil) {
        guard storedTranscriptAttach != .awaitingOwnership else { return }
        let rawPayload = params["payload"] as? [String: Any] ?? [:]
        let envelopeSessionID = params["session_id"] as? String
        let payloadSessionID = rawPayload["session_id"] as? String
        let eventSessionID = envelopeSessionID ?? payloadSessionID
        let isPrompt = Self.isConversationPromptEvent(type)
        let eventOwner = isPrompt ? currentPromptOwner(of: .init(type: type, params: params)) : sessionID
        if storedTranscriptAttach == .publishing {
            let reportedProfile = (params["profile"] as? String) ?? (rawPayload["profile"] as? String)
            if let eventOwner,
                isPrompt || (reportedProfile.map { Self.normalizedProfileID($0) == sessionProfileID } ?? true),
                Self.eventBelongsToSession(
                    type: type, envelopeSessionID: envelopeSessionID, eventSessionID: eventSessionID,
                    payload: rawPayload, currentSessionID: eventOwner, agents: sessionAgents + activeSubagents)
            {
                pendingAttachedEvents.append((type, params))
            }
            return
        }
        if type == "message.reaction" {
            applyMessageReaction(payload: rawPayload, owner: eventSessionID)
            return
        }
        // Hermes uses one gateway stream for every session. Once a session is
        // selected, reject events that do not prove ownership by that session
        // before projecting activities, tool calls, or conversation state. The
        // previous code projected first and filtered later, which let a known
        // agent (or an event with a missing session ID) mutate the current
        // session before the later guard ran.
        guard let currentSessionID = sessionID, let eventOwner,
            Self.eventBelongsToSession(
                type: type,
                envelopeSessionID: envelopeSessionID,
                eventSessionID: eventSessionID,
                payload: rawPayload,
                currentSessionID: eventOwner,
                agents: sessionAgents + activeSubagents
            )
        else {
            if !Self.isHighFrequencyEvent(type) {
                DebugLog.write("model: ignoring event \(type) without current-session ownership")
            }
            return
        }
        // Hermes orders a stopped turn's terminal frame before the next turn's
        // `message.start`, so everything turn-shaped in between is its tail.
        if type == "message.start" {
            isDiscardingStoppedTurn = false
        } else if isDiscardingStoppedTurn, Self.isStoppedTurnTailEvent(type) {
            if type == "message.complete" || type == "error" { isDiscardingStoppedTurn = false }
            return
        }
        @MainActor func targetsInspectorOwner() -> Bool {
            let profile = Self.normalizedProfileID(sessionProfileID ?? profileScopeID) ?? "default"
            return eventSessionID == currentSessionID
                && [params["profile"], rawPayload["profile"]].compactMap { $0 as? String }.allSatisfy {
                    (Self.normalizedProfileID($0) ?? "default") == profile
                }
        }
        let activityProjection =
            Self.isHighFrequencyEvent(type)
            ? nil
            : Self.agentActivityProjection(
                type: type,
                params: params,
                currentSessionID: sessionID,
                agents: sessionAgents + activeSubagents
            )
        if let activityProjection {
            recordAgentActivity(activityProjection.kind, params: params, payload: activityProjection.payload)
            mergeAgentEvent(activityProjection.kind, payload: activityProjection.payload)
            if Self.isDelegationLifecycleEvent(activityProjection.kind) { refreshDelegationStatus() }
            cacheCurrentAgentState()
            if activityProjection.consumesParentEvent { return }
        }
        let payload = activityProjection?.payload ?? rawPayload
        let isRelevantSubagentEvent = activityProjection != nil && type.hasPrefix("subagent.")
        if let eventSessionID,
            !eventSessionID.isEmpty,
            let sessionID, sessionID != eventSessionID,
            !isRelevantSubagentEvent, !isPrompt
        {
            if !Self.isHighFrequencyEvent(type) {
                DebugLog.write("model: ignoring event \(type) for other session \(eventSessionID)")
            }
            return
        }
        if !Self.isHighFrequencyEvent(type) { DebugLog.write("model: handling event \(type)") }
        if type == "message.start" {
            recentEvents.removeAll()
        }
        if !Self.isHighFrequencyEvent(type) {
            // Connection cards can carry one-time browser links and credential field defaults.
            var diagnostic = params
            if type.hasPrefix("connection.") { diagnostic.removeValue(forKey: "payload") }
            recordEvent(type, params: diagnostic)
        }
        // A turn that started before this session was attached (app relaunch,
        // reopening a busy session) never delivers its `message.start`. Its
        // first mid-turn event opens the live row so the transcript, status and
        // activity follow it like any other turn.
        if streamingMessageID == nil, Self.isMidTurnEvent(type) {
            activeToolCalls = []
            beginStreamingMessage(continuingTurn: status == .needsClarification)
            conversationActivityPhase = .responding
            isSending = true
            if status == .idle { status = .working }
        }
        switch type {
        case "session.replay_gap":
            if targetsInspectorOwner() { conversationReplayNeedsRefresh = true }
        case "session.control.update":
            applySessionControlEvent(payload, sessionID: currentSessionID)
        case "session.info":
            applyEffortSessionInfo(params, payload: payload, owner: eventSessionID)
            if let queue = HermesConversationQueue(snapshot: payload) {
                conversationQueue = queue
                if payload["running"] as? Bool == true, streamingMessageID == nil,
                    status == .idle || status == .working,
                    !isDiscardingStoppedTurn, queue.lostTurn == nil
                {
                    currentTurnRuntimeID = currentSessionID
                    currentTurnExecutionGeneration = payload["execution_generation"] as? Int
                    adoptRunningTurn(inflight: nil, activity: [])
                }
            }
        case "session.usage":
            guard let id = sessionID, let usage = payload["usage"] as? [String: Any] else { break }
            applyContextUsage(usage, sessionID: id)
        case "status.update":
            switch payload["kind"] as? String {
            case "compacting", "compressing":
                // Hermes re-tags any lifecycle line mentioning "compact"/"compress" as
                // `compacting`, including the stored compression-feasibility warning it
                // replays on a session's first turn. Only real progress lines count.
                let text = payload["text"] as? String ?? ""
                let isProgress = [
                    "Compacting context", "Preflight compression", "Pre-API compression", "— compacting ~",
                ].contains { text.contains($0) }
                let isManual = payload["kind"] as? String == "compressing"
                guard isManual || isProgress else { break }
                recordCompactionProgress(text, isManual: isManual)
                recordTurnCompaction(isComplete: false)
                compactingSessionID = sessionID
            case "compacted", "ready":
                if compactingSessionID != nil {
                    recordTurnCompaction(isComplete: true)
                    if let id = compactingSessionID, compaction.last?.sessionID == id {
                        observeContext(id, tokens: compaction.last?.beforeTokens ?? 0, compacted: true)
                        compaction.last?.completedAt = Date()
                    }
                }
                compactingSessionID = nil
                refreshSessionTokenUsage()
            case "process":
                let text = payload["text"] as? String ?? ""
                completeBotDispatch(from: text)
                if let notices = Self.kanbanNotices(from: text) {
                    for notice in notices {
                        appendBelowLiveTurn(
                            ChatMessage(
                                role: .hermes, text: notice.body,
                                botProfileID: notice.profileID, botDisplayName: notice.displayName,
                                kanbanNotice: KanbanNotice(text: notice.body)))
                    }
                } else {
                    appendSystemEvent(.liveStatus(kind: "process"), text: text)
                }
            // Heartbeat pings fire every interval and carry no content.
            case "heartbeat", nil: break
            case let kind?:
                appendSystemEvent(.liveStatus(kind: kind), text: payload["text"] as? String ?? "")
            }
        case "notice":
            appendSystemEvent(SystemEvent(label: "Notice"), text: payload["message"] as? String ?? "")
        case "preview.open":
            guard params["herm_trace_replayed"] as? Bool != true, targetsInspectorOwner(),
                payloadSessionID == nil || payloadSessionID == currentSessionID
            else { break }
            presentAgentPreview(payload["url"] as? String, inHerm: AgentBrowser.opensInHerm())
        case "pane.reveal":
            // Hermes' focus_pane tool. Chat and sessions are already in view.
            guard params["herm_trace_replayed"] as? Bool != true, targetsInspectorOwner(),
                let section = SessionInspector.Section(agentTab: payload["pane"] as? String ?? "")
            else { break }
            revealInspector(section, agentRequest: true)
        case "notification.show":
            let level = payload["level"] as? String
            let event = SystemEvent(
                label: SystemEvent.humanized((payload["kind"] as? String) ?? level ?? "notification"),
                tone: level == "warning" || level == "error" ? .attention : .inactive)
            appendSystemEvent(event, text: payload["text"] as? String ?? "", key: payload["key"] as? String)
        case "notification.clear":
            if let key = payload["key"] as? String { removeSystemEvent(key: key) }
        case "plugin.card":
            // Sent after its row is stored, so the stored row is the only copy shown.
            syncStoredSystemRows()
        case "review.summary":
            appendSystemEvent(SystemEvent(label: "Turn review"), text: payload["text"] as? String ?? "")
        case "browser.progress":
            let level = payload["level"] as? String
            appendSystemEvent(
                SystemEvent(label: "Browser", tone: level == "warn" || level == "error" ? .attention : .inactive),
                text: payload["message"] as? String ?? "", key: "browser.progress")
        case "message.interim":
            flushVoiceNarration()
            completeLiveReasoning()
            if let text = payload["text"] as? String,
                !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            {
                let alreadyStreamed = payload["already_streamed"] as? Bool == true
                if turnClarificationRows[text.trimmingCharacters(in: .whitespacesAndNewlines)] != nil {
                    discardStreamedClarificationEcho()
                    break
                }
                let buffered = streamingMessageBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if let id = streamingMessageID, streamingMessageSessionID == sessionID,
                    alreadyStreamed || text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(buffered)
                {
                    // The event seals the live segment. It is not a second copy of its text.
                    streamingMessageBuffer = text
                    turnInterimMessageIDs.insert(id)
                    splitLiveTurn()
                } else if !alreadyStreamed {
                    let message = ChatMessage(role: .hermes, text: text)
                    appendBelowLiveTurn(message)
                    turnInterimMessageIDs.insert(message.id)
                }
            }
        case "background.complete", "btw.complete":
            let taskID = (payload["task_id"] as? String) ?? ""
            if slashSideTaskIDs.remove(taskID) != nil, let text = payload["text"] as? String {
                messages.append(ChatMessage(role: .hermes, text: text))
            }
            guard !taskID.isEmpty,
                let index = backgroundTasks.firstIndex(where: { $0.id == taskID })
            else { break }
            let wasCompleted = backgroundTasks[index].status == .completed
            backgroundTasks[index].status = .completed
            backgroundTasks[index].output = payload["text"] as? String
            backgroundTasks[index].completedAt = .now
            if !wasCompleted { announceVoiceBackgroundCompletion(backgroundTasks[index]) }
        case "voice.transcript":
            guard voiceState.isNativeConversationActive, !isVoiceMicMuted else { return }
            let transcript = voiceRequest(from: payload["text"] as? String ?? "")
            if (payload["stop_phrase"] as? Bool) == true
                || (!isVoicePromptActive && VoicePrompts.endsVoice(transcript))
            {
                stopVoiceConversation()
                return
            }
            // A recorder tail cannot release a turn or cut off its speech.
            // A real barge-in first transfers ownership via voice.interrupted.
            guard !isSending, !nativeVoiceCapture.isAwaitingPlaybackDrain, voiceState != .paused else { return }
            nativeVoiceCapture.receivedTranscript(hasText: !transcript.isEmpty)
            if (payload["no_speech_limit"] as? Bool) == true {
                // Hermes gave up after consecutive silent captures. Re-arming
                // here looped forever (beeping) with a deaf or idle microphone.
                voiceState = .paused
                return
            }
            guard !transcript.isEmpty else {
                voiceState = .listening
                armNativeVoiceCapture()
                return
            }
            voiceTelemetry.receivedTranscript()
            // Hermes' recorder transcribed it; Herm's own commands still apply.
            if !isVoicePromptActive, consumesVoicePreviewCommand(transcript) {
                if voiceState != .speaking {
                    voiceState = .listening
                    armNativeVoiceCapture()
                }
                return
            }
            submitNativeVoiceTranscript(transcript)
        case "voice.status":
            guard voiceState.isNativeConversationActive else { return }
            // The gateway's response boundary precedes the end of streamed
            // TTS. Ignore recorder status during that drain window: only the
            // playback-drain owner may reopen the ordinary capture path.
            guard !nativeVoiceCapture.isAwaitingPlaybackDrain, voiceState != .paused else { return }
            guard !isSending || isVoicePromptActive else { return }
            let state = payload["state"] as? String
            switch state {
            case "recording", "listening":
                voiceState = .listening
            case "transcribing":
                voiceState = .transcribing
            case "idle":
                voiceState = .listening
                if nativeVoiceCapture.receivedIdle() {
                    armNativeVoiceCapture()
                }
            default:
                voiceState = .thinking
            }
        case "voice.interrupted":
            voiceReplySilenced = false
            guard voiceState == .thinking || voiceState == .speaking else { return }
            stopVoicePlayback()
            status = .idle
            isSending = false
            voiceTelemetry.markInterrupted()
            let interruptionGeneration = nativeVoiceCapture.beginInterruption()
            voiceState = .interrupted
            recoverNativeVoiceCaptureIfInterruptedTranscriptIsMissing(generation: interruptionGeneration)
        case "message.start":
            if eventSessionID == currentSessionID, params["herm_trace_replayed"] as? Bool != true {
                desktopInteractions.connection = nil
                desktopInteractions.card = nil
            }
            observeQueuedSendStart(
                admissionID: (params["admission_id"] as? String) ?? (payload["admission_id"] as? String))
            // A replayed start cannot resume a turn waiting for the user to answer.
            guard status != .needsClarification else { return }
            status = .working
            isSending = true
            if voiceState.isNativeConversationActive, !isVoicePromptActive, !voiceReplySilenced,
                streamingMessageID == nil
            {
                stopVoicePlayback()
                nativeVoiceCapture.receivedTranscript(hasText: true)
                voiceState = .thinking
            }
            let model = (payload["model"] as? String) ?? (payload["model_name"] as? String)
            if let model {
                currentModelName = model
            }
            // Hermes may send `message.start` after its first resumed delta, or
            // repeat it while reconnecting. Until `message.complete` closes the
            // active stream, it belongs to the already-reserved assistant row.
            if streamingMessageID != nil {
                isAwaitingClarificationResume = false
            } else {
                beginStreamingMessage()
            }
            conversationActivityPhase = .responding
            streamingMessageIsVisionNotice = false
            reasoningState = nil
            reasoningFlushTask?.cancel()
            reasoningFlushTask = nil
            streamingReasoningBuffer = ""
            isShowingReasoning = false
            activeToolCalls = []
        case "message.delta":
            guard streamingMessageID != nil else { return }
            guard let delta = (payload["delta"] as? String) ?? (payload["text"] as? String) else {
                if payload["text"] is NSNull || payload["delta"] is NSNull {
                    discardStreamedClarificationEcho()
                }
                return
            }
            isAwaitingClarificationResume = false
            completeLiveReasoning()
            if streamingMessageIsVisionNotice { return }
            // Only the first delta changes the telemetry; mutating the @Published
            // struct on every delta redrew every DockModel observer at the token rate.
            if voiceState.isNativeConversationActive, voiceTelemetry.firstResponseAt == nil {
                voiceTelemetry.receivedResponse()
            }
            let heldVoiceText =
                voiceState.isNativeConversationActive && isHoldingClarificationEcho
                ? streamingMessageBuffer : ""
            streamingMessageBuffer.append(delta)
            streamingMessagePendingPresentationDelta.append(delta)
            guard !isHoldingClarificationEcho else { return }
            scheduleStreamingMessageFlush()
            streamVoiceReply(heldVoiceText + delta)
        case "message.complete":
            defer { voiceReplySilenced = false }
            isAwaitingClarificationResume = false
            let completionError = Self.messageCompletionError(from: payload)
            let completedText = Self.completedMessageText(from: payload)
            discardStreamedClarificationEcho()
            let clarificationReplyID =
                payload["response_transformed"] as? Bool == true
                ? nil : completedText.flatMap { turnClarificationRows[$0] }
            let reusedReplyID =
                storedReplyID == nil
                ? clarificationReplyID ?? reusedInterimReply(in: payload, text: completedText) : nil
            if storedReplyID != nil {
                discardStreamingMessage()
            } else if let completedText, !completedText.isEmpty, reusedReplyID == nil, completionError == nil {
                if streamingMessageID == nil {
                    beginStreamingMessage()
                }
                applyFinalReplyText(completedText, transformed: payload["response_transformed"] as? Bool == true)
            } else if let completedText, reusedReplyID != nil,
                streamingMessageBuffer.trimmingCharacters(in: .whitespacesAndNewlines) == completedText
            {
                // Keep the activity but do not turn a repeated delta into a duplicate reply.
                streamingMessageBuffer = ""
            }
            let voiceResponseText = turnCommittedText + streamingMessageBuffer
            var turnTokens: Int?
            compactingSessionID = nil
            if let id = sessionID, let usageDict = payload["usage"] as? [String: Any] {
                applyContextUsage(usageDict, sessionID: id)
            }
            if let id = sessionID, let usage = sessionTokenUsage, usage.sessionID == id {
                if let usageDict = payload["usage"] as? [String: Any],
                    case let total = ControlCenterModel.parseSessionUsage(usageDict).totalTokens, total > 0
                {
                    if total > usage.total { turnTokens = total - usage.total }
                    updateSessionTokenUsage(sessionID: id, total: total)
                } else {
                    let streamed = streamingMessageBuffer.utf8.count + streamingReasoningBuffer.utf8.count
                    updateSessionTokenUsage(
                        sessionID: id, total: usage.total + Self.estimatedTokens(utf8Count: streamed))
                }
            }
            refreshSessionTokenUsage()
            let wasInterrupting = interruptState == .requesting
            interruptState = .idle
            if wasInterrupting { releaseStoppedTurnPrompts() }
            let completionReply: ChatMessage?
            if let error = completionError {
                discardStreamingMessage()
                let text = Self.safeUserDiagnostic(error)
                appendTerminalErrorMessage(text)
                completionReply = messages.last(where: { $0.role == .hermes })
                updateInFlightBotActivity(for: eventSessionID, state: .failed, result: text)
                notify(
                    title: "Hermes could not complete the request", body: text,
                    identifier: "failure:\(sessionID ?? "hermes")")
            } else {
                let completedReplyID = storedReplyID ?? reusedReplyID ?? streamingMessageID
                if let reusedReplyID {
                    if streamingMessageBuffer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                        streamingTurnActivity.isEmpty
                    {
                        discardStreamingMessage()
                    } else {
                        commitStreamingMessage()
                    }
                    if let turnTokens, let index = messages.lastIndex(where: { $0.id == reusedReplyID }) {
                        editChatMessage(at: index) { $0.tokenCount = turnTokens }
                    }
                } else {
                    commitStreamingMessage(tokenCount: turnTokens)
                }
                completionReply =
                    completedReplyID.flatMap { id in messages.last { $0.id == id } }
                    ?? messages.last { $0.role == .hermes }
                if voiceState.isNativeConversationActive, !wasInterrupting, !skipNextVoicePlaybackDrain,
                    GenerativeUIIntegration.isEnabled, !isVoicePreviewDismissed
                {
                    let reply = completionReply.flatMap { $0.isError ? nil : $0 }
                    let text = reply?.text ?? voiceResponseText
                    if let visual = VoicePassiveVisual.tablePreview(text) {
                        // Keep attachments alongside the projected Markdown table.
                        voiceStage.localVisual = ChatMessage(
                            role: .hermes, text: visual + "\n\n" + text, activity: reply?.activity ?? [])
                    }
                }
                applyMessagePinReceipt(
                    payload["persisted_turn"] as? [String: Any],
                    assistantMessageID: completedReplyID ?? messages.last?.id)
                // A canonical completion carries the admission needed to read an exact turn receipt.
                if payload["status"] as? String == "complete", let admissionID = payload["admission_id"] as? String,
                    !admissionID.isEmpty, let completedReplyID
                {
                    let generation = sessionResumeGeneration
                    Task { [weak self] in
                        await self?.loadCompletedReplyRoute(
                            sessionID: currentSessionID, admissionID: admissionID, generation: generation,
                            messageID: completedReplyID)
                    }
                }
                let deliveryOwner = composerDraftKey
                let deliveryGeneration = sessionResumeGeneration
                if pendingSessionSends.contains(where: { $0.owner == deliveryOwner && $0.phase == .acknowledged }) {
                    Task { await checkDeliveryStatus(owner: deliveryOwner, generation: deliveryGeneration) }
                }
                Task { await refreshMessagePins() }
                updateInFlightBotActivity(
                    for: eventSessionID, state: wasInterrupting ? .canceled : .completed, result: completionReply?.text)
                if !wasInterrupting, let eventSessionID, let reply = completedText ?? completionReply?.text {
                    nameSessionAfterReply(eventSessionID, reply: reply)
                }
            }
            if wasInterrupting {
                updateInFlightBotActivity(for: eventSessionID, state: .canceled)
            }
            endLocalTurn(eventSessionID: eventSessionID)
            if allowsCompletionBanner {
                let response =
                    completionReply.map(GenerativeUIIntegration.readableText)
                    ?? "Herm completed the active request."
                notify(title: "Herm completed work", body: response, identifier: "completed:\(sessionID ?? "hermes")")
            }
            if voiceState.isNativeConversationActive, completionError != nil, !wasInterrupting {
                stopVoicePlayback()
                skipNextVoicePlaybackDrain = false
                nativeVoiceCapture.reset()
                voiceState = .paused
            } else if voiceState.isNativeConversationActive, skipNextVoicePlaybackDrain || !voiceRepliesEnabled {
                skipNextVoicePlaybackDrain = false
                voiceTelemetry.completedResponse()
                resumeVoiceListening(force: true)
            } else if voiceState.isNativeConversationActive, voiceState != .preparing, voiceState != .paused {
                voiceTelemetry.completedResponse()
                if voiceReplySilenced {
                    // Keep an explicit preview readout playing or finish hearing the cut-in.
                    if voiceState == .thinking { resumeVoiceListening(force: true) }
                } else {
                    finishStreamedVoiceReply(voiceResponseText)
                }
            }
            if let sessionStorageID {
                cacheAgentState(for: sessionStorageID)
            }
            // A stopped turn keeps its queue; Enter on an empty composer sends it.
            if !wasInterrupting || sendQueuedPromptAfterInterrupt {
                let resumePausedQueue = sendQueuedPromptAfterInterrupt
                if !isRedirectInFlight { sendQueuedPromptAfterInterrupt = false }
                drainQueuedPromptIfIdle(resumePausedQueue: resumePausedQueue)
            }
        case "approval.request":
            // The queued frame may outlive the request if Hermes cancelled it while history was loading.
            guard let owner = eventSessionID, let approval = pendingApprovalsBySessionID[owner]?.presentation
            else { break }
            setInFlightBotActivityWaiting(for: eventSessionID)
            let isPresentingApproval = approvalText == nil
            approvalTitle = approval.title
            approvalText = approval.detail
            approvalDetails = approval
            status = .needsApproval
            if isPresentingApproval || approval.requestID != nil {
                notify(
                    title: approval.title, body: approval.detail, identifier: "approval:\(sessionID ?? "hermes")",
                    approvalRequestID: approval.requestID)
            }
        case "clarification.request", "clarify.request":
            // Hermes adapters have emitted clarification fields both inside
            // `payload` and alongside it in the event params. Prefer the
            // payload, but retain the top-level fields so the actual question
            // is not replaced by the generic fallback text.
            let received = Self.pendingClarification(from: params)
            let retained = eventSessionID.flatMap { pendingClarificationsBySessionID[$0] }
            let clarification = retained?.requestID == received.requestID ? retained ?? received : received
            let question = clarification.question
            let requestID = clarification.requestID
            if let requestID, isClarificationResolved(requestID) {
                break
            }
            if let requestID, !requestID.isEmpty,
                !presentedClarificationRequestIDs.insert(requestID).inserted
            {
                // The gateway may replay a request after an answer has been
                // submitted. Its request ID already owns the transcript row.
                break
            }
            presentClarificationQuestion(clarification.transcriptText)
            showClarification(clarification)
            clarificationResponseError = nil
            setInFlightBotActivityWaiting(for: eventSessionID, requestID: requestID)
            isSending = false
            status = .needsClarification
            conversationActivityPhase = .idle
            notify(
                title: "Herm needs clarification", body: question,
                identifier: "clarification:\(sessionID ?? "hermes")",
                replyRequestID: clarification.batch.count > 1 || clarification.multiSelect ? nil : requestID)
        case "connection.request", "connection.update":
            guard let eventSessionID, eventSessionID == currentSessionID,
                type == "connection.update" || !isDiscardingStoppedTurn
            else { break }
            if type == "connection.update" {
                guard let owner = payload["owner"] as? [String: Any],
                    owner["type"] as? String == "session", owner["session_id"] as? String == eventSessionID
                else { break }
            }
            if let operation = HermesConnectionOperation.parse(
                payload, sessionID: eventSessionID, previous: desktopInteractions.connection,
                isUpdate: type == "connection.update")
            {
                desktopInteractions.connection = operation
            }
        case "desktop.card.request":
            guard eventSessionID == currentSessionID, !isDiscardingStoppedTurn else { break }
            if let request = HermesDesktopCardRequest.parse(payload) { desktopInteractions.card = request }
        case "desktop.card.expire":
            if payload["request_id"] as? String == desktopInteractions.card?.id { desktopInteractions.card = nil }
        case "prompt.request":
            guard let prompt = ValuePrompt.from(payload: payload) else { break }
            valuePrompt = prompt
            valuePromptError = nil
            notify(
                title: prompt.title, body: "Herm is waiting for your input.",
                identifier: "prompt:\(sessionID ?? "hermes")")
        case "prompt.expire":
            if payload["request_id"] as? String == valuePrompt?.requestID { valuePrompt = nil }
        case "clarify.settled":
            guard let id = payload["request_id"] as? String, id == clarificationRequestID,
                let generation = HermesNativePromptRecovery.generation(in: payload),
                activeClarification?.responseTarget?.executionGeneration == generation
            else { return }
            // The submitting card is cleared by its acknowledgement. An answer
            // from another viewer also closes the card, without an expiry error.
            if !isRespondingToClarification {
                showClarification(nil)
                clarificationResponseError = nil
                if status == .needsClarification {
                    resumeClarifiedTurn()
                }
            }
        case "clarify.expire", "clarification.expire":
            let expiredRequestID = Self.nestedClarificationString(keys: ["request_id"], in: params)
            guard expiredRequestID == nil || expiredRequestID == clarificationRequestID else { return }
            showClarification(nil)
            clarificationResponseError = "This question expired before Hermes received an answer."
            if let expiredRequestID {
                updateInFlightBotActivity(
                    for: expiredRequestID,
                    state: .canceled,
                    result: clarificationResponseError
                )
            } else {
                updateInFlightBotActivity(
                    for: eventSessionID,
                    state: .canceled,
                    result: clarificationResponseError
                )
            }
            isSending = false
            status = .idle
            conversationActivityPhase = .idle
            drainQueuedPromptIfIdle()
        case "error":
            if compactingSessionID == sessionID { compactingSessionID = nil }
            commitStreamingMessage()
            // A turn stopped before its agent was ready ends with `error`, not
            // `message.complete`; that is the user's Stop, not a failure.
            let wasInterrupting = interruptState == .requesting
            interruptState = .idle
            if wasInterrupting { releaseStoppedTurnPrompts() }
            let raw = (payload["message"] as? String) ?? "Hermes reported an error."
            let text =
                Self.isVisionUnsupportedError(raw)
                ? Self.visionUnsupportedNotice
                : Self.safeUserDiagnostic(raw)
            if !wasInterrupting { appendTerminalErrorMessage(text) }
            status = .idle
            conversationActivityPhase = .idle
            streamingMessageID = nil
            streamingMessageSessionID = nil
            isSending = false
            if voiceState.isNativeConversationActive {
                stopVoicePlayback()
                skipNextVoicePlaybackDrain = false
                voiceReplySilenced = false
                nativeVoiceCapture.reset()
                voiceState = wasInterrupting ? .listening : .paused
            }
            if wasInterrupting {
                updateInFlightBotActivity(for: eventSessionID, state: .canceled)
            } else {
                notify(title: "Hermes encountered an error", body: text, identifier: "failure:\(sessionID ?? "hermes")")
                updateInFlightBotActivity(for: eventSessionID, state: .failed, result: text)
            }
            // A stopped turn keeps its queue unless Send now asked for it.
            if !wasInterrupting || sendQueuedPromptAfterInterrupt {
                let resumePausedQueue = sendQueuedPromptAfterInterrupt
                sendQueuedPromptAfterInterrupt = false
                drainQueuedPromptIfIdle(resumePausedQueue: resumePausedQueue)
            }
            if voiceState == .listening { armNativeVoiceCapture() }

        case "reasoning.start", "thinking":
            conversationActivityPhase = .thinking
            closeTurnThinking()
            reasoningState = ReasoningState(text: "", isComplete: false)
            isShowingReasoning = false
        case "reasoning.delta", "reasoning.available", "moa.reference", "moa.progress", "moa.phase":
            // Hermes never sends `reasoning.start`: the first delta opens the
            // block and the next tool call or reply text closes it.
            // `thinking.delta` is Hermes' wait/spinner notice, not reasoning.
            // MoA advisor output and fan-out progress share the block, as in Hermes Desktop.
            let delta =
                type.hasPrefix("moa.")
                ? Self.moaReasoningLine(type: type, payload: payload) ?? ""
                : (payload["delta"] as? String) ?? (payload["text"] as? String) ?? ""
            guard !delta.isEmpty else { return }
            if reasoningState?.isComplete != false {
                closeTurnThinking()
                streamingReasoningBuffer = ""
                reasoningState = ReasoningState(text: "", isComplete: false)
            } else if type == "reasoning.available", !streamingReasoningBuffer.isEmpty {
                // The end-of-call preview repeats reasoning already streamed.
                return
            }
            // Reasoning deltas arrive faster than any UI needs: publishing
            // reasoningState per delta re-rendered the whole popover at the
            // delta rate. Coalesce at the same cadence as message streaming.
            streamingReasoningBuffer += delta
            scheduleReasoningFlush()
            conversationActivityPhase = .thinking
        case "reasoning.complete", "thinking.stop", "thinking.complete":
            completeLiveReasoning()

        case "tool.call", "tool.start", "tool.use", "tool_use":
            flushVoiceNarration()
            completeLiveReasoning()
            let name =
                (payload["name"] as? String) ?? (payload["tool"] as? String) ?? (payload["tool_name"] as? String)
                ?? "unknown"
            let childSessionID =
                (payload["child_session_id"] as? String)
                ?? (params["child_session_id"] as? String)
            let eventAgentID = Self.agentID(
                explicitAgentID: (payload["subagent_id"] as? String)
                    ?? (params["subagent_id"] as? String)
                        ?? (payload["agent_id"] as? String)
                            ?? (params["agent_id"] as? String),
                eventSessionID: eventSessionID,
                childSessionID: childSessionID,
                goal: payload["goal"] as? String,
                taskIndex: (payload["task_index"] as? NSNumber)?.intValue,
                agents: sessionAgents + activeSubagents
            )
            let argsDict =
                (payload["arguments"] as? [String: Any])
                ?? (payload["input"] as? [String: Any])
                ?? (payload["args"] as? [String: Any])
                ?? Self.parseArgsDict(payload["args_text"])
                ?? [:]
            let input: String
            if let args = payload["arguments"] as? [String: Any] {
                input = args.compactMap { "\($0.key): \($0.value)" }.joined(separator: ", ")
            } else if let args = payload["arguments"] as? String {
                input = args
            } else if let inputStr = payload["input"] as? [String: Any] {
                input = inputStr.compactMap { "\($0.key): \($0.value)" }.joined(separator: ", ")
            } else if let inputString = payload["input"] as? String {
                input = inputString
            } else if let command = payload["command"] as? String {
                input = command
            } else {
                input = ""
            }
            let id =
                (payload["id"] as? String)
                ?? (payload["tool_id"] as? String)
                ?? (payload["tool_call_id"] as? String)
                ?? (payload["tool_use_id"] as? String)
                ?? (params["id"] as? String)
                ?? (params["tool_id"] as? String)
                ?? (params["tool_call_id"] as? String)
                ?? (params["tool_use_id"] as? String)
                ?? UUID().uuidString
            // A retried or duplicated tool.call event must not create a second
            // row with the same identity: ForEach diffing and the expand toggle
            // key on this id, and duplicates crash the activity list.
            guard activeToolCallIndex(id) == nil else { break }
            discardStreamedClarificationEcho()
            // Text streamed so far belongs above this call: close the row so
            // the call (and later text) renders below it, in timeline order.
            if streamingMessageID != nil, streamingMessageSessionID == sessionID,
                streamingMessageBuffer.contains(where: { !$0.isWhitespace })
            {
                splitLiveTurn()
            }
            recordActiveToolCall(
                ActiveToolCall(
                    id: id,
                    name: name,
                    input: Self.truncatedForPersistence(input),
                    context: payload["context"] as? String ?? "",
                    startedAt: dateValue(params["timestamp"]) ?? dateValue(payload["timestamp"]) ?? Date(),
                    result: nil,
                    isComplete: false,
                    agentID: eventAgentID,
                    parentAgentID: payload["parent_id"] as? String,
                    childSessionID: childSessionID,
                    args: Self.textArgs(argsDict),
                    traceTiming: (dateValue(params["timestamp"]) ?? dateValue(payload["timestamp"])) != nil
                        ? .runtime : params["herm_trace_replayed"] as? Bool == true ? .unavailable : .observed
                ))
            if Self.isDelegationTool(name) {
                synthesizeSubagent(toolCallID: id, args: argsDict)
                refreshDelegationStatus()
            }
            recordBotDispatch(toolCallID: id, toolName: name, args: argsDict)
        case "tool.progress":
            if let id = payload["tool_id"] as? String, let index = activeToolCallIndex(id),
                !activeToolCalls[index].isComplete, let progress = ToolCallProgress(payload: payload)
            {
                var call = activeToolCalls[index]
                call.progress = progress
                recordActiveToolCall(call)
            }
        case "tool.output_risk":
            if let id = payload["tool_id"] as? String, let index = activeToolCallIndex(id),
                let risk = ToolOutputRisk(payload: payload)
            {
                var call = activeToolCalls[index]
                call.outputRisk = risk
                recordActiveToolCall(call)
            }
        case "tool.result", "tool_result", "tool.complete", "tool_complete":
            let id =
                (payload["id"] as? String)
                ?? (payload["tool_id"] as? String)
                ?? (payload["tool_call_id"] as? String)
                ?? (payload["tool_use_id"] as? String)
                ?? (params["id"] as? String)
                ?? (params["tool_id"] as? String)
                ?? (params["tool_call_id"] as? String)
                ?? (params["tool_use_id"] as? String)
                ?? ""
            let result = Self.eventText(payload["result"] ?? payload["output"])
            let diffPreview = Self.diffPreview(from: payload)
            var completedDelegation = false
            if Self.isVisionUnsupportedError(result) {
                activeToolCalls.removeAll { $0.name.lowercased().contains("vision") }
            } else if let index = activeToolCallIndex(id) {
                if secondaryGatewaySettings == nil, sharesMacWorkspace, HermesSimulatorPreference.isEnabled(),
                    !activeToolCalls[index].isComplete,
                    params["herm_trace_replayed"] as? Bool != true, eventSessionID == currentSessionID,
                    let receipt = SessionSimulatorLaunch.receipt(
                        tool: activeToolCalls[index].name, result: result,
                        isError: payload["is_error"] as? Bool == true, localHost: ProcessInfo.processInfo.hostName)
                {
                    SessionSimulatorLaunchStore.shared.present(
                        receipt, session: WorkspaceIdentity.session(self), callID: id)
                }
                if activeToolCalls[index].name == "terminal", !activeToolCalls[index].isComplete,
                    targetsInspectorOwner(), envelopeSessionID == currentSessionID,
                    payloadSessionID == nil || payloadSessionID == currentSessionID,
                    params["herm_trace_replayed"] as? Bool != true, payload["is_error"] as? Bool != true,
                    let owner = DesignOwner(self), let receipt = DesignCommand.receipt(result, key: owner.file.key)
                {
                    let key = owner.file.key
                    // `open` only fetches instructions; reveal on the turn's first real artboard save.
                    if receipt == .saved,
                        !activeToolCalls.contains(where: {
                            $0.name == "terminal" && $0.isComplete
                                && DesignCommand.receipt($0.result ?? "", key: key) == .saved
                        })
                    {
                        revealInspector(.design, agentRequest: true)
                    }
                    if receipt == .saved {
                        designDrafts.livePublication = (key, ProcessInfo.processInfo.systemUptime)
                        NotificationCenter.default.post(name: .hermDesignChanged, object: self)
                    }
                }
                if activeToolCalls[index].name == "herm_inspector",
                    !activeToolCalls[index].isComplete,
                    params["herm_trace_replayed"] as? Bool != true, targetsInspectorOwner(),
                    payload["is_error"] as? Bool != true, let section = SessionInspector.Section.receipt(result),
                    secondaryGatewaySettings == nil || gatewaySettings.mode == .ssh
                {
                    revealInspector(section, agentRequest: true)
                }
                let wasDelegation = Self.isDelegationTool(activeToolCalls[index].name)
                if wasDelegation, let args = payload["args"] as? [String: Any] {
                    refreshSynthesizedSubagents(toolCallID: id, args: args)
                }
                var call = activeToolCalls[index]
                call.result = result.isEmpty ? nil : Self.truncatedForPersistence(result)
                call.app = MCPApp.receiptID(tool: call.name, result: result)
                if eventSessionID == currentSessionID, desktopInteractions.connection?.toolCallID == call.id,
                    HermesDesktopCardReceipt.from(tool: call.name, result: call.result) != nil
                {
                    desktopInteractions.connection = nil
                }
                call.isComplete = true
                call.completedAt =
                    dateValue(params["timestamp"]) ?? dateValue(payload["timestamp"]) ?? Date()
                call.traceDuration = SessionTraceProjection.measuredDuration(payload["duration_s"])
                call.applyOutcome(payload["result"] ?? payload["output"])
                if params["herm_trace_replayed"] as? Bool == true && dateValue(params["timestamp"]) == nil
                    && dateValue(payload["timestamp"]) == nil
                {
                    call.traceTiming = .unavailable
                }
                call.diffPreview = diffPreview
                if call.args == nil {
                    call.args = Self.textArgs(Self.parseArgsDict(payload["args"]))
                }
                recordActiveToolCall(call)
                if wasDelegation {
                    completeSynthesizedSubagent(toolCallID: id, result: result, payload: payload)
                    completedDelegation = true
                }
                bindBotDispatch(toolCallID: id, result: result)
            } else if !activeToolCalls.isEmpty, let last = activeToolCalls.lastIndex(where: { !$0.isComplete }) {
                let wasDelegation = Self.isDelegationTool(activeToolCalls[last].name)
                if wasDelegation, let args = payload["args"] as? [String: Any] {
                    refreshSynthesizedSubagents(toolCallID: activeToolCalls[last].id, args: args)
                }
                var call = activeToolCalls[last]
                call.result = result.isEmpty ? nil : Self.truncatedForPersistence(result)
                call.app = MCPApp.receiptID(tool: call.name, result: result)
                call.isComplete = true
                call.completedAt =
                    dateValue(params["timestamp"]) ?? dateValue(payload["timestamp"]) ?? Date()
                // The legacy completion fallback does not prove trace ownership.
                call.traceTiming = .unavailable
                call.diffPreview = diffPreview
                if call.args == nil {
                    call.args = Self.textArgs(Self.parseArgsDict(payload["args"]))
                }
                recordActiveToolCall(call)
                if wasDelegation {
                    completeSynthesizedSubagent(toolCallID: activeToolCalls[last].id, result: result, payload: payload)
                    completedDelegation = true
                }
                bindBotDispatch(toolCallID: activeToolCalls[last].id, result: result)
            }
            // A pane attached mid-turn might receive a result without its matching start.
            if completedDelegation
                || ((payload["name"] as? String ?? payload["tool"] as? String ?? payload["tool_name"] as? String)
                    .map(Self.isDelegationTool) == true)
            {
                refreshDelegationStatus()
            }
            if let todos = payload["todos"] as? [[String: Any]], let sessionID {
                applyTodos(todos, sessionID: sessionID, revision: payload["revision"] as? Int ?? 0)
            }
        case "todo.updated":
            if let todos = payload["todos"] as? [[String: Any]], let sessionID {
                applyTodos(todos, sessionID: sessionID, revision: payload["revision"] as? Int ?? 0)
            }

        default:
            DebugLog.write("model: unknown event type: \(type) params: \(params.keys.sorted().joined(separator: ", "))")
            break
        }
        let turnBoundary = type == "sessions.changed" || type == "message.start" || type == "message.complete"
        if turnBoundary { refreshDelegationStatus() }
        if turnBoundary || type.hasPrefix("tool.") || type.hasPrefix("subagent.") { cacheCurrentAgentState() }
    }

    func appendTerminalErrorMessage(_ text: String) {
        guard !didAppendTerminalErrorForCurrentTurn else { return }
        didAppendTerminalErrorForCurrentTurn = true
        messages.append(
            ChatMessage(
                role: .hermes,
                text: text,
                modelName: currentModelName,
                isError: true
            ))
    }

    static func completedMessageText(from payload: [String: Any]) -> String? {
        if let text = payload["text"] as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let message = payload["message"] as? [String: Any] {
            return completedMessageText(from: message)
        }
        if let content = payload["content"] as? String {
            return content.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private func reusedInterimReply(in payload: [String: Any], text: String?) -> UUID? {
        guard !turnInterimMessageIDs.isEmpty, let text, !text.isEmpty,
            payload["response_reused"] as? Bool == true || payload["response_previewed"] as? Bool == true
        else { return nil }
        let body = Self.botAttribution(from: text)?.body ?? text
        return messages.last {
            turnInterimMessageIDs.contains($0.id) && $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == body
        }?.id
    }

    private func applyFinalReplyText(_ text: String, transformed: Bool) {
        // Legacy cumulative completions repeat text already committed at tool boundaries.
        let repeatsPrefix =
            !transformed && turnInterimMessageIDs.isEmpty && !turnCommittedText.isEmpty
            && text.hasPrefix(turnCommittedText)
        let final = repeatsPrefix ? String(text.dropFirst(turnCommittedText.count)) : text
        if repeatsPrefix, final.isEmpty { return }
        let visible = streamingText.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Keep distinct prose already shown in chat. Voice settles its live preview
        // on the same message so the final text can replace or dismiss the visual.
        if !transformed, !voiceState.isNativeConversationActive, !visible.isEmpty, !final.contains(visible) {
            splitLiveTurn()
        }
        streamingMessageBuffer = final
    }

    func beginStreamingMessage(continuingTurn: Bool = false) {
        voiceStage.clearLiveVisual()
        didAppendTerminalErrorForCurrentTurn = false
        let now = Date()
        var responseStartedAt = now
        if let sessionID {
            responseStartedAt = turnStartedAtBySession[sessionID] ?? now
            turnStartedAtBySession[sessionID] = responseStartedAt
        }
        appendChatMessage(ChatMessage(role: .hermes, text: "", timestamp: now, modelName: currentModelName))
        streamingMessageID = messages.last?.id
        streamingMessageSessionID = sessionID
        streamingResponseStartedAt = responseStartedAt
        streamingMessageBuffer = ""
        streamingMessagePendingPresentationDelta = ""
        streamingMessagePublishedSuffix = ""
        streamingTurnActivity = []
        splitOffCallIDs = []
        if !continuingTurn {
            turnCommittedText = ""
            turnInterimMessageIDs.removeAll()
            turnClarificationRows.removeAll()
            streamingText.clearPresentation()
        }
        // A pending flush of the previous row would exit on the generation
        // check without clearing itself, latching every later flush off.
        streamingMessageFlushTask?.cancel()
        streamingMessageFlushTask = nil
        streamingMessageGeneration &+= 1
    }

    /// Appends a mid-turn row in time order: the live turn is split around it,
    /// so what already ran stays above and later activity lands below. Calls
    /// still running move to the new live row so their completion updates them.
    /// Places board-derived kanban notices by time, once each. Events older
    /// than the loaded history stay out so they do not pile up at the top.
    func insertKanbanBoardNotices(_ notices: [(key: String, profileID: String?, text: String, date: Date)]) {
        var known = Set(messages.compactMap(\.kanbanNotice?.eventKey))
        insertTimelineMessages(
            notices.compactMap { item in
                guard known.insert(item.key).inserted, var notice = KanbanNotice(text: item.text) else { return nil }
                notice.eventKey = item.key
                return ChatMessage(
                    role: .hermes, text: item.text, timestamp: item.date,
                    botProfileID: item.profileID ?? "kanban",
                    botDisplayName: item.profileID == nil ? "Kanban" : nil, kanbanNotice: notice)
            })
    }

    /// Places messages from outside the live stream (board events, pipeline
    /// feeds) at their timestamps, once each. Ones older than the loaded
    /// history are left for the sync that follows paging.
    func insertTimelineMessages(
        _ items: [ChatMessage], references: [UUID: StoredMessageReference] = [:]
    ) {
        guard !items.isEmpty, let floor = messages.first?.timestamp else { return }
        var acceptedReferences: [UUID: StoredMessageReference] = [:]
        for message in items.sorted(by: { $0.timestamp < $1.timestamp }) where message.timestamp >= floor {
            let reference = references[message.id]
            if let reference, transcriptMessageIDsByRowID[reference.rowID] != nil { continue }
            let duplicate = messages.last { existing in
                guard existing.timestamp == message.timestamp, existing.text == message.text else { return false }
                if reference == nil { return true }
                return existing.systemEvent?.isFeed == false && !hasStoredTranscriptRow(for: existing.id)
            }
            let id: UUID
            if let duplicate {
                id = duplicate.id
            } else {
                if let index = messages.firstIndex(where: { $0.timestamp > message.timestamp }) {
                    messages.insert(message, at: index)
                } else {
                    appendBelowLiveTurn(message)
                }
                id = message.id
            }
            if let reference {
                mergeTranscriptRowIDs([reference.rowID: id])
                acceptedReferences[id] = reference
            }
        }
        if !acceptedReferences.isEmpty {
            storedMessageReferences.merge(acceptedReferences) { current, _ in current }
        }
    }

    /// Hermes injects notes (task list, still-in-progress, compaction) into
    /// stored history without emitting live events, so a turn's live view
    /// lacked rows a reload shows. After each turn, pull the newest stored
    /// rows and place the system rows the live stream missed.
    func syncStoredSystemRows() {
        guard let storageID = sessionStorageID else { return }
        let generation = sessionResumeGeneration
        let profileID = sessionProfileID ?? profileScopeID
        Task { @MainActor in
            @MainActor func isCurrent() -> Bool {
                !Task.isCancelled && !hasShutDown && generation == sessionResumeGeneration
                    && sessionStorageID == storageID && (sessionProfileID ?? profileScopeID) == profileID
            }
            defer { if isCurrent() { scheduleLiveTranscriptRetention() } }
            guard
                let loaded = try? await fetchEarlierTranscriptRows(
                    from: TranscriptHistoryCursor(storageSessionID: storageID, profileID: profileID),
                    limit: TranscriptHistoryPaging.pageRowLimit, minimumDisplayRows: 1, maximumPages: 1
                ), isCurrent()
            else { return }
            // Legacy system notes can be stored as user text. Assistant rows need a display kind to qualify.
            let candidates = loaded.rows.filter { row in
                let role = row["role"] as? String
                return role == "system" || role == "user" || row["display_kind"] as? String != nil
            }
            let (restored, references) = await Self.parseMessagesOffMain(
                candidates, defaultBotProfileID: nil, defaultBotDisplayName: nil)
            guard isCurrent() else { return }
            insertTimelineMessages(restored.messages.filter { $0.systemEvent?.isFeed == false }, references: references)
        }
    }

    func appendSystemEvent(_ event: SystemEvent, text: String, key: String? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        var event = event
        event.isTransient = true
        let message = ChatMessage(role: .hermes, text: text, systemEvent: event)
        if let key, let id = systemEventMessageIDs[key], let index = messages.firstIndex(where: { $0.id == id }) {
            messages[index] = ChatMessage(
                id: id, role: .hermes, text: text, timestamp: messages[index].timestamp, systemEvent: event)
            return
        }
        // A repeated status line (retries) doesn't stack identical cards.
        guard !messages.suffix(2).contains(where: { $0.systemEvent == event && $0.text == text }) else { return }
        if let key { systemEventMessageIDs[key] = message.id }
        // Above the live reply rather than splitting it: a split remounts the
        // streaming row and jolts the transcript mid-turn.
        if let id = streamingMessageID, let index = messages.firstIndex(where: { $0.id == id }) {
            messages.insert(message, at: index)
        } else {
            messages.append(message)
        }
    }

    /// Withdraws a keyed notice Hermes says no longer applies.
    func removeSystemEvent(key: String) {
        guard let id = systemEventMessageIDs.removeValue(forKey: key) else { return }
        messages.removeAll { $0.id == id }
    }

    func appendBelowLiveTurn(_ message: ChatMessage) {
        guard let id = streamingMessageID, streamingMessageSessionID == sessionID,
            let index = messages.firstIndex(where: { $0.id == id })
        else {
            messages.append(message)
            return
        }
        if streamingMessageBuffer.isEmpty, streamingTurnActivity.isEmpty {
            messages.insert(message, at: index)
            return
        }
        splitLiveTurn { messages.append(message) }
    }

    func presentClarificationQuestion(_ text: String, restoring: Bool = false) {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let preceding = messages.reversed().prefix { $0.role != .user }.first {
            $0.id != streamingMessageID && $0.hasBodyText
        }
        if let preceding, preceding.role == .hermes,
            preceding.text.trimmingCharacters(in: .whitespacesAndNewlines) == question,
            restoring || turnInterimMessageIDs.contains(preceding.id) || turnClarificationRows[question] == preceding.id
                || turnCommittedText.hasSuffix(preceding.text)
        {
            turnClarificationRows[question] = preceding.id
            discardStreamedClarificationEcho()
        } else if let id = streamingMessageID, streamingMessageSessionID == sessionID,
            streamingMessageBuffer.trimmingCharacters(in: .whitespacesAndNewlines) == question
        {
            splitLiveTurn()
            turnClarificationRows[question] = id
        } else {
            let message = ChatMessage(role: .hermes, text: text, modelName: currentModelName)
            appendBelowLiveTurn(message)
            turnClarificationRows[question] = message.id
        }
    }

    // Wait for the segment boundary when the stream could still be the question.
    // A continuation that adds text is published in full.
    private var isHoldingClarificationEcho: Bool {
        guard !turnClarificationRows.isEmpty, streamingMessagePublishedSuffix.isEmpty,
            !streamingMessageBuffer.isEmpty
        else { return false }
        let text = streamingMessageBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        return turnClarificationRows.keys.contains { $0.hasPrefix(text) }
    }

    private func discardStreamedClarificationEcho() {
        guard !turnClarificationRows.isEmpty, !streamingMessageBuffer.isEmpty,
            turnClarificationRows[streamingMessageBuffer.trimmingCharacters(in: .whitespacesAndNewlines)] != nil
        else { return }
        streamingMessageBuffer = ""
        streamingMessagePendingPresentationDelta = ""
        streamingMessagePublishedSuffix = ""
        streamingText.clearLivePresentation()
    }

    /// Commits the live row (text above, its activity), runs `between`, and
    /// opens a fresh live row so later text and tool calls land below.
    func splitLiveTurn(between: () -> Void = {}) {
        discardStreamedClarificationEcho()
        let startedAt = streamingResponseStartedAt
        let running = streamingTurnActivity.filter { !$0.isComplete }
        streamingTurnActivity.removeAll { !$0.isComplete }
        let splitOff = splitOffCallIDs.union(streamingTurnActivity.map(\.id))
        let committed = turnCommittedText + streamingMessageBuffer
        commitStreamingMessage()
        between()
        beginStreamingMessage(continuingTurn: true)
        turnCommittedText = committed
        streamingTurnActivity = running
        splitOffCallIDs = splitOff
        streamingResponseStartedAt = startedAt
    }

    /// Reopens the live row of a turn Hermes reports still running on resume,
    /// seeded with what it already streamed, so the turn's remaining deltas
    /// and tool events land in it instead of being dropped.
    func adoptRunningTurn(inflight: [String: Any]?, activity: [ActiveToolCall]) {
        // The live prompt still carries transport instructions and image handles.
        // Project it exactly like history before deciding whether it is missing.
        if let raw = inflight?["user"] as? String,
            let prompt = Self.parseMessages([["role": "user", "content": raw]]).messages.first,
            prompt.role == .user
        {
            let previous = messages.last { $0.role == .user }
            let differentImages =
                prompt.hasImages && previous?.images.isEmpty == true
                && previous?.restoredImageURLs != prompt.restoredImageURLs
            if previous?.text != prompt.text || differentImages {
                messages.append(prompt)
            }
        }
        beginStreamingMessage()
        streamingTurnActivity = activity
        if let streamed = inflight?["assistant"] as? String, !streamed.isEmpty {
            streamingMessageBuffer = streamed
            streamingMessagePendingPresentationDelta = streamed
            scheduleStreamingMessageFlush()
        }
        conversationActivityPhase = .responding
        isSending = true
        status = .working
        if let sessionStorageID { updateSessionActivity(sessionID: sessionStorageID, isWorking: true) }
    }

    /// Thinking segments share the turn log with tool calls so they keep
    /// their place in the sequence; the text rides in `result`.
    func recordTurnThinking(_ state: ReasoningState) {
        guard streamingMessageID != nil else { return }
        if let index = streamingTurnActivity.lastIndex(where: { $0.name == ActiveToolCall.thinkingName }),
            !streamingTurnActivity[index].isComplete
        {
            // Live text goes to the open thought row only; writing it into the
            // step broke TurnActivityView's equality on every reasoning flush.
            if state.isComplete {
                var call = streamingTurnActivity[index]
                call.result = state.text
                recordTurnActivity(call)
                closeTurnThinking()
            }
        } else if !state.isComplete || !state.text.isEmpty {
            recordTurnActivity(
                ActiveToolCall(
                    id: "thinking:\(UUID().uuidString)",
                    name: ActiveToolCall.thinkingName,
                    input: "",
                    context: "",
                    startedAt: Date(),
                    result: state.text,
                    isComplete: state.isComplete,
                    completedAt: state.isComplete ? Date() : nil,
                    // Herm watches this segment arrive, so its clock times it.
                    traceTiming: .observed
                ))
        }
        liveReasoning.text = state.text
    }

    /// Compaction rides in the turn log like thinking, so the transcript shows
    /// it live and keeps a "Compacted context" step once Hermes finishes.
    func recordTurnCompaction(isComplete: Bool) {
        guard streamingMessageID != nil else { return }
        if let index = streamingTurnActivity.lastIndex(where: { $0.name == ActiveToolCall.compactionName }),
            !streamingTurnActivity[index].isComplete
        {
            guard isComplete else { return }
            var call = streamingTurnActivity[index]
            call.isComplete = true
            call.completedAt = Date()
            recordTurnActivity(call)
        } else if !isComplete {
            recordTurnActivity(
                ActiveToolCall(
                    id: "compaction:\(UUID().uuidString)",
                    name: ActiveToolCall.compactionName,
                    input: "",
                    context: "",
                    startedAt: Date(),
                    isComplete: false,
                    traceTiming: .observed
                ))
        }
    }

    /// Settles the open reasoning block so the step reads "Thought for …".
    func completeLiveReasoning() {
        guard var state = reasoningState, !state.isComplete else { return }
        reasoningFlushTask?.cancel()
        reasoningFlushTask = nil
        state.text = streamingReasoningBuffer
        streamingReasoningBuffer = ""
        state.isComplete = true
        reasoningState = state
        conversationActivityPhase = .responding
    }

    func closeTurnThinking() {
        for index in streamingTurnActivity.indices
        where streamingTurnActivity[index].name == ActiveToolCall.thinkingName
            && !streamingTurnActivity[index].isComplete
        {
            let text = streamingReasoningBuffer.isEmpty ? liveReasoning.text : streamingReasoningBuffer
            var call = streamingTurnActivity[index]
            if !text.isEmpty { call.result = text }
            call.isComplete = true
            call.completedAt = Date()
            recordTurnActivity(call)
        }
    }

    func removePendingClarificationResumeMessage() {
        guard let streamingMessageID,
            let index = messages.firstIndex(where: { $0.id == streamingMessageID }),
            messages[index].role == .hermes,
            messages[index].text.isEmpty
        else { return }
        messages.remove(at: index)
        self.streamingMessageID = nil
        streamingMessageSessionID = nil
        streamingResponseStartedAt = nil
        streamingMessageBuffer = ""
        streamingMessagePendingPresentationDelta = ""
        streamingMessagePublishedSuffix = ""
        streamingText.clearPresentation()
        isAwaitingClarificationResume = false
    }

    func discardStreamingMessage() {
        voiceStage.clearLiveVisual()
        streamingMessageFlushTask?.cancel()
        streamingMessageFlushTask = nil
        if let id = streamingMessageID,
            let index = messages.firstIndex(where: { $0.id == id })
        {
            messages.remove(at: index)
        }
        streamingMessageID = nil
        streamingMessageSessionID = nil
        streamingResponseStartedAt = nil
        streamingMessageBuffer = ""
        streamingMessagePendingPresentationDelta = ""
        streamingMessagePublishedSuffix = ""
        streamingText.clearPresentation()
        streamingMessageGeneration &+= 1
    }

    /// Completion failures are reported by Hermes inside the completion
    /// envelope, rather than as a separate `error` event. Accept both the
    /// plain string form and the structured error form used by the gateway.
    static func messageCompletionError(from payload: [String: Any]) -> String? {
        guard let rawError = payload["error"] else { return nil }
        if let message = rawError as? String {
            return message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : message
        }
        if let message = nestedClarificationString(keys: ["message", "detail", "description"], in: rawError) {
            return message
        }
        let serialized = eventText(rawError)
        return serialized.isEmpty ? "Hermes reported an error while completing the request." : serialized
    }

    static func nestedClarificationString(keys: [String], in value: Any) -> String? {
        if let dictionary = value as? [String: Any] {
            for key in keys {
                if let string = dictionary[key] as? String,
                    !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                    return string
                }
            }
            for child in dictionary.values {
                if let result = nestedClarificationString(keys: keys, in: child) { return result }
            }
        } else if let array = value as? [Any] {
            for child in array {
                if let result = nestedClarificationString(keys: keys, in: child) { return result }
            }
        } else if let string = value as? String,
            let data = string.data(using: .utf8),
            let decoded = try? JSONSerialization.jsonObject(with: data)
        {
            return nestedClarificationString(keys: keys, in: decoded)
        }
        return nil
    }

    static func nestedClarificationStrings(keys: [String], in value: Any) -> [String] {
        if let dictionary = value as? [String: Any] {
            for key in keys {
                if let strings = dictionary[key] as? [String] { return strings }
                if let values = dictionary[key] as? [Any] {
                    let strings = values.compactMap { $0 as? String }
                    if !strings.isEmpty { return strings }
                }
            }
            for child in dictionary.values {
                let result = nestedClarificationStrings(keys: keys, in: child)
                if !result.isEmpty { return result }
            }
        } else if let array = value as? [Any] {
            for child in array {
                let result = nestedClarificationStrings(keys: keys, in: child)
                if !result.isEmpty { return result }
            }
        } else if let string = value as? String,
            let data = string.data(using: .utf8),
            let decoded = try? JSONSerialization.jsonObject(with: data)
        {
            return nestedClarificationStrings(keys: keys, in: decoded)
        }
        return []
    }

    static func isHighFrequencyEvent(_ type: String) -> Bool {
        HermesHighFrequencyEvent.includes(type)
    }

    /// Events only a running turn emits, so seeing one proves a turn is live.
    static func isStoppedTurnTailEvent(_ type: String) -> Bool {
        type == "error" || type.hasPrefix("message.") || type.hasPrefix("tool.") || type.hasPrefix("tool_")
            || type.hasPrefix("reasoning.") || type.hasPrefix("thinking")
    }

    /// Ends the turn Hermes acknowledged as stopped; streamed output stays.
    func settleStoppedTurn() {
        interruptState = .idle
        isDiscardingStoppedTurn = true
        // Hermes purged its server queue, so a redirect it queued will not run.
        if let owner = sessionID {
            for (key, pending) in redirectingPrompts
            where key == rowSessionID(owner) || pending.runtimeSessionID == owner {
                var redirect = pending
                redirect.wasInterrupted = true
                redirectingPrompts[key] = redirect.isQueuedByHermes ? nil : redirect
            }
        }
        releaseStoppedTurnPrompts()
        valuePrompt = nil
        desktopInteractions.connection = nil
        desktopInteractions.card = nil
        compactingSessionID = nil
        commitStreamingMessage()
        updateInFlightBotActivity(for: sessionID, state: .canceled)
        if let sessionID { updateSessionActivity(sessionID: sessionID, isWorking: false) }
        endLocalTurn(eventSessionID: sessionID)
        if voiceState.isNativeConversationActive {
            skipNextVoicePlaybackDrain = false
            voiceReplySilenced = false
            resumeVoiceListening(force: true)
        }
        if let sessionStorageID { cacheAgentState(for: sessionStorageID) }
        // A stopped turn keeps its queue; Send now (or Enter on an empty composer) sends it.
        // An in-flight redirect blocks the drain; its reply sends it instead.
        if sendQueuedPromptAfterInterrupt, !isRedirectInFlight {
            sendQueuedPromptAfterInterrupt = false
            drainQueuedPromptIfIdle(resumePausedQueue: true)
        }
    }

    func releaseStoppedTurnPrompts() {
        let activeSessionIDs = Set([sessionID, sessionStorageID, kanbanAttributionSessionID].compactMap { $0 })
        if let clarificationRequestID {
            markClarificationResolved(clarificationRequestID)
        }
        for activeSessionID in activeSessionIDs {
            _ = removePendingApproval(for: activeSessionID)
            _ = removePendingClarification(for: activeSessionID)
        }
        approvalTitle = nil
        approvalText = nil
        approvalDetails = nil
        showClarification(nil)
        clarificationResponseError = nil
        steeringError = nil
    }

    func endLocalTurn(eventSessionID: String?) {
        voiceStage.clearLiveVisual()
        // A few Hermes adapters omit the final tool-result identifier. The
        // response boundary is authoritative, so do not leave those calls
        // displayed as running after the assistant has completed.
        for var call in activeToolCalls where !call.isComplete {
            call.isComplete = true
            call.completedAt = Date()
            recordActiveToolCall(call)
        }
        status = .idle
        conversationActivityPhase = .idle
        isSending = false
        streamingMessageID = nil
        streamingTurnActivity = []
        turnInterimMessageIDs.removeAll()
        turnClarificationRows.removeAll()
        streamingResponseStartedAt = nil
        turnStartedAtBySession[eventSessionID ?? sessionID ?? ""] = nil
        syncStoredSystemRows()
    }

    static func isMidTurnEvent(_ type: String) -> Bool {
        switch type {
        case "tool.call", "tool.start", "tool.use", "tool_use",
            "reasoning.start", "reasoning.delta", "reasoning.available", "thinking", "thinking.delta",
            "moa.reference", "moa.progress", "moa.phase":
            true
        default:
            false
        }
    }

    /// One reasoning line per Mixture of Agents event; nil when the payload
    /// carries nothing to show.
    nonisolated static func moaReasoningLine(type: String, payload: [String: Any]) -> String? {
        let label = (payload["label"] as? String) ?? ""
        switch type {
        case "moa.reference":
            guard let text = payload["text"] as? String, !text.isEmpty else { return nil }
            return "◇ \(label.isEmpty ? "Reference" : label)\n\(text)\n"
        case "moa.progress":
            guard let done = (payload["refs_done"] as? NSNumber)?.intValue,
                let total = (payload["refs_total"] as? NSNumber)?.intValue
            else { return nil }
            return label.isEmpty ? "◇ MoA refs \(done)/\(total)\n" : "◇ MoA refs \(done)/\(total) — \(label)\n"
        case "moa.phase":
            return payload["phase"] as? String == "aggregator" ? "◇ MoA aggregating…\n" : nil
        default:
            return nil
        }
    }

    func scheduleActivityPresentation() {
        guard activityPresentationTask == nil else { return }
        activityPresentationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, let self else { return }
            self.activityPresentationTask = nil
            self.activityPresentationRevision &+= 1
        }
    }

    private var needsStreamingPresentation: Bool {
        !streamingText.presentationSuspended || voiceState.isNativeConversationActive
    }

    func scheduleStreamingMessageFlush() {
        guard streamingMessageFlushTask == nil, needsStreamingPresentation else { return }
        let generation = streamingMessageGeneration
        streamingMessageFlushTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // Limit live layout invalidation to a comfortable cadence. As a
            // response grows, wrapping its entire live Text becomes more
            // expensive, so the presentation cadence backs off while the
            // transport buffer remains lossless.
            let interval =
                ConversationStreamingPresentationPolicy
                .flushIntervalMilliseconds(textLength: self.streamingMessageBuffer.utf8.count)
            try? await Task.sleep(for: .milliseconds(interval))
            guard !Task.isCancelled, self.streamingMessageGeneration == generation else { return }
            self.streamingMessageFlushTask = nil
            self.flushStreamingMessage()
        }
    }

    func scheduleReasoningFlush() {
        guard reasoningFlushTask == nil else { return }
        reasoningFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, let self else { return }
            self.reasoningFlushTask = nil
            guard var state = self.reasoningState else { return }
            state.text = self.streamingReasoningBuffer
            self.reasoningState = state
        }
    }

    func flushStreamingMessage() {
        streamingMessageFlushTask?.cancel()
        streamingMessageFlushTask = nil
        guard streamingMessageID != nil, streamingMessageSessionID == sessionID else { return }
        guard !isHoldingClarificationEcho, needsStreamingPresentation else { return }
        if HermPerformanceRecorder.active {
            HermPerformanceRecorder.markScoped("stream.flush", owner: streamingText)
        }
        // Only the delta is new; the published tail catches a phrase split
        // across flushes. Commit re-checks the whole buffer.
        applyVisionNoticeDetectionIfNeeded(
            to: streamingMessagePublishedSuffix + streamingMessagePendingPresentationDelta)
        let publishedText = streamingMessageIsVisionNotice ? Self.visionUnsupportedNotice : streamingMessageBuffer
        if streamingMessageIsVisionNotice {
            streamingText.replacePresentation(with: publishedText)
        } else {
            let delta = streamingMessagePendingPresentationDelta
            streamingMessagePendingPresentationDelta = ""
            streamingText.enqueuePresentation(delta)
            let tail = String(streamingMessagePublishedSuffix.suffix(2))
            // Only a fence boundary can make another native visual ready.
            if voiceState.isNativeConversationActive, RichDocument.containsFenceMarker(tail + delta) {
                prepareLiveVoiceVisual(publishedText)
            }
        }
        streamingMessagePublishedSuffix = String(publishedText.suffix(Self.visionUnsupportedPhrase.count - 1))
    }

    /// Commits the buffered stream into the transcript. Callers are response
    /// boundaries (complete, error, stop, chat switch) — the one place the
    /// messages array should change for the streamed response.
    func commitStreamingMessage(tokenCount: Int? = nil) {
        streamingMessageFlushTask?.cancel()
        streamingMessageFlushTask = nil
        guard let id = streamingMessageID,
            streamingMessageSessionID == sessionID,
            let index = messages.firstIndex(where: { $0.id == id })
        else {
            streamingText.clearPresentation()
            streamingResponseStartedAt = nil
            return
        }
        applyVisionNoticeDetectionIfNeeded(to: streamingMessageBuffer)
        let publishedText = streamingMessageIsVisionNotice ? Self.visionUnsupportedNotice : streamingMessageBuffer
        // Completion may arrive before the adaptive presentation timer flushes
        // its final delta. Reconcile the live projection first so the native
        // completion handoff can reuse every promoted section.
        if needsStreamingPresentation { _ = streamingText.reconcileForCompletion(with: publishedText) }
        // An in-flight Markdown update can leave only a rendered prefix. Keep
        // it for the outgoing live row until the transcript publishes the full reply.
        if !streamingText.chunks.isEmpty { streamingText.retainCompletionPresentation(for: id) }
        let message = messages[index]
        let attribution = Self.botAttribution(from: publishedText)
        let botProfileID = attribution?.profileID ?? activeBotProfileID
        let botDisplayName = attribution?.displayName ?? activeBotDisplayName
        closeTurnThinking()
        let reactions = message.reactions
        var completed = ChatMessage(
            id: id,
            role: .hermes,
            text: attribution?.body ?? publishedText,
            image: message.image,
            timestamp: message.timestamp,
            modelName: message.modelName,
            responseDuration: Date().timeIntervalSince(message.timestamp),
            tokenCount: tokenCount,
            botProfileID: botProfileID,
            botDisplayName: botDisplayName,
            // The response boundary is authoritative: nothing is still running.
            activity: streamingTurnActivity.map { call in
                var call = call
                call.isComplete = true
                return call
            }
        )
        completed.reactions = reactions
        editChatMessage(at: index) { $0 = completed }
        streamingMessagePendingPresentationDelta = ""
        streamingText.clearLivePresentation()
        streamingResponseStartedAt = nil
    }

    func applyVisionNoticeDetectionIfNeeded(to text: String) {
        if !streamingMessageIsVisionNotice, Self.isVisionUnsupportedError(text) {
            streamingMessageIsVisionNotice = true
            activeToolCalls.removeAll { $0.name.lowercased().contains("vision") }
        }
    }

    func recordEvent(_ type: String, params: [String: Any]) {
        // Tool results can embed very large payloads; serializing the whole
        // params dict on the main thread caused lag spikes during tool storms.
        // Bound the input before serializing.
        let detail: String
        if let data = try? JSONSerialization.data(
            withJSONObject: Self.boundedEventPayload(params), options: [.sortedKeys]),
            let json = String(data: data, encoding: .utf8)
        {
            detail = String(json.prefix(500))
        } else {
            detail = String(String(describing: params).prefix(500))
        }
        // The gateway already logs one line per received event; a duplicate
        // here doubled the per-event logging cost during tool storms.
        recentEvents.append(
            AgentEvent(
                id: UUID(),
                type: type,
                detail: detail,
                timestamp: dateValue(params["timestamp"]) ?? Date()
            ))
        if recentEvents.count > 40 {
            recentEvents.removeFirst(recentEvents.count - 40)
        }
    }

    static func boundedEventPayload(_ params: [String: Any], depth: Int = 0) -> [String: Any] {
        var bounded: [String: Any] = [:]
        for (key, value) in params {
            bounded[key] = boundedEventValue(value, depth: depth)
        }
        return bounded
    }

    static func boundedEventValue(_ value: Any, depth: Int) -> Any {
        if let string = value as? String {
            // `count` walks every grapheme; a large tool payload made this
            // the main thread's hottest string work during replays.
            guard string.utf16.count > 240 else { return string }
            let head = string.prefix(240)
            return head.endIndex == string.endIndex ? string : String(head) + "…"
        }
        if let array = value as? [Any] {
            guard depth < 3 else { return "\(array.count) items" }
            return array.prefix(8).map { boundedEventValue($0, depth: depth + 1) }
        }
        if let dict = value as? [String: Any] {
            guard depth < 3 else { return "\(dict.count) keys" }
            return boundedEventPayload(dict, depth: depth + 1)
        }
        return value
    }

    static let visionUnsupportedPhrase = "does not support image"

    static func isVisionUnsupportedError(_ text: String) -> Bool {
        text.lowercased().contains(visionUnsupportedPhrase)
    }
}
