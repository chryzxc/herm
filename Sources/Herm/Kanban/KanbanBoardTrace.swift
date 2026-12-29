/// Only actual, directed links from the open detail. Counts on summaries
/// are not edges. Preserve the board's sort order and never bypass filters.
struct KanbanBoardTrace {
    let current: KanbanTaskSummary
    let parents: [KanbanTaskSummary]
    let children: [KanbanTaskSummary]
    let hasHiddenLinks: Bool
    private let parentIDs: Set<String>
    private let childIDs: Set<String>

    var hasTargets: Bool { !parents.isEmpty || !children.isEmpty }

    init?(detail: KanbanTaskDetail?, selection: String?, visible: [KanbanTaskSummary]) {
        guard let detail, detail.id == selection, let board = detail.boardSlug, !board.isEmpty,
            !detail.parents.isEmpty || !detail.children.isEmpty,
            let root = visible.first(where: { $0.id == selection && $0.boardSlug == board })
        else { return nil }
        var upstream = Set(detail.parents)
        var downstream = Set(detail.children)
        upstream.remove(root.id)
        downstream.remove(root.id)
        guard !upstream.isEmpty || !downstream.isEmpty else { return nil }
        current = root
        parents = visible.filter { $0.boardSlug == board && upstream.remove($0.id) != nil }
        children = visible.filter { $0.boardSlug == board && downstream.remove($0.id) != nil }
        hasHiddenLinks = !upstream.isEmpty || !downstream.isEmpty
        parentIDs = Set(parents.map(\.id))
        childIDs = Set(children.map(\.id))
    }

    func isParent(_ id: String) -> Bool { parentIDs.contains(id) }
    func isChild(_ id: String) -> Bool { childIDs.contains(id) }

    func role(for id: String) -> String? {
        switch (parentIDs.contains(id), childIDs.contains(id)) {
        case (true, true): "Waits on and needed by"
        case (true, false): "Waits on"
        case (false, true): "Needed by"
        case (false, false): nil
        }
    }
}
