import Combine
import Foundation

@MainActor
final class LocalReviewModel: ObservableObject {
    let revisionNotes: RevisionNoteStore
    init(revisionNotes: RevisionNoteStore? = nil) { self.revisionNotes = revisionNotes ?? RevisionNoteStore() }
    @Published var comparison: RepositoryComparison?
    @Published private(set) var patches: [String: DiffSearch.Patch] = [:]
    private(set) var patchRevision = 0
    private(set) var comparisonRevision = 0

    private func setPatches(_ patches: [String: DiffSearch.Patch]) {
        comparisonRevision &+= 1
        patchRevision &+= 1
        self.patches = patches
    }
    @Published var error: String?
    @Published var loading = false
    @Published var partial = false
    @Published private(set) var stale = false
    private var generation = UUID()
    func load(path: String, scope: RepositoryComparison.Scope, reference: String, ignoreWhitespace: Bool) async {
        await loadComparison(path: path, checkWorkingTree: scope == .working || scope == .staged) {
            try await RepositoryComparisonService.load(
                path: path, scope: scope, reference: reference, ignoreWhitespace: ignoreWhitespace)
        }
    }

    func loadTaskReview(
        _ route: TaskReviewRoute, range: TaskReviewRange, isCurrent: () async -> Bool
    ) async {
        let path = route.evidence.workspacePath
        await loadComparison(path: path, checkWorkingTree: false) {
            guard await isCurrent() else { throw QuickDraftError.message("This review request is no longer current.") }
            return try await RepositoryComparisonService.loadPinned(
                project: route.projectPath, workspace: path, range: range)
        }
    }

    private func loadComparison(
        path: String, checkWorkingTree: Bool, comparison load: () async throws -> RepositoryComparison
    ) async {
        let token = UUID()
        generation = token
        loading = true
        error = nil
        let previous = (comparison, patches, partial)
        defer { if generation == token { loading = false } }
        do {
            let result = try await load()
            guard generation == token, !Task.isCancelled else { return }
            comparison = result
            revisionNotes.invalidateSources()
            setPatches([:])
            partial = result.partial
            stale = false
            let comparisonID = DiffComparisonIdentity.local(path: path, comparison: result)
            for file in result.files {
                try Task.checkCancellation()
                let diff = try await RepositoryComparisonService.patch(path: path, file: file, comparison: result)
                let patch = await Task.detached(priority: .userInitiated) {
                    DiffSearch.Patch(diff, at: comparisonID)
                }.value
                guard generation == token, !Task.isCancelled else { return }
                revisionNotes.register(path: file, identity: patch.noteID)
                patchRevision &+= 1
                patches[file] = patch

                partial = partial || diff.isTruncated
            }
            if checkWorkingTree {
                guard await RepositoryComparisonService.fingerprint(path) == result.fingerprint else {
                    throw QuickDraftError.message(
                        "Local files changed during loading. Refresh before using this comparison.")
                }
            }
        } catch {
            if generation == token, !Task.isCancelled {
                if previous.0 != nil {
                    comparison = previous.0
                    setPatches(previous.1)
                    partial = previous.2
                    stale = true
                }
                self.error = DockModel.safeUserDiagnostic(error.localizedDescription)
            }
        }
    }
}
