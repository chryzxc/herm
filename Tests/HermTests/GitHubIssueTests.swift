import Foundation
import SwiftUI
import Testing

@testable import Herm

struct GitHubIssueTests {
    @Test func issueAuthorAvatarAcceptsOnlyGitHubHTTPSImages() {
        let cases: [(String?, String?)] = [
            ("https://avatars.githubusercontent.com/u/42", "https://avatars.githubusercontent.com/u/42"),
            (nil, nil), ("not a URL", nil), ("http://avatars.githubusercontent.com/u/42", nil),
            ("https://example.com/u/42", nil), ("https://user@avatars.githubusercontent.com/u/42", nil),
            ("https://user:password@avatars.githubusercontent.com/u/42", nil),
            ("https://avatars.githubusercontent.com:443/u/42", nil),
        ]
        for (avatar, expected) in cases {
            var user: [String: Any] = ["login": "ada"]
            if let avatar { user["avatar_url"] = avatar }
            let issue = GitHubIssueParser.parse([
                "number": 1, "title": "Issue", "state": "open", "user": user,
                "repository": ["full_name": "owner/repo"],
            ])
            #expect(issue?.authorAvatarURL?.absoluteString == expected)
        }
        for user: Any in [NSNull(), [String: Any]()] {
            let issue = GitHubIssueParser.parse([
                "number": 1, "title": "Issue", "state": "open", "user": user,
                "repository": ["full_name": "owner/repo"],
            ])
            #expect(issue?.authorAvatarURL == nil)
        }
    }

    @Test func parsesIssueAndPreservesSafeMarkdownSource() {
        let issue = GitHubIssueParser.parse([
            "number": 19,
            "title": "Add issue workspace",
            "body": "**Details** [docs](https://example.com/docs)",
            "state": "open",
            "state_reason": "reopened",
            "type": ["name": "Bug"],
            "labels": ["plain", "plain", ["name": "bug", "color": "ff0000"]] as [Any],
            "html_url": "https://github.com/owner/repo/issues/19",
            "updated_at": "2026-09-20T12:00:00Z",
            "user": ["login": "ada"],
            "repository": ["full_name": "owner/repo"],
            "assignee": ["login": "ada"],
        ])
        #expect(issue?.id == "github:owner/repo#19")
        #expect(issue?.body.contains("**Details**") == true)
        #expect(issue?.webURL?.absoluteString.hasSuffix("/issues/19") == true)
        #expect(issue?.assignee == "ada")
        #expect(issue?.typeName == "Bug")
        #expect(issue?.stateReason == "reopened")
        #expect(issue?.labelRecords.map(\.name) == ["plain", "bug"])
    }

    @MainActor @Test func issueFiltersAreGitHubAuthoritativeAndSearchable() {
        let repository = GitHubRepositoryReference(
            owner: "owner", name: "repo", webURL: URL(string: "https://github.com/owner/repo")!)
        let authored = GitHubIssueRecord(
            repository: repository, localPath: "/repo", number: 1, title: "Authored bug", body: "", state: "open",
            author: "ada", assignee: "bob", updatedAt: nil, webURL: nil)
        let assigned = GitHubIssueRecord(
            repository: repository, localPath: "/repo", number: 2, title: "Assigned task", body: "", state: "open",
            author: "bob", assignee: "ada", assignees: ["ada"], updatedAt: nil, webURL: nil)
        let model = IssueCenterModel()
        model.records = [authored, assigned]
        model.viewerLogin = "ada"
        model.filter = .authored
        #expect(model.visible.map(\.number) == [1])
        #expect(model.visibleGroups.first?.issues.map(\.number) == [1])
        #expect(model.count(for: .assigned) == 1)
        model.filter = .assigned
        #expect(model.visible.map(\.number) == [2])
        #expect(model.visibleGroups.first?.issues.map(\.number) == [2])
        model.filter = .all
        model.query = "assigned"
        #expect(model.visible.map(\.number) == [2])
        #expect(model.count(for: .authored) == 0)
        model.query = ""
        model.repositoryScope = "owner/repo"
        #expect(model.visible.count == 2)
        model.viewerLogin = "bob"
        #expect(model.count(for: .authored) == 1)
        model.records = [authored]
        #expect(model.count(for: .authored) == 0)
        #expect(model.visibleGroups.first?.issues.map(\.number) == [1])
    }

    private func catalog(_ numbers: Range<Int>, body: String = "") -> [GitHubIssueRecord] {
        let repo = GitHubRepositoryReference(
            owner: "owner", name: "repo", webURL: URL(string: "https://github.com/owner/repo")!)
        return numbers.map { number in
            GitHubIssueRecord(
                repository: repo, localPath: "", number: number, title: "Issue (\(number))", body: body, state: "open",
                author: "ada", assignee: nil, updatedAt: nil, webURL: nil)
        }
    }

    @MainActor @Test func latestSearchWinsAcrossCatalogReplacement() async {
        let model = IssueCenterModel()
        model.records = catalog(0..<100)
        model.viewerLogin = "ada"
        model.query = "(10)"
        let obsolete = model.searchTask
        model.query = "(42)"
        model.records = catalog(100..<200)
        model.query = "(142)"
        await model.searchTask?.value
        await obsolete?.value
        #expect(model.visibleGroups.flatMap(\.issues).map(\.number) == [142])
        #expect(model.count(for: .authored) == 1)
        #expect(model.selected?.number == 142)
        model.query = ""
        #expect(model.visible.count == 100)
    }

    @MainActor @Test func issueDetailBudgetProtectsSelectionAndUnsentDrafts() {
        let model = IssueCenterModel()
        let issues = catalog(1..<97, body: String(repeating: "x", count: 96 * 1_024))
        model.selectedIssueID = issues[0].id
        model.conversation(for: issues[1]).draft = "unsent"
        for row in issues { model.applyIssueState(row) }
        #expect(model.detailByID.count <= 32)
        #expect(model.detailByID.values.reduce(0) { $0 + $1.body.utf8.count } <= 2 * 1_024 * 1_024)
        #expect(model.detailByID[issues[0].id] != nil)
        #expect(model.detailByID[issues[1].id] != nil)
        #expect(model.detailByID[issues[2].id] == nil)
        #expect(model.detailByID[issues[95].id] != nil)
    }

    @MainActor @Test func issueVisibleRowsRemainNewestFirstAndResetFiltersRepairsSelection() {
        let repository = GitHubRepositoryReference(
            owner: "owner", name: "repo", webURL: URL(string: "https://github.com/owner/repo")!)
        let older = GitHubIssueRecord(
            repository: repository, localPath: "/repo", number: 1, title: "Older", body: "", state: "open",
            author: "ada", assignee: nil, updatedAt: Date(timeIntervalSince1970: 10), webURL: nil)
        let newer = GitHubIssueRecord(
            repository: repository, localPath: "/repo", number: 2, title: "Newer", body: "", state: "open",
            author: "ada", assignee: nil, updatedAt: Date(timeIntervalSince1970: 20), webURL: nil)
        let model = IssueCenterModel()
        model.records = [older, newer]
        model.selectedIssueID = older.id
        model.query = "newer"
        model.repairSelection()
        #expect(model.selectedIssueID == newer.id)
        model.filter = .assigned
        model.resetFilters()
        #expect(model.filter == .all)
        #expect(model.query.isEmpty)
        #expect(model.repositoryScope == nil)
        #expect(model.visible.map(\.number) == [2, 1])
        #expect(model.selectedIssueID == newer.id)
    }

    @Test func issueStateIconsKeepUnknownStateDistinct() {
        var issue = GitHubIssueRecord(
            repository: GitHubReferenceParser.repository("owner/repo")!, localPath: "", number: 1, title: "Fixture",
            body: "", state: "OPEN", author: "ada", assignee: nil, updatedAt: nil, webURL: nil)
        #expect(issue.presentationIcon == .record)
        #expect(issue.presentationColor == Color.dockSuccess)
        issue.state = "closed"
        #expect(issue.presentationIcon == .checkCircle)
        #expect(issue.presentationColor == Color.dockMerged)
        issue.stateReason = "not_planned"
        #expect(issue.presentationIcon == .minusCircle)
        #expect(issue.presentationColor == Color.dockSecondaryText)
        issue.state = "unavailable"
        #expect(issue.presentationIcon == .question)
        #expect(issue.presentationColor == Color.dockSecondaryText)
    }

    @Test func issueRowMetadataUsesSentenceCaseAssignmentAndOmitsMissingTime() {
        let assigned = GitHubIssueRowMetadata.make(
            repository: "owner/repo", assignees: ["ada", "bob"], updated: "2 min ago")
        #expect(assigned.values == ["owner/repo", "Assigned to ada, bob", "2 min ago"])
        let unassigned = GitHubIssueRowMetadata.make(repository: "owner/repo", assignees: [], updated: nil)
        #expect(unassigned.values == ["owner/repo", "Unassigned"])
        let viewer = GitHubIssueRowMetadata.make(
            repository: "owner/repo", assignees: ["Ada", "bob"], updated: nil, viewer: "ada")
        #expect(viewer.assignment == "Assigned to you, bob")
    }

    @MainActor @Test func parserPreservesSecondaryAssignees() {
        let issue = GitHubIssueParser.parse([
            "number": 20, "title": "Co-assigned", "state": "open",
            "repository": ["full_name": "owner/repo"],
            "user": ["login": "bob"],
            "assignees": [["login": "bob"], ["login": "ada"]],
            "assignee": ["login": "bob"],
        ])
        #expect(issue?.assignees == ["bob", "ada"])

        let model = IssueCenterModel()
        model.records = [issue!]
        model.viewerLogin = "ada"
        model.filter = .assigned
        #expect(model.visible.map(\.number) == [20])
    }

    @Test func parserRetainsLabelColorsAndAssigneeAvatarIdentity() {
        let issue = GitHubIssueParser.parse([
            "number": 22, "title": "Metadata", "state": "open",
            "repository": ["full_name": "owner/repo"],
            "labels": [["name": "bug", "color": "ff0000"], ["name": "help", "color": "invalid"]],
            "assignees": [
                ["login": "ada", "avatar_url": "https://avatars.githubusercontent.com/u/1"],
                ["login": "bob", "avatar_url": "https://example.com/u/2"],
            ],
        ])
        #expect(issue?.labels == ["bug", "help"])
        #expect(issue?.labelRecords.map(\.color) == ["ff0000", nil])
        #expect(issue?.assigneeAvatars.map(\.login) == ["ada", "bob"])
        #expect(issue?.assigneeAvatars.first?.avatarURL?.host == "avatars.githubusercontent.com")
        #expect(issue?.assigneeAvatars.last?.avatarURL == nil)
    }

    @MainActor @Test func issueCenterUsesInjectedGitHubBoundaryForViewerSearchAndDetail() async {
        let transport = IssueTestTransport(responses: [
            "/user": ["login": "ada"],
            "/search/issues": [
                "items": [
                    [
                        "number": 19, "title": "From GitHub", "body": "summary", "state": "open",
                        "repository": ["full_name": "owner/repo"],
                        "user": ["login": "ada", "avatar_url": "https://avatars.githubusercontent.com/u/1"],
                        "assignee": ["login": "ada"], "html_url": "https://github.com/owner/repo/issues/19",
                    ]
                ]
            ],
            "/repos/owner/repo/issues/19": [
                "number": 19, "title": "Detailed GitHub issue", "body": "details", "state": "open",
                "repository": ["full_name": "owner/repo"],
                "user": ["login": "ada", "avatar_url": "https://avatars.githubusercontent.com/u/2"],
                "assignee": ["login": "ada"],
            ],
        ])
        let model = IssueCenterModel(api: GitHubIssueCenterAPI(transport: transport))

        await model.refresh(projects: [])
        #expect(model.viewerLogin == "ada")
        #expect(model.records.map(\.number) == [19])
        #expect(model.records.first?.authorAvatarURL?.absoluteString == "https://avatars.githubusercontent.com/u/1")
        model.selectedIssueID = model.records.first?.id
        await model.loadSelectedDetail()
        #expect(model.detailByID[model.records[0].id]?.title == "Detailed GitHub issue")
        #expect(
            model.detailByID[model.records[0].id]?.authorAvatarURL?.absoluteString
                == "https://avatars.githubusercontent.com/u/2")
        #expect(transport.paths.contains("/user"))
        #expect(transport.paths.contains("/search/issues"))
        #expect(transport.paths.contains("/repos/owner/repo/issues/19"))
        #expect(
            Set(transport.searchQueries) == [
                "is:issue is:open author:ada",
                "is:issue is:open assignee:ada",
                "is:issue is:open user:ada",
            ])
        #expect(transport.searchQueries.contains("is:issue is:open") == false)
    }

    @MainActor @Test func issueCenterReportsInitialUnavailableInsteadOfEmptySuccess() async {
        let model = IssueCenterModel(api: GitHubIssueCenterAPI(transport: IssueTestTransport(failing: true)))
        await model.refresh(projects: [])
        #expect(model.records.isEmpty)
        #expect(model.hasLoaded == false)
        #expect(model.errorMessage?.contains("unavailable") == true)
    }

    @Test func workPageIncludesUnassignedIssuesFromLocalRepositories() async throws {
        let transport = IssueTestTransport(responses: [
            "/search/issues": [
                "items": [
                    [
                        "number": 42, "title": "Reported by someone else", "state": "open",
                        "repository": ["full_name": "owner/repo"], "user": ["login": "bob"],
                    ]
                ]
            ]
        ])
        let page = try await GitHubIssueCenterAPI(transport: transport).workPage(
            viewer: "ada", localPaths: ["owner/repo": "/repo"])
        #expect(transport.searchQueries.contains("is:issue is:open repo:owner/repo"))
        #expect(page.items.count == 1)
        #expect(page.items.first?.author == "bob")
        #expect(page.items.first?.assignee == nil)
        #expect(page.items.first?.localPath == "/repo")
    }

    @Test func workPageBatchesLocalRepositorySearchesToStayUnderSearchRateLimit() async throws {
        let transport = IssueTestTransport(responses: ["/search/issues": ["items": []]])
        let paths = Dictionary(uniqueKeysWithValues: (0..<11).map { ("owner/repo\($0)", "/repo\($0)") })
        _ = try? await GitHubIssueCenterAPI(transport: transport).workPage(viewer: "ada", localPaths: paths)
        let scoped = transport.searchQueries.filter { $0.contains("repo:") }
        #expect(scoped.count == 2)
        #expect(scoped.contains { $0.components(separatedBy: "repo:").count == 11 })
    }

    @Test func workPageIncludesOwnedIssuesAndExcludesForks() async throws {
        let transport = IssueTestTransport(responses: [
            "/search/issues": [
                "items": [
                    [
                        "number": 1, "title": "Community issue", "state": "open",
                        "repository": ["full_name": "ada/own"], "user": ["login": "bob"],
                    ],
                    [
                        "number": 2, "title": "Fork issue", "state": "open",
                        "repository": ["full_name": "ada/fork"], "user": ["login": "bob"],
                    ],
                    [
                        "number": 3, "title": "Upstream issue", "state": "open",
                        "repository": ["full_name": "upstream/project"], "user": ["login": "ada"],
                    ],
                ]
            ],
            "/repos/ada/own": ["fork": false],
            "/repos/ada/fork": ["fork": true, "parent": ["full_name": "upstream/project"]],
            "/user/repos": [["full_name": "ada/fork", "fork": true]],
        ])
        let page = try await GitHubIssueCenterAPI(transport: transport).workPage(viewer: "ada", localPaths: [:])
        #expect(transport.searchQueries.contains("is:issue is:open user:ada"))
        #expect(page.items.map(\.number) == [1])
    }

    @MainActor @Test func issueDetailFailureRetainsSelectedSummaryAndPublishesInlineError() async {
        let repository = GitHubRepositoryReference(
            owner: "owner", name: "repo", webURL: URL(string: "https://github.com/owner/repo")!)
        let issue = GitHubIssueRecord(
            repository: repository, localPath: "/repo", number: 1, title: "Summary", body: "Search summary",
            state: "open", author: "ada", assignee: nil, updatedAt: nil, webURL: nil)
        let model = IssueCenterModel(api: GitHubIssueCenterAPI(transport: IssueTestTransport(failing: true)))
        model.records = [issue]
        model.selectedIssueID = issue.id
        await model.loadSelectedDetail()
        #expect(model.selected?.title == "Summary")
        #expect(model.detailErrorMessage?.contains("Could not refresh") == true)
        #expect(model.loadingDetailID == nil)
    }

    @MainActor @Test func issueCenterKeepsViewerFailureUnavailableEvenWhenSearchSucceeds() async {
        let transport = IssueTestTransport(
            responses: [
                "/search/issues": [
                    "items": [
                        [
                            "number": 21, "title": "Unscoped result", "state": "open",
                            "repository": ["full_name": "owner/repo"], "user": ["login": "ada"],
                        ]
                    ]
                ]
            ],
            failingPaths: ["/user"]
        )
        let model = IssueCenterModel(api: GitHubIssueCenterAPI(transport: transport))

        await model.refresh(projects: [])

        #expect(model.viewerLogin == nil)
        #expect(model.records.isEmpty)
        #expect(model.hasLoaded == false)
        #expect(model.errorMessage?.contains("unavailable") == true)
        #expect(transport.paths == ["/user"])
    }

    @MainActor @Test func issueCenterPublishesLoadingBeforeRepositoryDiscoveryCompletes() async {
        let model = IssueCenterModel(
            api: GitHubIssueCenterAPI(transport: IssueTestTransport(failing: true)),
            repositoryRemote: { _ in
                try? await Task.sleep(nanoseconds: 100_000_000)
                return nil
            }
        )
        let project = ProjectSummary(
            id: "project", name: "repo", repoCount: 1, sessionCount: 0, sessionIDs: [], preview: nil, isActive: true)
        let refresh = Task { await model.refresh(projects: [project]) }

        try? await Task.sleep(nanoseconds: 20_000_000)
        #expect(model.isRefreshing)
        await refresh.value
    }

    @Test func issueContextIsStableAndExplicit() {
        let context = IssueContext(
            repositoryID: "owner/repo", number: 19, title: "Add issue workspace",
            webURL: URL(string: "https://github.com/owner/repo/issues/19"))
        #expect(context.id == "github:owner/repo#19")
        #expect(context.prompt.contains("Issue #19"))
        #expect(context.prompt.contains("Do not modify files unless I ask"))
    }
}

private final class IssueTestTransport: GitHubIssueTransport, @unchecked Sendable {
    private let responses: [String: Any]
    private let failing: Bool
    private let failingPaths: Set<String>
    private let lock = NSLock()
    private var recordedPaths: [String] = []
    private var recordedQueries: [String] = []
    var paths: [String] { lock.withLock { recordedPaths } }
    var searchQueries: [String] { lock.withLock { recordedQueries } }

    init(responses: [String: Any] = [:], failing: Bool = false, failingPaths: Set<String> = []) {
        self.responses = responses
        self.failing = failing
        self.failingPaths = failingPaths
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let path = request.url?.path ?? ""
        lock.withLock { recordedPaths.append(path) }
        if path == "/search/issues",
            let url = request.url,
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: {
                $0.name == "q"
            })?.value
        {
            lock.withLock { recordedQueries.append(query) }
        }
        if failing || failingPaths.contains(path) { throw GitHubCodeHostError.unavailable }
        let fallback: Any
        if path == "/user/repos" {
            fallback = [[String: Any]]()
        } else if path.hasPrefix("/repos/") {
            fallback = ["fork": false]
        } else {
            fallback = [String: Any]()
        }
        let payload = responses[path] ?? fallback
        let data = try JSONSerialization.data(withJSONObject: payload)
        return (data, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}
