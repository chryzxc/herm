import Combine
import Foundation
import Testing

@testable import Herm

@MainActor
struct SessionNavSidebarSnapshotTests {
    @Test func projectDragOrderSurvivesDateSortFiltersAndReload() throws {
        let suite = "chat-project-order-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let order = ChatProjectOrder(defaults: defaults)
        let first = ProfileScopedID(profileID: "one", resourceID: "shared")
        let second = ProfileScopedID(profileID: "two", resourceID: "shared")
        let third = ProfileScopedID(profileID: "one", resourceID: "other")
        let rows = [first, second, third]
        func manual(_ store: ChatProjectOrder) -> [ProfileScopedID] {
            store.ordered(rows, sort: .manual, id: { $0 }, activity: { _ in nil })
        }
        order.move(third, to: first, visible: rows)
        #expect(manual(order) == [third, first, second])
        order.move(second, to: first, visible: manual(order))
        #expect(manual(ChatProjectOrder(defaults: defaults)) == [third, second, first])
        order.move(first, to: third, visible: [third, first])
        #expect(manual(order) == [first, second, third])
        let dated = order.ordered(rows, sort: .date, id: { $0 }, activity: { $0 == second ? .distantFuture : nil })
        #expect(dated == [second, first, third])
        order.move(second, to: third, visible: [first, third])
        #expect(manual(ChatProjectOrder(defaults: defaults)) == [first, second, third])
        #expect(order.move(third, to: second, visible: dated, after: true))
        #expect(manual(order) == [second, third, first])
        #expect(!order.move(third, to: first, visible: manual(order), after: false))
        #expect(order.move(second, to: first, visible: manual(order), after: false))
        #expect(manual(ChatProjectOrder(defaults: defaults)) == [third, second, first])
    }

    @Test func dashboardIgnoresSidebarActionsButUpdatesForActivityAndContent() {
        var input = inputs(sessions: [session("one")])
        let original = SessionNavSidebarSnapshot(inputs: input)
        input.renamingSessionID = "one"
        input.isRefreshingProjectNavigation = true
        #expect(SessionDashboardProjection.sameBoardInputs(original, SessionNavSidebarSnapshot(inputs: input)))
        input.activeSessionID = "one"
        #expect(!SessionDashboardProjection.sameBoardInputs(original, SessionNavSidebarSnapshot(inputs: input)))
        input.activeSessionID = original.inputs.activeSessionID
        input.sessions = [session("one", preview: "Changed")]
        #expect(!SessionDashboardProjection.sameBoardInputs(original, SessionNavSidebarSnapshot(inputs: input)))
    }

    @Test func filteredRowsFollowScopeAndSessionChanges() {
        let recents = SidebarScopedRecents()
        let initial = SessionRecentsPresentation([session("a"), session("b")])
        let scope = SessionSidebarSearch.Scope(
            mainChatIDs: ["a"], showsAllProfiles: true, selectedBotID: nil, visibleBots: [])
        let other = SessionSidebarSearch.Scope(
            mainChatIDs: ["b"], showsAllProfiles: true, selectedBotID: nil, visibleBots: [])
        #expect(recents.rows(.conversations, in: initial, scope: scope).map(\.id) == ["b"])
        #expect(recents.rows(.conversations, in: initial, scope: other).map(\.id) == ["a"])
        let changed = SessionRecentsPresentation([session("a", preview: "Changed")])
        #expect(recents.rows(.conversations, in: changed, scope: other).first?.preview == "Changed")
    }

    @Test func projectRowsRefreshWhenMainChatMovesBetweenProfiles() {
        let filter = SidebarProjectRows()
        let bot = BotSummary(
            id: "one", name: "Agent", title: nil, description: nil, model: nil, isActive: false,
            chat: BotChatReference(sessionID: "shared", profileID: "one"), avatarURL: nil, preview: nil,
            lastActive: nil, isHidden: false, hasAvatar: false, isDefault: false)
        let chats = SessionSidebarBotChats([bot])
        let group = SessionNavConversationGroup(
            id: "p", title: "Project", sessions: [session("shared")], declaredSessionCount: 3,
            projectID: "p", projectPath: nil, isLinked: true)
        let filtered = filter.groups([group], botChats: chats, profile: "one")
        #expect(filtered.first?.declaredSessionCount == 2)
        #expect(filtered.first?.sessions.isEmpty == true)
        #expect(filter.groups([group], botChats: chats, profile: "two") == [group])
        #expect(filter.groups([], botChats: chats, profile: "two").isEmpty)
    }

    @Test func gatewayLookupKeepsFirstProjectAndScopesDuplicateSessionIDs() {
        func project(_ id: String, profile: String) -> GatewayProject {
            GatewayProject(
                summary: ProjectSummary(
                    id: id, name: id, repoCount: 1, sessionCount: 1, sessionIDs: ["shared"],
                    preview: nil, isActive: false), profileID: profile)
        }
        let lookup = GatewayProjectLookup([
            project("first", profile: "default"), project("second", profile: "default"),
            project("other", profile: "two"),
        ])
        #expect(lookup.project(for: session("shared"))?.name == "first")
        #expect(lookup.project(for: session("shared", profileID: "two"))?.name == "other")
        #expect(lookup.project(for: session("shared", profileID: "unknown")) == nil)
    }

    @Test func gatewayRailMergesOnlyTheMatchingProfileAndKeepsLiveOnlyRows() {
        let saved = session("shared", profileID: "one")
        let update = session("shared", updatedAt: Date(timeIntervalSince1970: 50), profileID: "one")
        let other = session("shared", profileID: "two")
        let rail = SecondaryGatewayWorkspace.RailSessions(
            indexed: [saved], live: [update.scopedID: update, other.scopedID: other], seenAt: [:])
        let rows = rail.rows()
        #expect(rows.map(\.scopedID) == [saved.scopedID, other.scopedID])
        #expect(rows.first?.lastUpdatedAt == update.lastUpdatedAt)
    }

    @Test func kanbanWorkersAreExcludedFromChatNavigationAndUnreadInventory() {
        let worker = session("worker", source: "kanban")
        let scannedWorker = session("scanned-worker", profileID: "rook", source: "Kanban")
        let chat = session("chat", preview: "Kanban task t_123")
        let runtime = SessionSummary(
            id: "runtime-worker", title: "Worker", state: "running", preview: nil,
            profileID: "rook", storedSessionID: scannedWorker.id)
        let project = ProjectSummary(
            id: "repo", name: "/repo", repoCount: 1, sessionCount: 2, sessionIDs: [worker.id, chat.id],
            preview: nil, isActive: false,
            previewSessions: [.init(id: worker.id, title: "Worker", state: "done", preview: nil)])
        var inputs = inputs(sessions: [worker, chat], projects: [project], profileScopeID: nil, projectProfileID: nil)
        inputs.pinnedSessions = [worker, chat]
        inputs.allBotSessionsState = .ready([scannedWorker])
        inputs.resolvedAllProfilePins = [worker, chat]
        inputs.activeSessions = [runtime]

        let snapshot = SessionNavSidebarSnapshot(inputs: inputs)
        #expect(snapshot.conversations.map(\.id) == [chat.id])
        #expect(snapshot.linkedProjectGroups.first?.sessions.map(\.id) == [chat.id])
        #expect(snapshot.allBotConversations.map(\.id) == [chat.id])
        #expect(snapshot.scopedPinPresentation.sessions.map(\.id) == [chat.id])
        #expect(snapshot.allProfilePinPresentation.sessions.map(\.id) == [chat.id])
        #expect(Set(snapshot.unreadInventory.rows.map(\.id)) == [chat.id])
    }

    @Test func executionSourcesStayOutOfRecentsProjectsPinsSearchAndLiveRows() throws {
        let regular = session("chat", source: "gui")
        let messaging = session("messaging", source: "discord")
        let automation = session("scheduled", source: "cron_output")
        let executionSources = [" TOOL ", "oneshot", "subagent", "bot_room", "kanban"]
        let hidden = executionSources.enumerated().map { index, source in session("run-\(index)", source: source) }
        var inputs = inputs(sessions: [regular, messaging, automation] + hidden)
        inputs.pinnedSessions = [regular] + hidden
        inputs.allBotSessionsState = .ready(hidden)
        inputs.activeSessions = try #require(
            ControlCenterModel.parseSessions([
                "active": [
                    ["id": "alias", "session_key": hidden[0].id],
                    ["id": "live-only", "source": "oneshot"],
                ]
            ]))
        let previews = ControlCenterModel.parseProjectSessions([
            "sessions": [
                ["id": "project-only", "state": "done", "source": "tool"],
                ["id": hidden[1].id, "state": "done"],
                ["id": regular.id, "state": "done"],
            ]
        ])
        inputs.projects = [
            ProjectSummary(
                id: "repo", name: "/example", repoCount: 1, sessionCount: previews.count,
                sessionIDs: Set(previews.map(\.id)), preview: nil, isActive: false, previewSessions: previews)
        ]
        let snapshot = SessionNavSidebarSnapshot(inputs: inputs)
        #expect(Set(snapshot.scopedRecents.conversations.map(\.id)) == [regular.id, messaging.id])
        #expect(snapshot.scopedRecents.automations.map(\.id) == [automation.id])
        #expect(snapshot.linkedProjectGroups.first?.sessions.map(\.id) == [regular.id])
        #expect(snapshot.scopedPinPresentation.sessions.map(\.id) == [regular.id])
        #expect(snapshot.allProfilePinned.map(\.id) == [regular.id])
        #expect(Set(snapshot.unreadInventory.sessions.map(\.id)) == [regular.id, messaging.id, automation.id])
        #expect(SessionSidebarSearch.sessions(matching: "run", in: inputs.sessions, projects: [:]).isEmpty)
        #expect(inputs.sessions.count == 8)
    }

    @Test func statusSnapshotUpdatesWhenTheLastReplyIsSeen() async throws {
        let suite = "herm.test.sidebar-seen.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = DockModel(
            sessionAgentStateFileURL: directory.appendingPathComponent("agents.json"), defaults: defaults,
            loadArchives: false)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let seen = SidebarSessionSeenStore(defaults: defaults)
        let lastReply = Date(timeIntervalSince1970: 200)
        let pinned = session("remote-pin", updatedAt: lastReply, profileID: "other-profile")
        seen.baseline(profileID: "other-profile", sessions: [])
        model.pinnedSessions = [pinned]
        model.sessionProjectionState = .ready([])
        let sidebar = SessionNavSidebarModel(
            model: model, control: ControlCenterModel(),
            store: WorkspaceStore(fileURL: directory.appendingPathComponent("workspace.json")), seenStore: seen)

        #expect(sidebar.snapshot.sessionStatuses[pinned.id] == .unreadComplete)
        seen.markSeen(profileID: "other-profile", sessionID: pinned.id, at: lastReply)
        for _ in 0..<100 where sidebar.snapshot.sessionStatuses[pinned.id] != SidebarSessionStatus.none {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(sidebar.snapshot.sessionStatuses[pinned.id] == SidebarSessionStatus.none)
        #expect(sidebar.snapshot.scopedPinPresentation.sessions.map(\.id) == [pinned.id])
    }

    @Test func coalescedActivityPublishesTheNewestRowsAndKeepsANewSelection() async throws {
        let model = DockModel(initialSessionID: "first", loadArchives: false)
        defer { model.shutdown() }
        model.sessions = [session("first")]
        model.sessionProjectionState = .ready(model.sessions)
        let sidebar = SessionNavSidebarModel(
            model: model, control: ControlCenterModel(),
            store: WorkspaceStore(
                fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        var snapshots: [SessionNavSidebarSnapshot] = []
        let subscription = sidebar.$snapshot.dropFirst().sink { snapshots.append($0) }
        defer { subscription.cancel() }

        for index in 0..<20 {
            model.sessions = [session("first", title: "Turn \(index)")]
            model.sessionProjectionState = .ready(model.sessions)
        }
        for _ in 0..<100 where snapshots.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(snapshots.count == 1)
        #expect(snapshots.last?.conversations.first?.title == "Turn 19")

        model.sessions = [session("first", title: "Late activity")]
        try await Task.sleep(for: .milliseconds(30))
        model.sessionID = "second"
        model.sessionStorageID = "second"
        model.sessions = [session("second")]
        model.sessionProjectionState = .ready(model.sessions)
        for _ in 0..<100 where sidebar.snapshot.inputs.activeSessionID != "second" {
            try await Task.sleep(for: .milliseconds(10))
        }
        // The rows follow the selection after a coalesced background projection.
        for _ in 0..<500 where sidebar.snapshot.conversations.map(\.id) != ["second"] {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(snapshots.count >= 2)
        #expect(snapshots.dropFirst().allSatisfy { $0.inputs.activeSessionID == "second" })
        #expect(sidebar.snapshot.conversations.map(\.id) == ["second"])
    }

    @Test func selectionUpdatesTheTwoMarksUsingTheExistingInventory() {
        let model = DockModel(initialSessionID: "first", loadArchives: false)
        defer { model.shutdown() }
        model.sessions = [session("first"), session("second"), session("third")]
        model.sessionProjectionState = .ready(model.sessions)
        model.status = .working
        let inputs = SessionNavSidebarSnapshot.inputs(model: model, control: ControlCenterModel())
        let old = SessionNavSidebarSnapshot(inputs: inputs)

        let selected = old.selecting("second", status: .working)

        #expect(old.sessionStatuses["first"] == .working)
        #expect(selected.sessionStatuses["first"] == SidebarSessionStatus.none)
        #expect(selected.sessionStatuses["second"] == .working)
        #expect(selected.sessionStatuses["third"] == old.sessionStatuses["third"])
        #expect(selected.conversations == old.conversations)
        #expect(selected.unreadInventory == old.unreadInventory)
    }

    @Test func threeTabStripsOnlyReceiveTheirOwnStatusChangesWithALargeSidebar() throws {
        let suite = "herm.test.tab-status.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let seen = SidebarSessionSeenStore(defaults: defaults)
        let model = DockModel(loadArchives: false)
        defer {
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
        }
        var inputs = SessionNavSidebarSnapshot.inputs(model: model, control: ControlCenterModel(), seenStore: seen)
        inputs.sessions = (0..<3_500).map { session("chat-\($0)") }
        inputs.pinnedSessions = [session("pinned", updatedAt: Date(timeIntervalSince1970: 200), profileID: "other")]
        inputs.allBotSessionsState = .ready([session("other-bot", profileID: "other")])
        let snapshot = SessionNavSidebarSnapshot(inputs: inputs)
        let tabs = SessionPaneTabStatusModel()
        let open: Set<String> = ["chat-1200", "pinned", "other-bot", "missing"]
        var leftPublications = 0
        var middlePublications = 0
        var rightPublications = 0
        let left = tabs.entries(for: ["chat-1200"]).sink { _ in leftPublications += 1 }
        let middle = tabs.entries(for: ["other-bot"]).sink { _ in middlePublications += 1 }
        let right = tabs.entries(for: ["pinned"]).sink { _ in rightPublications += 1 }
        tabs.update(from: snapshot, open: open, seenStore: seen)
        #expect(Set(tabs.entries.keys) == ["chat-1200", "pinned", "other-bot"])
        #expect([leftPublications, middlePublications, rightPublications] == ([2, 2, 2] as [Int]))

        let active = snapshot.selecting("other-bot", status: .working)
        tabs.update(from: active, open: open, seenStore: seen)
        #expect(tabs.entries["other-bot"]?.status == .working)
        #expect([leftPublications, middlePublications, rightPublications] == ([2, 3, 2] as [Int]))

        seen.baseline(profileID: "other", sessions: [])
        tabs.update(from: active, open: open, seenStore: seen)
        #expect(tabs.entries["pinned"]?.status == .unreadComplete)
        #expect([leftPublications, middlePublications, rightPublications] == ([2, 3, 3] as [Int]))
        seen.markSeen(profileID: "other", sessionID: "pinned", at: Date(timeIntervalSince1970: 200))
        tabs.update(from: active, open: open, seenStore: seen)
        #expect(tabs.entries["pinned"]?.status == SidebarSessionStatus.none)
        #expect([leftPublications, middlePublications, rightPublications] == ([2, 3, 4] as [Int]))
        withExtendedLifetime((left, middle, right)) {}
    }

    private func session(
        _ id: String,
        title: String = "Session",
        preview: String = "",
        updatedAt: Date? = nil,
        profileID: String? = nil,
        source: String = "conversation"
    ) -> HermesSession {
        HermesSession(
            id: id,
            profileID: profileID,
            title: title,
            preview: preview,
            startedAt: nil,
            updatedAt: updatedAt,
            messageCount: 1,
            source: source,
            isHidden: false
        )
    }

    private func project(
        _ id: String,
        name: String,
        sessionIDs: Set<String> = [],
        sessionCount: Int = 0
    ) -> ProjectSummary {
        ProjectSummary(
            id: id,
            name: name,
            repoCount: 1,
            sessionCount: sessionCount,
            sessionIDs: sessionIDs,
            preview: nil,
            isActive: false
        )
    }

    private func summary(_ id: String, title: String = "Summary", updatedAt: Date? = nil) -> SessionSummary {
        SessionSummary(id: id, title: title, state: "completed", preview: nil, updatedAt: updatedAt)
    }

    private func inputs(
        sessions: [HermesSession] = [],
        projects: [ProjectSummary] = [],
        projectIDBySessionID: [String: String] = [:],
        localProjectPathBySessionID: [String: String] = [:],
        projectSessionsByProjectID: [String: [SessionSummary]] = [:],
        attention: [AttentionItem] = [],
        latestActivities: [LatestActivityItem] = [],
        profileScopeID: String? = "profile-main",
        projectProfileID: String? = "profile-main"
    ) -> SessionNavSidebarSnapshot.Inputs {
        .init(
            activeSessionID: nil,
            activeStatus: nil,
            profileScopeID: profileScopeID,
            isLoadingSessions: false,
            isCreatingSession: false,
            deletingSessionID: nil,
            renamingSessionID: nil,
            updatingSessionVisibilityID: nil,
            sessions: sessions,
            sessionProjectionState: .ready(sessions),
            activeSessions: [],
            projects: projects,
            projectIDBySessionID: projectIDBySessionID,
            projectSessionsByProjectID: projectSessionsByProjectID,
            projectProfileID: projectProfileID,
            isLoadingProjects: false,
            isRefreshingProjectNavigation: false,
            attention: attention,
            latestActivities: latestActivities,
            localProjectPathBySessionID: localProjectPathBySessionID
        )
    }

    @Test func moveTargetsExcludeTheProjectsThatListTheSession() {
        var input = inputs(
            sessions: [session("s1")],
            projects: [
                project("a", name: "/repos/Alpha", sessionIDs: ["s1"], sessionCount: 1),
                project("b", name: "/repos/Beta"),
                project("c", name: "/repos/Gamma"),
            ], localProjectPathBySessionID: ["s1": "/repos/Beta"])
        let snapshot = SessionNavSidebarSnapshot(inputs: input)
        #expect(snapshot.projectTargets(forSessionID: "s1").map(\.path) == ["/repos/Gamma"])
        #expect(
            snapshot.projectTargets(forSessionID: "other").map(\.path).sorted() == [
                "/repos/Alpha", "/repos/Beta", "/repos/Gamma",
            ])

        input.localProjectPathBySessionID["s1"] = "/repos/Gamma"
        let moved = SessionNavSidebarSnapshot(inputs: input, reusing: snapshot)
        #expect(moved.projectTargets(forSessionID: "s1").map(\.path) == ["/repos/Beta"])
    }

    @Test func largeRailKeepsIndexedMoveChoicesAndScopedPinsCurrent() {
        let sessions = ScrollPerformanceFixture(
            projectCount: 30, sessionCount: 3_500, messageCount: 1, streamingBytes: 1,
            streamingCadenceMilliseconds: 100
        ).sessions
        let projects = (0..<30).map { index in
            project(
                "project-\(index)", name: "/repos/project-\(index)",
                sessionIDs: Set(sessions[(index * 80)..<((index + 1) * 80)].map(\.id)))
        }
        var input = inputs(sessions: sessions, projects: projects, profileScopeID: "scroll-fixture")
        input.pinnedSessions = Array(sessions.prefix(64))
        let snapshot = SessionNavSidebarSnapshot(inputs: input)
        let selected = sessions[100]
        #expect(snapshot.projectTargets(forSessionID: selected.id).count == 29)
        #expect(!snapshot.projectTargets(forSessionID: selected.id).contains { $0.path == "/repos/project-1" })
        #expect(snapshot.projectTargets(forSessionID: sessions[3_499].id).count == 30)
        #expect(snapshot.isPinned(sessions[63], allProfiles: false))
        #expect(snapshot.isPinned(sessions[63], allProfiles: true))
        #expect(!snapshot.isPinned(sessions[64], allProfiles: true))
        let sameIDInAnotherProfile = HermesSession(
            id: sessions[63].id, profileID: "another-profile", title: "Other chat", preview: "",
            startedAt: nil, messageCount: 0, source: "scroll-fixture")
        #expect(!snapshot.isPinned(sameIDInAnotherProfile, allProfiles: true))

        input.pinnedSessions = [selected]
        let updated = SessionNavSidebarSnapshot(inputs: input, reusing: snapshot)
        #expect(updated.isPinned(selected, allProfiles: true))
        #expect(!updated.isPinned(sessions[63], allProfiles: false))
        #expect(updated.projectTargets(forSessionID: selected.id) == snapshot.projectTargets(forSessionID: selected.id))
    }

    @Test func movedSessionShowsOnlyInTheDestinationGroup() {
        let before = [
            project("a", name: "/repos/Alpha", sessionIDs: ["s1"], sessionCount: 1),
            project("b", name: "/repos/Beta"),
        ]
        let moved = ControlCenterModel.projects(before, moving: "s1", toProjectID: "b")
        let snapshot = SessionNavSidebarSnapshot(
            inputs: inputs(
                sessions: [session("s1")], projects: moved,
                projectIDBySessionID: ["s1": "b"], localProjectPathBySessionID: ["s1": "/repos/Beta"]))

        let groups = snapshot.linkedProjectGroups.filter { $0.sessions.contains { $0.id == "s1" } }
        #expect(groups.map(\.title) == ["Beta"])
        #expect(snapshot.projectNameBySessionID["s1"] == "Beta")
        #expect(snapshot.projectPathBySessionID["s1"] == "/repos/Beta")
    }

    @Test func withoutUpdatingProjectsAMovedSessionListsInBothGroups() {
        let snapshot = SessionNavSidebarSnapshot(
            inputs: inputs(
                sessions: [session("s1")],
                projects: [
                    project("a", name: "/repos/Alpha", sessionIDs: ["s1"], sessionCount: 1),
                    project("b", name: "/repos/Beta"),
                ],
                localProjectPathBySessionID: ["s1": "/repos/Beta"]))

        let groups = snapshot.linkedProjectGroups.filter { $0.sessions.contains { $0.id == "s1" } }
        #expect(groups.count == 2)
    }

    @Test func renderableProjectsOwnGroupsAndSyntheticBucketsFallThroughToUnlinked() {
        let date = Date(timeIntervalSince1970: 100)
        let snapshot = SessionNavSidebarSnapshot(
            inputs: inputs(
                sessions: [session("s1", updatedAt: date), session("s2", updatedAt: date)],
                projects: [
                    project("p1", name: "/repos/Alpha", sessionIDs: ["s1"], sessionCount: 1),
                    project("p_0badc0de", name: "tmp", sessionIDs: ["s2"], sessionCount: 1),
                ],
                projectSessionsByProjectID: ["p_0badc0de": [summary("s2")]]
            ))

        #expect(snapshot.linkedProjectGroups.map(\.id) == ["project:p1"])
        #expect(snapshot.linkedProjectGroups.first?.title == "Alpha")

        #expect(snapshot.conversations.map(\.id).sorted() == ["s1", "s2"])
        let fallenThrough = snapshot.conversations.first { $0.id == "s2" }
        #expect(fallenThrough?.source == "conversation")
    }

    @Test func gatewaySummariesFillProjectsAndNewerSavedSessionsKeepTheirTitle() {
        let newer = Date(timeIntervalSince1970: 500)
        let older = Date(timeIntervalSince1970: 100)
        let snapshot = SessionNavSidebarSnapshot(
            inputs: inputs(
                sessions: [session("s1", title: "Saved newer", updatedAt: newer)],
                projects: [project("p1", name: "/repos/Alpha", sessionIDs: ["s1"], sessionCount: 2)],
                projectSessionsByProjectID: [
                    "p1": [
                        summary("s1", title: "Stale summary", updatedAt: older),
                        summary("s9", title: "Gateway only"),
                    ]
                ]
            ))

        let group = snapshot.linkedProjectGroups.first
        #expect(group?.sessions.map(\.id).sorted() == ["s1", "s9"])
        let saved = group?.sessions.first { $0.id == "s1" }
        #expect(saved?.title == "Saved newer")
        let gatewayOnly = group?.sessions.first { $0.id == "s9" }
        #expect(gatewayOnly?.title == "Gateway only")
        #expect(gatewayOnly?.source == "project")
    }

    @Test func projectMembershipAlsoComesFromTheSessionIndex() {
        let snapshot = SessionNavSidebarSnapshot(
            inputs: inputs(
                sessions: [session("s1", updatedAt: Date(timeIntervalSince1970: 10))],
                projects: [project("p1", name: "/repos/Alpha")],
                projectIDBySessionID: ["s1": "p1"]
            ))

        #expect(snapshot.linkedProjectGroups.first?.sessions.map(\.id) == ["s1"])
        #expect(snapshot.linkedSessionIDs == ["s1"])
        #expect(snapshot.projectNameBySessionID["s1"] == "Alpha")
        #expect(snapshot.projectPathBySessionID["s1"] == "/repos/Alpha")
    }

    @Test func conversationsDeduplicateByIDAndSortNewestFirstWithStableTiebreak() {
        let early = Date(timeIntervalSince1970: 10)
        let late = Date(timeIntervalSince1970: 20)
        let snapshot = SessionNavSidebarSnapshot(
            inputs: inputs(
                sessions: [
                    session("b", updatedAt: early),
                    session("a", updatedAt: early),
                    session("z", updatedAt: late),
                ],
                projects: [project("p1", name: "/repos/Alpha", sessionIDs: ["z", "b"])]
            ))

        #expect(snapshot.conversations.map(\.id) == ["z", "a", "b"])
    }

    @Test func attentionDotsPreferOpenAttentionAndMapActivityStates() {
        let attention = [
            AttentionItem(
                id: "a1",
                reference: ControlReference(source: .hermesApproval, sourceID: "a1", sessionID: "s1"),
                kind: .approval,
                title: "Approval",
                detail: "",
                createdAt: Date(timeIntervalSince1970: 0),
                state: .open,
                actions: []
            )
        ]
        let activities = [
            LatestActivityItem(
                id: "l1", sessionID: "s2", sessionTitle: "T", state: "failed", activityName: "tool",
                timestamp: Date(timeIntervalSince1970: 5)),
            LatestActivityItem(
                id: "l2", sessionID: "s3", sessionTitle: "T", state: "running", activityName: "permission request",
                timestamp: Date(timeIntervalSince1970: 6)),
        ]
        let snapshot = SessionNavSidebarSnapshot(inputs: inputs(attention: attention, latestActivities: activities))

        #expect(snapshot.attentionDots["s1"] == .warning)
        #expect(snapshot.attentionDots["s2"] == .failure)
        #expect(snapshot.attentionDots["s3"] == nil)
    }

    @Test(arguments: [SidebarSessionStatus.needsApproval, .needsClarification])
    func settledPromptClearsSidebarPickerTabAndDashboardDespiteOldActivity(status: SidebarSessionStatus) {
        let chat = session("chat", profileID: "work")
        let old = LatestActivityItem(
            id: "activity", sessionID: chat.id, sessionTitle: "Chat", state: "running",
            activityName: status == .needsApproval ? "approval request" : "clarification request",
            timestamp: .distantPast)
        var input = inputs(sessions: [chat], latestActivities: [old], profileScopeID: "work")
        input.pendingPrompts[chat.scopedID] = status
        let pending = SessionNavSidebarSnapshot(inputs: input)
        #expect(pending.sessionStatuses[chat.id] == status)
        #expect(SessionDashboardBoard(snapshot: pending).rows.first?.status == status)

        input.pendingPrompts = [:]
        input.attention = [
            AttentionItem(
                id: "settled", reference: .init(source: .hermesSession, sourceID: chat.id, sessionID: chat.id),
                kind: status == .needsApproval ? .approval : .clarification, title: "Already answered", detail: "",
                createdAt: .distantPast, state: .resolved, actions: [])
        ]
        let settled = SessionNavSidebarSnapshot(inputs: input, reusing: pending)
        #expect(settled.sessionStatuses[chat.id] == SidebarSessionStatus.none)
        #expect(
            SidebarSessionStatusResolver.statuses(
                for: [chat], snapshot: settled, seenStore: .shared, fallbackProfileID: "work"
            )[chat.id]?.requiresInput == false)
        #expect(
            settled.tabStatus(for: chat.id, seenAtByKey: [:], baselinedProfiles: [])?.status
                == SidebarSessionStatus.none)
        #expect(SessionDashboardBoard(snapshot: settled).rows.first?.status == SidebarSessionStatus.none)
        #expect(SessionSidebarFilterInventory(inputs: input).matches(chat, section: .needsYou) == false)
    }

    @Test func identicalInputsProduceIdenticalSnapshots() {
        func build() -> SessionNavSidebarSnapshot.Inputs {
            inputs(
                sessions: [session("s1", updatedAt: Date(timeIntervalSince1970: 1))],
                projects: [project("p1", name: "/repos/Alpha", sessionIDs: ["s1"])]
            )
        }

        #expect(SessionNavSidebarSnapshot(inputs: build()) == SessionNavSidebarSnapshot(inputs: build()))
        #expect(build() == build())
    }

    @Test func reusedSnapshotMatchesFreshBuildAcrossActivityAndSessionChanges() {
        let sessions = [session("s1", updatedAt: Date(timeIntervalSince1970: 1))]
        let projects = [project("p1", name: "/repos/Alpha", sessionIDs: ["s1"])]
        let base = SessionNavSidebarSnapshot(inputs: inputs(sessions: sessions, projects: projects))

        let activity = inputs(
            sessions: sessions, projects: projects,
            latestActivities: [
                LatestActivityItem(
                    id: "l1", sessionID: "s1", sessionTitle: "T", state: "failed", activityName: "tool",
                    timestamp: Date(timeIntervalSince1970: 5))
            ])
        let reused = SessionNavSidebarSnapshot(inputs: activity, reusing: base)
        #expect(reused == SessionNavSidebarSnapshot(inputs: activity))
        #expect(reused.attentionDots["s1"] == .failure)

        let moved = inputs(
            sessions: sessions + [session("s2", updatedAt: Date(timeIntervalSince1970: 9))], projects: projects)
        let rebuilt = SessionNavSidebarSnapshot(inputs: moved, reusing: reused)
        #expect(rebuilt == SessionNavSidebarSnapshot(inputs: moved))
        #expect(rebuilt.conversations.map(\.id) == ["s2", "s1"])
    }

    @Test func recentsFollowScopedAndAllProfileInventoryChanges() {
        let scoped = session("chat", profileID: "profile-main")
        let remote = session("job", profileID: "other", source: "cron")
        var input = inputs(sessions: [scoped])
        let initial = SessionNavSidebarSnapshot(inputs: input)
        #expect(initial.scopedRecents.conversations == [scoped])
        #expect(initial.allBotRecents == initial.scopedRecents)

        input.allBotSessionsState = .ready([remote])
        let merged = SessionNavSidebarSnapshot(inputs: input, reusing: initial)
        #expect(merged.scopedRecents.automations.isEmpty)
        #expect(merged.allBotRecents.automations == [remote])

        let reclassified = session("chat", profileID: "profile-main", source: "cron_output")
        input.sessions = [reclassified]
        input.sessionProjectionState = .ready([reclassified])
        let updated = SessionNavSidebarSnapshot(inputs: input, reusing: merged)
        #expect(updated.scopedRecents.conversations.isEmpty)
        #expect(updated.allBotRecents.automations == [reclassified, remote])
    }

    @Test func emptyProjectsStayVisibleAndProjectsFollowLatestActivity() {
        let now = Date()
        let snapshot = SessionNavSidebarSnapshot(
            inputs: inputs(
                sessions: [
                    session("old", updatedAt: now.addingTimeInterval(-600)),
                    session("new", updatedAt: now),
                ],
                projects: [
                    project("a", name: "/repo/alpha", sessionIDs: ["old"], sessionCount: 1),
                    project("b", name: "/repo/beta", sessionIDs: ["new"], sessionCount: 1),
                    project("c", name: "/repo/empty"),
                ]
            ))

        #expect(snapshot.linkedProjectGroups.map(\.title) == ["beta", "alpha", "empty"])
    }
}
