import AppKit
import Combine
import Foundation

/// A disposable projection of Hermes-owned messages. Equality never walks body
/// text or image bytes, and descriptors are built only for the mounted window.
struct ConversationTranscriptSnapshot: Equatable {
    struct Row: Equatable {
        let index: Int
        let message: ChatMessage
        var changes: [ConversationChangeSummary.File] = []
        static func == (lhs: Self, rhs: Self) -> Bool {
            let a = lhs.message
            let b = rhs.message
            return lhs.index == rhs.index && lhs.changes == rhs.changes && a.id == b.id
                && a.contentRevision == b.contentRevision
                && a.role == b.role && a.restoredImageURLs == b.restoredImageURLs
                && a.images.map(ObjectIdentifier.init) == b.images.map(ObjectIdentifier.init)
                && a.timestamp == b.timestamp && a.modelName == b.modelName && a.responseRoute == b.responseRoute
                && a.responseDuration == b.responseDuration && a.tokenCount == b.tokenCount
                && a.isSteering == b.isSteering && a.steeringStatus == b.steeringStatus && a.isError == b.isError
                && a.botProfileID == b.botProfileID && a.botDisplayName == b.botDisplayName
                && a.botMentions == b.botMentions
                && a.activity == b.activity && a.kanbanNotice == b.kanbanNotice && a.systemEvent == b.systemEvent
                && a.isBotHandoffReply == b.isBotHandoffReply && a.peerBotReceipt == b.peerBotReceipt
                && a.reactions == b.reactions
        }
    }

    struct Context: Equatable {
        let status: HermesStatus
        let streamingID: UUID?
        let streamingActivity: [ActiveToolCall]
        let streamingPhase: ConversationActivityPhase
        let streamingStartedAt: Date?
        let activeBotID: String?
        let sessionProfileID: String?
        let compactingID: String?
        let approval: ApprovalPresentation?
        let approvalTitle: String?
        let approvalText: String?
        let respondingToApproval: Bool
        let conversationApproval: ConversationApproval?
        let approvalAnswer: AttentionAnswerState?
        let clarification: String?
        let choices: [String]
        let multiSelect: Bool
        let clarificationProgress: String?
        let clarificationRequestID: String?
        let respondingToClarification: Bool
        let desktopCardRequest: HermesDesktopCardRequest?
        let connectionOperation: HermesConnectionOperation?
        let valuePrompt: ValuePrompt?
        let valuePromptError: String?
        let respondingToValuePrompt: Bool
        let restoring: Bool
        let actionsReady: Bool
        let dispatches: [String: BotActivityRecord]
        let workers: [String: [HermesSubagent]]
        let workingBots: [BotActivityRecord]
        let mentions: [BotActivityRecord]
        let mentionMoods: [String: BotMood]
        let botSteps: [String: String]
        let rosterRevision: Int
        let selectedProfileID: String?
        let pinSupport: Bool
        let pinnedIDs: Set<String>
        let pinnedRows: Set<Int>
        let storedReferences: [UUID: StoredMessageReference]
        let updatingPin: Int?
        let pendingActions: [UUID: ConversationMessageActionKind]
        let speakingID: UUID?
        let historyLoading: Bool
        let latestRequest: Int
        let deliveryStates: [UUID: MessageDeliveryStatus]
        let deletableQueuedMessages: Set<UUID>
        let deliveryChecking: Bool
        let deliveryCheckNote: String?
        let deliveryCheckAvailable: Bool
        let deliveryResendAvailable: Bool

        var dispatchMoods: [String: BotMood] {
            Dictionary(
                workingBots.map { ($0.botID, BotMood(activity: $0.state)) }, uniquingKeysWith: { first, _ in first })
        }

        func streamingCrew(botsByID: [String: BotSummary]) -> [BotSummary] {
            var seen = Set<String>()
            return (mentions + workingBots).compactMap { record in
                seen.insert(record.botID).inserted ? botsByID[record.botID] : nil
            }
        }
    }

    let sessionID: String?
    let layoutSessionID: String?
    let isPreview: Bool
    let unreadDividerMessageID: UUID?
    let layoutGeneration: UInt64
    let messageCount: Int
    let nearbyStart: Int
    let nearbyMessages: [ChatMessage]
    let range: Range<Int>
    let rows: [Row]
    let context: Context
    let prepend: TranscriptHistoryPrepend?
    let navigator: MessageNavigatorSnapshot
    let navigatorCount: Int
    let hasEarlierHistory: Bool
    var navigatorItems: [MessageNavigatorItem] { navigator.items }

    func nearbyMessage(at index: Int) -> ChatMessage? {
        let offset = index - nearbyStart
        return nearbyMessages.indices.contains(offset) ? nearbyMessages[offset] : nil
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sessionID == rhs.sessionID && lhs.layoutSessionID == rhs.layoutSessionID && lhs.isPreview == rhs.isPreview
            && lhs.unreadDividerMessageID == rhs.unreadDividerMessageID
            && lhs.layoutGeneration == rhs.layoutGeneration
            && lhs.messageCount == rhs.messageCount && lhs.nearbyStart == rhs.nearbyStart
            && lhs.nearbyMessages.elementsEqual(
                rhs.nearbyMessages,
                by: {
                    $0.id == $1.id && $0.contentRevision == $1.contentRevision
                })
            && lhs.range == rhs.range && lhs.rows == rhs.rows && lhs.context == rhs.context
            && lhs.prepend == rhs.prepend && lhs.navigator === rhs.navigator && lhs.navigatorCount == rhs.navigatorCount
            && lhs.hasEarlierHistory == rhs.hasEarlierHistory
    }
}

/// Subscribe to transcript-specific publishers, never objectWillChange. A
/// run-loop coalescer reads canonical values after Published's willSet delivery.
@MainActor
final class ConversationTranscriptSource: ObservableObject {
    @Published private(set) var snapshot: ConversationTranscriptSnapshot
    private(set) var versions = ReplyVersions()
    private(set) var publicationCount = 0
    private(set) var evaluationCount = 0
    var rowProjectionCount: Int { mountedRows.buildCount }
    var turnInputCount: Int { mountedRows.turnInputCount }
    private let mountedRows = MountedRows()
    private let model: DockModel
    private let bots: BotModeModel
    private let actions: ConversationMessageActionState
    private let voice: VoiceOutput
    let coordinator: ConversationTranscriptCoordinator
    private var subscriptions: Set<AnyCancellable> = []
    private var refreshScheduled = false
    private var needsNavigator: Bool
    private var navigatorTask: Task<Void, Never>?
    private var navigatorTaskKey: MessageNavigatorProjection.Key?
    private var needsTimeline = false
    private var holdingPrefetch = false
    private var heldMeasurementContext: NativeMarkdownDocumentContainerView.MeasurementContext?
    private var isActive = true
    private var showingPreview = false
    private let workerRefreshHold = DockScrollRedrawHold()
    let markdownPrefetch = ConversationMarkdownPrefetch()

    @MainActor
    private final class MountedRows {
        typealias Input = [ConversationChangeSummary.Input]
        typealias Files = [ConversationChangeSummary.File]

        struct Key: Equatable {
            let sessionID: String?
            let revision: UInt64
            let preview: MessageNavigatorSnapshot?
            let range: Range<Int>
            let nearby: Range<Int>
            let streamingID: UUID?

            static func == (lhs: Self, rhs: Self) -> Bool {
                lhs.range == rhs.range && lhs.nearby == rhs.nearby && lhs.hasSameContent(as: rhs)
            }

            func hasSameContent(as other: Self) -> Bool {
                sessionID == other.sessionID && revision == other.revision && preview === other.preview
                    && streamingID == other.streamingID
            }
        }

        private var key: Key?
        private var rows: [ConversationTranscriptSnapshot.Row] = []
        private var inputs: [Int: Input] = [:]
        private var prepared: [Input: Files] = [:]
        private var preparation: Task<Void, Never>?
        var onPrepared: (() -> Void)?
        private(set) var buildCount = 0
        private(set) var turnInputCount = 0

        deinit { preparation?.cancel() }

        func cancelPreparation() {
            // A hidden pane already retains its rows. Keep the validated key
            // unless a cancelled summary needs to restart on the next refresh.
            guard let preparation else { return }
            preparation.cancel()
            self.preparation = nil
            key = nil
        }

        func isPrepared(at index: Int) -> Bool {
            inputs[index].map { prepared[$0] != nil } ?? true
        }

        func project(_ messages: [ChatMessage], key: Key) -> [ConversationTranscriptSnapshot.Row] {
            guard self.key != key else { return rows }
            if let current = self.key, current.sessionID != key.sessionID || current.preview !== key.preview {
                cancelPreparation()
            }
            // A window shift changes only its outer edges. A known empty
            // result is reusable too, including for long runs of tool rows.
            let previous = self.key.flatMap { $0.hasSameContent(as: key) ? $0.nearby : nil }
            self.key = key
            buildCount += 1
            let nearby = key.nearby
            inputs = previous == nil ? [:] : inputs.filter { nearby.contains($0.key) }
            for index in nearby where previous?.contains(index) != true {
                turnInputCount += 1
                let input = ConversationChangeSummary.turnInput(
                    messages: messages, at: index, streamingID: key.streamingID)
                if !input.isEmpty { inputs[index] = input }
            }
            rows = key.range.map { index in
                .init(
                    index: index, message: messages[index],
                    changes: inputs[index].flatMap { prepared[$0] } ?? [])
            }
            prepareMissing()
            return rows
        }

        private func prepareMissing() {
            guard preparation == nil else { return }
            let needed = Set(inputs.values.filter { prepared[$0] == nil })
            guard !needed.isEmpty else { return }
            preparation = Task { [weak self] in
                let worker = Task.detached(priority: .userInitiated) {
                    var result: [Input: Files] = [:]
                    for input in needed {
                        guard !Task.isCancelled else { break }
                        result[input] = ConversationChangeSummary.files(for: input)
                    }
                    return result
                }
                let result = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard let self, !Task.isCancelled else { return }
                preparation = nil
                // Keep the current viewport and lookahead even when a far jump exhausts the cache.
                if prepared.count + result.count > 128 {
                    let retained = Set(inputs.values)
                    prepared = prepared.filter { retained.contains($0.key) }
                }
                prepared.merge(result) { existing, _ in existing }
                key = nil
                onPrepared?()
            }
        }
    }

    init(
        model: DockModel, bots: BotModeModel, actions: ConversationMessageActionState,
        voice: VoiceOutput, coordinator: ConversationTranscriptCoordinator, needsNavigator: Bool = true
    ) {
        self.model = model
        self.bots = bots
        self.actions = actions
        self.voice = voice
        self.coordinator = coordinator
        self.needsNavigator = needsNavigator
        showingPreview = model.sessionTranscriptPreview != nil
        coordinator.synchronize(model: model)
        coordinator.positionAtOpeningUnread(model: model)
        snapshot = Self.makeSnapshot(
            model: model, bots: bots, actions: actions, voice: voice,
            messages: coordinator.openingMessages(model: model), range: coordinator.mountedRange,
            generation: coordinator.generation,
            navigator: Self.readyNavigator(model, demanded: needsNavigator), mountedRows: mountedRows)
        mountedRows.onPrepared = { [weak self] in
            guard let self, isActive else { return }
            refresh()
            coordinator.retryPreparedPage()
        }
        coordinator.onTailSettled = { [weak self] in
            guard let self,
                self.model.messages.count > TranscriptHistoryPaging.conversationRetainedMessageLimit
            else { return }
            let generation = self.model.sessionResumeGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isActive, self.coordinator.presentation.isAtBottom,
                    self.model.sessionResumeGeneration == generation,
                    self.coordinator.sessionID == self.model.transcriptPresentationID
                else { return }
                self.model.releaseOlderTranscriptAtTail()
                self.model.scheduleLiveTranscriptRetention()
            }
        }
        coordinator.onAcceptedLayout = { [weak self] sessionID in
            guard let self, self.model.transcriptPresentationID == sessionID,
                self.snapshot.layoutSessionID == sessionID,
                self.snapshot.isPreview == (self.model.sessionTranscriptPreview != nil)
            else { return }
            self.model.recordSessionSwitchLayout()
        }
        coordinator.pageReadiness = { [weak self] range, direction in
            self?.pageReadiness(range, direction: direction)
                ?? ConversationPageReadiness(count: range.count, preparedPage: nil)
        }
        coordinator.onPreparationCancelled = { [weak self] in
            self?.holdingPrefetch = false
            self?.heldMeasurementContext = nil
            self?.markdownPrefetch.cancelRequest()
        }
        coordinator.onPreparationInvalidated = { [weak self] in
            self?.markdownPrefetch.cancel()
        }
        markdownPrefetch.onProgress = { [weak self] in
            guard let self, self.isActive else { return }
            self.coordinator.retryPreparedPage()
        }
        observe(model.$messages)
        observe(model.$pendingSessionSends)
        model.$deliveryChecksInFlight.dropFirst().sink { [weak self] checks in
            guard let self, checks.contains(model.composerDraftKey) != snapshot.context.deliveryChecking else { return }
            scheduleRefresh()
        }.store(in: &subscriptions)
        model.$deliveryCheckNotes.dropFirst().sink { [weak self] notes in
            guard let self, notes[model.composerDraftKey] != snapshot.context.deliveryCheckNote else { return }
            scheduleRefresh()
        }.store(in: &subscriptions)
        observe(model.$sessionTranscriptPreview)
        observe(model.$sessionTranscriptLoadState)
        observe(model.$unreadDividerMessageID)
        observe(model.$sessionID)
        observe(model.$sessionStorageID)
        observe(model.$status)
        observe(model.$activeBotProfileID)
        observe(model.$sessionProfileID)
        observe(model.$profileScopeID)
        observe(model.$compactingSessionID)
        model.activityPresentation.$revision.dropFirst().sink { [weak self] _ in
            guard let self else { return }
            if hasVisibleActivityChanges {
                scheduleRefresh()
            } else if isActive, !snapshot.isPreview,
                !snapshot.context.workers.isEmpty || !model.activeSubagents.isEmpty || !model.sessionAgents.isEmpty,
                !snapshot.context.streamingActivity.isEmpty
                    || snapshot.rows.contains(where: { !$0.message.activity.isEmpty })
            {
                // Worker progress can wait for the reader to stop scrolling.
                workerRefreshHold.run(in: coordinator.controller.clipView?.window) { [weak self] in
                    guard let self, hasVisibleWorkerChanges else { return }
                    scheduleRefresh()
                }
            }
        }.store(in: &subscriptions)
        model.botArchiveChanges.sink { [weak self] sessionID in
            guard let self, sessionID == nil || sessionID == (model.sessionStorageID ?? model.sessionID) else { return }
            scheduleRefresh()
        }.store(in: &subscriptions)
        model.$botLiveSteps.dropFirst().sink { [weak self] steps in
            guard let self, isActive else { return }
            let context = snapshot.context
            func changed(_ record: BotActivityRecord) -> Bool { steps[record.id] != context.botSteps[record.id] }
            if context.dispatches.values.contains(where: changed)
                || context.workingBots.contains(where: changed) || context.mentions.contains(where: changed)
            {
                scheduleRefresh()
            }
        }.store(in: &subscriptions)
        observe(model.$approvalTitle)
        observe(model.$approvalText)
        observe(model.$approvalDetails)
        observe(model.$isRespondingToApproval)
        observe(model.$conversationApprovals)
        observe(model.$attentionAnswers)
        observe(model.$clarificationQuestion)
        observe(model.$clarificationChoices)
        observe(model.$clarificationMultiSelect)
        observe(model.$clarificationProgress)
        observe(model.$clarificationRequestID)
        observe(model.$isRespondingToClarification)
        observe(model.desktopInteractions.$card)
        observe(model.desktopInteractions.$connection)
        observe(model.$valuePrompt)
        observe(model.$valuePromptError)
        observe(model.$isRespondingToValuePrompt)
        observe(model.$isRestoringSession)
        observe(model.$isSending)
        observe(model.$isUpdatingSessionModel)
        observe(model.$isUpdatingSessionFast)
        observe(model.conversationQueueChanges.prepend(()))
        observe(model.$queuedPrompts)
        observe(model.$isHermesConnected)
        observe(model.$messagePinsSupported)
        observe(model.$pinnedMessages)
        observe(model.$storedMessageReferences)
        observe(model.$updatingMessagePinRowID)
        observe(model.$isLoadingTranscriptHistory)
        observe(model.$scrollToLatestMessageRequest)
        observe(bots.$inventory)
        observe(bots.$avatarImages)
        observe(bots.$selectedProfileID)
        observe(actions.$pendingActions)
        observe(voice.$speakingMessageID)
        observe(coordinator.$mountedRange)
        observe(model.transcriptPresentationChanges.prepend(()))
        prefetch()
        if needsNavigator, Self.needsNavigatorWorker(model) { scheduleRefresh() }
    }

    deinit { navigatorTask?.cancel() }

    private func observe<P: Publisher>(_ publisher: P) where P.Failure == Never {
        publisher.dropFirst().sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
    }

    private var hasVisibleActivityChanges: Bool {
        guard isActive, !snapshot.isPreview, let id = snapshot.context.streamingID,
            id == model.streamingMessageIDForPresentation, snapshot.rows.contains(where: { $0.message.id == id })
        else { return false }
        return snapshot.context.streamingStartedAt != model.streamingResponseStartedAt
            || snapshot.context.streamingPhase != model.conversationActivityPhase
            || snapshot.context.streamingActivity != model.streamingTurnActivity
    }

    /// Background workers outlive the turn that started them, so any mounted row can change.
    private var hasVisibleWorkerChanges: Bool {
        guard isActive, !snapshot.isPreview else { return false }
        let context = snapshot.context
        return context.workers
            != model.workers(
                for: snapshot.rows.flatMap { row in
                    row.message.id == context.streamingID ? context.streamingActivity : row.message.activity
                })
    }

    private func scheduleRefresh() {
        guard isActive, !refreshScheduled else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            self.refresh()
        }
    }

    func refresh() { refresh(resuming: false) }

    private func refresh(resuming: Bool) {
        guard isActive else { return }
        evaluationCount += 1
        HermPerformanceRecorder.measure("transcript_snapshot", as: "transcriptSnapshot") {
            refreshSnapshot(resuming: resuming)
        }
    }

    private func refreshSnapshot(resuming: Bool) {
        if needsTimeline { model.loadTranscriptTimelineIfNeeded() }
        let hasPreview = model.sessionTranscriptPreview != nil
        if showingPreview && !hasPreview && model.sessionActionsReady {
            coordinator.promotePreview(model: model, previewRows: snapshot.rows)
        } else {
            coordinator.synchronize(model: model)
        }
        coordinator.positionAtOpeningUnread(model: model)
        showingPreview = hasPreview
        let next = Self.makeSnapshot(
            model: model, bots: bots, actions: actions, voice: voice,
            messages: coordinator.openingMessages(model: model), range: coordinator.mountedRange,
            generation: coordinator.generation, navigator: navigatorForPresentation(), mountedRows: mountedRows)
        guard next != snapshot else {
            // A refresh that changes nothing was triggered by an unrelated
            // publisher (often another running session); counted to find them.
            HermPerformanceRecorder.mark("transcript.snapshotUnchanged")
            if resuming { prefetch() }
            return
        }
        HermPerformanceRecorder.mark("transcript.snapshotPublished")
        publicationCount += 1
        versions.observe(snapshot, next)
        snapshot = next
        prefetch()
    }

    func resume() {
        isActive = true
        model.visibleTranscriptCoordinators.add(coordinator)
        model.paneVisibilityChanges.send()
        if model.streamingText.presentationSuspended {
            model.streamingText.presentationSuspended = false
            if !model.streamingMessagePendingPresentationDelta.isEmpty { model.flushStreamingMessage() }
        }
        refresh(resuming: true)
    }

    func setNavigatorDemand(_ demanded: Bool) {
        guard needsNavigator != demanded else { return }
        needsNavigator = demanded
        refresh()
    }

    func setTimelineDemand(_ demanded: Bool) {
        needsTimeline = demanded
        if isActive && demanded { model.loadTranscriptTimelineIfNeeded() }
    }

    func suspend() {
        isActive = false
        model.visibleTranscriptCoordinators.remove(coordinator)
        model.paneVisibilityChanges.send()
        if model.visibleTranscriptCoordinators.allObjects.isEmpty {
            model.streamingText.presentationSuspended = true
        }
        cancelNavigator()
        mountedRows.cancelPreparation()
        coordinator.cancelHistoryRequest()
        markdownPrefetch.cancel()
    }

    private static func needsNavigatorWorker(_ model: DockModel) -> Bool {
        model.messages.count + model.transcriptTimeline.count > 64
    }

    private static func readyNavigator(_ model: DockModel, demanded: Bool) -> MessageNavigatorSnapshot {
        guard demanded else { return .empty }
        if let preview = model.sessionTranscriptPreview { return preview.navigator }
        if needsNavigatorWorker(model) { return model.previousMessageNavigator?.snapshot ?? .empty }
        return model.messageNavigatorSnapshot
    }

    private func navigatorForPresentation() -> MessageNavigatorSnapshot {
        let ready = Self.readyNavigator(model, demanded: needsNavigator)
        guard needsNavigator, model.sessionTranscriptPreview == nil, Self.needsNavigatorWorker(model) else {
            cancelNavigator()
            return ready
        }
        let key = model.messageNavigatorKey
        guard model.previousMessageNavigator?.key != key else { return ready }
        if let inFlight = navigatorTaskKey, inFlight.owner == key.owner, inFlight.sessionID == key.sessionID {
            return ready
        }
        cancelNavigator()
        navigatorTaskKey = key
        navigatorTask = Task { [weak self, weak model] in
            await model?.prepareMessageNavigator()
            guard let self, !Task.isCancelled, navigatorTaskKey == key else { return }
            navigatorTask = nil
            navigatorTaskKey = nil
            scheduleRefresh()
        }
        return ready
    }

    private func cancelNavigator() {
        navigatorTask?.cancel()
        navigatorTask = nil
        navigatorTaskKey = nil
    }

    func prefetch() {
        guard isActive, !holdingPrefetch else { return }
        let sessionID = snapshot.sessionID
        let range = snapshot.range
        let page = ConversationMessageWindow.pageSize
        let indices =
            Array(max(0, range.lowerBound - page)..<range.lowerBound)
            + Array(range.upperBound..<min(snapshot.messageCount, range.upperBound + page))
        let positions = Dictionary(
            indices.compactMap { index in snapshot.nearbyMessage(at: index).map { ($0.id, index) } },
            uniquingKeysWith: { first, _ in first })
        let first = snapshot.nearbyStart
        markdownPrefetch.update(
            messages: snapshot.nearbyMessages, range: (range.lowerBound - first)..<(range.upperBound - first),
            sessionID: snapshot.sessionID,
            streamingID: snapshot.context.streamingID, controller: coordinator.controller, indexOffset: first
        ) { [weak model] id, revision in
            guard let model, model.sessionID == sessionID, let index = positions[id] else { return false }
            let messages = model.displayedTranscriptMessages
            return messages.indices.contains(index) && messages[index].id == id
                && messages[index].contentRevision == revision
        }
    }

    private func pageReadiness(_ range: Range<Int>, direction: CGFloat) -> ConversationPageReadiness {
        guard isActive, let clip = coordinator.controller.clipView, let window = clip.window,
            window.isVisible,
            window.occlusionState.contains(.visible) || coordinator.controller.allowsOccludedPreparationForTesting,
            let context = coordinator.controller.markdownMeasurementContext
        else { return .init(count: range.count, preparedPage: nil) }
        if holdingPrefetch, heldMeasurementContext != context {
            // Keep the edge request alive while remeasuring at the new width.
            // A clip already at its edge may not emit another bounds change.
            holdingPrefetch = false
            markdownPrefetch.cancel()
        }
        prefetch()
        holdingPrefetch = true
        heldMeasurementContext = context
        let added = range.filter { $0 < snapshot.messageCount }
        let current = model.displayedTranscriptMessages
        guard model.sessionID == snapshot.sessionID,
            added.allSatisfy({ index in
                guard current.indices.contains(index), let expected = snapshot.nearbyMessage(at: index) else {
                    return false
                }
                return current[index].id == expected.id && current[index].contentRevision == expected.contentRevision
            })
        else {
            coordinator.cancelHistoryRequest()
            markdownPrefetch.cancel()
            scheduleRefresh()
            return .init(count: 0, preparedPage: nil)
        }
        let ordered = direction < 0 ? Array(added.reversed()) : added
        let ids = ordered.compactMap { snapshot.nearbyMessage(at: $0)?.id }
        let ready = markdownPrefetch.readyPrefix(messageIDs: ids, context: context)
        let count = ordered.prefix(ready.count).prefix { mountedRows.isPrepared(at: $0) }.count
        return .init(
            count: count, preparedPage: ready.page,
            bodyHeights: ordered.prefix(count).map { index in
                let message = current[index]
                let height = markdownPrefetch.preparedBodyHeight(for: message.id)
                return height.isInfinite ? coordinator.measuredHeight(for: message) ?? height : height
            })
    }

    private static func makeSnapshot(
        model: DockModel, bots: BotModeModel, actions: ConversationMessageActionState,
        voice: VoiceOutput, messages: [ChatMessage], range: Range<Int>, generation: UInt64,
        navigator: MessageNavigatorSnapshot, mountedRows: MountedRows
    ) -> ConversationTranscriptSnapshot {
        let preview = model.sessionTranscriptPreview
        let owner = model.composerDraftKey
        let pendingSends = model.pendingSessionSends.filter { $0.owner == owner }
        let clamped = ConversationMessageWindow.visibleRange(range, totalCount: messages.count)
        let range =
            clamped.isEmpty && !messages.isEmpty
            ? ConversationMessageWindow.tailRange(totalCount: messages.count) : clamped
        let streamingID = preview == nil ? model.streamingMessageIDForPresentation : nil
        let openApproval = model.currentConversationApproval.flatMap { $0.resolved ? nil : $0 }
        let streamingMounted = range.contains { messages[$0].id == streamingID }
        let streamingActivity = streamingMounted ? model.streamingTurnActivity : []
        let dispatches: [String: BotActivityRecord]
        if let owner = model.sessionStorageID ?? model.sessionID,
            model.botActivityBySessionID[owner]?.isEmpty == false
        {
            let callIDs = Set(
                range.lazy.flatMap { index in
                    messages[index].id == streamingID ? streamingActivity : messages[index].activity
                }.map(\.id))
            dispatches = model.botDispatches(for: callIDs)
        } else {
            dispatches = [:]
        }
        let workers =
            preview == nil
            ? model.workers(
                for: range.flatMap { index in
                    messages[index].id == streamingID ? streamingActivity : messages[index].activity
                }) : [:]
        let workingBots = model.workingBotDispatches
        let mentions = model.pendingBotMentions
        let mentionMoods = Dictionary(
            mentions.map { record in
                let mood = model.inFlightBotActivities[record.id]?.mood ?? BotMood(activity: record.state)
                return (record.botID, mood)
            }, uniquingKeysWith: { first, _ in first })
        let botRecordIDs = Set(dispatches.values.map(\.id) + workingBots.map(\.id) + mentions.map(\.id))
        let botSteps = Dictionary(
            uniqueKeysWithValues: botRecordIDs.compactMap { id in
                model.botLiveSteps[id].map { (id, $0) }
            })
        let loadedCount = preview == nil ? messages.count : 0
        let olderCount =
            preview == nil && loadedCount < MessageNavigator.minimumMessagesToShowNavigator
            ? model.unloadedTranscriptPrompts.count : 0
        let page = ConversationMessageWindow.pageSize
        let nearbyStart = max(0, range.lowerBound - page)
        let nearbyEnd = min(messages.count, range.upperBound + page)
        let storedReferences = preview?.references ?? model.storedMessageReferences
        // Tool ticks don't change the saved turn or its edit previews. The
        // canonical message revision and immutable preview own that invalidation.
        let rows = mountedRows.project(
            messages,
            key: .init(
                sessionID: model.transcriptPresentationID, revision: model.messagesRevision,
                preview: preview?.navigator, range: range, nearby: nearbyStart..<nearbyEnd, streamingID: streamingID))
        let visibleReferences = Dictionary(
            range.compactMap { index in
                let id = messages[index].id
                return storedReferences[id].map { (id, $0) }
            }, uniquingKeysWith: { first, _ in first })
        let approvalPending = openApproval != nil && model.status == .needsApproval
        let deliveryPairs = pendingSends.compactMap { pending -> (UUID, MessageDeliveryStatus)? in
            guard let label = pending.deliveryStatus else { return nil }
            return (pending.visibleMessageID ?? pending.message.id, label.presented(approvalPending: approvalPending))
        }
        let deliveryStates = Dictionary(deliveryPairs, uniquingKeysWith: { first, _ in first })
        return ConversationTranscriptSnapshot(
            sessionID: model.sessionID, layoutSessionID: model.transcriptPresentationID, isPreview: preview != nil,
            unreadDividerMessageID: preview == nil && model.sessionActionsReady ? model.unreadDividerMessageID : nil,
            layoutGeneration: generation, messageCount: messages.count, nearbyStart: nearbyStart,
            nearbyMessages: Array(messages[nearbyStart..<nearbyEnd]), range: range,
            rows: rows,
            context: .init(
                status: model.status, streamingID: streamingID,
                // The canonical turn keeps accumulating while its row is unmounted.
                streamingActivity: streamingActivity,
                streamingPhase: streamingMounted ? model.conversationActivityPhase : .idle,
                streamingStartedAt: streamingMounted ? model.streamingResponseStartedAt : nil,
                activeBotID: model.activeBotProfileID, sessionProfileID: model.sessionProfileID,
                compactingID: model.compactingSessionID, approval: model.approvalDetails,
                approvalTitle: model.approvalTitle, approvalText: model.approvalText,
                respondingToApproval: model.isRespondingToApproval,
                // A decided approval leaves the chat; the record stays for alias and Inbox reconciliation.
                conversationApproval: preview == nil ? openApproval : nil,
                approvalAnswer: preview == nil
                    ? openApproval?.target.flatMap { model.attentionAnswers[$0] } ?? openApproval?.legacyAnswer : nil,
                clarification: model.clarificationQuestion, choices: model.clarificationChoices,
                multiSelect: model.clarificationMultiSelect, clarificationProgress: model.clarificationProgress,
                clarificationRequestID: model.clarificationRequestID,
                respondingToClarification: model.isRespondingToClarification,
                desktopCardRequest: preview == nil ? model.desktopInteractions.card : nil,
                connectionOperation: preview == nil ? model.desktopInteractions.connection : nil,
                valuePrompt: model.valuePrompt, valuePromptError: model.valuePromptError,
                respondingToValuePrompt: model.isRespondingToValuePrompt, restoring: model.isRestoringSession,
                actionsReady: model.sessionActionsReady,
                dispatches: dispatches, workers: workers, workingBots: workingBots,
                mentions: mentions, mentionMoods: mentionMoods, botSteps: botSteps,
                rosterRevision: bots.rosterRevision, selectedProfileID: bots.selectedProfileID,
                pinSupport: model.messagePinsSupported, pinnedIDs: model.pinnedMessageUIDs,
                pinnedRows: model.pinnedMessageRowIDs, storedReferences: visibleReferences,
                updatingPin: model.updatingMessagePinRowID,
                pendingActions: actions.pendingActions, speakingID: voice.speakingMessageID,
                historyLoading: model.isLoadingTranscriptHistory, latestRequest: model.scrollToLatestMessageRequest,
                deliveryStates: deliveryStates,
                deletableQueuedMessages: Set(
                    pendingSends.compactMap {
                        $0.cancellableAdmissionID == nil ? nil : ($0.visibleMessageID ?? $0.message.id)
                    }),
                deliveryChecking: model.deliveryChecksInFlight.contains(owner),
                deliveryCheckNote: model.deliveryCheckNotes[owner],
                deliveryCheckAvailable: model.sessionStorageID != nil,
                deliveryResendAvailable: model.canResendPendingMessage
            ), prepend: model.lastTranscriptPrepend,
            navigator: navigator,
            navigatorCount: loadedCount + olderCount + (preview == nil ? model.deferredBotArchiveRows.count : 0),
            hasEarlierHistory: preview == nil && model.hasUnloadedTranscript
        )
    }
}

extension ConversationTranscriptSource {
    func message(for target: MessageNavigatorTarget) -> ChatMessage? {
        guard target.sessionID == model.sessionID else { return nil }
        return model.displayedTranscriptMessages.first { $0.id == target.messageID }
    }

    func replyToSelection(_ text: String, target: MessageNavigatorTarget) {
        guard model.sessionActionsReady, let message = message(for: target),
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        reply(to: message, selection: text)
        model.requestComposerFocus()
    }

    private func reply(to message: ChatMessage, selection: String? = nil) {
        var quote = ReplyQuote(
            author: message.botDisplayName ?? bots.botsByID[message.botProfileID ?? model.activeBotProfileID ?? ""]?
                .name ?? "Herm",
            text: selection ?? GenerativeUIIntegration.readableText(message), isSelection: selection != nil)
        quote.sourceID = message.id
        quote.selection = selection
        model.replyQuote = quote
    }

    func perform(_ kind: ConversationMessageActionKind, target: MessageNavigatorTarget) {
        guard let message = message(for: target) else { return }
        guard kind == .copy || model.sessionActionsReady else { return }
        switch kind {
        case .copy:
            actions.copy(message)
        case .readAloud:
            voice.toggle(messageID: message.id, text: GenerativeUIIntegration.readableText(message))
        case .reply:
            reply(to: message)
        case .branch:
            actions.run(message.id, action: kind) { [weak self] in
                guard let self, let current = self.message(for: target) else { return }
                await self.model.branchConversation(from: current)
            }
        case .refresh:
            actions.run(message.id, action: kind) { [weak self] in
                guard let self, self.message(for: target) != nil else { return }
                await self.model.refreshCurrentSession()
                // Refreshing only re-reads the transcript; a retry sends the prompt again.
                guard let current = self.message(for: target),
                    let sessionID = self.model.sessionID,
                    let index = self.model.messages.firstIndex(where: { $0.id == current.id }),
                    let prompt = self.model.messages[..<index].last(where: { $0.role == .user })
                else { return }
                self.model.send(
                    QueuedPrompt(sessionID: sessionID, text: prompt.text, images: [], pdfURLs: []))
            }
        case .pin:
            actions.run(message.id, action: kind) { [model] in
                guard target.sessionID == model.sessionID,
                    let current = model.messages.first(where: { $0.id == target.messageID })
                else { return }
                await model.toggleMessagePinned(current)
            }
        case .deleteQueued:
            let owner = model.composerDraftKey
            let generation = model.sessionResumeGeneration
            actions.run(message.id, action: kind) { [model] in
                await model.deleteQueuedMessage(message.id, owner: owner, generation: generation)
            }
        }
    }
}
