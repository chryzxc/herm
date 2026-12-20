import Combine
import Foundation
import SwiftUI

@MainActor
final class PullRequestCenterModel: ObservableObject {
    let api: PullRequestCenterAPI
    let details: PullRequestDetailStore
    private var detailChanges: AnyCancellable?
    private var recordIndex: [String: Int] = [:]
    private let mutationExecutor: any PullRequestMutationExecuting
    private var statusVersions: [String: UUID] = [:]
    private var summaryTasks: [String: Task<PullRequestRecord?, Never>] = [:]
    private(set) var records: [PullRequestRecord] {
        get { storedRecords }
        set { storedRecords = newValue.map { $0.retainingMergedState(from: details.records[$0.id]) } }
    }
    var recordUpdates: AnyPublisher<[PullRequestRecord], Never> { $storedRecords.eraseToAnyPublisher() }
    @Published private var storedRecords: [PullRequestRecord] = [] {
        didSet {
            visibleCache = nil
            let previousIndex = recordIndex
            recordIndex = Dictionary(
                storedRecords.enumerated().lazy.map { ($0.element.id, $0.offset) },
                uniquingKeysWith: { first, _ in first })
            guard hasLoaded else { return }
            var changed = changedIDs
            for row in storedRecords where row.id != selectedID {
                if let index = previousIndex[row.id], let old = oldValue[index].updatedAt,
                    let updated = row.updatedAt, updated > old
                {
                    changed.insert(row.id)
                }
            }
            if changed.count != changedIDs.count { changedIDs = changed }
        }
    }
    @Published private(set) var changedIDs = Set<String>()
    var filesByID: [String: [PullRequestFile]] {
        get { details.files }
        set { details.files = newValue }
    }
    var commentsByID: [String: [PullRequestComment]] {
        get { details.comments }
        set { details.comments = newValue }
    }
    var commitsByID: [String: [PullRequestCommit]] {
        get { details.commits }
        set { details.commits = newValue }
    }
    var eventsByID: [String: [PullRequestEvent]] {
        get { details.events }
        set { details.events = newValue }
    }
    @Published private(set) var isRefreshing = false
    @Published private(set) var hasLoaded = false
    @Published private(set) var loadingDetailIDs = Set<String>()
    @Published private(set) var isPostingComment = false
    @Published private(set) var isUpdatingStatus = false
    @Published private(set) var updatingStatusID: String?
    @Published private(set) var accessRequirement: GitHubAccessRequirement?
    @Published private var workspaceOrDetailErrorMessage: String?
    @Published private var scopedIndexErrorMessage: String?
    private(set) var errorMessage: String? {
        get { scopedIndexErrorMessage ?? workspaceOrDetailErrorMessage }
        set { workspaceOrDetailErrorMessage = newValue }
    }
    @Published private(set) var scopedRepositoryPath: String?
    private var scopedRepositoryID: String?
    @Published private(set) var failedRepositories: [String] = []
    @Published private(set) var viewerLogin: String? { didSet { visibleCache = nil } }
    @Published var filter: PullRequestFilter = .all { didSet { visibleCache = nil } }
    @Published var query = "" { didSet { visibleCache = nil } }
    var commentDrafts: [String: String] {
        get { details.drafts }
        set { details.drafts = newValue }
    }
    @Published var selectedID: String? {
        didSet {
            if let selectedID {
                if changedIDs.contains(selectedID) { changedIDs.remove(selectedID) }
                if filesByID[selectedID] != nil { details.retainPayload(for: selectedID) }
            }
        }
    }
    @Published var browsing = GitHubBrowseOptions() { didSet { visibleCache = nil } }
    private enum ListCoverage {
        case search(String)
        case repository
    }
    @Published private var listCoverage: ListCoverage?
    var coverage: String? {
        switch listCoverage {
        case .search(let label): label
        case .repository: "Open pull request list is incomplete."
        case nil: nil
        }
    }
    var hasPartialRepositoryCoverage: Bool {
        if case .repository? = listCoverage { return true }
        return false
    }
    var listWarning: String? {
        let warnings = [
            hasPartialRepositoryCoverage ? coverage : nil, scopedIndexErrorMessage, workspaceOrDetailErrorMessage,
        ]
        .compactMap { $0 }
        return warnings.isEmpty ? nil : warnings.joined(separator: " ")
    }
    @Published private(set) var repositories: [GitHubRepositoryReference] = []
    private var generation = UUID()
    private var detailNeedsRefresh = Set<String>()
    private var visibleCache: [PullRequestRecord]?

    func review(for record: PullRequestRecord) -> PullRequestReviewModel {
        if let existing = details.reviews[record.id] { return existing }
        let model = PullRequestReviewModel(client: api.client)
        details.reviews[record.id] = model
        return model
    }

    init(
        api: PullRequestCenterAPI = PullRequestCenterAPI(), mutationExecutor: (any PullRequestMutationExecuting)? = nil,
        details: PullRequestDetailStore? = nil
    ) {
        self.api = api
        self.details = details ?? PullRequestDetailStore()
        self.mutationExecutor = mutationExecutor ?? api
        detailChanges = self.details.changes.sink { [weak self] change in self?.refreshDetails(change) }
    }

    private func refreshDetails(_ change: PullRequestDetailStore.Change) {
        switch change {
        case .details(let ids):
            if let selectedID, ids.contains(selectedID) { objectWillChange.send() }
        case .records(let ids):
            var next: [PullRequestRecord]?
            for id in ids {
                guard let index = recordIndex[id], var updated = details.records[id] else { continue }
                let current = records[index]
                guard (updated.refreshedAt ?? .distantPast) >= (current.refreshedAt ?? .distantPast) else { continue }
                updated.localPath = current.localPath
                guard updated != current else { continue }
                if next == nil { next = records }
                next?[index] = updated
            }
            if let next { records = next } else if let selectedID, ids.contains(selectedID) { objectWillChange.send() }
        }
    }

    var isLoadingDetail: Bool { !loadingDetailIDs.isEmpty }
    func isLoadingDetail(for id: String) -> Bool { loadingDetailIDs.contains(id) }
    var selected: PullRequestRecord? {
        guard let selectedID, let index = recordIndex[selectedID] else { return nil }
        let row = storedRecords[index]
        if var cached = details.records[row.id],
            cached.mergedAt != nil
                || ((cached.updatedAt ?? .distantPast) >= (row.updatedAt ?? .distantPast)
                    && (row.headRevision == nil || cached.headRevision == row.headRevision))
        {
            cached.localPath = row.localPath
            return cached
        }
        return row
    }
    var isInitialLoad: Bool { isRefreshing && records.isEmpty }

    @discardableResult
    func beginDetailLoad(for id: String) -> Bool {
        guard !id.isEmpty, !loadingDetailIDs.contains(id) else { return false }
        loadingDetailIDs.insert(id)
        return true
    }

    func finishDetailLoad(for id: String) {
        loadingDetailIDs.remove(id)
    }
    var visible: [PullRequestRecord] {
        if let visibleCache { return visibleCache }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let visible = records.filter { item in
            let matchesFilter: Bool
            switch filter {
            case .merged: matchesFilter = item.mergedAt != nil
            case _ where item.mergedAt != nil && browsing.state == .open: matchesFilter = false
            case .all: matchesFilter = true
            case .authored:
                matchesFilter = viewerLogin.map { item.author.caseInsensitiveCompare($0) == .orderedSame } ?? false
            case .reviewing:
                matchesFilter =
                    viewerLogin.map { login in
                        item.requestedReviewers.contains { $0.caseInsensitiveCompare(login) == .orderedSame }
                    } ?? false
            }
            guard matchesFilter else { return false }
            guard !needle.isEmpty else { return true }
            return [
                item.title, item.repository.id, item.author, item.body, item.labels.joined(separator: " "),
                item.headBranch, item.baseBranch, "#\(item.number)",
            ].joined(separator: " ").lowercased().contains(needle)
        }.sorted { lhs, rhs in
            switch browsing.sort {
            case .updated: (lhs.updatedAt ?? .distantPast) > (rhs.updatedAt ?? .distantPast)
            case .oldest: (lhs.updatedAt ?? .distantPast) < (rhs.updatedAt ?? .distantPast)
            case .newest: (lhs.createdAt ?? .distantPast) > (rhs.createdAt ?? .distantPast)
            }
        }
        visibleCache = visible
        return visible
    }

    func refresh(projects: [ProjectSummary]) async {
        guard !Task.isCancelled, !isRefreshing else { return }
        let paths = Array(Set(projects.filter(\.isRenderableProject).map(\.name))).filter { !$0.isEmpty }
        let token = UUID()
        generation = token
        isRefreshing = true
        errorMessage = nil
        failedRepositories = []
        defer { if token == generation { isRefreshing = false } }
        resetSummaryCache()
        loadingDetailIDs.removeAll()
        // Resolve the viewer while local git remotes are being read.
        async let viewerLookup = api.client.viewerLogin()
        let remotes = await RepositoryService.githubRemotes(paths: paths)
        let viewerResult = await viewerLookup
        let viewer = try? viewerResult.get()
        guard token == generation, !Task.isCancelled else { return }
        let localPaths = Dictionary(remotes.map { ($0.1.id, $0.0) }, uniquingKeysWith: { first, _ in first })
        if case .failure(let error) = viewerResult {
            accessRequirement = GitHubAccessRequirement(error: error)
        } else {
            accessRequirement = nil
        }
        viewerLogin = viewer
        repositories = Array(Set(remotes.map { $0.1 } + records.map(\.repository))).sorted { $0.id < $1.id }
        if browsing.usesCustomQuery {
            do {
                let page = try await api.searchPage(
                    browsing.query(kind: .pullRequest, viewer: viewer), localPaths: localPaths)
                guard token == generation, !Task.isCancelled else { return }
                records = page.items
                listCoverage = page.coverage.label.map(ListCoverage.search)
                hasLoaded = true
                repairSelection()
            } catch {
                if token == generation {
                    accessRequirement = GitHubAccessRequirement(error: error)
                    errorMessage = error.localizedDescription
                }
            }
            return
        }

        // The PR center is account-scoped, rather than scoped to whichever
        // Hermes project happens to be selected. Search GitHub for authored
        // and requested-review PRs so repositories that are not attached
        // locally still appear in the workspace.
        if let viewer {
            let global: Result<GitHubPage<PullRequestRecord>, Error>
            do { global = .success(try await api.workPage(viewer: viewer, localPaths: localPaths)) } catch {
                global = .failure(error)
            }
            guard token == generation, !Task.isCancelled else { return }
            switch global {
            case .success(let page):
                let rows = page.items
                listCoverage = page.coverage.label.map(ListCoverage.search)
                // Row metadata is loaded as the lazy list reveals each PR.
                records = rows.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
                if let selectedID { detailNeedsRefresh.insert(selectedID) }
                failedRepositories = []
                errorMessage = nil
                repairSelection()
                hasLoaded = true
                return
            case .failure(let error):
                accessRequirement = GitHubAccessRequirement(error: error)
                // Keep the attached-repository path as a useful fallback if
                // GitHub search is temporarily rate-limited or unavailable.
                errorMessage = "GitHub account search failed. Showing attached repositories."
            }
        } else if remotes.isEmpty {
            errorMessage =
                paths.isEmpty
                ? "No Hermes projects are attached and GitHub sign-in is unavailable."
                : "GitHub sign-in is required to load your pull requests."
            return
        }

        guard !remotes.isEmpty else {
            errorMessage = "No attached repositories were available and GitHub account search failed."
            return
        }
        let results = await withTaskGroup(
            of: Result<GitHubPage<PullRequestRecord>, PullRequestCenterFailure>.self,
            returning: [Result<GitHubPage<PullRequestRecord>, PullRequestCenterFailure>].self
        ) { group in
            for (path, remote) in remotes {
                group.addTask { [api] in await api.index(repository: remote, localPath: path) }
            }
            var output: [Result<GitHubPage<PullRequestRecord>, PullRequestCenterFailure>] = []
            for await result in group { output.append(result) }
            return output
        }
        guard token == generation, !Task.isCancelled else { return }
        var fresh: [PullRequestRecord] = []
        var failures: [String] = []
        var partial = false
        for result in results {
            switch result {
            case .success(let page):
                fresh += page.items
                partial = partial || page.coverage.partial
            case .failure(let failure): failures.append(failure.repository)
            }
        }
        if !fresh.isEmpty || failures.isEmpty { listCoverage = partial ? .repository : nil }
        if !fresh.isEmpty {
            records = fresh.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
            if let selectedID { detailNeedsRefresh.insert(selectedID) }
        }
        failedRepositories = failures
        if fresh.isEmpty && !failures.isEmpty {
            errorMessage = "GitHub could not load pull requests. Check your GitHub sign-in or try again."
        }
        if failures.isEmpty { hasLoaded = true }
        if fresh.isEmpty && failures.isEmpty {
            records = []
        }
        repairSelection()
    }

    /// Session-scoped refresh: loads only the pull requests of one local
    /// repository path, without the account-wide GitHub search that the
    /// pull-request workspace performs.
    func refreshScoped(repositoryPath: String) async {
        guard !Task.isCancelled else { return }
        if scopedRepositoryPath != repositoryPath {
            resetScopedProjection()
            scopedRepositoryPath = repositoryPath
            scopedRepositoryID = nil
        }
        let token = UUID()
        generation = token
        isRefreshing = true
        scopedIndexErrorMessage = nil
        errorMessage = nil
        failedRepositories = []
        defer { if token == generation { isRefreshing = false } }
        resetSummaryCache()
        loadingDetailIDs.removeAll()
        let remote = await RepositoryService.githubRemote(path: repositoryPath)
        guard token == generation, !Task.isCancelled else { return }
        if remote == nil || (scopedRepositoryID != nil && scopedRepositoryID != remote?.id.lowercased()) {
            resetScopedProjection()
        }
        scopedRepositoryID = remote?.id.lowercased()
        guard let remote else {
            errorMessage = "This session's repository has no GitHub remote."
            return
        }
        async let viewerLookup = api.viewer()
        async let indexLookup = api.index(repository: remote, localPath: repositoryPath)
        let since = api.mergedLookbackDate
        async let mergedLookup = try? api.searchPage(
            "is:pr is:merged repo:\(remote.id) merged:>=\(since)", localPaths: [remote.id: repositoryPath])
        let (viewer, result, merged) = await (viewerLookup, indexLookup, mergedLookup)
        guard token == generation, !Task.isCancelled else { return }
        viewerLogin = viewer
        switch result {
        case .success(let page):
            hasLoaded = true
            listCoverage = page.coverage.partial ? .repository : nil
            let unique = Dictionary(
                (page.items + (merged?.items ?? [])).map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
            records = unique.values.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
            failedRepositories = []
            errorMessage =
                merged == nil
                ? "Open results loaded; recent merged history is unavailable."
                : (merged?.coverage.partial == true ? merged?.coverage.label : nil)
        case .failure:
            failedRepositories = [remote.id]
            scopedIndexErrorMessage =
                records.isEmpty
                ? "GitHub could not load pull requests for \(remote.id). Check your sign-in and try again."
                : "Showing last loaded pull requests for \(remote.id). Refresh to retry."
        }
        repairSelection()
    }

    private func resetScopedProjection() {
        hasLoaded = false
        records = []
        selectedID = nil
        changedIDs.removeAll()
        listCoverage = nil
    }

    @discardableResult
    func open(_ reference: GitHubItemReference) async -> Bool {
        guard reference.kind == .pullRequest else { return false }
        cancelLoads()
        hasLoaded = true
        errorMessage = nil
        let token = generation
        do {
            let record = try await api.resolve(
                reference, localPath: records.first { $0.repository == reference.repository }?.localPath ?? "")
            guard token == generation, !Task.isCancelled else { return false }
            browsing.state = .all
            filter = .all
            query = ""
            records.removeAll { $0.id == record.id }
            records.insert(record, at: 0)
            selectedID = record.id
            return true
        } catch {
            guard token == generation, !Task.isCancelled else { return false }
            errorMessage = error.localizedDescription
            return false
        }
    }

    func commentDraft(for id: String) -> Binding<String> {
        Binding(get: { self.commentDrafts[id] ?? "" }, set: { self.commentDrafts[id] = $0 })
    }

    func repairSelection() { if !visible.contains(where: { $0.id == selectedID }) { selectedID = visible.first?.id } }

    func browse(repository: GitHubRepositoryReference) {
        cancelLoads()
        hasLoaded = false
        browsing = GitHubBrowseOptions(repository: repository.id)
        filter = .all
        query = ""
        records = []
        selectedID = nil
        changedIDs.removeAll()
        errorMessage = nil
        listCoverage = nil
        accessRequirement = nil
        repositories = [repository]
        failedRepositories = []
    }

    func cancelLoads() {
        generation = UUID()
        resetSummaryCache()
        if !loadingDetailIDs.isEmpty { loadingDetailIDs.removeAll() }
        if isRefreshing { isRefreshing = false }
    }

    private func resetSummaryCache() {
        for task in summaryTasks.values { task.cancel() }
        summaryTasks.removeAll()
    }

    @discardableResult
    func loadSummary(for record: PullRequestRecord) async -> PullRequestRecord? {
        guard !Task.isCancelled, !isRefreshing else { return nil }
        if let task = summaryTasks[record.id], !task.isCancelled {
            return await task.value?.retainingMergedState(from: details.records[record.id])
        }
        let token = generation
        let statusVersion = statusVersions[record.id]
        guard !isUpdatingStatus else { return nil }
        let api = api
        let task = Task { await api.detail(record) }
        summaryTasks[record.id] = task
        let updated = await task.value?.retainingMergedState(from: details.records[record.id])
        guard token == generation, !task.isCancelled, statusVersion == statusVersions[record.id] else { return nil }
        if let updated, let current = details.records[record.id],
            let currentDate = current.updatedAt, (updated.updatedAt ?? .distantPast) < currentDate
        {
            return current
        }
        if let updated { details.updateSummary(updated, readAt: api.now()) }
        // The shared detail store usually projects this row synchronously.
        if let updated, let index = recordIndex[record.id], storedRecords[index] != updated {
            records[index] = updated
        }
        return updated
    }

    func filesAreCurrent(for record: PullRequestRecord) -> Bool {
        guard let revision = record.diffRevision else { return false }
        return details.fileRevisions[record.id] == revision
    }

    func loadSelectedDetail() async {
        guard !Task.isCancelled, !isRefreshing, let selected,
            filesByID[selected.id] == nil || !filesAreCurrent(for: selected) || detailNeedsRefresh.contains(selected.id)
        else { return }
        guard beginDetailLoad(for: selected.id) else { return }
        if workspaceOrDetailErrorMessage?.hasPrefix("Diff revisions could not be verified.") == true
            || workspaceOrDetailErrorMessage?.hasPrefix("Some pull request sections could not be refreshed.") == true
            || workspaceOrDetailErrorMessage?.hasPrefix("Showing ") == true
                && workspaceOrDetailErrorMessage?.contains("changed files. GitHub limits") == true
        {
            errorMessage = nil
        }
        let token = generation
        defer { if token == generation { finishDetailLoad(for: selected.id) } }
        let snapshot = await loadSummary(for: selected)
        guard token == generation, !Task.isCancelled else { return }
        async let files = api.files(selected)
        async let comments = api.comments(selected)
        async let commits = api.commits(selected)
        async let events = api.events(selected)
        let (loadedFiles, loadedComments, loadedCommits, loadedEvents) = await (files, comments, commits, events)
        let verified = try? await api.resolve(
            GitHubItemReference(repository: selected.repository, number: selected.number, kind: .pullRequest),
            localPath: selected.localPath)
        guard token == generation, !Task.isCancelled else { return }
        // `nil` means this selection has never attempted a detail load. Store
        // an empty terminal value on failure so selection changes cannot leave
        // the detail task eligible for an immediate retry loop. The code-tab
        // projection still distinguishes an unavailable response from a
        // genuine empty pull request using `changedFiles`.
        detailNeedsRefresh.remove(selected.id)
        let revisionMatches = snapshot?.diffRevision != nil && snapshot?.diffRevision == verified?.diffRevision
        if revisionMatches, let loadedFiles {
            filesByID[selected.id] = loadedFiles
            details.fileRevisions[selected.id] = snapshot?.diffRevision
        } else {
            filesByID[selected.id] = filesByID[selected.id] ?? []
            details.fileRevisions[selected.id] = nil
            errorMessage =
                "Diff revisions could not be verified. Available files may be outdated; refresh before reviewing."
        }
        if let loadedComments { commentsByID[selected.id] = loadedComments }
        if let loadedCommits { commitsByID[selected.id] = loadedCommits }
        if let loadedEvents { eventsByID[selected.id] = loadedEvents }
        details.retainPayload(for: selected.id)
        if let count = selected.changedFiles, let loadedFiles, loadedFiles.count < count {
            errorMessage =
                "Showing \(loadedFiles.count) of \(count) changed files. GitHub limits file results; open the pull request on GitHub for complete coverage."
        }
        if loadedFiles == nil || loadedComments == nil || loadedCommits == nil || loadedEvents == nil {
            errorMessage =
                "Some pull request sections could not be refreshed. Showing available data; refresh this pull request to retry."
        }
    }

    func invalidateSelectedDetail() {
        guard let selected else { return }
        summaryTasks.removeValue(forKey: selected.id)?.cancel()
        detailNeedsRefresh.insert(selected.id)
    }

    func refreshSelectedDetail() async {
        invalidateSelectedDetail()
        await loadSelectedDetail()
    }

    func addComment(_ body: String, to record: PullRequestRecord) async -> Bool {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 10_000, !isPostingComment else { return false }
        isPostingComment = true
        defer { isPostingComment = false }
        guard let comment = await mutationExecutor.postComment(trimmed, on: record) else {
            errorMessage = "GitHub could not add the comment. Check your sign-in and try again."
            DockActionErrorCenter.shared.report("Could not post comment", message: workspaceOrDetailErrorMessage ?? "")
            return false
        }
        if !commentsByID[record.id, default: []].contains(where: { $0.id == comment.id }) {
            commentsByID[record.id, default: []].append(comment)
        }
        if commentDrafts[record.id]?.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed {
            commentDrafts[record.id] = nil
        }
        if let index = recordIndex[record.id] { records[index].comments += 1 }
        return true
    }

    func applyLandingSnapshot(_ snapshot: GitHubLandingSnapshot, for record: PullRequestRecord) {
        guard snapshot.state == "MERGED", let mergedAt = snapshot.mergedAt,
            snapshot.id == record.nodeID, snapshot.head == record.headRevision
        else { return }
        statusVersions[record.id] = UUID()
        summaryTasks.removeValue(forKey: record.id)?.cancel()
        var updated = details.records[record.id] ?? recordIndex[record.id].map { storedRecords[$0] } ?? record
        updated.mergedAt = mergedAt
        updated.state = "closed"
        updated.isDraft = false
        updated.updatedAt = snapshot.updatedAt ?? mergedAt
        updated.refreshedAt = .now
        details.records[record.id] = updated
        if let index = recordIndex[record.id], storedRecords[index] != updated { records[index] = updated }
    }

    func updateStatus(_ status: PullRequestStatus, for record: PullRequestRecord) async -> Bool {
        guard !isUpdatingStatus else { return false }
        isUpdatingStatus = true
        updatingStatusID = record.id
        errorMessage = nil
        statusVersions[record.id] = UUID()
        summaryTasks.removeValue(forKey: record.id)?.cancel()
        defer {
            isUpdatingStatus = false
            updatingStatusID = nil
        }
        guard let response = await mutationExecutor.updateStatus(status, for: record) else {
            errorMessage = "GitHub could not update this pull request status. Check your sign-in and try again."
            DockActionErrorCenter.shared.report(
                "Could not update pull request", message: workspaceOrDetailErrorMessage ?? "")
            return false
        }
        summaryTasks.removeValue(forKey: record.id)?.cancel()
        let updated = response.retainingMergedState(from: details.records[record.id])
        details.records[record.id] = updated
        if (updated.state == "closed" && browsing.state == .open)
            || (updated.state == "open" && browsing.state == .closed)
        {
            records.removeAll { $0.id == record.id }
            filesByID[record.id] = nil
            commentsByID[record.id] = nil
            commitsByID[record.id] = nil
            eventsByID[record.id] = nil
            repairSelection()
        } else if let index = recordIndex[record.id], storedRecords[index] != updated {
            records[index] = updated
        }
        return true
    }
}
