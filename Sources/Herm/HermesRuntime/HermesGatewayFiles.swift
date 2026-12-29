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
    static let mediaPreviewLimit = 16 * 1024 * 1024

    /// Images and PDFs routinely exceed the text limit; HTML matches the local widget limit.
    static func previewLimit(for path: String) -> Int {
        switch FilePreviewKind(path: path) {
        case .image, .pdf: mediaPreviewLimit
        case .html: HermesInlinePreview.maxFileBytes
        default: previewLimit
        }
    }

    /// ponytail: copies live until the next launch clears them; evict by age if they pile up.
    private static let copies: URL = {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "HermGatewayFiles", isDirectory: true)
        try? FileManager.default.removeItem(at: root)
        return root
    }()

    static func temporaryCopy(_ data: Data, name: String) throws -> URL {
        let folder = copies.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var url = folder.appendingPathComponent(name, isDirectory: false)
        try data.write(to: url)
        // Another host wrote this file, so Gatekeeper should treat it like any other download.
        var values = URLResourceValues()
        values.quarantineProperties = [
            kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
            kLSQuarantineAgentNameKey as String: "Herm",
        ]
        try url.setResourceValues(values)
        return url
    }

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

    static func previewData(_ payload: [String: Any], limit: Int = previewLimit) throws -> Data {
        try previewData(size: payload["size"] as? Int, dataURL: payload["data_url"] as? String, limit: limit)
    }

    static func previewData(size: Int?, dataURL: String?, limit: Int) throws -> Data {
        if let size, size > limit {
            let maximum = limit >= 1024 * 1024 ? "\(limit / 1024 / 1024) MB" : "\(limit / 1024) KB"
            throw GatewayConnectionError.unavailable("The file exceeds the \(maximum) preview limit.")
        }
        guard let size, size >= 0,
            let value = dataURL, let comma = value.firstIndex(of: ","),
            value[..<comma].hasSuffix(";base64"), value.utf8.count <= limit * 2,
            let data = Data(base64Encoded: String(value[value.index(after: comma)...])), data.count == size
        else {
            throw GatewayConnectionError.unavailable("The gateway returned incomplete file data.")
        }
        return data
    }
}
