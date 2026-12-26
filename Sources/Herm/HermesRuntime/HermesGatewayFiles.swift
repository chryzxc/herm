import Foundation

struct HermesGatewayDirectory: Sendable {
    struct Entry: Identifiable, Sendable {
        let path: String
        let name: String
        let isDirectory: Bool
        let size: Int?
        var id: String { path }
    }

    let path: String
    let entries: [Entry]

    init(_ payload: [String: Any]) throws {
        guard let path = payload["path"] as? String, !path.isEmpty,
            let entries = payload["entries"] as? [[String: Any]]
        else { throw HermesGateway.GatewayError.malformedResponse }
        self.path = path
        var seen = Set<String>()
        self.entries = entries.compactMap { row in
            guard let path = row["path"] as? String, !path.isEmpty, seen.insert(path).inserted,
                let name = row["name"] as? String, !name.isEmpty, let isDirectory = row["is_directory"] as? Bool
            else { return nil }
            return Entry(path: path, name: name, isDirectory: isDirectory, size: row["size"] as? Int)
        }
    }
}

enum HermesGatewayFileRoutes {
    static let previewLimit = 256 * 1024

    static func path(_ route: String, items: [URLQueryItem]) throws -> String {
        var components = URLComponents()
        components.path = route
        components.queryItems = items
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let path = components.string else { throw HermesGateway.GatewayError.malformedResponse }
        return path
    }

    static func filePath(_ route: String, path: String, profileID: String?) throws -> String {
        var items = [URLQueryItem(name: "path", value: path)]
        if let profileID { items.append(URLQueryItem(name: "profile", value: profileID)) }
        return try self.path(route, items: items)
    }

    static func textPreview(_ payload: [String: Any]) throws -> String {
        try text(from: previewData(payload))
    }

    static func text(from data: Data) throws -> String {
        guard !data.contains(0), let text = String(data: data, encoding: .utf8)
        else { throw GatewayConnectionError.unavailable("A text preview is unavailable for this file.") }
        return text
    }

    static func previewData(_ payload: [String: Any]) throws -> Data {
        guard let size = payload["size"] as? Int, size >= 0, size <= previewLimit,
            let value = payload["data_url"] as? String, let comma = value.firstIndex(of: ","),
            value[..<comma].hasSuffix(";base64"), value.utf8.count <= previewLimit * 2,
            let data = Data(base64Encoded: String(value[value.index(after: comma)...])), data.count == size
        else {
            throw GatewayConnectionError.unavailable("The file exceeds 256 KB or the gateway returned incomplete data.")
        }
        return data
    }
}
