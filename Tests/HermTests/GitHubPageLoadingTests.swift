import Combine
import Foundation
import Testing

@testable import Herm

private actor GitHubPageTransport: GitHubIssueTransport {
    private var responses: [String: Data]
    private var paths: [String] = []
    private var activeSearches = 0
    private var holdResponses: Bool
    private var replies: [CheckedContinuation<Void, Never>] = []
    private(set) var peakSearches = 0

    init(responses: [String: Any], holdResponses: Bool = false) throws {
        self.responses = try responses.mapValues { try JSONSerialization.data(withJSONObject: $0) }
        self.holdResponses = holdResponses
    }

    func releaseResponse() {
        if !replies.isEmpty { replies.removeFirst().resume() }
    }

    func releaseAllResponses() {
        holdResponses = false
        while !replies.isEmpty { releaseResponse() }
    }

    func count(_ path: String) -> Int { paths.filter { $0 == path }.count }

    func setResponse(_ value: Data?, for path: String) {
        responses[path] = value
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url!
        let path = url.path
        paths.append(path)
        let isSearch = path == "/search/issues"
        if isSearch {
            activeSearches += 1
            peakSearches = max(peakSearches, activeSearches)
        }
        defer { if isSearch { activeSearches -= 1 } }
        if holdResponses {
            await withCheckedContinuation { replies.append($0) }
        } else {
            try await Task.sleep(for: .milliseconds(30))
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value
        let key = query.map { "\(path)?\($0)" } ?? path
        let page = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "page" }?
            .value
        let data = page.flatMap { responses["\(key)?page=\($0)"] }
        guard let data = data ?? responses[key] else { throw GitHubCodeHostError.unavailable }
        return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

struct GitHubPageLoadingTests {
    @Test(arguments: [true, false])
    func suggestionPaginationContinuesAtTheWaitingPage(advertisesExhaustion: Bool) async throws {
        let transport = SuggestionBudgetTransport(advertisesExhaustion: advertisesExhaustion)
        let client = GitHubClient(transport: transport, cacheSuggestions: true, tokenReader: { "fixture" })
        let result = try await client.pages(
            "/search/issues", key: "items", search: true, serial: true,
            waitForSearchBudgetUntil: .now.addingTimeInterval(10))
        #expect(result.rows.count == 101)
        #expect(!result.coverage.partial)
        #expect(await transport.requestedPages == (advertisesExhaustion ? [1, 2] : [1, 2, 2]))
    }

    @Test func exhaustedSearchBudgetKeepsTheSuccessfulPageWithoutSendingAnotherRequest() async throws {
        let transport = SuggestionBudgetTransport(advertisesExhaustion: true, cooldown: 120)
        let client = GitHubClient(transport: transport, cacheSuggestions: true, tokenReader: { "fixture" })
        let result = try await client.pages(
            "/search/issues", key: "items", search: true, serial: true,
            waitForSearchBudgetUntil: .now.addingTimeInterval(10))
        #expect(result.rows.count == 100)
        #expect(result.coverage.partial)
        #expect(await transport.requestedPages == [1])
        guard case .rateLimited? = result.readError else {
            Issue.record("Expected the search reset to be reported with the partial page")
            return
        }
    }

    @Test func suggestionCacheReusesFreshPagesAndRevalidatesManualRefreshesWithoutSharingAccounts() async throws {
        let transport = SuggestionCacheTransport()
        let client = GitHubClient(
            transport: transport, cacheSuggestions: true, tokenReader: { await transport.account })
        let query = ["q": "is:open"]
        let initial = try await client.pages("/search/issues", query: query, key: "items", search: true)
        let cached = try await client.pages(
            "/search/issues", query: query, key: "items", search: true, allowCachedSearch: true)
        #expect(await transport.validators.count == 1)
        #expect(cached.rows.first?["id"] as? Int == initial.rows.first?["id"] as? Int)

        let revalidated = try await client.pages("/search/issues", query: query, key: "items", search: true)
        #expect(await transport.validators == [nil, "\"fixture-page\""])
        #expect(revalidated.rows.first?["id"] as? Int == 1)

        await transport.changeAccount()
        let switched = try await client.pages(
            "/search/issues", query: query, key: "items", search: true, allowCachedSearch: true)
        #expect(await transport.validators == [nil, "\"fixture-page\"", nil])
        #expect(switched.rows.first?["id"] as? Int == 2)
    }

    @Test func suggestionCacheHonorsNoStore() async throws {
        let transport = SuggestionCacheTransport(cacheControl: "no-store")
        let client = GitHubClient(
            transport: transport, cacheSuggestions: true, tokenReader: { await transport.account })
        for _ in 0..<2 {
            _ = try await client.pages("/search/issues", key: "items", search: true, allowCachedSearch: true)
        }
        #expect(await transport.validators == [nil, nil])
    }

    @Test func suggestionCacheEvictsPageWhenGitHubAddsNoStoreOnRevalidation() async throws {
        let transport = SuggestionCacheTransport(revalidationCacheControl: "no-store")
        let client = GitHubClient(
            transport: transport, cacheSuggestions: true, tokenReader: { await transport.account })
        _ = try await client.pages("/search/issues", key: "items", search: true)
        _ = try await client.pages("/search/issues", key: "items", search: true)
        _ = try await client.pages("/search/issues", key: "items", search: true, allowCachedSearch: true)
        #expect(await transport.validators == [nil, "\"fixture-page\"", nil])
    }

    @Test func headerlessSecondaryLimitUsesABackoffInsteadOfReportingForbidden() async throws {
        let transport = GitHubSearchLimitTransport(
            message: "You have exceeded a secondary rate limit.", headers: ["X-RateLimit-Remaining": "25"])
        let client = GitHubClient(transport: transport)
        let start = Date.now
        do {
            _ = try await client.request("/search/issues")
            Issue.record("Expected a secondary rate limit")
        } catch GitHubRequestError.rateLimited(let date) {
            let retry = try #require(date)
            #expect(retry >= start.addingTimeInterval(60))
            #expect(await client.viewerLogin() == .failure(.rateLimited(retry)))
        }
    }

    @Test func primarySearchLimitDoesNotBlockViewerAndRealDenialsStayForbidden() async throws {
        let transport = GitHubSearchLimitTransport(
            message: "API rate limit exceeded", headers: ["X-RateLimit-Remaining": "0"])
        let client = GitHubClient(transport: transport)
        do {
            _ = try await client.request("/search/issues")
            Issue.record("Expected a primary search rate limit")
        } catch GitHubRequestError.rateLimited {
            #expect(await client.viewerLogin() == .success("ada"))
        }

        let denied = GitHubClient(
            transport: GitHubSearchLimitTransport(message: "Resource not accessible", headers: [:]))
        await #expect(throws: GitHubRequestError.forbidden) { _ = try await denied.request("/search/issues") }
    }

    @Test func mergedLookbackUsesInclusiveFourteenDayBoundary() async throws {
        let now = try Date("2026-03-01T00:00:00Z", strategy: .iso8601)
        let transport = try GitHubPageTransport(responses: [
            "/search/issues?is:pr is:open author:ada": ["items": []],
            "/search/issues?is:pr is:open review-requested:ada": ["items": []],
            "/search/issues?is:pr is:merged involves:ada merged:>=2026-02-15": ["items": []],
        ])
        let api = PullRequestCenterAPI(transport: transport, now: { now })
        let page = try await api.workPage(viewer: "ada", localPaths: [:])
        #expect(!page.coverage.partial)
        #expect(api.mergedLookbackDate == "2026-02-15")
    }

    @MainActor @Test(arguments: [true, false])
    func repositoryPullRequestCoverageSurvivesLaterPageFailure(scoped: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("herm-pr-pages-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for arguments in [["init", "-q"], ["remote", "add", "origin", "https://github.com/owner/repo.git"]] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", root.path] + arguments
            try process.run()
            process.waitUntilExit()
            try #require(process.terminationStatus == 0)
        }
        let pulls = "/repos/owner/repo/pulls"
        let since = Date.now.addingTimeInterval(-14 * 86_400).formatted(.iso8601.year().month().day())
        let firstPage = (1...100).map { number in
            var row = searchRow
            row["number"] = number
            return row
        }
        let transport = try GitHubPageTransport(responses: [
            "/user": ["login": "ada"],
            "\(pulls)?page=1": firstPage,
            "/search/issues?is:pr is:merged repo:owner/repo merged:>=\(since)": ["items": []],
        ])
        let center = PullRequestCenterModel(api: PullRequestCenterAPI(transport: transport))
        func refresh() async {
            if scoped {
                await center.refreshScoped(repositoryPath: root.path)
            } else {
                let project = ProjectSummary(
                    id: "fixture", name: root.path, repoCount: 1, sessionCount: 0, sessionIDs: [], preview: nil,
                    isActive: true)
                await center.refresh(projects: [project])
            }
        }
        await refresh()

        #expect(await transport.count(pulls) == 2)
        #expect(center.hasLoaded)
        #expect(center.failedRepositories.isEmpty)
        #expect(center.visible.map(\.number).sorted() == Array(1...100))
        #expect(center.coverage != nil)
        let diagnostic = "GitHub account search failed. Showing attached repositories."
        let warning = "Open pull request list is incomplete."
        #expect(center.listWarning == (scoped ? warning : "\(warning) \(diagnostic)"))
        #expect(center.hasPartialRepositoryCoverage)
        let selected = try #require(center.visible.first { $0.number == 99 })
        center.selectedID = selected.id
        await center.loadSelectedDetail()
        let detailFailure =
            "Some pull request sections could not be refreshed. Showing available data; refresh this pull request to retry."
        #expect(center.listWarning == "\(warning) \(detailFailure)")
        #expect(center.selectedID == selected.id)
        #expect(center.visible.count == 100)

        if scoped {
            await transport.setResponse(nil, for: "\(pulls)?page=1")
            await refresh()
            await center.refreshSelectedDetail()
            let stale = "Showing last loaded pull requests for owner/repo. Refresh to retry."
            #expect(center.listWarning == "\(warning) \(stale) \(detailFailure)")
            await transport.setResponse(try JSONSerialization.data(withJSONObject: firstPage), for: "\(pulls)?page=1")
        }

        var last = searchRow
        last["number"] = 101
        await transport.setResponse(try JSONSerialization.data(withJSONObject: [last]), for: "\(pulls)?page=2")
        await refresh()

        #expect(await transport.count(pulls) == (scoped ? 5 : 4))
        #expect(center.visible.map(\.number).sorted() == Array(1...101))
        #expect(center.coverage == nil)
        #expect(!center.hasPartialRepositoryCoverage)
        #expect(center.selectedID == selected.id)
        #expect(center.listWarning == (scoped ? nil : diagnostic))

        await transport.setResponse(nil, for: "\(pulls)?page=1")
        await refresh()
        #expect(await transport.count(pulls) == (scoped ? 6 : 5))
        #expect(center.visible.map(\.number).sorted() == Array(1...101))
        #expect(center.failedRepositories == ["owner/repo"])
        #expect(center.coverage == nil)
        let failure = "GitHub could not load pull requests. Check your GitHub sign-in or try again."
        let stale = "Showing last loaded pull requests for owner/repo. Refresh to retry."
        #expect(center.listWarning == (scoped ? stale : failure))
    }

    @MainActor @Test(arguments: [true, false])
    func sessionRepositoryIncludesMergedHistoryWithoutHidingOpenPRs(historyAvailable: Bool) async throws {
        let now = try Date("2026-03-01T00:00:00Z", strategy: .iso8601)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("herm-scoped-pr-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for arguments in [["init", "-q"], ["remote", "add", "origin", "https://github.com/owner/repo.git"]] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", root.path] + arguments
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
        }
        var merged = searchRow
        merged["number"] = 20
        merged["state"] = "closed"
        merged["user"] = ["login": "another-contributor"]
        merged["pull_request"] = ["merged_at": "2026-02-15T00:00:00Z"]
        let since = "2026-02-15"
        var responses: [String: Any] = [
            "/user": ["login": "ada"],
            "/repos/owner/repo/pulls": [searchRow],
        ]
        if historyAvailable {
            responses["/search/issues?is:pr is:merged repo:owner/repo merged:>=\(since)"] = ["items": [merged]]
        }
        let transport = try GitHubPageTransport(responses: responses)
        let center = PullRequestCenterModel(api: PullRequestCenterAPI(transport: transport, now: { now }))
        await center.refreshScoped(repositoryPath: root.path)

        #expect(center.hasLoaded)
        #expect(!center.isRefreshing)
        #expect(center.visible.map(\.number) == [19])
        center.filter = .merged
        #expect(center.visible.map(\.number) == (historyAvailable ? [20] : []))
        #expect(center.visible.allSatisfy { $0.localPath == root.path && $0.repository.id == "owner/repo" })
        #expect((center.errorMessage == nil) == historyAvailable)
        #expect(await transport.count("/search/issues") == 1)
    }

    private var searchRow: [String: Any] {
        [
            "number": 19, "title": "Improve loading", "state": "open", "body": "Summary",
            "repository": ["full_name": "owner/repo"], "user": ["login": "ada"],
            "updated_at": "2026-10-01T00:00:00Z",
        ]
    }

    private func pullRequestTransport() throws -> GitHubPageTransport {
        var other = searchRow
        other["number"] = 20
        return try GitHubPageTransport(responses: [
            "/user": ["login": "ada"],
            "/search/issues?is:pr is:open author:ada": ["items": [searchRow, other]],
            "/search/issues?is:pr is:open review-requested:ada": ["items": [searchRow]],
            "/repos/owner/repo/pulls/19": [
                "number": 19, "title": "Improve loading", "user": ["login": "ada"],
                "head": ["ref": "feature", "sha": "abc"], "base": ["ref": "main", "sha": "base"],
                "changed_files": 1, "requested_reviewers": [["login": "ada"]],
            ],
            "/repos/owner/repo/commits/abc/check-runs": [
                "check_runs": [
                    ["id": 1, "name": "Tests", "status": "completed", "conclusion": "failure"]
                ]
            ],
            "/repos/owner/repo/pulls/19/reviews": [["id": 2, "state": "APPROVED", "user": ["login": "bob"]]],
            "/repos/owner/repo/pulls/19/files": [["filename": "README.md", "status": "modified"]],
            "/repos/owner/repo/issues/19/comments": [],
            "/repos/owner/repo/pulls/19/commits": [],
            "/repos/owner/repo/issues/19/events": [],
        ])
    }

    @MainActor @Test func repositoryNavigationReusesNativeBrowsersWithFreshScope() async throws {
        let repository = try #require(GitHubReferenceParser.repository("owner/repo"))
        var row = searchRow
        row["user"] = ["login": "another-contributor"]
        row["repository_url"] = "https://api.github.com/repos/owner/repo"
        row["html_url"] = "https://github.com/owner/repo/issues/19"
        let transport = try GitHubPageTransport(responses: [
            "/user": ["login": "ada"],
            "/user/repos": [],
            "/repos/owner/repo": ["fork": false],
            "/search/issues?is:issue is:open repo:owner/repo": ["items": [row]],
            "/search/issues?is:pr is:open repo:owner/repo": ["items": [row]],
        ])
        let issues = IssueCenterModel(api: GitHubIssueCenterAPI(transport: transport))
        issues.query = "previous search"
        issues.filter = .assigned
        issues.repositoryScope = "another/repository"
        issues.browsing = GitHubBrowseOptions(repository: "another/repository", state: .closed, label: "bug")
        issues.browse(repository: repository)
        #expect(!issues.hasLoaded && issues.records.isEmpty && issues.selected == nil)
        #expect(issues.query.isEmpty && issues.filter == .all && issues.repositoryScope == nil)
        #expect(issues.browsing == GitHubBrowseOptions(repository: repository.id))
        await issues.refresh(projects: [])
        #expect(issues.hasLoaded && issues.errorMessage == nil)
        #expect(issues.visible.count == 1 && issues.visible.first?.repository.id == repository.id)
        issues.browse(repository: repository)
        #expect(!issues.hasLoaded && issues.records.isEmpty && issues.selected == nil)

        let pulls = PullRequestCenterModel(api: PullRequestCenterAPI(transport: transport))
        pulls.query = "previous search"
        pulls.filter = .reviewing
        pulls.browsing = GitHubBrowseOptions(repository: "another/repository", state: .closed, assignee: "someone")
        pulls.commentDrafts["saved"] = "Keep this draft"
        pulls.browse(repository: repository)
        #expect(!pulls.hasLoaded && pulls.records.isEmpty && pulls.selected == nil)
        #expect(pulls.query.isEmpty && pulls.filter == .all)
        #expect(pulls.browsing == GitHubBrowseOptions(repository: repository.id))
        await pulls.refresh(projects: [])
        #expect(pulls.hasLoaded && pulls.errorMessage == nil)
        #expect(pulls.visible.count == 1 && pulls.visible.first?.repository.id == repository.id)
        #expect(pulls.commentDrafts["saved"] == "Keep this draft")
        pulls.browse(repository: repository)
        #expect(!pulls.hasLoaded && pulls.records.isEmpty && pulls.selected == nil)
        #expect(await transport.count("/search/issues") == 2)

        let unavailable = try #require(GitHubReferenceParser.repository("team/unavailable"))
        issues.browse(repository: unavailable)
        await issues.refresh(projects: [])
        #expect(issues.records.isEmpty && issues.selected == nil && issues.errorMessage != nil)
        #expect(issues.browsing.repository == unavailable.id)
        pulls.browse(repository: unavailable)
        await pulls.refresh(projects: [])
        #expect(pulls.records.isEmpty && pulls.selected == nil && pulls.errorMessage != nil)
        #expect(pulls.browsing.repository == unavailable.id)
        #expect(pulls.commentDrafts["saved"] == "Keep this draft")
    }

    // Constructing the API without an actor hop guards against protocol-wide UI isolation.
    @Test func pullRequestReadTransportDoesNotRequireTheUIActor() async throws {
        let api = PullRequestCenterAPI(transport: try pullRequestTransport())
        #expect(await api.viewer() == "ada")
    }

    @MainActor @Test func pullRequestListFinishesWithoutFetchingEveryDetail() async throws {
        let transport = try pullRequestTransport()
        let center = PullRequestCenterModel(api: PullRequestCenterAPI(transport: transport))
        await center.refresh(projects: [])

        #expect(center.hasLoaded)
        #expect(!center.isRefreshing)
        #expect(center.records.count == 2)
        #expect(await transport.count("/repos/owner/repo/pulls/19") == 0)
        #expect(await transport.count("/repos/owner/repo/pulls/20") == 0)
        center.filter = .reviewing
        #expect(center.visible.map(\.number) == [19])
    }

    @MainActor @Test func commitEvidenceTracksVerifiedRefreshAndRetry() async throws {
        let sha = String(repeating: "a", count: 40)
        let next = String(repeating: "b", count: 40)
        let transport = try pullRequestTransport()
        func detail(_ revision: String) -> [String: Any] {
            [
                "number": 19, "title": "Improve loading", "user": ["login": "ada"],
                "head": ["ref": "feature", "sha": revision], "base": ["ref": "main", "sha": "base"],
                "changed_files": 1,
            ]
        }
        let path = "/repos/owner/repo/pulls/19"
        for revision in [sha, next] {
            await transport.setResponse(
                try JSONSerialization.data(withJSONObject: [
                    "check_runs": [
                        ["id": 1, "name": "Tests", "status": "completed", "conclusion": "success"]
                    ]
                ]), for: "/repos/owner/repo/commits/\(revision)/check-runs")
            await transport.setResponse(
                try JSONSerialization.data(withJSONObject: []), for: "/repos/owner/repo/commits/\(revision)/statuses")
        }
        await transport.setResponse(try JSONSerialization.data(withJSONObject: detail(sha)), for: path)
        let center = PullRequestCenterModel(api: PullRequestCenterAPI(transport: transport))
        await center.refresh(projects: [])
        let record = try #require(center.records.first { $0.number == 19 })
        center.selectedID = record.id
        await center.loadSelectedDetail()
        let evidence = try #require(center.commitCheckEvidence(for: record.repository))
        #expect(
            DockCommitPresentation.checkStatus(repositoryID: record.repository.id, revision: sha, evidence: evidence)
                == .passed)
        let other = try #require(GitHubReferenceParser.repository("other/repo"))
        #expect(center.commitCheckEvidence(for: other) == nil)
        #expect(center.beginDetailLoad(for: record.id))
        #expect(center.commitCheckEvidence(for: record.repository) == nil)
        center.finishDetailLoad(for: record.id)
        await transport.setResponse(nil, for: path)
        await center.refreshSelectedDetail()
        #expect(center.commitCheckEvidence(for: record.repository) == nil)
        await transport.setResponse(try JSONSerialization.data(withJSONObject: detail(next)), for: path)
        await center.refreshSelectedDetail()
        let updated = try #require(center.commitCheckEvidence(for: record.repository))
        #expect(updated.revision == next)
        #expect(
            DockCommitPresentation.checkStatus(repositoryID: record.repository.id, revision: sha, evidence: updated)
                == nil)
        center.selectedID = nil
        #expect(center.commitCheckEvidence(for: record.repository) == nil)
    }

    @MainActor @Test func visibleSummaryPublishesTheUpdatedListOnce() async throws {
        let transport = try pullRequestTransport()
        let center = PullRequestCenterModel(api: PullRequestCenterAPI(transport: transport))
        await center.refresh(projects: [])
        let record = try #require(center.records.first { $0.number == 19 })
        center.selectedID = record.id
        var updates = 0
        let observation = center.recordUpdates.dropFirst().sink { _ in updates += 1 }
        defer { observation.cancel() }
        await center.loadSummary(for: record)
        #expect(center.selected?.headBranch == "feature")
        #expect(updates == 1)
    }

    @MainActor @Test func batchedPullRequestChangesPublishOneUnreadSet() async throws {
        let transport = try pullRequestTransport()
        let center = PullRequestCenterModel(api: PullRequestCenterAPI(transport: transport))
        await center.refresh(projects: [])
        try #require(center.records.count == 2)
        center.selectedID = nil
        var changes: [Set<String>] = []
        let observation = center.$changedIDs.dropFirst().sink { changes.append($0) }
        defer { observation.cancel() }
        let ids = Set(center.records.map(\.id))
        center.details.records = Dictionary(
            uniqueKeysWithValues: center.records.map { record in
                var fresh = record
                fresh.updatedAt = .distantFuture
                fresh.refreshedAt = .distantFuture
                return (fresh.id, fresh)
            })
        #expect(changes == [ids])
        let first = try #require(center.records.first)
        center.selectedID = first.id
        center.selectedID = first.id
        #expect(center.selected?.id == first.id)
        #expect(changes == [ids, ids.subtracting([first.id])])
    }

    @MainActor @Test func visibleRowAndSelectionShareMetadataAndRefreshInvalidatesIt() async throws {
        let transport = try pullRequestTransport()
        let center = PullRequestCenterModel(api: PullRequestCenterAPI(transport: transport))
        await center.refresh(projects: [])
        let record = try #require(center.records.first { $0.number == 19 })
        center.selectedID = record.id

        async let row = center.loadSummary(for: record)
        async let selection: Void = center.loadSelectedDetail()
        _ = await (row, selection)
        await center.loadSummary(for: record)

        #expect(await transport.count("/repos/owner/repo/pulls/19") == 2)
        #expect(await transport.count("/repos/owner/repo/commits/abc/check-runs") == 1)
        #expect(await transport.count("/repos/owner/repo/pulls/19/reviews") == 1)
        #expect(await transport.count("/repos/owner/repo/pulls/20") == 0)
        #expect(center.selected?.headBranch == "feature")
        #expect(center.selected?.readinessLabel == "Checks failed")
        #expect(center.filesByID[record.id]?.count == 1)
        #expect(center.commitCheckEvidence(for: record.repository) == nil)  // "abc" is not a full revision.

        await center.refreshSelectedDetail()
        #expect(await transport.count("/repos/owner/repo/pulls/19") == 4)
        await center.refresh(projects: [])
        await center.loadSummary(for: record)
        #expect(await transport.count("/repos/owner/repo/pulls/19") == 5)
    }

    @MainActor @Test func issueSearchesOverlapAndRefreshUpdatesCachedDetail() async throws {
        var assigned = searchRow
        assigned["assignees"] = [["login": "ada"]]
        let transport = try GitHubPageTransport(responses: [
            "/user": ["login": "ada"],
            "/user/repos": [],
            "/repos/owner/repo": ["fork": false],
            "/search/issues?is:issue is:open author:ada": ["items": [assigned]],
            "/search/issues?is:issue is:open assignee:ada": ["items": [assigned]],
            "/search/issues?is:issue is:open user:ada": ["items": [assigned]],
            "/repos/owner/repo/issues/19": assigned,
        ])
        let center = IssueCenterModel(api: GitHubIssueCenterAPI(transport: transport))
        async let first: Void = center.refresh(projects: [])
        async let duplicate: Void = center.refresh(projects: [])
        _ = await (first, duplicate)

        #expect(await transport.count("/user") == 1)
        #expect(await transport.peakSearches == 3)
        #expect(center.records.count == 1)
        center.filter = .assigned
        #expect(center.visible.map(\.number) == [19])
        await center.loadSelectedDetail()
        await center.loadSelectedDetail()
        #expect(await transport.count("/repos/owner/repo/issues/19") == 1)
        await center.refresh(projects: [])
        #expect(center.detailByID.count == 1)  // Retain stale content until replacement succeeds.
        await center.loadSelectedDetail()
        #expect(await transport.count("/repos/owner/repo/issues/19") == 2)
    }

    @MainActor @Test func cancelledIssueReadCannotClearTheNewReadsLoadingState() async throws {
        let path = "/repos/owner/repo/issues/19"
        let transport = try GitHubPageTransport(
            responses: [
                path: ["number": 19, "title": "Full issue", "state": "open", "repository": ["full_name": "owner/repo"]]
            ], holdResponses: true)
        let repository = try #require(GitHubReferenceParser.repository("owner/repo"))
        let issue = GitHubIssueRecord(
            repository: repository, localPath: "", number: 19, title: "Summary", body: "",
            state: "open", author: "fixture", assignee: nil, updatedAt: nil, webURL: nil)
        let center = IssueCenterModel(api: GitHubIssueCenterAPI(transport: transport))
        center.records = [issue]
        center.selectedIssueID = issue.id

        func waitForRequests(_ count: Int) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while await transport.count(path) < count, .now < deadline {
                try await Task.sleep(for: .milliseconds(1))
            }
            try #require(await transport.count(path) == count)
        }
        defer { Task { await transport.releaseAllResponses() } }
        let old = Task { await center.loadSelectedDetail() }
        try await waitForRequests(1)
        old.cancel()
        let current = Task { await center.loadSelectedDetail() }
        try await waitForRequests(2)
        await transport.releaseResponse()
        await old.value
        #expect(center.loadingDetailID == issue.id)
        await transport.releaseResponse()
        await current.value
        #expect(center.loadingDetailID == nil)
        #expect(center.detailByID[issue.id]?.title == "Full issue")
    }

    @MainActor @Test func coveringDiscussionDoesNotStrandItsInFlightLoad() async throws {
        let comments = "/repos/owner/repo/issues/19/comments"
        let timeline = "/repos/owner/repo/issues/19/timeline"
        let transport = try GitHubPageTransport(responses: [
            comments: [["id": 1, "body": "Discussion"]],
            timeline: [],
        ])
        let repository = try #require(GitHubReferenceParser.repository("owner/repo"))
        let reference = GitHubItemReference(repository: repository, number: 19, kind: .issue)
        let model = GitHubConversationModel(
            reference: reference, client: GitHubClient(transport: transport, tokenReader: { nil }))
        let visible = Task { await model.loadIfNeeded() }
        for _ in 0..<100 {
            if model.loading { break }
            await Task.yield()
        }
        try #require(model.loading)
        visible.cancel()
        await model.loadIfNeeded()
        await visible.value
        #expect(model.loaded)
        #expect(model.items.map(\.body) == ["Discussion"])
        #expect(await transport.count(comments) == 1)
        #expect(await transport.count(timeline) == 1)
    }

    @MainActor @Test func emptyPullRequestResultIsLoadedAndConcurrentRefreshesAreShared() async throws {
        let transport = try GitHubPageTransport(responses: [
            "/user": ["login": "ada"],
            "/search/issues?is:pr is:open author:ada": ["items": []],
            "/search/issues?is:pr is:open review-requested:ada": ["items": []],
        ])
        let center = PullRequestCenterModel(api: PullRequestCenterAPI(transport: transport))
        async let first: Void = center.refresh(projects: [])
        async let duplicate: Void = center.refresh(projects: [])
        _ = await (first, duplicate)
        #expect(await transport.count("/user") == 1)
        #expect(center.hasLoaded)
        #expect(center.records.isEmpty)
        #expect(!center.isRefreshing)
        #expect(center.errorMessage == nil)
    }
}

private actor SuggestionBudgetTransport: GitHubIssueTransport {
    let advertisesExhaustion: Bool
    let cooldown: TimeInterval
    private var reset: Date?
    private(set) var requestedPages: [Int] = []

    init(advertisesExhaustion: Bool, cooldown: TimeInterval = 0.25) {
        self.advertisesExhaustion = advertisesExhaustion
        self.cooldown = cooldown
    }

    func data(for request: URLRequest) throws -> (Data, URLResponse) {
        let url = try #require(request.url)
        let pageValue = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name == "page" }?.value
        let page = try #require(pageValue.flatMap(Int.init))
        requestedPages.append(page)
        let headers: [String: String]
        let status: Int
        let payload: [String: Any]
        if page == 1 {
            let deadline = Date.now.addingTimeInterval(cooldown)
            reset = deadline
            headers =
                advertisesExhaustion
                ? ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": String(deadline.timeIntervalSince1970)] : [:]
            status = 200
            payload = ["items": (1...100).map { ["id": $0] }, "total_count": 101]
        } else if let reset, advertisesExhaustion ? Date.now < reset : requestedPages.count == 2 {
            headers = [
                "X-RateLimit-Remaining": "0", "X-RateLimit-Reset": String(reset.timeIntervalSince1970),
                "Retry-After": "0.05",
            ]
            status = 429
            payload = ["message": "API rate limit exceeded"]
        } else {
            headers = [:]
            status = 200
            payload = ["items": [["id": 101]], "total_count": 101]
        }
        let response = try #require(
            HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
        return (try JSONSerialization.data(withJSONObject: payload), response)
    }
}

private actor SuggestionCacheTransport: GitHubIssueTransport {
    private(set) var account = "first-fixture"
    private(set) var validators: [String?] = []
    let cacheControl: String
    let revalidationCacheControl: String?

    init(cacheControl: String = "private, max-age=60", revalidationCacheControl: String? = nil) {
        self.cacheControl = cacheControl
        self.revalidationCacheControl = revalidationCacheControl
    }

    func changeAccount() { account = "second-fixture" }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = try #require(request.url)
        let validator = request.value(forHTTPHeaderField: "If-None-Match")
        validators.append(validator)
        let headers = [
            "ETag": "\"fixture-page\"",
            "Cache-Control": validator == nil ? cacheControl : revalidationCacheControl ?? cacheControl,
        ]
        let response = try #require(
            HTTPURLResponse(url: url, statusCode: validator == nil ? 200 : 304, httpVersion: nil, headerFields: headers)
        )
        let id = account == "first-fixture" ? 1 : 2
        return (validator == nil ? Data("{\"items\":[{\"id\":\(id)}],\"total_count\":1}".utf8) : Data(), response)
    }
}

private struct GitHubSearchLimitTransport: GitHubIssueTransport {
    let message: String
    let headers: [String: String]

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = try #require(request.url)
        let isSearch = url.path == "/search/issues"
        let payload = isSearch ? ["message": message] : ["login": "ada"]
        let response = try #require(
            HTTPURLResponse(url: url, statusCode: isSearch ? 403 : 200, httpVersion: nil, headerFields: headers))
        return (try JSONSerialization.data(withJSONObject: payload), response)
    }
}

private actor GitHubLinkedPageTransport: GitHubIssueTransport {
    let lastPageCount: Int
    private var active = 0
    private(set) var peak = 0

    init(lastPageCount: Int) { self.lastPageCount = lastPageCount }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let url = request.url!
        let page =
            Int(
                URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .first { $0.name == "page" }?.value ?? "1") ?? 1
        active += 1
        peak = max(peak, active)
        defer { active -= 1 }
        try await Task.sleep(for: .milliseconds(20))
        let rows = (0..<(page == 4 ? lastPageCount : 100)).map { ["id": page * 1_000 + $0] }
        let link = "<https://api.github.com/user/repos?page=4&per_page=100>; rel=\"last\""
        return (
            try JSONSerialization.data(withJSONObject: rows),
            HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Link": link])!
        )
    }
}

extension GitHubPageLoadingTests {
    @Test(arguments: [7, 100]) func linkedPagesLoadConcurrentlyInOrder(lastPageCount: Int) async throws {
        let transport = GitHubLinkedPageTransport(lastPageCount: lastPageCount)
        let page = try await GitHubClient(transport: transport).pages("/user/repos")
        #expect(page.rows.count == 300 + lastPageCount)
        #expect(page.rows.map { $0["id"] as? Int } == page.rows.map { $0["id"] as? Int }.sorted { $0! < $1! })
        #expect(!page.coverage.partial)
        #expect(await transport.peak > 1)
    }
}
