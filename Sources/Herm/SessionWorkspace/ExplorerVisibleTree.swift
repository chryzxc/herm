import Foundation

/// Constructed beside directory sorting so the first search can use the same index as later searches.
final class ExplorerTreeIndex: Sendable {
    static let empty = ExplorerTreeIndex([])
    struct IndexedPath: Sendable {
        let filename: String
        let parent: Int
    }
    let entries: [ProjectFileEntry]
    let paths: [IndexedPath]
    let ancestors: [[String]]

    init(_ entries: [ProjectFileEntry]) {
        self.entries = entries
        var index: [IndexedPath] = []
        var ancestors: [[String]] = [[]]
        var parents = ["": 0]
        index.reserveCapacity(entries.count)
        for entry in entries {
            let path = entry.path
            let slash = path.lastIndex(of: "/")
            let parent = slash.map { String(path[..<$0]) } ?? ""
            let filename = slash.map { String(path[path.index(after: $0)...]) } ?? path
            let id: Int
            if let existing = parents[parent] {
                id = existing
            } else {
                id = ancestors.count
                parents[parent] = id
                let parts = parent.split(separator: "/")
                ancestors.append(parts.indices.map { parts[...$0].joined(separator: "/") })
            }
            index.append(IndexedPath(filename: filename.lowercased(), parent: id))
        }
        self.paths = index
        self.ancestors = ancestors
    }
}

/// A view-local cache of the explorer's filtered and disclosed rows.
@MainActor
final class ExplorerVisibleTree {
    struct Result: Sendable {
        let entries: [ProjectFileEntry]
        let fileCount: Int
        let firstFile: ProjectFileEntry?
    }

    private var previousIndex: ExplorerTreeIndex?
    private var previousExpanded: Set<String> = []
    private var previousQuery = ""
    private var previousResult: Result?
    private(set) var buildCount = 0

    func resolve(index: ExplorerTreeIndex, expanded: Set<String>, query: String) -> Result {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if previousIndex === index, previousExpanded == expanded, previousQuery == query, let previousResult {
            return previousResult
        }
        let result = Self.project(index: index, expanded: expanded, query: query)
        previousIndex = index
        previousExpanded = expanded
        previousQuery = query
        previousResult = result
        buildCount += 1
        return result
    }

    nonisolated static func project(index: ExplorerTreeIndex, expanded: Set<String>, query: String) -> Result {
        let entries = index.entries
        let ancestors = index.ancestors
        let paths = index.paths
        let visible: [ProjectFileEntry]
        if query.isEmpty {
            let open = ancestors.map { $0.allSatisfy(expanded.contains) }
            visible = entries.indices.compactMap { open[paths[$0].parent] ? entries[$0] : nil }
        } else {
            var matchingParents = Set<Int>()
            var matches = [Bool](repeating: false, count: entries.count)
            for i in entries.indices where !entries[i].isDirectory && paths[i].filename.contains(query) {
                matches[i] = true
                matchingParents.insert(paths[i].parent)
            }
            var directories = Set<String>()
            for parent in matchingParents { directories.formUnion(ancestors[parent]) }
            visible = entries.indices.compactMap { i in
                matches[i] || (entries[i].isDirectory && directories.contains(entries[i].path)) ? entries[i] : nil
            }
        }
        return Result(
            entries: visible, fileCount: visible.count { !$0.isDirectory }, firstFile: visible.first { !$0.isDirectory }
        )
    }
}
