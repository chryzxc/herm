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
    enum Outcome: Equatable {
        case unknown, checking, interrupted
        case exit(Int)

        var title: String {
            switch self {
            case .unknown: "Exit unavailable"
            case .checking: "Checking"
            case .interrupted: "Interrupted"
            case .exit(let code): "Exit \(code)"
            }
        }
    }

    let id = UUID()
    let command: String
    let started: Date
    var output = ""
    var outcome: Outcome = .unknown
    private(set) var duration: String?
    var status: String {
        if outcome == .checking { return outcome.title }
        return outcome.title + " · " + (duration ?? "Duration unavailable")
    }

    mutating func finish(receipt: Int?, interrupted: Bool, duration: String?) {
        guard outcome == .checking else { return }
        outcome = interrupted ? .interrupted : receipt.map(Outcome.exit) ?? .unknown
        self.duration = duration
    }

    mutating func append(_ text: String) {
        output.append(text)
        if output.utf8.count > 16384 { output = "…\n" + String(decoding: output.utf8.suffix(8192), as: UTF8.self) }
    }

    var copyText: String { [command, output, status].joined(separator: "\n") }

    /// A diagnostic locates output, never an exit code. Prefer it over a trailing build footer.
    var preview: String {
        if case .exit(let code) = outcome, code != 0 {
            var index = TerminalReviewIndex()
            index.update(output, query: "", errors: true)
            if let hit = index.selected, let range = Range(hit, in: output) { return String(output[range].prefix(96)) }
        }
        let tail = output.trimmingCharacters(in: .newlines).suffix(96)
        return String(tail.split(whereSeparator: \.isNewline).last ?? "")
    }
}

#if PREVIEW_RENDER
    extension TerminalCommandBlock {
        init(command: String, started: Date, output: String, status: String) {
            self.init(command: command, started: started, output: output, outcome: .checking)
            let fields = status.components(separatedBy: " · ")
            finish(receipt: Int(fields[0].dropFirst(5)), interrupted: false, duration: fields.last)
        }
    }
#endif
