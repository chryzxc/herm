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
        let registry = try await fetch("/api/profiles")
        guard let profiles = registry["profiles"] as? [[String: Any]], profiles.count <= 1024 else {
            throw Invalid.response
        }
        var rows: [[String: Any]] = []
        var totals: [String: Int] = [:]
        var errors: [[String: String]] = []
        var storage: [String: String] = [:]
        var seenNames = Set<String>()
        for entry in profiles {
            guard let name = entry["name"] as? String, name != "all",
                name.range(of: #"\A[a-z0-9][a-z0-9_-]{0,63}\z"#, options: .regularExpression) != nil,
                seenNames.insert(name).inserted
            else { throw Invalid.response }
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
        func time(_ row: [String: Any]) -> Double {
            if !created {
                for key in ["last_activity_at", "updated_at", "last_active", "last_message_at"] {
                    if let date = DockModel.dateValue(row[key]) { return date.timeIntervalSince1970 }
                }
            }
            return (row["started_at"] as? NSNumber)?.doubleValue ?? 0
        }
        rows.sort { time($0) > time($1) }
        let eligible = archived ? rows.filter { $0["archived"] as? Bool == true } : rows
        let window = eligible.dropFirst(offset).prefix(limit)
        let pins = eligible.dropFirst(offset + limit).filter { $0["pinned"] as? Bool == true }
        var sessions = Array(window) + pins
        if archived { sessions += rows.filter { $0["archived"] as? Bool != true && $0["pinned"] as? Bool == true } }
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
            var query = url
            var items = (url.queryItems ?? []).filter {
                !["profile", "recents_profile", "offset", "limit"].contains($0.name)
            }
            let size = min(500, want - (archived ? count : cursor))
            items.append(URLQueryItem(name: sidebar ? "recents_profile" : "profile", value: profile))
            if sidebar, url.queryItems?.contains(where: { $0.name == "profile" }) == true {
                items.append(URLQueryItem(name: "profile", value: profile))
            }
            if !sidebar {
                items += [.init(name: "limit", value: String(size)), .init(name: "offset", value: String(cursor))]
            }
            query.queryItems = items
            guard let path = query.string else { throw Invalid.query }
            let body = try await fetch(path)
            if let state = (body["storage"] as? [String: String])?[profile] { throw StorageFailure(state: state) }
            guard (body["errors"] as? [[String: Any]] ?? []).isEmpty,
                let slice = sidebar ? body["recents"] as? [String: Any] : body,
                slice["failed"] as? Bool != true, let page = slice["sessions"] as? [[String: Any]]
            else { throw Invalid.response }
            if sidebar { total = page.count } else if total == nil { total = body["total"] as? Int }
            guard let total, total >= 0 else { throw Invalid.response }
            let before = seen.count
            for row in page {
                guard row["profile"] as? String == profile, let id = row["id"] as? String, !id.isEmpty else {
                    throw Invalid.response
                }
                if seen.insert(id).inserted {
                    collected.append(row)
                    if !archived || row["archived"] as? Bool == true { count += 1 }
                }
            }
            cursor += size
            if sidebar || (archived ? count : cursor) >= min(total, want) { return (collected, total) }
            guard seen.count > before, cursor <= 100_000 else { throw Invalid.response }
        } while true
    }
}
