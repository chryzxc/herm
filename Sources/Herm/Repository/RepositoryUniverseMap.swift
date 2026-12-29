import Foundation

struct RepositoryUniverseMap {
    private(set) var imports: [String: Set<String>] = [:]
    let inventory: Set<String>
    let folders: [String: [String]]
    private(set) var workers: [String: Set<String>] = [:]

    init(paths: [String], indices: [String: RepositorySourceIndex], root: String, reports: [ReportedFileActivity]) {
        inventory = Set(paths)
        folders = Dictionary(grouping: paths) { ($0 as NSString).deletingLastPathComponent }
        include(indices)
        updateWorkers(root: root, reports: reports)
    }

    mutating func include(_ batch: [String: RepositorySourceIndex]) {
        for (file, index) in batch {
            let targets = index.entries.compactMap { index.target(for: $0, inventory: inventory) }
            imports[file] = Set(targets.filter { $0 != file })
        }
    }

    mutating func updateWorkers(root: String, reports: [ReportedFileActivity]) {
        workers.removeAll(keepingCapacity: true)
        let prefix = root + "/"
        for report in reports {
            for raw in report.paths {
                let file = raw.hasPrefix(prefix) ? String(raw.dropFirst(prefix.count)) : raw
                if inventory.contains(file) { workers[file, default: []].insert(report.worker) }
            }
        }
    }

    func visible(folder: String?, query: String, activeOnly: Bool, statuses: [String: String]?) -> [String] {
        let keys = folder.map { [$0] } ?? folders.keys.sorted()
        return keys.flatMap { folders[$0] ?? [] }.filter { path in
            (!activeOnly || statuses?[path] != nil || workers[path] != nil)
                && (query.isEmpty || path.localizedCaseInsensitiveContains(query))
        }
    }
}
