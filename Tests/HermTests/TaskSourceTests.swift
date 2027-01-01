import Foundation
import Testing

@testable import Herm

@Suite("Task sources")
struct TaskSourceTests {
    @Test func tasksSourceBoundaryDoesNotUseCronOrRewriteDescriptions() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let sidebar = try String(
            contentsOf: root.appendingPathComponent("Sources/Herm/ControlCenter/WorkspaceActivitySidebar+Tasks.swift"),
            encoding: .utf8)
        let settings = try String(
            contentsOf: root.appendingPathComponent("Sources/Herm/Tasks/TaskSuggestionsView.swift"), encoding: .utf8)
        for forbidden in [
            "control.createCron", "control.runCronNow", "control.editCron", "control.removeCron",
            "control.setCronToolsets", "loadTaskSyncReport", "refreshSourceStatuses", "control.cronJobs",
        ] {
            #expect(!sidebar.contains(forbidden), "Tasks must not use \(forbidden)")
        }
        for forbidden in ["Start syncing", "Run now", "Stop syncing", "Open Automations"] {
            #expect(!settings.contains(forbidden), "Tasks must not offer \(forbidden)")
        }
        #expect(settings.contains("TaskProviderAccountSettings(model: providerModel, onEditToken: onEditToken)"))
    }

    @Test func tokenDraftIsHostedByTheTasksSheetRatherThanTheSourcesPopover() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let sidebar = try String(
            contentsOf: root.appendingPathComponent("Sources/Herm/ControlCenter/WorkspaceActivitySidebar+Tasks.swift"),
            encoding: .utf8)
        let accounts = try String(
            contentsOf: root.appendingPathComponent("Sources/Herm/Tasks/TaskProviderAccountSettings.swift"),
            encoding: .utf8)
        let sheet = try String(
            contentsOf: root.appendingPathComponent("Sources/Herm/Tasks/TaskProviderTokenSheet.swift"),
            encoding: .utf8)
        #expect(sidebar.contains(".dockSheet(item: $taskProviderTokenRequest)"))
        #expect(sidebar.contains("taskSources.scope?.credentialNamespace == request.namespace"))
        #expect(!accounts.contains("SecureField("))
        #expect(sheet.contains("SecureField("))
    }

    @Test func parsesGitHubGitLabAndJiraLinks() throws {
        let issue = try #require(TaskSourceLink.parse("https://github.com/chryzxc/herm/issues/12"))
        #expect(issue.kind == .github)
        #expect(issue.label == "chryzxc/herm#12")
        #expect(issue.githubPath == "/repos/chryzxc/herm/issues/12")

        let pull = try #require(TaskSourceLink.parse("https://github.com/chryzxc/herm/pull/7"))
        #expect(pull.githubPath == "/repos/chryzxc/herm/issues/7")

        let mr = try #require(TaskSourceLink.parse("https://gitlab.com/acme/web/app/-/merge_requests/45"))
        #expect(mr.kind == .gitlab)
        #expect(mr.label == "acme/web/app!45")
        #expect(mr.githubPath == nil)

        let jira = try #require(TaskSourceLink.parse("https://acme.atlassian.net/browse/PROJ-123"))
        #expect(jira.kind == .jira)
        #expect(jira.label == "PROJ-123")

        #expect(TaskSourceLink.parse("file:///etc/passwd") == nil)
        #expect(TaskSourceLink.parse("https://example.com/x")?.kind == nil)
    }

    @Test func tasksImportedDescriptionRequiresExplicitSourceCheck() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let inspectorFile = "Sources/Herm/ControlCenter/WorkspaceActivitySidebar+KanbanInspector.swift"
        let inspector = try String(contentsOf: root.appendingPathComponent(inspectorFile), encoding: .utf8)
        #expect(inspector.contains("rendersMarkdown: TaskSourceLink.find(in: body) == nil"))
        #expect(inspector.contains("Text(verbatim: text).dockFont(role)"))
        let checkButton =
            "Button(failed ? \"Retry GitHub status\" : \"Check GitHub status\") {"
            + "\n                        taskSources.loadState(of: source, tracking: tracking)\n                    }"
        #expect(inspector.contains(checkButton))
        #expect(inspector.components(separatedBy: "taskSources.loadState(of:").count == 2)
        #expect(inspector.contains("if let source { kanbanSourceRow(source, tracking: tracking) }"))
        #expect(!inspector.contains(".onAppear {"))
    }

    @Test func findsTheSourceLineInATaskBody() {
        let body = "Some intro\nSource: <https://github.com/a/b/issues/3>\nmore"
        #expect(TaskSourceLink.find(in: body)?.label == "a/b#3")
        #expect(TaskSourceLink.find(in: "No link here") == nil)
        #expect(TaskSourceLink.find(in: nil) == nil)
    }

    @Test func taskBodyRoundTripsItsSourceAndTrimsLongText() {
        let item = makeItem(number: 9, body: String(repeating: "x", count: TaskSourcePresentation.bodyLimit + 50))
        let body = TaskSourcePresentation.taskBody(for: item)
        #expect(TaskSourceLink.find(in: body)?.url == item.url)
        #expect(body.contains("GitHub issue o/r#9 (assigned to you)"))
        #expect(body.count < TaskSourcePresentation.bodyLimit + 200)
    }

    @Test func mergeKeepsEachItemOnceWithItsMostDirectReason() {
        let mention = makeItem(number: 1, reason: .mentioned, updated: 10)
        let assigned = makeItem(number: 1, reason: .assigned, updated: 10)
        let newer = makeItem(number: 2, reason: .reviewRequested, updated: 20)
        let merged = TaskSourcePresentation.merge([[mention], [assigned, newer]])
        #expect(merged.map(\.number) == [2, 1])
        #expect(merged.last?.reason == .assigned)
    }

    @Test func githubSuggestionsKeepReportedStateWithoutGuessingReviewStatus() {
        var row: [String: Any] = [
            "number": 4, "title": "Fix it", "html_url": "https://github.com/o/r/pull/4",
            "pull_request": [:], "state": "open",
        ]
        #expect(TaskSourcePresentation.item(from: row, reason: .reviewRequested)?.providerStatus == .reported("Open"))
        row["draft"] = true
        #expect(TaskSourcePresentation.item(from: row, reason: .assigned)?.providerStatus == .reported("Draft"))
        row["state"] = "closed"
        #expect(TaskSourcePresentation.item(from: row, reason: .assigned)?.providerStatus == .reported("Closed"))
        row.removeValue(forKey: "state")
        #expect(TaskSourcePresentation.item(from: row, reason: .assigned)?.providerStatus == nil)
    }

    @Test func itemParsingSkipsRowsWithoutAUsableURL() {
        let good: [String: Any] = [
            "id": 637, "number": 4, "title": "Fix it", "html_url": "https://github.com/o/r/pull/4", "pull_request": [:],
            "labels": [["name": "bug", "color": "d73a4a"]], "updated_at": "2026-11-20T10:00:00Z",
        ]
        let item = TaskSourcePresentation.item(from: good, reason: .assigned)
        #expect(item?.isPullRequest == true)
        #expect(item?.repository == "o/r")
        #expect(item?.labels == ["bug"])
        #expect(item?.labelColors == ["bug": "d73a4a"])
        #expect(item?.updatedAt != nil)
        #expect(item.flatMap { TaskSourceTracking.Link(body: TaskSourcePresentation.taskBody(for: $0)) }?.itemID == 637)
        var bad = good
        bad["html_url"] = "https://gitlab.com/o/r/-/issues/4"
        #expect(TaskSourcePresentation.item(from: bad, reason: .assigned) == nil)
    }

    @Test func groupsByMatchedProjectThenOtherRepositories() {
        let items = [makeItem(number: 1, repository: "Acme/App"), makeItem(number: 2, repository: "x/y")]
        let groups = TaskSourcePresentation.groups(
            items, projectByRepository: ["acme/app": "p1"], projectNames: ["p1": "app"])
        #expect(groups.map(\.title) == ["app", "Others"])
        #expect(groups.first?.projectID == "p1")
    }

    @Test func mentionsOutsideYourProjectsAreLeftOut() {
        let items = [
            makeItem(number: 1, repository: "acme/app", reason: .mentioned),
            makeItem(number: 2, repository: "stranger/repo", reason: .mentioned),
            makeItem(number: 3, repository: "stranger/repo", reason: .reviewRequested),
        ]
        let groups = TaskSourcePresentation.groups(
            items, projectByRepository: ["acme/app": "p1"], projectNames: ["p1": "app"])
        #expect(groups.flatMap(\.items).map(\.number) == [1, 3])
        #expect(groups.last?.items.map(\.number) == [3])
    }

    @Test func mentionSearchSkipsWorkspacesWithoutRepositoriesAndScopesSmallProjectSets() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)  // 2027-01-15 UTC
        let unscoped = TaskSourcePresentation.searchQueries(viewer: "me", now: now)
        #expect(!unscoped.contains { $0.reason == .mentioned })
        let queries = TaskSourcePresentation.searchQueries(
            viewer: "me", projectRepositories: ["Me/App", "org/tool", "me/app"], now: now)
        let mention = queries.first { $0.reason == .mentioned }?.query
        #expect(mention == "is:open archived:false mentions:me updated:>=2026-12-16 repo:me/app repo:org/tool")
        #expect(queries.first { $0.reason == .assigned }?.query.contains("updated") == false)

        let wide = TaskSourcePresentation.searchQueries(
            viewer: "me", projectRepositories: (1...30).map { "org/project-\($0)" }, now: now)
        #expect(
            wide.filter { $0.reason == .mentioned }.map(\.query) == [
                "is:open archived:false mentions:me updated:>=2026-12-16"
            ])
    }

    @Test func inboxGetsDirectAsksAndProjectsGetEverythingForTheirRepository() {
        let items = [
            makeItem(number: 1, repository: "acme/app", reason: .assigned),
            makeItem(number: 2, repository: "acme/app", reason: .mentioned),
            makeItem(number: 3, repository: "x/y", reason: .reviewRequested),
            makeItem(number: 4, repository: "acme/app", reason: .assigned),
        ]
        let map = ["acme/app": "p1"]
        let planned = [items[3].id: makeTask(id: "t4")]
        let inbox = TaskSourcePresentation.suggestions(
            items, in: .inbox, projectByRepository: map, planned: planned, hidden: [:])
        #expect(inbox.visible.map(\.number) == [1, 3])
        let project = TaskSourcePresentation.suggestions(
            items, in: .project("p1"), projectByRepository: map, planned: planned, hidden: [:])
        #expect(project.visible.map(\.number) == [1, 2])
        #expect(
            TaskSourcePresentation.toPlanByProject(items, projectByRepository: map, planned: planned, hidden: [:])
                == ["p1": 2])
    }

    @Test func hiddenItemsReturnOnlyWhenTheyAskMoreOfYou() {
        let mention = makeItem(number: 1, reason: .mentioned)
        let review = makeItem(number: 2, reason: .reviewRequested)
        var raw = TaskSuggestionMemory.hiding("", mention)
        raw = TaskSuggestionMemory.hiding(raw, review)
        let hidden = TaskSuggestionMemory.hidden(from: raw)
        #expect(hidden == [mention.id: .mentioned, review.id: .reviewRequested])
        #expect(TaskSuggestionMemory.isHidden(mention, in: hidden))
        var assigned = mention
        assigned.reason = .assigned
        #expect(!TaskSuggestionMemory.isHidden(assigned, in: hidden))
        let split = TaskSourcePresentation.suggestions(
            [review, assigned], in: .inbox, projectByRepository: [:], planned: [:], hidden: hidden)
        #expect(split.visible.map(\.number) == [1])
        #expect(split.hidden.map(\.number) == [2])
        #expect(
            TaskSuggestionMemory.hidden(from: TaskSuggestionMemory.showing(raw, review)) == [mention.id: .mentioned])
    }

    @Test func hidingTheSameItemTwiceKeepsOneEntryAndTheListStaysBounded() {
        let item = makeItem(number: 1)
        let twice = TaskSuggestionMemory.hiding(TaskSuggestionMemory.hiding("", item), item)
        #expect(twice.split(separator: "\n").count == 1)
        var raw = ""
        for number in 0..<(TaskSuggestionMemory.hiddenLimit + 5) {
            raw = TaskSuggestionMemory.hiding(raw, makeItem(number: number + 1))
        }
        #expect(TaskSuggestionMemory.hidden(from: raw).count == TaskSuggestionMemory.hiddenLimit)
    }

    @Test func quietProjectsWithSuggestionsBecomeActive() {
        let project = ProjectSummary(
            id: "p1", name: "/src/app", repoCount: 1, sessionCount: 0, sessionIDs: [], preview: nil, isActive: false)
        let snapshot = TaskWorkspacePresentation.make(tasks: [], projects: [project], scope: .all, toPlan: ["p1": 3])
        #expect(snapshot.activeProjects.map(\.id) == ["p1"])
        #expect(snapshot.idleProjects.isEmpty)
    }

    @Test func unassignedIssuesInYourRepositoriesAreFetchedAndRankBelowDirectAsks() {
        let queries = TaskSourcePresentation.searchQueries(viewer: "octo")
        let query = queries.first { $0.reason == .newInRepository }?.query
        #expect(query == "is:open is:issue archived:false no:assignee -author:octo user:octo")
        #expect(TaskSourceReason.reviewRequested < .newInRepository)
        #expect(TaskSourceReason.newInRepository < .mentioned)
        let item = makeItem(number: 9, repository: "octo/app", reason: .newInRepository)
        #expect(TaskSourcePresentation.isRelevant(item, projectByRepository: [:]))
        let inbox = TaskSourcePresentation.suggestions(
            [item], in: .inbox, projectByRepository: [:], planned: [:], hidden: [:])
        #expect(inbox.visible.count == 1)
    }

    @Test func unassignedIssuesAreAlsoSearchedInProjectRepositoriesWithinGitHubsLimit() {
        let repos = (1...30).map { "acme-org/service-\($0)" } + ["octo/app", "Acme-Org/service-1"]
        let queries = TaskSourcePresentation.searchQueries(viewer: "octo", projectRepositories: repos)
            .filter { $0.reason == .newInRepository }.map(\.query)
        #expect(queries.first == "is:open is:issue archived:false no:assignee -author:octo user:octo")
        let repoQueries = queries.dropFirst()
        #expect(repoQueries.count > 1)
        #expect(repoQueries.allSatisfy { $0.count <= TaskSourcePresentation.maxSearchQueryLength })
        let searched = repoQueries.flatMap { $0.split(separator: " ").filter { $0.hasPrefix("repo:") } }
        #expect(searched.count == 30)
        #expect(!searched.contains("repo:octo/app"))
        #expect(TaskSourcePresentation.searchQueries(viewer: "octo").count == 3)
    }

    @Test func sourceStatusIsReadFromTheBodyAndCategorized() {
        let body = "Source: https://acme.atlassian.net/browse/PROJ-1\nStatus: In Review\nJira PROJ-1"
        #expect(TaskSourceStatus.find(in: body) == TaskSourceStatus(title: "In Review", category: .review))
        #expect(TaskSourceStatus.find(in: "Source: https://x.y/z") == nil)
        #expect(TaskSourceStatus.find(in: "Status:   ") == nil)
        #expect(TaskSourceStatus.find(in: "\(body.components(separatedBy: "\n")[0])\n\nNotes\nStatus: Done") == nil)
        #expect(TaskSourceStatus.category(for: "In Progress") == .inProgress)
        #expect(TaskSourceStatus.category(for: "Draft") == .inProgress)
        #expect(TaskSourceStatus.category(for: "Code Review") == .review)
        #expect(TaskSourceStatus.category(for: "QA") == .review)
        #expect(TaskSourceStatus.category(for: "Blocked") == .blocked)
        #expect(TaskSourceStatus.category(for: "Done") == .done)
        #expect(TaskSourceStatus.category(for: "Merged") == .done)
        #expect(TaskSourceStatus.category(for: "To Do") == .todo)
        #expect(TaskSourceStatus.category(for: "Backlog") == .todo)
    }

    @Test func automationConfigurationKeepsExplicitToolsetsOptional() {
        let toolsets = ["connections", "terminal"]
        #expect(CronConfigurationDraft(toolsets: toolsets).parameters["enabled_toolsets"] as? [String] == toolsets)
        #expect(CronConfigurationDraft().parameters["enabled_toolsets"] == nil)
    }

    @Test func toPlanListsEveryProjectAndDirectAsksButNoTasks() {
        func item(_ n: Int, _ reason: TaskSourceReason, repo: String) -> TaskSourceItem {
            TaskSourceItem(
                kind: .github, repository: repo, number: n, isPullRequest: false, title: "t\(n)", body: "",
                url: URL(string: "https://github.com/\(repo)/issues/\(n)")!, updatedAt: nil, reason: reason, labels: [])
        }
        let map = ["o/app": "p1"]
        let items = [
            item(1, .mentioned, repo: "o/app"), item(2, .newInRepository, repo: "o/app"),
            item(3, .assigned, repo: "x/other"), item(4, .mentioned, repo: "x/other"),
        ]
        let all = TaskSourcePresentation.suggestions(
            items, in: .everything, projectByRepository: map, planned: [:], hidden: [:])
        #expect(all.visible.map(\.number) == [1, 2, 3])
        let task = KanbanTaskSummary(
            id: "t", title: "t", status: "ready", detail: nil, priority: nil, assignee: nil, completedAt: nil,
            projectID: nil, createdAt: nil)
        #expect(!TaskWorkspacePresentation.includes(task, in: .toPlan(projectID: nil)))
        #expect(TaskScope.toPlan(projectID: "p1").isToPlan)
    }

    @Test func gitHubPreferenceDefaultsToOnAndPreservesLegacyOptOuts() {
        #expect(!TaskSourcePreferences.disabled(from: "").contains(.github))
        let both = TaskSourcePreferences.toggled("jira", .github, enabled: false)
        #expect(both == "github,jira")
        #expect(TaskSourcePreferences.toggled(both, .github, enabled: true) == "jira")
        // Unknown values from a future or older build are ignored, not fatal.
        #expect(TaskSourcePreferences.disabled(from: "linear,gitlab") == [.gitlab])
    }

    @Test func toolChoicesAreKeptPerGateway() {
        var local = GatewayConnectionSettings()
        local.mode = .local
        var otherLocal = GatewayConnectionSettings()  // a fresh settings ID each launch
        otherLocal.mode = .local
        #expect(TaskSourcePreferences.storageKey(for: local) == TaskSourcePreferences.storageKey(for: otherLocal))

        var remote = GatewayConnectionSettings()
        remote.mode = .remote
        remote.remoteURL = "https://Hermes.Example.com"
        var cloud = remote
        cloud.mode = .cloud
        var ssh = GatewayConnectionSettings()
        ssh.mode = .ssh
        ssh.sshHost = "box"
        ssh.sshUser = "me"
        var sshOtherProfile = ssh
        sshOtherProfile.remoteProfile = "coder"

        let keys = [local, remote, cloud, ssh, sshOtherProfile].map(TaskSourcePreferences.storageKey(for:))
        #expect(Set(keys).count == keys.count)
        for key in [TaskSuggestionMemory.hiddenKey(for:), TaskSuggestionMemory.seenKey(for:)] {
            #expect(key(local) == key(otherLocal))
            let scopes = [local, remote, cloud, ssh, sshOtherProfile].map(key)
            #expect(Set(scopes).count == scopes.count)
        }
        #expect(TaskSourcePreferences.gatewayScope(remote) == "remote:https://hermes.example.com")
        #expect(TaskSourcePreferences.gatewayScope(ssh) == "ssh:me@box:22")
    }

    @Test func accentsAreStableCategoriesNotDecoration() {
        #expect(TaskAccent.reason(.assigned) == .teal)
        #expect(TaskAccent.project("p-1") == TaskAccent.project("p-1"))
    }

    @Test func reasonFilterKeepsOnlyMatchingItems() {
        let items = [
            makeItem(number: 1, reason: .assigned), makeItem(number: 2, reason: .mentioned),
            makeItem(number: 3, reason: .reviewRequested),
        ]
        #expect(items.filter(TaskSourceFilter.all.matches).count == 3)
        #expect(items.filter(TaskSourceFilter.mentioned.matches).map(\.number) == [2])
        #expect(items.filter(TaskSourceFilter.reviewRequested.matches).map(\.number) == [3])
    }

    @MainActor @Test func searchEnvelopeDistinguishesEmptyMalformedAndIncomplete() async throws {
        for (payload, expected) in [
            ("{\"items\":[],\"incomplete_results\":false}", TaskSourceModel.LoadState.loaded),
            ("{}", .failed(message: "GitHub returned an unreadable response.", stale: false)),
            (
                "{\"items\":\"invalid\",\"incomplete_results\":false}",
                .failed(message: "GitHub returned an unreadable response.", stale: false)
            ),
            (
                "{\"items\":[],\"incomplete_results\":true}",
                .failed(message: "Some GitHub search results may be incomplete or unavailable.", stale: false)
            ),
        ] {
            let model = TaskSourceModel(client: GitHubClient(transport: TaskSearchTransport(payload: payload)))
            model.updateScope(.init(binding: 1, profile: nil, projects: []))
            await model.refresh(resolve: { _ in nil })?.value
            #expect(model.state == expected)
        }
    }

    @MainActor @Test func readsLaterGitHubSearchPagesWithoutShowingThePartialWarning() async {
        let transport = PaginatedTaskSearchTransport()
        let model = TaskSourceModel(client: GitHubClient(transport: transport))
        model.updateScope(.init(binding: 1, profile: nil, projects: []))
        await model.refresh(resolve: { _ in nil })?.value
        #expect(model.state == .loaded)
        #expect(model.items.count == 101)
        #expect(model.items.contains { $0.number == 101 })
    }

    @MainActor @Test func aFullyReadGitHubSearchCapIsInformational() async {
        let transport = PaginatedTaskSearchTransport(total: 20_000)
        let model = TaskSourceModel(client: GitHubClient(transport: transport))
        model.updateScope(.init(binding: 1, profile: nil, projects: []))
        await model.refresh(resolve: { _ in nil })?.value
        #expect(model.state == .loaded)
        #expect(model.items.count == 1_000)
        #expect(model.searchLimitReached)
        #expect(await transport.peak == 1)
    }

    @MainActor @Test func refreshRevalidatesProjectOrigins() async {
        let transport = TaskSearchTransport(payload: "{\"items\":[],\"incomplete_results\":false}")
        let model = TaskSourceModel(client: GitHubClient(transport: transport))
        model.updateScope(.init(binding: 1, profile: nil, projects: [.init(id: "p", path: "/repo")]))
        let reference = GitHubRepositoryReference(
            owner: "acme", name: "app", webURL: URL(string: "https://github.com/acme/app")!)
        await model.refresh(resolve: { _ in reference })?.value
        #expect(model.projectByRepository == ["acme/app": "p"])
        await model.refresh(resolve: { _ in nil })?.value
        #expect(model.projectByRepository.isEmpty)
    }

    @MainActor @Test func partialReadIsFreshUntilALaterFailedRefreshRetainsIt() async {
        let transport = PartialSearchTransport()
        let model = TaskSourceModel(client: GitHubClient(transport: transport))
        model.updateScope(.init(binding: 1, profile: nil, projects: []))
        await model.refresh(resolve: { _ in nil })?.value
        #expect(model.items.count == 1)
        #expect(
            model.state
                == .failed(
                    message: "Some GitHub search results may be incomplete or unavailable.", stale: false))
        await transport.failSearches()
        await model.refresh(resolve: { _ in nil })?.value
        #expect(model.items.count == 1)
        #expect(model.state == .failed(message: "GitHub returned an unreadable response.", stale: true))
    }

    @MainActor @Test func throttledRefreshKeepsSuggestionsAndResumesAfterCooldown() async throws {
        let transport = PartialSearchTransport()
        let model = TaskSourceModel(client: GitHubClient(transport: transport))
        model.updateScope(.init(binding: 1, profile: nil, projects: []))
        await model.refresh(resolve: { _ in nil })?.value
        let lastItems = model.items
        #expect(lastItems.count == 1)

        await transport.throttleSearches()
        await model.refresh(resolve: { _ in nil })?.value
        #expect(model.items == lastItems)
        #expect(model.viewer == "test")
        guard case .failed(let message, stale: true) = model.state else {
            Issue.record("Expected the previous suggestions to be marked stale")
            return
        }
        #expect(message.hasPrefix("GitHub rate limit reached. Retrying automatically after"))
        let deadline = try #require(model.githubRetryAt)
        #expect(model.refresh(resolve: { _ in nil }) == nil)
        await transport.allowSearches()
        await model.resumeAfterRateLimit(deadline, resolve: { _ in nil })
        #expect(model.githubRetryAt == nil)
        #expect(model.items == lastItems)
        #expect(
            model.state
                == .failed(message: "Some GitHub search results may be incomplete or unavailable.", stale: false))
    }

    @MainActor @Test func disablingGitHubDiscardsAnInFlightStatusRead() async throws {
        let transport = TaskSourceTestTransport()
        let model = TaskSourceModel(client: GitHubClient(transport: transport))
        let link = try #require(TaskSourceLink.parse("https://github.com/o/r/issues/1"))
        let scope = TaskSourceModel.Scope(binding: 1, profile: nil, projects: [])
        model.updateScope(scope)
        let pending = try #require(model.loadState(of: link))
        var requests = transport.started.stream.makeAsyncIterator()
        _ = await requests.next()
        model.updateScope(nil)
        #expect(model.loadState(of: link) == nil)
        model.updateScope(scope)
        let current = try #require(model.loadState(of: link))
        await current.value
        transport.release.continuation.yield(())
        await pending.value
        #expect(model.checkedState(of: link) == "open")
        #expect(await transport.methods == ["GET", "GET"])
    }

    @MainActor @Test func explicitStatusRetainsLastResultOnFailureAndChecksIdentity() async throws {
        let transport = TaskSourceResponseTransport()
        let model = TaskSourceModel(client: GitHubClient(transport: transport))
        let link = try #require(TaskSourceLink.parse("https://github.com/o/r/issues/1"))
        let tracking = try #require(TaskSourceTracking.Link(url: link.url.absoluteString, itemID: 42))
        model.updateScope(.init(binding: 1, profile: nil, projects: []))
        #expect(await transport.methods.isEmpty)
        await model.loadState(of: link, tracking: tracking)?.value
        #expect(model.checkedState(of: link, tracking: tracking) == "open")
        #expect(model.checkedState(of: link) == nil)
        await model.loadState(of: link, tracking: tracking)?.value
        #expect(model.checkedState(of: link, tracking: tracking) == "open")
        #expect(model.statusCheckFailed(for: link, tracking: tracking))
        #expect(!model.statusCheckFailed(for: link))
        await model.loadState(of: link, tracking: tracking)?.value
        #expect(model.checkedState(of: link, tracking: tracking) == "open")
        #expect(model.statusCheckFailed(for: link, tracking: tracking))
        await model.loadState(of: link, tracking: tracking)?.value
        #expect(model.checkedState(of: link, tracking: tracking) == "closed")
        #expect(!model.statusCheckFailed(for: link, tracking: tracking))
        #expect(await transport.methods == ["GET", "GET", "GET", "GET"])
    }

    @MainActor @Test func aLegacyStatusReadDoesNotBlockAnExplicitlyLinkedItem() async throws {
        let transport = TaskSourceTestTransport()
        let model = TaskSourceModel(client: GitHubClient(transport: transport))
        let link = try #require(TaskSourceLink.parse("https://github.com/o/r/issues/1"))
        let tracking = try #require(TaskSourceTracking.Link(url: link.url.absoluteString, itemID: 42))
        model.updateScope(.init(binding: 1, profile: nil, projects: []))
        let legacy = try #require(model.loadState(of: link))
        var requests = transport.started.stream.makeAsyncIterator()
        _ = await requests.next()
        let tracked = model.loadState(of: link, tracking: tracking)
        transport.release.continuation.yield(())
        await legacy.value
        await tracked?.value
        #expect(tracked != nil)
        #expect(await transport.methods == ["GET", "GET"])
    }

    private func makeTask(id: String) -> KanbanTaskSummary {
        KanbanTaskSummary(
            id: id, title: id, status: "todo", detail: nil, priority: nil, assignee: nil, completedAt: nil,
            projectID: nil, createdAt: nil)
    }

    private func makeItem(
        number: Int, repository: String = "o/r", reason: TaskSourceReason = .assigned, updated: TimeInterval = 0,
        body: String = ""
    ) -> TaskSourceItem {
        TaskSourceItem(
            kind: .github, repository: repository, number: number, isPullRequest: false, title: "Item \(number)",
            body: body, url: URL(string: "https://github.com/\(repository)/issues/\(number)")!,
            updatedAt: Date(timeIntervalSince1970: updated), reason: reason, labels: [])
    }

    @Test func unavailableSourcePlanKeepsOriginalDestination() {
        let intent = WorkspaceActivitySidebar.SourcePlanIntent(
            item: makeItem(number: 1), projectID: "original", assignee: "worker")
        #expect(intent.unavailableReason(projects: [], bots: ["worker"]) == "The original project is unavailable.")
        #expect(intent.unavailableReason(projects: ["original"], bots: []) == "The original Bot is unavailable.")
        #expect(intent.unavailableReason(projects: ["original"], bots: ["worker"]) == nil)
        #expect(intent.projectID == "original" && intent.assignee == "worker")
    }
}

private actor PaginatedTaskSearchTransport: GitHubIssueTransport {
    var total: Int
    private var inFlight = 0
    private(set) var peak = 0
    init(total: Int = 101) { self.total = total }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        inFlight += 1
        peak = max(peak, inFlight)
        defer { inFlight -= 1 }
        try await Task.sleep(for: .milliseconds(4))
        let url = try #require(request.url)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let payload: [String: Any]
        if url.path == "/user" {
            payload = ["login": "test"]
        } else if query.first(where: { $0.name == "q" })?.value?.contains("assignee:test") == true {
            let page = query.first(where: { $0.name == "page" })?.value.flatMap(Int.init) ?? 1
            let items = ((page - 1) * 100 + 1...min(page * 100, total)).map { number -> [String: Any] in
                [
                    "id": number, "number": number, "title": "Work",
                    "html_url": "https://github.com/o/r/issues/\(number)",
                ]
            }
            payload = ["items": items, "total_count": total, "incomplete_results": false]
        } else {
            payload = ["items": [], "total_count": 0, "incomplete_results": false]
        }
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (try JSONSerialization.data(withJSONObject: payload), response)
    }
}

private actor PartialSearchTransport: GitHubIssueTransport {
    private var failing = false
    private var throttled = false
    func failSearches() { failing = true }
    func throttleSearches() { throttled = true }
    func allowSearches() { throttled = false }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = try #require(request.url)
        let body: String
        let status: Int
        if url.path != "/user" && throttled {
            body = #"{"message":"You have exceeded a secondary rate limit."}"#
            status = 403
        } else {
            status = 200
            body = bodyForSuccessfulResponse(path: url.path)
        }
        let headers = status == 403 ? ["Retry-After": "0.5"] : nil
        let response = try #require(
            HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
        return (Data(body.utf8), response)
    }

    private func bodyForSuccessfulResponse(path: String) -> String {
        if path == "/user" { return #"{"login":"test"}"# }
        if failing { return "{}" }
        return #"{"items":[{"id":42,"number":1,"title":"Work","#
            + #""html_url":"https://github.com/o/r/issues/1"}],"incomplete_results":true}"#
    }
}

private actor TaskSearchTransport: GitHubIssueTransport {
    let payload: String

    init(payload: String) { self.payload = payload }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = try #require(request.url)
        let body = url.path == "/user" ? "{\"login\":\"test\"}" : payload
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (Data(body.utf8), response)
    }
}

private actor TaskSourceResponseTransport: GitHubIssueTransport {
    private(set) var methods: [String] = []

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = try #require(request.url)
        methods.append(request.httpMethod ?? "")
        let index = methods.count
        let status = index == 2 ? 403 : 200
        let id = index == 3 ? 99 : 42
        let state = index == 1 ? "open" : "closed"
        let json = "{\"id\":\(id),\"state\":\"\(state)\",\"html_url\":\"https://github.com/o/r/issues/1\"}"
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        return (Data(json.utf8), response)
    }
}

private actor TaskSourceTestTransport: GitHubIssueTransport {
    nonisolated let started = AsyncStream<Void>.makeStream()
    nonisolated let release = AsyncStream<Void>.makeStream()
    private(set) var methods: [String] = []

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = try #require(request.url)
        methods.append(request.httpMethod ?? "")
        let isFirst = methods.count == 1
        if isFirst {
            started.continuation.yield(())
            var replies = release.stream.makeAsyncIterator()
            _ = await replies.next()
        }
        let json = isFirst ? #"{"state":"closed"}"# : #"{"state":"open"}"#
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (Data(json.utf8), response)
    }
}
