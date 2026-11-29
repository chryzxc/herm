import Foundation

enum HermesHostTerminal {
    struct Start: Decodable {
        let terminalId: String
        let cwd: String
    }

    static let metadataPrefix = "\u{0}HERMES_TERMINAL_META:"

    static func start(from text: String) throws -> Start? {
        guard text.hasPrefix(metadataPrefix) else { return nil }
        return try JSONDecoder().decode(Start.self, from: Data(text.dropFirst(metadataPrefix.count).utf8))
    }

    static func request(baseURL: URL, ticket: String, cwd: String, profileID: String?, closing: String?) throws
        -> URLRequest
    {
        var items = [URLQueryItem(name: "ticket", value: ticket), URLQueryItem(name: "cwd", value: cwd)]
        if let profileID { items.append(URLQueryItem(name: "profile", value: profileID)) }
        if let closing {
            items += [URLQueryItem(name: "attach", value: closing), URLQueryItem(name: "action", value: "close")]
        }
        let path = try HermesGatewayFileRoutes.path("/api/host-terminal", items: items)
        let endpoint = try GatewayConnectionSettings.endpoint(baseURL, path)
        guard var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw HermesGateway.GatewayError.malformedResponse
        }
        parts.scheme = baseURL.scheme == "https" ? "wss" : "ws"
        guard let url = parts.url else { throw HermesGateway.GatewayError.malformedResponse }
        return URLRequest(url: url, timeoutInterval: 15)
    }

    static func resize(columns: Int, rows: Int) -> URLSessionWebSocketTask.Message {
        .data(Data("\u{1b}[RESIZE:\(columns);\(rows)]".utf8))
    }
}
