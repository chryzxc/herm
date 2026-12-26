import Combine
import Foundation
import Testing

@testable import Herm

@MainActor
struct StatusBarLayoutTests {
    @Test func tasksSummaryShowsCountsWithoutNavigationAndHonorsTheToggle() throws {
        var input = StatusBarInput()
        #expect(!StatusBarLayout.make(input).trailing.contains { $0.item == .taskSummary })
        input.taskSummary = .init(needsYou: 0, toPlan: 7, sourcesStale: true)
        let entry = try #require(StatusBarLayout.make(input).trailing.first { $0.item == .taskSummary })
        #expect(entry.action == .none)
        #expect(entry.taskSummary == input.taskSummary)
        input.enabled.remove(.taskSummary)
        #expect(!StatusBarLayout.make(input).trailing.contains { $0.item == .taskSummary })
    }

    @Test func backgroundTaskSummaryUsesTheLatestPeerCounts() async throws {
        let domain = "StatusBarTaskSummaryTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let preferences = StatusBarPreferences(defaults: defaults)
        preferences.isEnabled = true
        preferences.set(.nextMeeting, on: false)
        let status = WorkspaceStatusModel(preferences: preferences)
        let model = DockModel()
        let control = ControlCenterModel(capabilities: [])
        let pullRequests = PullRequestCenterModel()
        let edge = EdgeNotchState()
        control.globalKanbanTasks = [
            .init(id: "review", title: "Review", status: "review", detail: nil, priority: nil, assignee: nil),
            .init(id: "parked", title: "Parked", status: "blocked", detail: nil, priority: nil, assignee: nil),
        ]
        control.taskLinks.parks = [control.globalKanbanTasks[1].taskIdentity: "dependent"]
        control.globalKanbanIsCurrent = true

        func awaitCounts(_ expected: TaskStatusCounts) async throws {
            for _ in 0..<150 {
                if status.layout.trailing.first(where: { $0.item == .taskSummary })?.taskSummary == expected { return }
                try await Task.sleep(for: .milliseconds(5))
            }
            Issue.record("Tasks summary did not publish \(expected)")
        }

        edge.peerTaskCounts = .init(needsYou: 2)
        status.attach(edge: edge, model: model, control: control, pullRequests: pullRequests)
        edge.peerTaskCounts = .init(needsYou: 4, sourcesStale: true)
        try await awaitCounts(.init(needsYou: 5, sourcesStale: true))
        edge.peerTaskCounts = .init(needsYou: 3)
        try await awaitCounts(.init(needsYou: 4))
        control.globalKanbanIsCurrent = false
        try await awaitCounts(.init(needsYou: 3))
    }

    private func task(
        _ id: String, _ phase: EdgeNotchTask.Phase, failure: Bool = false, current: Bool = true
    ) -> EdgeNotchTask {
        EdgeNotchTask(
            id: id, title: id, phase: phase, statusLabel: "", detail: nil, updatedAt: nil,
            isCurrent: false, isStatusCurrent: current, session: nil, isFailure: failure)
    }

    @Test func visibilityUsesPersistedPreferencesAcrossHostModes() throws {
        let domain = "StatusBarVisibilityTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let preferences = StatusBarPreferences(defaults: defaults)
        #expect(!preferences.isVisible(inFloatingPanel: false))
        #expect(!preferences.isVisible(inFloatingPanel: true))

        preferences.isEnabled = true
        #expect(preferences.isVisible(inFloatingPanel: false))
        #expect(preferences.isVisible(inFloatingPanel: true))

        preferences.showsInFloating = false
        let restored = StatusBarPreferences(defaults: defaults)
        #expect(restored.isVisible(inFloatingPanel: false))
        #expect(!restored.isVisible(inFloatingPanel: true))

        restored.isEnabled = false
        let disabled = StatusBarPreferences(defaults: defaults)
        #expect(!disabled.isVisible(inFloatingPanel: false))
        #expect(!disabled.isVisible(inFloatingPanel: true))
    }

    @Test func aNewRunWithTheSameStatusStartsAFreshStalledClock() throws {
        let domain = "StatusBarStalledTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let preferences = StatusBarPreferences(defaults: defaults)
        preferences.isEnabled = true
        preferences.set(.stalled, on: true)
        preferences.set(.nextMeeting, on: false)
        let status = WorkspaceStatusModel(preferences: preferences)
        let edge = EdgeNotchState()
        let model = DockModel()
        let control = ControlCenterModel(capabilities: [])
        let pullRequests = PullRequestCenterModel()
        let working = EdgeNotchTask(
            id: "run", title: "Build", phase: .working, statusLabel: "Working", detail: nil,
            updatedAt: Date().addingTimeInterval(-600), isCurrent: false, isStatusCurrent: true, session: nil)
        edge.tasks = [working]
        status.attach(edge: edge, model: model, control: control, pullRequests: pullRequests)
        #expect(status.layout.trailing.contains { $0.item == .stalled })

        edge.tasks = [task("run", .finished)]
        edge.tasks = [working]
        #expect(!status.layout.trailing.contains { $0.item == .stalled })
    }

    @Test func reconnectOnlyCountsActualActivityTransitions() throws {
        let domain = "StatusBarReconnectTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let preferences = StatusBarPreferences(defaults: defaults)
        preferences.isEnabled = true
        preferences.set(.nextMeeting, on: false)
        var now = Date.now
        let status = WorkspaceStatusModel(preferences: preferences, now: { now })
        let edge = EdgeNotchState()
        let model = DockModel()
        let control = ControlCenterModel(capabilities: [])
        let pullRequests = PullRequestCenterModel()
        let current = [task("result", .finished), task("request", .attention), task("run", .working)]
        edge.tasks = current
        status.attach(edge: edge, model: model, control: control, pullRequests: pullRequests)

        now = now.addingTimeInterval(30)
        edge.tasks = [task("result", .finished, current: false)] + Array(current.dropFirst())
        edge.tasks = current
        #expect(status.events.isEmpty)

        model.status = .offline
        edge.tasks = []
        model.status = .idle
        edge.tasks = [current[0], current[1], task("run", .finished)]

        #expect(status.events.map(\.kind) == [.finished])
    }

    @Test func livePeerStaysVisibleWhenThePrimaryGoesOffline() throws {
        let domain = "StatusBarPeerTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let preferences = StatusBarPreferences(defaults: defaults)
        preferences.isEnabled = true
        let status = WorkspaceStatusModel(preferences: preferences)
        let edge = EdgeNotchState()
        let model = DockModel()
        let control = ControlCenterModel(capabilities: [])
        let pullRequests = PullRequestCenterModel()
        var remote = task("peer-run", .working)
        remote.gatewayID = "peer"
        edge.hasSecondaryConnection = true
        edge.tasks = [remote]
        status.attach(edge: edge, model: model, control: control, pullRequests: pullRequests)
        model.status = .offline
        #expect(!status.layout.isStale)
        #expect(status.layout.summary.running == [remote])
        edge.hasSecondaryConnection = false
        #expect(status.layout.isStale)
    }

    @Test func unchangedActivityDoesNotRepublishTheStaleTimestamp() throws {
        let domain = "StatusBarPublications.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let preferences = StatusBarPreferences(defaults: defaults)
        preferences.isEnabled = true
        preferences.set(.nextMeeting, on: false)
        let now = Date(timeIntervalSinceReferenceDate: 100)
        let status = WorkspaceStatusModel(preferences: preferences, now: { now })
        let edge = EdgeNotchState()
        let model = DockModel()
        let control = ControlCenterModel(capabilities: [])
        let pullRequests = PullRequestCenterModel()
        model.status = .idle
        status.attach(edge: edge, model: model, control: control, pullRequests: pullRequests)

        var timestamps: [Date?] = []
        let subscription = status.$staleSince.dropFirst().sink { timestamps.append($0) }
        edge.tasks = [task("run", .working)]
        edge.tasks = [task("run", .working)]
        #expect(timestamps.isEmpty)

        model.status = .offline
        edge.tasks = []
        model.status = .idle
        edge.tasks = []
        #expect(timestamps == [now, nil])
        withExtendedLifetime(subscription) {}
    }

    @Test func reachKeepsLocalOnlyResourcesOffRemoteGateways() {
        #expect(BackendReach.access(.hermes, mode: .cloud) == .viaHermes)
        #expect(BackendReach.access(.macCalendar, mode: .ssh) == .thisMac)
        #expect(BackendReach.access(.repositoryFiles, mode: .local) == .direct)
        #expect(!BackendReach.access(.repositoryFiles, mode: .remote).isAvailable)
        #expect(!BackendReach.access(.simulator, mode: .cloud).isAvailable)
        let link = BackendReach.access(.processLinks, mode: .ssh)
        #expect(link.isAvailable && link.reason != nil)
    }

    @Test func attentionBadgeOpensItsOwnPreview() throws {
        var input = StatusBarInput()
        input.tasks = [task("w", .working), task("ask", .attention), task("bad", .attention, failure: true)]
        let layout = StatusBarLayout.make(input)
        #expect(layout.summary.running.map(\.id) == ["w"])
        #expect(layout.summary.attention.map(\.id) == ["ask", "bad"])
        #expect(layout.chips.map(\.item) == [.needsYou])
        #expect(layout.chips.map(\.text) == ["2 need attention"])
        let badge = try #require(layout.chips.first)
        let attention = layout.preview(for: badge)
        #expect(badge.action == .preview)
        #expect(attention.title == "Needs attention")
        #expect(attention.icon == .warning)
        #expect(attention.rows.map(\.id) == input.tasks.dropFirst().map(\.presentationID))
        #expect(layout.preview.title == "Activity")
        #expect(layout.trailing.isEmpty)

        input.isOffline = true
        let offline = StatusBarLayout.make(input).preview(for: badge)
        #expect(offline.title == attention.title)
        #expect(offline.headline == "Hermes Agent is offline")
        #expect(offline.rows.isEmpty)
    }

    @Test func everyStatusItemHasAnItemSpecificPreview() {
        let layout = StatusBarLayout()
        let titles = StatusBarItem.allCases.map { item in
            let entry = StatusBarEntry(item: item, text: item.title, tone: .context, action: .none)
            let preview = layout.preview(for: entry)
            #expect(preview.title == item.title)
            return preview.title
        }
        #expect(!titles.contains(layout.preview.title))
        #expect(Set(titles).count == StatusBarItem.allCases.count)
    }

    @Test func heldPreviewShowsRecentNoticesAndCountsEarlierOnes() {
        let notices = [HermNotice.Kind.completion, .quota, .information].map { kind in
            HermNotice(kind: kind, source: .activity, profileID: nil, sourceID: kind.rawValue, eventID: "update")
        }
        let preview = StatusBarLayout.Preview.heldNotifications(notices, overflow: 8)
        #expect(preview.title == "Held notifications")
        #expect(preview.headline == "11 held notifications")
        #expect(preview.rows.map(\.id) == [notices[2].id, notices[1].id])
        #expect(preview.rows.allSatisfy { $0.action == .none })
        #expect(preview.footerAction == .none)

        let earlier = StatusBarLayout.Preview.heldNotifications([], overflow: 1)
        #expect(earlier.headline == "1 held notification")
        #expect(earlier.rows.isEmpty)
        #expect(earlier.detail != nil)
    }

    @Test func runningCountIsOptInWhileRunningWorkRemainsInActivity() {
        var input = StatusBarInput()
        input.tasks = [task("w", .working)]
        let defaultLayout = StatusBarLayout.make(input)
        #expect(defaultLayout.chips.isEmpty)
        #expect(defaultLayout.summary.running.map(\.id) == ["w"])

        input.enabled.insert(.agentActivity)
        let optedIn = StatusBarLayout.make(input)
        #expect(optedIn.trailing.first?.text == "1 running")
        #expect(optedIn.trailing.first?.action == .preview)
    }

    @Test func needsYouShowsEvenWhenEverythingIsOff() {
        var input = StatusBarInput()
        input.enabled = []
        input.tasks = [task("w", .working), task("ask", .attention)]
        let layout = StatusBarLayout.make(input)
        #expect(layout.chips.map(\.text) == ["1 needs attention"])
    }

    @Test func stalledNeedsQuietTimePastTheThreshold() {
        var input = StatusBarInput()
        input.enabled = [.stalled]
        let working = task("w", .working)
        input.tasks = [working]
        input.lastChange = [working.presentationID: input.now.addingTimeInterval(-60)]
        #expect(!StatusBarLayout.make(input).trailing.contains { $0.item == .stalled })
        input.lastChange = [working.presentationID: input.now.addingTimeInterval(-6 * 60)]
        #expect(StatusBarLayout.make(input).trailing.map(\.text) == ["w stalled 6m"])
    }

    @Test func repositoryItemsHideOnRemoteGateways() {
        var input = StatusBarInput()
        input.enabled.insert(.unpushed)
        var repository = RepositorySnapshot(
            path: "/work/app", branch: "main", changedFiles: 0, latestCommit: "abc", isGitRepository: true)
        repository.aheadCount = 2
        input.repository = repository
        #expect(StatusBarLayout.make(input).trailing.contains { $0.item == .unpushed })
        input.mode = .cloud
        #expect(!StatusBarLayout.make(input).trailing.contains { $0.item == .unpushed })
    }

    @Test func eachSourceControlPreferenceRequestsRepositoryDetailsIndependently() throws {
        let domain = "StatusBarRepositoryTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let preferences = StatusBarPreferences(defaults: defaults)
        for item in StatusBarItem.allCases where item.group == .sourceControl {
            #expect(!preferences.needsRepositoryDetails)
            preferences.set(item, on: true)
            #expect(StatusBarPreferences(defaults: defaults).needsRepositoryDetails)
            preferences.set(item, on: false)
        }
    }

    @Test func sourceControlItemsUseCurrentLocalDataAndOpenChanges() throws {
        var input = StatusBarInput()
        input.repository = RepositorySnapshot(
            path: "/work", branch: "topic", changedFiles: 4, latestCommit: "", isGitRepository: true,
            stagedFiles: 2, unstagedFiles: 1, untrackedFiles: 1, behindCount: 3)
        #expect(StatusBarLayout.make(input).trailing.isEmpty)
        input.enabled = [.branch, .workingTree, .behind]
        let entries = StatusBarLayout.make(input).trailing
        #expect(entries.map(\.text) == ["3 behind", "4 changed files", "topic"])
        #expect(entries.allSatisfy { $0.action == .tab(.changes) })
        let changes = try #require(entries.first { $0.item == .workingTree })
        #expect(changes.help.contains("2 staged · 1 unstaged · 1 untracked"))
        input.repository?.conflictedFiles = 1
        input.repository?.behindCount = nil
        let conflict = try #require(StatusBarLayout.make(input).trailing.first)
        #expect(conflict.text == "1 conflict")
        #expect(conflict.tone == .problem)
        input.repository?.isStale = true
        #expect(StatusBarLayout.make(input).trailing.isEmpty)
        input.repository?.isStale = false
        input.repository?.statusError = "Unavailable"
        #expect(StatusBarLayout.make(input).trailing.isEmpty)
        input.repository?.statusError = nil
        input.mode = .ssh
        #expect(StatusBarLayout.make(input).trailing.isEmpty)
        input.mode = .local
        input.repository?.changedFiles = 0
        input.repository?.conflictedFiles = 0
        input.repository?.behindCount = 0
        #expect(StatusBarLayout.make(input).trailing.map(\.item) == [.branch])
    }

    @Test func eachFoldKeepsEveryHiddenItemInOverflowOnce() {
        var input = StatusBarInput()
        input.tasks = [task("pending", .attention)]
        input.enabled = [.queued, .taskSummary]
        input.queuedCount = 2
        input.taskSummary = .init(needsYou: 1)
        let layout = StatusBarLayout.make(input)
        for fold in WorkspaceStatusBar.folds(chips: 1, trailing: 2, hasResources: true) {
            let visible = Array(layout.chips.prefix(fold.chips)) + Array(layout.trailing.prefix(fold.trailing))
            let hidden = fold.overflow(chips: layout.chips, trailing: layout.trailing)
            #expect((visible + hidden).map(\.item) == [.needsYou, .taskSummary, .queued])
        }
    }

    @Test func trailingDropsBeforeChipsFold() {
        let folds = WorkspaceStatusBar.folds(chips: 2, trailing: 2)
        #expect(folds.map(\.trailing) == [2, 1, 0, 0, 0])
        #expect(folds.map(\.chips) == [2, 2, 2, 1, 0])
    }

    @Test func gatewayResourcesDefaultOnButCanBeHiddenIndependently() throws {
        let domain = "StatusBarGatewayResourcesTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let preferences = StatusBarPreferences(defaults: defaults)
        #expect(!preferences.isEnabled)
        #expect(preferences.isOn(.gatewayResources))
        preferences.isEnabled = true
        preferences.set(.gatewayResources, on: false)
        let restored = StatusBarPreferences(defaults: defaults)
        #expect(restored.isEnabled)
        #expect(!restored.isOn(.gatewayResources))
        restored.set(.gatewayResources, on: true)
        #expect(StatusBarPreferences(defaults: defaults).isOn(.gatewayResources))

        let folds = WorkspaceStatusBar.folds(chips: 2, trailing: 2, hasResources: true)
        #expect(folds.first?.hasResources == true)
        #expect(folds.dropFirst().allSatisfy { !$0.hasResources })
        #expect(folds.dropFirst().first?.trailing == 2)
    }

    @Test func previewShowsAtMostTwoAttentionItems() {
        var input = StatusBarInput()
        input.tasks = [
            task("running", .working), task("first", .attention), task("second", .attention),
            task("third", .attention), task("finished", .finished),
        ]
        let preview = StatusBarLayout.make(input).preview

        #expect(preview.headline == "3 need attention")
        #expect(preview.rows.map(\.title) == ["first", "second"])
        #expect(preview.rows.allSatisfy { $0.action == .none })
    }

    @Test func hoverPreviewsKeepTheRequestedWorkAndBotIdentity() throws {
        var input = StatusBarInput()
        var running = task("working", .working)
        running.profileID = "build-bot"
        input.tasks = [task("attention", .attention), running, task("result", .finished)]
        input.enabled.formUnion([.agentActivity, .readyToReview])
        let layout = StatusBarLayout.make(input)
        let active = try #require(layout.trailing.first { $0.item == .agentActivity })
        let review = try #require(layout.trailing.first { $0.item == .readyToReview })

        #expect(layout.preview(for: active).rows.map(\.title) == ["working"])
        #expect(active.action == .preview)
        #expect(layout.preview(for: active).rows.first?.task?.profileID == "build-bot")
        #expect(layout.preview(for: review).rows.map(\.title) == ["result"])
        #expect(review.action == .task(input.tasks[2]))

        input.tasks.append(task("second result", .finished))
        let multiple = StatusBarLayout.make(input)
        let results = try #require(multiple.trailing.first { $0.item == .readyToReview })
        #expect(results.action == .preview)
        #expect(Set(multiple.preview(for: results).rows.map(\.title)) == ["result", "second result"])
    }

    @Test func activityTrayKeepsTheTaskGatewayAndItsOwnStatus() {
        let local = BotActivityBoardTests.bot("shared")
        let peer = BotActivityBoardTests.bot("shared", chat: true)
        let images = [local.id: Data([1])]
        var request = task("question", .attention)
        request.profileID = peer.id
        request.gatewayID = "peer"
        request.gatewayBot = peer
        request.gatewayBotImage = Data([2])
        request.attentionState = .clarification
        let row = StatusBarLayout.Preview.Row(task: request)
        #expect(row.avatar(in: [local], images: images) == BotAvatarSource(bot: peer, imageData: Data([2])))
        #expect(row.botMood == .clarify)

        request.gatewayBotImage = nil
        #expect(StatusBarLayout.Preview.Row(task: request).avatar(in: [local], images: images)?.imageData == nil)
        request.gatewayBot = nil
        #expect(StatusBarLayout.Preview.Row(task: request).avatar(in: [local], images: images) == nil)

        let running = StatusBarLayout.Preview.Row(bot: local)
        #expect(running.avatar(in: [local], images: images) == BotAvatarSource(bot: local, imageData: Data([1])))
        #expect(running.botMood == .tool)
        #expect(StatusBarLayout.Preview.Row(task: task("result", .finished)).botMood == .done)
        #expect(StatusBarLayout.Preview.Row(task: task("error", .finished, failure: true)).botMood == .failed)
        #expect(StatusBarLayout.Preview.Row(task: task("stale", .working, current: false)).botMood == .offline)
    }

    @Test func runningPreviewKeepsTheNotchsWorkingBotsAcrossProfileSwitches() throws {
        let domain = "StatusBarWorkingBotsTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let preferences = StatusBarPreferences(defaults: defaults)
        preferences.isEnabled = true
        preferences.set(.nextMeeting, on: false)
        preferences.set(.agentActivity, on: true)
        let status = WorkspaceStatusModel(preferences: preferences)
        let edge = EdgeNotchState()
        let model = DockModel()
        let control = ControlCenterModel(capabilities: [])
        let pullRequests = PullRequestCenterModel()
        let bots = ["builder", "reviewer", "idle"].map { BotActivityBoardTests.bot($0) }
        var selectedWork = task("build", .working)
        selectedWork.profileID = "builder"
        edge.bots = bots
        edge.tasks = [selectedWork]
        status.attach(edge: edge, model: model, control: control, pullRequests: pullRequests)
        #expect(status.layout.preview.headline == "1 running")

        edge.botActivity = .resolve(
            roster: bots, live: [:],
            signals: BotActivitySignals(
                sessions: bots.dropLast().map {
                    BotSessionSignal(id: "session-\($0.id)", profileID: $0.id, isWorking: true)
                }))
        let runningEntry = try #require(status.layout.trailing.first { $0.item == .agentActivity })
        #expect(runningEntry.text == "2 running")
        #expect(status.layout.preview(for: runningEntry).rows.map(\.title) == ["build", "reviewer"])

        // The new profile has no running task rows, but the notch still sees both Bots.
        edge.tasks = [task("old", .working, current: false)]
        #expect(!status.layout.isStale)
        #expect(status.layout.preview.headline == "2 running")
        #expect(status.layout.preview(for: runningEntry).rows.compactMap(\.botID) == edge.railActivity.workingBotIDs)

        model.status = .offline
        #expect(status.layout.preview.rows.isEmpty)
    }

    @Test func previewUsesOneFallbackItemAndExplainsOfflineState() {
        var input = StatusBarInput()
        #expect(StatusBarLayout.make(input).preview.headline == "No current activity")

        input.tasks = [task("finished", .finished)]
        #expect(StatusBarLayout.make(input).preview.rows.map(\.title) == ["finished"])

        input.tasks += [task("running", .working), task("other", .working)]
        #expect(StatusBarLayout.make(input).preview.rows.map(\.title) == ["running"])

        input.tasks = [
            EdgeNotchTask(
                id: "old", title: "Stale", phase: .attention, statusLabel: "Blocked", detail: nil, updatedAt: nil,
                isCurrent: false, isStatusCurrent: false, session: nil)
        ]
        let stale = StatusBarLayout.make(input).preview
        #expect(stale.headline == "Activity status unavailable")
        #expect(stale.rows.isEmpty)

        input.tasks = []
        input.isOffline = true
        let offline = StatusBarLayout.make(input).preview
        #expect(offline.headline == "Hermes Agent is offline")
        #expect(offline.rows.isEmpty)
    }

    @Test func activityShortcutTogglesThePreview() {
        let status = WorkspaceStatusModel()
        status.toggleActivity()
        #expect(status.isTrayPresented)
        status.toggleActivity()
        #expect(!status.isTrayPresented)
        status.openActivity()
        #expect(status.isTrayPresented)
    }

    @Test func nearestScheduleHasPriorityAndLinksToTheExactItem() {
        var input = StatusBarInput()
        let job = CronSummary(
            id: "daily", name: "Session hygiene", schedule: "Daily", enabled: true,
            nextRun: input.now.addingTimeInterval(9 * 60 + 40).ISO8601Format())
        let routine = RoutineReference(profileID: "work", job: job, run: nil)
        input.routines = [routine]
        let meeting = CalendarItem(
            id: "event:standup", kind: .event(calendar: "Work", location: nil, attendees: [], url: nil),
            title: "Standup", start: input.now.addingTimeInterval(5 * 60))
        input.nextMeeting = meeting

        let first = StatusBarLayout.make(input).trailing
        #expect(first.map(\.text) == ["Standup in 5m"])
        #expect(first.first?.compactText == "Meeting in 5m")
        #expect(first.first?.action == .calendar(meeting))
        input.enabled.remove(.nextMeeting)
        let second = StatusBarLayout.make(input).trailing
        #expect(second.map(\.text) == ["Session hygiene in 10m"])
        #expect(second.first?.compactText == "Routine in 10m")
        #expect(second.first?.action == .routine(routine))

        input.enabled.insert(.processes)
        input.localServer = LocalPreviewServer(pid: 21, port: 5173)
        #expect(StatusBarLayout.make(input).trailing.map(\.item) == [.nextSchedule, .processes])
    }

    @Test func distantAndExpiredSchedulesLeaveTheSlotEmpty() {
        var input = StatusBarInput()
        input.nextMeeting = CalendarItem(
            id: "event:standup", kind: .event(calendar: "Work", location: nil, attendees: [], url: nil),
            title: "Standup", start: input.now.addingTimeInterval(1_801))
        #expect(StatusBarLayout.make(input).trailing.isEmpty)
        input.now = input.now.addingTimeInterval(1_802)
        #expect(StatusBarLayout.make(input).trailing.isEmpty)
    }

    @Test func allAvailableOptedInDeveloperShortcutsAppear() {
        var input = StatusBarInput()
        let server = LocalPreviewServer(pid: 21, port: 5173, processName: "Vite")
        input.localServer = server
        input.repository = RepositorySnapshot(
            path: "/work", branch: "main", changedFiles: 0, latestCommit: "abc", isGitRepository: true, aheadCount: 2)
        let result = StatusBarEntry.Action.terminal(identity: "session", tabID: UUID(), shellID: UUID())
        input.failedTest = result
        #expect(StatusBarLayout.make(input).trailing.isEmpty)

        input.enabled.formUnion([.verification, .processes, .unpushed])
        #expect(StatusBarLayout.make(input).trailing.map(\.action) == [result, .tab(.changes), .url(server.url)])
        input.failedTest = nil
        #expect(StatusBarLayout.make(input).trailing.map(\.action) == [.tab(.changes), .url(server.url)])
        input.repository?.isStale = true
        #expect(StatusBarLayout.make(input).trailing.map(\.action) == [.url(server.url)])
        input.mode = .ssh
        #expect(StatusBarLayout.make(input).trailing.isEmpty)
    }

    @Test func terminalLookupUsesTheExactSessionAndDirectory() {
        let store = TerminalWorkspaceStore()
        let id = UUID()
        let base = store.workspace(key: "session:/work:app")
        let extra = store.workspace(key: "session:extra:\(id.uuidString):/work:app")
        _ = store.workspace(key: "other:session:/work:app")
        _ = store.workspace(key: "session:extra:\(UUID().uuidString):/elsewhere:/work:app")

        let found = store.tabs(identity: "session", directory: "/work:app")
        #expect(found.count == 2)
        #expect(found.contains { $0.extraID == nil && $0.tabs === base })
        #expect(found.contains { $0.extraID == id && $0.tabs === extra })
    }

    @Test func terminalFailureRequiresCurrentEvidenceAndOpensTheRecordedShell() {
        let now = Date()
        let shell = UUID()
        let tab = UUID()
        let scope = WorkspaceStatusModel.TerminalScope(
            identity: "session", directory: "/work", repositoryID: "repo", fingerprint: "current")
        func run(_ code: Int, fingerprint: String = "current", at date: Date = .now) -> VerificationRun {
            VerificationRun(
                id: UUID(), recipeID: "test:swift test", repositoryID: "repo", repositoryFingerprint: fingerprint,
                command: "swift test", startedAt: date, finishedAt: date, exitCode: code, outputSummary: nil)
        }
        let failed = (run(1, at: now), Optional(tab), shell)
        #expect(
            WorkspaceStatusModel.failedTest(in: [failed], scope: scope)
                == .terminal(identity: "session", tabID: tab, shellID: shell))
        #expect(WorkspaceStatusModel.failedTest(in: [(run(1, fingerprint: "old"), nil, shell)], scope: scope) == nil)
        #expect(WorkspaceStatusModel.failedTest(in: [(run(130), nil, shell)], scope: scope) == nil)
        #expect(
            WorkspaceStatusModel.failedTest(
                in: [failed, (run(0, at: now.addingTimeInterval(1)), nil, UUID())], scope: scope) == nil)
    }

    @Test func gitRevisionDoesNotChangeTerminalDiscoveryScope() {
        let model = WorkspaceStatusModel()
        let initial = WorkspaceStatusModel.TerminalScope(
            identity: "session", directory: "/work", repositoryID: "repo", fingerprint: "first")
        let current = WorkspaceStatusModel.TerminalScope(
            identity: "session", directory: "/work", repositoryID: "repo", fingerprint: "second")
        #expect(initial != current)
        #expect(initial.processes == current.processes)
        model.updateTerminalScope(initial, tests: true)
        model.updateTerminalScope(current, tests: true)
        #expect(model.terminalScope?.fingerprint == "second")
        model.updateTerminalScope(current, tests: false)
        #expect(model.terminalScope?.fingerprint == nil)
        #expect(model.terminalScope?.processes == initial.processes)
    }

    @Test func durationsReadShort() {
        #expect(StatusBarLayout.minutes(20) == "now")
        #expect(StatusBarLayout.minutes(42 * 60) == "42m")
        #expect(StatusBarLayout.minutes(65 * 60) == "1h 5m")
        #expect(StatusBarLayout.minutes(24 * 3600) == "1d")
        #expect(StatusBarLayout.minutes(191 * 3600 + 47 * 60) == "7d 23h")
    }

    @Test func returnSummaryCountsWhatChanged() {
        func event(_ kind: StatusBarEvent.Kind) -> StatusBarEvent {
            StatusBarEvent(time: .now, kind: kind)
        }
        #expect(WorkspaceStatusModel.summary([]) == nil)
        #expect(
            WorkspaceStatusModel.summary([event(.finished), event(.finished), event(.asked)])
                == "2 finished · 1 needs you")
    }
}
