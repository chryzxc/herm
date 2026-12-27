import Foundation

/// Reported paths within a single session. Never infer ownership from the checkout or match basenames.
struct SessionWorkerFileMap: Sendable {
    enum Node: Hashable {
        case worker(String)
        case file(String)
    }

    struct Link: Hashable {
        let worker: String
        let path: String
    }

    enum Access: String {
        case read = "Read"
        case wrote = "Wrote"
        case both = "Read and wrote"
    }

    struct Page {
        let workers: [String]
        let paths: [String]
        let links: [Link]
    }

    static let pageSize = 4
    static let reportLimit = 16_384
    private(set) var truncated = false
    private var reportOrder: [String] = []
    private(set) var workers: [String: HermesSubagent] = [:]
    private(set) var titles: [String: String] = [:]
    private(set) var links: [Node: [Link]] = [:]
    private(set) var access: [Link: Access] = [:]
    private(set) var writers: [String: Int] = [:]
    private(set) var pages: [Page] = []
    private(set) var pageForLink: [Link: Int] = [:]

    /// The journal also publishes progress, timing and usage. A tool tick with the
    /// same worker identities, labels and file reports needs no new index.
    func matches(_ reports: [HermesSubagent]) -> Bool {
        var count = 0
        for worker in reports where !worker.filesRead.isEmpty || !worker.filesWritten.isEmpty {
            if worker.id.isEmpty { continue }
            if truncated, reportOrder[count] != worker.id { return false }
            guard !Task.isCancelled, let stored = workers[worker.id],
                stored.filesRead == worker.filesRead, stored.filesWritten == worker.filesWritten,
                stored.name == worker.name, stored.profileID == worker.profileID, stored.role == worker.role,
                stored.modelRoute == worker.modelRoute, stored.goal == worker.goal
            else { return false }
            count += 1
            if truncated, count == reportOrder.count { return true }
        }
        return !truncated && count == workers.count
    }

    init(_ reports: [HermesSubagent]) throws {
        var paths: [String] = []
        var remaining = Self.reportLimit
        outer: for worker in reports {
            try Task.checkCancellation()
            guard !worker.id.isEmpty, !worker.filesRead.isEmpty || !worker.filesWritten.isEmpty else { continue }
            reportOrder.append(worker.id)
            workers[worker.id] = worker
            titles[worker.id] = SessionSubagentJournalProjection.title(worker)
            for (list, kind) in [(worker.filesWritten, Access.wrote), (worker.filesRead, Access.read)] {
                for path in list {
                    guard remaining > 0 else {
                        truncated = true
                        break outer
                    }
                    remaining -= 1
                    if remaining.isMultiple(of: 128) { try Task.checkCancellation() }
                    guard !path.isEmpty else { continue }
                    let link = Link(worker: worker.id, path: path)
                    if let prior = access[link] {
                        if prior == .read && kind == .wrote { writers[path, default: 0] += 1 }
                        if prior != kind { access[link] = .both }
                        continue
                    }
                    if links[.file(path)] == nil { paths.append(path) }
                    if kind == .wrote { writers[path, default: 0] += 1 }
                    access[link] = kind
                    links[.worker(worker.id), default: []].append(link)
                    links[.file(path), default: []].append(link)
                }
            }
        }

        // Keep source order within each group. Page the actual edges, never the Cartesian product.
        let ordered = paths.filter { writers[$0, default: 0] > 1 } + paths.filter { writers[$0, default: 0] <= 1 }
        for start in stride(from: 0, to: ordered.count, by: Self.pageSize) {
            try Task.checkCancellation()
            var ids: [String] = []
            var byWorker: [String: [Link]] = [:]
            let group = ordered[start...].prefix(Self.pageSize)
            for path in group {
                for link in links[.file(path)] ?? [] {
                    if byWorker[link.worker] == nil { ids.append(link.worker) }
                    byWorker[link.worker, default: []].append(link)
                }
            }
            for offset in stride(from: 0, to: ids.count, by: Self.pageSize) {
                try Task.checkCancellation()
                let workers = Array(ids[offset...].prefix(Self.pageSize))
                let edges = workers.flatMap { byWorker[$0] ?? [] }
                let visible = Set(edges.map(\.path))
                for edge in edges { pageForLink[edge] = pages.count }
                pages.append(Page(workers: workers, paths: group.filter { visible.contains($0) }, links: edges))
            }
        }
    }

    func pageIndex(for link: Link?, preferredWorker: String?) -> Int {
        if let link, let index = pageForLink[link] { return index }
        if let preferredWorker, let first = links[.worker(preferredWorker)]?.first {
            return pageForLink[first] ?? 0
        }
        return 0
    }
}
