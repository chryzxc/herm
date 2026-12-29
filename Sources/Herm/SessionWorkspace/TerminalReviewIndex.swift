import Foundation

/// UTF-16 coordinates match NSTextView. Keep an absolute anchor across bounded-buffer eviction.
struct TerminalReviewIndex {
    private(set) var matches: [NSRange] = []
    private(set) var position = 0
    private var base = 0
    private var search = ""
    private var errorsOnly = false
    var selected: NSRange? { matches.indices.contains(position) ? matches[position] : nil }

    private static let diagnostic = try! NSRegularExpression(
        pattern: #"(?im)^.*?\b(?:(?-i:[A-Z][A-Za-z0-9_]{0,62})?(?:error|exception)"#
            + #"|fatal|panic|(?<!\b0 )failed|traceback)\b.*$"#)

    mutating func update(_ text: String, query: String, errors: Bool, offset: Int = 0) {
        let previous = selected.map { $0.location + base - offset }
        let string = text as NSString
        var range = NSRange(location: 0, length: string.length)
        matches.removeAll(keepingCapacity: true)
        if errors {
            matches = Self.diagnostic.matches(in: text, range: range).map(\.range)
        } else if !query.isEmpty {
            while range.length > 0 {
                let hit = string.range(of: query, options: .literal, range: range)
                guard hit.location != NSNotFound, hit.length > 0 else { break }
                matches.append(hit)
                range = NSRange(location: NSMaxRange(hit), length: string.length - NSMaxRange(hit))
            }
        }
        position = 0
        if errorsOnly == errors, search == query, let previous,
            let next = matches.firstIndex(where: { $0.location == previous })
        {
            position = next
        }
        search = query
        errorsOnly = errors
        base = offset
    }

    mutating func move(_ delta: Int) {
        guard !matches.isEmpty else { return }
        position = (position + matches.count + delta) % matches.count
    }

    /// Only retain the line structure and diagnostic positions, never characters from the shell.
    static func snapshot(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).suffix(80).enumerated().map { index, line in
            let value = String(line)
            let error = diagnostic.firstMatch(in: value, range: NSRange(location: 0, length: value.utf16.count)) != nil
            return "\(index + 1)   \(error ? "Error" : "Output") · \(value.count) characters hidden"
        }.joined(separator: "\n")
    }
}

struct TerminalPin: Codable, Identifiable, Equatable {
    let id: UUID
    let label: String
    let command: String

    // A closed vocabulary prevents opaque arguments, heredocs and line-editor controls entering preferences.
    static let commands = [
        "git status", "git status -sb", "git branch", "git diff", "git diff --stat", "git log --oneline",
        "ls", "ls -la", "pwd", "npm test", "npm run dev", "npm run build", "npm run lint", "pnpm test",
        "pnpm dev", "yarn test", "swift test", "swift build", "make test", "make build", "make lint",
        "cargo test", "cargo build", "go test ./...", "pytest", "python -m pytest",
    ]
    static func allowed(_ command: String) -> Bool { commands.contains(command) }
}

struct TerminalCommandBlock: Identifiable {
    let id = UUID()
    let command: String
    let started: Date
    var output = ""
    var status = "Exit and duration unavailable"

    mutating func append(_ text: String) {
        output.append(text)
        if output.utf8.count > 16384 { output = "…\n" + String(output.suffix(8192)) }
    }

    var copyText: String { [command, output, status].joined(separator: "\n") }
}
