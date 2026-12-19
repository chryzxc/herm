import Foundation

enum GitHubCodeHostError: Error, Equatable, Sendable {
    case invalidEndpoint
    case unavailable
    case unauthorized
    case forbidden
    case repositoryNotFound
    case malformedResponse
}

extension GitHubCodeHostError: CustomStringConvertible {
    var description: String {
        switch self {
        case .invalidEndpoint: "invalid GitHub endpoint"
        case .unavailable: "GitHub API unavailable or rate-limited"
        case .unauthorized: "authentication required (private repository or expired credentials)"
        case .forbidden: "GitHub access was denied or rate-limited"
        case .repositoryNotFound: "GitHub repository was not found or is not accessible"
        case .malformedResponse: "GitHub returned an unreadable response"
        }
    }
}

protocol GitHubCodeHostClient: Sendable {
    func metadata(for summary: GitHubPullRequestSummary, repository: GitHubRepositoryReference) async
        -> GitHubPullRequestSummary
    func pullRequests(for repository: GitHubRepositoryReference) async -> Result<
        [GitHubPullRequestSummary], GitHubCodeHostError
    >
    func createDraftPullRequest(_ mutation: GitHubPullRequestMutation) async -> Result<
        GitHubPullRequestSummary, GitHubCodeHostError
    >
    func updatePullRequest(_ mutation: GitHubPullRequestMutation) async -> Result<
        GitHubPullRequestSummary, GitHubCodeHostError
    >
}

extension GitHubCodeHostClient {
    func metadata(for summary: GitHubPullRequestSummary, repository: GitHubRepositoryReference) async
        -> GitHubPullRequestSummary
    { summary }
}

struct GitHubCodeHostService: GitHubCodeHostClient, Sendable {
    nonisolated static let requestTimeout: TimeInterval = 15
    private let session: URLSession
    private let apiClient: GitHubClient

    init(session: URLSession = .init(configuration: .ephemeral)) {
        self.session = session
        self.apiClient = GitHubClient(transport: session)
    }
    init(client: GitHubClient) {
        self.session = URLSession(configuration: .ephemeral)
        self.apiClient = client
    }

    /// Shared by the read-only pull-request center. Tokens are never stored
    /// by Dock; this only consults the launch environment or `gh` keychain.
    ///
    /// The `gh` lookup spawns a subprocess, so it runs on a detached task and
    /// is cached briefly. Concurrent callers share that lookup, and the
    /// subprocess has a deadline so credential resolution cannot pin a loading
    /// state indefinitely.
    static func localGitHubToken() async -> String? {
        let environment = ProcessInfo.processInfo.environment
        if let token = [environment["GH_TOKEN"], environment["GITHUB_TOKEN"]]
            .compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty })
        {
            return token
        }
        return await GitHubTokenCache.shared.token { resolveGHCLIToken() }
    }

    private static func resolveGHCLIToken() -> String? {
        // Reuse the user's existing GitHub CLI credential without persisting
        // or logging it. App bundles often have a reduced PATH, so check the
        // standard Homebrew locations explicitly and fall back to `gh`.
        let candidates = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh", "gh"]
        for executable in candidates {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable == "gh" ? "/usr/bin/env" : executable)
            process.arguments =
                executable == "gh"
                ? ["gh", "auth", "token", "--hostname", "github.com"] : ["auth", "token", "--hostname", "github.com"]
            // GUI-launched apps may not inherit the shell's HOME. Pin gh to
            // the signed-in user's standard config directory so Dock and the
            // terminal consult the same hosts.yml.
            var environment = ProcessInfo.processInfo.environment
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            environment["HOME"] = home
            environment["GH_CONFIG_DIR"] = environment["GH_CONFIG_DIR"] ?? "\(home)/.config/gh"
            process.environment = environment
            let output = Pipe()
            process.standardOutput = output
            process.standardError = Pipe()
            let finished = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in finished.signal() }
            do {
                try process.run()
                guard finished.wait(timeout: .now() + 5) == .success else {
                    process.terminate()
                    return nil
                }
                guard process.terminationStatus == 0 else { continue }
                let token = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let token, !token.isEmpty { return token }
            } catch {
                continue
            }
        }
        return nil
    }

    /// Only complete searches may replace a previously loaded month.
    func mergedPullRequests(since: Date, until: Date) async throws -> [WorkPullRequest] {
        guard let token = await Self.localGitHubToken(), !token.isEmpty else { throw GitHubCodeHostError.unauthorized }
        let iso = ISO8601DateFormatter()
        var components = URLComponents(string: "https://api.github.com/search/issues")!
        components.queryItems = [
            URLQueryItem(
                name: "q",
                value:
                    "is:pr is:merged author:@me merged:\(iso.string(from: since))..\(iso.string(from: until.addingTimeInterval(-1)))"
            ),
            URLQueryItem(name: "per_page", value: "100"),
        ]
        var rows: [WorkPullRequest] = []
        var seen = Set<Int>()
        var total: Int?
        let query = components.queryItems ?? []
        repeat {
            try Task.checkCancellation()
            components.queryItems = query + [URLQueryItem(name: "page", value: String(rows.count / 100 + 1))]
            guard let url = components.url else { throw GitHubCodeHostError.invalidEndpoint }
            var request = URLRequest(url: url, timeoutInterval: Self.requestTimeout)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw GitHubCodeHostError.unavailable }
            let page = try Self.calendarPage(data, offset: rows.count)
            guard total == nil || total == page.total, seen.isDisjoint(with: page.ids) else {
                throw GitHubCodeHostError.unavailable
            }
            total = page.total
            seen.formUnion(page.ids)
            rows += page.rows
        } while rows.count != total
        return rows
    }

    static func calendarPage(_ data: Data, offset: Int) throws -> (rows: [WorkPullRequest], ids: Set<Int>, total: Int) {
        struct Search: Decodable {
            struct Item: Decodable {
                struct Pull: Decodable { let mergedAt: String? }
                let id, number: Int
                let repositoryUrl, title: String
                let htmlUrl, closedAt: String?
                let pullRequest: Pull
            }
            let totalCount: Int
            let incompleteResults: Bool
            let items: [Item]
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let search = try decoder.decode(Search.self, from: data)
        let total = search.totalCount
        guard !search.incompleteResults, (0...1000).contains(total), offset >= 0,
            search.items.count == min(100, total - offset)
        else { throw GitHubCodeHostError.unavailable }
        var ids = Set<Int>()
        let rows = try search.items.map { item -> WorkPullRequest in
            guard ids.insert(item.id).inserted, item.number > 0,
                let repo = item.repositoryUrl.split(separator: "/").last,
                let merged = item.pullRequest.mergedAt ?? item.closedAt,
                let date = WorkCalendarIndex.parseDate(merged)
            else { throw GitHubCodeHostError.malformedResponse }
            return WorkPullRequest(
                repo: String(repo), number: item.number, title: item.title,
                url: item.htmlUrl.flatMap(URL.init), mergedAt: date)
        }
        return (rows, ids, total)
    }

    func pullRequests(for repository: GitHubRepositoryReference) async -> Result<
        [GitHubPullRequestSummary], GitHubCodeHostError
    > {
        let rows: [[String: Any]]
        do {
            guard
                let response = try await requestJSON(
                    repository: repository, suffix: "/pulls",
                    query: [URLQueryItem(name: "state", value: "open"), URLQueryItem(name: "per_page", value: "20")])
                    as? [[String: Any]]
            else { return .failure(.malformedResponse) }
            rows = response
        } catch let error as GitHubCodeHostError { return .failure(error) } catch { return .failure(.unavailable) }
        let summaries = rows.compactMap { GitHubPullRequestParser.parse($0) }
        guard summaries.count == rows.count else { return .failure(.malformedResponse) }
        return .success(summaries)
    }

    func createDraftPullRequest(_ mutation: GitHubPullRequestMutation) async -> Result<
        GitHubPullRequestSummary, GitHubCodeHostError
    > {
        guard mutation.kind == .createDraft,
            mutation.headBranch != nil,
            mutation.baseBranch != nil
        else { return .failure(.malformedResponse) }
        return await mutate(
            repository: mutation.repository, suffix: GitHubPullRequestMutationWire.path(for: mutation),
            method: GitHubPullRequestMutationWire.method(for: mutation),
            payload: GitHubPullRequestMutationWire.payload(for: mutation))
    }

    func updatePullRequest(_ mutation: GitHubPullRequestMutation) async -> Result<
        GitHubPullRequestSummary, GitHubCodeHostError
    > {
        guard mutation.kind == .updateTitleAndBody, mutation.number != nil else { return .failure(.malformedResponse) }
        return await mutate(
            repository: mutation.repository, suffix: GitHubPullRequestMutationWire.path(for: mutation),
            method: GitHubPullRequestMutationWire.method(for: mutation),
            payload: GitHubPullRequestMutationWire.payload(for: mutation))
    }

    private func mutate(repository: GitHubRepositoryReference, suffix: String, method: String, payload: [String: Any])
        async -> Result<GitHubPullRequestSummary, GitHubCodeHostError>
    {
        do {
            guard
                let response = try await requestJSON(
                    repository: repository, suffix: suffix, method: method, body: payload) as? [String: Any],
                let summary = GitHubPullRequestParser.parse(response)
            else { return .failure(.malformedResponse) }
            return .success(summary)
        } catch let error as GitHubCodeHostError { return .failure(error) } catch { return .failure(.unavailable) }
    }

    func metadata(for summary: GitHubPullRequestSummary, repository: GitHubRepositoryReference) async
        -> GitHubPullRequestSummary
    {
        guard !Task.isCancelled,
            let detail = try? await requestJSON(repository: repository, suffix: "/pulls/\(summary.number)")
                as? [String: Any],
            let parsed = GitHubPullRequestParser.parse(detail), parsed.number == summary.number,
            parsed.headRevision == summary.headRevision
        else { return summary }
        return parsed
    }

    private func requestJSON(
        repository: GitHubRepositoryReference, suffix: String, method: String = "GET", query: [URLQueryItem] = [],
        body: [String: Any]? = nil
    ) async throws -> Any {
        var parameters: [String: String] = [:]
        for item in query { parameters[item.name] = item.value }
        do {
            return try await apiClient.request(
                repository.apiRepositoryPath + suffix, query: parameters, method: method, body: body)
        } catch GitHubRequestError.unauthorized { throw GitHubCodeHostError.unauthorized } catch GitHubRequestError
            .forbidden
        { throw GitHubCodeHostError.forbidden } catch GitHubRequestError.notFound {
            throw GitHubCodeHostError.repositoryNotFound
        } catch { throw GitHubCodeHostError.unavailable }
    }

    /// Only an HTTP 401 is proof that the credential itself needs attention.
    /// GitHub uses 403 and 404 for several authenticated states, including
    /// missing repository permissions and a private repository that is hidden
    /// from the current account. Treating those as a sign-out prompt caused
    /// the Dock to ask signed-in people to reset their GitHub session.
    static func error(forHTTPStatus statusCode: Int) -> GitHubCodeHostError? {
        switch statusCode {
        case 401: .unauthorized
        case 403: .forbidden
        case 404: .repositoryNotFound
        default: nil
        }
    }
}

/// Short-lived cache for the resolved `gh` CLI token so repeated refreshes
/// don't each spawn subprocesses. `nil` results are cached too, so an
/// unsigned-in `gh` doesn't get re-probed on every refresh.
actor GitHubTokenCache {
    static let shared = GitHubTokenCache()
    private var token: String?
    private var fetchedAt: Date?
    private var inFlight: Task<String?, Never>?
    private let ttl: TimeInterval

    init(ttl: TimeInterval = 60) {
        self.ttl = ttl
    }

    func token(resolving resolver: @escaping @Sendable () -> String?) async -> String? {
        if let fetchedAt, Date().timeIntervalSince(fetchedAt) < ttl {
            return token
        }
        if let inFlight {
            return await inFlight.value
        }
        let task = Task.detached(priority: .utility, operation: resolver)
        inFlight = task
        let token = await task.value
        inFlight = nil
        self.token = token
        self.fetchedAt = Date()
        return token
    }
}
