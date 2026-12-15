import Combine
import Foundation

/// Before the first send there is no Hermes session. Keep the editable document
/// with the composer, never under a shared "new" filename.
@MainActor
final class DesignChatDrafts {
    var livePublication: (key: String, time: TimeInterval)?
    let projectChanged = PassthroughSubject<Void, Never>()
    private var drafts: [SessionComposerDraft.Key: DesignDocument] = [:]
    private var pending: [String: DesignDocument] = [:]
    private var writes: [String: Task<Void, Error>] = [:]
    private(set) var transition: (from: String, to: String)?

    func scene(for key: SessionComposerDraft.Key) -> DesignScene {
        (drafts[key] ?? DesignDocument()).scene
    }

    func apply(_ edit: DesignEdit, at revision: Int, to key: SessionComposerDraft.Key) throws {
        var document = drafts[key] ?? DesignDocument()
        try document.apply(edit.parameters(), at: revision, agent: false)
        drafts[key] = document
    }

    func move(from previous: DesignOwner?, to current: DesignOwner?) {
        guard let previous, let current, previous.conversation == current.conversation,
            previous.profile == current.profile, let from = previous.draft, let to = current.draft,
            from != to, drafts[to] == nil, let document = drafts.removeValue(forKey: from)
        else { return }
        drafts[to] = document
    }

    func bind(_ draft: DesignOwner, to owner: DesignOwner) {
        guard let key = draft.draft, owner.draft == nil, draft.conversation == owner.conversation,
            draft.profile == owner.profile
        else { return }
        transition = (draft.workspace, owner.workspace)
        if let document = drafts.removeValue(forKey: key) { pending[owner.file.key] = document }
    }

    /// Opening the tab and sending the first prompt can race. Both must see
    /// the same initial revision. Keep a failed save available for Retry.
    func savePending(to file: DesignFile) async throws {
        guard let document = pending[file.key] else { return }
        if let write = writes[file.key] { return try await write.value }
        let write = Task.detached(priority: .userInitiated) {
            _ = try file.transact {
                guard $0.revision == 0 else { throw DesignFailure.conflict }
                $0 = document
            }
        }
        writes[file.key] = write
        defer { writes[file.key] = nil }
        try await write.value
        pending[file.key] = nil
    }
}
