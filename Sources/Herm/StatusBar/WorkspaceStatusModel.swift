import AppKit
import Combine
import CoreGraphics
import Foundation

/// A change counted in the status bar's return summary.
struct StatusBarEvent {
    enum Kind { case finished, asked, failed }
    let time: Date
    let kind: Kind
}

/// Gathers the bar's inputs from their owners without observing the whole
/// DockModel or ControlCenterModel, and records what Herm sees change.
@MainActor
final class WorkspaceStatusModel: ObservableObject {
    struct TerminalProcessScope: Equatable {
        let identity: String
        let directory: String
    }

    struct TerminalScope: Equatable {
        let identity: String
        let directory: String
        let repositoryID: String?
        let fingerprint: String?
        var processes: TerminalProcessScope { .init(identity: identity, directory: directory) }
    }

    @Published private(set) var layout = StatusBarLayout()
    /// When Hermes went offline, for the stale slot.
    @Published private(set) var staleSince: Date?
    /// After an idle stretch: what changed while you were away.
    @Published private(set) var returnSummary: (since: Date, text: String)?
    /// The Activity tray, shared so the ⌘J registry command and the bar button agree.
    @Published var isTrayPresented = false
    @Published private(set) var terminalScope: TerminalScope?
    private let startedAt: Date
    private let now: () -> Date
    private(set) var events: [StatusBarEvent] = []
    private var input = StatusBarInput()
    private var signatures: [String: String] = [:]
    private var phases: [String: EdgeNotchTask.Phase] = [:]
    private var awaySince: Date?
    private var subscriptions = Set<AnyCancellable>()
    private var simulatorTask: Task<Void, Never>?
    private var simulatorVisible = false
    private var simulatorNextRead: ContinuousClock.Instant?
    var readSimulator: () async -> String? = { await HermesLocalSimulator.bootedName() }
    private var taskSummaryRefresh: Task<Void, Never>?
    private var taskSummaryEnabled = false
    private var localTaskSummary = TaskStatusCounts()
    private var clock: AnyCancellable?
    private var calendar: SystemCalendarService?
    private var calendarSubscription: AnyCancellable?
    private var monitorsTerminalTests = false
    private let preferences: StatusBarPreferences
    private weak var edge: EdgeNotchState?
    private weak var model: DockModel?
    private weak var control: ControlCenterModel?

    init(preferences: StatusBarPreferences = .shared, now: @escaping () -> Date = Date.init) {
        self.preferences = preferences
        self.now = now
        startedAt = now()
    }

    func attach(
        edge: EdgeNotchState, model: DockModel, control: ControlCenterModel, pullRequests: PullRequestCenterModel
    ) {
        guard self.edge !== edge || self.model !== model || self.control !== control else { return }
        subscriptions.removeAll()
        taskSummaryRefresh?.cancel()
        localTaskSummary = TaskStatusCounts()
        input.taskSummary = TaskStatusCounts()
        clock = nil
        self.edge = edge
        self.model = model
        self.control = control
        let sources = control.taskSuggestionSources
        let disabledKey = TaskSourcePreferences.storageKey(for: model.gatewaySettings)
        let hiddenKey = TaskSuggestionMemory.hiddenKey(for: model.gatewaySettings)
        Publishers.MergeMany([
            control.$globalKanbanTasks.map { _ in () }.eraseToAnyPublisher(),
            control.$globalKanbanIsCurrent.map { _ in () }.eraseToAnyPublisher(),
            control.taskLinks.$parks.map { _ in () }.eraseToAnyPublisher(),
            control.taskLinks.$failures.map { _ in () }.eraseToAnyPublisher(),
            sources.$items.map { _ in () }.eraseToAnyPublisher(),
            sources.$state.map { _ in () }.eraseToAnyPublisher(),
            sources.$providers.map { _ in () }.eraseToAnyPublisher(),
            sources.$projectByRepository.map { _ in () }.eraseToAnyPublisher(),
            control.$projectProfileID.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            HermPreferenceChanges.publisher { [$0.string(forKey: disabledKey), $0.string(forKey: hiddenKey)] },
        ])
        .debounce(for: .milliseconds(150), scheduler: DispatchQueue.main)
        .sink { [weak self] _ in self?.refreshLocalTaskSummary() }
        .store(in: &subscriptions)
        let primaryOffline = model.$status.map { $0 == .offline }.removeDuplicates()
        primaryOffline
            .combineLatest(edge.$hasSecondaryConnection).map { $0 && !$1 }.removeDuplicates()
            .sink { [weak self] in self?.update(\.isOffline, $0) }.store(in: &subscriptions)
        edge.$peerTaskCounts.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.publishTaskSummary() }.store(in: &subscriptions)
        edge.$tasks.sink { [weak self] in self?.observe($0) }
            .store(in: &subscriptions)
        edge.$botActivity.combineLatest(edge.$bots, primaryOffline)
            .map { board, roster, offline in
                offline ? [] : board.working.compactMap { id in roster.first { $0.id == id } }
            }
            .removeDuplicates()
            .sink { [weak self] in self?.update(\.workingBots, $0) }
            .store(in: &subscriptions)
        control.$cronJobs.combineLatest(
            control.$routineProfileID,
            control.$projectionRefreshStates.map { $0["cron.jobs"]?.isStale == true }.removeDuplicates()
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self, weak control] _, _, _ in
            guard let control else { return }
            let routines = control.refreshState(for: "cron.jobs")?.isStale == true ? [] : control.cronJobs
            let references = routines.map { job in
                RoutineReference(profileID: control.profileForRoutine(job), job: job, run: nil)
            }
            guard let self, input.routines != references else { return }
            update(\.routines, references)
        }.store(in: &subscriptions)
        control.$developmentContext.sink { [weak self] in self?.update(\.repository, $0) }.store(in: &subscriptions)
        model.$todoPlan.combineLatest(model.$sessionID).sink { [weak self] plan, session in
            self?.update(\.plan, plan?.sessionID == session ? plan : nil)
        }.store(in: &subscriptions)
        model.$queuedPrompts.combineLatest(model.$sessionID).sink { [weak self] queue, session in
            self?.update(\.queuedCount, queue.filter { $0.sessionID == session }.count)
        }.store(in: &subscriptions)
        pullRequests.recordUpdates.combineLatest(pullRequests.$viewerLogin).sink {
            [weak self] records, login in
            self?.input.viewerLogin = login
            self?.update(\.pullRequests, records)
        }.store(in: &subscriptions)
        preferences.objectWillChange.sink { [weak self] in
            // Fires before the change lands.
            DispatchQueue.main.async { self?.preferencesChanged() }
        }.store(in: &subscriptions)
        GatewayConnectionStore.shared.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async {
                self?.refreshSimulator()
                self?.rebuild()
            }
        }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification).sink { [weak self] _ in
            self?.loadCalendar(refreshAccess: true)
        }.store(in: &subscriptions)
        TerminalWorkspaceStore.shared.verificationChanges.sink { [weak self] in
            guard let self, self.preferences.isEnabled, self.monitorsTerminalTests else { return }
            self.updateFailedTest(in: self.terminalScope)
            self.rebuild()
        }.store(in: &subscriptions)
        preferencesChanged()
    }

    func openActivity() {
        isTrayPresented = true
    }

    func toggleActivity() {
        if isTrayPresented {
            isTrayPresented = false
        } else {
            openActivity()
        }
    }

    func dismissReturnSummary() { returnSummary = nil }

    func updateTerminalScope(_ scope: TerminalScope?, tests: Bool) {
        let scope = scope.map {
            tests
                ? $0
                : TerminalScope(
                    identity: $0.identity, directory: $0.directory, repositoryID: nil, fingerprint: nil)
        }
        guard terminalScope != scope || monitorsTerminalTests != tests else { return }
        if terminalScope?.processes != scope?.processes { input.localServer = nil }
        if terminalScope != scope { terminalScope = scope }
        monitorsTerminalTests = tests
        updateFailedTest(in: tests ? scope : nil)
        rebuild()
    }

    func monitorTerminals(in scope: TerminalProcessScope?, servers: Bool) async {
        if !servers || scope == nil, input.localServer != nil { update(\.localServer, nil) }
        guard let scope, servers else { return }
        var delay = WorkspaceRefreshDelay(seconds: 15, maximum: 60)
        while !Task.isCancelled {
            let workspaces = TerminalWorkspaceStore.shared.tabs(
                identity: scope.identity, directory: scope.directory)
            let roots = workspaces.flatMap { $0.tabs.sessions.map(\.shellProcessID) }.filter { $0 > 0 }
            let reachable = try? await LocalServerDiscovery.discover(roots: roots)
            guard !Task.isCancelled, terminalScope?.processes == scope else { return }
            let changed = input.localServer != reachable?.first
            if changed { update(\.localServer, reachable?.first) }
            do { try await Task.sleep(for: delay.next(changed: changed), tolerance: .seconds(1)) } catch { return }
        }
    }

    private func updateFailedTest(in scope: TerminalScope?) {
        guard let scope, scope.repositoryID != nil, scope.fingerprint != nil else {
            input.failedTest = nil
            return
        }
        let workspaces = TerminalWorkspaceStore.shared.tabs(identity: scope.identity, directory: scope.directory)
        let runs = workspaces.flatMap { workspace in
            workspace.tabs.sessions.compactMap { shell in
                shell.lastVerificationRun.map { ($0, workspace.extraID, shell.id) }
            }
        }
        input.failedTest = Self.failedTest(in: runs, scope: scope)
    }

    static func failedTest(
        in runs: [(run: VerificationRun, tabID: UUID?, shellID: UUID)], scope: TerminalScope
    ) -> StatusBarEntry.Action? {
        guard let repositoryID = scope.repositoryID, let fingerprint = scope.fingerprint else { return nil }
        let currentTests = runs.filter { item in
            item.run.recipeID.hasPrefix("test:")
                && item.run.isCurrent(repositoryFingerprint: fingerprint, repositoryID: repositoryID)
        }
        guard let (run, tabID, shellID) = currentTests.max(by: { $0.run.startedAt < $1.run.startedAt }),
            run.isComplete, let code = run.exitCode, code > 0, code < 128
        else { return nil }
        return .terminal(identity: scope.identity, tabID: tabID, shellID: shellID)
    }

    // MARK: - Observation

    private func update<Value>(_ path: WritableKeyPath<StatusBarInput, Value>, _ value: Value) {
        input[keyPath: path] = value
        rebuild()
    }

    func monitorTasks() async {
        while !Task.isCancelled {
            if let control {
                control.refreshGlobalKanban(trigger: .background)
                if let scope = taskSourceScope(for: control) {
                    let sources = control.taskSuggestionSources
                    sources.updateScope(scope)
                    sources.refreshProviders(force: false)
                    sources.refreshIfStale(resolve: { [weak control] path in
                        await control?.projectGitHubRemote(path: path)
                    })
                }
                refreshLocalTaskSummary()
            }
            do { try await Task.sleep(for: .seconds(300)) } catch { return }
        }
    }

    private func taskSourceScope(for control: ControlCenterModel) -> TaskSourceModel.Scope? {
        guard let gateway = model?.gatewaySettings else { return nil }
        let disabled = UserDefaults.standard.string(forKey: TaskSourcePreferences.storageKey(for: gateway)) ?? ""
        return .local(
            control: control, gateway: gateway,
            githubEnabled: !TaskSourcePreferences.disabled(from: disabled).contains(.github))
    }

    private func refreshLocalTaskSummary() {
        taskSummaryRefresh?.cancel()
        guard preferences.isEnabled, preferences.isOn(.taskSummary), let control else { return }
        var snapshot = WorkspaceTaskSummaryInput(
            tasks: control.globalKanbanTasks, tasksAreCurrent: control.globalKanbanIsCurrent,
            parked: Array(control.taskLinks.parks.keys), failures: control.taskLinks.failures)
        let sources = control.taskSuggestionSources
        if let scope = taskSourceScope(for: control), scope == sources.scope, let gateway = model?.gatewaySettings {
            let states =
                (scope.githubEnabled ? [sources.state] : []) + sources.providers.values.filter(\.connected).map(\.state)
            snapshot.sources = .init(
                batches: [sources.items] + TaskSourceModel.externalSources.map { sources.providers[$0]?.items ?? [] },
                isLoaded: states.contains(.loaded),
                isStale: states.contains(where: \.isFailure)
                    || sources.providers.values.contains(where: \.requiresKeychainAccess),
                projectByRepository: sources.projectByRepository,
                hidden: UserDefaults.standard.string(forKey: TaskSuggestionMemory.hiddenKey(for: gateway)) ?? "")
        }
        taskSummaryRefresh = Task { [weak self, snapshot] in
            guard !Task.isCancelled else { return }
            let worker = Task.detached(priority: .utility) { snapshot.counts() }
            let counts = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled else { return }
            localTaskSummary = counts
            publishTaskSummary()
        }
    }

    private func publishTaskSummary() {
        guard preferences.isEnabled, preferences.isOn(.taskSummary) else { return }
        var counts = edge?.peerTaskCounts ?? TaskStatusCounts()
        if let local = localTaskSummary.needsYou {
            counts.needsYou = (counts.needsYou ?? 0) + local
        }
        if let local = localTaskSummary.toPlan { counts.toPlan = local }
        counts.sourcesStale = counts.sourcesStale || localTaskSummary.sourcesStale
        if counts != input.taskSummary { update(\.taskSummary, counts) }
    }

    private func observe(_ tasks: [EdgeNotchTask]) {
        let now = now()
        for task in tasks where task.isStatusCurrent {
            let id = task.presentationID
            let previous = phases[id]
            let phase = task.isQueued ? EdgeNotchTask.Phase.pending : task.phase
            phases[id] = phase
            if phase == .working {
                let signature = "\(task.statusLabel)\u{1F}\(task.detail ?? "")"
                if previous != .working || signatures[id] != signature {
                    signatures[id] = signature
                    input.lastChange[id] = previous == nil ? task.updatedAt.map { min($0, now) } ?? now : now
                }
            } else if previous != phase, previous != nil || now.timeIntervalSince(startedAt) > 10 {
                let isFailure = task.isFailure || task.resolvedAttentionState == .failed
                switch phase {
                case .attention:
                    record(isFailure ? .failed : .asked, at: now)
                case .finished:
                    record(isFailure ? .failed : .finished, at: now)
                default: break
                }
            }
        }
        // Stale rows still carry identities. An offline inventory can also be temporarily empty.
        if !input.isOffline {
            let seen = Set(tasks.map(\.presentationID))
            for id in Set(phases.keys).subtracting(seen) {
                phases[id] = nil
                signatures[id] = nil
                input.lastChange[id] = nil
            }
        }
        input.tasks = tasks
        rebuild()
    }

    private func record(_ kind: StatusBarEvent.Kind, at time: Date) {
        events.insert(StatusBarEvent(time: time, kind: kind), at: 0)
        if events.count > 200 { events.removeLast(events.count - 200) }
    }

    private func preferencesChanged() {
        if preferences.isEnabled {
            if clock == nil {
                clock = Timer.publish(every: 30, tolerance: 5, on: .main, in: .common).autoconnect()
                    .sink { [weak self] _ in self?.tickFired() }
            }
        } else {
            clock = nil
            awaySince = nil
        }
        let summaryIsOn = preferences.isEnabled && preferences.isOn(.taskSummary)
        if taskSummaryEnabled != summaryIsOn {
            taskSummaryEnabled = summaryIsOn
            if summaryIsOn {
                publishTaskSummary()
                refreshLocalTaskSummary()
            } else {
                taskSummaryRefresh?.cancel()
                localTaskSummary = TaskStatusCounts()
                input.taskSummary = TaskStatusCounts()
            }
        }
        input.enabled = preferences.enabledItems
        input.stalledAfter = TimeInterval(preferences.stalledMinutes * 60)
        loadCalendar()
        refreshSimulator()
        rebuild()
    }

    private func rebuild() {
        guard preferences.isEnabled else { return }
        input.mode = GatewayConnectionStore.shared.launchSettings.mode
        input.now = now()
        input.nextMeeting = nextMeeting(after: input.now)
        let next = StatusBarLayout.make(input)
        if next.isStale, staleSince == nil {
            staleSince = input.now
        } else if !next.isStale, staleSince != nil {
            staleSince = nil
        }
        if next != layout { layout = next }
    }

    private func tickFired() {
        guard preferences.isEnabled else { return }
        checkIdle()
        loadCalendar()
        rebuild()
    }

    /// Idle comes from the system's last input time, so nothing is tracked per keystroke.
    private func checkIdle() {
        let minutes = preferences.returnSummaryMinutes
        guard minutes > 0 else { return }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        if idle >= TimeInterval(minutes * 60) {
            if awaySince == nil { awaySince = now().addingTimeInterval(-idle) }
        } else if idle < 60, let since = awaySince {
            awaySince = nil
            returnSummary = Self.summary(events.filter { $0.time >= since }).map { (since, $0) }
        }
    }

    /// "3 finished · 1 needs you · 1 failed", or nil when nothing changed.
    static func summary(_ events: [StatusBarEvent]) -> String? {
        let parts: [(StatusBarEvent.Kind, String)] = [
            (.finished, "finished"), (.asked, "need you"), (.failed, "failed"),
        ]
        let text = parts.compactMap { kind, label -> String? in
            let count = events.filter { $0.kind == kind }.count
            guard count > 0 else { return nil }
            return "\(count) \(kind == .asked && count == 1 ? "needs you" : label)"
        }
        return text.isEmpty ? nil : text.joined(separator: " · ")
    }

    // MARK: - Calendar and simulator

    private func calendarService() -> SystemCalendarService {
        if let calendar { return calendar }
        let service = SystemCalendarService(includesReminders: false)
        calendar = service
        calendarSubscription = service.$items.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.rebuild() }
        return service
    }

    private var showsMacCalendar: Bool {
        GatewayConnectionStore.isLocalBackend && preferences.isEnabled && preferences.isOn(.nextMeeting)
            && (UserDefaults.standard.object(forKey: SystemCalendarService.enabledKey) as? Bool ?? true)
    }

    private func nextMeeting(after now: Date) -> CalendarItem? {
        guard showsMacCalendar, let calendar, calendar.eventAccess == .granted else { return nil }
        let hidden = Set(
            (UserDefaults.standard.string(forKey: SystemCalendarService.hiddenSourcesKey) ?? "")
                .split(separator: "\n"))
        return calendar.items.filter { item in
            item.isEvent && !item.isAllDay && item.start > now
                && (item.sourceID.map { !hidden.contains(Substring($0)) } ?? true)
        }.min { $0.start < $1.start }
    }

    private func loadCalendar(refreshAccess: Bool = false) {
        guard showsMacCalendar else {
            calendar?.setEnabled(false)
            return
        }
        let service = calendarService()
        service.setEnabled(true)
        if refreshAccess { service.refresh() }
        guard service.eventAccess == .granted else { return }
        service.load(DateInterval(start: Calendar.current.startOfDay(for: .now), duration: 2 * 86_400))
    }

    func setSimulatorVisible(_ visible: Bool) {
        simulatorVisible = visible
        refreshSimulator()
    }

    private func refreshSimulator() {
        guard preferences.isEnabled, preferences.isOn(.simulator), BackendReach.access(.simulator) == .direct else {
            simulatorTask?.cancel()
            simulatorTask = nil
            simulatorNextRead = nil
            if input.bootedSimulator != nil { update(\.bootedSimulator, nil) }
            return
        }
        guard simulatorVisible else {
            simulatorTask?.cancel()
            simulatorTask = nil
            return
        }
        guard simulatorTask == nil else { return }
        // A brief hide and reveal should not launch the same helpers twice.
        simulatorTask = Task { [weak self, readSimulator, simulatorNextRead] in
            if let simulatorNextRead { try? await Task.sleep(until: simulatorNextRead, clock: .continuous) }
            while !Task.isCancelled {
                HermPerformanceRecorder.mark("simulator.poll")
                let name = await readSimulator()
                guard !Task.isCancelled, self != nil else { return }
                self?.simulatorNextRead = .now + .seconds(120)
                self?.update(\.bootedSimulator, name)
                try? await Task.sleep(for: .seconds(120))
            }
        }
    }

    deinit {
        simulatorTask?.cancel()
        taskSummaryRefresh?.cancel()
    }
}

struct WorkspaceTaskSummaryInput: Sendable {
    struct Sources: Sendable {
        let batches: [[TaskSourceItem]]
        let isLoaded: Bool
        let isStale: Bool
        let projectByRepository: [String: String]
        let hidden: String
    }

    let tasks: [KanbanTaskSummary]
    let tasksAreCurrent: Bool
    let parked: [KanbanTaskIdentity]
    let failures: Set<KanbanTaskIdentity>
    var sources: Sources?

    func counts() -> TaskStatusCounts {
        var counts = TaskStatusCounts()
        if tasksAreCurrent {
            let parked = Set(parked).subtracting(failures)
            counts.needsYou = tasks.count {
                !parked.contains($0.taskIdentity) && TaskWorkspacePresentation.includes($0, in: .inbox)
            }
        }
        if let sources {
            counts.sourcesStale = sources.isStale
            if sources.isLoaded || sources.batches.contains(where: { !$0.isEmpty }) {
                let items = TaskSourcePresentation.merge(sources.batches)
                counts.toPlan =
                    TaskSourcePresentation.suggestions(
                        items, in: .everything, projectByRepository: sources.projectByRepository,
                        planned: TaskSourcePresentation.plannedTasks(tasks),
                        hidden: TaskSuggestionMemory.hidden(from: sources.hidden)
                    ).visible.count
            }
        }
        return counts
    }
}
