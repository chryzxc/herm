import Foundation

/// Composes only named reads. A registry row is a candidate, not permission to read it.
@MainActor
struct HermesNativeSessionHistory {
    enum Invalid: Error { case query, response }
    let url: URLComponents
    let sidebar: Bool
    let limit: Int
    let offset: Int
    let archived: Bool

    init?(_ path: String) throws {
        guard let url = URLComponents(string: path),
            ["/api/profiles/sessions", "/api/profiles/sessions/sidebar"].contains(url.path)
        else { return nil }
        let items = url.queryItems ?? []
        let selectors = items.filter { ["profile", "recents_profile"].contains($0.name) }
        guard selectors.contains(where: { $0.value == "all" }) else { return nil }
        guard selectors.allSatisfy({ $0.value == "all" }), Set(items.map(\.name)).count == items.count else {
            throw Invalid.query
        }
        let sidebar = url.path.hasSuffix("/sidebar")
        func number(_ key: String, _ fallback: Int, _ range: ClosedRange<Int>) throws -> Int {
            guard let item = items.first(where: { $0.name == key }) else { return fallback }
            guard let value = item.value.flatMap(Int.init), range.contains(value) else { throw Invalid.query }
            return value
        }
        self.url = url
        self.sidebar = sidebar
        limit = try number(sidebar ? "recents_limit" : "limit", 20, 1...500)
        offset = try number("offset", 0, 0...100_000)
        archived = items.contains(URLQueryItem(name: "archived", value: "only"))
    }

    func read(_ fetch: (String) async throws -> [String: Any]) async throws -> [String: Any] {
        let profiles = try await profileNames(fetch)
        var rows: [[String: Any]] = []
        var totals: [String: Int] = [:]
        var errors: [[String: String]] = []
        var storage: [String: String] = [:]
        for name in profiles {
            do {
                let page = try await prefix(name, fetch: fetch)
                totals[name] = page.total
                rows += page.rows
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if let failure = error as? StorageFailure { storage[name] = failure.state }
                errors.append(["profile": name, "error": "Session history unavailable."])
            }
        }
        try Task.checkCancellation()
        let created = url.queryItems?.contains(URLQueryItem(name: "order", value: "created")) == true
        let raw = UncheckedTranscriptValue(value: rows)
        let worker = Task.detached(priority: Task.currentPriority) { [offset, limit, archived] in
            try UncheckedTranscriptValue(
                value: Self.sessionWindow(raw.value, created: created, offset: offset, limit: limit, archived: archived)
            )
        }
        let sessions = try await withTaskCancellationHandler {
            try await worker.value.value
        } onCancel: {
            worker.cancel()
        }
        try Task.checkCancellation()
        var result: [String: Any] = ["errors": errors, "storage": storage]
        if sidebar {
            result["recents"] =
                totals.isEmpty && !errors.isEmpty ? ["failed": true, "retry": true] : ["sessions": sessions]
        } else {
            result["sessions"] = sessions
            result["profile_totals"] = totals
            result["total"] = try totals.values.reduce(0) { sum, count in
                let (value, overflow) = sum.addingReportingOverflow(count)
                guard !overflow else { throw Invalid.response }
                return value
            }
            result["offset"] = offset
            result["limit"] = limit
        }
        return result
    }

    /// Walk each authority forward once, with newer pages from every profile arriving first.
    func scanArchive(
        fetch: (String) async throws -> [String: Any], onPage: @MainActor ([[String: Any]]) async -> Void
    ) async throws -> Bool {
        guard !sidebar, offset == 0 else { throw Invalid.query }
        var pending = try await profileNames(fetch).map { (profile: $0, offset: 0, total: Optional<Int>.none) }
        var lastIDs: [String: String] = [:]
        var incomplete = false
        while !pending.isEmpty {
            let batch = pending
            pending.removeAll(keepingCapacity: true)
            for cursor in batch {
                try Task.checkCancellation()
                do {
                    let page = try await namedPage(
                        cursor.profile, offset: cursor.offset, limit: limit, previousTotal: cursor.total, fetch: fetch)
                    let eligible = archived ? page.rows.filter { $0["archived"] as? Bool == true } : page.rows
                    let window = Array(eligible.prefix(limit))
                    if let lastID = window.last?["id"] as? String {
                        guard lastIDs[cursor.profile] != lastID else {
                            incomplete = true
                            continue
                        }
                        lastIDs[cursor.profile] = lastID
                    }
                    let next = cursor.offset + window.count
                    if !window.isEmpty { await onPage(window) }
                    try Task.checkCancellation()
                    if next < page.total {
                        if window.isEmpty || next > 100_000 {
                            incomplete = true
                        } else {
                            pending.append((cursor.profile, next, page.total))
                        }
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    incomplete = true
                }
            }
        }
        return incomplete
    }

    private func profileNames(_ fetch: (String) async throws -> [String: Any]) async throws -> [String] {
        let registry = try await fetch("/api/profiles")
        guard let profiles = registry["profiles"] as? [[String: Any]], profiles.count <= 1024 else {
            throw Invalid.response
        }
        var seen = Set<String>()
        return try profiles.map { entry in
            guard let name = entry["name"] as? String, name != "all",
                name.range(of: #"\A[a-z0-9][a-z0-9_-]{0,63}\z"#, options: .regularExpression) != nil,
                seen.insert(name).inserted
            else { throw Invalid.response }
            return name
        }
    }

    nonisolated private static func sessionWindow(
        _ source: [[String: Any]], created: Bool, offset: Int, limit: Int, archived: Bool
    ) throws -> [[String: Any]] {
        let ranked = try source.map { row in
            try Task.checkCancellation()
            let recent =
                created
                ? nil
                : ["last_activity_at", "updated_at", "last_active", "last_message_at"].lazy
                    .compactMap { DockModel.dateValue(row[$0]) }.first
            let time = recent?.timeIntervalSince1970 ?? (row["started_at"] as? NSNumber)?.doubleValue ?? 0
            return (row: row, time: time)
        }.sorted { $0.time > $1.time }
        let rows = ranked.map(\.row)
        let eligible = archived ? rows.filter { $0["archived"] as? Bool == true } : rows
        let window = eligible.dropFirst(offset).prefix(limit)
        let pins = eligible.dropFirst(offset + limit).filter { $0["pinned"] as? Bool == true }
        var sessions = Array(window) + pins
        if archived { sessions += rows.filter { $0["archived"] as? Bool != true && $0["pinned"] as? Bool == true } }
        return sessions
    }

    private struct StorageFailure: Error { let state: String }

    private func prefix(_ profile: String, fetch: (String) async throws -> [String: Any]) async throws -> (
        rows: [[String: Any]], total: Int
    ) {
        var collected: [[String: Any]] = []
        var seen = Set<String>()
        var cursor = 0
        var count = 0
        var total: Int?
        let want = offset + limit
        repeat {
            try Task.checkCancellation()
            let size = min(500, want - (archived ? count : cursor))
            let page = try await namedPage(profile, offset: cursor, limit: size, previousTotal: total, fetch: fetch)
            if total == nil { total = page.total }
            let expected = total ?? page.total
            let before = seen.count
            for row in page.rows {
                if let id = row["id"] as? String, seen.insert(id).inserted {
                    collected.append(row)
                    if !archived || row["archived"] as? Bool == true { count += 1 }
                }
            }
            // A named gateway may cap a page below the requested size. Appended
            // pins beyond the requested window must not advance the cursor.
            cursor += min(size, page.rows.count)
            if sidebar || (archived ? count : cursor) >= min(expected, want) { return (collected, expected) }
            guard seen.count > before, cursor <= 100_000 else { throw Invalid.response }
        } while true
    }

    private func namedPage(
        _ profile: String, offset: Int, limit: Int, previousTotal: Int?, fetch: (String) async throws -> [String: Any]
    ) async throws -> (rows: [[String: Any]], total: Int) {
        var query = url
        var items = (url.queryItems ?? []).filter {
            !["profile", "recents_profile", "offset", "limit"].contains($0.name)
        }
        items.append(.init(name: sidebar ? "recents_profile" : "profile", value: profile))
        if sidebar, url.queryItems?.contains(where: { $0.name == "profile" }) == true {
            items.append(.init(name: "profile", value: profile))
        }
        if !sidebar {
            items += [.init(name: "limit", value: String(limit)), .init(name: "offset", value: String(offset))]
        }
        query.queryItems = items
        guard let path = query.string else { throw Invalid.query }
        let body = UncheckedTranscriptValue(value: try await fetch(path))
        // Bridging hundreds of rows is a visible hitch when a sidebar poll lands mid-scroll.
        let worker = Task.detached(priority: Task.currentPriority) { [sidebar] in
            try UncheckedTranscriptValue(
                value: Self.pageRows(body.value, profile: profile, sidebar: sidebar, previousTotal: previousTotal))
        }
        return try await withTaskCancellationHandler {
            try await worker.value.value
        } onCancel: {
            worker.cancel()
        }
    }

    nonisolated private static func pageRows(
        _ body: [String: Any], profile: String, sidebar: Bool, previousTotal: Int?
    ) throws -> (rows: [[String: Any]], total: Int) {
        if let state = (body["storage"] as? [String: String])?[profile] { throw StorageFailure(state: state) }
        guard (body["errors"] as? [[String: Any]] ?? []).isEmpty,
            let slice = sidebar ? body["recents"] as? [String: Any] : body,
            slice["failed"] as? Bool != true, let rows = slice["sessions"] as? [[String: Any]],
            let total = sidebar ? rows.count : (body["total"] as? Int ?? previousTotal), total >= 0,
            rows.allSatisfy({ $0["profile"] as? String == profile && ($0["id"] as? String)?.isEmpty == false })
        else { throw Invalid.response }
        return (rows, total)
    }
}
