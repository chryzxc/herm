import AppKit
import Combine
import Foundation
import Observation
import UserNotifications

struct WorktreeBadgeRevision: Equatable {
    let id = UUID()
    let fresh: Bool
}

/// Only mounted status labels track this revision, not the workspace or composer.
@MainActor @Observable
final class WorktreeBadgeRefresh {
    private(set) var revision = WorktreeBadgeRevision(fresh: false)

    func invalidate(fresh: Bool) { revision = WorktreeBadgeRevision(fresh: fresh) }
}

struct RepositoryReviewBaseline: Equatable {
    let repositoryID: String
    let headRevision: String?
    let fingerprint: String
    let reviewedAt: Date
    let acknowledgedFindingIDs: [String]
    let completeness: RepositoryReviewCompleteness

    init(
        repositoryID: String, headRevision: String?, fingerprint: String, reviewedAt: Date = .now,
        acknowledgedFindingIDs: [String], completeness: RepositoryReviewCompleteness = .partial
    ) {
        self.repositoryID = repositoryID
        self.headRevision = headRevision
        self.fingerprint = fingerprint
        self.reviewedAt = reviewedAt
        self.acknowledgedFindingIDs = Array(acknowledgedFindingIDs.prefix(500))
        self.completeness = completeness
    }

    init?(dictionary: [String: Any]) {
        guard let repositoryID = dictionary["repositoryID"] as? String,
            let fingerprint = dictionary["fingerprint"] as? String,
            let timestamp = dictionary["reviewedAt"] as? TimeInterval
        else { return nil }
        self.init(
            repositoryID: repositoryID, headRevision: dictionary["headRevision"] as? String, fingerprint: fingerprint,
            reviewedAt: Date(timeIntervalSince1970: timestamp),
            acknowledgedFindingIDs: dictionary["acknowledgedFindingIDs"] as? [String] ?? [],
            completeness: RepositoryReviewCompleteness(rawValue: dictionary["completeness"] as? String ?? "")
                ?? .partial)
    }

    var dictionary: [String: Any] {
        [
            "repositoryID": repositoryID, "headRevision": headRevision as Any, "fingerprint": fingerprint,
            "reviewedAt": reviewedAt.timeIntervalSince1970, "acknowledgedFindingIDs": acknowledgedFindingIDs,
            "completeness": completeness.rawValue,
        ]
    }
}

enum RepositoryWatchState: Equatable {
    case inactive, watching
    case stale(String)
}

enum RepositoryReviewBaselineStatus: Equatable {
    case none
    case current(Date)
    case stale(Date)
    case partial(Date)

    static func make(baseline: RepositoryReviewBaseline?, fingerprint: String?) -> RepositoryReviewBaselineStatus {
        guard let baseline else { return .none }
        guard baseline.fingerprint == fingerprint else { return .stale(baseline.reviewedAt) }
        guard baseline.completeness == .complete else { return .partial(baseline.reviewedAt) }
        return .current(baseline.reviewedAt)
    }
}

struct RepositoryChangeNotice: Identifiable, Equatable {
    let repositoryID: String
    let displayName: String
    let changedFiles: Int
    let createdAt: Date
    var id: String { "\(repositoryID):\(Int(createdAt.timeIntervalSince1970))" }
}

enum SessionContextPressure: String, Equatable {
    case normal, warning, critical, unavailable

    static func make(percent: Double?) -> SessionContextPressure {
        guard let percent else { return .unavailable }
        if percent >= 90 { return .critical }
        if percent >= 80 { return .warning }
        return .normal
    }
}

enum HandoffWorkflowState: Equatable {
    case idle, starting
    case running(String)
    case failed(String)
}

@MainActor
final class DeveloperWorkflowModel: ObservableObject {
    static let shared = DeveloperWorkflowModel()
    var turnBaselines: [String: TurnRepositoryBaseline] = [:]
    private var interruptionCoordinator: HermInterruptionCoordinator?
    @Published private(set) var repository: RepositorySnapshot = .empty
    @Published private(set) var changeRevision: RepositoryChangeRevision?
    var repositoryFingerprint: String? { changeRevision?.fingerprint }
    @Published private(set) var githubRepository: GitHubRepositoryReference?
    @Published private(set) var githubPullRequests: [GitHubPullRequestSummary] = []
    @Published private(set) var githubError: GitHubCodeHostError?
    @Published private(set) var hasLoadedGitHub = false
    @Published private(set) var isRefreshingGitHub = false
    @Published private(set) var isAuthenticatingGitHub = false
    @Published private(set) var isSigningOutGitHub = false
    @Published private(set) var githubAuthenticationNotice: String?
    @Published private(set) var githubAuthenticationCode: String?
    private var githubAuthenticationProcess: Process?
    private var githubSignOutProcess: Process?
    private var authenticateAfterGitHubSignOut = false
    private var githubAuthenticationOutput = ""
    @Published private(set) var changes: RepositoryChangeSnapshot?
    @Published private(set) var review: RepositoryReviewSnapshot?
    @Published private(set) var worktrees: [RepositoryWorktreeSummary] = []
    @Published private(set) var worktreesUnavailable = false
    @Published private(set) var registeredPath: String?
    @Published private(set) var registeredGitPath: String?
    let worktreeBadgeRefresh = WorktreeBadgeRefresh()
    @Published private(set) var notices: [RepositoryChangeNotice] = []
    @Published private(set) var watchState: RepositoryWatchState = .inactive
    @Published private(set) var baselineStatus: RepositoryReviewBaselineStatus = .none
    @Published private(set) var handoffState: HandoffWorkflowState = .idle
    @Published private(set) var isRefreshing = false
    @Published private(set) var error: String?
    @Published private(set) var branches: [String] = []
    @Published private(set) var commits: [RepositoryCommit] = []
    @Published private(set) var commitsError: String?
    @Published private(set) var stashes: [RepositoryStash] = []
    @Published private(set) var stashesError: String?
    @Published private(set) var isMutatingSourceControl = false
    @Published private(set) var sourceControlError: String?
    private var activePath: String?
    private var githubRefreshID = UUID()
    private var githubMetadataTask: Task<[GitHubPullRequestSummary], Never>?
    private var generation = UUID() { didSet { githubMetadataTask?.cancel() } }
    private var reviewGeneration = UUID()
    private var debounceTasks: [String: Task<Void, Never>] = [:]
    private var pendingWatchChanges: [String: RepositoryWatchService.Change] = [:]
    private var watchGeneration = UUID()
    private var notificationsEnabled = false
    private var watchedPaths: [String: String] = [:]
    private var watchedFingerprints: [String: String] = [:]
    private var watchedRevisions: [String: RepositoryWatchRevision] = [:]
    @Published private(set) var reviewedFileIDs = Set<String>()
    private weak var preferencesStore: CommandCenterPreferencesStore?
    private let watcher = RepositoryWatchService()

    /// What the window root renders from this model. While agents edit files,
    /// watcher refreshes publish changes, review, notices and watch state; when
    /// the root observed the whole model, each burst redrew every workspace pane.
    struct RootPresentation: Equatable {
        let path: String
        let isGitRepository: Bool
        let worktrees: [RepositoryWorktreeSummary]
        let worktreesUnavailable: Bool
    }

    lazy var rootPresentationChanges = Self.rootPresentationChanges(
        repository: $repository, worktrees: $worktrees, worktreesUnavailable: $worktreesUnavailable)

    static func rootPresentationChanges<R: Publisher, W: Publisher, U: Publisher>(
        repository: R, worktrees: W, worktreesUnavailable: U
    ) -> AnyPublisher<Void, Never>
    where
        R.Output == RepositorySnapshot, W.Output == [RepositoryWorktreeSummary], U.Output == Bool,
        R.Failure == Never, W.Failure == Never, U.Failure == Never
    {
        Publishers.CombineLatest3(repository, worktrees, worktreesUnavailable)
            .map {
                RootPresentation(
                    path: $0.path, isGitRepository: $0.isGitRepository, worktrees: $1, worktreesUnavailable: $2)
            }
            .removeDuplicates()
            .dropFirst()
            .map { _ in }
            .eraseToAnyPublisher()
    }

    init() {
        watcher.onEvent = { [weak self] repositoryID, change in
            Task { @MainActor in self?.receivedFilesystemEvent(repositoryID: repositoryID, change: change) }
        }
    }

    func setActiveRepository(
        path: String?, preferences: CommandCenterPreferencesStore, control: ControlCenterModel, force: Bool = false,
        metadataOnly: Bool = false
    )
        async
    {
        interruptionCoordinator = control.interruptionCoordinator
        guard control.usesMacSources else { return }
        preferencesStore = preferences
        DebugLog.writeDiagnostic(
            "repository.workflow set path=\(path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "nil") active=\(activePath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "nil") snapshot=\(repository.path.isEmpty ? "empty" : URL(fileURLWithPath: repository.path).lastPathComponent) git=\(repository.isGitRepository)"
        )
        if path == activePath {
            if metadataOnly {
                if let path, registeredPath != path {
                    await refreshRegistration(path: path, preferences: preferences, control: control)
                }
                return
            }
            guard let path,
                force || repository.path != path || !repository.isGitRepository
            else { return }
            DebugLog.writeDiagnostic(
                "repository.workflow same_path_refresh path=\(URL(fileURLWithPath: path).lastPathComponent)")
            await refresh(preferences: preferences, control: control, fresh: force)
            return
        }
        activePath = path
        registeredPath = nil
        registeredGitPath = nil
        commits = []
        stashes = []
        stashesError = nil
        commitsError = nil
        sourceControlError = nil
        generation = UUID()
        reviewGeneration = UUID()
        review = nil
        reviewedFileIDs = []
        worktrees = []
        branches = []
        guard path != nil else {
            DebugLog.writeDiagnostic("repository.workflow cleared")
            repository = .empty
            changeRevision = nil
            githubRepository = nil
            githubPullRequests = []
            githubError = nil
            hasLoadedGitHub = false
            changes = nil
            baselineStatus = .none
            isRefreshing = false
            control.setDevelopmentContextProjection(nil)
            syncWatchers(preferences: preferences, control: control)
            return
        }
        if metadataOnly, let path {
            repository = .empty
            changeRevision = nil
            githubRepository = nil
            githubPullRequests = []
            githubError = nil
            hasLoadedGitHub = false
            changes = nil
            baselineStatus = .none
            isRefreshing = false
            control.setDevelopmentContextProjection(nil)
            await refreshRegistration(path: path, preferences: preferences, control: control)
            return
        }
        await refresh(preferences: preferences, control: control, fresh: force)
        syncWatchers(preferences: preferences, control: control)
    }

    func refreshRegistration(
        path: String, preferences: CommandCenterPreferencesStore, control: ControlCenterModel
    ) async {
        guard control.usesMacSources, activePath == path else { return }
        let token = generation
        let registration = await RepositoryService.worktreeRegistration(path: path)
        guard !Task.isCancelled, token == generation, activePath == path else { return }
        applyWorktreeRegistration(path: path, isGit: registration.isGit, listing: registration.listing)
        syncWatchers(preferences: preferences, control: control)
    }

    func refreshIfActive(path: String, preferences: CommandCenterPreferencesStore, control: ControlCenterModel) async {
        guard activePath == path else { return }
        await refresh(preferences: preferences, control: control, fresh: false)
    }

    func refresh(preferences: CommandCenterPreferencesStore, control: ControlCenterModel, fresh: Bool = true) async {
        guard control.usesMacSources else { return }
        preferencesStore = preferences
        guard let path = activePath else { return }
        let token = UUID()
        generation = token
        publish(\.isRefreshing, true)
        defer { if token == generation { publish(\.isRefreshing, false) } }
        publish(\.error, nil)
        async let worktrees = RepositoryService.worktreeRegistration(path: path, fresh: fresh)
        async let branches = RepositoryService.branches(path: path)
        async let githubRemote = RepositoryService.githubRemote(path: path)
        async let recentCommits = RepositoryService.recentCommits(path: path)
        async let stashEntries = RepositoryService.stashes(path: path)
        let resolvedChanges = await RepositoryService.changeSnapshot(path: path)
        async let snapshot = RepositoryService.inspect(path: path, changes: resolvedChanges)
        async let revision = RepositoryService.changeRevision(path: path, changes: resolvedChanges)
        let (
            resolvedSnapshot, resolvedWorktrees, resolvedBranches, resolvedRevision,
            resolvedGitHubRemote
        ) = await (snapshot, worktrees, branches, revision, githubRemote)
        guard !Task.isCancelled, token == generation, path == activePath else { return }
        let (resolvedCommits, resolvedStashes) = await (recentCommits, stashEntries)
        guard !Task.isCancelled, token == generation, path == activePath else { return }
        let resolvedFingerprint = resolvedRevision?.fingerprint
        // Watcher refreshes mostly re-read unchanged state; publishing equal
        // values still redrew every observer once per property.
        publish(\.stashes, resolvedStashes ?? [])
        publish(\.stashesError, resolvedStashes == nil ? "Could not refresh stashes. Refresh to try again." : nil)
        if let resolvedCommits { publish(\.commits, resolvedCommits) }
        publish(\.commitsError, resolvedCommits == nil ? "Could not refresh commits. Refresh to try again." : nil)
        let githubRepositoryChanged = githubRepository != resolvedGitHubRemote
        publish(\.repository, resolvedSnapshot) { $0.hasSameContent(as: $1) }
        if repositoryFingerprint != resolvedFingerprint { reviewGeneration = UUID() }
        publish(\.changeRevision, resolvedRevision)
        if let review, review.fingerprint != resolvedFingerprint {
            self.review = nil
            reviewedFileIDs = []
        }
        publish(\.githubRepository, resolvedGitHubRemote)
        let changesDiffer = !Self.sameChanges(changes, resolvedChanges)
        if changesDiffer { changes = resolvedChanges }
        publish(\.sourceControlError, resolvedChanges.error)
        applyWorktreeRegistration(
            path: path, isGit: resolvedWorktrees.isGit || resolvedSnapshot.isGitRepository,
            listing: resolvedWorktrees.listing, fallbackListing: self.worktrees, fresh: fresh,
            changesDiffer: changesDiffer)
        publish(\.branches, resolvedBranches)
        if githubRepositoryChanged {
            githubPullRequests = []
            githubError = nil
            hasLoadedGitHub = false
        }
        DebugLog.writeDiagnostic(
            "repository.workflow refreshed path=\(resolvedSnapshot.path.isEmpty ? "empty" : URL(fileURLWithPath: resolvedSnapshot.path).lastPathComponent) branch=\(resolvedSnapshot.branch) changed=\(resolvedSnapshot.changedFiles) git=\(resolvedSnapshot.isGitRepository)"
        )
        control.setDevelopmentContextProjection(resolvedSnapshot)
        if let resolvedFingerprint { watchedFingerprints[resolvedSnapshot.repositoryID] = resolvedFingerprint }
        publish(\.isRefreshing, false)
        updateBaselineStatus(
            preferences: preferences, repositoryID: resolvedSnapshot.repositoryID, fingerprint: resolvedFingerprint)
        updateWatchState(preferences: preferences)

        // Load GitHub data as part of the repository refresh. Previously the
        // Source Control view could resolve and display the remote while
        // remaining permanently in `.notLoaded` until the user discovered the
        // small refresh icon in the header. Keep the explicit refresh button,
        // but make the first load automatic and surface auth/network errors in
        // the same view.
        if resolvedGitHubRemote != nil && !isMutatingSourceControl {
            await refreshGitHub()
        }
    }

    private func applyWorktreeRegistration(
        path: String, isGit: Bool, listing: [RepositoryWorktreeSummary]?,
        fallbackListing: [RepositoryWorktreeSummary] = [], fresh: Bool = false, changesDiffer: Bool = false
    ) {
        let unavailable = listing == nil
        let registrationChanged = registeredPath != path || worktreesUnavailable != unavailable
        let visibleListing = listing ?? fallbackListing
        let listingChanged = !Self.sameWorktrees(worktrees, visibleListing)
        if listingChanged { worktrees = visibleListing }
        publish(\.worktreesUnavailable, unavailable)
        if isGit { publish(\.registeredGitPath, path) }
        publish(\.registeredPath, path)
        if fresh || registrationChanged || listingChanged || changesDiffer {
            worktreeBadgeRefresh.invalidate(fresh: fresh)
        }
    }

    func refreshGitHub(client: GitHubCodeHostClient = GitHubCodeHostService()) async {
        guard let githubRepository else { return }
        let requestedRepository = githubRepository
        let requestedGeneration = generation
        guard !isSigningOutGitHub else { return }
        let refreshID = UUID()
        githubRefreshID = refreshID
        githubMetadataTask?.cancel()
        isRefreshingGitHub = true
        defer {
            if refreshID == githubRefreshID {
                isRefreshingGitHub = false
                githubMetadataTask = nil
            }
        }
        let result = await client.pullRequests(for: requestedRepository)
        guard !Task.isCancelled, refreshID == githubRefreshID,
            Self.acceptsGitHubRefresh(
                requestedRepository: requestedRepository, currentRepository: githubRepository,
                requestedGeneration: requestedGeneration, currentGeneration: generation)
        else { return }
        switch result {
        case .success(let pullRequests):
            githubPullRequests = pullRequests
            githubError = nil
            hasLoadedGitHub = true
            githubAuthenticationNotice = nil
            githubAuthenticationCode = nil
            // Only the five visible rows display file count and mergeability.
            let task = Task {
                await withTaskGroup(of: (Int, GitHubPullRequestSummary).self) { group in
                    for (index, row) in pullRequests.prefix(5).enumerated() {
                        group.addTask { (index, await client.metadata(for: row, repository: requestedRepository)) }
                    }
                    var rows = pullRequests
                    for await (index, row) in group { rows[index] = row }
                    return rows
                }
            }
            githubMetadataTask = task
            let rows = await withTaskCancellationHandler {
                await task.value
            } onCancel: {
                task.cancel()
            }
            guard !task.isCancelled, refreshID == githubRefreshID, requestedGeneration == generation,
                requestedRepository == githubRepository, rows != githubPullRequests
            else { return }
            githubPullRequests = rows
        case .failure(let error):
            githubError = error
            // A completed device login should never leave its transient
            // notice/code rendered after the follow-up request fails. Keep
            // the error state authoritative so the view can offer a retry.
            if !isAuthenticatingGitHub {
                githubAuthenticationNotice = nil
                githubAuthenticationCode = nil
            }
        }
    }

    /// Starts GitHub CLI's device/browser login from the Dock. The CLI owns
    /// OAuth and its secure credential storage; Dock only waits for completion
    /// and then retries the read-only PR request.
    func authenticateGitHub() {
        guard !isAuthenticatingGitHub, !isSigningOutGitHub else { return }
        isAuthenticatingGitHub = true
        githubAuthenticationNotice = nil
        githubAuthenticationCode = nil
        githubAuthenticationOutput = ""
        guard let executable = githubCLIExecutable else {
            isAuthenticatingGitHub = false
            githubAuthenticationNotice = "GitHub CLI was not found."
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["auth", "login", "--hostname", "github.com", "--git-protocol", "https", "--web"]
        var environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        environment["HOME"] = home
        environment["GH_CONFIG_DIR"] = environment["GH_CONFIG_DIR"] ?? "\(home)/.config/gh"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = outputPipe
        outputPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            let output = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async {
                guard let self, self.githubAuthenticationProcess != nil else { return }
                self.githubAuthenticationOutput.append(output)
                self.openGitHubDevicePageIfPresent()
            }
        }
        process.terminationHandler = { [weak self] completed in
            DispatchQueue.main.async {
                guard let self, self.githubAuthenticationProcess === completed else { return }
                outputPipe.fileHandleForReading.readabilityHandler = nil
                self.openGitHubDevicePageIfPresent()
                self.githubAuthenticationProcess = nil
                self.isAuthenticatingGitHub = false
                if completed.terminationStatus == 0 {
                    // Drop the pre-auth unauthorized state immediately. The
                    // refresh below will replace it with either available PR
                    // data or a precise network/API error.
                    self.githubError = nil
                    self.hasLoadedGitHub = false
                    self.githubAuthenticationCode = nil
                    self.githubAuthenticationNotice = "GitHub connected. Refreshing pull requests…"
                    Task { await self.refreshGitHub() }
                } else {
                    self.githubAuthenticationNotice = "GitHub sign-in was not completed. Try again when ready."
                }
            }
        }
        do {
            try process.run()
            githubAuthenticationProcess = process
            // `gh auth login --web` waits for browser confirmation. The Dock
            // must stay responsive while that happens; the completion handler
            // performs the refresh once the CLI finishes.
            githubAuthenticationNotice = "Finish signing in in your browser. This panel will refresh automatically."
        } catch {
            isAuthenticatingGitHub = false
            githubAuthenticationNotice = "Could not open GitHub sign-in."
        }
    }

    /// Clears the account cached by GitHub CLI, then starts a clean device
    /// login. This is intentionally explicit: it lets someone switch GitHub
    /// accounts without leaving the Dock or hunting for a terminal command.
    func resetGitHubAuthentication() {
        signOutGitHub(thenAuthenticate: true)
    }

    /// Signs the current GitHub CLI account out while preserving local Git
    /// repository state. The next sign-in can select a different account.
    func signOutGitHub() {
        signOutGitHub(thenAuthenticate: false)
    }

    private func signOutGitHub(thenAuthenticate: Bool) {
        guard !isAuthenticatingGitHub, !isSigningOutGitHub else { return }
        guard let executable = githubCLIExecutable else {
            githubAuthenticationNotice = "GitHub CLI was not found."
            return
        }

        githubRefreshID = UUID()
        githubMetadataTask?.cancel()
        isRefreshingGitHub = false
        isSigningOutGitHub = true
        authenticateAfterGitHubSignOut = thenAuthenticate
        githubAuthenticationNotice =
            thenAuthenticate ? "Signing out before a clean GitHub sign-in…" : "Signing out of GitHub…"
        githubAuthenticationCode = nil

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["auth", "logout", "--hostname", "github.com"]
        process.environment = githubCLIEnvironment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] completed in
            DispatchQueue.main.async {
                guard let self, self.githubSignOutProcess === completed else { return }
                let shouldAuthenticate = self.authenticateAfterGitHubSignOut
                self.githubSignOutProcess = nil
                self.authenticateAfterGitHubSignOut = false
                self.isSigningOutGitHub = false
                self.githubPullRequests = []
                self.githubError = nil
                self.hasLoadedGitHub = false
                self.githubAuthenticationCode = nil
                self.githubAuthenticationOutput = ""
                if shouldAuthenticate {
                    self.githubAuthenticationNotice = "Opening a clean GitHub sign-in…"
                    self.authenticateGitHub()
                } else {
                    self.githubAuthenticationNotice =
                        completed.terminationStatus == 0 ? "GitHub signed out." : "No GitHub session was stored."
                }
            }
        }
        do {
            try process.run()
            githubSignOutProcess = process
        } catch {
            isSigningOutGitHub = false
            authenticateAfterGitHubSignOut = false
            githubAuthenticationNotice = "Could not sign out of GitHub."
        }
    }

    private var githubCLIExecutable: String? {
        ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"].first(where: {
            FileManager.default.isExecutableFile(atPath: $0)
        })
    }

    private var githubCLIEnvironment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        environment["HOME"] = home
        environment["GH_CONFIG_DIR"] = environment["GH_CONFIG_DIR"] ?? "\(home)/.config/gh"
        return environment
    }

    private func openGitHubDevicePageIfPresent() {
        let tokens =
            githubAuthenticationOutput
            .split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\r" || $0 == "\t" })
            .map(String.init)

        // gh can stream the label and value in separate chunks (and the
        // label may be followed by words such as “in” or “browser”). Search
        // every token for the device-code shape instead of assuming the next
        // token is the value.
        if let candidate =
            tokens
            .map({ $0.trimmingCharacters(in: .punctuationCharacters) })
            .first(where: {
                let parts = $0.split(separator: "-", omittingEmptySubsequences: true)
                // GitHub device codes are exactly four alphanumeric
                // characters, a hyphen, then four more characters. This
                // excludes prose such as “one-time” from being displayed as
                // the code.
                return parts.count == 2
                    && parts.allSatisfy { part in
                        part.count == 4 && part.allSatisfy { $0.isLetter || $0.isNumber }
                    }
            })
        {
            githubAuthenticationCode = candidate
            githubAuthenticationNotice = "Enter this code in the GitHub browser window."
        }

        let candidates =
            githubAuthenticationOutput
            .split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\r" || $0 == "\t" })
            .map(String.init)
        guard
            let rawURL = candidates.first(where: {
                ($0.hasPrefix("https://github.com/") || $0.hasPrefix("http://github.com/"))
                    && ($0.contains("/login/device") || $0.contains("/login/oauth"))
            }), let url = URL(string: rawURL.trimmingCharacters(in: .punctuationCharacters))
        else { return }
        ExternalOpen.open(url)
        if githubAuthenticationCode == nil {
            githubAuthenticationNotice = "GitHub sign-in opened in your browser. Finish the device verification there."
        }
    }

    nonisolated static func acceptsGitHubRefresh(
        requestedRepository: GitHubRepositoryReference, currentRepository: GitHubRepositoryReference?,
        requestedGeneration: UUID, currentGeneration: UUID
    ) -> Bool {
        requestedGeneration == currentGeneration && requestedRepository == currentRepository
    }

    var githubIntegrationState: GitHubIntegrationState {
        GitHubIntegrationPresentation.state(
            repository: githubRepository, hasLoaded: hasLoadedGitHub, error: githubError)
    }

    func switchBranch(_ branch: String, preferences: CommandCenterPreferencesStore, control: ControlCenterModel) async
        -> Bool
    {
        guard let path = activePath, repository.isGitRepository, !isMutatingSourceControl else { return false }
        isRefreshing = true
        defer { isRefreshing = false }
        let result = await RepositoryService.switchBranch(path: path, branch: branch)
        guard result.success else {
            error = result.error
            DockActionErrorCenter.shared.report(
                "Could not switch branch", message: result.error ?? "Git rejected the branch change.")
            return false
        }
        await refresh(preferences: preferences, control: control)
        return true
    }

    func applySourceControl(_ action: RepositorySourceControlAction, path: String, refresh: () async -> Void) async
        -> Bool
    {
        guard !isMutatingSourceControl, !isRefreshing, activePath == path, repository.path == path,
            repository.isGitRepository, changes?.error == nil
        else { return false }
        isMutatingSourceControl = true
        sourceControlError = nil
        defer { isMutatingSourceControl = false }
        let failure = await RepositoryService.applySourceControl(action, path: path)
        guard activePath == path else { return failure == nil }
        sourceControlError = failure
        if let failure { DockActionErrorCenter.shared.report("Source control action failed", message: failure) }
        await refresh()
        return failure == nil
    }

    func runReview(preferences: CommandCenterPreferencesStore) async {
        preferencesStore = preferences
        guard let path = activePath else { return }
        let token = UUID()
        reviewGeneration = token
        let result = await RepositoryService.review(path: path)
        guard !Task.isCancelled, token == reviewGeneration, path == activePath, let result else { return }
        review = result
        reviewedFileIDs = []
        watchedFingerprints[result.repositoryID] = result.fingerprint
        updateBaselineStatus(
            preferences: preferences, repositoryID: result.repositoryID, fingerprint: result.fingerprint)
    }

    var canSaveReviewBaseline: Bool {
        Self.canSaveBaseline(review: review, reviewedFileIDs: reviewedFileIDs)
    }

    static func canSaveBaseline(review: RepositoryReviewSnapshot?, reviewedFileIDs: Set<String>) -> Bool {
        guard let review else { return false }
        return Set(review.files.map(\.id)).isSubset(of: reviewedFileIDs)
    }

    func isReviewed(_ file: RepositoryFileChange) -> Bool { reviewedFileIDs.contains(file.id) }

    func isReviewCovered(_ file: RepositoryFileChange) -> Bool {
        review?.files.contains(where: { $0.id == file.id }) == true
    }

    func toggleReviewed(_ file: RepositoryFileChange) {
        if reviewedFileIDs.contains(file.id) {
            reviewedFileIDs.remove(file.id)
        } else {
            reviewedFileIDs.insert(file.id)
        }
    }

    func saveReviewBaseline(preferences: CommandCenterPreferencesStore, acknowledgedFindingIDs: [String]) {
        guard let review, canSaveReviewBaseline else { return }
        preferences.saveBaseline(
            RepositoryReviewBaseline(
                repositoryID: review.repositoryID, headRevision: review.headRevision, fingerprint: review.fingerprint,
                acknowledgedFindingIDs: acknowledgedFindingIDs, completeness: review.completeness))
        updateBaselineStatus(
            preferences: preferences, repositoryID: review.repositoryID, fingerprint: review.fingerprint)
        updateWatchState(preferences: preferences)
    }

    func toggleWatching(preferences: CommandCenterPreferencesStore, control: ControlCenterModel) {
        guard repository.isGitRepository else { return }
        preferences.toggleWatchingRepository(repository.repositoryID)
        syncWatchers(preferences: preferences, control: control)
    }

    func syncWatchers(preferences: CommandCenterPreferencesStore, control: ControlCenterModel) {
        preferencesStore = preferences
        notificationsEnabled = preferences.repositoryNotificationsEnabled
        let desired = Self.watchPaths(ids: preferences.watchedRepositoryIDs, active: repository)
        updateWatchState(preferences: preferences)
        guard desired != watchedPaths else { return }
        watchGeneration = UUID()
        for task in debounceTasks.values { task.cancel() }
        debounceTasks = [:]
        pendingWatchChanges = [:]
        watchedFingerprints = watchedFingerprints.filter { key, _ in
            desired[key].map { $0 == watchedPaths[key] } ?? false
        }
        watchedRevisions = watchedRevisions.filter { key, _ in
            desired[key].map { $0 == watchedPaths[key] } ?? false
        }
        watchedPaths = desired
        watcher.synchronize(desired)
        if let repositoryFingerprint, desired[repository.repositoryID] == repository.path {
            watchedFingerprints[repository.repositoryID] = repositoryFingerprint
        }
        let token = watchGeneration
        for (id, path) in desired where watchedFingerprints[id] == nil {
            Task { [weak self] in
                let changes = await RepositoryService.changeSnapshot(path: path)
                guard let revision = await RepositoryService.changeRevision(path: path, changes: changes) else {
                    return
                }
                await MainActor.run {
                    guard let self, token == self.watchGeneration, self.watchedPaths[id] == path,
                        self.watchedFingerprints[id] == nil
                    else { return }
                    self.watchedFingerprints[id] = revision.fingerprint
                    self.watchedRevisions[id] = RepositoryWatchRevision(changes: changes, revision: revision)
                }
            }
        }
    }

    static func watchPaths(ids: [String], active: RepositorySnapshot) -> [String: String] {
        var paths = Dictionary(ids.map { ($0, $0) }, uniquingKeysWith: { first, _ in first })
        if active.isGitRepository, paths[active.repositoryID] != nil {
            paths[active.repositoryID] = active.path
        }
        return paths
    }

    func setRepositoryNotificationsEnabled(_ enabled: Bool) { notificationsEnabled = enabled }

    private func receivedFilesystemEvent(repositoryID id: String, change: RepositoryWatchService.Change) {
        guard watchedPaths[id] != nil else { return }
        pendingWatchChanges[id] = pendingWatchChanges[id].map { $0.merging(change) } ?? change
        let token = watchGeneration
        debounceTasks[id]?.cancel()
        debounceTasks[id] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled, let self, let path = self.watchedPaths[id] else { return }
            // Keep the batch pending while checking ignores, so cancellation cannot lose a real edit.
            let ignored: Bool
            if case .files(let files) = self.pendingWatchChanges[id] {
                ignored = await RepositoryService.watchPathsAreIgnored(files, in: path)
            } else {
                ignored = false
            }
            guard !Task.isCancelled, token == self.watchGeneration else { return }
            if !ignored {
                let paths: Set<String>?
                if case .files(let files) = self.pendingWatchChanges[id] { paths = files } else { paths = nil }
                await self.refreshWatchedRepository(id, watchToken: token, changedPaths: paths)
            }
            guard !Task.isCancelled, token == self.watchGeneration else { return }
            self.pendingWatchChanges[id] = nil
            self.debounceTasks[id] = nil
        }
    }

    private func refreshWatchedRepository(_ id: String, watchToken: UUID, changedPaths: Set<String>?) async {
        guard let path = watchedPaths[id] else { return }
        let priorRevision = watchedRevisions[id].flatMap {
            $0.revision.fingerprint == watchedFingerprints[id] ? $0 : nil
        }
        let changes = await RepositoryService.changeSnapshot(path: path)
        let revision = await RepositoryService.changeRevision(
            path: path, changes: changes, previous: priorRevision, changedPaths: changedPaths)
        guard !Task.isCancelled, watchToken == watchGeneration, watchedPaths[id] == path, let revision else {
            return
        }
        let fingerprint = revision.fingerprint
        watchedRevisions[id] = RepositoryWatchRevision(changes: changes, revision: revision)
        guard let prior = watchedFingerprints[id] else {
            watchedFingerprints[id] = fingerprint
            return
        }
        guard prior != fingerprint else { return }
        if id == repository.repositoryID, activePath == path {
            let capturedGeneration = generation
            let snapshot = await RepositoryService.inspect(path: path, changes: changes)
            guard !Task.isCancelled, watchToken == watchGeneration, watchedPaths[id] == path else { return }
            if capturedGeneration == generation, activePath == path {
                publish(\.repository, snapshot) { $0.hasSameContent(as: $1) }
                publish(\.changeRevision, revision)
                publish(\.changes, changes, unchangedWhen: Self.sameChanges)
                if review?.fingerprint != fingerprint {
                    reviewGeneration = UUID()
                    publish(\.review, nil)
                    publish(\.reviewedFileIDs, [])
                }
            }
        }
        watchedFingerprints[id] = fingerprint
        let notice = RepositoryChangeNotice(
            repositoryID: id, displayName: URL(fileURLWithPath: path).lastPathComponent,
            changedFiles: changes.changedFiles, createdAt: .now)
        // One publication, not three.
        notices = Array(([notice] + notices.filter { $0.repositoryID != id }).prefix(20))
        if id == repository.repositoryID, let preferencesStore {
            updateBaselineStatus(preferences: preferencesStore, repositoryID: id, fingerprint: fingerprint)
            updateWatchState(preferences: preferencesStore)
        }
        let interruption = HermNotice(
            kind: .information, source: .repository, profileID: nil,
            sourceID: id, eventID: "\(fingerprint):\(notice.createdAt.timeIntervalSince1970)")
        _ = interruptionCoordinator?.admit(interruption, channel: .record)
        if notificationsEnabled, HermesAppRuntime.supportsUserNotifications,
            UserDefaults.standard.double(forKey: HermNotificationPreferences.snoozeKey) <= Date().timeIntervalSince1970,
            interruptionCoordinator?.admit(interruption, channel: .system) != false
        {
            let content = UNMutableNotificationContent()
            content.filterCriteria = ControlTowerNotificationPolicy.focusCriteria(for: interruption)
            content.title = "Repository changed"
            content.sound = HermNotificationPreferences.sound(defaults: .standard)
            content.categoryIdentifier = HermNotificationAction.activityCategory
            content.body = "\(notice.displayName): \(notice.changedFiles) changed files"
            content.userInfo = ["repository_id": id]
            try? await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: "hermes.repository.\(id)", content: content, trigger: nil))
        }
    }

    /// Assigns only a changed value: `@Published` fires on every assignment.
    private func publish<Value: Equatable>(
        _ keyPath: ReferenceWritableKeyPath<DeveloperWorkflowModel, Value>, _ value: Value
    ) {
        publish(keyPath, value, unchangedWhen: ==)
    }

    private static func sameChanges(_ lhs: RepositoryChangeSnapshot?, _ rhs: RepositoryChangeSnapshot?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case (let lhs?, let rhs?): lhs.hasSameContent(as: rhs)
        default: false
        }
    }

    private static func sameWorktrees(_ lhs: [RepositoryWorktreeSummary], _ rhs: [RepositoryWorktreeSummary]) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.hasSameContent(as: $1) }
    }

    private func publish<Value>(
        _ keyPath: ReferenceWritableKeyPath<DeveloperWorkflowModel, Value>, _ value: Value,
        unchangedWhen isUnchanged: (Value, Value) -> Bool
    ) {
        if !isUnchanged(self[keyPath: keyPath], value) { self[keyPath: keyPath] = value }
    }

    private func updateBaselineStatus(
        preferences: CommandCenterPreferencesStore?, repositoryID: String, fingerprint: String?
    ) {
        guard let preferences else { return }
        let status = RepositoryReviewBaselineStatus.make(
            baseline: preferences.baseline(for: repositoryID), fingerprint: fingerprint)
        if baselineStatus != status { baselineStatus = status }
    }

    private func updateWatchState(preferences: CommandCenterPreferencesStore) {
        let state: RepositoryWatchState
        if !repository.isGitRepository || !preferences.isWatchingRepository(repository.repositoryID) {
            state = .inactive
        } else if case .stale = baselineStatus {
            state = .stale("Review baseline is stale.")
        } else {
            state = .watching
        }
        // Every watcher refresh lands here; an unchanged state must not publish.
        if watchState != state { watchState = state }
    }

    func handoffPrompt(focus: String, verification: VerificationSummary?, review: RepositoryReviewSnapshot?) -> String {
        let scope = verification?.evidence?.scope ?? "unknown"
        let reviewSummary =
            review.map {
                "\($0.blockerCount) blockers, \($0.warningCount) warnings, \($0.completeness.rawValue) coverage"
            } ?? "not run"
        return """
            Create a concise Markdown handoff for this active Hermes session. Do not edit files, create tasks, commits, branches, or messages. Report unknown information honestly. Include sections: Work completed; Important decisions; Files changed; Verification evidence (scope: \(scope)); Unresolved findings; Running work; Recommended next actions. Local review summary: \(reviewSummary). Focus: \(focus.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "general handoff" : focus).
            """
    }
}
