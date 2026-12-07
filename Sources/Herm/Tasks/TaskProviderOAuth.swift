import AppKit
import Foundation

enum TaskProviderOAuthError: Error {
    case unavailable, incomplete, expired
}

struct TaskProviderOAuth: Sendable {
    struct Grant: Codable, Sendable {
        let accessToken: String
        let expiresAt: TimeInterval?
        let refreshTicket: String?

        var needsRefresh: Bool { expiresAt.map { $0 <= Date().timeIntervalSince1970 + 90 } ?? false }

        var isValid: Bool {
            !accessToken.isEmpty && accessToken.utf8.count <= 8192
                && accessToken.utf8.allSatisfy { (33...126).contains($0) }
                && (expiresAt?.isFinite ?? true)
                && (refreshTicket?.utf8.count ?? 0) <= 14500
        }
    }

    private struct Start: Decodable {
        let authorizationUrl: URL
        let ticket: String
    }

    static let configured: Self? = {
        let raw =
            Bundle.main.object(forInfoDictionaryKey: "HermTaskOAuthBrokerURL") as? String
            ?? ProcessInfo.processInfo.environment["HERM_TASK_OAUTH_BROKER_URL"]
        return raw.flatMap { Self(origin: $0) }
    }()

    let origin: URL
    private let transport: TaskProviderReader.Transport
    private let pollInterval: Duration

    init?(
        origin: String, pollInterval: Duration = .seconds(2),
        transport: @escaping TaskProviderReader.Transport = { try await TaskProviderReader.send($0) }
    ) {
        guard var parts = URLComponents(string: origin), parts.scheme == "https", parts.host?.isEmpty == false,
            parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
            parts.path.isEmpty || parts.path == "/"
        else { return nil }
        parts.path = ""
        guard let url = parts.url else { return nil }
        self.origin = url
        self.pollInterval = pollInterval
        self.transport = transport
    }

    func authorize(_ source: TaskSourceKind, open: @MainActor @Sendable (URL) -> Void) async throws -> Grant {
        let (data, _) = try await request(source, action: "start")
        let start = try decode(Start.self, data: data)
        guard Self.allows(start.authorizationUrl, source: source),
            URLComponents(url: start.authorizationUrl, resolvingAgainstBaseURL: false)?
                .queryItems?.filter({ $0.name == "redirect_uri" }).map(\.value) == [
                    endpoint(source, "callback").absoluteString
                ],
            start.ticket.range(of: #"^[A-Za-z0-9_-]{43}$"#, options: .regularExpression) != nil
        else { throw TaskProviderOAuthError.incomplete }
        let deadline = ContinuousClock.now.advanced(by: .seconds(300))
        do {
            try Task.checkCancellation()
            await open(start.authorizationUrl)
            while ContinuousClock.now < deadline {
                try await Task.sleep(for: pollInterval)
                let (data, pending) = try await request(source, action: "poll", ticket: start.ticket)
                if !pending { return try grant(data) }
            }
        } catch {
            cancel(source, ticket: start.ticket)
            throw error
        }
        cancel(source, ticket: start.ticket)
        throw TaskProviderOAuthError.expired
    }

    func refresh(_ source: TaskSourceKind, ticket: String) async throws -> Grant {
        let (data, _) = try await request(source, action: "refresh", payload: ["refresh_ticket": ticket])
        return try grant(data)
    }

    private func cancel(_ source: TaskSourceKind, ticket: String) {
        Task { _ = try? await request(source, action: "cancel", ticket: ticket) }
    }

    private func grant(_ data: Data) throws -> Grant {
        let grant = try decode(Grant.self, data: data)
        guard grant.isValid else { throw TaskProviderOAuthError.incomplete }
        return grant
    }

    private func request(
        _ source: TaskSourceKind, action: String, ticket: String? = nil, payload: [String: String] = [:]
    ) async throws -> (Data, Bool) {
        var request = URLRequest(url: endpoint(source, action))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let ticket { request.setValue("Bearer " + ticket, forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONEncoder().encode(payload)
        let (data, response) = try await transport(request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return (data, false)
        case 202 where action == "poll": return (Data(), true)
        case 400, 401, 403: throw TaskProviderOAuthError.expired
        default: throw TaskProviderOAuthError.unavailable
        }
    }

    private func endpoint(_ source: TaskSourceKind, _ action: String) -> URL {
        origin.appendingPathComponent("v1").appendingPathComponent(source.rawValue).appendingPathComponent(action)
    }

    private func decode<T: Decodable>(_ type: T.Type, data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type, from: data)
    }

    static func allows(_ url: URL, source: TaskSourceKind) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.scheme == "https",
            parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil
        else { return false }
        return switch source {
        case .jira: parts.host == "auth.atlassian.com" && parts.path == "/authorize"
        case .asana: parts.host == "app.asana.com" && parts.path == "/-/oauth_authorize"
        case .clickUp: parts.host == "app.clickup.com" && parts.path == "/api"
        case .gitlab: parts.host == "gitlab.com" && parts.path == "/oauth/authorize"
        case .github: false
        }
    }

    @MainActor static func openInBrowser(_ url: URL) {
        let workspace = NSWorkspace.shared
        if let chrome = workspace.urlForApplication(withBundleIdentifier: "com.google.Chrome") {
            workspace.open([url], withApplicationAt: chrome, configuration: NSWorkspace.OpenConfiguration())
        } else {
            workspace.open(url)
        }
    }
}
