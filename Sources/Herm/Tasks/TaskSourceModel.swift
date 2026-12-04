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
    }

    @Published private(set) var items: [TaskSourceItem] = []
    @Published private(set) var state: LoadState = .idle
    /// `owner/repo` (lowercased) → Hermes project ID, from each project's `origin` remote.
    @Published private(set) var projectByRepository: [String: String] = [:]
    @Published private(set) var viewer: String?
    @Published private(set) var lastLoaded: Date?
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
    private(set) var scope: Scope?
    private(set) var generation = UUID()
    private var stateReads: Set<SourceIdentity> = []

    init(client: GitHubClient = GitHubClient()) {
        self.client = client
    }

    func updateScope(_ scope: Scope?) {
        guard self.scope != scope else { return }
        self.scope = scope
        generation = UUID()
        stateReads.removeAll()
        sourceStates = [:]
        sourceReadFailures = []
        planning = []
        items = []
        projectByRepository = [:]
        viewer = nil
        lastLoaded = nil
        state = .idle
    }

    /// Reloads unless a load finished in the last `maxAge` seconds.
    func refreshIfStale(resolve: @escaping RemoteResolver, maxAge: TimeInterval = 300) {
        if let lastLoaded, Date().timeIntervalSince(lastLoaded) < maxAge, state == .loaded { return }
        refresh(resolve: resolve)
    }

    @discardableResult
    func refresh(resolve: @escaping RemoteResolver) -> Task<Void, Never>? {
        guard let scope, state != .loading else { return nil }
        let token = generation
        state = .loading
        return Task {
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
                    message = error.errorDescription ?? "GitHub is unavailable."
                } else {
                    message = "GitHub is unavailable."
                }
                state = .failed(message: message, stale: !items.isEmpty)
                return
            }
            var batches: [[TaskSourceItem]] = []
            var failure: Error?
            var incomplete = false
            let queries = TaskSourcePresentation.searchQueries(
                viewer: login, projectRepositories: Array(resolved.keys))
            for (reason, query) in queries {
                do {
                    let payload = try await client.request(
                        "/search/issues",
                        query: ["q": query, "per_page": "50", "sort": "updated", "order": "desc"])
                    guard let envelope = payload as? [String: Any],
                        let rows = envelope["items"] as? [[String: Any]],
                        let partial = envelope["incomplete_results"] as? Bool
                    else { throw GitHubRequestError.malformed }
                    incomplete = incomplete || partial || (envelope["total_count"] as? Int ?? rows.count) > rows.count
                    batches.append(rows.compactMap { TaskSourcePresentation.item(from: $0, reason: reason) })
                } catch {
                    failure = error
                }
                guard generation == token else { return }
            }
            viewer = login
            projectByRepository = resolved
            if batches.isEmpty, let failure {
                state = .failed(
                    message: (failure as? GitHubRequestError)?.errorDescription ?? "GitHub search is unavailable.",
                    stale: !items.isEmpty)
                return
            }
            items = TaskSourcePresentation.merge(batches).filter {
                TaskSourcePresentation.isRelevant($0, projectByRepository: resolved)
            }
            lastLoaded = Date()
            state =
                failure == nil && !incomplete
                ? .loaded
                : .failed(message: "Some GitHub search results may be incomplete or unavailable.", stale: false)
        }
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
        guard scope != nil, let path = link.githubPath else { return nil }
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
