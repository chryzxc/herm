import CryptoKit
import Foundation

enum GitHubRequestError: Error, LocalizedError, Equatable {
    case unauthorized, forbidden, insufficientScopes, notFound, unavailable, malformed, changed
    case rateLimited(Date?)
    var errorDescription: String? {
        switch self {
        case .unauthorized: "GitHub sign-in is required. Check your credentials and retry."
        case .insufficientScopes: "Your GitHub credential needs additional permissions for this operation."
        case .forbidden: "GitHub denied access to this operation. Check repository or Projects permissions."
        case .notFound: "This GitHub resource was not found or is not accessible."
        case .unavailable: "GitHub is unavailable. Your last successful data has been retained."
        case .malformed: "GitHub returned an unreadable response."
        case .changed: "This item changed on GitHub. Refresh and review your changes before saving again."
        case .rateLimited(let date):
            date.map { "GitHub rate limit reached. Retry after \($0.formatted(date: .omitted, time: .shortened))." }
                ?? "GitHub rate limit reached. Retry later."
        }
    }
}

struct GitHubCoverage: Equatable, Sendable {
    var total: Int? = nil
    var loaded = 0
    var partial = false
    var message: String? = nil
    var label: String? {
        partial ? (message ?? "Showing \(loaded) loaded results. Narrow your search for complete coverage.") : nil
    }
}

struct GitHubPage<Item: Sendable>: Sendable {
    var items: [Item]
    var coverage: GitHubCoverage
}

/// Raw payloads never escape the adapter layer into a view or durable state.
struct GitHubRawPage {
    var rows: [[String: Any]]
    var coverage: GitHubCoverage
    var searchLimitReached = false
    var readError: GitHubRequestError? = nil
}

private enum GitHubRateLimitBucket: Hashable {
    case core, search, graphql, global

    init(path: String) {
        if path.hasPrefix("/search/") {
            self = .search
        } else if path == "/graphql" {
            self = .graphql
        } else {
            self = .core
        }
    }
}

private actor GitHubRateLimitGate {
    private var deadlines: [GitHubRateLimitBucket: Date] = [:]

    func check(_ bucket: GitHubRateLimitBucket) throws {
        if let retryAt = [deadlines[bucket], deadlines[.global]].compactMap({ $0 }).max(), retryAt > .now {
            throw GitHubRequestError.rateLimited(retryAt)
        }
    }

    func deferRequests(_ bucket: GitHubRateLimitBucket, until date: Date) {
        deadlines[bucket] = max(deadlines[bucket] ?? date, date)
    }
}

/// Bounded memory-only cache. Credentials themselves never become cache keys.
private actor GitHubSuggestionCache {
    struct Key: Hashable, Sendable {
        let url: URL
        let credential: Data
    }

    struct Page: Sendable {
        let data: Data
        let http: HTTPURLResponse
        let etag: String?
        let cacheControl: String?
        let maxAge: TimeInterval
        let validatedAt = Date.now

        var isFresh: Bool { Date.now.timeIntervalSince(validatedAt) < maxAge }

        init?(data: Data, http: HTTPURLResponse, previous: Page? = nil) {
            let cacheControl = http.value(forHTTPHeaderField: "Cache-Control") ?? previous?.cacheControl
            let directives = (cacheControl ?? "").lowercased()
                .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard !directives.contains("no-store"), data.count <= 4 * 1_024 * 1_024 else { return nil }
            self.data = data
            self.http = previous?.http ?? http
            self.cacheControl = cacheControl
            etag = http.value(forHTTPHeaderField: "ETag") ?? previous?.etag
            let age = directives.first { $0.hasPrefix("max-age=") }.flatMap { Int($0.dropFirst(8)) }
            maxAge = directives.contains("no-cache") ? 0 : TimeInterval(max(0, min(60, age ?? 60)))
        }
    }

    private var pages: [Key: Page] = [:]
    private var bytes = 0

    func page(for key: Key) -> Page? { pages[key] }

    func store(_ page: Page?, for key: Key) {
        bytes -= pages.removeValue(forKey: key)?.data.count ?? 0
        guard let page else { return }
        pages[key] = page
        bytes += page.data.count
        while pages.count > 64 || bytes > 24 * 1_024 * 1_024 {
            guard let oldest = pages.min(by: { $0.value.validatedAt < $1.value.validatedAt })?.key else { break }
            bytes -= pages.removeValue(forKey: oldest)?.data.count ?? 0
        }
    }
}

struct GitHubClient: Sendable {
    private let rateLimit = GitHubRateLimitGate()
    private let suggestionCache: GitHubSuggestionCache?
    private let tokenReader: @Sendable () async -> String?
    let transport: any GitHubIssueTransport
    /// One session for every client so GitHub requests reuse warm TLS connections.
    static let sharedSession = URLSession(configuration: .ephemeral)
    static let taskSuggestions = GitHubClient(cacheSuggestions: true)

    init(
        transport: any GitHubIssueTransport = GitHubClient.sharedSession,
        cacheSuggestions: Bool = false,
        tokenReader: @escaping @Sendable () async -> String? = { await GitHubCodeHostService.localGitHubToken() }
    ) {
        self.transport = transport
        suggestionCache = cacheSuggestions ? GitHubSuggestionCache() : nil
        self.tokenReader = tokenReader
    }

    func request(
        _ path: String, query: [String: String] = [:], method: String = "GET", body: [String: Any]? = nil,
        accept: String = "application/vnd.github+json"
    ) async throws -> Any {
        try await response(path, query: query, method: method, body: body, accept: accept).payload
    }

    private func response(
        _ path: String, query: [String: String] = [:], method: String = "GET", body: [String: Any]? = nil,
        accept: String = "application/vnd.github+json", allowCachedSearch: Bool = false
    ) async throws -> (payload: Any, http: HTTPURLResponse) {
        try Task.checkCancellation()
        let bucket = GitHubRateLimitBucket(path: path)
        // Compare routes contain `...`; reject traversal segments rather than filename punctuation.
        guard path.hasPrefix("/"), !path.hasPrefix("//"), !path.contains("?"), !path.contains("#"),
            let decoded = path.removingPercentEncoding, !decoded.contains("\\"),
            !decoded.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
            var components = URLComponents(string: "https://api.github.com" + path)
        else { throw GitHubRequestError.malformed }
        components.queryItems = query.sorted { $0.key < $1.key }.map(URLQueryItem.init)
        guard let url = components.url else { throw GitHubRequestError.malformed }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = GitHubCodeHostService.requestTimeout
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        let token = await tokenReader()
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let cacheKey: GitHubSuggestionCache.Key?
        let cached: GitHubSuggestionCache.Page?
        if let suggestionCache, let token, path == "/search/issues", method == "GET", body == nil,
            accept == "application/vnd.github+json"
        {
            let key = GitHubSuggestionCache.Key(url: url, credential: Data(SHA256.hash(data: Data(token.utf8))))
            cacheKey = key
            cached = await suggestionCache.page(for: key)
            if allowCachedSearch, let cached, cached.isFresh {
                return (try JSONSerialization.jsonObject(with: cached.data), cached.http)
            }
            request.cachePolicy = .reloadIgnoringLocalCacheData
            if let etag = cached?.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        } else {
            cacheKey = nil
            cached = nil
        }
        try await rateLimit.check(bucket)
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        try Task.checkCancellation()
        let (data, response) = try await transport.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw GitHubRequestError.unavailable }
        if suggestionCache != nil, bucket == .search, (200...304).contains(http.statusCode),
            http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0",
            let reset = Self.rateLimitReset(http), reset > .now
        {
            // This page succeeded. Wait before sending the next one, not after a rejected request.
            await rateLimit.deferRequests(bucket, until: reset)
        }
        if http.statusCode == 304, let suggestionCache, let cacheKey, let cached, cached.etag != nil {
            await suggestionCache.store(.init(data: cached.data, http: http, previous: cached), for: cacheKey)
            return (try JSONSerialization.jsonObject(with: cached.data), cached.http)
        }
        if let limit = Self.rateLimitResponse(http, data: data, bucket: bucket) {
            await rateLimit.deferRequests(limit.bucket, until: limit.date)
            throw GitHubRequestError.rateLimited(limit.date)
        }
        if let suggestionCache, let cacheKey, [401, 403, 404].contains(http.statusCode) {
            await suggestionCache.store(nil, for: cacheKey)
        }
        switch http.statusCode {
        case 200..<300: break
        case 401: throw GitHubRequestError.unauthorized
        case 403: throw GitHubRequestError.forbidden
        case 404: throw GitHubRequestError.notFound
        case 409, 412: throw GitHubRequestError.changed
        default: throw GitHubRequestError.unavailable
        }
        if data.isEmpty { return ([String: Any](), http) }
        guard data.count <= 16 * 1_024 * 1_024 else { throw GitHubRequestError.malformed }
        let payload = try JSONSerialization.jsonObject(with: data)
        if let suggestionCache, let cacheKey, http.statusCode == 200 {
            let search = payload as? [String: Any]
            let complete = search?["items"] is [[String: Any]] && search?["incomplete_results"] as? Bool != true
            await suggestionCache.store(complete ? .init(data: data, http: http) : nil, for: cacheKey)
        }
        return (payload, http)
    }

    private static func rateLimitResponse(_ http: HTTPURLResponse, data: Data, bucket: GitHubRateLimitBucket)
        -> (bucket: GitHubRateLimitBucket, date: Date)?
    {
        guard http.statusCode == 403 || http.statusCode == 429 else { return nil }
        let now = Date.now
        let remaining = http.value(forHTTPHeaderField: "X-RateLimit-Remaining")
        let retryHeader = http.value(forHTTPHeaderField: "Retry-After")
        let message =
            data.count <= 16_384
            ? ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["message"] as? String : nil
        let primary = remaining == "0" || message?.localizedCaseInsensitiveContains("API rate limit exceeded") == true
        guard
            primary || http.statusCode == 429 || retryHeader != nil
                || message?.localizedCaseInsensitiveContains("secondary rate limit") == true
        else { return nil }
        let retry = retryHeader.flatMap(Double.init).flatMap {
            $0.isFinite && $0 > 0 ? now.addingTimeInterval($0) : nil
        }
        let reset = primary ? rateLimitReset(http).flatMap { $0 > now ? $0 : nil } : nil
        return (primary ? bucket : .global, [retry, reset].compactMap { $0 }.max() ?? now.addingTimeInterval(60))
    }

    private static func rateLimitReset(_ http: HTTPURLResponse) -> Date? {
        http.value(forHTTPHeaderField: "X-RateLimit-Reset").flatMap(Double.init).flatMap {
            $0.isFinite ? Date(timeIntervalSince1970: $0) : nil
        }
    }

    func viewerLogin() async -> Result<String, GitHubRequestError> {
        do {
            guard let row = try await request("/user") as? [String: Any],
                let login = row["login"] as? String, !login.isEmpty
            else { return .failure(.malformed) }
            return .success(login)
        } catch let error as GitHubRequestError { return .failure(error) } catch { return .failure(.unavailable) }
    }

    func graphQL(_ query: String, variables: [String: Any] = [:]) async throws -> [String: Any] {
        guard
            let payload = try await request("/graphql", method: "POST", body: ["query": query, "variables": variables])
                as? [String: Any]
        else { throw GitHubRequestError.malformed }
        if let errors = payload["errors"] as? [[String: Any]], !errors.isEmpty {
            if errors.contains(where: { ($0["type"] as? String) == "RATE_LIMITED" }) {
                await rateLimit.deferRequests(.graphql, until: .now.addingTimeInterval(60))
                throw GitHubRequestError.rateLimited(nil)
            }
            if errors.contains(where: { ($0["type"] as? String) == "INSUFFICIENT_SCOPES" }) {
                throw GitHubRequestError.insufficientScopes
            }
            if errors.contains(where: { ($0["type"] as? String) == "FORBIDDEN" }) { throw GitHubRequestError.forbidden }
            throw GitHubRequestError.unavailable
        }
        guard let data = payload["data"] as? [String: Any] else { throw GitHubRequestError.malformed }
        return data
    }

    func pages(
        _ path: String, query: [String: String] = [:], key: String? = nil, search: Bool = false, serial: Bool = false,
        allowCachedSearch: Bool = false, waitForSearchBudgetUntil: Date? = nil, searchPageLimit: Int = 10
    ) async throws -> GitHubRawPage {
        var rows: [[String: Any]] = []
        var coverage = GitHubCoverage()
        let limit = search ? min(10, max(1, searchPageLimit)) : 30
        func parameters(page: Int) -> [String: String] {
            var parameters = query
            parameters["per_page"] = "100"
            parameters["page"] = String(page)
            if search {
                parameters["sort"] = "updated"
                parameters["order"] = "desc"
            }
            return parameters
        }
        func batch(_ raw: Any) throws -> [[String: Any]] {
            guard let batch = (key.flatMap { (raw as? [String: Any])?[$0] } ?? raw) as? [[String: Any]] else {
                throw GitHubRequestError.malformed
            }
            return batch
        }
        /// Folds one page in; returns false once the listing is exhausted.
        func append(_ raw: Any) throws -> Bool {
            let rowsInPage = try batch(raw)
            let payload = raw as? [String: Any]
            rows += rowsInPage
            coverage.loaded = rows.count
            coverage.total = (payload?["total_count"] as? Int) ?? coverage.total
            if payload?["incomplete_results"] as? Bool == true { coverage.partial = true }
            return rowsInPage.count == 100
        }
        func keepPartial(after error: Error) throws -> GitHubRawPage {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            guard !rows.isEmpty else { throw error }
            coverage.partial = true
            coverage.message = "Some results could not be loaded. \(error.localizedDescription)"
            return GitHubRawPage(rows: rows, coverage: coverage, readError: error as? GitHubRequestError)
        }

        func readPage(_ number: Int) async throws -> (payload: Any, http: HTTPURLResponse) {
            let query = parameters(page: number)
            do {
                return try await response(path, query: query, allowCachedSearch: allowCachedSearch)
            } catch GitHubRequestError.rateLimited(let retryAt) {
                guard suggestionCache != nil, search, serial, let retryAt, let waitForSearchBudgetUntil,
                    retryAt <= waitForSearchBudgetUntil
                else { throw GitHubRequestError.rateLimited(retryAt) }
                try await Task.sleep(for: .seconds(max(0, retryAt.timeIntervalSinceNow)))
                return try await response(path, query: query, allowCachedSearch: allowCachedSearch)
            }
        }

        let first = try await readPage(1)
        guard try append(first.payload) else { return GitHubRawPage(rows: rows, coverage: coverage) }
        // Once page 1 states the page count, fetch the rest concurrently instead of one round trip at a time.
        let lastPage = Self.lastPage(first.http, total: coverage.total, search: search)
        if !serial, let last = lastPage, last > 1 {
            let pageNumbers = Array(2...min(last, limit))
            let fetch: @Sendable (Int, [String: String]) async -> PageResult = { [self] page, query in
                do {
                    let pageData = try await response(path, query: query, allowCachedSearch: allowCachedSearch)
                    return PageResult(page: page, result: .success(pageData.payload))
                } catch {
                    return PageResult(page: page, result: .failure(error))
                }
            }
            let results = await withTaskGroup(of: PageResult.self) { group in
                var next = pageNumbers.map { ($0, parameters(page: $0)) }.makeIterator()
                for _ in 0..<6 {
                    guard let (page, query) = next.next() else { break }
                    group.addTask { await fetch(page, query) }
                }
                var results: [Int: Result<Any, Error>] = [:]
                while let fetched = await group.next() {
                    results[fetched.page] = fetched.result
                    if let (page, query) = next.next() { group.addTask { await fetch(page, query) } }
                }
                return results
            }
            for page in pageNumbers {
                do {
                    guard try append(try results[page, default: .failure(GitHubRequestError.unavailable)].get()) else {
                        return GitHubRawPage(rows: rows, coverage: coverage)
                    }
                } catch { return try keepPartial(after: error) }
            }
            if !search, last <= limit, coverage.total == nil {
                return GitHubRawPage(rows: rows, coverage: coverage)
            }
        } else {
            for page in 2..<(max(1, min(lastPage ?? limit, limit)) + 1) {
                do {
                    let next = try await readPage(page)
                    guard try append(next.payload) else {
                        return GitHubRawPage(rows: rows, coverage: coverage)
                    }
                } catch { return try keepPartial(after: error) }
            }
        }
        let searchLimitReached =
            search && !coverage.partial && rows.count == limit * 100
            && (coverage.total ?? 0) > rows.count
        coverage.partial = coverage.partial || (coverage.total.map { $0 > rows.count } ?? true)
        return GitHubRawPage(rows: rows, coverage: coverage, searchLimitReached: searchLimitReached)
    }

    /// Freshly parsed JSON owned by one page fetch; it is never mutated after parsing.
    private struct PageResult: @unchecked Sendable {
        let page: Int
        let result: Result<Any, Error>
    }

    /// The final page number from search `total_count` or the REST `Link: rel="last"` header, when known.
    nonisolated static func lastPage(_ response: HTTPURLResponse, total: Int?, search: Bool) -> Int? {
        if search, let total { return (total + 99) / 100 }
        guard let link = response.value(forHTTPHeaderField: "Link") else { return nil }
        for part in link.split(separator: ",") where part.contains("rel=\"last\"") {
            guard let start = part.firstIndex(of: "<"), let end = part.firstIndex(of: ">"), start < end,
                let components = URLComponents(string: String(part[part.index(after: start)..<end]))
            else { return nil }
            return components.queryItems?.first { $0.name == "page" }?.value.flatMap(Int.init)
        }
        return nil
    }
}
