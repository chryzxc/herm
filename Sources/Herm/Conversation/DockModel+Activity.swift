import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

extension DockModel {
    /// Bumps a row's recency locally so the rail reorders immediately instead
    /// of waiting for the session index round-trip. The open session is
    /// inserted when the index has not listed it yet (a just-created chat).
    func touchSession(
        sessionID rawSessionID: String?, at date: Date, preview: String? = nil, profileID: String? = nil
    ) {
        guard let rawSessionID, !rawSessionID.isEmpty else { return }
        let owner = quickSessionOwners[rawSessionID]?.profileID
        let sessionID =
            (owner == nil || profileID == nil || owner == profileID)
                && (profileID == nil || profileID == (sessionProfileID ?? profileScopeID ?? "default")
                    || owner == profileID)
            ? rowSessionID(rawSessionID) : rawSessionID
        if profileID == nil {
            guard sessionProfiles(sessionID).count <= 1 else { return }
        }
        let index = recentInventory.index(for: sessionID) {
            profileID == nil || (sessions[$0].profileID ?? profileScopeID ?? "default") == profileID
        }
        guard let index else {
            guard sessionID == navigationSessionID,
                profileID == nil || profileID == (sessionProfileID ?? profileScopeID ?? "default")
            else { return }
            sessions.insert(
                HermesSession(
                    id: sessionID,
                    profileID: sessionProfileID ?? profileScopeID,
                    title: currentSessionTitle ?? "",
                    preview: preview ?? "",
                    startedAt: date,
                    updatedAt: date,
                    messageCount: 0,
                    source: HermesFeatureIDs.sessionSource
                ), at: 0)
            return
        }
        let session = sessions[index]
        guard session.lastUpdatedAt.map({ date > $0 }) ?? true else { return }
        updateSessionMetadata {
            sessions[index] = HermesSession(
                id: session.id,
                profileID: session.profileID,
                title: session.title,
                preview: preview ?? session.preview,
                startedAt: session.startedAt,
                updatedAt: date,
                messageCount: session.messageCount,
                source: session.source,
                isHidden: session.isHidden,
                isWorking: session.isWorking,
                hasUnreadUpdate: session.hasUnreadUpdate, isPinned: session.isPinned, modelName: session.modelName,
                hasBotChatRoot: session.hasBotChatRoot
            )
        }
    }

    /// Tracks working/unread state for a session that is not necessarily the
    /// one currently open, so the dock and sidebars can surface every session
    /// with activity, not just the focused one. Reuses the same gateway
    /// stream and `Self.isUnreadUpdateEvent` predicate that already drive the
    /// current session's `hasUnreadResponse`.
    func updateSessionActivity(
        sessionID rawSessionID: String, isWorking: Bool? = nil, unread: Bool? = nil, profileID: String? = nil
    ) {
        let owner = quickSessionOwners[rawSessionID]?.profileID
        let sessionID =
            (owner == nil || profileID == nil || owner == profileID)
                && (profileID == nil || profileID == (sessionProfileID ?? profileScopeID ?? "default")
                    || owner == profileID)
            ? rowSessionID(rawSessionID) : rawSessionID
        let scanned: [HermesSession]
        switch allBotSessionsState {
        case .ready(let rows), .stale(let rows, _): scanned = rows
        case .loading, .empty, .unavailable, .failed: scanned = []
        }
        if profileID == nil {
            guard sessionProfiles(sessionID).count <= 1 else { return }
        }
        if let profileID {
            let key = ProfileScopedID(profileID: profileID, resourceID: sessionID)
            if let previous = allBotPendingActivity[key] {
                allBotPendingActivity[key] = (isWorking ?? previous.working, unread ?? previous.unread)
            }
        }
        if allBotScanActivity != nil {
            let owner =
                profileID
                ?? (recentIndexByID[sessionID].map { sessions[$0] }
                ?? pinnedIndexByID[sessionID].map { pinnedSessions[$0] }
                ?? allBotIndexByID[sessionID].map { scanned[$0] }).flatMap { $0.profileID ?? profileScopeID }
            if let owner {
                let key = ProfileScopedID(profileID: owner, resourceID: sessionID)
                let previous = allBotScanActivity?[key]
                allBotScanActivity?[key] = (isWorking ?? previous?.working, unread ?? previous?.unread)
            }
        }
        if let isWorking, profileID == nil || profileID == (profileScopeID ?? "default"),
            sessionIndexWorkingEvents?[sessionID] != isWorking
        {
            sessionIndexWorkingEvents?[sessionID] = isWorking
        }
        func updated(_ session: HermesSession) -> HermesSession? {
            let working = isWorking ?? session.isWorking
            let hasUnread = unread ?? session.hasUnreadUpdate
            guard working != session.isWorking || hasUnread != session.hasUnreadUpdate else { return nil }
            return HermesSession(
                id: session.id,
                profileID: session.profileID,
                title: session.title,
                preview: session.preview,
                startedAt: session.startedAt,
                updatedAt: session.updatedAt,
                messageCount: session.messageCount,
                source: session.source,
                isHidden: session.isHidden,
                isWorking: working,
                hasUnreadUpdate: hasUnread, isPinned: session.isPinned, modelName: session.modelName,
                hasBotChatRoot: session.hasBotChatRoot
            )
        }
        func matches(_ row: HermesSession) -> Bool {
            row.id == sessionID && (profileID == nil || (row.profileID ?? profileScopeID ?? "default") == profileID)
        }
        let recentIndex = recentInventory.index(for: sessionID) { matches(sessions[$0]) }
        let pinnedIndex = pinnedInventory.index(for: sessionID) { matches(pinnedSessions[$0]) }
        var changed = false
        var scannedSession: HermesSession?
        if let recentIndex, let row = updated(sessions[recentIndex]) {
            updateSessionMetadata { sessions[recentIndex] = row }
            changed = true
        }
        if let pinnedIndex, let row = updated(pinnedSessions[pinnedIndex]) {
            updateSessionMetadata { pinnedSessions[pinnedIndex] = row }
            changed = true
        }
        // Other Bots' rows live in the all-Bot scan; patch them too so the Bot
        // activity board flips at the event, not at the next scan. Mid-turn
        // events repeat `isWorking: true`, so look up first and only copy the
        // scan when a row actually changes.
        var foundInScan = false
        switch allBotSessionsState {
        case .ready(var rows):
            if let index = allBotInventory.index(for: sessionID, matching: { matches(rows[$0]) }) {
                foundInScan = true
                if let row = updated(rows[index]) {
                    rows[index] = row
                    updateSessionMetadata { allBotSessionsState = .ready(rows) }
                    changed = true
                }
                scannedSession = rows[index]
            }
        case .stale(var rows, let message):
            if let index = allBotInventory.index(for: sessionID, matching: { matches(rows[$0]) }) {
                foundInScan = true
                if let row = updated(rows[index]) {
                    rows[index] = row
                    updateSessionMetadata { allBotSessionsState = .stale(rows, safeMessage: message) }
                    changed = true
                }
                scannedSession = rows[index]
            }
        case .loading, .empty, .unavailable, .failed: break
        }
        if changed,
            let row = recentIndex.map({ sessions[$0] }) ?? pinnedIndex.map({ pinnedSessions[$0] }) ?? scannedSession
        {
            if isBotModeLoaded, !botActivitySyncPending { botMode.updateActivitySession(BotSessionSignal(row)) }
            // A background turn boundary can precede the next index poll. Repeated deltas do no work.
            if refreshesSessionIndexFromEvents, isWorking != nil,
                let owner = row.profileID ?? profileID ?? profileScopeID
            {
                let key = workspaceIdentity(profileID: owner, sessionID: row.id)
                if key != transcriptPresentationID, sessionTranscriptCache.contains(key) {
                    scheduleTranscriptPreload(priority: (row, owner))
                }
            }
        }
        // A session no list holds yet (another Bot's new chat): ask the roster
        // now rather than at the next 10s poll, at most every 3s.
        if isBotModeLoaded, isWorking == true, recentIndex == nil, pinnedIndex == nil, !foundInScan {
            let now = Date()
            if unknownSessionRosterRefreshAt.map({ now.timeIntervalSince($0) >= 3 }) ?? true {
                unknownSessionRosterRefreshAt = now
                Task { await botMode.refreshNow(minimumInterval: 3, routine: false) }
            }
        }
        if let unread, recentIndex != nil || pinnedIndex != nil {
            var unreadIDs = Set(defaults.stringArray(forKey: unreadSessionIDsKey) ?? [])
            if unread { unreadIDs.insert(sessionID) } else { unreadIDs.remove(sessionID) }
            defaults.set(Array(unreadIDs), forKey: unreadSessionIDsKey)
        }
    }

    func markSessionsRead(
        _ reviewed: [HermesSession], seenStore: SidebarSessionSeenStore = .shared, at readAt: Date? = nil
    ) {
        let reviewedIDs = Set(
            reviewed.map {
                ProfileScopedID(profileID: $0.profileID ?? profileScopeID ?? "default", resourceID: $0.id)
            })
        seenStore.markSeen(reviewed, fallbackProfileID: profileScopeID, at: readAt)
        func clearingUnread(_ session: HermesSession) -> HermesSession {
            let identity = ProfileScopedID(
                profileID: session.profileID ?? profileScopeID ?? "default", resourceID: session.id)
            guard reviewedIDs.contains(identity), session.hasUnreadUpdate else { return session }
            return HermesSession(
                id: session.id, profileID: session.profileID, title: session.title, preview: session.preview,
                startedAt: session.startedAt, updatedAt: session.updatedAt, messageCount: session.messageCount,
                source: session.source, isHidden: session.isHidden, isWorking: session.isWorking,
                hasUnreadUpdate: false, isPinned: session.isPinned, modelName: session.modelName,
                hasBotChatRoot: session.hasBotChatRoot)
        }
        let nextSessions = sessions.map(clearingUnread)
        let nextPins = pinnedSessions.map(clearingUnread)
        switch allBotSessionsState {
        case .ready(let rows):
            let next = rows.map(clearingUnread)
            if next != rows { allBotSessionsState = .ready(next) }
        case .stale(let rows, let message):
            let next = rows.map(clearingUnread)
            if next != rows { allBotSessionsState = .stale(next, safeMessage: message) }
        case .loading, .empty, .unavailable, .failed: break
        }
        for key in reviewedIDs where allBotScanActivity?[key] != nil {
            allBotScanActivity?[key]?.unread = false
        }
        for key in reviewedIDs where allBotPendingActivity[key] != nil {
            allBotPendingActivity[key]?.unread = false
        }
        let changedSessions = nextSessions != sessions
        let changedPins = nextPins != pinnedSessions
        if changedSessions || changedPins {
            updateSessionMetadata {
                if changedSessions { sessions = nextSessions }
                if changedPins { pinnedSessions = nextPins }
            }
            syncBotActivitySignals()
        }
        var unreadIDs = Set(defaults.stringArray(forKey: unreadSessionIDsKey) ?? [])
        let unreadCount = unreadIDs.count
        unreadIDs.subtract(reviewed.map(\.id))
        if unreadIDs.count != unreadCount { defaults.set(Array(unreadIDs), forKey: unreadSessionIDsKey) }
    }

    func updateSessionActivityLabel(sessionID rawSessionID: String, type: String, payload: [String: Any]) {
        let sessionID = rowSessionID(rawSessionID)
        switch type {
        case "tool.call", "tool.start", "tool.use", "tool_use":
            let name =
                (payload["name"] as? String) ?? (payload["tool"] as? String) ?? (payload["tool_name"] as? String)
                ?? "tool"
            let step = ToolStep.describe(name: name, rawArgs: payload["args"])
            let preview = (payload["tool_preview"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let label = [step.title, step.detail ?? (preview.isEmpty ? nil : preview)].compactMap { $0 }.joined(
                separator: ": ")
            setSessionActivityLabel(label, sessionID: sessionID)
        case "message.start":
            setSessionActivityLabel(nil, sessionID: sessionID)
        default:
            if Self.isUnreadUpdateEvent(type) { setSessionActivityLabel(nil, sessionID: sessionID) }
        }
    }

    /// Restores unread state persisted across launches for sessions the
    /// in-memory index does not already carry a live value for.
    func applyPersistedUnreadState(_ loaded: [HermesSession]) -> [HermesSession] {
        Self.applyingUnreadIDs(Set(defaults.stringArray(forKey: unreadSessionIDsKey) ?? []), to: loaded)
    }

    nonisolated static func applyingUnreadIDs(_ unreadIDs: Set<String>, to loaded: [HermesSession]) -> [HermesSession] {
        guard !unreadIDs.isEmpty else { return loaded }
        return loaded.map { session in
            guard unreadIDs.contains(session.id), !session.hasUnreadUpdate else { return session }
            return HermesSession(
                id: session.id,
                profileID: session.profileID,
                title: session.title,
                preview: session.preview,
                startedAt: session.startedAt,
                updatedAt: session.updatedAt,
                messageCount: session.messageCount,
                source: session.source,
                isHidden: session.isHidden,
                isWorking: session.isWorking,
                hasUnreadUpdate: true, isPinned: session.isPinned, modelName: session.modelName
            )
        }
    }

    func refreshSessionTokenUsage() {
        guard let id = sessionID, !id.isEmpty else { return }
        let owner = contextOwner
        Task { @MainActor [weak self] in
            guard let result = try? await self?.interruptRPC.sessionUsage(sessionID: id),
                let self, self.sessionID == id, self.contextOwner == owner
            else { return }
            self.updateSessionTokenUsage(sessionID: id, total: ControlCenterModel.parseSessionUsage(result).totalTokens)
            self.applyContextUsage(result, sessionID: id)
        }
    }

    func updateSessionTokenUsage(sessionID id: String, total: Int) {
        guard sessionTokenUsage?.sessionID != id || sessionTokenUsage?.total != total else { return }
        sessionTokenUsage = (id, total)
    }

    func fetchSessionUsageDetails() async -> SessionUsageSummary? {
        guard let id = sessionID, !id.isEmpty,
            let result = try? await interruptRPC.sessionUsage(sessionID: id),
            sessionID == id
        else { return nil }
        return ControlCenterModel.parseSessionUsage(result)
    }

    func fetchSessionContextDetails() async -> SessionContextSummary? {
        guard let id = sessionID, !id.isEmpty,
            let result = try? await interruptRPC.sessionContextBreakdown(sessionID: id),
            sessionID == id
        else { return nil }
        return ControlCenterModel.parseSessionContext(result)
    }

    var contextOwner: String {
        workspaceIdentity(profileID: sessionProfileID ?? profileScopeID, sessionID: sessionID)
    }

    func applyContextUsage(_ usage: [String: Any], sessionID id: String) {
        guard id == sessionID else { return }
        let summary = ControlCenterModel.parseSessionUsage(usage)
        guard let used = summary.contextUsed, let max = summary.contextMax, used > 0, max > 0 else { return }
        observeContext(id, tokens: used, compacted: false)
        sessionContextUsage = (id, used, max)
        // Hermes omits these fields after a compaction until the next call measures the shorter prompt.
        if let record = compaction.last, record.sessionID == id, record.completedAt != nil, record.afterTokens == nil,
            let before = record.beforeTokens, used < before
        {
            compaction.last?.afterTokens = used
        }
    }

    func observeContext(_ id: String, tokens: Int, compacted: Bool) {
        guard id == sessionID else { return }
        let owner = contextOwner
        if contextObservations.last?.owner != owner { contextObservations.removeAll() }
        guard compacted || contextObservations.last?.tokens != tokens || contextObservations.last?.compacted == true
        else { return }
        contextObservations.append((owner, Date(), tokens, compacted))
        if contextObservations.count > 24 { contextObservations.removeFirst() }
    }

    func recordCompactionProgress(_ text: String, isManual: Bool) {
        guard let id = sessionID else { return }
        let reported = SessionCompactionRecord.reportedTokens(in: text)
        if let record = compaction.last, record.sessionID == id, record.completedAt == nil, compactingSessionID == id {
            if let reported { compaction.last?.beforeTokens = reported }
            return
        }
        let measured = sessionContextUsage.flatMap { $0.sessionID == id ? $0.used : nil }
        compaction.last = SessionCompactionRecord(
            sessionID: id, isManual: isManual, beforeTokens: reported ?? measured)
    }

    func refreshCompactionPolicy() async {
        guard let id = sessionID, !id.isEmpty,
            let result = try? await sessionRPCClient.request(
                HermesFeatureIDs.ID.configGet.rawValue, params: scopedSessionParams(["key": "full"])),
            sessionID == id, let policy = HermesCompactionPolicy(config: result["config"] as? [String: Any])
        else { return }
        compaction.policy = (id, policy)
    }

    // ponytail: ~4 chars/token heuristic for the live stream; session.usage replaces it at turn end.
    static func estimatedTokens(utf8Count: Int) -> Int { (utf8Count + 3) / 4 }

    /// Busy bots emit `message.complete` / `sessions.changed` continuously.
    /// Reads are spaced so a burst costs one first-page read per spacing
    /// interval instead of back-to-back index reads; the first event after a
    /// quiet period still reads immediately.
    func refreshSessionIndexAfterActivity() {
        guard refreshesSessionIndexFromEvents, !hasShutDown else { return }
        guard sessionLoadTask == nil else {
            pendingSessionIndexRefresh = true
            return
        }
        guard sessionIndexRefreshTask == nil else { return }
        let delay = Self.activityRefreshDelay(
            since: lastSessionIndexReadAt, spacing: sessionIndexActivitySpacing, now: Date())
        guard delay > 0 else {
            loadSessions(quiet: true)
            return
        }
        sessionIndexRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            self.sessionIndexRefreshTask = nil
            self.refreshSessionIndexAfterActivity()
        }
    }

    static func activityRefreshDelay(since lastRead: Date?, spacing: TimeInterval, now: Date) -> TimeInterval {
        guard let lastRead else { return 0 }
        return max(0, spacing - now.timeIntervalSince(lastRead))
    }

    static func isUnreadUpdateEvent(_ type: String) -> Bool {
        switch type {
        case "background.complete", "message.complete", "approval.request",
            "clarification.request", "clarify.request", "error":
            true
        default:
            false
        }
    }

    func requestComposerFocus() {
        composerFocusRequest &+= 1
    }

    /// Switches to `session` (or a new chat for `profileID` when nil), then attaches the
    /// context chip. Awaits the switch so its composer reset can't drop it.
    @discardableResult
    func attachContext(
        _ context: ChatContext, to session: HermesSession?, profileID: String? = nil, isMainChat: Bool = false,
        isCurrentTarget: () -> Bool = { true }
    ) async -> Bool {
        guard isCurrentTarget() else { return false }
        if let session {
            let profile = Self.normalizedProfileID(profileID ?? session.profileID ?? profileScopeID)
            let matches =
                (session.id == sessionID || session.id == sessionStorageID)
                && profile == Self.normalizedProfileID(sessionProfileID)
            if !matches || !sessionActionsReady {
                // A Bot open may create its chat or resolve the title placeholder to a stored ID,
                // so the resume's own ownership check decides, not the requested ID.
                let resume = startSessionResume(
                    session, reportFailure: true, profileID: profileID, isBotChatOpen: isMainChat)
                let generation = sessionResumeGeneration
                guard await resume.value, generation == sessionResumeGeneration else { return false }
            }
        } else if let path = context.projectPath {
            await startNewChat(in: path, profileID: profileID)
        } else {
            newChat(profileID: profileID)
        }
        guard !Task.isCancelled, isCurrentTarget() else { return false }
        var staged = context
        staged.inlineToken = nil
        attachedContexts.removeAll { $0.id == staged.id }
        attachedContexts.append(staged)
        requestComposerFocus()
        return true
    }

    func removeAttachedContext(_ context: ChatContext) {
        attachedContexts.removeAll { $0.id == context.id }
    }

    func setCompletionNotificationsEnabled(_ enabled: Bool) {
        completionNotificationsEnabled = enabled
        notificationDefaults.set(enabled, forKey: completionNotificationsKey)
    }

    func markPopoverHidden() {
        isPopoverVisible = false
    }

    var canRequestStop: Bool {
        sessionActionsReady && sessionID != nil && interruptState != .requesting && conversationQueue?.lostTurn == nil
    }

    @discardableResult
    func stop() -> Task<Void, Never>? {
        if interruptPreparingVoiceSubmission() { return nil }
        guard canRequestStop, let sessionID else { return nil }
        sendQueuedPromptAfterInterrupt = false
        interruptGeneration &+= 1
        let requestGeneration = interruptGeneration
        let originProfileID = sessionProfileID ?? profileScopeID
        let executionGeneration = currentTurnRuntimeID == sessionID ? currentTurnExecutionGeneration : nil
        let owner = composerDraftKey
        let attemptID = UUID()
        sessionStopAttempts[owner] = SessionStopAttempt(id: attemptID, outcome: .requesting)
        interruptState = .requesting
        return Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let response = try await interruptRPC.interrupt(
                    sessionID: sessionID,
                    profileID: originProfileID, executionGeneration: executionGeneration
                )
                guard sessionStopAttempts[owner]?.id == attemptID else { return }
                let accepted = Self.interruptWasAccepted(response)
                sessionStopAttempts[owner]?.outcome = accepted ? .accepted : .failed
                if !accepted, self.interruptGeneration != requestGeneration, self.composerDraftKey == owner,
                    self.isSending
                {
                    interruptState = .failed("Hermes could not be interrupted. Try again.")
                    return
                }
                guard self.interruptGeneration == requestGeneration, self.sessionID == sessionID,
                    self.interruptState == .requesting
                else { return }
                guard accepted else {
                    interruptState = .failed("Hermes could not be interrupted. Try again.")
                    return
                }
                settleStoppedTurn()
            } catch {
                guard sessionStopAttempts[owner]?.id == attemptID else { return }
                sessionStopAttempts[owner]?.outcome = .failed
                if self.interruptGeneration != requestGeneration, self.composerDraftKey == owner, self.isSending {
                    interruptState = .failed("Hermes could not be interrupted. Try again.")
                    return
                }
                guard self.interruptGeneration == requestGeneration, self.sessionID == sessionID,
                    self.interruptState == .requesting
                else { return }
                interruptState = .failed("Hermes could not be interrupted. Try again.")
                actionErrors.report("Could not interrupt session", error: error)
                DebugLog.write("model: interrupt failed: \(Self.safeUserDiagnostic(error.localizedDescription))")
            }
        }
    }

    func requestControl(_ method: HermesFeatureIDs.ID, params: [String: Any]) async throws -> [String: Any] {
        try await sessionRPCClient.request(method.rawValue, params: params)
    }

    func registerBackgroundTask(
        id: String, prompt: String, parentSessionID: String, kind: HermesBackgroundTaskKind = .general
    ) {
        guard !id.isEmpty, !backgroundTasks.contains(where: { $0.id == id }) else { return }
        backgroundTasks.append(
            HermesBackgroundTask(
                id: id, parentSessionID: parentSessionID, prompt: prompt, kind: kind, status: .running, output: nil,
                startedAt: .now, completedAt: nil))
        if backgroundTasks.count > 50 { backgroundTasks.removeFirst(backgroundTasks.count - 50) }
    }

    func isSyntheticSubagent(_ id: String) -> Bool {
        synthesizedSubagentIDs.contains(id)
    }

    func submitControlPrompt(_ text: String) async throws {
        guard !isRestoringSession else {
            throw NSError(
                domain: "Herm", code: 409,
                userInfo: [NSLocalizedDescriptionKey: "The previous conversation is still loading."])
        }
        try await sessionRPCClient.connect()
        if sessionID == nil {
            _ = try await createAuthorizedSession(source: HermesFeatureIDs.sessionSource)
        }
        guard let sessionID else { throw HermesGateway.GatewayError.malformedResponse }
        _ = try await sessionRPCClient.request(
            HermesFeatureIDs.ID.promptSubmit.rawValue, params: ["session_id": sessionID, "text": text])
    }

    func interruptionNotice(
        _ kind: HermNotice.Kind, owner: String? = nil, eventID: String? = nil, profileID: String? = nil,
        executionGeneration: Int? = nil
    ) -> HermNotice {
        let raw = owner ?? navigationSessionID ?? "activity"
        let stable = rowSessionID(raw)
        let profile =
            profileID ?? quickSessionOwners[raw]?.profileID ?? sessions.first(where: { $0.id == stable })?.profileID
            ?? (currentSessionIDs.contains(raw) ? sessionProfileID ?? profileScopeID : nil)
        let request = sessionAttention[raw]?.responseTarget
        let identity =
            eventID ?? ([HermNotice.Kind.completion, .failure].contains(kind) ? completionNoticeIDs[stable] : nil)
            ?? (kind.blocking ? request?.requestID : nil) ?? messages.last?.id.uuidString ?? UUID().uuidString
        return HermNotice(
            kind: kind, source: raw == "activity" ? .activity : .session,
            profileID: profile, sourceID: stable, eventID: identity, gatewayID: secondaryGatewaySettings?.id,
            gatewayInstanceID: secondaryGatewaySettings == nil ? nil : notificationInstanceID,
            executionGeneration: executionGeneration)
    }

    func notifyPendingDecision(_ type: String, owner: String) {
        if type == "approval.request", let pending = pendingApprovalsBySessionID[owner] {
            let notice = interruptionNotice(
                .approval, owner: owner, eventID: pending.responseTarget?.requestID,
                profileID: pending.profileID, executionGeneration: pending.responseTarget?.executionGeneration)
            if secondaryGatewaySettings != nil { interruptionCoordinator?.remoteDecisions.send(notice) }
            notify(
                title: pending.title, body: pending.detail, identifier: "approval:\(owner)",
                approvalRequestID: pending.responseTarget?.requestID, origin: notice)
        } else if type == "clarification.request" || type == "clarify.request",
            let pending = pendingClarificationsBySessionID[owner]
        {
            let notice = interruptionNotice(
                .clarification, owner: owner, eventID: pending.requestID, profileID: pending.profileID,
                executionGeneration: pending.responseTarget?.executionGeneration)
            if secondaryGatewaySettings != nil { interruptionCoordinator?.remoteDecisions.send(notice) }
            notify(
                title: notice.kind.title, body: pending.question, identifier: "clarification:\(owner)",
                replyRequestID: pending.batch.count > 1 || pending.multiSelect ? nil : pending.requestID,
                origin: notice)
        }
    }

    private var notificationDefaults: UserDefaults { secondaryGatewaySettings == nil ? defaults : .standard }

    var allowsCompletionBanner: Bool { notificationDefaults.bool(forKey: completionNotificationsKey) }

    func publishWorkflowNotice(_ notice: HermNotice, body: String, openURL: URL? = nil) {
        if interruptionCoordinator?.admit(notice, channel: .system) == false { return }
        guard HermNotificationPreferences.allows(notice, defaults: notificationDefaults) else { return }
        guard !isPopoverVisible, HermesAppRuntime.supportsUserNotifications else {
            playInAppAttentionSound(for: notice)
            return
        }
        let content = UNMutableNotificationContent()
        content.filterCriteria = ControlTowerNotificationPolicy.focusCriteria(for: notice)
        content.title = notice.kind.title
        content.categoryIdentifier = HermNotificationAction.activityCategory
        content.body = String(body.prefix(240))
        content.sound = HermNotificationPreferences.sound(defaults: notificationDefaults)
        if let gatewayID = notice.gatewayID {
            content.userInfo[HermNotificationAction.gatewayIDKey] = gatewayID
            content.userInfo[HermNotificationAction.workflowKey] = notice.source.rawValue
            content.userInfo[HermNotificationAction.resourceIDKey] = notice.sourceID
            content.userInfo[HermNotificationAction.profileIDKey] = notice.profileID
            content.userInfo[HermNotificationAction.boardKey] = notice.boardSlug
        }
        if let openURL, openURL.scheme == "https", openURL.host == "github.com" {
            content.userInfo["herm.open-pr"] = openURL.absoluteString
        }
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: notice.id, content: content, trigger: nil))
    }

    func notify(
        title: String, body: String, identifier: String, approvalRequestID: String? = nil,
        replyRequestID: String? = nil,
        origin: HermNotice? = nil
    ) {
        let kind: HermNotice.Kind =
            identifier.hasPrefix("completed:")
            ? .completion
            : identifier.hasPrefix("failure:")
                ? .failure : identifier.hasPrefix("approval:") ? .approval : .clarification
        let owner = identifier.split(separator: ":", maxSplits: 1).last.map(String.init)
        if secondaryGatewaySettings != nil, origin == nil, !identifier.hasPrefix("prompt:") { return }
        let notice = origin ?? interruptionNotice(kind, owner: owner)
        guard HermNotificationPreferences.allows(notice, defaults: notificationDefaults) else { return }
        if interruptionCoordinator?.admit(notice, channel: .system) == false { return }
        let showsBanner = HermNotificationAction.showsBanner(
            kind, popoverVisible: isPopoverVisible, appActive: NSApp?.isActive ?? false)
        // Spoken only where a banner would show, so an open Herm isn't talked over.
        if showsBanner { announceNoticeAloud(notice) }
        guard HermesAppRuntime.supportsUserNotifications, showsBanner else {
            playInAppAttentionSound(for: notice)
            return
        }
        let content = UNMutableNotificationContent()
        content.filterCriteria = ControlTowerNotificationPolicy.focusCriteria(for: notice)
        content.title = title
        content.body = String(body.prefix(240))
        content.sound = HermNotificationPreferences.sound(defaults: notificationDefaults)
        content.userInfo = [
            "attention_id": identifier,
            HermNotificationAction.gatewayIDKey: gatewaySettings.id,
            HermNotificationAction.sessionIDKey: notice.sourceID,
        ]
        if let profileID = notice.profileID {
            content.userInfo[HermNotificationAction.profileIDKey] = profileID
        }
        if approvalRequestID != nil || replyRequestID != nil,
            let target = sessionAttention[owner ?? ""]?.responseTarget
        {
            content.userInfo[HermNotificationAction.sessionIDKey] = target.sessionID
            content.userInfo[HermNotificationAction.profileIDKey] = target.profileID
        }
        if origin != nil, secondaryGatewaySettings != nil {
            content.userInfo[HermNotificationAction.runtimeInstanceKey] = notificationInstanceID.uuidString
        }
        content.categoryIdentifier = HermNotificationAction.activityCategory
        if kind == .approval, let approvalRequestID, !approvalRequestID.isEmpty {
            content.categoryIdentifier = HermNotificationAction.approvalCategory
            content.userInfo[HermNotificationAction.requestIDKey] = approvalRequestID
        } else if kind == .clarification, let replyRequestID, !replyRequestID.isEmpty {
            content.categoryIdentifier = HermNotificationAction.clarifyCategory
            content.userInfo[HermNotificationAction.requestIDKey] = replyRequestID
        }
        // A stable ID lets the on-device explanation below replace this banner in place.
        let requestIdentifier = notice.id
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: requestIdentifier, content: content, trigger: nil))
        guard kind == .approval, approvalRequestID != nil, defaults.bool(forKey: OnDeviceAssist.explainApprovalsKey)
        else { return }
        Task {
            guard let explanation = await OnDeviceAssist.explainApproval(title: title, detail: body),
                let updated = content.mutableCopy() as? UNMutableNotificationContent
            else { return }
            guard HermNotificationPreferences.allows(notice, defaults: notificationDefaults) else { return }
            updated.subtitle = "\(OnDeviceAssist.attribution) · may be inaccurate"
            updated.body = "\(explanation)\n\(content.body)"
            updated.sound = nil
            try? await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: requestIdentifier, content: updated, trigger: nil))
        }
    }

    private func playInAppAttentionSound(for notice: HermNotice) {
        guard notice.kind.blocking, HermNotificationPreferences.sound(defaults: notificationDefaults) != nil else {
            return
        }
        playAttentionSound()
    }
}

/// Banner buttons for approvals. The request ID rides in `userInfo` so a stale banner can only answer the exact request it announced.
enum HermNotificationAction {
    /// An open window hides the notch, so a request that waits on the user still gets a banner unless Herm is in front.
    static func showsBanner(_ kind: HermNotice.Kind, popoverVisible: Bool, appActive: Bool) -> Bool {
        !popoverVisible || ([.approval, .clarification].contains(kind) && !appActive)
    }
    static let activityCategory = "herm.activity"
    static let snooze = "herm.notifications.snooze"
    static let approvalCategory = "herm.approval"
    static let approve = "herm.approval.approve"
    static let deny = "herm.approval.deny"
    static let clarifyCategory = "herm.clarify"
    static let reply = "herm.clarify.reply"
    static let runtimeInstanceKey = "herm.notification.runtime"
    static let workflowKey = "herm.notification.workflow"
    static let resourceIDKey = "herm.notification.resource"
    static let boardKey = "herm.notification.board"
    static let gatewayIDKey = "herm.notification.gateway"
    static let sessionIDKey = "herm.notification.session"
    static let profileIDKey = "herm.notification.profile"
    static let requestIDKey = "approval_request_id"

    static var categories: Set<UNNotificationCategory> {
        let snoozeAction = UNNotificationAction(identifier: snooze, title: "Snooze alerts for 30 minutes", options: [])
        return [
            UNNotificationCategory(
                identifier: activityCategory, actions: [snoozeAction], intentIdentifiers: []),
            UNNotificationCategory(
                identifier: approvalCategory,
                actions: [
                    UNNotificationAction(identifier: approve, title: "Approve once", options: []),
                    UNNotificationAction(identifier: deny, title: "Deny", options: [.destructive]),
                    snoozeAction,
                ], intentIdentifiers: []),
            UNNotificationCategory(
                identifier: clarifyCategory,
                actions: [
                    UNTextInputNotificationAction(
                        identifier: reply, title: "Reply", options: [],
                        textInputButtonTitle: "Send", textInputPlaceholder: "Your answer"),
                    snoozeAction,
                ], intentIdentifiers: []),
        ]
    }

    static func choice(for actionIdentifier: String) -> String? {
        switch actionIdentifier {
        case approve: ApprovalChoice.once
        case deny: ApprovalChoice.deny
        default: nil
        }
    }
}

extension DockModel {
    /// Answers the approval a banner announced; a no-op once that request is no longer pending.
    func answerApproval(requestID: String, choice: String, sessionID: String? = nil, profileID: String? = nil) {
        guard
            let request = sessionAttention.values.compactMap(\.responseTarget).first(where: {
                $0.requestID == requestID
                    && (sessionID == nil
                        || (($0.sessionID == sessionID || rowSessionID($0.sessionID) == sessionID)
                            && $0.profileID == profileID))
            })
        else { return }
        answerAttention(request, choice: choice)
    }

    /// Answers a single-question clarification from a banner reply; a no-op once that request is no longer pending.
    func answerClarification(requestID: String, text: String, sessionID: String? = nil, profileID: String? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
            let request = sessionAttention.values.compactMap(\.responseTarget).first(where: {
                $0.requestID == requestID
                    && (sessionID == nil
                        || (($0.sessionID == sessionID || rowSessionID($0.sessionID) == sessionID)
                            && $0.profileID == profileID))
            })
        else { return }
        answerAttention(request, choice: text, freeText: true)
    }
}
