import Foundation
import Observation
import Testing

@testable import Herm

struct SessionSidebarFiltersTests {
    @MainActor
    @Test func chatsDefaultToAllAndRestoreExistingViewKeys() {
        typealias Layout = SessionNavQueue.ChatLayout
        #expect(Layout.resolved(nil).title == "All")
        #expect(Layout.resolved("unknown").title == "All")
        #expect(Layout.resolved("All").title == "Inbox")
        #expect(Layout.resolved("Groups") == .agents)
        for view in Layout.allCases { #expect(Layout.resolved(view.rawValue) == view) }
    }

    @MainActor
    @Test func liveDetailUpdatesLeaveOtherAgentPreviewsAlone() {
        let work = SessionAgentWork()
        let first = BotLiveWork(profileID: "first", status: .working, detail: "Checking")
        let second = BotLiveWork(profileID: "second", status: .blocked, detail: "Waiting")
        let third = BotLiveWork(profileID: "third", status: .working)
        work.update([first, second, third])
        withObservationTracking {
            _ = work["second"]
        } onChange: {
            Issue.record("Updating another agent invalidated this preview")
        }
        var next = first
        next.detail = "Reading"
        work.update([next, second, third])
        #expect(work["first"] == [next])
        #expect(work["second"] == [second])
    }

    @Test func idleAttentionStripSkipsHistoryAndFindsMatchingPromptsInLongHistories() {
        var reads = 0
        func history() -> [HermesSession] {
            reads += 1
            return (0..<10_000).map { session("row-\($0)", profile: "work", time: Double($0)) }
        }
        var state = inputs(profile: "work")
        let idle = SessionSidebarFilterInventory(inputs: state, confirmedAttention: [:])
        #expect(idle.attentionRows(history()).isEmpty)
        #expect(reads == 0)
        state.pendingPrompts[ProfileScopedID(profileID: "work", resourceID: "row-9999")] = .needsInput
        let busy = SessionSidebarFilterInventory(inputs: state, confirmedAttention: [:])
        #expect(busy.attentionRows(history()).map(\.id) == ["row-9999"])
        #expect(reads == 1)
    }

    @Test func pickerIdentityOnlyAppliesToVisibleMatchingGateway() {
        let agent = SidebarPickerAgent(gatewayID: "local", profileID: "editor")
        #expect(agent.profile(on: "local", sidebarVisible: true) == "editor")
        #expect(agent.profile(on: "remote", sidebarVisible: true) == nil)
        #expect(agent.profile(on: "local", sidebarVisible: false) == nil)
    }

    @Test func onlyPinnedAndProjectsAreEnabledByDefault() {
        let enabled = SessionRailSection.filterOptions.filter {
            $0.isVisible(in: SessionRailSection.defaultHiddenOptions)
        }
        #expect(enabled == [.pinned, .projects])
        #expect(SessionRailSection.recents.isVisible(in: SessionRailSection.defaultHiddenOptions))
    }

    @Test func sectionTogglesHideOnlyTheirOwnSectionsWithoutReordering() {
        let order: [SessionRailSection] = [
            .projects, .recents, .archived, .automations, .unread, .pinned, .needsYou, .running,
        ]
        #expect(order.filter { $0.isVisible(in: 0) } == order)
        let storedOptionOrder: [SessionRailSection] = [
            .pinned, .projects, .automations, .unread, .needsYou, .running, .archived,
        ]
        #expect(SessionRailSection.filterOptions == storedOptionOrder)
        for (bit, section) in storedOptionOrder.enumerated() {
            let hidden = section.toggled(in: 0)
            #expect(hidden == 1 << bit)
            let visible = order.filter { $0.isVisible(in: hidden) }
            #expect(visible == order.filter { $0 != section })
            #expect(section.toggled(in: hidden) == 0)
        }
        let onlyRecents = SessionRailSection.filterOptions.reduce(0) { $1.toggled(in: $0) }
        #expect(order.filter { $0.isVisible(in: onlyRecents) } == [.recents])
    }

    @Test func searchesProjectNamesAndKeepsBothProfileIdentitiesInRecencyOrder() {
        let dev = session("same", profile: "dev", time: 150)
        let primary = session("same", profile: "default", time: 100)
        let other = session("other", profile: "dev", time: 200)
        let scope = SessionSidebarSearch.Scope(
            mainChatIDs: [], showsAllProfiles: true, selectedBotID: nil, visibleBots: [])
        let inventory = SessionSidebarFilterInventory(inputs: inputs(profile: "dev"))
        let candidates = [primary, dev, other, dev]
        let matches = inventory.results(
            candidates, section: .archived, query: "", scope: scope, projectNames: [:])
        #expect(matches == [other, dev, primary])
        let projectMatches = inventory.results(
            candidates, section: .archived, query: "  BUILD ", scope: scope, projectNames: [dev.id: "build-tools"])
        #expect(projectMatches == [dev])
        let primaryScope = SessionSidebarSearch.Scope(
            mainChatIDs: [], showsAllProfiles: false, selectedBotID: "default", visibleBots: [])
        let scoped = inventory.results(
            candidates, section: .archived, query: "", scope: primaryScope, projectNames: [:])
        #expect(scoped == [primary])
        #expect(dev[sidebarSection: "archived"] != primary[sidebarSection: "archived"])
        #expect(dev[sidebarSection: "unread"] != dev[sidebarSection: "running"])
        #expect(dev[sidebarSection: "pinned"] != dev[sidebarSection: "conversations"])
    }

    @Test func liveAndAttentionInputsResolveByProfileAndDoNotReviveFinishedTurns() {
        let stored = session("same", profile: "work", time: 100)
        let other = session("same", profile: "personal", time: 100)
        let active = SessionSummary(
            id: "runtime", title: "Live", state: "working", preview: nil,
            profileID: "work", storedSessionID: stored.id)
        let waiting = SessionSummary(
            id: "waiting", title: "Waiting", state: "waiting", preview: nil,
            profileID: "personal", storedSessionID: other.id)
        let approval = AttentionItem(
            id: "approval", reference: .init(source: .hermesApproval, sourceID: "approval", sessionID: waiting.id),
            kind: .approval, title: "Approve", detail: "", createdAt: .distantPast, state: .open, actions: [.approve])
        var inputs = inputs(profile: "personal")
        inputs.activeSessions = [active, waiting]
        inputs.attention = [approval]
        let inventory = SessionSidebarFilterInventory(inputs: inputs, unreadSessions: [other.scopedID])
        #expect(inventory.status(for: stored) == .working)
        #expect(inventory.status(for: other) == .needsApproval)
        #expect(!inventory.isUnread(stored))
        #expect(inventory.isUnread(other))
        let scope = SessionSidebarSearch.Scope(
            mainChatIDs: [], showsAllProfiles: true, selectedBotID: nil, visibleBots: [])
        let rows = [stored, other]
        #expect(inventory.results(rows, section: .running, query: "", scope: scope, projectNames: [:]) == [stored])
        #expect(inventory.results(rows, section: .needsYou, query: "", scope: scope, projectNames: [:]) == [other])
        #expect(inventory.results(rows, section: .unread, query: "", scope: scope, projectNames: [:]) == [other])
        let refreshed = SessionSidebarFilterInventory(inputs: inputs, confirmedAttention: [:])
        #expect(refreshed.status(for: other) == .none)

        inputs.profileScopeID = "work"
        inputs.activeSessionID = stored.id
        inputs.activeStatus = .idle
        inputs.attention = []
        inputs.activeSessions.append(
            SessionSummary(id: "ownerless", title: "Live", state: "working", preview: nil, storedSessionID: stored.id))
        let finished = SessionSidebarFilterInventory(inputs: inputs)
        #expect(finished.status(for: stored) == .none)
        #expect(finished.status(for: other) == .none)
        let confirmed = SessionSidebarFilterInventory(
            inputs: inputs, confirmedAttention: [other.scopedID: .needsApproval])
        #expect(confirmed.status(for: other) == .needsApproval)
    }

    @Test func needsYouShowsOpenPromptsAndReportedBlockersWithoutLeakingAcrossProfiles() {
        let approval = session("same", profile: "work", time: 300)
        let question = session("same", profile: "personal", time: 400)
        let blocked = session("blocked", profile: "work", time: 200)
        let running = session("running", profile: "work", time: 100)
        let rows = [approval, question, blocked, running]
        let scope = SessionSidebarSearch.Scope(
            mainChatIDs: [blocked.id], showsAllProfiles: true, selectedBotID: nil, visibleBots: [])
        var inputs = inputs(profile: "work")
        inputs.pendingPrompts[question.scopedID] = .needsClarification
        let inventory = SessionSidebarFilterInventory(
            inputs: inputs, confirmedAttention: [approval.scopedID: .needsApproval, blocked.scopedID: .blocked],
            confirmedRunning: [question.scopedID, running.scopedID])
        #expect(inventory.attentionRows(rows) == [question, approval, blocked])
        #expect(inventory.status(for: question) == .needsClarification)
        #expect(inventory.status(for: approval) == .needsApproval)
        #expect(inventory.status(for: blocked) == .blocked)
        #expect(
            inventory.results(rows, section: .needsYou, query: "", scope: scope, projectNames: [:])
                == [question, approval, blocked])
        #expect(inventory.results(rows, section: .running, query: "", scope: scope, projectNames: [:]) == [running])
        inputs.pendingPrompts = [:]
        let settled = SessionSidebarFilterInventory(inputs: inputs, confirmedAttention: [:])
        #expect(settled.results(rows, section: .needsYou, query: "", scope: scope, projectNames: [:]).isEmpty)
    }

    @MainActor
    @Test(arguments: ["sudo", "secret", "vault.unlock_prompt", "vault.save_login", "vault.code"])
    func privatePromptsOverrideRunningUntilMatchingExpiry(method: String) throws {
        let suite = "SessionSidebarFilters.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DockModel(defaults: defaults, initialSessionID: "runtime", loadArchives: false)
        defer { model.shutdown() }
        model.sessionStorageID = "stored"
        model.status = .working
        model.receiveGatewayEvent(
            "prompt.request",
            params: [
                "session_id": "runtime",
                "payload": ["method": method, "request_id": "request", "command": "private marker"],
            ])
        let request = try #require(model.sessionAttention["runtime"])
        #expect(request.status == .needsInput)
        #expect(request.responseTarget == nil && request.choices.isEmpty)
        #expect(!request.summary.contains("private marker"))
        let owner = session("stored", profile: "default", time: 1)
        let other = session("stored", profile: "other", time: 1)
        var snapshot = inputs(profile: "default")
        snapshot.pendingPrompts = model.sidebarPrompts(model.sessionAttention)
        let inventory = SessionSidebarFilterInventory(inputs: snapshot, confirmedRunning: [owner.scopedID])
        #expect(inventory.status(for: owner) == .needsInput)
        #expect(inventory.status(for: other) == .none)
        let scope = SessionSidebarSearch.Scope(
            mainChatIDs: [], showsAllProfiles: true, selectedBotID: nil, visibleBots: [])
        snapshot.sessions = [owner, other]
        #expect(
            inventory.results(snapshot.sessions, section: .needsYou, query: "", scope: scope, projectNames: [:])
                == [owner])
        #expect(!inventory.matches(owner, section: .running))
        let board = SessionDashboardBoard(snapshot: SessionNavSidebarSnapshot(inputs: snapshot))
        #expect(board.rows.filter { $0.section == .attention }.map(\.session.scopedID) == [owner.scopedID])
        let tasks = EdgeNotchTask.build(
            current: nil, sessions: [owner, other], currentSessionIDs: [], isOnline: true,
            attention: model.indexedAttention(model.sessionAttention))
        #expect(tasks.count == 1)
        #expect(tasks.first?.phase == .attention)
        #expect(tasks.first?.session?.scopedID == owner.scopedID)
        for id in ["stale", "request"] {
            model.receiveGatewayEvent(
                "prompt.expire", params: ["session_id": "runtime", "payload": ["request_id": id]])
            #expect(model.sessionAttention.isEmpty == (id == "request"))
        }
    }

    private func inputs(profile: String) -> SessionNavSidebarSnapshot.Inputs {
        .init(
            activeSessionID: nil, activeStatus: nil, profileScopeID: profile,
            isLoadingSessions: false, isCreatingSession: false, deletingSessionID: nil, renamingSessionID: nil,
            updatingSessionVisibilityID: nil, sessions: [], sessionProjectionState: .empty,
            activeSessions: [], projects: [], projectIDBySessionID: [:], projectSessionsByProjectID: [:],
            projectProfileID: nil, isLoadingProjects: false, isRefreshingProjectNavigation: false,
            attention: [], latestActivities: [])
    }

    private func session(_ id: String, profile: String, time: Double) -> HermesSession {
        HermesSession(
            id: id, profileID: profile, title: "Conversation", preview: "", startedAt: nil,
            updatedAt: Date(timeIntervalSince1970: time), messageCount: 1, source: "conversation")
    }
}
