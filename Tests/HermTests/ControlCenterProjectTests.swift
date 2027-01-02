import Foundation
import Testing

@testable import Herm

@MainActor
private final class ProjectLinkRPCClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var result: [String: Any] = [:]
    var profile: String?
    var fail = false
    var requests: [String] = []
    func connect() async throws {}
    func close() {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        requests.append(method)
        if method == "projects.tree" {
            profile = params["profile"] as? String
            if fail { throw HermesGateway.GatewayError.disconnected }
            return result
        }
        return [:]
    }
}

@MainActor
struct ControlCenterProjectTests {
    @Test func projectLinkLookupDistinguishesMissFromUnavailable() async throws {
        let client = ProjectLinkRPCClient()
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client))
        model.setProjectProfile("fixture")
        let directory = FileManager.default.temporaryDirectory.path
        client.result = ["projects": [["id": "p_demo", "repositories": [["path": directory]]]]]
        #expect(try await model.projectDirectoryForDeepLink(id: "p_demo") == directory)
        #expect(try await model.projectDirectoryForDeepLink(id: "p_dem") == nil)
        #expect(client.profile == "fixture")
        client.result = ["projects": []]
        #expect(try await model.projectDirectoryForDeepLink(id: "p_demo") == nil)
        for rows: Any in [[[:]], [["id": ""]], [["id": "p_demo"], ["id": "p_demo"]], "invalid"] {
            client.result = ["projects": rows]
            await #expect(throws: (any Error).self) { try await model.projectDirectoryForDeepLink(id: "p_demo") }
        }
        client.result = [:]
        await #expect(throws: (any Error).self) { try await model.projectDirectoryForDeepLink(id: "p_demo") }
        client.result = ["projects": [["id": "p_demo", "path": "/dev/null"]]]
        await #expect(throws: (any Error).self) { try await model.projectDirectoryForDeepLink(id: "p_demo") }
        client.fail = true
        await #expect(throws: (any Error).self) { try await model.projectDirectoryForDeepLink(id: "p_demo") }
        model.setProjectProfile(nil)
        await #expect(throws: (any Error).self) { try await model.projectDirectoryForDeepLink(id: "p_demo") }
        #expect(!client.requests.contains("session.create"))
    }

    @Test func projectCreationAllowsNoSourceFolder() async {
        let client = ProjectSessionActionRPCClient()
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client))
        #expect(await model.createProject(name: " Notes ", folder: nil))
        let request = client.requests.first { $0.method == "projects.create" }
        #expect(request?.params["name"] as? String == "Notes")
        #expect(request?.params["folders"] as? [String] == [])
    }

    @Test func projectCreationPreservesSourceFolder() async {
        let client = ProjectSessionActionRPCClient()
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client))
        #expect(await model.createProject(name: "Repo", folder: "/tmp/repo"))
        let request = client.requests.first { $0.method == "projects.create" }
        #expect(request?.params["folders"] as? [String] == ["/tmp/repo"])
    }

    @Test func projectCreationRejectsBlankName() async {
        let client = ProjectSessionActionRPCClient()
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client))
        #expect(await !model.createProject(name: " \n ", folder: nil))
        #expect(client.requests.isEmpty)
    }

    @Test func automationWorkspaceRowPresentationUsesTruthfulStates() {
        let enabled = CronSummary(id: "job", name: "Job", schedule: "0 * * * *", enabled: true, nextRun: nil)
        let paused = CronSummary(id: "paused", name: "Paused", schedule: "0 * * * *", enabled: false, nextRun: nil)
        let success = CronRunSummary(
            id: "run", status: "completed", jobID: "job", source: nil, claimedAt: "today", error: nil)
        let failure = CronRunSummary(
            id: "failed", status: "failed", jobID: "job", source: nil, claimedAt: "today", error: "timeout")

        #expect(AutomationWorkspaceRowPresentation.make(job: enabled, latestRun: nil).result == .noRun)
        #expect(AutomationWorkspaceRowPresentation.make(job: paused, latestRun: nil).result == .paused)
        #expect(AutomationWorkspaceRowPresentation.make(job: enabled, latestRun: success).result == .succeeded)
        #expect(AutomationWorkspaceRowPresentation.make(job: enabled, latestRun: failure).result == .failed)
        let running = CronRunSummary(
            id: "live", status: "running", jobID: "job", source: nil, claimedAt: nil, error: nil)
        #expect(AutomationWorkspaceRowPresentation.result(for: running) == .running)
        #expect(AutomationWorkspaceRowPresentation.result(for: success) == .succeeded)
    }

    @Test func automationFallsBackToJobLastStatusAndFlagsOverdue() {
        let ran = CronSummary(
            id: "a", name: "A", schedule: "every 1440m", enabled: true, nextRun: "2026-09-24T16:33:41.679148+08:00",
            lastRunAt: "2026-09-23T16:33:41+08:00", lastStatus: "ok")
        let broke = CronSummary(
            id: "b", name: "B", schedule: "every 15m", enabled: true, nextRun: nil,
            lastRunAt: "2026-09-23T16:33:41+08:00", lastStatus: "error", lastError: "boom")
        let now = HumanDateFormatting.date("2026-09-26T00:00:00+08:00")!

        #expect(AutomationWorkspaceRowPresentation.make(job: ran, latestRun: nil).result == .succeeded)
        #expect(AutomationWorkspaceRowPresentation.make(job: broke, latestRun: nil).result == .failed)
        #expect(AutomationWorkspaceRowPresentation.isOverdue(ran, now: now))
        #expect(!AutomationWorkspaceRowPresentation.isOverdue(broke, now: now))
        #expect(CronScheduleFormatting.humanReadable("every 1440m") == "Every day")
        #expect(CronScheduleFormatting.humanReadable("every 10080m") == "Every week")
        #expect(CronScheduleFormatting.humanReadable("every 15m") == "Every 15 minutes")
        #expect(CronScheduleFormatting.humanReadable("every 2h") == "Every 2 hours")
        #expect(
            ControlCenterModel.parseCronJobs([
                "jobs": [["id": "x", "schedule": ["kind": "interval", "minutes": 1440, "display": "every 1440m"]]]
            ]).first?.schedule == "every 1440m")
    }

    @Test func parsesCronListDetailsFromGatewayShape() {
        let job = ControlCenterModel.parseCronJobs([
            "jobs": [
                [
                    "job_id": "41915f3f2593", "name": "Heron", "schedule": "every 1440m",
                    "prompt_preview": "Audit the heron", "model": "gpt-5.6-luna", "provider": "openai-codex",
                    "skills": ["audit"], "enabled_toolsets": ["web"], "script": "scan.sh", "repeat": "forever",
                    "last_delivery_error": "", "last_fire_error": "no gateway", "workdir": NSNull(),
                ]
            ]
        ]).first

        #expect(job?.prompt == "Audit the heron")
        #expect(job?.editableFields.contains(.prompt) == false)
        #expect(
            job?.details
                == CronJobDetails(
                    model: "gpt-5.6-luna", provider: "openai-codex", skills: ["audit"], toolsets: ["web"],
                    script: "scan.sh", repeats: "forever", deliveryError: "no gateway"))
    }

    @Test func automationWorkspaceUsesInspectorOnlyWhenThereIsRoom() {
        #expect(AutomationWorkspaceLayout.usesPersistentInspector(width: 1_000))
        #expect(AutomationWorkspaceLayout.usesPersistentInspector(width: 1_440))
        #expect(!AutomationWorkspaceLayout.usesPersistentInspector(width: 999))
    }

    @Test func automationSelectionDefaultsPreservesAndFallsBackSafely() {
        let jobs = [
            CronSummary(id: "job-a", name: "First", schedule: "0 * * * *", enabled: true, nextRun: nil),
            CronSummary(id: "job-b", name: "Second", schedule: "0 9 * * *", enabled: true, nextRun: nil),
        ]

        #expect(
            WorkspaceActivitySidebar.AutomationHistoryPresentation.selectedJobID(currentID: nil, jobs: jobs) == "job-a")
        #expect(
            WorkspaceActivitySidebar.AutomationHistoryPresentation.selectedJobID(currentID: "job-b", jobs: jobs)
                == "job-b")
        #expect(
            WorkspaceActivitySidebar.AutomationHistoryPresentation.selectedJobID(currentID: "removed", jobs: jobs)
                == "job-a")
        #expect(
            WorkspaceActivitySidebar.AutomationHistoryPresentation.selectedJobID(currentID: "removed", jobs: []) == nil)
    }

    @Test func automationHistoryScopeFiltersSelectedJobAndKeepsGlobalRuns() {
        let runs = [
            CronRunSummary(id: "run-a", status: "completed", jobID: "job-a", source: nil, claimedAt: nil, error: nil),
            CronRunSummary(
                id: "run-b", status: "failed", jobID: "job-b", source: nil, claimedAt: nil, error: "timeout"),
            CronRunSummary(
                id: "run-unlinked", status: "completed", jobID: nil, source: nil, claimedAt: nil, error: nil),
        ]

        let selected = WorkspaceActivitySidebar.AutomationHistoryPresentation.runs(
            runs,
            scope: .selected,
            selectedJobID: "job-a"
        )
        #expect(selected.map(\.id) == ["run-a"])

        let all = WorkspaceActivitySidebar.AutomationHistoryPresentation.runs(
            runs,
            scope: .all,
            selectedJobID: "job-a"
        )
        #expect(all.map(\.id) == ["run-a", "run-b", "run-unlinked"])
    }

    @Test func projectSessionActionPresentationKeepsPinDirectAndProtectsActiveDeletion() {
        let active = ProjectSessionActionPresentation(
            isPinned: true,
            isActive: true,
            isHidden: false,
            pendingAction: nil
        )
        #expect(active.isPinned)
        #expect(!active.canDelete)
        #expect(active.visibilityTitle == "Hide")

        let hidden = ProjectSessionActionPresentation(
            isPinned: false,
            isActive: false,
            isHidden: true,
            pendingAction: .visibility
        )
        #expect(hidden.canDelete)
        #expect(hidden.visibilityTitle == "Show")
        #expect(hidden.pendingAction == .visibility)
    }

    @Test func sidebarSessionAgeUsesReadableUnits() {
        let now = Date(timeIntervalSince1970: 1_000_000_000)
        #expect(SidebarSessionTime.ago(Date(timeIntervalSince1970: -.infinity), now: now) == "Unknown")
        #expect(SidebarSessionTime.ago(now.addingTimeInterval(-59), now: now) == "just now")
        #expect(SidebarSessionTime.ago(now.addingTimeInterval(-60), now: now) == "1 min ago")
        #expect(SidebarSessionTime.ago(now.addingTimeInterval(-240), now: now) == "4 mins ago")
        #expect(SidebarSessionTime.ago(now.addingTimeInterval(-3_600), now: now) == "1 hr ago")
        #expect(SidebarSessionTime.ago(now.addingTimeInterval(-7_200), now: now) == "2 hrs ago")
        #expect(SidebarSessionTime.ago(now.addingTimeInterval(-86_400), now: now) == "1 day ago")
        #expect(SidebarSessionTime.ago(now.addingTimeInterval(-30 * 86_400), now: now) == "30 days ago")
        #expect(SidebarSessionTime.ago(now.addingTimeInterval(60), now: now) == "just now")
    }

    @Test func sidebarSessionTimeIsCompact() {
        let now = Date(timeIntervalSince1970: 1_000_000_000)
        #expect(SidebarSessionTime.short(now.addingTimeInterval(-10), now: now) == "now")
        #expect(SidebarSessionTime.short(now.addingTimeInterval(-9 * 60), now: now) == "9m")
        #expect(SidebarSessionTime.short(now.addingTimeInterval(-3 * 3_600), now: now) == "3h")
        #expect(SidebarSessionTime.short(now.addingTimeInterval(-2 * 86_400), now: now) == "2d")
        #expect(SidebarSessionTime.short(now.addingTimeInterval(60), now: now) == "now")
        #expect(!SidebarSessionTime.short(now.addingTimeInterval(-30 * 86_400), now: now).hasSuffix("d"))
    }

    @Test func conversationRepositoryIdentityRemainsBoundedAndUnlinkedSessionsHaveNone() {
        let linked = ConversationRepositoryBadgePresentation.make(
            projectName: "/Users/example/Projects/a-very-long-repository-name-that-needs-truncation",
            isProjectLinked: true
        )
        #expect(linked?.label.count == ConversationRepositoryBadgePresentation.maximumLabelLength)
        #expect(ConversationRepositoryBadgePresentation.make(projectName: "repo", isProjectLinked: false) == nil)
    }

    @Test func conversationWorkspaceMetricsAdaptWithoutChangingReadingWidth() {
        let fullscreen = ConversationWorkspaceMetrics.resolve(isFullscreen: true)
        let compact = ConversationWorkspaceMetrics.resolve(isFullscreen: false)
        let contextChat = ConversationWorkspaceMetrics.resolve(isFullscreen: false, usesContextChatInsets: true)

        #expect(fullscreen.readingWidth == 760)
        #expect(compact.readingWidth == 760)
        #expect(fullscreen.contentInset == 24)
        #expect(compact.contentInset == 12)
        #expect(contextChat.contentInset == 16)
        #expect(contextChat.composerInset == 16)
        #expect(ConversationWorkspaceMetrics.resolve(isFullscreen: true, usesContextChatInsets: true) == fullscreen)
        #expect(fullscreen.composerMaxWidth == fullscreen.readingWidth)
        #expect(compact.composerMaxWidth == compact.readingWidth)
        #expect(fullscreen.userMessageWidthFraction == 0.72)
        #expect(compact.userMessageWidthFraction == 0.84)
        #expect(!fullscreen.usesCompactToolbarLabels)
        #expect(compact.usesCompactToolbarLabels)
    }

    @Test func arbitraryProjectSessionRenameTrimsTitleAndUsesProfileScopedCommand() async {
        let client = ProjectSessionActionRPCClient()
        let model = DockModel(rpcClient: client)
        let session = HermesSession(
            id: "session-project",
            profileID: "profile-a",
            title: "Old title",
            preview: "preview",
            startedAt: nil,
            messageCount: 1,
            source: "test"
        )

        #expect(await model.renameSession(session, title: "  New title  "))
        let commands = client.requests.compactMap { $0.params["command"] as? String }
        #expect(
            commands.contains("'hermes' '--profile' 'profile-a' 'sessions' 'rename' '--' 'session-project' 'New title'")
        )
    }

    @Test func activeSessionRenameUsesRuntimeID() async {
        let client = ProjectSessionActionRPCClient()
        let model = DockModel(rpcClient: client)
        model.sessionID = "runtime-id"
        model.sessionStorageID = "saved-id"
        let session = HermesSession(
            id: "saved-id", title: "Old", preview: "", startedAt: nil, messageCount: 1, source: "test")

        #expect(await model.renameSession(session, title: "New"))
        #expect(client.requests.first?.method == "session.title")
        #expect(client.requests.first?.params["session_id"] as? String == "runtime-id")
    }

    @Test func arbitraryProjectSessionRenameRejectsEmptyTitleWithoutRPC() async {
        let client = ProjectSessionActionRPCClient()
        let model = DockModel(rpcClient: client)
        let session = HermesSession(
            id: "session-project",
            profileID: "profile-a",
            title: "Old title",
            preview: "preview",
            startedAt: nil,
            messageCount: 1,
            source: "test"
        )

        #expect(!(await model.renameSession(session, title: "  \n ")))
        #expect(client.requests.isEmpty)
    }

    @Test func sessionLifecycleProjectionUsesTextualAccessibleStates() {
        #expect(
            SessionLifecyclePresentation.status(
                for: SessionSummary(id: "active", title: "Active", state: "running", preview: nil)) == .active)
        #expect(
            SessionLifecyclePresentation.status(
                for: SessionSummary(id: "done", title: "Done", state: "completed", preview: nil)) == .completed)
        #expect(
            SessionLifecyclePresentation.status(
                for: SessionSummary(id: "failed", title: "Failed", state: "error", preview: nil)) == .failed)
        #expect(
            SessionLifecyclePresentation.status(
                for: SessionSummary(id: "unknown", title: "Unknown", state: "mystery", preview: nil)) == .unavailable)
        #expect(
            SessionLifecycleStatus.allCases.map(\.label) == ["Active", "Completed", "Failed", "Stale", "Unavailable"])
    }

    @Test func sessionLifecycleProjectionKeepsLastSnapshotStaleOnRefreshFailure() {
        let session = SessionSummary(id: "session-a", title: "Session", state: "running", preview: nil)
        let refresh = ProjectionRefreshState(
            lastSuccess: Date(), error: "connection lost", isStale: true, isRefreshing: false)

        #expect(SessionLifecyclePresentation.status(for: session, refresh: refresh) == .stale)
        #expect(SessionLifecyclePresentation.detail(for: session, refresh: refresh) == "Stale")
    }

    @Test func projectSessionRefreshFailureIsUnavailableWithoutSnapshotAndStaleWithSnapshot() {
        let withoutSnapshot = ControlCenterModel()
        withoutSnapshot.recordProjectionFailure("projects.sessions", error: "connection lost")
        let session = SessionSummary(id: "session-a", title: "Session", state: "running", preview: nil)

        #expect(
            SessionLifecyclePresentation.status(
                for: session, refresh: withoutSnapshot.refreshState(for: "projects.sessions")) == .unavailable)

        let withSnapshot = ControlCenterModel()
        withSnapshot.recordProjectionSuccess("projects.sessions", count: 1)
        withSnapshot.recordProjectionFailure("projects.sessions", error: "connection lost")

        #expect(
            SessionLifecyclePresentation.status(
                for: session, refresh: withSnapshot.refreshState(for: "projects.sessions")) == .stale)
    }

    @Test func currentSessionRowKeepsIdentityAlongsideLifecycleStatus() {
        let session = SessionSummary(id: "session-a", title: "Session", state: "running", preview: nil)

        #expect(SessionLifecyclePresentation.rowLabel(for: session, isCurrent: true) == "Current · Active")
        #expect(SessionLifecyclePresentation.rowLabel(for: session, isCurrent: false) == "Active")
        #expect(
            SessionLifecyclePresentation.accessibilityLabel(for: session, isCurrent: true)
                == "Current · Active: Session")
    }

    @Test func sessionWithoutAnAttributionIDIsUnavailable() {
        let session = SessionSummary(id: "", title: "Unattributed", state: "running", preview: nil)

        #expect(SessionLifecyclePresentation.status(for: session) == .unavailable)
        #expect(SessionLifecyclePresentation.accessibilityLabel(for: session) == "Unavailable: Unattributed")
    }
    @Test func conversationBadgeNormalizesRepositoryNameAndHonorsAssociation() {
        let badge = ConversationRepositoryBadgePresentation.make(
            projectName: "/Users/example/Projects/herm",
            isProjectLinked: true
        )

        #expect(badge?.label == "herm")
        #expect(badge?.accessibilityLabel == "Repository herm")

        #expect(
            ConversationRepositoryBadgePresentation.make(
                projectName: "/Users/example/Projects/unlinked",
                isProjectLinked: false
            ) == nil)
    }

    @Test func conversationBadgeBoundsLongRepositoryNames() {
        let badge = ConversationRepositoryBadgePresentation.make(
            projectName: "/workspace/\(String(repeating: "repository", count: 20))",
            isProjectLinked: true
        )

        #expect(badge?.label.count == ConversationRepositoryBadgePresentation.maximumLabelLength)
        #expect(badge?.label.hasSuffix("…") == true)
        #expect(badge?.accessibilityLabel == "Repository \(badge?.label ?? "")")
        #expect(
            badge?.accessibilityLabel.count == "Repository ".count
                + ConversationRepositoryBadgePresentation.maximumLabelLength)
    }

    @Test func wiredProjectSessionAssociationDrivesLinkedAndUnlinkedBadges() {
        let projection = ConversationRepositoryBadgeAssociationProjection(
            groups: [
                .init(sessionIDs: ["linked-session"], title: "/workspace/linked-repository", isLinked: true),
                .init(sessionIDs: ["unlinked-session"], title: "Unlinked conversations", isLinked: false),
            ]
        )

        #expect(projection.badge(for: "linked-session")?.label == "linked-repository")
        #expect(projection.badge(for: "linked-session")?.accessibilityLabel == "Repository linked-repository")
        #expect(projection.badge(for: "unlinked-session") == nil)
    }

    @Test func projectDisclosureToggleUpdatesCollapsedStateImmediately() {
        var state = ProjectDisclosureState()

        state.toggle(projectID: "project-a")

        #expect(state.isCollapsed(projectID: "project-a"))
        #expect(!state.isCollapsed(projectID: "project-b"))

        state.toggle(projectID: "project-a")

        #expect(!state.isCollapsed(projectID: "project-a"))
    }

    @Test func projectSessionOverflowIsLimitedSortedAndIndependentPerProject() {
        let sessions = (0..<32).map { index in
            HermesSession(
                id: "session-\(index)",
                title: "Session \(index)",
                preview: "Preview \(index)",
                startedAt: nil,
                updatedAt: Date(timeIntervalSince1970: TimeInterval(index)),
                messageCount: 1,
                source: "project"
            )
        }
        var state = ProjectDisclosureState()

        let recent = state.visibleSessions(sessions, projectID: "project-a")
        #expect(recent.count == 10)
        #expect(recent.first?.id == "session-31")
        #expect(recent.last?.id == "session-22")
        #expect(SidebarPage.next(visible: 2, total: 75) == 12)

        state.advance(projectID: "project-a", visible: 10, total: sessions.count)
        state.toggle(projectID: "project-a")
        #expect(state.visibleSessions(sessions, projectID: "project-a").count == 20)
        #expect(state.visibleSessions(sessions, projectID: "project-b").count == 10)
        #expect(state.isCollapsed(projectID: "project-a"))

        state.advance(projectID: "project-a", visible: 20, total: sessions.count)
        #expect(state.visibleSessions(sessions, projectID: "project-a").count == 30)
        state.advance(projectID: "project-a", visible: 30, total: sessions.count)
        #expect(state.visibleSessions(sessions, projectID: "project-a").count == 32)
        state.advance(projectID: "project-a", visible: 32, total: sessions.count)
        #expect(state.visibleSessions(sessions, projectID: "project-a").count == 10)
    }

    private func moveSummary(_ id: String, _ ids: Set<String>) -> ProjectSummary {
        ProjectSummary(
            id: id, name: "/repos/\(id)", repoCount: 1, sessionCount: ids.count, sessionIDs: ids, preview: nil,
            isActive: false)
    }

    @Test func projectsHelperMovesTheSessionBetweenSummaries() {
        let moved = ControlCenterModel.projects(
            [moveSummary("a", ["s1"]), moveSummary("b", []), moveSummary("c", ["s2"])],
            moving: "s1", toProjectID: "b")

        #expect(moved.map(\.sessionIDs) == [[], ["s1"], ["s2"]])
        #expect(moved.map(\.sessionCount) == [0, 1, 1])
    }

    @Test func didMoveSessionRelabelsTheSessionAtOnce() {
        let model = ControlCenterModel(rpc: nil)
        model.projects = [moveSummary("A", ["s1"]), moveSummary("B", [])]
        model.projectSessionsByProjectID = [
            "A": [SessionSummary(id: "s1", title: "t", state: "", preview: nil, updatedAt: nil)]
        ]

        model.didMoveSession(["s1"], toProjectPath: "/repos/B")

        #expect(model.project(forSessionID: "s1")?.id == "B")
        #expect(model.projectSessionsByProjectID["A"]?.contains { $0.id == "s1" } == false)
    }

    @Test func moveDuringARefreshIsNotUndoneByItsLateCompletion() {
        let model = ControlCenterModel(rpc: nil)
        model.projects = [moveSummary("A", ["s1"]), moveSummary("B", [])]
        let stale = UUID()
        model.isRefreshingProjectNavigation = true
        model.projectNavigationRefreshGeneration = stale
        model.projectNavigationRefreshIDs = ["A"]
        model.pendingProjectNavigationSessions = [
            "A": [SessionSummary(id: "s1", title: "t", state: "", preview: nil, updatedAt: nil)]
        ]

        model.didMoveSession(["s1"], toProjectPath: "/repos/B")
        model.completeProjectNavigationRefresh("A", generation: stale)

        #expect(model.project(forSessionID: "s1")?.id == "B")
        #expect(model.projectSessionsByProjectID["A"]?.contains { $0.id == "s1" } != true)
    }

    @Test func moveCancelsTheSharedRefreshCarryingPreMoveMembership() {
        let model = ControlCenterModel(rpc: nil)
        model.projects = [moveSummary("A", ["s1"]), moveSummary("B", [])]
        model.isRefreshing = true
        let generation = model.refreshGeneration
        let inFlight = Task<Void, Never> { _ = try? await Task.sleep(for: .seconds(30)) }
        model.refreshTask = inFlight

        model.didMoveSession(["s1"], toProjectPath: "/repos/B")

        #expect(model.refreshGeneration != generation)
        #expect(inFlight.isCancelled)
        #expect(model.project(forSessionID: "s1")?.id == "B")
    }

    @Test func unchangedProjectRefreshPreservesNavigationOrder() {
        let first = ProjectSummary(
            id: "a", name: "A", repoCount: 1, sessionCount: 0, sessionIDs: [], preview: nil, isActive: false)
        let second = ProjectSummary(
            id: "b", name: "B", repoCount: 1, sessionCount: 0, sessionIDs: [], preview: nil, isActive: false)

        let refreshed = ControlCenterModel.reconcileProjectRefresh(
            current: [first, second], incoming: [second, first])

        #expect(refreshed.map(\.id) == ["a", "b"])
    }

    @Test func initialProjectRefreshUsesDeterministicStableIDOrder() {
        let first = ProjectSummary(
            id: "b", name: "B", repoCount: 1, sessionCount: 0, sessionIDs: [], preview: nil, isActive: false)
        let second = ProjectSummary(
            id: "a", name: "A", repoCount: 1, sessionCount: 0, sessionIDs: [], preview: nil, isActive: false)

        let refreshed = ControlCenterModel.reconcileProjectRefresh(current: [], incoming: [first, second])

        #expect(refreshed.map(\.id) == ["a", "b"])
    }

    @Test func projectMembershipChangesPreserveExistingOrderAndSortNewProjects() {
        let first = ProjectSummary(
            id: "a", name: "A", repoCount: 1, sessionCount: 0, sessionIDs: [], preview: nil, isActive: false)
        let second = ProjectSummary(
            id: "b", name: "B", repoCount: 1, sessionCount: 0, sessionIDs: [], preview: nil, isActive: false)
        let newFirst = ProjectSummary(
            id: "d", name: "D", repoCount: 1, sessionCount: 0, sessionIDs: [], preview: nil, isActive: false)
        let newSecond = ProjectSummary(
            id: "c", name: "C", repoCount: 1, sessionCount: 0, sessionIDs: [], preview: nil, isActive: false)

        let refreshed = ControlCenterModel.reconcileProjectRefresh(
            current: [first, second],
            incoming: [newFirst, second, newSecond]
        )

        #expect(refreshed.map(\.id) == ["b", "c", "d"])
    }

    @Test func changedProjectRowsAcceptAuthoritativeReorder() {
        let first = ProjectSummary(
            id: "a", name: "A", repoCount: 1, sessionCount: 0, sessionIDs: [], preview: nil, isActive: false)
        let second = ProjectSummary(
            id: "b", name: "B", repoCount: 1, sessionCount: 0, sessionIDs: [], preview: nil, isActive: false)
        let changedFirst = ProjectSummary(
            id: "a", name: "A renamed", repoCount: 1, sessionCount: 0, sessionIDs: [], preview: nil, isActive: false)

        let refreshed = ControlCenterModel.reconcileProjectRefresh(
            current: [first, second], incoming: [second, changedFirst])

        #expect(refreshed.map(\.id) == ["b", "a"])
        #expect(refreshed.last?.name == "A renamed")
    }

    @Test func createdProjectSelectionMatchesTheAuthoritativeProjectPath() {
        let projects = [
            ProjectSummary(
                id: "other", name: "/work/other", repoCount: 1, sessionCount: 0, sessionIDs: [], preview: nil,
                isActive: false),
            ProjectSummary(
                id: "created", name: "/work/app", repoCount: 1, sessionCount: 0, sessionIDs: [], preview: nil,
                isActive: false),
        ]

        #expect(ControlCenterModel.projectMatchingPath("/work/app/", projects: projects)?.id == "created")
        #expect(ControlCenterModel.projectMatchingPath("/work/missing", projects: projects) == nil)
    }

    @Test func completedProjectRefreshPublishesAuthoritativeRowsForTheSelectedProject() {
        let createdSession = SessionSummary(id: "created-session", title: "New chat", state: "active", preview: nil)

        #expect(
            ControlCenterModel.projectSessionsAfterNavigationRefresh(
                projectID: "created-project",
                selectedProjectID: "created-project",
                refreshedSessions: [createdSession]
            ) == [createdSession])
        #expect(
            ControlCenterModel.projectSessionsAfterNavigationRefresh(
                projectID: "other-project",
                selectedProjectID: "created-project",
                refreshedSessions: []
            ) == nil)
    }

    @Test func selectedProjectRefreshPublishesCreatedSessionWhenAnotherProjectFinishesLast() async throws {
        let client = ProjectNavigationOrderingClient()
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client))
        model.setProjectProfile("profile-a")

        await model.refreshTask?.value
        try #require(model.projects.count == 2)

        model.selectProject(forPath: "/work/created")

        let deadline = ContinuousClock.now + .seconds(5)
        while model.pendingProjectNavigationSessions["created"] == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        client.finishOtherProject()
        try #require(model.pendingProjectNavigationSessions["created"] != nil)
        let finished = ContinuousClock.now + .seconds(5)
        while model.isRefreshingProjectNavigation, ContinuousClock.now < finished {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(!model.isRefreshingProjectNavigation)
        #expect(model.selectedProjectID == "created")
        #expect(model.projectSessions.map(\.id) == ["created-session"])
    }

    @Test func projectNewChatCreationClearsOldSelectionAndFocusesAuthoritativeSession() async throws {
        let client = ProjectNewChatHandoffClient()
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        let conversation = DockModel(rpcClient: client)
        control.setProjectProfile("profile-a")

        // Time-bounded, not a yield count: loaded CI runners need more turns.
        let loaded = Date().addingTimeInterval(5)
        while control.projects.count < 2, Date() < loaded { try await Task.sleep(for: .milliseconds(5)) }
        try #require(control.projects.count == 2)

        control.openProject(control.projects.first { $0.id == "other" }!)
        #expect(control.selectedProjectID == "other")

        // This is the same handoff used by WorkspaceActivitySidebar's
        // project-new-chat action: clear the old project, create the
        // authoritative session, select its owning project, then focus it.
        control.closeProject()
        #expect(control.selectedProjectID == nil)
        #expect(control.projectSessions.isEmpty)
        await conversation.startNewChat(in: "/work/created")
        guard let createdSessionID = conversation.sessionID else {
            Issue.record("project new chat did not return an authoritative session ID")
            return
        }
        control.selectProject(forPath: "/work/created")
        control.focus(sessionID: createdSessionID)

        let focused = Date().addingTimeInterval(5)
        while !control.projectSessions.contains(where: { $0.id == createdSessionID }), Date() < focused {
            try await Task.sleep(for: .milliseconds(5))
        }
        try await Task.sleep(for: .milliseconds(100))

        #expect(control.selectedProjectID == "created")
        #expect(control.currentFocus?.sessionID == createdSessionID)
        #expect(control.projectSessions.map(\.id) == [createdSessionID])
        #expect(client.createdSessionPath == "/work/created")
    }

    @Test func clearingSelectedProfileDisablesProjectHydration() {
        let model = ControlCenterModel()

        model.setProjectProfile("bot-a")
        model.setProjectProfile(nil)

        #expect(model.projectProfileID == nil)
        #expect(model.projectProfileScopeUnavailable)
    }

    @Test func syntheticProjectBucketsAreNotRenderableProjects() {
        let projects = ControlCenterModel.parseProjects([
            "projects": [
                ["id": "tmp", "name": "TMP"],
                ["id": "P_A3A4F8A1", "name": "P_A3A4F8A1"],
                ["id": "repo-1", "name": "iboard-lokal"],
            ]
        ])

        #expect(projects.map(\.isRenderableProject) == [false, false, true])
    }

    @Test func projectCountsNestedSessionsWhenTheDeclaredCountIsStale() async {
        let projects = await ControlCenterModel.parseProjectsOffMain([
            "projects": [
                [
                    "id": "dock",
                    "name": "herm",
                    "session_count": 0,
                    "repos": [["sessions": [["id": "session-1", "state": "active"]]]],
                ]
            ]
        ])

        #expect(projects.first?.sessionCount == 1)
        #expect(projects.first?.sessionIDs == Set(["session-1"]))
    }

    @Test func compactTreeKeepsPreviewsAndMembershipBeforeProjectHydration() async {
        let client = ProjectSessionIsolationClient()
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.projects = ControlCenterModel.parseProjects([
            "projects": [
                [
                    "id": "A", "path": "/repos/A", "sessionCount": 2, "sessionIds": ["A-preview", "A-older"],
                    "previewSessions": [["id": "A-preview", "title": "Recent", "preview": "Latest"]],
                ],
                ["id": "B", "path": "/repos/B", "sessionCount": 1],
            ]
        ])

        #expect(control.projects.first?.previewSessions?.map(\.id) == ["A-preview"])
        #expect(control.projects.first?.sessionIDs == ["A-preview", "A-older"])
        #expect(client.requestedProjectIDs.isEmpty)

        let load = control.loadProjectNavigationSessions("A")
        #expect(control.loadProjectNavigationSessions("A") == nil)
        await load?.value
        #expect(control.loadProjectNavigationSessions("A") == nil)
        #expect(client.requestedProjectIDs == ["A"])
        #expect(control.projectSessionsByProjectID["A"]?.map(\.id) == ["A-session"])
        #expect(control.projectSessionsByProjectID["B"] == nil)
    }

    @Test func malformedSessionContextRemainsUnavailableAndUsesUniqueFallbackCategories() {
        let context = ControlCenterModel.parseSessionContext([
            "categories": [
                ["tokens": 10],
                ["tokens": 20],
            ]
        ])

        #expect(context.contextPercent == nil)
        #expect(context.categories.map(\.id) == ["category-0", "category-1"])
        #expect(context.categories.map(\.label) == ["Category 1", "Category 2"])
        #expect(SessionContextPressure.make(percent: context.contextPercent) == .unavailable)
        #expect(context.compressionThresholdTokens == nil)
        #expect(context.compressionEnabled == nil)
    }

    @Test func sessionUsageKeepsOptionalRuntimeMetricsAbsentInsteadOfZero() {
        let full = ControlCenterModel.parseSessionUsage([
            "model": "claude-opus", "input": 1_200, "output": 300, "reasoning": 80, "total": 1_580, "calls": 4,
            "cache_hit_pct": 62, "compressions": 1, "avg_latency_s": 2.4, "avg_tps": 51.3,
        ])
        #expect(full.reasoningTokens == 80)
        #expect(full.cacheHitPercent == 62)
        #expect(full.compactions == 1)
        #expect(SessionTokenFormatting.speed(tokensPerSecond: 51.3, latency: 2.4) == "51 tok/s · 2.4s avg")

        let bare = ControlCenterModel.parseSessionUsage(["calls": 0, "input": 0, "output": 0, "total": 0])
        #expect(bare.cacheHitPercent == nil)
        #expect(bare.averageLatencySeconds == nil)
        #expect(SessionTokenFormatting.speed(tokensPerSecond: nil, latency: nil) == nil)
    }

    @Test func sessionContextFilesKeepHermesStatusAndDistinguishMissingManifest() {
        let context = ControlCenterModel.parseSessionContext([
            "context_files": [
                [
                    "label": "AGENTS.md", "path": "/repo/AGENTS.md", "est_tokens": 1_200, "loaded": true,
                    "status": "loaded",
                ],
                [
                    "label": "CLAUDE.md", "path": "/repo/CLAUDE.md", "est_tokens": 900, "loaded": false,
                    "status": "shadowed",
                ],
                ["label": "SOUL.md", "path": "/h/SOUL.md", "est_tokens": 40, "loaded": true, "status": "flagged"],
                ["path": "/no-label"],
            ]
        ])
        let files = context.files ?? []
        #expect(files.map(\.label) == ["AGENTS.md", "CLAUDE.md", "SOUL.md"])
        #expect(files[0].note == nil && !files[0].needsAttention)
        #expect(files[1].note == "Not loaded: a higher-priority context file wins" && !files[1].needsAttention)
        #expect(files[2].loaded && files[2].needsAttention)
        #expect(ControlCenterModel.parseSessionContext([:]).files == nil)
    }

    @Test func sessionContextUsesRuntimeCompactionThresholdInsteadOfFullWindow() {
        let context = ControlCenterModel.parseSessionContext([
            "context_used": 60_046,
            "context_max": 128_000,
            "compression_threshold_tokens": 60_000,
            "compression_enabled": true,
            "context_estimated": true,
        ])
        #expect(context.compressionThresholdTokens == 60_000)
        #expect(context.contextUsed > (context.compressionThresholdTokens ?? 0))
        #expect(context.contextUsed < context.contextMax)
        #expect(context.compressionEnabled == true)
        #expect(context.contextEstimated)
        #expect(
            ControlCenterModel.parseSessionContext(["compression_threshold_tokens": -1]).compressionThresholdTokens
                == nil)
    }

    @Test func checkpointsRequireAnEnabledBoundedPayload() {
        let checkpoints = ControlCenterModel.parseCheckpoints([
            "enabled": true,
            "checkpoints": [
                ["hash": "abc123", "timestamp": "2026-09-07T12:00:00Z", "message": "Before refactor"],
                ["timestamp": "2026-09-07T12:01:00Z"],
            ],
        ])

        #expect(
            checkpoints == [
                HermesCheckpointSummary(hash: "abc123", timestamp: "2026-09-07T12:00:00Z", message: "Before refactor")
            ])
        #expect(ControlCenterModel.parseCheckpoints(["enabled": false, "checkpoints": [["hash": "abc"]]]).isEmpty)
        #expect(
            ControlCenterModel.parseCheckpoints([
                "enabled": true, "checkpoints": Array(repeating: ["hash": "abc"], count: 51),
            ]).isEmpty)
    }

    @Test func parsesNestedProjectSessionsAndDeduplicatesRows() {
        let result: [String: Any] = [
            "project": [
                "repos": [
                    [
                        "lanes": [
                            [
                                "sessions": [
                                    ["id": "one", "title": "First", "state": "active", "preview": "Investigate"],
                                    ["id": "two", "name": "Second", "status": "idle"],
                                    ["id": "one", "title": "First again", "state": "active"],
                                ]
                            ]
                        ]
                    ]
                ]
            ]
        ]

        let sessions = ControlCenterModel.parseProjectSessions(result)

        #expect(sessions.map(\.id) == ["one", "two"])
        #expect(sessions.first?.title == "First")
        #expect(sessions.last?.state == "idle")
    }

    @Test func sessionKanbanQueryDoesNotDependOnCapabilityProbe() {
        #expect(
            ControlCenterModel.shouldAttemptSessionKanbanQuery(
                sessionID: "session-a",
                hasCLI: true
            ))
        #expect(
            !ControlCenterModel.shouldAttemptSessionKanbanQuery(
                sessionID: nil,
                hasCLI: true
            ))
        #expect(
            !ControlCenterModel.shouldAttemptSessionKanbanQuery(
                sessionID: "session-a",
                hasCLI: false
            ))
    }

    @Test func globalKanbanFilterNeverRetainsSessionScope() {
        let scoped = KanbanListFilter(
            status: "running",
            assignee: "rook",
            mine: true,
            sessionID: "session-a",
            includeArchived: true,
            sort: "updated"
        )
        let global = ControlCenterModel.globalKanbanFilter(scoped)
        #expect(global.sessionID == nil)
        #expect(global.status == "running")
        #expect(global.assignee == "rook")
        #expect(global.mine)
        #expect(global.includeArchived)
        #expect(global.sort == "updated")
    }

    @Test func sessionKanbanRefreshCoalescesOnlyIdenticalInFlightQueries() {
        let active = SessionKanbanProjectionRequest(sessionID: "session-a", boardSlug: "default")

        #expect(
            ControlCenterModel.shouldCoalesceSessionKanbanRefresh(
                activeRequest: active,
                hasInFlightTask: true,
                requested: active
            ))
        #expect(
            !ControlCenterModel.shouldCoalesceSessionKanbanRefresh(
                activeRequest: active,
                hasInFlightTask: true,
                requested: SessionKanbanProjectionRequest(sessionID: "session-b", boardSlug: "default")
            ))
        #expect(
            !ControlCenterModel.shouldCoalesceSessionKanbanRefresh(
                activeRequest: active,
                hasInFlightTask: false,
                requested: active
            ))
    }

    @Test func onlyIdleQuietSessionKanbanRequestsUseTheSlowerBackstop() {
        let task = KanbanTaskSummary(
            id: "card", title: "Review", status: "running", detail: nil, priority: nil, assignee: nil)
        #expect(
            ControlCenterModel.sessionKanbanBackstopAge(quiet: true, knownTasks: [], hasUnresolvedReference: false)
                == 90)
        #expect(
            ControlCenterModel.sessionKanbanBackstopAge(quiet: true, knownTasks: [task], hasUnresolvedReference: false)
                == nil)
        #expect(
            ControlCenterModel.sessionKanbanBackstopAge(quiet: true, knownTasks: [], hasUnresolvedReference: true)
                == nil)
        #expect(
            ControlCenterModel.sessionKanbanBackstopAge(quiet: false, knownTasks: [], hasUnresolvedReference: false)
                == nil)
    }

    @Test func sessionKanbanResultRemainsCurrentWhileGlobalBoardSelectionResolves() {
        // Session Activity owns a distinct projection. The global board picker
        // resolving from nil to a board must not discard that in-flight result.
        #expect(
            ControlCenterModel.isCurrentSessionKanbanResult(
                generationMatches: true,
                publishedSessionID: "session-a",
                requestedSessionID: "session-a",
                publishedBoardSlug: nil,
                requestedBoardSlug: nil
            ))
        #expect(
            !ControlCenterModel.isCurrentSessionKanbanResult(
                generationMatches: true,
                publishedSessionID: "session-b",
                requestedSessionID: "session-a",
                publishedBoardSlug: nil,
                requestedBoardSlug: nil
            ))
        #expect(
            !ControlCenterModel.isCurrentSessionKanbanResult(
                generationMatches: true,
                publishedSessionID: "session-a",
                requestedSessionID: "session-a",
                publishedBoardSlug: "default",
                requestedBoardSlug: nil
            ))
    }

    @Test func parsesDelegatedAgents() {
        let agents = ControlCenterModel.parseAgents([
            "active": [
                ["subagent_id": "agent-1", "role": "researcher", "status": "running", "session_id": "session-1"]
            ]
        ])

        #expect(agents.first?.id == "agent-1")
        #expect(agents.first?.name == "researcher")
        #expect(agents.first?.sessionID == "session-1")
    }

    @Test func excludesCompletedAgentsFromTheLiveDelegationProjection() {
        let agents = ControlCenterModel.parseAgents([
            "active": [
                ["subagent_id": "running", "status": "running"],
                ["subagent_id": "finished", "status": "completed"],
                ["subagent_id": "failed", "status": "failed"],
            ]
        ])

        #expect(agents.map(\.id) == ["running"])
    }

    @Test func searchesAcrossHydratedControlSources() {
        let results = ControlCenterModel.makeSearchResults(
            query: "launch",
            sessions: [SessionSummary(id: "s1", title: "Launch plan", state: "active", preview: "Prepare release")],
            attention: [],
            reminders: [
                ReminderSummary(id: "r1", title: "Launch checklist", list: "Work", dueDate: nil, isOverdue: false)
            ],
            projects: []
        )

        #expect(results.count == 2)
        #expect(results.map(\.reference.source).contains(.hermesSession))
        #expect(results.map(\.reference.source).contains(.appleReminder))
    }

    @Test func sessionKanbanProjectionPublishesOnlyExactSessionAttribution() {
        let parsed = ControlCenterModel.parseKanbanTasks(
            """
            [
              {"id":"current","title":"Current task","session_id":"session-a"},
              {"id":"other","title":"Other task","session_id":"session-b"},
              {"id":"unscoped","title":"Unscoped task"}
            ]
            """)

        let scoped = ControlCenterModel.filterSessionKanbanTasks(parsed, sessionID: "session-a")

        #expect(scoped.map(\.id) == ["current"])
    }

    @Test func parsesKanbanJSONWithoutOwningTheRecords() {
        let tasks = ControlCenterModel.parseKanbanTasks(
            """
            [{"id":"k1","title":"Prepare launch","status":"ready","body":"Write the checklist","priority":"1","assignee":"operator"}]
            """)

        #expect(tasks.count == 1)
        #expect(tasks.first?.title == "Prepare launch")
        #expect(tasks.first?.status == "ready")
        #expect(tasks.first?.assignee == "operator")
    }

    @Test func kanbanTaskParserPreservesAggregateBoardOwnership() {
        let tasks = ControlCenterModel.parseKanbanTasks(
            "[{\"id\":\"k1\",\"title\":\"Cross-board task\",\"status\":\"ready\",\"board_slug\":\"client-board\"}]"
        )

        #expect(tasks.first?.boardSlug == "client-board")
    }

    @Test func presentsConfiguredBotModelAndProviderForKanbanAssignee() {
        let bot = BotSummary(
            id: "rook", name: "Rook", title: nil, description: nil, model: "gpt-5", provider: "openai",
            isActive: true, chat: nil, avatarURL: nil, preview: nil, lastActive: nil, isHidden: false, hasAvatar: false,
            isDefault: false)

        let metadata = KanbanModelMetadataPresentation.make(taskModel: nil, taskProvider: nil, bot: bot)

        #expect(metadata.label == "openai / gpt-5")
        #expect(!metadata.isOverride)
    }

    @Test func marksKanbanCardModelOverrideDistinctFromBotConfiguration() {
        let bot = BotSummary(
            id: "rook", name: "Rook", title: nil, description: nil, model: "gpt-5", provider: "openai",
            isActive: true, chat: nil, avatarURL: nil, preview: nil, lastActive: nil, isHidden: false, hasAvatar: false,
            isDefault: false)

        let metadata = KanbanModelMetadataPresentation.make(
            taskModel: "claude-sonnet", taskProvider: "anthropic", bot: bot)

        #expect(metadata.label == "anthropic / claude-sonnet")
        #expect(metadata.isOverride)
    }

    @Test func reportsMissingKanbanModelHonestly() {
        let metadata = KanbanModelMetadataPresentation.make(taskModel: nil, taskProvider: nil, bot: nil)

        #expect(metadata.label == "Model unavailable")
        #expect(!metadata.isOverride)
    }

    @Test func normalizesEmptyKanbanModelMetadata() {
        let bot = BotSummary(
            id: "rook", name: "Rook", title: nil, description: nil, model: "  gpt-5  ", provider: " \n",
            isActive: true, chat: nil, avatarURL: nil, preview: nil, lastActive: nil, isHidden: false, hasAvatar: false,
            isDefault: false)

        let metadata = KanbanModelMetadataPresentation.make(taskModel: " \t", taskProvider: " ", bot: bot)

        #expect(metadata.label == "gpt-5")
        #expect(!metadata.isOverride)
    }

    @Test func resolvesKanbanMetadataFromHiddenAssignedBot() {
        let bot = BotSummary(
            id: "rook", name: "Rook", title: nil, description: nil, model: "gpt-5", provider: "openai",
            isActive: true, chat: nil, avatarURL: nil, preview: nil, lastActive: nil, isHidden: true, hasAvatar: false,
            isDefault: false)

        let resolved = KanbanModelMetadataPresentation.bot(for: "ROOK", in: [bot])

        #expect(resolved == bot)
        #expect(
            KanbanModelMetadataPresentation.make(taskModel: nil, taskProvider: nil, bot: resolved).label
                == "openai / gpt-5")
    }

    @Test func parsesKanbanModelOverrideMetadata() {
        let task = ControlCenterModel.parseKanbanTasks(
            """
            [{"id":"k-model","title":"Use alternate model","status":"ready","assignee":"rook","model_override":"claude-sonnet","provider_override":"anthropic"}]
            """
        ).first

        #expect(task?.modelOverride == "claude-sonnet")
        #expect(task?.providerOverride == "anthropic")
    }

    @Test func strictKanbanParserDistinguishesEmptyBoardFromMalformedOutput() {
        let empty = ControlCenterModel.parseKanbanTasksStrict("[]", boardSlug: "default")
        #expect(empty != nil)
        #expect(empty?.isEmpty == true)
        #expect(ControlCenterModel.parseKanbanTasksStrict("{}", boardSlug: "default") == nil)
        #expect(ControlCenterModel.parseKanbanTasksStrict("not-json", boardSlug: "default") == nil)
        let wrapped = ControlCenterModel.parseKanbanTasksStrict(
            "{\"tasks\":[{\"id\":\"wrapped\",\"title\":\"Wrapped task\",\"status\":\"running\"}]}", boardSlug: "default"
        )
        #expect(wrapped?.map(\.id) == ["wrapped"])
    }

    @Test func parsesKanbanBoardInventoryWithoutLeakingDatabasePaths() {
        let boards = ControlCenterModel.parseKanbanBoards(
            """
            [{"slug":"default","name":"Default","description":"","is_current":true,"archived":false,"db_path":"/private/hermes.db","counts":{"ready":1},"total":1}]
            """)

        #expect(
            boards == [
                KanbanBoardSummary(
                    slug: "default", name: "Default", description: nil, isCurrent: true, archived: false, total: 1,
                    counts: ["ready": 1])
            ])
        #expect(!String(describing: boards).contains("hermes.db"))
    }

    @Test func parsesInstalledHermesNumericPriorityAndByStatusStats() {
        let tasks = ControlCenterModel.parseKanbanTasks(
            """
            [{"id":"t_b6f0fce2","title":"test","status":"ready","priority":0,"assignee":null}]
            """)
        let stats = ControlCenterModel.parseKanbanStats(
            """
            {"by_status":{"ready":1},"by_assignee":{},"oldest_ready_age_seconds":12}
            """)

        #expect(tasks.first?.priority == "0")
        #expect(stats?.counts == ["ready": 1])
    }

    @Test func parsesKanbanTaskDetailAndRunsFromJSON() {
        let fallback = KanbanTaskSummary(
            id: "k1", title: "Fallback", status: "todo", detail: nil, priority: nil, assignee: nil)
        let detail = ControlCenterModel.parseKanbanTaskDetail(
            """
            {"id":"k1","title":"Implement detail","body":"Inspect the run history","status":"review","priority":"high","assignee":"worker"}
            """, fallback: fallback)
        let runs = ControlCenterModel.parseKanbanRuns(
            """
            [{"id":"r1","status":"complete","outcome":"success","profile":"worker","summary":"Done","elapsed":"4s"}]
            """)

        #expect(detail?.title == "Implement detail")
        #expect(detail?.status == "review")
        #expect(runs.first?.outcome == "success")
        #expect(runs.first?.elapsed == "4s")
    }

    @Test func preservesShownKanbanModelOverrideWhenRunsEnrichTheDetail() {
        let fallback = KanbanTaskSummary(
            id: "k-model", title: "Fallback", status: "todo", detail: nil, priority: nil, assignee: nil)
        let detail = ControlCenterModel.parseKanbanTaskDetail(
            """
            {"id":"k-model","title":"Use alternate model","status":"running","assignee":"rook","model_override":"claude-sonnet","provider_override":"anthropic"}
            """, fallback: fallback)
        let runs = ControlCenterModel.parseKanbanRuns("[]")

        let enriched = ControlCenterModel.enrichedKanbanTaskDetail(detail, runs: runs, boardSlug: "default")

        #expect(enriched?.modelOverride == "claude-sonnet")
        #expect(enriched?.providerOverride == "anthropic")
        #expect(enriched?.runs.isEmpty == true)
    }

    @Test func explainsWhyAKanbanTaskIsBlocked() {
        let fallback = KanbanTaskSummary(
            id: "k1", title: "Fallback", status: "todo", detail: nil, priority: nil, assignee: nil)
        let detail = ControlCenterModel.parseKanbanTaskDetail(
            """
            {"task":{"id":"k1","title":"Plan","status":"blocked","last_failure_error":"pid gone"},
             "events":[{"id":1,"kind":"blocked","payload":{"reason":"first"}},{"id":2,"kind":"gave_up","payload":{"reason":"crashed twice"}},{"id":3,"kind":"commented"}]}
            """, fallback: fallback)

        let why = detail?.blockExplanation
        #expect(why?.kind == "gave_up")
        #expect(why?.reason == "crashed twice")
        #expect(why?.lastError == "pid gone")

        let running = ControlCenterModel.parseKanbanTaskDetail(
            """
            {"task":{"id":"k1","title":"Plan","status":"running"},"events":[{"id":1,"kind":"blocked","payload":{"reason":"x"}}]}
            """, fallback: fallback)
        #expect(running?.blockExplanation == nil)
    }

    @Test func parsesWrappedKanbanTaskDetailResponses() {
        let fallback = KanbanTaskSummary(
            id: "k1", title: "Fallback", status: "todo", detail: nil, priority: nil, assignee: nil)
        let detail = ControlCenterModel.parseKanbanTaskDetail(
            "{\"result\":[{\"id\":\"k1\",\"title\":\"Wrapped detail\",\"status\":\"blocked\"}]}",
            fallback: fallback
        )

        #expect(detail?.title == "Wrapped detail")
        #expect(detail?.status == "blocked")
    }

    @Test func fallsBackToKanbanSummaryWhenDetailsAreNotStructured() {
        let task = KanbanTaskSummary(
            id: "k1",
            boardSlug: "default",
            title: "Summary task",
            status: "blocked",
            detail: "Waiting on a dependency",
            priority: "1",
            assignee: "rook"
        )
        let detail = ControlCenterModel.fallbackKanbanTaskDetail(task)

        #expect(detail.title == "Summary task")
        #expect(detail.body == "Waiting on a dependency")
        #expect(detail.status == "blocked")
        #expect(detail.assignee == "rook")
    }

    @Test func selectingKanbanTaskPublishesFallbackBeforeHermesIsAvailable() {
        let control = ControlCenterModel()
        let task = KanbanTaskSummary(
            id: "fallback-live",
            boardSlug: "default",
            title: "Keep summary visible",
            status: "ready",
            detail: "Authoritative board summary",
            priority: "2",
            assignee: "rook"
        )

        control.loadKanbanTask(task)

        #expect(control.kanbanDetail?.id == task.id)
        #expect(control.kanbanDetail?.body == task.detail)
        #expect(control.kanbanDetailTaskIdentity == KanbanTaskIdentity(boardSlug: "default", taskID: task.id))
        #expect(control.kanbanDetailError != nil)
        #expect(control.loadingKanbanDetailTaskID == nil)
    }

    @Test func parsesFullKanbanShowEnvelopeHistory() {
        let fallback = KanbanTaskSummary(
            id: "t_1", title: "Fallback", status: "todo", detail: nil, priority: nil, assignee: nil)
        let detail = ControlCenterModel.parseKanbanTaskDetail(
            """
            {"task":{"id":"t_1","title":"Audit login flow","body":"Check auth","status":"running","assignee":"pike",
              "skills":["security-audit","web-research"],"workflow_template_id":"audit","current_step_key":"scan",
              "workspace_kind":"worktree","workspace_path":"/tmp/ws","branch_name":"audit/login","session_id":"s_9",
              "created_by":"pilot","created_at":1789000000,"started_at":1789000100,"completed_at":null,
              "result":null,"last_failure_error":"  "},
             "latest_summary":"Found two issues","parents":["t_0"],"children":["t_2","t_3"],
             "comments":[{"author":"alice","body":"Focus on tokens","created_at":1789000200},{"author":"x","body":"  ","created_at":1}],
             "events":[{"kind":"claimed","payload":null,"created_at":1789000100,"run_id":7},
                       {"kind":"blocked","payload":"{\\"reason\\": \\"needs creds\\"}","created_at":1789000300,"run_id":7}],
             "runs":[{"id":7,"profile":"pike","step_key":"scan","status":"running","outcome":null,"summary":null,
                      "error":null,"metadata":null,"worker_pid":42,"started_at":1789000100,"ended_at":null}]}
            """, fallback: fallback, boardSlug: "sec")

        #expect(detail?.skills == ["security-audit", "web-research"])
        #expect(detail?.workflowTemplateID == "audit")
        #expect(detail?.currentStepKey == "scan")
        #expect(detail?.branchName == "audit/login")
        #expect(detail?.sessionID == "s_9")
        #expect(detail?.createdAt == Date(timeIntervalSince1970: 1_789_000_000))
        #expect(detail?.lastFailureError == nil)
        #expect(detail?.latestSummary == "Found two issues")
        #expect(detail?.parents == ["t_0"])
        #expect(detail?.children == ["t_2", "t_3"])
        #expect(detail?.comments.map(\.body) == ["Focus on tokens"])
        #expect(detail?.events.map(\.kind) == ["claimed", "blocked"])
        #expect(detail?.events.last?.note == "needs creds")
        #expect(detail?.events.first?.runID == "7")
        #expect(detail?.runs.first?.id == "7")
        #expect(detail?.runs.first?.stepKey == "scan")
        #expect(detail?.runs.first?.boardSlug == "sec")
    }

    @Test func enrichingKanbanDetailWithRunsKeepsShowHistory() {
        let fallback = KanbanTaskSummary(
            id: "t_1", title: "Fallback", status: "todo", detail: nil, priority: nil, assignee: nil)
        let detail = ControlCenterModel.parseKanbanTaskDetail(
            """
            {"task":{"id":"t_1","title":"T","status":"review"},"comments":[{"author":"a","body":"b","created_at":1}]}
            """, fallback: fallback)
        let runs = ControlCenterModel.parseKanbanRuns(#"[{"id":3,"status":"done","outcome":"completed"}]"#)

        let enriched = ControlCenterModel.enrichedKanbanTaskDetail(detail, runs: runs, boardSlug: "b")

        #expect(enriched?.comments.count == 1)
        #expect(enriched?.runs.map(\.id) == ["3"])
        #expect(enriched?.boardSlug == "b")
    }

    @Test func parsesKanbanListSkillsAndWorkflowTemplate() {
        let tasks = ControlCenterModel.parseKanbanTasks(
            """
            [{"id":"t_1","title":"Research vendors","status":"running","skills":["web-research"],"workflow_template_id":"research"},
             {"id":"t_2","title":"Plain","status":"todo","skills":[]}]
            """)

        #expect(tasks.first?.skills == ["web-research"])
        #expect(tasks.first?.workflowTemplateID == "research")
        #expect(tasks.last?.skills.isEmpty == true)
    }

    @Test func parsesHermesAttachmentRows() throws {
        let value = try JSONSerialization.jsonObject(
            with: Data(
                """
                [{"id":4,"filename":"report.pdf","content_type":"application/pdf","size":2048,"uploaded_by":"rook",
                  "stored_path":"/Users/me/.hermes/kanban/attachments/t_1/report.pdf","created_at":1789000000}]
                """.utf8))

        let attachments = ControlCenterModel.parseKanbanAttachments(value, boardSlug: nil, taskID: "t_1")

        #expect(attachments.first?.id == "4")
        #expect(attachments.first?.kind == "application/pdf")
        #expect(attachments.first?.uploadedBy == "rook")
        #expect(attachments.first?.storedPath?.hasSuffix("report.pdf") == true)
    }

    @Test func inspectingKanbanTaskWithoutHermesKeepsSummaryAndLeavesPageDetailAlone() {
        let control = ControlCenterModel()
        let task = KanbanTaskSummary(
            id: "t_office", boardSlug: "default", title: "Office task", status: "running",
            detail: "Summary body", priority: nil, assignee: "rook")

        control.inspectKanbanTask(task)

        let entry = control.kanbanTaskInspections[KanbanTaskIdentity(boardSlug: "default", taskID: "t_office")]
        #expect(entry?.detail.body == "Summary body")
        #expect(entry?.error != nil)
        #expect(entry?.isLoading == false)
        #expect(control.kanbanDetail == nil)
    }

    @Test func kanbanTaskIdentitySeparatesSameTaskIDsAcrossBoards() {
        #expect(
            KanbanTaskIdentity(boardSlug: "one", taskID: "same") != KanbanTaskIdentity(boardSlug: "two", taskID: "same")
        )
        #expect(
            KanbanTaskIdentity(boardSlug: "one", taskID: "same") == KanbanTaskIdentity(boardSlug: "one", taskID: "same")
        )
    }

    @Test func parsesShownKanbanTaskAndCanAttributeExactObservedTaskToSession() {
        let task = ControlCenterModel.parseKanbanTaskSummary(
            """
            {"task":{"id":"t_33604ca9","title":"Correct communications authorization review findings","status":"running","assignee":"rook","started_at":1789015230,"current_step_key":"review"},"events":[{"kind":"heartbeat","created_at":1789015231,"payload":{"note":"still working"}}]}
            """, boardSlug: "default", sessionID: "session-a")

        #expect(task?.id == "t_33604ca9")
        #expect(task?.status == "running")
        #expect(task?.sessionID == "session-a")
        #expect(task?.currentStepKey == "review")
        #expect(task?.latestEventKind == "heartbeat")
        #expect(task?.latestEventNote == "still working")
    }

    @Test func parsesKanbanDiagnosticsAndUsesStableFallbackIDs() {
        let diagnostics = ControlCenterModel.parseKanbanDiagnostics(
            """
            [{"severity":"error","title":"Missing owner","message":"Assign the task","task_id":"k1"},{"severity":"warning","title":"Old task"}]
            """, boardSlug: "board-1")

        #expect(diagnostics.count == 2)
        #expect(diagnostics.first?.taskID == "k1")
        #expect(diagnostics.first?.id == "board-1:k1:error:Missing owner:0")
        #expect(diagnostics.last?.id == "board-1:all:warning:Old task:1")
    }

    @Test func parsesKanbanAttachmentsAndUsesStableFallbackIDs() {
        let attachments = ControlCenterModel.parseKanbanAttachments(
            [
                "attachments": [
                    ["filename": "plan.md", "mime_type": "text/markdown", "size_bytes": 128]
                ]
            ], boardSlug: "board-1", taskID: "k1")

        #expect(attachments.first?.id == "board-1:k1:plan.md:0")
        #expect(attachments.first?.sizeBytes == 128)
    }

    @Test func parsesHermesProjectFactsAndVerificationScope() {
        let facts = ControlCenterModel.parseProjectFacts([
            "facts": [
                "root": "/work/app",
                "manifests": ["Package.swift"],
                "packageManagers": ["swift"],
                "verifyCommands": ["swift test"],
                "contextFiles": ["DESIGN.md"],
            ]
        ])
        let verification = ControlCenterModel.parseVerification([
            "verification": [
                "status": "passed",
                "evidence": ["canonical_command": "swift test", "scope": "targeted", "exit_code": 0],
            ]
        ])

        #expect(facts?.verifyCommands == ["swift test"])
        #expect(facts?.contextFiles == ["DESIGN.md"])
        #expect(verification.state == .passed)
        #expect(verification.evidence?.scope == "targeted")
    }

    @Test func parsesOptionalQualityGateMetadataWithoutInferringMalformedValues() {
        let verification = ControlCenterModel.parseVerification([
            "verification": [
                "status": "passed",
                "evidence": [
                    "adapter": "swiftpm",
                    "captured_at": "2026-08-24T12:00:00Z",
                    "repository_identity": "repo-1",
                    "commit_fingerprint": "abc123",
                    "target_fingerprint": "target-1",
                    "diff_fingerprint": "diff-1",
                    "rules_scope_detail": "Package.swift tests",
                    "stale_reason": "superseded by commit",
                    "exit_code": "not-an-int",
                    "capturedAt": 42,
                ],
            ]
        ])

        #expect(verification.evidence?.adapter == "swiftpm")
        #expect(verification.evidence?.capturedAt == ISO8601DateFormatter().date(from: "2026-08-24T12:00:00Z"))
        #expect(verification.evidence?.repositoryIdentity == "repo-1")
        #expect(verification.evidence?.commitFingerprint == "abc123")
        #expect(verification.evidence?.targetFingerprint == "target-1")
        #expect(verification.evidence?.diffFingerprint == "diff-1")
        #expect(verification.evidence?.rulesScopeDetail == "Package.swift tests")
        #expect(verification.evidence?.staleReason == "superseded by commit")
        #expect(verification.evidence?.exitCode == nil)
    }

    @Test func boundsAndRedactsVerificationEvidenceMetadataAtTheEvidenceBoundary() {
        let verification = ControlCenterModel.parseVerification([
            "verification": [
                "status": "passed",
                "evidence": [
                    "adapter": String(repeating: "adapter-", count: 40),
                    "repository_identity": "/Users/example/private/repo",
                    "commit_fingerprint": String(repeating: "a", count: 161),
                    "target_fingerprint": "target-1",
                    "diff_fingerprint": "diff-1",
                    "rules_scope_detail": "  Package.swift tests  ",
                    "stale_reason": "\u{0000}invalid",
                ],
            ]
        ])

        #expect(verification.evidence?.adapter == nil)
        #expect(verification.evidence?.repositoryIdentity == "••••/private/repo")
        #expect(verification.evidence?.commitFingerprint == nil)
        #expect(verification.evidence?.targetFingerprint == "target-1")
        #expect(verification.evidence?.diffFingerprint == "diff-1")
        #expect(verification.evidence?.rulesScopeDetail == "Package.swift tests")
        #expect(verification.evidence?.staleReason == nil)
    }

    @Test func preservesInvalidStaleReasonAsAnUnrenderedStaleSignal() {
        let verification = ControlCenterModel.parseVerification([
            "verification": [
                "status": "passed",
                "evidence": [
                    "scope": "repository",
                    "exit_code": 0,
                    "stale_reason": "\u{0000}do not expose",
                ],
            ]
        ])

        #expect(verification.evidence?.staleReason == nil)
        #expect(verification.evidence?.hasInvalidStaleReason == true)
        #expect(!String(describing: verification).contains("do not expose"))
    }

    @Test func preservesNonStringStaleReasonAsAnUnrenderedStaleSignal() {
        let verification = ControlCenterModel.parseVerification([
            "verification": [
                "status": "passed",
                "evidence": [
                    "scope": "repository",
                    "exit_code": 0,
                    "stale_reason": ["unsafe": true],
                ],
            ]
        ])

        #expect(verification.evidence?.staleReason == nil)
        #expect(verification.evidence?.hasInvalidStaleReason == true)
        #expect(!String(describing: verification).contains("unsafe"))
    }

    @Test func verificationEvidenceInitializersRemainBackwardCompatible() {
        let evidence = VerificationEvidenceSummary(
            command: "swift test", canonicalCommand: nil, kind: "test", scope: "targeted", status: "passed",
            exitCode: 0, outputSummary: "ok")
        #expect(evidence.adapter == nil)
        #expect(evidence.capturedAt == nil)
    }

    @Test func kanbanChangeRequestsHaveStableActionIdentity() {
        let task = KanbanTaskSummary(
            id: "k1", title: "Task", status: "ready", detail: nil, priority: nil, assignee: nil)

        #expect(KanbanChangeRequest(task: task, action: .complete).id == "complete:k1")
        #expect(KanbanChangeRequest(task: task, action: .block).id == "block:k1")
    }

    @Test func parsesCronRunHistoryAndAttachedErrors() {
        let runs = ControlCenterModel.parseCronRuns(
            """
            run-1  success   job=morning  source=cron  2026-08-08T08:00:00Z
                timed out after 30s
            """)

        #expect(runs.count == 1)
        #expect(runs.first?.jobID == "morning")
        #expect(runs.first?.error == "timed out after 30s")
        #expect(runs.first?.sessionID == nil)
    }

    @Test func parsesCanonicalCronJobIDUsedByHermesRunSessions() {
        let jobs = ControlCenterModel.parseCronJobs([
            "jobs": [
                [
                    "job_id": "f817f2069f9c",
                    "name": "iboard-lokal repo activity",
                    "schedule": "0 10 * * *",
                    "next_run_at": "2026-08-11T10:00:00+08:00",
                    "enabled": true,
                ]
            ]
        ])

        #expect(jobs.first?.id == "f817f2069f9c")
        #expect(jobs.first?.name == "iboard-lokal repo activity")
        #expect(jobs.first?.nextRun == "2026-08-11T10:00:00+08:00")
    }

    @Test func attachesLatestCronRunSessionWithoutUsingAnotherJobsPrefix() {
        let jobs = [
            CronSummary(id: "job-1", name: "Daily report", schedule: "0 9 * * *", enabled: true, nextRun: nil),
            CronSummary(id: "job-10", name: "Weekly report", schedule: "0 9 * * 1", enabled: true, nextRun: nil),
        ]
        let result: [String: Any] = [
            "sessions": [
                ["id": "cron_job-10_2026-08-10T09:00:00", "source": "cron"],
                ["id": "cron_job-1_2026-08-10T09:00:00", "source": "cron"],
                ["id": "cron_job-1_2026-08-09T09:00:00", "source": "cron"],
                ["id": "cron_job-1_ignored", "source": "cli"],
            ]
        ]

        let attached = ControlCenterModel.attachLatestCronSessions(to: jobs, from: result)

        #expect(attached[0].sessionID == "cron_job-1_2026-08-10T09:00:00")
        #expect(attached[1].sessionID == "cron_job-10_2026-08-10T09:00:00")
    }

    @Test func parsesFinalAssistantMessageAsCronReport() {
        let job = CronSummary(id: "job-1", name: "Daily report", schedule: "0 9 * * *", enabled: true, nextRun: nil)
        let result: [String: Any] = [
            "messages": [
                ["role": "user", "content": "Generate the report"],
                ["role": "assistant", "content": "Earlier progress"],
                ["role": "tool", "content": "internal output"],
                ["role": "assistant", "content": [["type": "text", "text": "# Final report\n\nEverything passed."]]],
            ]
        ]

        let report = ControlCenterModel.parseCronReport(result, job: job, sessionID: "cron_job-1_latest")

        #expect(report?.title == "Daily report")
        #expect(report?.markdown == "# Final report\n\nEverything passed.")
    }

    @Test func parsesMCPInventoryWithoutLeakingStatusFormatting() {
        let servers = ControlCenterModel.parseMCPServers(
            """
              MCP Servers:
              Name             Transport                      Tools        Status
              ───────────────────────────────────────────────────────────────────
              github           https://api.example.test/mcp   all          ✓ enabled
              local            npx @example/server            2 selected   ✗ disabled
            """)

        #expect(servers.count == 2)
        #expect(servers.first?.name == "github")
        #expect(servers.first?.transport == "https://api.example.test/mcp")
        #expect(servers.first?.isEnabled == true)
        #expect(servers.last?.tools == "2 selected")
        #expect(servers.last?.isEnabled == false)
    }

    @Test func currentFocusFeedsTodaySnapshot() {
        let model = ControlCenterModel()
        model.focus(sessionID: "session-1")

        #expect(model.todaySnapshot.currentFocus?.source == .hermesSession)
        #expect(model.todaySnapshot.currentFocus?.sessionID == "session-1")
    }

    @Test func lateCardDetailCannotReplaceAnotherSessionsActivity() async throws {
        let client = DelayedSessionCardClient()
        let dock = DockModel(
            initialSessionID: "session-a",
            botActivityFileURL: FileManager.default.temporaryDirectory.appendingPathComponent(
                "kanban-\(UUID().uuidString).json"), rpcClient: client)
        dock.receiveGatewayEvent(
            "tool.start",
            params: [
                "session_id": "session-a",
                "payload": ["name": "terminal", "input": "hermes kanban show t_latecard --json"],
            ])
        let model = ControlCenterModel()
        model.bind(to: dock)
        for _ in 0..<500 where client.pending == nil { try? await Task.sleep(for: .milliseconds(10)) }
        let pending = try #require(client.pending)
        model.refreshSessionKanban(for: "session-b")
        for _ in 0..<500 where model.sessionKanbanTasks.first?.id != "task-b" {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.sessionKanbanTasks.first?.id == "task-b")
        let success = model.refreshState(for: "kanban.session")?.lastSuccess
        pending.resume(returning: [
            "code": 0, "stdout": "{\"id\":\"t_latecard\",\"title\":\"Old session\",\"status\":\"running\"}",
        ])
        client.pending = nil
        for _ in 0..<100 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(model.sessionKanbanSessionID == "session-b")
        #expect(model.sessionKanbanTasks.map(\.id) == ["task-b"])
        #expect(model.refreshState(for: "kanban.session")?.lastSuccess == success)
        model.focus(sessionID: nil)
    }

    @Test func sessionActivityReadsOtherBoardsDespiteGlobalSelection() async {
        let client = SessionKanbanCacheClient()
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client))
        model.selectKanbanBoard(
            KanbanBoardSummary(
                slug: "unrelated", name: "Unrelated", description: nil, isCurrent: true, archived: false, total: 0,
                counts: [:]))
        model.refreshSessionKanban(for: "session-a")
        for _ in 0..<500 where model.sessionKanbanTasks.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(model.selectedKanbanBoardSlug == "unrelated")
        #expect(model.sessionKanbanTasks.map(\.id) == ["task-a"])
        #expect(model.sessionKanbanTasks.first?.boardSlug == "default")
        model.focus(sessionID: nil)
    }

    @Test func refreshDuringSessionReadFetchesAgainWithoutAnotherUserAction() async throws {
        let client = QueuedSessionKanbanClient()
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client))
        model.refreshSessionKanban(for: "session-a")
        for _ in 0..<500 where client.pending == nil { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(client.pending != nil)
        model.refreshSessionKanban(for: "session-a")
        model.refreshSessionKanban(for: "session-a")
        client.pending?.resume(returning: ["columns": []])
        client.pending = nil
        for _ in 0..<500 where model.sessionKanbanTasks.first?.status != "done" {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(client.calls == 2)
        #expect(model.sessionKanbanTasks.first?.status == "done")
        model.focus(sessionID: nil)
    }

    @Test func observedCardsKeepBoardIdentityWithoutAdoptingOtherSessions() throws {
        let tasks = ControlCenterModel.parseKanbanTasks(
            """
            [{"id":"ours","title":"Ours","status":"running","board_slug":"other"},
             {"id":"theirs","title":"Theirs","status":"running","session_id":"session-b"}]
            """)
        let scoped = ControlCenterModel.filterSessionKanbanTasks(
            tasks, sessionID: "session-a", observedIDs: ["ours", "theirs"])
        #expect(scoped.map(\.id) == ["ours"])
        #expect(scoped.first?.boardSlug == "other")
    }

    @Test func restoringSessionAfterFocusClearPublishesTheSharedKanbanRead() async throws {
        let client = QueuedSessionKanbanClient()
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client))
        defer { model.focus(sessionID: nil) }

        model.focus(sessionID: "session-a")
        for _ in 0..<100 where client.pending == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let pending = try #require(client.pending)
        client.pending = nil

        model.focus(sessionID: nil)
        #expect(model.sessionKanbanTasks.isEmpty)
        model.focus(sessionID: "session-a")
        pending.resume(returning: [
            "columns": [
                ["tasks": [["id": "task-a", "title": "Ready", "status": "ready", "session_id": "session-a"]]]
            ]
        ])
        for _ in 0..<100 where model.sessionKanbanTasks.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(model.sessionKanbanTasks.map(\.id) == ["task-a"])
        #expect(client.calls == 1)
    }

    @Test func switchingSessionsRestoresCachedKanbanActivityImmediately() async throws {
        let client = SessionKanbanCacheClient()
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client))

        model.focus(sessionID: "session-a")
        for _ in 0..<1_000 where model.sessionKanbanTasks.map(\.id) != ["task-a"] {
            await Task.yield()
        }
        #expect(model.sessionKanbanTasks.map(\.id) == ["task-a"])

        model.focus(sessionID: "session-b")
        for _ in 0..<1_000 where model.sessionKanbanTasks.map(\.id) != ["task-b"] {
            await Task.yield()
        }
        #expect(model.sessionKanbanTasks.map(\.id) == ["task-b"])

        model.focus(sessionID: "session-a")

        // The previous successful snapshot is restored synchronously. A fresh
        // read still starts, but navigation never presents a false empty list.
        #expect(model.sessionKanbanSessionID == "session-a")
        #expect(model.sessionKanbanTasks.map(\.id) == ["task-a"])
        model.focus(sessionID: nil)
    }

    @Test func boardInventoryResolutionNeverRestartsTheSessionKanbanProjection() {
        let initialResolution = ControlCenterModel.boardInventoryRefreshPlan(
            previousSelection: nil,
            resolvedSelection: "default"
        )
        #expect(initialResolution.refreshBoard)
        #expect(!initialResolution.refreshSession)

        let unchangedResolution = ControlCenterModel.boardInventoryRefreshPlan(
            previousSelection: "default",
            resolvedSelection: "default"
        )
        #expect(!unchangedResolution.refreshBoard)
        #expect(!unchangedResolution.refreshSession)
    }

    @Test func repositoryProjectionFeedsTodaySnapshotWithoutOwningSelection() {
        let model = ControlCenterModel()
        let repository = RepositorySnapshot(
            path: "/work/app", branch: "main", changedFiles: 2, latestCommit: "abc update", isGitRepository: true)

        model.setDevelopmentContextProjection(repository)

        #expect(model.todaySnapshot.developmentContext == repository)

        model.focus(sessionID: "another-session")

        #expect(model.todaySnapshot.developmentContext == nil)
    }

    @Test func latestProjectSelectionOwnsTheSessionProjection() async throws {
        let client = ProjectSessionRaceClient()
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client))
        let slowProject = ProjectSummary(
            id: "slow", name: "Slow", repoCount: 0, sessionCount: 1, sessionIDs: [], preview: nil, isActive: false)
        let fastProject = ProjectSummary(
            id: "fast", name: "Fast", repoCount: 0, sessionCount: 1, sessionIDs: [], preview: nil, isActive: false)

        model.openProject(slowProject)
        model.openProject(fastProject)
        try await Task.sleep(for: .milliseconds(80))

        #expect(model.selectedProjectID == "fast")
        #expect(model.selectedProject?.id == "fast")
        #expect(model.projectSessions.map(\.id) == ["fast-session"])

        model.openProject(slowProject)
        model.closeProject()
        try await Task.sleep(for: .milliseconds(80))

        #expect(model.selectedProjectID == nil)
        #expect(model.selectedProject == nil)
        #expect(model.projectSessions.isEmpty)
    }

    @Test func overlappingProjectReadsShareOnlyTheSameProfileAndProject() async throws {
        let client = ProjectSessionRaceClient()
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client))
        async let first = model.readProjectSessions("slow", profileID: "alpha")
        async let second = model.readProjectSessions("slow", profileID: "alpha")
        async let otherProfile = model.readProjectSessions("slow", profileID: "beta")
        let firstIDs = try await first.map(\.id)
        let secondIDs = try await second.map(\.id)
        let otherIDs = try await otherProfile.map(\.id)
        #expect(firstIDs == ["slow-session"])
        #expect(secondIDs == firstIDs)
        #expect(otherIDs == firstIDs)
        #expect(client.requestedProfiles.sorted() == ["alpha", "beta"])
        #expect(model.projectSessionReads.isEmpty)
    }

    @Test func projectSessionRefreshStateDoesNotLeakAcrossProjects() async throws {
        let client = ProjectSessionIsolationClient()
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client))
        let projectA = ProjectSummary(
            id: "project-a", name: "A", repoCount: 0, sessionCount: 1, sessionIDs: [], preview: nil, isActive: false)
        let projectB = ProjectSummary(
            id: "project-b", name: "B", repoCount: 0, sessionCount: 1, sessionIDs: [], preview: nil, isActive: false)

        model.openProject(projectA)
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.refreshState(for: model.projectSessionsProjectionKey(for: projectA.id))?.lastSuccess != nil)
        #expect(model.projectSessions.map(\.id) == ["project-a-session"])

        client.failingProjectID = projectA.id
        model.openProject(projectA)
        try await Task.sleep(for: .milliseconds(50))
        let projectARefresh = model.refreshState(for: model.projectSessionsProjectionKey(for: projectA.id))
        #expect(client.requestedProjectIDs == [projectA.id, projectA.id])
        #expect(model.projectSessions.map(\.id) == ["project-a-session"])
        #expect(
            model.projectionState(for: model.projectSessionsProjectionKey(for: projectA.id))
                == .stale(1, safeMessage: "Hermes projection is unavailable. Refresh to try again."))
        #expect(SessionLifecyclePresentation.status(for: model.projectSessions[0], refresh: projectARefresh) == .stale)

        client.failingProjectID = projectB.id
        model.openProject(projectB)
        try await Task.sleep(for: .milliseconds(50))

        let projectBRefresh = model.refreshState(for: model.projectSessionsProjectionKey(for: projectB.id))
        let projectBKey = model.projectSessionsProjectionKey(for: projectB.id)
        #expect(client.requestedProjectIDs == [projectA.id, projectA.id, projectB.id])
        #expect(model.refreshState(for: model.projectSessionsProjectionKey(for: projectA.id))?.isStale == true)
        #expect(projectBRefresh?.isStale == false)
        #expect(projectBRefresh?.error != nil)
        #expect(model.selectedProjectID == projectB.id)
        #expect(model.projectSessions.isEmpty)
        #expect(
            model.projectionState(for: projectBKey)
                == .failed(safeMessage: "Hermes projection is unavailable. Refresh to try again."))
        #expect(
            SessionLifecyclePresentation.status(
                for: SessionSummary(id: "project-b-session", title: "B", state: "active", preview: nil),
                refresh: projectBRefresh) == .unavailable)
    }

    @Test func verifiedSessionProjectSurvivesCompactProjectRefresh() async throws {
        let client = SessionProjectMembershipClient()
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client))

        model.focus(sessionID: "session-1")
        model.refresh()
        for _ in 0..<100_000 {
            if model.project(forSessionID: "session-1")?.name == "/work/iboard-lokal" {
                break
            }
            await Task.yield()
        }

        #expect(model.project(forSessionID: "session-1")?.name == "/work/iboard-lokal")

        client.returnCompactTree = true
        model.refresh()
        for _ in 0..<100_000 {
            if model.project(forSessionID: "session-1")?.name == "/work/iboard-lokal" {
                break
            }
            await Task.yield()
        }

        // A compact tree omits session rows; it is not evidence that an
        // already verified Hermes membership was removed.
        #expect(model.project(forSessionID: "session-1")?.name == "/work/iboard-lokal")
    }

    @Test func parsesHermesAssigneesAndJourneyNodes() {
        let assignees = ControlCenterModel.parseKanbanAssignees(
            """
            [{"name":"default"},{"profile":"worker"},{"name":"default"}]
            """)
        let journey = ControlCenterModel.parseJourneyNodes(
            """
            {"nodes":[{"id":"skill-1","label":"Planning","kind":"skill","category":"development","state":"active","useCount":3}]}
            """)

        #expect(assignees == ["default", "worker"])
        #expect(
            journey == [
                HermesJourneyNode(
                    id: "skill-1", label: "Planning", kind: "skill", category: "development", state: "active",
                    useCount: 3)
            ])
    }

    @Test func cronCreationRetainsFailureAndPreservesHermesScheduleInput() async {
        let capability = CapabilityState(
            id: "rpc-scheduling", title: "Cron", detail: "Available", isAvailable: true, recovery: nil)
        let failingClient = CronCreationClient(shouldFail: true)
        let failingModel = ControlCenterModel(rpc: HermesControlRPC(client: failingClient), capabilities: [capability])

        #expect(await failingModel.createCron(name: " Morning", schedule: "0 9 * * *", prompt: "Review") == false)
        #expect(!failingModel.isActionPending("cron.create"))
        #expect(failingModel.lastError != nil)

        let succeedingClient = CronCreationClient(shouldFail: false)
        let succeedingModel = ControlCenterModel(
            rpc: HermesControlRPC(client: succeedingClient), capabilities: [capability])

        #expect(await succeedingModel.createCron(name: " Morning ", schedule: " 0 9 * * * ", prompt: " Review "))
        #expect(succeedingClient.createdParams?["name"] as? String == "Morning")
        #expect(succeedingClient.createdParams?["schedule"] as? String == " 0 9 * * * ")
        #expect(succeedingClient.createdParams?["prompt"] as? String == "Review")
    }

    @Test func cronCreationDelegatesScheduleGrammarToHermes() async {
        let capability = CapabilityState(
            id: "rpc-scheduling", title: "Cron", detail: "Available", isAvailable: true, recovery: nil)
        let client = CronCreationClient(shouldFail: false)
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client), capabilities: [capability])

        #expect(await model.createCron(name: "Bad", schedule: "not a schedule", prompt: "Review"))
        #expect(client.createdParams?["schedule"] as? String == "not a schedule")
        #expect(model.lastError == nil)
    }

    @Test func parsesProcessListGatewayShape() {
        let processes = ControlCenterModel.parseProcesses([
            "processes": [
                [
                    "session_id": "proc_94ccdb69988a", "pid": 93601, "command": "sh lane.sh 1",
                    "status": "running", "output_preview": "tail",
                    "output_tail": "LANE 1 · Fix login · plan\n\u{1B}[32mLANE 1 · Fix login · build\u{1B}[0m\n\n",
                ],
                ["session_id": "proc_2", "pid": 93610, "command": "npm test", "status": "exited", "output_tail": ""],
            ]
        ])
        #expect(processes.map(\.id) == ["proc_94ccdb69988a", "proc_2"])
        #expect(processes.map(\.state) == ["running", "exited"])
        #expect(processes[0].latestOutput == "LANE 1 · Fix login · build")
        #expect(processes[1].latestOutput == nil)
    }

    @Test func killProcessRequiresVerifiedSupportAndNeverCallsRPC() async {
        let client = ProcessControlClient()
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client))

        let process = ProcessSummary(id: "p-1", name: "node", state: "running", detail: nil)
        #expect(await model.killProcess(model.processStopConfirmation(process)) == false)
        #expect(client.killCallCount == 0)
        #expect(model.lastError?.contains("unavailable") == true)
    }

    @Test func projectionRefreshPreservesLastSuccessAfterTransientFailure() async throws {
        let client = ProjectionRefreshClient()
        let model = ControlCenterModel(rpc: HermesControlRPC(client: client))

        model.refresh()
        // refresh() is dropped while one is running; wait for the whole pass.
        for _ in 0..<500 where model.isRefreshing || model.refreshState(for: "projects")?.lastSuccess == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.refreshState(for: "projects")?.isStale == false)
        #expect(model.refreshState(for: "projects")?.lastSuccess != nil)

        client.failProjects = true
        model.refresh()
        for _ in 0..<500 where model.isRefreshing || model.refreshState(for: "projects")?.isStale != true {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(model.refreshState(for: "projects")?.isStale == true)
        #expect(model.refreshState(for: "projects")?.isRefreshing == false)
    }
}

@MainActor
private final class ProjectSessionRaceClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    private(set) var requestedProfiles: [String] = []

    func connect() async throws {}
    func close() {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        guard method == "projects.project_sessions",
            let projectID = params["project_id"] as? String
        else { return [:] }
        if let profile = params["profile"] as? String { requestedProfiles.append(profile) }
        if projectID == "slow" {
            try await Task.sleep(for: .milliseconds(40))
        }
        return ["sessions": [["id": "\(projectID)-session", "title": projectID, "state": "active"]]]
    }
}

@MainActor
private final class ProjectSessionIsolationClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var failingProjectID: String?
    private(set) var requestedProjectIDs: [String] = []

    func connect() async throws {}
    func close() {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        guard method == "projects.project_sessions",
            let projectID = params["project_id"] as? String
        else { return [:] }
        requestedProjectIDs.append(projectID)
        if projectID == failingProjectID {
            throw NSError(
                domain: "ProjectSessionIsolationClient", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "project session refresh failed"])
        }
        return ["sessions": [["id": "\(projectID)-session", "title": projectID, "state": "active"]]]
    }
}

@MainActor
private final class ProjectNavigationOrderingClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    private var otherProjectRead: CheckedContinuation<Void, Never>?
    private var canFinishOtherProject = false

    func finishOtherProject() {
        canFinishOtherProject = true
        otherProjectRead?.resume()
        otherProjectRead = nil
    }

    func connect() async throws {}
    func close() {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        switch method {
        case "projects.tree":
            return [
                "projects": [
                    ["id": "created", "name": "/work/created", "session_count": 1],
                    ["id": "other", "name": "/work/other", "session_count": 1],
                ]
            ]
        case "projects.project_sessions":
            guard let projectID = params["project_id"] as? String else { return [:] }
            if projectID == "other", !canFinishOtherProject {
                await withCheckedContinuation { otherProjectRead = $0 }
            }
            return ["sessions": [["id": "\(projectID)-session", "title": projectID, "state": "active"]]]
        default:
            return [:]
        }
    }
}

@MainActor
private final class ProjectNewChatHandoffClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    private(set) var createdSessionPath: String?

    func connect() async throws {}
    func close() {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        switch method {
        case "projects.tree":
            return [
                "projects": [
                    ["id": "created", "name": "/work/created", "session_count": 1],
                    ["id": "other", "name": "/work/other", "session_count": 1],
                ]
            ]
        case "projects.project_sessions":
            guard let projectID = params["project_id"] as? String else { return [:] }
            if projectID == "other" {
                try await Task.sleep(for: .milliseconds(40))
            }
            let sessionID = projectID == "created" ? "created-session" : "other-session"
            return ["sessions": [["id": sessionID, "title": projectID, "state": "active"]]]
        case HermesFeatureIDs.ID.sessionCreate.rawValue:
            createdSessionPath = params["cwd"] as? String
            return ["session_id": "created-session"]
        default:
            return [:]
        }
    }
}

@MainActor
private final class SessionKanbanCacheClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?

    func connect() async throws {}
    func close() {}

    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        if path.hasPrefix("/api/plugins/kanban/boards") {
            return [
                "boards": [
                    ["slug": "default", "name": "Default", "is_current": true, "archived": false],
                    ["slug": "unrelated", "name": "Unrelated", "is_current": false, "archived": false],
                ]
            ]
        }
        if path.hasPrefix("/api/plugins/kanban/board?board=unrelated") { return ["columns": []] }
        if path == "/api/plugins/kanban/board?board=default&include_archived=true" {
            return [
                "columns": [
                    [
                        "tasks": [
                            ["id": "task-a", "title": "First session", "status": "running", "session_id": "session-a"],
                            [
                                "id": "task-b", "title": "Second session", "status": "running",
                                "session_id": "session-b",
                            ],
                        ]
                    ]
                ]
            ]
        }
        return [:]
    }

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] { [:] }
}

@MainActor
private final class SessionProjectMembershipClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var returnCompactTree = false

    func connect() async throws {}
    func close() {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        switch method {
        case "projects.tree":
            if returnCompactTree {
                return ["projects": [["id": "iboard", "name": "/work/iboard-lokal", "session_count": 1]]]
            }
            return ["projects": [["id": "iboard", "name": "/work/iboard-lokal", "session_count": 1]]]
        case "projects.project_sessions":
            return ["sessions": [["id": "session-1", "title": "Fix issues", "state": "active"]]]
        case "shell.exec":
            return ["code": 0, "stdout": ""]
        default:
            return [:]
        }
    }
}

@MainActor
private final class CronCreationClient: HermesRPCClientProtocol {
    enum Failure: Error { case rejected }

    var onEvent: ((String, [String: Any]) -> Void)?
    let shouldFail: Bool
    private(set) var createdParams: [String: Any]?

    init(shouldFail: Bool) {
        self.shouldFail = shouldFail
    }

    func connect() async throws {}
    func close() {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        if method == "cron.manage", params["action"] as? String == "add" {
            createdParams = params
            if shouldFail { throw Failure.rejected }
            return ["success": true, "job_id": "created-job"]
        }
        return [:]
    }
}

@MainActor
private final class ProcessControlClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    private(set) var killCallCount = 0

    func connect() async throws {}
    func close() {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        if method == "process.kill" { killCallCount += 1 }
        return [:]
    }
}

@MainActor
private final class ProjectionRefreshClient: HermesRPCClientProtocol {
    enum Failure: Error { case projects }

    var onEvent: ((String, [String: Any]) -> Void)?
    var failProjects = false

    func connect() async throws {}
    func close() {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        if method == "projects.tree", failProjects { throw Failure.projects }
        if method == "shell.exec" { return ["code": 0, "stdout": ""] }
        return [:]
    }
}

@MainActor
private final class ProjectSessionActionRPCClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    private(set) var requests: [(method: String, params: [String: Any])] = []

    func connect() async throws {}
    func close() {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        requests.append((method, params))
        if method == "shell.exec" { return ["stdout": "usage: hermes sessions rename session_id title", "code": 0] }
        return [:]
    }
}

@MainActor
private final class QueuedSessionKanbanClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var pending: CheckedContinuation<[String: Any], Never>?
    var calls = 0
    func connect() async throws {}
    func close() {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] { [:] }
    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        if path.hasPrefix("/api/plugins/kanban/boards") { return ["boards": [["slug": "default"]]] }
        calls += 1
        if calls == 1 { return await withCheckedContinuation { pending = $0 } }
        return [
            "columns": [
                ["tasks": [["id": "task-a", "title": "Finished", "status": "done", "session_id": "session-a"]]]
            ]
        ]
    }
}

@MainActor
private final class DelayedSessionCardClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var pending: CheckedContinuation<[String: Any], Never>?
    func connect() async throws {}
    func close() {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        if method == "shell.exec", let command = params["command"] as? String, command.contains("'show'") {
            return await withCheckedContinuation { pending = $0 }
        }
        return [:]
    }
    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        if path.hasPrefix("/api/plugins/kanban/boards") { return ["boards": [["slug": "default"]]] }
        return [
            "columns": [
                [
                    "tasks": [
                        ["id": "task-b", "title": "Second session", "status": "running", "session_id": "session-b"]
                    ]
                ]
            ]
        ]
    }
}
