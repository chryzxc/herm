import Foundation

struct ReportSection: Identifiable {
    let id: Int
    let title: String?
    let body: String

    static func split(_ markdown: String) -> [Self] {
        var sections: [Self] = []
        var lines: [String] = []
        var title: String?
        var fence: String?
        var candidate: String?
        for raw in markdown.components(separatedBy: "\n") {
            let previous = candidate
            candidate = nil
            let line = raw.drop(while: { $0 == " " })
            if raw.count - line.count < 4 {
                if let marker = fence {
                    if line.hasPrefix(marker), line.drop(while: { $0 == marker.first }).allSatisfy(\.isWhitespace) {
                        fence = nil
                    }
                } else if line.hasPrefix("```") || line.hasPrefix("~~~") {
                    fence = String(line.prefix(while: { $0 == line.first }))
                } else {
                    let depth = line.prefix(while: { $0 == "#" }).count
                    let rest = line.dropFirst(depth)
                    let marker = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let previous, !marker.isEmpty,
                        marker.allSatisfy({ $0 == "=" }) || marker.allSatisfy({ $0 == "-" })
                    {
                        let heading = lines.removeLast()
                        if !lines.isEmpty {
                            sections.append(Self(id: sections.count, title: title, body: lines.joined(separator: "\n")))
                        }
                        title = previous
                        lines = [heading]
                    } else if (1...6).contains(depth), rest.first?.isWhitespace == true {
                        if !lines.isEmpty {
                            sections.append(Self(id: sections.count, title: title, body: lines.joined(separator: "\n")))
                        }
                        title = rest.trimmingCharacters(in: .whitespacesAndNewlines)
                        lines = []
                    } else if !marker.isEmpty {
                        candidate = marker
                    }
                }
            }
            lines.append(raw)
        }
        sections.append(Self(id: sections.count, title: title, body: lines.joined(separator: "\n")))
        return sections
    }
}
