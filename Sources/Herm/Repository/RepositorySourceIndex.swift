import Foundation

/// Lexical coverage only. These are source declarations, not compiler-resolved references.
struct RepositorySourceIndex: Sendable {
    struct Entry: Identifiable, Sendable {
        let line: Int
        let source: String
        let dependency: Bool
        var id: Int { line }
    }
    let path: String
    let entries: [Entry]
    let partial: Bool

    init(path: String, source: String) {
        self.path = path
        var entries: [Entry] = []
        var inComment = false
        let rows = source.split(separator: "\n", omittingEmptySubsequences: false)
        for (offset, raw) in rows.prefix(4000).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("/*") { inComment = true }
            if inComment {
                if line.contains("*/") { inComment = false }
                continue
            }
            if line.hasPrefix("//") || line.hasPrefix("#") { continue }
            let dependency = line.hasPrefix("import ") || line.hasPrefix("from ") && line.contains(" import ")
            let declaration =
                line.range(
                    of:
                        #"^(?:(?:public|private|internal|static|class|final|open|async|override|export|mutating|fileprivate)\s+)*(func|struct|class|actor|enum|protocol|function|def|interface)\s+[A-Za-z_]+"#,
                    options: .regularExpression) != nil
            if dependency || declaration {
                entries.append(Entry(line: offset + 1, source: String(line.prefix(220)), dependency: dependency))
            }
            if entries.count >= 300 { break }
        }
        self.entries = entries
        partial = rows.count > 4000 || entries.count >= 300
    }
}

struct ReportedFileActivity: Equatable, Sendable {
    let worker: String
    let paths: [String]
    static func contributors(to file: String, root: String, reports: [Self]) -> Set<String> {
        Set(reports.filter { $0.paths.contains(file) || $0.paths.contains(root + "/" + file) }.map(\.worker))
    }
}
