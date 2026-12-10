import Foundation
import SwiftUI

@MainActor
final class IssueCenterModel: ObservableObject {
    let api: GitHubIssueCenterAPI
    private let repositoryRemote: @Sendable (String) async -> GitHubRepositoryReference?
    @Published var records: [GitHubIssueRecord] = [] {
        didSet {
            searchIndex?.cancel()
            searchIndex = nil
            invalidateVisible()
            guard hasLoaded else { return }
            let previous = Dictionary(oldValue.map { ($0.id, $0.updatedAt) }, uniquingKeysWith: { a, _ in a })
            for row in records where row.id != selectedIssueID {
                if let old = previous[row.id] ?? nil, let updated = row.updatedAt, updated > old {
                    changedIDs.insert(row.id)
                }
            }
        }
    }
    @Published private(set) var changedIDs = Set<String>()
    @Published private(set) var isRefreshing = false
    @Published private(set) var accessRequirement: GitHubAccessRequirement?
    @Published private(set) var errorMessage: String?
    @Published private(set) var hasLoaded = false
    @Published private(set) var scopedRepositoryPath: String?
    private var scopedRepositoryID: String?
    @Published var viewerLogin: String? { didSet { invalidateVisible() } }
    @Published var selectedIssueID: String? {
        didSet {
            if oldValue != selectedIssueID { detailErrorMessage = nil }
            if let selectedIssueID { changedIDs.remove(selectedIssueID) }
            if let id = selectedIssueID, detailByID[id] != nil {
                detailOrder.removeAll { $0 == id }
                detailOrder.append(id)
            }
            trimDetails()
        }
    }
    @Published private(set) var detailByID: [String: GitHubIssueRecord] = [:]
    @Published private(set) var loadingDetailID: String?
    @Published private(set) var detailErrorMessage: String?
    @Published var filter: GitHubIssueFilter = .all { didSet { invalidateVisible() } }
    @Published var query = "" { didSet { invalidateVisible(keepPrevious: true) } }
    @Published var repositoryScope: String? { didSet { invalidateVisible() } }
    @Published var browsing = GitHubBrowseOptions() { didSet { invalidateVisible() } }
    @Published private(set) var coverage: String?
    @Published private(set) var repositories: [GitHubRepositoryReference] = []
    private var generation = UUID()
    private var detailNeedsRefresh = Set<String>()
    private var detailAttempt: UUID?
    private var stateVersions: [String: UUID] = [:]
    private var conversations: [String: GitHubConversationModel] = [:]
    private var projection: IssueListProjection?
    private var searchIndex: Task<[String], Never>?
    private(set) var searchTask: Task<Void, Never>?
    private var detailOrder: [String] = []
    private var detailBodyBytes = 0

    init(
        api: GitHubIssueCenterAPI = GitHubIssueCenterAPI(),
        repositoryRemote: @escaping @Sendable (String) async -> GitHubRepositoryReference? = { path in
            await RepositoryService.githubRemote(path: path)
        }
    ) {
        self.api = api
        self.repositoryRemote = repositoryRemote
    }

    func conversation(for record: GitHubIssueRecord) -> GitHubConversationModel {
        if let model = conversations[record.id] { return model }
        if conversations.count >= 32,
            let key = conversations.first(where: { !protectsDetail($0.key) })?.key
        {
            conversations[key] = nil
        }
        let model = GitHubConversationModel(reference: record.reference, client: api.client)
        conversations[record.id] = model
        return model
    }

    private func protectsDetail(_ id: String) -> Bool {
        if id == selectedIssueID || id == loadingDetailID { return true }
        guard let model = conversations[id] else { return false }
        return !model.draft.isEmpty || model.posting || model.loading
    }

    private func storeDetail(_ issue: GitHubIssueRecord) {
        detailOrder.removeAll { $0 == issue.id }
        detailOrder.append(issue.id)
        detailBodyBytes += issue.body.utf8.count - (detailByID[issue.id]?.body.utf8.count ?? 0)
        detailByID[issue.id] = issue
        trimDetails()
    }

    private func trimDetails() {
        let byteLimit = 2 * 1_024 * 1_024
        guard detailByID.count > 32 || detailBodyBytes > byteLimit else { return }
        for id in detailOrder {
            guard detailByID.count > 32 || detailBodyBytes > byteLimit else { break }
            guard !protectsDetail(id), let removed = detailByID.removeValue(forKey: id) else { continue }
            detailBodyBytes -= removed.body.utf8.count
            detailNeedsRefresh.remove(id)
            stateVersions[id] = nil
        }
        detailOrder.removeAll { detailByID[$0] == nil }
    }
    var selected: GitHubIssueRecord? { records.first { $0.id == selectedIssueID } }
    var hasActiveFilters: Bool {
        filter != .all || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || repositoryScope != nil
    }
    var visible: [GitHubIssueRecord] { listProjection.visible }
    var visibleGroups: [(repository: String, issues: [GitHubIssueRecord])] { listProjection.groups }
    func count(for filter: GitHubIssueFilter) -> Int { listProjection.counts[filter] ?? 0 }

    private var listProjection: IssueListProjection {
        if let projection { return projection }
        if searchTask != nil { return IssueListProjection() }
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let result = IssueListProjection.build(
            records: records, searchText: needle.isEmpty ? [] : records.map(IssueListProjection.searchableText),
            needle: needle, viewer: viewerLogin, scope: repositoryScope, filter: filter, sort: browsing.sort)
        projection = result
        return result
    }

    private func invalidateVisible(keepPrevious: Bool = false) {
        searchTask?.cancel()
        searchTask = nil
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard records.count >= 64, !needle.isEmpty else {
            projection = nil
            return
        }
        if !keepPrevious { projection = nil }
        let rows = records
        let index =
            searchIndex
            ?? Task.detached(priority: .userInitiated) {
                var strings: [String] = []
                strings.reserveCapacity(rows.count)
                for row in rows {
                    if Task.isCancelled { return [] }
                    strings.append(IssueListProjection.searchableText(row))
                }
                return strings
            }
        searchIndex = index
        let worker = Task.detached(priority: .userInitiated) {
            [viewerLogin, repositoryScope, filter, sort = browsing.sort] in
            let text = await index.value
            guard !Task.isCancelled, text.count == rows.count else { return IssueListProjection() }
            return IssueListProjection.build(
                records: rows, searchText: text, needle: needle, viewer: viewerLogin, scope: repositoryScope,
                filter: filter, sort: sort, cancellable: true)
        }
        searchTask = Task { [weak self] in
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, let self else { return }
            self.objectWillChange.send()
            self.searchTask = nil
            self.projection = result
            self.repairSelection()
        }
    }

    deinit {
        searchTask?.cancel()
        searchIndex?.cancel()
    }

    func refresh(projects: [ProjectSummary]) async {
        guard !Task.isCancelled, !isRefreshing else { return }
        let token = UUID()
        generation = token
        isRefreshing = true
        errorMessage = nil
        defer { if token == generation { isRefreshing = false } }
        let paths = Array(Set(projects.filter(\.isRenderableProject).map(\.name))).filter { !$0.isEmpty }
        async let viewerLookup = api.client.viewerLogin()
        let resolved = await RepositoryService.githubRemotes(paths: paths, resolve: repositoryRemote)
        let remotes = Dictionary(resolved.map { ($0.1.id, $0.0) }, uniquingKeysWith: { first, _ in first })
        let viewerResult = await viewerLookup
        guard token == generation, !Task.isCancelled else { return }
        guard case .success(let viewer) = viewerResult else {
            if case .failure(let error) = viewerResult { accessRequirement = GitHubAccessRequirement(error: error) }
            viewerLogin = nil
            errorMessage =
                hasLoaded
                ? "Using last known GitHub issues. Refresh to retry."
                : "GitHub issues are unavailable. Check your sign-in or try again."
            repairSelection()
            return
        }
        accessRequirement = nil
        viewerLogin = viewer
        repositories = Array(Set(resolved.map { $0.1 } + records.map(\.repository))).sorted { $0.id < $1.id }
        if browsing.usesCustomQuery {
            do {
                let searched = try await api.searchPage(
                    browsing.query(kind: .issue, viewer: viewer), localPaths: remotes)
                let page = try await api.excludingForks(searched)
                guard token == generation, !Task.isCancelled else { return }
                records = page.items
                detailNeedsRefresh.formUnion(detailByID.keys)
                coverage = page.coverage.label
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
        let result: Result<GitHubPage<GitHubIssueRecord>, Error>
        do { result = .success(try await api.workPage(viewer: viewer, localPaths: remotes)) } catch {
            result = .failure(error)
        }
        guard token == generation, !Task.isCancelled else { return }
        switch result {
        case .success(let page):
            let issues = page.items
            coverage = page.coverage.label
            records = issues.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
            detailNeedsRefresh.formUnion(detailByID.keys)
            loadingDetailID = nil
            hasLoaded = true
            errorMessage = nil
        case .failure(let error):
            accessRequirement = GitHubAccessRequirement(error: error)
            errorMessage =
                hasLoaded
                ? "Using last known GitHub issues. Refresh to retry."
                : "GitHub issues are unavailable. Check your sign-in or try again."
        }
        repairSelection()
    }

    /// Session-scoped refresh: open issues of one local repository only.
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
        errorMessage = nil
        loadingDetailID = nil
        defer { if token == generation { isRefreshing = false } }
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
        let page = try? await api.searchPage(
            "repo:\(remote.id) is:issue is:open", localPaths: [remote.id: repositoryPath])
        let viewerResult = await viewerLookup
        guard token == generation, !Task.isCancelled else { return }
        if case .success(let viewer) = viewerResult { viewerLogin = viewer }
        guard let page else {
            errorMessage =
                records.isEmpty
                ? "GitHub could not load issues for \(remote.id). Check your sign-in and try again."
                : "Showing last loaded issues for \(remote.id). Refresh to retry."
            repairSelection()
            return
        }
        records = page.items.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        detailNeedsRefresh.formUnion(detailByID.keys)
        coverage = page.coverage.label
        hasLoaded = true
        errorMessage = nil
        repairSelection()
    }

    private func resetScopedProjection() {
        hasLoaded = false
        records = []
        selectedIssueID = nil
        changedIDs.removeAll()
        coverage = nil
    }

    @discardableResult
    func open(_ reference: GitHubItemReference) async -> Bool {
        guard reference.kind == .issue else { return false }
        cancelLoads()
        hasLoaded = true
        let token = generation
        do {
            let record = try await api.resolve(
                reference,
                localPaths: Dictionary(
                    records.map { ($0.repository.id, $0.localPath) }, uniquingKeysWith: { a, _ in a }))
            guard token == generation, !Task.isCancelled else { return false }
            browsing.state = .all
            resetFilters()
            records.removeAll { $0.id == record.id }
            records.insert(record, at: 0)
            selectedIssueID = record.id
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func browse(repository: GitHubRepositoryReference) {
        cancelLoads()
        hasLoaded = false
        browsing = GitHubBrowseOptions(repository: repository.id)
        filter = .all
        query = ""
        records = []
        selectedIssueID = nil
        changedIDs.removeAll()
        errorMessage = nil
        coverage = nil
        accessRequirement = nil
        repositories = [repository]
        repositoryScope = nil
        detailErrorMessage = nil
    }

    func cancelLoads() {
        generation = UUID()
        if isRefreshing { isRefreshing = false }
        if loadingDetailID != nil { loadingDetailID = nil }
    }

    func loadSelectedDetail(force: Bool = false) async {
        guard !Task.isCancelled, !isRefreshing, let issue = selected,
            force || detailNeedsRefresh.contains(issue.id) || detailByID[issue.id] == nil
        else { return }
        let token = generation
        let stateVersion = stateVersions[issue.id]
        let attempt = UUID()
        detailAttempt = attempt
        loadingDetailID = issue.id
        detailErrorMessage = nil
        defer {
            if token == generation, detailAttempt == attempt {
                detailAttempt = nil
                loadingDetailID = nil
            }
        }
        let detail = await api.detail(issue)
        guard token == generation, detailAttempt == attempt, !Task.isCancelled, selectedIssueID == issue.id,
            stateVersion == stateVersions[issue.id]
        else { return }
        detailNeedsRefresh.remove(issue.id)
        if let detail {
            if let currentDate = detailByID[issue.id]?.updatedAt, (detail.updatedAt ?? .distantPast) < currentDate {
                return
            }
            storeDetail(detail)
            if let index = records.firstIndex(where: { $0.id == issue.id }) { records[index] = detail }
        } else {
            detailErrorMessage = "Could not refresh full issue details. Showing the latest available summary."
        }
    }

    func refreshSelectedDetail() async {
        guard let id = selectedIssueID else { return }
        await loadSelectedDetail(force: true)
        if let record = detailByID[id] ?? selected { await conversation(for: record).refresh() }
    }

    func applyIssueState(_ updated: GitHubIssueRecord) {
        stateVersions[updated.id] = UUID()
        var result = detailByID[updated.id] ?? records.first(where: { $0.id == updated.id }) ?? updated
        result.state = updated.state
        result.updatedAt = updated.updatedAt ?? result.updatedAt
        storeDetail(result)
        if (result.isOpen && browsing.state == .closed) || (!result.isOpen && browsing.state == .open) {
            records.removeAll { $0.id == result.id }
            repairSelection()
        } else if let index = records.firstIndex(where: { $0.id == result.id }) {
            records[index] = result
        }
    }

    func resetFilters() {
        filter = .all
        query = ""
        repositoryScope = nil
        repairSelection()
    }

    func repairSelection() {
        guard searchTask == nil else { return }
        if !visible.contains(where: { $0.id == selectedIssueID }) { selectedIssueID = visible.first?.id }
    }
}
