import Combine
import Foundation

/// One small, event-driven snapshot per connected peer. Transcript deltas never rebuild the notch.
@MainActor
final class GatewayNotchActivity {
    private var observations: [String: AnyCancellable] = [:]
    private var owners: [String: ObjectIdentifier] = [:]
    private var rows: [String: [EdgeNotchTask]] = [:]
    private var connections: [String: Bool] = [:]
    private var workflows: [String: Workflow] = [:]
    private var workspaces: [SecondaryGatewayWorkspace] = []
    private var membership: AnyCancellable?
    private var failures: AnyCancellable?
    private var nextPollIndex = 0
    private var didUpdate: (() -> Void)?
    private var announce: ((HermNotice, EdgeQuotaChange?) -> Void)?

    private struct Workflow {
        var kanban = EdgeKanbanActivity()
        var kanbanRead: Date?
        var attentionCount: Int?
        var routineStamps: [String: String]?
        var quota: [ProviderQuotaSnapshot]?
        var lastPoll: Date?
        var lastSlowPoll: Date?
    }

    var tasks: [EdgeNotchTask] { workspaces.flatMap { rows[$0.id] ?? [] } }
    var hasPeers: Bool { !workspaces.isEmpty }
    var anyConnected: Bool { connections.values.contains(true) }
    var taskCounts: TaskStatusCounts {
        var counts = TaskStatusCounts()
        for gateway in workspaces {
            if let count = workflows[gateway.id]?.attentionCount {
                counts.needsYou = (counts.needsYou ?? 0) + count
            } else {
                counts.sourcesStale = true
            }
        }
        return counts
    }

    func start(
        registry: GatewayWorkspaces, interruptions: HermInterruptionCoordinator,
        announce: @escaping (HermNotice, EdgeQuotaChange?) -> Void, changed: @escaping () -> Void
    ) {
        didUpdate = changed
        self.announce = announce
        membership = registry.$workspaces.sink { [weak self, weak interruptions] workspaces in
            guard let self, let interruptions else { return }
            self.workspaces = workspaces
            let next = Dictionary(uniqueKeysWithValues: workspaces.map { ($0.id, ObjectIdentifier($0)) })
            for (id, owner) in owners where next[id] != owner {
                observations[id] = nil
                rows[id] = nil
                connections[id] = nil
                workflows[id] = nil
            }
            for workspace in workspaces where owners[workspace.id] != next[workspace.id] {
                let model = workspace.model
                observations[workspace.id] = Publishers.MergeMany(
                    workspace.activityChanges.eraseToAnyPublisher(),
                    model.$isHermesConnected.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
                    model.$sessionAttention.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
                    model.$attentionAnswers.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
                    workspace.bots.$inventory.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
                    workspace.bots.$avatarImages.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
                    workspace.control.$projectionRefreshStates.map { $0["kanban.global"] }.removeDuplicates()
                        .map { _ in () }.eraseToAnyPublisher(),
                    workspace.control.notchPresentationChanges,
                    workspace.control.$providerQuotas.removeDuplicates().map { _ in () }.eraseToAnyPublisher()
                )
                .debounce(for: .milliseconds(35), scheduler: RunLoop.main)
                .sink { [weak self, weak workspace, weak interruptions] in
                    guard let self, let workspace, let interruptions else { return }
                    if refresh(workspace, failures: interruptions.failures) { changed() }
                }
            }
            owners = next
            changed()
        }
        failures = interruptions.$blockingFailure.dropFirst().receive(on: RunLoop.main).sink {
            [weak self, weak interruptions] _ in
            guard let self, let interruptions else { return }
            var updated = false
            for workspace in workspaces {
                if refresh(workspace, failures: interruptions.failures) { updated = true }
            }
            if updated { changed() }
        }
    }

    /// The existing notch timer offers one peer a slot at a time.
    func poll(now: Date = .now) {
        guard !workspaces.isEmpty else { return }
        for offset in workspaces.indices {
            let index = (nextPollIndex + offset) % workspaces.count
            let peer = workspaces[index]
            guard peer.model.isHermesConnected else { continue }
            var flow = workflows[peer.id] ?? Workflow()
            let working = rows[peer.id]?.contains { $0.isStatusCurrent && $0.phase == .working } == true
            let interval = working ? EdgeNotchPolling.kanbanInterval : EdgeNotchPolling.idleInventoryInterval
            guard flow.lastPoll.map({ now.timeIntervalSince($0) >= interval }) ?? true else { continue }
            flow.lastPoll = now
            let slowPoll = flow.lastSlowPoll.map { now.timeIntervalSince($0) >= 300 } ?? true
            if slowPoll { flow.lastSlowPoll = now }
            workflows[peer.id] = flow
            nextPollIndex = index + 1
            let control = peer.control
            control.refreshGlobalKanban(trigger: .background)
            // Board display names for the rows' board pills.
            if slowPoll, control.kanbanBoards.isEmpty { control.refreshKanbanBoards() }
            if slowPoll
                || HermNotificationPreferences.enabled(HermNotificationPreferences.automationKey, defaults: .standard)
            {
                let profile = control.routineProfileID ?? peer.model.profileScopeID
                Task { await control.refreshRoutineInventory(profileID: profile) }
            }
            if slowPoll, HermNotificationPreferences.enabled(HermNotificationPreferences.quotaKey, defaults: .standard)
            {
                control.refreshProviderQuota(quiet: true)
            }
            return
        }
    }

    func acknowledge(_ card: KanbanTaskSummary, gatewayID: String) {
        guard var flow = workflows[gatewayID] else { return }
        flow.kanban.acknowledge(card)
        workflows[gatewayID] = flow
        rows[gatewayID]?.removeAll {
            $0.phase == .finished
                && $0.kanbanTask.map(EdgeKanbanActivity.identity)
                    == EdgeKanbanActivity.identity(card)
        }
        didUpdate?()
    }

    private func refresh(_ workspace: SecondaryGatewayWorkspace, failures: [HermNotice]) -> Bool {
        let connected = workspace.model.isHermesConnected
        let control = workspace.control
        var flow = workflows[workspace.id] ?? Workflow()
        var notifications: [(HermNotice, EdgeQuotaChange?)] = []
        let freshBoard = connected && control.globalKanbanIsCurrent
        let priorCount = flow.attentionCount
        if !freshBoard { flow.attentionCount = nil }
        if freshBoard, let stamp = control.refreshState(for: "kanban.global")?.lastSuccess,
            flow.kanbanRead != stamp
        {
            flow.kanbanRead = stamp
            workspace.model.interruptionCoordinator?.reconcile(
                profileID: workspace.model.profileScopeID, sessions: nil,
                kanban: control.globalKanbanTasks, gatewayID: workspace.id)
            flow.attentionCount = control.globalKanbanTasks.count {
                !control.isTasksPark($0) && TaskWorkspacePresentation.includes($0, in: .inbox)
            }
            if flow.kanban.ingest(control.globalKanbanTasks) {
                let prior = Set(
                    rows[workspace.id, default: []].filter { $0.kanbanTask != nil }.map {
                        "\($0.id)/\($0.updatedAt?.timeIntervalSince1970 ?? 0)"
                    })
                for row in flow.kanban.rows(isCurrent: true) {
                    guard let card = row.kanbanTask,
                        !prior.contains("\(row.id)/\(row.updatedAt?.timeIntervalSince1970 ?? 0)")
                    else { continue }
                    notifications.append(
                        (
                            HermNotice(
                                kind: row.phase == .attention ? .failure : .information, source: .kanban,
                                profileID: workspace.model.profileScopeID, sourceID: card.id,
                                eventID: String(row.updatedAt?.timeIntervalSince1970 ?? stamp.timeIntervalSince1970),
                                gatewayID: workspace.id, boardSlug: card.boardSlug), nil
                        ))
                }
            }
        }
        let routines = control.routineReferences
        let freshRoutines =
            connected && control.refreshState(for: "cron.jobs")?.lastSuccess != nil
            && control.refreshState(for: "cron.jobs")?.isStale == false
        if freshRoutines {
            var current: [String: String] = [:]
            for routine in routines {
                guard let stamp = routine.run?.id ?? routine.job.lastRunAt else { continue }
                let key = "\(routine.profileID ?? "")/\(routine.job.id)"
                let event = stamp + "/" + (routine.run?.status ?? routine.job.lastStatus ?? "")
                current[key] = event
                if let previous = flow.routineStamps, previous[key] != event, !routine.running {
                    notifications.append(
                        (
                            HermNotice(
                                kind: routine.needsAttention ? .failure : .completion, source: .routine,
                                profileID: routine.profileID, sourceID: routine.job.id, eventID: event,
                                gatewayID: workspace.id), nil
                        ))
                }
            }
            if flow.routineStamps != current {
                workspace.model.interruptionCoordinator?.reconcileRoutines(
                    profileID: control.routineProfileID, jobIDs: Set(routines.map { $0.job.id }),
                    gatewayID: workspace.id)
            }
            flow.routineStamps = current
        }
        let quotas = control.providerQuotas
        if connected, !quotas.isEmpty, quotas != flow.quota {
            if let prior = flow.quota,
                let provider = EdgeQuotaBands.droppedProvider(
                    from: EdgeQuotaBands.bands(prior), to: EdgeQuotaBands.bands(quotas)),
                let before = prior.first(where: { $0.provider == provider }),
                let after = quotas.first(where: { $0.provider == provider })
            {
                notifications.append(
                    (
                        HermNotice(
                            kind: .quota, source: .quota, profileID: workspace.model.profileScopeID,
                            sourceID: provider, eventID: String(after.updatedAt.timeIntervalSince1970),
                            gatewayID: workspace.id
                        ), EdgeQuotaChange(previous: before, current: after)
                    ))
            }
            flow.quota = quotas
        }
        if !connected { flow.quota = nil }
        workflows[workspace.id] = flow

        var tasks = Self.project(workspace, failures: failures)
        for var row in flow.kanban.rows(
            isCurrent: freshBoard, boardNames: KanbanBoardSummary.names(control.kanbanBoards))
        {
            row.gatewayID = workspace.id
            row.gatewayName = workspace.settings.name
            tasks.append(row)
        }
        for routine in routines where routine.running || routine.needsAttention {
            let row = routine.row
            tasks.append(
                EdgeNotchTask(
                    id: row.id, gatewayID: workspace.id, gatewayName: workspace.settings.name, title: row.title,
                    phase: row.phase, statusLabel: row.statusLabel, detail: row.detail, updatedAt: row.updatedAt,
                    isCurrent: false, isStatusCurrent: freshRoutines, session: nil, routine: routine))
        }
        for (notice, quota) in notifications { announce?(notice, quota) }
        guard
            rows[workspace.id] != tasks || connections[workspace.id] != connected
                || priorCount != flow.attentionCount
        else { return false }
        rows[workspace.id] = tasks
        connections[workspace.id] = connected
        workspace.model.updateLiveBotWork(
            tasks.compactMap {
                $0.liveBotWork(scopeProfileID: workspace.model.profileScopeID, currentSessionID: nil)
            })
        return true
    }

    static func project(_ workspace: SecondaryGatewayWorkspace, failures: [HermNotice]) -> [EdgeNotchTask] {
        let model = workspace.model
        let online = model.isHermesConnected
        let sessions = workspace.activitySessions
        let requests = model.sessionAttention
        let indexed = model.indexedAttention(requests)
        var rows = EdgeNotchTask.build(
            current: nil, sessions: sessions, currentSessionIDs: [],
            isOnline: online, attention: indexed)
        func sessionRow(id: String, profileID: String?) -> HermesSession {
            if let row = sessions.first(where: { $0.id == id && $0.profileID == profileID }) { return row }
            let reference = HermesSession(
                id: id, profileID: profileID, title: "", preview: "",
                startedAt: nil, messageCount: 0, source: HermesFeatureIDs.sessionSource)
            return workspace.indexedChatSession(reference) ?? reference
        }
        var represented = Set(rows.compactMap(\.attentionRequest))
        for (owner, decision) in requests.sorted(by: { $0.key < $1.key }) {
            let target = decision.responseTarget
            let session = sessionRow(id: model.rowSessionID(owner), profileID: decision.ownerProfileID)
            if let target {
                guard represented.insert(target).inserted else { continue }
            } else if decision.profileID == nil || rows.contains(where: { $0.session?.scopedID == session.scopedID }) {
                continue
            }
            rows.append(
                EdgeNotchTask(
                    id: session.id, title: session.displayTitle, phase: .attention, statusLabel: decision.status.label,
                    detail: decision.summary, updatedAt: session.lastUpdatedAt, isCurrent: false,
                    isStatusCurrent: online, session: session, choices: decision.choices, attentionRequest: target,
                    attentionState: decision.status.activityState))
        }
        for failure in failures where failure.gatewayID == workspace.id {
            let session = sessionRow(id: failure.sourceID, profileID: failure.profileID)
            if rows.contains(where: { $0.session?.scopedID == session.scopedID && $0.phase == .attention }) {
                continue
            }
            rows.removeAll { $0.session?.scopedID == session.scopedID }
            rows.append(
                EdgeNotchTask(
                    id: session.id, title: session.displayTitle, phase: .attention, statusLabel: "Failed",
                    detail: "Open the session to inspect the failure", updatedAt: failure.createdAt,
                    isCurrent: false, isStatusCurrent: online, session: session, isFailure: true))
        }
        let bots = workspace.bots
        let defaultBot = bots.bots.first(where: \.isDefault)
        return rows.map { row in
            var row = row
            row.gatewayID = workspace.id
            row.gatewayName = workspace.settings.name
            row.gatewayInstanceID = model.notificationInstanceID
            if let target = row.attentionRequest { row.answerState = model.attentionAnswers[target] }
            if let assignee = row.kanbanTask?.assignee, !assignee.isEmpty {
                row.gatewayBot = KanbanModelMetadataPresentation.bot(for: assignee, in: bots.bots)
            } else if let profileID = row.botProfileID {
                row.gatewayBot = bots.botsByID[profileID]
            } else if row.session != nil || row.isCurrent {
                row.gatewayBot = defaultBot
            }
            row.gatewayBotImage = row.gatewayBot.flatMap { bots.avatarImages[$0.id] }
            return row
        }
    }
}
