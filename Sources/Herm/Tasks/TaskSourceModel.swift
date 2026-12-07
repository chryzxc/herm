import Foundation

/// GitHub work that involves the person, read live from GitHub for the Tasks page's incoming list.
/// Memory only: planning an item writes a Kanban task, and that task is the durable record.
@MainActor
final class TaskSourceModel: ObservableObject {
    enum LoadState: Equatable {
        case idle
        case loading
        case loaded
        /// `stale` keeps the last good list on screen.
        case failed(message: String, stale: Bool)
    }

    struct Scope: Equatable {
        struct Project: Equatable {
            let id: String
            let path: String
        }

        let binding: UInt64
        let profile: String?
        let projects: [Project]
        var credentialNamespace: String? = nil
        var githubEnabled = true

        @MainActor static func local(
            control: ControlCenterModel, gateway: GatewayConnectionSettings, githubEnabled: Bool
        )
            -> Self?
        {
            guard gateway.mode == .local else { return nil }
            let profile = control.projectProfileID
            let namespace = [
                "local", TaskSourcePreferences.gatewayScope(gateway), gateway.cloudOrganization, profile ?? "",
            ]
            .map { Data($0.utf8).base64EncodedString() }.joined(separator: ":")
            return Self(
                binding: control.clientBindingGeneration, profile: profile,
                projects: control.projects.filter(\.isRenderableProject).map { .init(id: $0.id, path: $0.name) },
                credentialNamespace: namespace, githubEnabled: githubEnabled)
        }
    }

    @Published private(set) var items: [TaskSourceItem] = []
    @Published private(set) var state: LoadState = .idle
    /// `owner/repo` (lowercased) → Hermes project ID, from each project's `origin` remote.
    @Published private(set) var projectByRepository: [String: String] = [:]
    @Published private(set) var viewer: String?
    @Published private(set) var lastLoaded: Date?
    @Published private(set) var searchLimitReached = false
    @Published private(set) var githubRetryAt: Date?
    @Published var providers: [TaskSourceKind: TaskProviderSnapshot] = [:]
    @Published var browserSignIns: Set<TaskSourceKind> = []
    var providerRequests: [TaskSourceKind: Task<Void, Never>] = [:]
    var sessionProviderCredentials: [String: TaskProviderCredential] = [:]

    private struct SourceIdentity: Hashable {
        let url: String
        let itemID: Int?

        init(_ link: TaskSourceLink, tracking: TaskSourceTracking.Link?) {
            url = link.url.absoluteString
            itemID = tracking?.itemID
        }
    }

    @Published private var sourceStates: [SourceIdentity: String] = [:]
    @Published private var sourceReadFailures: Set<SourceIdentity> = []
    /// Item URLs being planned right now.
    @Published var planning: Set<String> = []

    /// Resolves a Hermes project path to its GitHub repository on the gateway's host.
    typealias RemoteResolver = @MainActor (String) async -> GitHubRepositoryReference?

    private let client: GitHubClient
    let providerReader: TaskProviderReader
    let providerCredentials: TaskProviderCredentialStore
    let providerOAuth: TaskProviderOAuth?
    private(set) var scope: Scope?
    private(set) var generation = UUID()
    private var stateReads: Set<SourceIdentity> = []
    private var consecutiveRateLimits = 0
    private var githubRefresh: Task<Void, Never>?
    private static let automaticRetries = 3

    init(
        client: GitHubClient = .taskSuggestions,
        providerReader: TaskProviderReader = TaskProviderReader(),
        providerCredentials: TaskProviderCredentialStore = .keychain,
        providerOAuth: TaskProviderOAuth? = .configured
    ) {
        self.client = client
        self.providerReader = providerReader
        self.providerCredentials = providerCredentials
        self.providerOAuth = providerOAuth
    }

    func updateScope(_ scope: Scope?) {
        guard self.scope != scope else { return }
        self.scope = scope
        generation = UUID()
        githubRefresh?.cancel()
        githubRefresh = nil
        stateReads.removeAll()
        sourceStates = [:]
        sourceReadFailures = []
        planning = []
        items = []
        projectByRepository = [:]
        viewer = nil
        lastLoaded = nil
        searchLimitReached = false
        githubRetryAt = nil
        consecutiveRateLimits = 0
        state = .idle
        for request in providerRequests.values { request.cancel() }
        providerRequests = [:]
        providers = [:]
        browserSignIns = []
    }

    /// Reloads unless a load finished in the last `maxAge` seconds.
    func refreshIfStale(resolve: @escaping RemoteResolver, maxAge: TimeInterval = 300) {
        if let lastLoaded, Date().timeIntervalSince(lastLoaded) < maxAge { return }
        refresh(allowCachedSearch: true, resolve: resolve)
    }

    /// A visible Tasks page owns the wait, so an offscreen page does not silently poll GitHub.
    func resumeAfterRateLimit(_ deadline: Date, resolve: @escaping RemoteResolver) async {
        do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) } catch { return }
        guard !Task.isCancelled, githubRetryAt == deadline else { return }
        githubRetryAt = nil
        if consecutiveRateLimits <= Self.automaticRetries {
            await refresh(allowCachedSearch: true, resolve: resolve)?.value
        }
    }

    private func postponeGitHubRefresh(_ error: GitHubRequestError) -> String? {
        guard case .rateLimited(let serverDate) = error else { return nil }
        consecutiveRateLimits = min(Self.automaticRetries + 1, consecutiveRateLimits + 1)
        let now = Date.now
        let next = serverDate ?? now.addingTimeInterval(60)
        let delay = 60 * (1 << (consecutiveRateLimits - 1))
        let retryAt = consecutiveRateLimits > 1 ? max(next, now.addingTimeInterval(Double(delay))) : next
        githubRetryAt = retryAt
        let time = retryAt.formatted(date: .omitted, time: .shortened)
        return consecutiveRateLimits <= Self.automaticRetries
            ? "GitHub rate limit reached. Retrying automatically after \(time)."
            : "GitHub rate limit reached. Retry after \(time)."
    }

    @discardableResult
    func refresh(allowCachedSearch: Bool = false, resolve: @escaping RemoteResolver) -> Task<Void, Never>? {
        guard let scope, scope.githubEnabled, state != .loading,
            githubRetryAt.map({ $0 <= .now }) ?? true
        else { return nil }
        let token = generation
        githubRetryAt = nil
        state = .loading
        let refresh = Task {
            defer { if generation == token { githubRefresh = nil } }
            guard generation == token else { return }
            guard let resolved = await repositoryMap(projects: scope.projects, token: token, resolve: resolve),
                generation == token
            else { return }
            projectByRepository = resolved
            let viewerResult = await client.viewerLogin()
            guard generation == token else { return }
            guard case .success(let login) = viewerResult else {
                let message: String
                if case .failure(let error) = viewerResult {
                    message = postponeGitHubRefresh(error) ?? error.errorDescription ?? "GitHub is unavailable."
                } else {
                    message = "GitHub is unavailable."
                }
                state = .failed(message: message, stale: !items.isEmpty)
                return
            }
            var batches: [[TaskSourceItem]] = []
            var failure: Error?
            var rateLimit: GitHubRequestError?
            var incomplete = false
            var hitSearchLimit = false
            let waitForSearchBudgetUntil = Date.now.addingTimeInterval(75)
            let queries = TaskSourcePresentation.searchQueries(
                viewer: login, projectRepositories: Array(resolved.keys))
            for (reason, query) in queries {
                do {
                    let result = try await client.pages(
                        "/search/issues", query: ["q": query], key: "items", search: true, serial: true,
                        allowCachedSearch: allowCachedSearch, waitForSearchBudgetUntil: waitForSearchBudgetUntil,
                        searchPageLimit: allowCachedSearch ? 3 : 10)
                    let partial =
                        result.coverage.partial || (result.coverage.total ?? result.rows.count) > result.rows.count
                    incomplete = incomplete || (partial && !result.searchLimitReached)
                    hitSearchLimit = hitSearchLimit || result.searchLimitReached
                    batches.append(result.rows.compactMap { TaskSourcePresentation.item(from: $0, reason: reason) })
                    if case .rateLimited? = result.readError { rateLimit = result.readError }
                } catch {
                    failure = error
                    if case .rateLimited? = error as? GitHubRequestError { rateLimit = error as? GitHubRequestError }
                }
                guard generation == token else { return }
                if rateLimit != nil { break }
            }
            viewer = login
            projectByRepository = resolved
            let rateMessage = rateLimit.flatMap { postponeGitHubRefresh($0) }
            if rateLimit == nil { consecutiveRateLimits = 0 }
            if let failure = rateLimit ?? failure, batches.isEmpty || (rateLimit != nil && !items.isEmpty) {
                state = .failed(
                    message: rateMessage ?? (failure as? GitHubRequestError)?.errorDescription
                        ?? "GitHub search is unavailable.",
                    stale: !items.isEmpty)
                return
            }
            items = TaskSourcePresentation.merge(batches).filter {
                TaskSourcePresentation.isRelevant($0, projectByRepository: resolved)
            }
            lastLoaded = Date()
            searchLimitReached = hitSearchLimit
            if let message = rateMessage {
                state = .failed(message: message, stale: false)
            } else {
                state =
                    failure == nil && !incomplete
                    ? .loaded
                    : .failed(message: "Some GitHub search results may be incomplete or unavailable.", stale: false)
            }
        }
        githubRefresh = refresh
        return refresh
    }

    func checkedState(of link: TaskSourceLink, tracking: TaskSourceTracking.Link? = nil) -> String? {
        sourceStates[SourceIdentity(link, tracking: tracking)]
    }

    func statusCheckFailed(for link: TaskSourceLink, tracking: TaskSourceTracking.Link? = nil) -> Bool {
        sourceReadFailures.contains(SourceIdentity(link, tracking: tracking))
    }

    /// Reads a task's GitHub state explicitly, retaining the last result on failure.
    @discardableResult
    func loadState(of link: TaskSourceLink, tracking: TaskSourceTracking.Link? = nil) -> Task<Void, Never>? {
        guard scope?.githubEnabled == true, let path = link.githubPath else { return nil }
        guard tracking == nil || tracking?.url == link.url.absoluteString else { return nil }
        let key = SourceIdentity(link, tracking: tracking)
        guard stateReads.insert(key).inserted else { return nil }
        let token = generation
        return Task {
            guard generation == token else { return }
            defer { if generation == token { stateReads.remove(key) } }
            guard let row = try? await client.request(path) as? [String: Any],
                generation == token, let state = row["state"] as? String, ["open", "closed"].contains(state),
                tracking == nil
                    || (row["id"] as? Int == tracking?.itemID && row["html_url"] as? String == tracking?.url)
            else {
                if generation == token { sourceReadFailures.insert(key) }
                return
            }
            let merged = (row["pull_request"] as? [String: Any])?["merged_at"] is String
            sourceStates[key] = merged ? "merged" : state
            sourceReadFailures.remove(key)
        }
    }

    private func repositoryMap(projects: [Scope.Project], token: UUID, resolve: RemoteResolver) async
        -> [String: String]?
    {
        var map: [String: String] = [:]
        var resolved: [String: GitHubRepositoryReference] = [:]
        for project in projects {
            var reference = resolved[project.path]
            if reference == nil {
                reference = await resolve(project.path)
                guard generation == token else { return nil }
                resolved[project.path] = reference
            }
            // The first project wins when two point at the same repository.
            if let reference, map[reference.id.lowercased()] == nil { map[reference.id.lowercased()] = project.id }
        }
        return map
    }
}
