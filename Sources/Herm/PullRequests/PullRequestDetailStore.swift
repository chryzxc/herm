import Combine
import Foundation

/// Feature detail state is shared by app hosts; list scope and selection stay in each center.
@MainActor
final class PullRequestDetailStore: ObservableObject {
    static let shared = PullRequestDetailStore()
    enum Change {
        case records(Set<String>)
        case details(Set<String>)
    }
    let changes = PassthroughSubject<Change, Never>()
    @Published var records: [String: PullRequestRecord] = [:] {
        didSet { publishChanges(oldValue, records, kind: Change.records) }
    }
    var files: [String: [PullRequestFile]] = [:] { didSet { publishChanges(oldValue, files) } }
    var fileRevisions: [String: String] = [:] { didSet { publishChanges(oldValue, fileRevisions) } }
    var comments: [String: [PullRequestComment]] = [:] { didSet { publishChanges(oldValue, comments) } }
    var commits: [String: [PullRequestCommit]] = [:] { didSet { publishChanges(oldValue, commits) } }
    var events: [String: [PullRequestEvent]] = [:] { didSet { publishChanges(oldValue, events) } }
    var drafts: [String: String] = [:] { didSet { publishChanges(oldValue, drafts) } }
    var reviews: [String: PullRequestReviewModel] = [:]
    let chats = PullRequestChatStore()
    private var visibleSelections: [UUID: String] = [:]
    private var recentDetails: [String] = []
    private(set) var summaryReadAt: [String: Date] = [:]
    private var railReads: [String: Task<PullRequestRecord, Error>] = [:]

    func updateSummary(_ record: PullRequestRecord, readAt: Date) {
        let current = records[record.id]
        let merged = record.retainingMergedState(from: current)
        if let currentDate = current?.updatedAt, (merged.updatedAt ?? .distantPast) < currentDate { return }
        summaryReadAt[record.id] = readAt
        if merged != current { records[record.id] = merged }
    }

    func loadRailSummary(_ reference: GitHubItemReference, api: PullRequestCenterAPI) async throws {
        try Task.checkCancellation()
        let id = reference.id
        if let pending = railReads[id] {
            _ = try await pending.value
            return
        }
        let localPath = records[id]?.localPath ?? ""
        let task = Task {
            try await api.detail(reference, localPath: localPath)
        }
        railReads[id] = task
        defer { railReads[id] = nil }
        updateSummary(try await task.value, readAt: api.now())
    }

    private func publishChanges<Value: Equatable>(
        _ old: [String: Value], _ new: [String: Value], kind: (Set<String>) -> Change = Change.details
    ) {
        var changed = Set(old.keys.filter { old[$0] != new[$0] })
        changed.formUnion(new.keys.filter { old[$0] == nil })
        if !changed.isEmpty { changes.send(kind(changed)) }
    }

    func setVisibleSelection(_ id: String?, for viewer: UUID) {
        visibleSelections[viewer] = id
        if let id, files[id] != nil { retainPayload(for: id) } else { trimPayloads() }
    }

    func retainPayload(for id: String) {
        recentDetails.removeAll { $0 == id }
        recentDetails.append(id)
        trimPayloads()
    }

    private func trimPayloads() {
        let selections = Set(visibleSelections.values)
        let evicted = Set(recentDetails.filter { !selections.contains($0) }.dropLast(24))
        recentDetails.removeAll { evicted.contains($0) }
        for id in evicted {
            // Summaries preserve merge knowledge. Drafts and active review objects are not a cache.
            files[id] = nil
            fileRevisions[id] = nil
            comments[id] = nil
            commits[id] = nil
            events[id] = nil
        }
    }
}

extension PullRequestRecord {
    var diffRevision: String? {
        guard let headRevision, let baseRevision else { return nil }
        return "\(baseRevision):\(headRevision)"
    }
}

extension PullRequestRecord {
    func retainingMergedState(from previous: PullRequestRecord?) -> PullRequestRecord {
        guard let previous, let mergedAt = previous.mergedAt else { return self }
        var value = self
        value.mergedAt = mergedAt
        value.state = "closed"
        value.isDraft = false
        value.updatedAt = max(updatedAt ?? .distantPast, previous.updatedAt ?? .distantPast)
        return value
    }
}
