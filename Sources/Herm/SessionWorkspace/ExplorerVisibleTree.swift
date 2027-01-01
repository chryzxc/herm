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
    let children: [[Int]]
    let parentIDs: [String: Int]

    init(_ entries: [ProjectFileEntry]) {
        self.entries = entries
        var index: [IndexedPath] = []
        var ancestors: [[String]] = [[]]
        var parents = ["": 0]
        var children: [[Int]] = [[]]
        index.reserveCapacity(entries.count)
        for (offset, entry) in entries.enumerated() {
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
                children.append([])
            }
            index.append(IndexedPath(filename: filename.lowercased(), parent: id))
            children[id].append(offset)
        }
        self.paths = index
        self.ancestors = ancestors
        self.children = children
        parentIDs = parents
    }
}

/// A view-local cache of the explorer's filtered and disclosed rows.
@MainActor
final class ExplorerVisibleTree {
    struct Result: Sendable {
        static let empty = Result(entries: [], fileCount: 0, firstFile: nil)
        let entries: [ProjectFileEntry]
        let fileCount: Int
        let firstFile: ProjectFileEntry?
    }

    nonisolated static func search(index: ExplorerTreeIndex, query: String) async -> Result? {
        let worker = Task.detached(priority: .userInitiated) { project(index: index, expanded: [], query: query) }
        let result = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        return Task.isCancelled ? nil : result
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
            var positions = index.children[0]
            for directory in expanded {
                guard let parent = index.parentIDs[directory], parent != 0,
                    ancestors[parent].allSatisfy(expanded.contains)
                else { continue }
                positions.append(contentsOf: index.children[parent])
            }
            // Parent buckets can be interleaved in the original tree order.
            visible = positions.sorted().map { entries[$0] }
        } else {
            let parsed = ExplorerQuery(query)
            let literal = parsed.line != nil && paths.contains { $0.filename == query }
            var matchingParents = Set<Int>()
            var matches = [Bool](repeating: false, count: entries.count)
            for i in entries.indices {
                if i.isMultiple(of: 128), Task.isCancelled { return .empty }
                guard !entries[i].isDirectory else { continue }
                if literal || (parsed.terms.count == 1 && parsed.line == nil && !query.contains("/")) {
                    guard paths[i].filename.contains(query) else { continue }
                } else if !parsed.matches(entries[i].path) {
                    continue
                }
                matches[i] = true
                matchingParents.insert(paths[i].parent)
            }
            var directories = Set<String>()
            for parent in matchingParents {
                guard !Task.isCancelled else { return .empty }
                directories.formUnion(ancestors[parent])
            }
            var results: [ProjectFileEntry] = []
            for i in entries.indices {
                if i.isMultiple(of: 128), Task.isCancelled { return .empty }
                if matches[i] || (entries[i].isDirectory && directories.contains(entries[i].path)) {
                    results.append(entries[i])
                }
            }
            visible = results
        }
        let term = ExplorerQuery(query).terms.last
        let exact = term.flatMap { name in
            visible.first { !$0.isDirectory && ($0.path as NSString).lastPathComponent.lowercased() == name }
        }
        return Result(
            entries: visible, fileCount: visible.count { !$0.isDirectory },
            firstFile: exact ?? visible.first { !$0.isDirectory }
        )
    }
}
