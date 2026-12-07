import Foundation

/// Credentials are owned by Keychain, never by the Tasks projection or Hermes.
struct TaskProviderCredential: Codable, Sendable {
    struct JiraSite: Codable, Equatable, Sendable {
        let site: String
        let cloudID: UUID?
    }

    static let maxJiraSites = 20
    let site: String
    let email: String
    var token: String
    var cloudID: UUID? = nil
    var oauth: TaskProviderOAuth.Grant? = nil
    var brokerOrigin: URL? = nil
    var jiraSites: [JiraSite]? = nil

    var accessToken: String { oauth?.accessToken ?? token }

    var configuredJiraSites: [JiraSite] {
        jiraSites ?? (site.isEmpty ? [] : [.init(site: site, cloudID: cloudID)])
    }

    var resolvedJiraSites: [(URL, UUID?)]? {
        let sites = configuredJiraSites
        guard !sites.isEmpty, sites.count <= Self.maxJiraSites else { return nil }
        let resolved = sites.compactMap { entry in Self.jiraOrigin(entry.site).map { ($0, entry.cloudID) } }
        let cloudIDs = sites.compactMap(\.cloudID)
        guard resolved.count == sites.count, Set(resolved.map(\.0)).count == sites.count,
            cloudIDs.isEmpty || Set(cloudIDs).count == sites.count
        else { return nil }
        return resolved
    }

    static func jiraOrigin(_ input: String) -> URL? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: value.contains("://") ? value : "https://" + value),
            parts.scheme == "https", let host = parts.host?.lowercased(),
            host.range(of: #"^[a-z0-9][a-z0-9-]*\.atlassian\.net$"#, options: .regularExpression) != nil,
            parts.user == nil, parts.password == nil, parts.port == nil, parts.query == nil, parts.fragment == nil,
            parts.path.isEmpty || parts.path == "/"
        else { return nil }
        return URL(string: "https://" + host)
    }
}

enum TaskProviderReadError: Error, Equatable {
    case invalidAccount, unavailable, unauthorized, invalidResponse
}

private final class TaskProviderRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

struct TaskProviderReader: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private static let maxResponseBytes = 2_000_000

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        return URLSession(configuration: configuration, delegate: TaskProviderRedirectGuard(), delegateQueue: nil)
    }()

    private let transport: Transport

    init(transport: @escaping Transport = { try await TaskProviderReader.send($0) }) {
        self.transport = transport
    }

    static func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return (Data(), response) }
        guard response.expectedContentLength <= maxResponseBytes else { throw TaskProviderReadError.invalidResponse }
        var data = Data()
        if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
        for try await byte in bytes {
            guard data.count < maxResponseBytes else { throw TaskProviderReadError.invalidResponse }
            data.append(byte)
        }
        return (data, response)
    }

    struct Result: Sendable {
        var items: [TaskSourceItem] = []
        var partial = false
    }

    func read(_ source: TaskSourceKind, credential: TaskProviderCredential) async throws -> Result {
        switch source {
        case .jira: return try await jira(credential)
        case .asana: return try await asana(credential.accessToken)
        case .clickUp:
            return try await clickUp(credential.oauth == nil ? credential.token : "Bearer " + credential.accessToken)
        case .gitlab: return try await gitLab(credential)
        case .github: throw TaskProviderReadError.invalidAccount
        }
    }

    private func get(
        _ base: URL, _ path: String, _ authorization: String, _ query: [URLQueryItem] = []
    ) async throws -> [String: Any] {
        try await get(base, path, authorization, query, as: [String: Any].self)
    }

    private func get<Value>(
        _ base: URL, _ path: String, _ authorization: String, _ query: [URLQueryItem],
        as type: Value.Type, header: String = "Authorization"
    ) async throws -> Value {
        try Task.checkCancellation()
        guard var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw TaskProviderReadError.invalidAccount
        }
        parts.path = path
        parts.queryItems = query.isEmpty ? nil : query
        guard let url = parts.url else { throw TaskProviderReadError.invalidAccount }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(authorization, forHTTPHeaderField: header)
        let (data, response) = try await transport(request)
        guard let response = response as? HTTPURLResponse else { throw TaskProviderReadError.invalidResponse }
        if response.statusCode == 401 || response.statusCode == 403 { throw TaskProviderReadError.unauthorized }
        guard response.statusCode == 200 else { throw TaskProviderReadError.unavailable }
        guard data.count <= Self.maxResponseBytes, let payload = try JSONSerialization.jsonObject(with: data) as? Value
        else {
            throw TaskProviderReadError.invalidResponse
        }
        return payload
    }

    private func gitLab(_ credential: TaskProviderCredential) async throws -> Result {
        let base = URL(string: "https://gitlab.com")!
        let oauth = credential.oauth != nil
        var result = Result()
        for page in 1...3 {
            let issues = try await get(
                base, "/api/v4/issues", oauth ? "Bearer " + credential.accessToken : credential.token,
                [
                    .init(name: "scope", value: "assigned_to_me"), .init(name: "state", value: "opened"),
                    .init(name: "order_by", value: "updated_at"), .init(name: "sort", value: "desc"),
                    .init(name: "page", value: String(page)), .init(name: "per_page", value: "50"),
                ], as: [[String: Any]].self, header: oauth ? "Authorization" : "PRIVATE-TOKEN")
            result.items += issues.compactMap { row in
                guard let title = row["title"] as? String, let url = providerLink(row["web_url"], host: "gitlab.com"),
                    let source = TaskSourceLink.parse(url.absoluteString), source.kind == .gitlab
                else { return nil }
                let status: TaskSourceStatus? =
                    switch row["state"] as? String {
                    case "opened": .reported("Open", category: .todo)
                    case "closed": .reported("Closed", category: .done)
                    default: nil
                    }
                return item(.gitlab, title, source.label, url, parseDate(row["updated_at"] as? String), status: status)
            }
            if issues.count < 50 { return result }
        }
        result.partial = true
        return result
    }

    private func jira(_ credential: TaskProviderCredential) async throws -> Result {
        if let oauth = credential.oauth { return try await jiraOAuth(oauth) }
        guard let sites = credential.resolvedJiraSites, !credential.email.isEmpty else {
            throw TaskProviderReadError.invalidAccount
        }
        let auth = "Basic " + Data("\(credential.email):\(credential.token)".utf8).base64EncodedString()
        return try await jiraIssues(sites: sites, authorization: auth)
    }

    private func jiraOAuth(_ grant: TaskProviderOAuth.Grant) async throws -> Result {
        let auth = "Bearer " + grant.accessToken
        let api = URL(string: "https://api.atlassian.com")!
        let resources = try await get(api, "/oauth/token/accessible-resources", auth, [], as: [[String: Any]].self)
        let sites = resources.compactMap { resource -> (URL, UUID)? in
            guard let scopes = resource["scopes"] as? [String], scopes.contains("read:jira-work"),
                let rawURL = resource["url"] as? String, let site = TaskProviderCredential.jiraOrigin(rawURL),
                let id = (resource["id"] as? String).flatMap(UUID.init(uuidString:))
            else { return nil }
            return (site, id)
        }
        guard !sites.isEmpty else { throw TaskProviderReadError.unauthorized }
        var result = try await jiraIssues(sites: sites.prefix(10).map { ($0.0, Optional($0.1)) }, authorization: auth)
        result.partial = result.partial || sites.count > 10
        return result
    }

    private func jiraIssues(sites: [(URL, UUID?)], authorization: String) async throws -> Result {
        var result = Result()
        var succeeded = false
        var lastError: Error?
        for (site, id) in sites {
            do {
                let page = try await jiraIssues(site: site, cloudID: id, authorization: authorization)
                result.items += page.items
                result.partial = result.partial || page.partial
                succeeded = true
            } catch {
                try Task.checkCancellation()
                result.partial = true
                lastError = error
            }
        }
        if !succeeded, let lastError { throw lastError }
        return result
    }

    private func jiraIssues(site: URL, cloudID: UUID?, authorization: String) async throws -> Result {
        var result = Result()
        var cursor: String?
        for _ in 0..<3 {
            var query = [
                URLQueryItem(
                    name: "jql", value: "assignee = currentUser() AND statusCategory != Done ORDER BY updated DESC"),
                URLQueryItem(name: "fields", value: "summary,updated,status"),
                URLQueryItem(name: "maxResults", value: "50"),
            ]
            if let cursor { query.append(.init(name: "nextPageToken", value: cursor)) }
            let api = cloudID == nil ? site : URL(string: "https://api.atlassian.com")!
            let prefix = cloudID.map { "/ex/jira/\($0.uuidString.lowercased())" } ?? ""
            let payload = try await get(api, prefix + "/rest/api/3/search/jql", authorization, query)
            result.items += try rows(payload, key: "issues").compactMap { row in
                guard let key = row["key"] as? String,
                    key.range(of: #"^[A-Z][A-Z0-9]*-[0-9]+$"#, options: .regularExpression) != nil,
                    let fields = row["fields"] as? [String: Any], let title = fields["summary"] as? String
                else { return nil }
                return item(
                    .jira, title, key, site.appendingPathComponent("browse").appendingPathComponent(key),
                    parseDate(fields["updated"] as? String), status: Self.jiraStatus(fields["status"]))
            }
            cursor = payload["nextPageToken"] as? String
            if cursor == nil { return result }
        }
        result.partial = true
        return result
    }

    private func asana(_ token: String) async throws -> Result {
        let base = URL(string: "https://app.asana.com")!
        let auth = "Bearer " + token
        let workspaces = try await get(base, "/api/1.0/workspaces", auth, [.init(name: "limit", value: "10")])
        let spaces = try rows(workspaces, key: "data")
        var result = Result(partial: workspaces["next_page"] is [String: Any])
        for space in spaces.prefix(10) {
            guard let id = identifier(space["gid"]) else { throw TaskProviderReadError.invalidResponse }
            var offset: String?
            for _ in 0..<3 {
                var query = [
                    URLQueryItem(name: "assignee", value: "me"), .init(name: "workspace", value: id),
                    .init(name: "completed_since", value: "now"), .init(name: "limit", value: "50"),
                    .init(
                        name: "opt_fields", value: "name,permalink_url,modified_at,completed,memberships.section.name"),
                ]
                if let offset { query.append(.init(name: "offset", value: offset)) }
                let payload = try await get(base, "/api/1.0/tasks", auth, query)
                result.items += try rows(payload, key: "data").compactMap { row in
                    guard row["completed"] as? Bool == false, let id = identifier(row["gid"]),
                        let title = row["name"] as? String,
                        let url = providerLink(row["permalink_url"], host: "app.asana.com")
                    else { return nil }
                    return item(
                        .asana, title, "Asana #" + id, url, parseDate(row["modified_at"] as? String),
                        status: Self.asanaStatus(row))
                }
                offset = (payload["next_page"] as? [String: Any])?["offset"] as? String
                if offset == nil { break }
            }
            result.partial = result.partial || offset != nil
        }
        return result
    }

    private func clickUp(_ token: String) async throws -> Result {
        let base = URL(string: "https://api.clickup.com")!
        let viewer = try await get(base, "/api/v2/user", token)
        guard let user = viewer["user"] as? [String: Any], let userID = identifier(user["id"]) else {
            throw TaskProviderReadError.invalidResponse
        }
        let response = try await get(base, "/api/v2/team", token)
        let teams = try rows(response, key: "teams")
        var result = Result(partial: teams.count > 10)
        for team in teams.prefix(10) {
            guard let id = identifier(team["id"]) else { throw TaskProviderReadError.invalidResponse }
            for page in 0..<3 {
                let payload = try await get(
                    base, "/api/v2/team/\(id)/task", token,
                    [
                        .init(name: "assignees[]", value: userID), .init(name: "include_closed", value: "false"),
                        .init(name: "order_by", value: "updated"), .init(name: "reverse", value: "true"),
                        .init(name: "page", value: String(page)),
                    ])
                let tasks = try rows(payload, key: "tasks")
                result.items += tasks.compactMap { row in
                    guard let id = identifier(row["id"]), let title = row["name"] as? String,
                        let url = providerLink(row["url"], host: "app.clickup.com")
                    else { return nil }
                    let updated = (row["date_updated"] as? String).flatMap(Double.init).flatMap {
                        $0.isFinite ? Date(timeIntervalSince1970: $0 / 1000) : nil
                    }
                    let status = row["status"] as? [String: Any]
                    let type = status?["type"] as? String
                    return item(
                        .clickUp, title, "ClickUp #" + id, url, updated,
                        status: .reported(status?["status"], category: type == "closed" || type == "done" ? .done : nil)
                    )
                }
                if payload["last_page"] as? Bool == true || tasks.count < 100 { break }
                if page == 2 { result.partial = true }
            }
        }
        return result
    }

    private func rows(_ payload: [String: Any], key: String) throws -> [[String: Any]] {
        guard let rows = payload[key] as? [[String: Any]] else { throw TaskProviderReadError.invalidResponse }
        return rows
    }

    private func identifier(_ value: Any?) -> String? {
        let id = (value as? String) ?? (value as? Int).map(String.init)
        guard let id, id.range(of: #"^[a-zA-Z0-9_-]{1,80}$"#, options: .regularExpression) != nil else { return nil }
        return id
    }

    private func providerLink(_ raw: Any?, host: String) -> URL? {
        guard let value = raw as? String, let parts = URLComponents(string: value),
            parts.scheme == "https", parts.host == host, parts.user == nil, parts.password == nil, parts.port == nil
        else { return nil }
        return parts.url
    }

    private func parseDate(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        return ISO8601Parsing.fractionalDate(raw) ?? ISO8601Parsing.date(raw)
    }

    private static func jiraStatus(_ raw: Any?) -> TaskSourceStatus? {
        guard let status = raw as? [String: Any], let name = status["name"] as? String else { return nil }
        let key = (status["statusCategory"] as? [String: Any])?["key"] as? String
        let namedCategory = TaskSourceStatus.category(for: name)
        let category: TaskSourceStatus.Category =
            switch key {
            case "done": .done
            case "new": .todo
            case "indeterminate": namedCategory == .todo || namedCategory == .done ? .inProgress : namedCategory
            default: namedCategory
            }
        return .reported(name, category: category)
    }

    private static func asanaStatus(_ row: [String: Any]) -> TaskSourceStatus? {
        let memberships = row["memberships"] as? [[String: Any]] ?? []
        let names = Set(
            memberships.compactMap {
                (($0["section"] as? [String: Any])?["name"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }.filter { !$0.isEmpty })
        if names.count == 1, let name = names.first {
            let category = TaskSourceStatus.category(for: name)
            return .reported(name, category: category == .done ? .todo : category)
        }
        return .reported("Incomplete", category: .todo)
    }

    private func item(
        _ kind: TaskSourceKind, _ title: String, _ reference: String, _ url: URL, _ updated: Date?,
        status: TaskSourceStatus?
    ) -> TaskSourceItem {
        TaskSourceItem(
            kind: kind, repository: "", number: 0, isPullRequest: false, title: String(title.prefix(500)), body: "",
            url: url, updatedAt: updated, reason: .assigned, labels: [], providerReference: reference,
            providerStatus: status)
    }
}
