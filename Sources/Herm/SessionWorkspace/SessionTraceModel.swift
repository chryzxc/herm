import Combine
import Foundation

@MainActor
final class SessionTraceModel: ObservableObject {
    @Published private(set) var turns: [SessionTraceTurn] = [] {
        didSet { journalRevision &+= 1 }
    }
    @Published private(set) var journalWorkers: [HermesSubagent] = [] {
        didSet { workerRevision &+= 1 }
    }
    private(set) var workerRevision: UInt64 = 0
    @Published private(set) var journalActivity: [AgentActivity] = [] {
        didSet { journalRevision &+= 1 }
    }
    private(set) var journalRevision: UInt64 = 0
    @Published private(set) var connected = false
    @Published private(set) var sessionIDs = Set<String>()
    @Published private(set) var isLoading = false
    enum HistoryCoverage { case complete, more, loading, partial }
    @Published private(set) var coverage = HistoryCoverage.complete
    private var historyRead: Task<Void, Never>?
    private var historyOwner: HistoryOwner?
    private var historyCursor: TranscriptHistoryCursor?
    private var earlierHistory = History()
    private var previousLiveHistory = History()
    private var readsEarlierHistory = false
    private var traceHistoryRevision: UInt64 = 0
    /// An expanded copy is on screen and still needs updates while the inspector is covered.
    @Published var isExpanded = false
    private var historyCache = SessionTraceProjection.HistoryCache()
    private var previous: ProjectionInput?
    private var transcriptBots: [SessionBotParticipants.Participant] = []
    /// Set while hidden: a stop seen on resume happened at an unknown time.
    private var suspended = false
    private var readsJournalWorkers = false
    private(set) var projectionCount = 0
    private(set) var historyScanCount = 0
    private(set) var updateCount = 0
    private struct HistoryKey: Equatable {
        let identity: String
        let generation: Int
        let revision: UInt64
        let rowRevision: UInt64
        let profile: String?
        let includesStoredRows: Bool
    }
    private var cachedHistory: (key: HistoryKey, turns: [SessionTraceTurn])?
    private struct BotHistoryKey: Equatable {
        let epoch: UInt64
        let revisions: [String: UInt64]
        let connected: Bool
    }
    private var botHistory: (key: BotHistoryKey, expires: Date?, turns: [SessionTraceTurn])?
    private(set) var botHistoryBuildCount: UInt64 = 0
    private weak var model: DockModel?
    private var subscriptions = Set<AnyCancellable>()
    private var scheduledUpdate: Task<Void, Never>?
    private var updatePending = false

    private struct HistoryOwner: Equatable {
        let identity: String
        let generation: Int
    }

    private struct History: Sendable {
        var turns: [SessionTraceTurn] = []
        var participants: [SessionBotParticipants.Participant] = []

        mutating func insert(_ page: History) {
            var known = Set(turns.map(\.id))
            let fresh = page.turns.filter { known.insert($0.id).inserted }
            guard !fresh.isEmpty else { return }
            let ids = Set(fresh.map(\.id))
            turns = (turns + fresh).sorted { ($0.storedRowID ?? .min) < ($1.storedRowID ?? .min) }
            participants += page.participants.compactMap { participant in
                var participant = participant
                participant.requestIDs = participant.requestIDs.filter(ids.contains)
                return participant.requestIDs.isEmpty ? nil : participant
            }
        }

        func joining(_ live: [SessionTraceTurn]) -> [SessionTraceTurn] {
            guard !turns.isEmpty else { return live }
            let liveIDs = Set(live.map(\.id))
            // A very long turn can span an entire batch without reaching its opening prompt.
            // Keep the visible fragment until its preceding batch arrives, then join the steps.
            var result: [SessionTraceTurn] = []
            for turn in turns.filter({ !liveIDs.contains($0.id) }) + live {
                if turn.id.hasPrefix("loaded:"), !result.isEmpty {
                    result[result.count - 1].calls += turn.calls
                } else {
                    result.append(turn)
                }
            }
            return result
        }
    }

    private struct Inputs: Equatable, Sendable {
        let identity: String
        let turns: [SessionTraceTurn]
        let live: [ActiveToolCall]
        let agents: [HermesSubagent]
        let activities: [AgentActivity]
        let working: Bool
        let connected: Bool
        let botHistoryRevision: UInt64
        let participants: [SessionBotParticipants.Participant]
    }

    private struct ProjectionInput: Sendable {
        let inputs: Inputs
        let historyRevision: UInt64
        let botTurns: [SessionTraceTurn]
        let firstMessageAt: Date
    }

    /// Hidden timelines stop projecting; the next update must not time a stop it missed.
    func suspend() {
        suspended = true
        scheduledUpdate?.cancel()
        scheduledUpdate = nil
        updatePending = false
        subscriptions.removeAll()
        stopHistory()
    }

    func observe(_ model: DockModel, readsJournalWorkers: Bool = false, readsEarlierHistory: Bool = false) {
        self.readsJournalWorkers = readsJournalWorkers
        self.readsEarlierHistory = readsEarlierHistory
        if self.model !== model || subscriptions.isEmpty {
            if self.model !== model {
                scheduledUpdate?.cancel()
                scheduledUpdate = nil
                updatePending = false
                resetHistory()
            }
            subscriptions.removeAll()
            self.model = model
            observe(model.$messages)
            observe(model.activityPresentation.$revision)
            let archiveChanges = model.botArchiveChanges.filter { [weak model] id in
                id == nil || model?.botActivitySessionIDs.contains(id) == true
            }
            observe(archiveChanges.prepend(nil))
            observe(model.$status.removeDuplicates())
            observe(model.$isHermesConnected.removeDuplicates())
            observe(model.$isRestoringSession.removeDuplicates())
            observe(model.$sessions.map { Set($0.map(\.id)) }.removeDuplicates())
            observe(model.$sessionID.removeDuplicates())
            observe(model.$profileScopeID.removeDuplicates())
            observe(model.transcriptPresentationChanges.prepend(()))
        }
        let key = historyKey(model)
        if needsBackgroundHistory(model),
            scheduledUpdate != nil || key != cachedHistory?.key || previous?.inputs.identity != key.identity
        {
            if previous?.inputs.identity != key.identity {
                if !isLoading { isLoading = true }
                if !turns.isEmpty { turns = [] }
            }
            scheduleUpdate(immediately: true)
        } else {
            update(model)
        }
    }

    private func stopHistory() {
        historyRead?.cancel()
        historyRead = nil
    }

    private func resetHistory() {
        stopHistory()
        historyOwner = nil
        historyCursor = nil
        earlierHistory = History()
        previousLiveHistory = History()
        cachedHistory = nil
        botHistory = nil
        previous = nil
    }

    private func updateHistory(_ model: DockModel, identity: String) {
        guard readsEarlierHistory else { return }
        let owner = HistoryOwner(identity: identity, generation: model.sessionResumeGeneration)
        if historyOwner != owner {
            resetHistory()
            historyOwner = owner
            if coverage != .complete { coverage = .complete }
        }
        guard historyRead == nil, !model.isRestoringSession else { return }
        let hasMore = historyCursor?.hasMore ?? model.hasUnloadedTranscript
        let next: HistoryCoverage = hasMore ? (coverage == .partial ? .partial : .more) : .complete
        if coverage != next { coverage = next }
    }

    @discardableResult func loadEarlierHistory() -> Task<Void, Never>? {
        guard let model, readsEarlierHistory, !suspended, !isLoading, model.isHermesConnected,
            !model.isRestoringSession,
            historyRead == nil, let owner = historyOwner,
            let cursor = historyCursor ?? model.transcriptHistoryCursor, cursor.hasMore,
            cursor.storageSessionID == model.sessionStorageID
        else { return nil }
        coverage = .loading
        let profile = model.activeBotProfileID
        historyRead = Task { @MainActor [weak self, weak model] in
            guard let model, let self else { return }
            defer { if !Task.isCancelled, historyOwner == owner { historyRead = nil } }
            do {
                let page = try await model.fetchEarlierTranscriptRows(
                    from: cursor, limit: TranscriptHistoryPaging.maximumPageRowLimit, minimumDisplayRows: .max,
                    maximumPages: TranscriptHistoryPaging.maximumPagesPerLoad, alignToTurn: true)
                let (restored, _) = await DockModel.parseMessagesOffMain(
                    page.rows, defaultBotProfileID: profile, defaultBotDisplayName: nil, priority: .utility)
                let input = UncheckedTranscriptValue(value: restored)
                let worker = Task.detached(priority: .utility) {
                    Self.history(input.value.messages, rowIDs: input.value.rowIDs, profile: profile)
                }
                let prepared = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
                try Task.checkCancellation()
                guard historyOwner == owner, WorkspaceIdentity.session(model) == owner.identity,
                    model.sessionResumeGeneration == owner.generation
                else { return }
                earlierHistory.insert(prepared)
                historyCursor = page.cursor
                cachedHistory = nil
                coverage = page.cursor.hasMore ? .more : .complete
                update(model)
            } catch {
                guard !Task.isCancelled, historyOwner == owner else { return }
                coverage = .partial
            }
        }
        return historyRead
    }

    private func observe<P: Publisher>(_ publisher: P) where P.Failure == Never {
        publisher.dropFirst().sink { [weak self] _ in self?.scheduleUpdate() }.store(in: &subscriptions)
    }

    private func scheduleUpdate(immediately: Bool = false) {
        guard scheduledUpdate == nil else {
            updatePending = true
            return
        }
        scheduledUpdate = Task { [weak self] in
            if !immediately {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
            guard let self else { return }
            updatePending = false
            if let model { await updateAfterPreparingHistory(model) }
            guard !Task.isCancelled else { return }
            scheduledUpdate = nil
            if updatePending { scheduleUpdate() }
        }
    }

    private func historyKey(_ model: DockModel) -> HistoryKey {
        HistoryKey(
            identity: WorkspaceIdentity.session(model), generation: model.sessionResumeGeneration,
            revision: model.messagesRevision,
            rowRevision: model.transcriptRowIDRevision, profile: model.activeBotProfileID,
            includesStoredRows: readsEarlierHistory)
    }

    private func needsBackgroundHistory(_ model: DockModel) -> Bool {
        model.navigationSessionID != nil && !model.isRestoringSession
            && (model.messages.count > 64 || model.messages.contains { $0.activity.count > 128 })
    }

    private func updateAfterPreparingHistory(_ model: DockModel) async {
        let key = historyKey(model)
        guard needsBackgroundHistory(model), key != cachedHistory?.key || previous?.inputs.identity != key.identity
        else {
            update(model)
            return
        }
        if previous?.inputs.identity != key.identity {
            if !isLoading { isLoading = true }
            if !turns.isEmpty { turns = [] }
        }
        let messages = UncheckedTranscriptValue(value: model.messages)
        let rows = key.includesStoredRows ? model.transcriptRowIDs(for: model.messages) : [:]
        let profile = key.profile
        let worker = Task.detached(priority: .utility) {
            Self.history(messages.value, rowIDs: rows, profile: profile)
        }
        let live = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        guard !Task.isCancelled, self.model === model else { return }
        guard historyKey(model) == key else {
            updatePending = true
            return
        }
        guard let input = prepareProjection(model, preparedLiveHistory: live) else {
            if isLoading != model.isRestoringSession { isLoading = model.isRestoringSession }
            return
        }
        // A cold projection builds the entire history index and all its rows.
        // Its cache belongs only to the worker until it hands the result back.
        if previous?.inputs.identity == input.inputs.identity {
            publish(input, turns: Self.project(input, cache: historyCache))
            return
        }
        let projection = Task.detached(priority: .userInitiated) {
            let cache = SessionTraceProjection.HistoryCache()
            let turns = Self.project(input, cache: cache)
            return UncheckedTranscriptValue(value: (cache, turns))
        }
        let prepared = await withTaskCancellationHandler {
            await projection.value.value
        } onCancel: {
            projection.cancel()
        }
        guard !Task.isCancelled, self.model === model else { return }
        guard historyKey(model) == key, traceHistoryRevision == input.historyRevision else {
            updatePending = true
            return
        }
        historyCache = prepared.0
        publish(input, turns: prepared.1)
    }

    func update(_ model: DockModel) {
        if let input = prepareProjection(model, preparedLiveHistory: nil) {
            publish(input, turns: Self.project(input, cache: historyCache))
        } else if isLoading != model.isRestoringSession {
            isLoading = model.isRestoringSession
        }
    }

    private func prepareProjection(_ model: DockModel, preparedLiveHistory: History?) -> ProjectionInput? {
        updateCount += 1
        defer { suspended = false }
        let key = historyKey(model)
        let identity = key.identity
        updateHistory(model, identity: identity)
        // Assign only on change: every publish re-renders the whole timeline.
        let ids = Set(model.sessions.map(\.id))
        if ids != sessionIDs { sessionIDs = ids }
        if connected != model.isHermesConnected { connected = model.isHermesConnected }
        guard model.navigationSessionID != nil, !model.isRestoringSession else {
            if !turns.isEmpty { turns = [] }
            if !journalWorkers.isEmpty { journalWorkers = [] }
            if !journalActivity.isEmpty { journalActivity = [] }
            historyCache = SessionTraceProjection.HistoryCache()
            previous = nil
            cachedHistory = nil
            transcriptBots = []
            return nil
        }
        var requests: [SessionTraceTurn]
        let reusesHistory = cachedHistory?.key == key
        if let cachedHistory, reusesHistory {
            requests = cachedHistory.turns
        } else {
            historyScanCount += 1
            let liveMessages = model.messages
            let live =
                preparedLiveHistory
                ?? Self.history(
                    liveMessages, rowIDs: readsEarlierHistory ? model.transcriptRowIDs(for: liveMessages) : [:],
                    profile: model.activeBotProfileID)
            if readsEarlierHistory, model.hasUnloadedTranscript, live.turns.count < previousLiveHistory.turns.count {
                let liveIDs = Set(live.turns.map(\.id))
                earlierHistory.insert(
                    History(
                        turns: previousLiveHistory.turns.filter { $0.storedRowID != nil && !liveIDs.contains($0.id) },
                        participants: previousLiveHistory.participants))
            }
            if readsEarlierHistory { previousLiveHistory = live }
            requests = earlierHistory.joining(live.turns)
            transcriptBots = earlierHistory.participants + live.participants
            traceHistoryRevision &+= 1
            cachedHistory = (key, requests)
        }
        if requests.isEmpty, model.streamingMessageSessionID == model.sessionID,
            let start = model.streamingResponseStartedAt
        {
            requests.append(
                SessionTraceTurn(id: "live:" + identity, title: "Current execution", start: start))
        }
        let workers = SessionRailSummary.subagents(history: model.sessionAgents, live: model.activeSubagents)
        if readsJournalWorkers {
            if workers != journalWorkers { journalWorkers = workers }
            if model.agentActivities != journalActivity { journalActivity = model.agentActivities }
        }
        // Keep only boundaries observed while this session's trace is mounted.
        // Restored assistant timestamps have different semantics from live rows.
        if let previous, previous.inputs.identity == identity {
            let prior = previous.inputs
            if reusesHistory, previous.historyRevision == traceHistoryRevision,
                cachedHistory?.turns.isEmpty == false
            {
                requests = prior.turns
            } else {
                let priorByID = Dictionary(
                    prior.turns.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                for index in requests.indices {
                    requests[index].executionStart = priorByID[requests[index].id]?.executionStart
                    requests[index].executionEnd = priorByID[requests[index].id]?.executionEnd
                }
            }
            if let last = requests.indices.last, !suspended, requests[last].executionStart != nil,
                (prior.working && model.status != .working)
                    || (prior.connected && !model.isHermesConnected)
            {
                requests[last].executionEnd = Date()
            }
        }
        if let last = requests.indices.last, model.streamingMessageSessionID == model.sessionID,
            let start = model.streamingResponseStartedAt, requests[last].executionStart != start
        {
            requests[last].executionStart = start
        }
        let botTurns = preparedBotTurns(model)
        let inputs = Inputs(
            identity: identity, turns: requests,
            live: model.streamingTurnActivity + model.activeToolCalls,
            agents: workers,
            activities: model.agentActivities,
            working: model.status == .working, connected: model.isHermesConnected,
            botHistoryRevision: botHistoryBuildCount, participants: transcriptBots)
        guard previous?.inputs != inputs else { return nil }
        if previous?.inputs.identity != identity { historyCache = SessionTraceProjection.HistoryCache() }
        return ProjectionInput(
            inputs: inputs, historyRevision: traceHistoryRevision, botTurns: botTurns,
            firstMessageAt: model.messages.first?.timestamp ?? Date())
    }

    private func publish(_ input: ProjectionInput, turns next: [SessionTraceTurn]) {
        previous = input
        projectionCount += 1
        turns = next
        if isLoading { isLoading = false }
    }

    private nonisolated static func project(
        _ input: ProjectionInput, cache: SessionTraceProjection.HistoryCache
    ) -> [SessionTraceTurn] {
        let inputs = input.inputs
        let projectedTurns = SessionTraceProjection.make(
            turns: inputs.turns, live: inputs.live, agents: inputs.agents,
            working: inputs.working, connected: inputs.connected, activities: inputs.activities, cache: cache,
            historyRevision: input.historyRevision)
        guard !Task.isCancelled else { return [] }
        var projected = SessionTraceProjection.interleave(
            projectedTurns, with: input.botTurns, dispatchesAreSorted: true)
        guard !inputs.participants.isEmpty else { return projected }
        let requestIndices = Dictionary(
            projected.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        var participantRows = Set<String>()
        for bot in inputs.participants {
            for requestID in bot.requestIDs {
                let id = "transcript-bot:" + requestID + ":" + bot.id
                guard let index = requestIndices[requestID], participantRows.insert(id).inserted else { continue }
                projected[index].rows.append(
                    SessionTraceRow(
                        id: id, kind: .agent, title: bot.name,
                        timing: .unavailable, outcome: "Appeared in conversation", crewProfileID: bot.id))
            }
            if bot.requestIDs.isEmpty, participantRows.insert("transcript-bot:" + bot.id).inserted {
                projected.append(
                    SessionTraceTurn(
                        id: "transcript-bot:" + bot.id, title: bot.name,
                        start: input.firstMessageAt,
                        rows: [
                            SessionTraceRow(
                                id: "transcript-bot:" + bot.id, kind: .agent, title: bot.name,
                                timing: .unavailable, outcome: "Appeared in conversation", crewProfileID: bot.id)
                        ]))
            }
        }
        return projected
    }

    private func preparedBotTurns(_ model: DockModel) -> [SessionTraceTurn] {
        let ids = Set(model.botActivitySessionIDs.compactMap { $0 }).subtracting([""])
        let key = BotHistoryKey(
            epoch: model.botActivityArchiveEpoch,
            revisions: Dictionary(uniqueKeysWithValues: ids.map { ($0, model.botActivityIndex.revisions[$0] ?? 0) }),
            connected: model.isHermesConnected)
        let now = Date()
        if let saved = botHistory, saved.key == key, saved.expires.map({ $0 >= now }) ?? true {
            return saved.turns
        }
        let records = SessionBotActivityPresentation.snapshot(
            records: ids.flatMap { model.botActivityBySessionID[$0] ?? [] }, sessionIDs: model.botActivitySessionIDs
        ).list
        let expires = records.lazy.filter(\.isLive).map {
            $0.updatedAt.addingTimeInterval(SessionCrewProjection.staleBotActivity)
        }.filter { $0 >= now }.min()
        let turns = SessionTraceProjection.sortedDispatches(
            SessionCrewProjection.botTurns(records, connected: key.connected, now: now))
        botHistoryBuildCount &+= 1
        botHistory = (key, expires, turns)
        return turns
    }

    private nonisolated static func history(
        _ messages: [ChatMessage], rowIDs: [Int: UUID], profile: String?
    ) -> History {
        let storedIDs = Dictionary(rowIDs.map { ($0.value, $0.key) }, uniquingKeysWith: min)
        func requestID(_ message: ChatMessage) -> String {
            storedIDs[message.id].map { "stored-request:\($0)" } ?? message.id.uuidString
        }
        var requests: [SessionTraceTurn] = []
        for message in messages {
            if message.role == .user && !message.isSteering && message.systemEvent == nil
                && message.peerBotReceipt == nil
                && message.kanbanNotice == nil
            {
                requests.append(
                    SessionTraceTurn(
                        id: requestID(message),
                        title: String(message.text.prefix(100)), start: message.timestamp,
                        storedRowID: storedIDs[message.id]))
            }
            if message.isError, !requests.isEmpty {
                requests[requests.count - 1].outcome = "Failed"
            }
            if !message.activity.isEmpty {
                if requests.isEmpty {
                    requests.append(
                        SessionTraceTurn(
                            id: "loaded:" + requestID(message),
                            title: "Loaded execution",
                            start: message.activity.map(\.startedAt).min() ?? message.timestamp,
                            storedRowID: storedIDs[message.id]))
                }
                requests[requests.count - 1].calls.append(contentsOf: message.activity)
            }
        }
        var participants = SessionBotParticipants.collect(messages: messages, activeProfileID: profile)
        for index in participants.indices {
            participants[index].requestIDs = participants[index].requestIDs.map { id in
                UUID(uuidString: id).flatMap { storedIDs[$0] }.map { "stored-request:\($0)" } ?? id
            }
        }
        return History(turns: requests, participants: participants)
    }
}
