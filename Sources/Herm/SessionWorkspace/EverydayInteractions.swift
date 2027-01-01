import Foundation

enum TabCloseRange: String, CaseIterable {
    case others = "Close other tabs"
    case left = "Close tabs to the left"
    case right = "Close tabs to the right"
    func targets(_ ids: [String], anchor: String, eligible: Set<String>) -> [String] {
        guard let pivot = ids.firstIndex(of: anchor) else { return [] }
        return ids.indices.compactMap { i in
            guard eligible.contains(ids[i]), i != pivot else { return nil }
            switch self {
            case .left where i > pivot, .right where i < pivot: return nil
            default: return ids[i]
            }
        }
    }
}

struct ExplorerQuery {
    let terms: [String]
    let line: Int?
    init(_ raw: String) {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !path.contains("://"), let colon = path.lastIndex(of: ":"), colon != path.startIndex,
            let n = Int(path[path.index(after: colon)...]), n > 0
        {
            path = String(path[..<colon])
            line = n
        } else {
            line = nil
        }
        terms = path.split(whereSeparator: \.isWhitespace).map(String.init)
    }
    func matches(_ path: String) -> Bool {
        let folded = path.lowercased()
        return terms.allSatisfy { folded.contains($0) }
    }
}

enum InspectorAddress {
    static func isLocal(_ host: String) -> Bool {
        let name = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        return ["localhost", "::1", "::", "0.0.0.0", "0:0:0:0:0:0:0:1"].contains(name) || name.hasSuffix(".localhost")
            || name.hasPrefix("127.") || name.hasPrefix("::ffff:127.")
    }
    static func parse(_ raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("?") {
            let query = text.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !query.isEmpty else { return nil }
            var search = URLComponents(string: "https://www.google.com/search")
            search?.queryItems = [URLQueryItem(name: "q", value: query)]
            return search?.url
        }
        guard let address = URLComponents(string: text),
            ["https", "http"].contains(address.scheme?.lowercased() ?? ""),
            address.host?.isEmpty == false, address.user == nil, address.password == nil
        else { return nil }
        return address.url
    }
}

enum DictationAliases {
    static func apply(_ transcript: String, rules: String) -> String {
        guard !rules.isEmpty, !transcript.contains("```"), !transcript.contains("://") else { return transcript }
        var map = [String: String]()
        for row in rules.split(separator: "\n").prefix(150) {
            let pair = row.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2, !pair[0].isEmpty, !pair[1].isEmpty, row.count <= 256 {
                map[pair[0].lowercased()] = pair[1]
            }
        }
        let alternatives = map.keys.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern(for:)).joined(
            separator: "|")
        guard !map.isEmpty,
            let regex = try? NSRegularExpression(
                pattern: "`[^`]*(`|$)|\\b(?:" + alternatives + ")\\b", options: .caseInsensitive)
        else { return transcript }
        let output = NSMutableString(string: transcript)
        for match in regex.matches(in: transcript, range: NSRange(location: 0, length: output.length)).reversed() {
            let phrase = output.substring(with: match.range)
            if !phrase.hasPrefix("`"), let corrected = map[phrase.lowercased()] {
                output.replaceCharacters(in: match.range, with: corrected)
            }
        }
        return output as String
    }
}
