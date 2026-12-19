import CryptoKit
import Foundation

enum DisplayLink {
    static func url(_ base: URL, ticket: String) throws -> URL {
        guard var parts = URLComponents(url: base, resolvingAgainstBaseURL: false),
            let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
            !ticket.isEmpty,
            parts.scheme == "https"
                || (parts.scheme == "http" && ["localhost", "127.0.0.1", "[::1]"].contains(host.lowercased()))
        else { throw URLError(.unsupportedURL) }
        parts.scheme = parts.scheme == "https" ? "wss" : "ws"
        parts.fragment = nil
        if !parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath += "/" }
        parts.percentEncodedPath += "api/display/ws"
        parts.queryItems = [URLQueryItem(name: "display_ticket", value: ticket)]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw URLError(.badURL) }
        return url
    }

    static func owns(_ lease: [String: Any], viewer: String) -> Bool {
        let hash = SHA256.hash(data: Data(viewer.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        return !viewer.isEmpty && lease["holder"] as? String == "human" && lease["viewer_hash"] as? String == hash
    }
}

struct ComputerScope: Equatable {
    let profile: String
    let session: String
    let deviceID = UUID().uuidString

    func matches(_ params: [String: Any]) -> Bool {
        !profile.isEmpty && !session.isEmpty && params["profile"] as? String == profile
            && params["session_id"] as? String == session && params["device_id"] as? String == deviceID
    }

    func accepts(_ params: [String: Any], grant: String?) -> Bool {
        guard let grant, !grant.isEmpty else { return false }
        return matches(params) && params["grant"] as? String == grant
    }
}
