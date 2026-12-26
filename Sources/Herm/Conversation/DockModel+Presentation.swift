import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

extension DockModel {
    var dashboardPresentationChanges: AnyPublisher<Void, Never> {
        Publishers.MergeMany(
            Self.change($isHermesConnected), Self.change($isLoadingSessions), Self.change($currentSessionTitle),
            Self.change($sessionID), Self.change($sessionStorageID), Self.change($profileScopeID),
            Self.change($sessionProfileID),
            $sessionTranscriptPreview.map { $0 != nil }.removeDuplicates().dropFirst().map { _ in () }
                .eraseToAnyPublisher()
        ).debounce(for: .milliseconds(1), scheduler: DispatchQueue.main).eraseToAnyPublisher()
    }

    /// Inputs read by the workspace shell; chat activity is observed by its own leaves.
    func makeWorkspacePresentationChanges() -> AnyPublisher<Void, Never> {
        Publishers.MergeMany(workspacePresentationSources().map(\.publisher))
            .debounce(for: .milliseconds(1), scheduler: DispatchQueue.main).eraseToAnyPublisher()
    }

    /// Named so the performance recorder can say which input redrew the workspace.
    func workspacePresentationSources() -> [(name: String, publisher: AnyPublisher<Void, Never>)] {
        [
            ("status", Self.changed($status)),
            ("isHermesConnected", Self.changed($isHermesConnected)),
            ("hermesConnectionIssue", Self.changed($hermesConnectionIssue)),
            (
                "messages",
                $messages.combineLatest($voiceState)
                    .map { Self.workspaceMessageKey($0, voiceActive: $1 != .inactive) }
                    .removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher()
            ),
            (
                "transcriptPreview",
                $sessionTranscriptPreview.map { $0?.messages.isEmpty }.removeDuplicates().dropFirst()
                    .map { _ in () }.eraseToAnyPublisher()
            ),
            ("isSending", Self.changed($isSending)),
            ("approvalTitle", Self.changed($approvalTitle)),
            ("approvalText", Self.changed($approvalText)),
            ("approvalDetails", Self.changed($approvalDetails)),
            ("clarificationQuestion", Self.changed($clarificationQuestion)),
            ("clarificationChoices", Self.changed($clarificationChoices)),
            ("clarificationMultiSelect", Self.changed($clarificationMultiSelect)),
            ("clarificationProgress", Self.changed($clarificationProgress)),
            ("valuePrompt", Self.changed($valuePrompt)),
            ("isShowingSessions", Self.changed($isShowingSessions)),
            ("isLoadingSessions", Self.changed($isLoadingSessions)),
            ("deletingSessionID", Self.changed($deletingSessionID)),
            ("renamingSessionID", Self.changed($renamingSessionID)),
            ("updatingSessionVisibilityID", Self.changed($updatingSessionVisibilityID)),
            ("pinningSessionID", Self.changed($pinningSessionID)),
            ("isRestoringSession", Self.changed($isRestoringSession)),
            ("currentSessionTitle", Self.changed($currentSessionTitle)),
            ("isShowingReasoning", Self.changed($isShowingReasoning)),
            ("runtimeConfiguration", Self.changed($runtimeConfiguration)),
            ("runtimeModelOptions", Self.changed($runtimeModelOptions)),
            ("sessionModelOptionID", Self.changed($sessionModelOptionID)),
            ("defaultModelOptionID", Self.changed($defaultModelOptionID)),
            ("sessionModelValue", Self.changed($sessionModelValue)),
            ("isUpdatingSessionModel", Self.changed($isUpdatingSessionModel)),
            ("sessionReasoningVariant", Self.changed($sessionReasoningVariant)),
            ("isUpdatingSessionReasoning", Self.changed($isUpdatingSessionReasoning)),
            ("defaultReasoningVariant", Self.changed($defaultReasoningVariant)),
            ("draftReasoningVariant", Self.changed($draftReasoningVariant)),
            ("voiceState", Self.changed($voiceState)),
            ("voiceSpokenCaption", Self.changed($voiceSpokenCaption)),
            ("voiceRepliesEnabled", Self.changed($voiceRepliesEnabled)),
            ("isVoiceMicMuted", Self.changed($isVoiceMicMuted)),
            ("dismissedVoicePreviewTurn", Self.changed(voiceStage.$dismissedVoicePreviewTurn)),
            ("voiceRevealedTab", Self.changed(voiceStage.$voiceRevealedTab)),
            ("sessionID", Self.changed($sessionID)),
            ("sessionStorageID", Self.changed($sessionStorageID)),
            ("profileScopeID", Self.changed($profileScopeID)),
            ("profileScopeUnavailable", Self.changed($profileScopeUnavailable)),
            ("sessionProfileID", Self.changed($sessionProfileID)),
            ("activeBotProfileID", Self.changed($activeBotProfileID)),
            ("activeBotDisplayName", Self.changed($activeBotDisplayName)),
            ("defaultBotName", Self.changed($defaultBotName)),
            ("browserActivityID", Self.changed($browserActivityID)),
            (
                "unloadedNavigator",
                transcriptPresentationChanges.map { [weak self] in
                    self?.hasUnloadedNavigatorWithoutMessages ?? false
                }.prepend(hasUnloadedNavigatorWithoutMessages).removeDuplicates().dropFirst()
                    .map { _ in () }.eraseToAnyPublisher()
            ),
        ]
    }

    /// The session action menu reads display metadata for one row. Recency,
    /// working state and unread markers belong to the sidebar.
    func selectedSessionPresentationChanges(id: String?, profileID: String?) -> AnyPublisher<Void, Never> {
        guard let id else { return Empty().eraseToAnyPublisher() }
        let scope = profileScopeID
        let key = ProfileScopedID(profileID: profileID ?? scope, resourceID: id)
        func row(in rows: [HermesSession], index: Int?) -> HermesSession? {
            func matches(_ row: HermesSession) -> Bool {
                row.id == id && ProfileScopedID(profileID: row.profileID ?? scope, resourceID: row.id) == key
            }
            if let index, rows.indices.contains(index), matches(rows[index]) { return rows[index] }
            return rows.first(where: matches)
        }
        let selected = $sessions.combineLatest($allBotSessionsState).map { [weak self] recent, all in
            let scanned: [HermesSession]
            switch all {
            case .ready(let rows), .stale(let rows, _): scanned = rows
            default: scanned = []
            }
            let value =
                row(in: recent, index: self?.recentIndexByID[id])
                ?? row(in: scanned, index: self?.allBotIndexByID[id])
            return value.map { SelectedSessionMenuRow(title: $0.title, hidden: $0.isHidden) }
        }.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher()
        let pinned = $pinnedSessions.combineLatest(sidebarPinChanges.prepend(())).map { [weak self] pins, _ in
            guard let self else { return false }
            if key.profileID == Self.normalizedProfileID(scope), !awaitingScopedPinsAfterSwitch {
                return row(in: pins, index: pinnedIndexByID[id]) != nil
            }
            return knownProfilePins[key] != nil
        }.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher()
        return selected.merge(with: pinned).eraseToAnyPublisher()
    }

    private struct SelectedSessionMenuRow: Equatable {
        let title: String
        let hidden: Bool
    }

    /// What the session inspector itself reads; its tabs observe their own inputs.
    func makeInspectorPresentationChanges() -> AnyPublisher<Void, Never> {
        Publishers.MergeMany(
            Self.change($status), Self.change($sessionID), Self.change($sessionStorageID),
            Self.change($profileScopeID), Self.change($sessionProfileID), Self.change($currentSessionTitle),
            Self.change($sessionWorkspace), designDrafts.projectChanged.eraseToAnyPublisher()
        ).debounce(for: .milliseconds(1), scheduler: DispatchQueue.main).eraseToAnyPublisher()
    }

    /// Shell inputs represent values, not events. Replayed status, recurring
    /// reads and identical control snapshots must not invalidate the window.
    static func changed<Value: Equatable>(_ publisher: Published<Value>.Publisher) -> AnyPublisher<Void, Never> {
        publisher.removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher()
    }

    static func change<Value>(_ publisher: Published<Value>.Publisher) -> AnyPublisher<Void, Never> {
        publisher.dropFirst().map { _ in () }.eraseToAnyPublisher()
    }

    struct WorkspaceMessageKey: Equatable {
        let hasMessages: Bool
        let lastID: UUID?
        let lastIsError: Bool
        /// Streaming text only matters to the root while voice captions show it.
        let voiceText: String?
    }

    /// What the workspace shell reads from `messages`. Streaming tokens, tool
    /// events and history paging otherwise redraw the whole window per change.
    nonisolated static func workspaceMessageKey(_ messages: [ChatMessage], voiceActive: Bool) -> WorkspaceMessageKey {
        WorkspaceMessageKey(
            hasMessages: !messages.isEmpty,
            lastID: messages.last?.id,
            lastIsError: messages.last?.isError ?? false,
            voiceText: voiceActive ? messages.last?.text : nil
        )
    }

    nonisolated static func safeUserDiagnostic(_ raw: String) -> String {
        HermesDiagnosticsService.safeSummary(raw)
    }

    /// Invalidate at the canonical array mutation boundary, not by hashing
    /// the entire history again on each scroll or live-tail layout update.
    func appendChatMessage(_ message: ChatMessage) {
        let index = messages.count
        let pending = navigatorChangedRows
        messages.append(message)
        navigatorChangedRows = pending?.union([index])
    }

    func editChatMessage(at index: Int, _ edit: (inout ChatMessage) -> Void) {
        let pending = navigatorChangedRows
        edit(&messages[index])
        navigatorChangedRows = pending?.union([index])
    }

    var messageNavigatorKey: MessageNavigatorProjection.Key {
        .init(owner: transcriptPresentationID, sessionID: sessionID ?? "", revision: messageNavigatorRevision)
    }

    var previousMessageNavigator: MessageNavigatorProjection.Result? {
        let key = messageNavigatorKey
        guard let cached = cachedMessageNavigatorItems, cached.key.owner == key.owner,
            cached.key.sessionID == key.sessionID
        else { return nil }
        return cached
    }

    var messageNavigatorSnapshot: MessageNavigatorSnapshot {
        if let cached = previousMessageNavigator, cached.key == messageNavigatorKey { return cached.snapshot }
        let result = navigatorProjection().build()
        installMessageNavigator(result)
        return result.snapshot
    }

    func prepareMessageNavigator() async {
        let request = UncheckedTranscriptValue(value: navigatorProjection())
        let worker = Task.detached(priority: .userInitiated) { request.value.build() }
        let result = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        guard !Task.isCancelled, result.key == messageNavigatorKey else { return }
        installMessageNavigator(result)
    }

    private func navigatorProjection() -> MessageNavigatorProjection {
        .init(
            key: messageNavigatorKey, messages: messages, messagesRevision: messagesRevision,
            timeline: transcriptTimeline, timelineRevision: messageNavigatorTimelineRevision,
            seenRowIDs: hasUnloadedTranscript ? transcriptHistoryCursor?.seenRowIDs : nil,
            changes: navigatorChangedRows, prepend: lastTranscriptPrepend, previous: previousMessageNavigator)
    }

    private func installMessageNavigator(_ result: MessageNavigatorProjection.Result) {
        cachedMessageNavigatorItems = result
        navigatorChangedRows = []
    }

    var messageNavigatorItems: [MessageNavigatorItem] {
        messageNavigatorSnapshot.items
    }

    var hasNavigatorMessages: Bool { !messages.isEmpty || !unloadedTranscriptPrompts.isEmpty }

    private var hasUnloadedNavigatorWithoutMessages: Bool { messages.isEmpty && hasNavigatorMessages }

    /// Compatibility accessor over the composer's draft so send, steering,
    /// clarification, and external writers (voice transcripts, quick prompts)
    /// read and clear the same text the composer edits.
    var draft: String {
        get { composer.text }
        set { composer.text = newValue }
    }

    struct RedirectingPrompt {
        let runtimeSessionID: String
        var profileID: String?
        var correctionID: UUID?
        var completedTurns = 0
        var isQueuedByHermes = false
        var wasInterrupted = false
    }

    var hasQueuedOrRedirectingPrompt: Bool {
        !currentSessionQueuedPrompts.isEmpty
            || queuedPromptSessionID.map { redirectingPrompts[$0] != nil || queuedSubmissions[$0] != nil } == true
    }

    var currentSessionQueuedPrompts: [QueuedPrompt] {
        guard let queuedPromptSessionID else { return [] }
        return queuedPrompts.filter { $0.sessionID == queuedPromptSessionID }
    }

    /// Approval requests arrive on the shared gateway stream, including while
    /// another conversation is selected. Retain the latest unresolved request
    /// by Hermes session identity and project only the selected session here.
    /// This is intentionally process-local: Hermes remains the authority after
    /// a runtime restart, so stale approval payloads are never restored from disk.
    struct PendingApproval: Equatable {
        let title: String
        let detail: String
        let presentation: ApprovalPresentation
        let responseTarget: AttentionRequest?
        let serverRequestID: String?
        let profileID: String?
    }

    struct PendingClarification: Equatable {
        let question: String
        let choices: [String]
        let requestID: String?
        var multiSelect = false
        /// Batch clarify: every question, and the answers Hermes has already locked.
        var batch: [ClarifyQuestion] = []
        var lockedAnswers: [String: String] = [:]
        var responseTarget: AttentionRequest? = nil
        var profileID: String? = nil

        var current: ClarifyQuestion? { batch.first { lockedAnswers[$0.id] == nil } }
        var remainingCount: Int { batch.filter { lockedAnswers[$0.id] == nil }.count }
        /// Choices live on the in-chat answer card, not in the transcript.
        var transcriptText: String { current?.question ?? question }
    }

    struct SessionAttention: Equatable {
        let status: SidebarSessionStatus
        let summary: String
        let requestID: String?
        /// Answers the notch can send without opening the chat; empty when it must open.
        var choices: [String] = []
        var responseTarget: AttentionRequest? = nil
        var profileID: String? = nil
    }

    func refreshSessionAttention() {
        var requests = pendingClarificationsBySessionID.mapValues {
            SessionAttention(
                status: .needsClarification, summary: String($0.transcriptText.prefix(180)), requestID: $0.requestID,
                choices: $0.batch.count > 1 || $0.multiSelect ? [] : $0.choices,
                responseTarget: $0.responseTarget, profileID: $0.profileID)
        }
        for (id, approval) in pendingApprovalsBySessionID {
            let what = approval.detail.isEmpty ? approval.title : "\(approval.title): \(approval.detail)"
            requests[id] = SessionAttention(
                status: .needsApproval, summary: String(what.prefix(180)),
                requestID: approval.presentation.requestID,
                choices: [ApprovalChoice.once, ApprovalChoice.deny], responseTarget: approval.responseTarget,
                profileID: approval.profileID)
        }
        // Never copy a command, field name, login, or response into shared surfaces.
        if let owner = sessionID, promptSessionIDs.contains(owner), requests[owner] == nil,
            let id = valuePrompt?.requestID ?? desktopInteractions.pendingRequestID
        {
            requests[owner] = SessionAttention(
                status: .needsInput, summary: "Open the chat to provide input.", requestID: id,
                profileID: sessionProfileID ?? profileScopeID ?? "default")
        }
        let liveRequests = Set(requests.values.compactMap(\.responseTarget))
        let answers = attentionAnswers.filter { liveRequests.contains($0.key) }
        if answers != attentionAnswers { attentionAnswers = answers }
        if requests != sessionAttention { sessionAttention = requests }
        pendingPromptChanges.send()
    }

    func currentAttention(in requests: [String: SessionAttention]) -> SessionAttention? {
        promptSessionIDs.compactMap { requests[$0] }.filter {
            $0.ownerProfileID == nil || isCurrentApprovalProfile($0.ownerProfileID)
        }.max {
            SessionAttentionPolicy.priority($0.status) < SessionAttentionPolicy.priority($1.status)
        }
    }

    func indexedAttention(_ requests: [String: SessionAttention]) -> [String: SessionAttention] {
        Dictionary(
            requests.map { (rowSessionID($0.key), $0.value) },
            uniquingKeysWith: { first, second in
                SessionAttentionPolicy.priority(first.status) >= SessionAttentionPolicy.priority(second.status)
                    ? first : second
            })
    }

    func sidebarPrompts(_ requests: [String: SessionAttention]) -> [ProfileScopedID: SidebarSessionStatus] {
        var result: [ProfileScopedID: SidebarSessionStatus] = [:]
        for (owner, request) in requests {
            let runtimeID = request.responseTarget?.sessionID ?? owner
            guard
                let profileID = request.ownerProfileID
                    ?? quickSessionOwners[runtimeID]?.profileID
                    ?? (promptSessionIDs.contains(runtimeID) ? sessionProfileID ?? profileScopeID ?? "default" : nil)
            else { continue }
            let key = ProfileScopedID(profileID: profileID, resourceID: rowSessionID(runtimeID))
            result[key] = SessionAttentionPolicy.preferred(result[key] ?? .none, request.status)
        }
        return result
    }

    var agentRecognitionName: String {
        if let name = defaultBotName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let name = runtimeConfiguration?.agentName,
            !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return name
        }
        return "Herm"
    }

    var workflowSession: HermesSession? {
        navigationSessionID.map {
            HermesSession(
                id: $0, profileID: sessionProfileID, title: currentSessionTitle ?? "Session", preview: "",
                startedAt: nil, messageCount: 0, source: HermesFeatureIDs.sessionSource)
        }
    }

    /// The rail subscribes only to fields it renders. Keeping this publisher
    /// separate from `objectWillChange` prevents transcript deltas and other
    /// workspace activity from invalidating the navigation projection.
    var sidebarPresentationChanges: AnyPublisher<Void, Never> {
        let changes: [AnyPublisher<Void, Never>] = [
            $sessionID.map { _ in () }.eraseToAnyPublisher(),
            $sessionProfileID.map { _ in () }.eraseToAnyPublisher(),
            $sessionStorageID.map { _ in () }.eraseToAnyPublisher(),
            $activeBotProfileID.map { _ in () }.eraseToAnyPublisher(),
            kanbanAttributionChanges.eraseToAnyPublisher(),
            $profileScopeID.map { _ in () }.eraseToAnyPublisher(),
            $runtimeConfiguration.map { _ in () }.eraseToAnyPublisher(),
            $status.map { _ in () }.eraseToAnyPublisher(),
            $sessionAttention.map { _ in () }.eraseToAnyPublisher(),
            $isSending.map { _ in () }.eraseToAnyPublisher(),
            $sessions.map { _ in () }.eraseToAnyPublisher(),
            $sessionProjectionState.map { _ in () }.eraseToAnyPublisher(),
            $isLoadingSessions.map { _ in () }.eraseToAnyPublisher(),
            $deletingSessionID.map { _ in () }.eraseToAnyPublisher(),
            $renamingSessionID.map { _ in () }.eraseToAnyPublisher(),
            $updatingSessionVisibilityID.map { _ in () }.eraseToAnyPublisher(),
            $pinnedSessions.map { _ in () }.eraseToAnyPublisher(),
            $pinningSessionID.map { _ in () }.eraseToAnyPublisher(),
            $isCreatingSession.map { _ in () }.eraseToAnyPublisher(),
            $allBotSessionsState.map { _ in () }.eraseToAnyPublisher(),
            sidebarPinChanges.eraseToAnyPublisher(),
        ]
        return Publishers.MergeMany(changes).eraseToAnyPublisher()
    }

    @MainActor
    final class InFlightBotActivity {
        let activityID: String
        let originSessionID: String
        let botID: String
        private(set) var botChatSessionID: String?
        var clarificationRequestID: String?
        var mood: BotMood?
        var replyText = ""
        private(set) var submissionStarted: Bool

        init(
            activityID: String, originSessionID: String, botID: String, botChatSessionID: String?,
            clarificationRequestID: String? = nil, submissionStarted: Bool = false
        ) {
            self.activityID = activityID
            self.originSessionID = originSessionID
            self.botID = botID
            self.botChatSessionID = botChatSessionID
            self.clarificationRequestID = clarificationRequestID
            self.submissionStarted = submissionStarted
        }

        func bind(to sessionID: String) -> Bool {
            let ownerChanged = botChatSessionID != sessionID
            if ownerChanged { mood = nil }
            botChatSessionID = sessionID
            submissionStarted = true
            return ownerChanged
        }
    }

    /// Every id the open chat answers to: runtime alias, stored row, and the
    /// id it was opened by.
    var currentSessionIDs: Set<String> {
        Set([sessionID, sessionStorageID, kanbanAttributionSessionID].compactMap { $0 })
    }

    /// The shared lookup title is not evidence that a request belongs to this Bot Chat.
    var promptSessionIDs: Set<String> {
        guard sessionID != nil else { return [] }
        return currentSessionIDs.subtracting([BotService.canonicalBotChatTitle, ""])
    }

    /// Maps the open chat's runtime alias onto its stored row id.
    func rowSessionID(_ id: String) -> String {
        quickSessionOwners[id]?.sessionID
            ?? (id == sessionID ? (sessionStorageID ?? id) : storageIDsByRuntimeID[id] ?? id)
    }

    var kanbanSessionID: String? {
        Self.kanbanAttributionID(
            requestedSessionID: kanbanAttributionSessionID,
            runtimeID: sessionID,
            storageID: sessionStorageID
        )
    }

    private var kanbanEvidenceStamp: SessionKanbanEvidence.Stamp {
        let aliases = Set(
            botActivitySessionIDs.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty })
        return .init(
            archives: Dictionary(
                uniqueKeysWithValues: aliases.map { alias in
                    (alias, botActivityIndex.revisions[alias, default: 0])
                }),
            archiveEpoch: botActivityArchiveEpoch, activity: kanbanEvidenceRevision, messages: messagesRevision)
    }

    func captureKanbanEvidence() -> SessionKanbanEvidence {
        let stamp = kanbanEvidenceStamp
        return SessionKanbanEvidence(
            stamp: stamp, observed: stamp.archives.keys.map { observedKanbanTaskIDsBySessionID[$0] ?? [] },
            archives: stamp.archives.keys.map { botActivityBySessionID[$0] ?? [] },
            activities: agentActivities, calls: activeToolCalls, events: recentEvents,
            messages: UncheckedTranscriptValue(value: messages))
    }

    /// Exact task associations for the selected session, including restored activity.
    var observedKanbanTaskIDs: [String] {
        if let cachedKanbanEvidence, cachedKanbanEvidence.stamp == kanbanEvidenceStamp {
            return cachedKanbanEvidence.ids
        }
        let evidence = captureKanbanEvidence()
        let ids = evidence.resolve()
        if !Task.isCancelled { cachedKanbanEvidence = (evidence.stamp, ids) }
        return ids
    }

    func resolveKanbanEvidence(_ evidence: SessionKanbanEvidence) async -> [String] {
        if let cachedKanbanEvidence, cachedKanbanEvidence.stamp == evidence.stamp {
            return cachedKanbanEvidence.ids
        }
        let worker = Task.detached(priority: .utility) { evidence.resolve() }
        let ids = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        if !Task.isCancelled, evidence.stamp == kanbanEvidenceStamp {
            cachedKanbanEvidence = (evidence.stamp, ids)
        }
        return ids
    }

    var botActivitySessionIDs: [String?] {
        [sessionID, sessionStorageID, kanbanAttributionSessionID, kanbanSessionID]
    }

    /// Presentation-only union for the agent list and pipeline. Hermes'
    /// `delegation.status.active` owns liveness; cached agents are retained as
    /// completed history so a finished delegation remains inspectable without
    /// falsely animating as current work.
    /// The open session's plan, unless a later prompt moved past it.
    var currentTodoPlan: TodoPlan? {
        guard let plan = todoPlan, currentSessionIDs.contains(plan.sessionID) else { return nil }
        return plan.isCurrent(latestPromptAt: Self.latestPlanPrompt(messages)) ? plan : nil
    }

    var latestPlanPromptChanges: AnyPublisher<Void, Never> {
        $messages.map(Self.latestPlanPrompt).removeDuplicates().dropFirst().map { _ in () }.eraseToAnyPublisher()
    }

    nonisolated private static func latestPlanPrompt(_ messages: [ChatMessage]) -> Date? {
        messages.last { $0.role == .user && !$0.isSteering }?.timestamp
    }

    var currentSessionBackgroundTasks: [HermesBackgroundTask] {
        guard let sessionID, !sessionID.isEmpty else { return [] }
        return backgroundTasks.filter { $0.parentSessionID == sessionID }
    }

    var displayedSubagents: [HermesSubagent] {
        let liveIDs = Set(activeSubagents.map(\.id))
        let historical =
            sessionAgents
            .filter { !liveIDs.contains($0.id) }
            .map { agent -> HermesSubagent in
                guard !Self.isTerminalAgentStatus(agent.status) else { return agent }
                var completed = agent
                completed.status = "complete"
                return completed
            }
        return activeSubagents + historical
    }

    /// Goal and loop state only while it is current and owned by this session.
    var currentSessionControl: HermesSessionControl? {
        guard let sessionID, !sessionControlStale,
            sessionControlOwner
                == sessionControlKey(sessionID: sessionID, profileID: sessionProfileID ?? profileScopeID)
        else { return nil }
        return sessionControl
    }

    var currentBotActivity: [BotActivityRecord] {
        guard let id = sessionStorageID ?? sessionID else { return [] }
        return (botActivityBySessionID[id] ?? []).sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Workers each visible call started, or stopped, steered or continued by ID.
    func workers(for calls: @autoclosure () -> [ActiveToolCall]) -> [String: [HermesSubagent]] {
        guard !activeSubagents.isEmpty || !sessionAgents.isEmpty else { return [:] }
        let calls = calls()
        // Most chats with saved workers have none in the rows on screen; `displayedSubagents` copies them all.
        guard !calls.isEmpty else { return [:] }
        let callIDs = Set(calls.map(\.id))
        let reported = calls.contains {
            $0.startedSubagentIDs?.isEmpty == false || $0.startedSubagentGoals?.isEmpty == false
                || $0.managedSubagent != nil
        }
        if !reported && !hasSpawnedWorker(for: callIDs) { return [:] }
        let displayed = displayedSubagents
        var result = startedWorkers(for: calls, displayed: displayed)
        let named = Set(result.values.joined().map(\.id))
        let spawned = Self.spawnedWorkers(displayed, for: callIDs)
        for (callID, workers) in spawned where result[callID] == nil {
            let unnamed = workers.filter { !named.contains($0.id) }
            if !unnamed.isEmpty { result[callID] = unnamed }
        }
        let managing = calls.compactMap { call in call.managedSubagent.map { (call.id, $0.id) } }
        guard !managing.isEmpty else { return result }
        let byID = Dictionary(displayed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (callID, workerID) in managing where result[callID] == nil {
            if let worker = byID[workerID] { result[callID] = [worker] }
        }
        return result
    }

    /// Workers matched from what each call's result reported: their IDs, or for an older Hermes
    /// an assignment that exactly one call and one worker share.
    private func startedWorkers(
        for calls: [ActiveToolCall], displayed: [HermesSubagent]
    ) -> [String: [HermesSubagent]] {
        guard calls.contains(where: { $0.startedSubagentIDs != nil || $0.startedSubagentGoals != nil }) else {
            return [:]
        }
        let byID = Dictionary(displayed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [String: [HermesSubagent]] = [:]
        for call in calls {
            let workers = (call.startedSubagentIDs ?? []).compactMap { byID[$0] }
            if !workers.isEmpty { result[call.id] = workers }
        }
        let pending = calls.filter { $0.startedSubagentGoals != nil }
        guard !pending.isEmpty else { return result }
        let named = Set(calls.flatMap { $0.startedSubagentIDs ?? [] })
        let unlinked = Dictionary(
            grouping: displayed.filter { $0.spawnCallID == nil && !named.contains($0.id) },
            by: { ActiveToolCall.assignmentKey($0.goal) })
        let uses = Dictionary(pending.flatMap { $0.startedSubagentGoals ?? [] }.map { ($0, 1) }, uniquingKeysWith: +)
        for call in pending {
            let workers = (call.startedSubagentGoals ?? []).compactMap { goal -> HermesSubagent? in
                guard uses[goal] == 1, let matches = unlinked[goal], matches.count == 1 else { return nil }
                return matches[0]
            }
            if !workers.isEmpty { result[call.id] = workers }
        }
        return result
    }

    private func hasSpawnedWorker(for ids: Set<String>) -> Bool {
        func matches(_ agent: HermesSubagent) -> Bool { agent.spawnCallID.map(ids.contains) == true }
        return activeSubagents.contains(where: matches) || sessionAgents.contains(where: matches)
    }

    /// Workers grouped by the visible tool call that started them.
    func spawnedWorkers(for callIDs: @autoclosure () -> Set<String>) -> [String: [HermesSubagent]] {
        guard
            activeSubagents.contains(where: { $0.spawnCallID != nil })
                || sessionAgents.contains(where: { $0.spawnCallID != nil })
        else { return [:] }
        return Self.spawnedWorkers(displayedSubagents, for: callIDs())
    }

    private static func spawnedWorkers(
        _ displayed: [HermesSubagent], for callIDs: Set<String>
    ) -> [String: [HermesSubagent]] {
        let linked = displayed.filter { $0.spawnCallID.map(callIDs.contains) == true }
        return Dictionary(grouping: linked) { $0.spawnCallID ?? "" }
    }

    var agentPresentationSnapshot: AgentPresentationSnapshot {
        let displayed = displayedSubagents
        let inputs = (displayed, agentActivities, activeToolCalls)
        if let cachedAgentSnapshot,
            let cachedAgentSnapshotInputs,
            cachedAgentSnapshotInputs.0 == inputs.0,
            cachedAgentSnapshotInputs.1 == inputs.1,
            cachedAgentSnapshotInputs.2 == inputs.2
        {
            return cachedAgentSnapshot
        }
        let pipeline = AgentActivityPresentation.pipeline(
            activities: agentActivities,
            toolCalls: activeToolCalls,
            subagents: displayed
        )
        var counts: [String: Int] = [:]
        for activity in agentActivities {
            if let agentID = activity.agentID { counts[agentID, default: 0] += 1 }
        }
        let snapshot = AgentPresentationSnapshot(
            displayedSubagents: displayed,
            pipeline: pipeline,
            activityCountsByAgentID: counts,
            activeAgentIDs: Set(
                activeSubagents.filter { AgentActivityPresentation.isActiveStatus($0.status) }.map(\.id)),
            revision: agentSnapshotRevision &+ 1
        )
        agentSnapshotRevision &+= 1
        cachedAgentSnapshotInputs = inputs
        cachedAgentSnapshot = snapshot
        return snapshot
    }
}

/// Captures copy-on-write collections from the requested session before a refresh suspends.
struct SessionKanbanEvidence: Sendable {
    struct Stamp: Equatable, Sendable {
        let archives: [String: UInt64]
        let archiveEpoch: UInt64
        let activity: UInt64
        let messages: UInt64
    }

    let stamp: Stamp
    let observed: [Set<String>]
    let archives: [[BotActivityRecord]]
    let activities: [AgentActivity]
    let calls: [ActiveToolCall]
    let events: [AgentEvent]
    let messages: UncheckedTranscriptValue<[ChatMessage]>

    func resolve() -> [String] {
        var ids = Set(observed.joined())
        for archive in archives {
            let references = archive.filter(\.isKanbanReference)
            // Earlier archives stored every ID from a listing with the same timestamp.
            let counts = Dictionary(grouping: references) { Int($0.createdAt.timeIntervalSince1970) }
            for reference in references where counts[Int(reference.createdAt.timeIntervalSince1970)]?.count == 1 {
                // Older receipts may carry a branch suffix after the card ID.
                if let id = reference.linkedCardID.flatMap({ DockModel.kanbanCardReference(in: $0) }) { ids.insert(id) }
            }
        }

        let texts = activities.map(\.text) + calls.map { $0.input + " " + $0.context } + events.map(\.detail)
        for text in texts where text.localizedCaseInsensitiveContains("kanban") {
            guard !Task.isCancelled else { return [] }
            ids.formUnion(DockModel.kanbanCommandReferences(in: text))
        }
        ids.formUnion(messages.value.lazy.compactMap(\.kanbanNotice?.taskID))
        return ids.sorted()
    }
}
