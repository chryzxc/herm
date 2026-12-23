import Foundation

/// Facts one finished tool call reported, read from its full result before storage truncates it.
/// Text is parsed only for commands that produce it, so a printed log never reads as a new outcome.
struct ToolEvidence: Equatable, Codable, Sendable {
    struct Tests: Equatable, Codable, Sendable {
        var passed = 0
        var failed = 0
        var skipped = 0
        /// Swift Testing reports issues, not how many tests failed.
        var ran: Int?
        var issues = 0

        var succeeded: Bool { failed == 0 && issues == 0 }
        var label: String {
            if let ran, issues > 0 {
                return "\(ran) test\(ran == 1 ? "" : "s") ran, \(issues) issue\(issues == 1 ? "" : "s")"
            }
            return [
                failed > 0 ? "\(failed) failed" : nil, "\(passed) passed", skipped > 0 ? "\(skipped) skipped" : nil,
            ].compactMap { $0 }.joined(separator: ", ")
        }
    }

    struct Commit: Equatable, Codable, Sendable {
        let hash: String
        let branch: String
        let subject: String
        var files: Int?
        var added = 0
        var removed = 0
    }

    struct PullRequest: Equatable, Codable, Sendable {
        let repository: String
        let number: Int
        let url: URL
    }

    struct Source: Equatable, Codable, Sendable {
        let title: String
        let host: String
        let url: URL
    }

    var tests: Tests?
    var commit: Commit?
    var pullRequest: PullRequest?
    var sources: [Source] = []
    /// The last lines a failed command printed, scrubbed of secrets.
    var failureTail: [String] = []

    init?(name: String, command: String, result: [String: Any], failed: Bool) {
        switch name {
        case "terminal":
            let output = Self.plain(result["output"] as? String ?? "")
            if Self.matches(command, Self.testCommand) { tests = Self.tests(output) }
            if !failed, Self.matches(command, #"\bgit\b[^|;&]*\bcommit\b"#) { commit = Self.commit(output) }
            if !failed, Self.matches(command, #"\bgh\s+pr\s+create\b"#) { pullRequest = Self.pullRequest(output) }
            if failed { failureTail = Self.tail(output) }
        case "web_search", "web_extract":
            let data = result["data"] as? [String: Any]
            let rows = data?["web"] ?? result["results"] ?? data?["results"]
            sources = Self.sources(rows as? [[String: Any]] ?? [])
        default: break
        }
        if tests == nil, commit == nil, pullRequest == nil, sources.isEmpty, failureTail.isEmpty { return nil }
    }

    // MARK: Parsing

    private static let testCommand =
        #"\b(swift\s+test|xcodebuild\b.*\btest|pytest|vitest|jest|cypress|go\s+test|cargo\s+test|make\s+(test|check)|(npm|pnpm|yarn|bun)\s+(run\s+)?test)"#

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func groups(_ pattern: String, in text: String) -> [[String?]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .anchorsMatchLines) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
        }
    }

    /// The end of the output holds the summary; older text is not worth scanning.
    private static func plain(_ output: String) -> String {
        String(output.suffix(32_768))
            .replacingOccurrences(of: "\u{001B}\\[[0-9;]*m", with: "", options: .regularExpression)
    }

    private static func tests(_ output: String) -> Tests? {
        var total = Tests()
        var found = false
        // Swift Testing: "Test run with 12 tests in 2 suites failed after 1.2 seconds with 3 issues."
        for row in groups(
            #"Test run with (\d+) tests?.*? (passed|failed) after [\d.]+ seconds(?: with (\d+) issues?)?"#, in: output)
        {
            guard let count = row[1].flatMap(Int.init), count > 0 else { continue }
            found = true
            total.ran = (total.ran ?? 0) + count
            if row[2] == "passed" { total.passed += count } else { total.issues += row[3].flatMap(Int.init) ?? 1 }
        }
        // Vitest and Jest: "Tests  1 failed | 10 passed (11)". Pytest: "1 failed, 6 passed in 14.2s".
        let lines =
            groups(#"^\s*Tests:?\s+(.*\d+ (?:passed|failed).*)$"#, in: output)
            + groups(#"^[=\s]*((?:\d+ \w+, )*\d+ (?:passed|failed)(?:, \d+ \w+)*) in [\d.]+s"#, in: output)
        for line in lines.compactMap({ $0[1] }) {
            for row in groups(#"(\d+) (passed|failed|skipped)"#, in: line) {
                guard let count = row[1].flatMap(Int.init) else { continue }
                found = true
                switch row[2] {
                case "passed": total.passed += count
                case "failed": total.failed += count
                default: total.skipped += count
                }
            }
        }
        return found ? total : nil
    }

    private static func commit(_ output: String) -> Commit? {
        guard
            let row = groups(
                #"^\[(.+?)(?: \(root-commit\))? ([0-9a-f]{7,40})\] (.+)$(?:\n (?:Author|Date):.*$)*(?:\n (\d+) files? changed(?:, (\d+) insertions?\(\+\))?(?:, (\d+) deletions?\(-\))?)?"#,
                in: output
            ).last, let branch = row[1], let hash = row[2], let subject = row[3]
        else { return nil }
        return Commit(
            hash: String(hash.prefix(8)), branch: branch,
            subject: HermesDiagnosticsService.safeSummary(String(subject.prefix(160))),
            files: row[4].flatMap(Int.init), added: row[5].flatMap(Int.init) ?? 0,
            removed: row[6].flatMap(Int.init) ?? 0)
    }

    private static func pullRequest(_ output: String) -> PullRequest? {
        guard
            let row = groups(#"^\s*(https://github\.com/([\w.-]+/[\w.-]+)/pull/(\d+))\s*$"#, in: output).last,
            let url = row[1].flatMap(URL.init(string:)), let repository = row[2], let number = row[3].flatMap(Int.init)
        else { return nil }
        return PullRequest(repository: repository, number: number, url: url)
    }

    /// One entry per site, in result order.
    private static func sources(_ rows: [[String: Any]]) -> [Source] {
        var seen: Set<String> = []
        var found: [Source] = []
        for row in rows.prefix(40) where found.count < 12 {
            guard let url = (row["url"] as? String).flatMap(URL.init(string:)),
                ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.user == nil, url.password == nil,
                let name = url.host(percentEncoded: true)?.lowercased(), !name.isEmpty
            else { continue }
            let host = name.hasPrefix("www.") ? String(name.dropFirst(4)) : name
            guard seen.insert(host).inserted else { continue }
            let title = (row["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            found.append(.init(title: title.isEmpty ? host : String(title.prefix(160)), host: host, url: url))
        }
        return found
    }

    private static func tail(_ output: String) -> [String] {
        output.suffix(4_096).split(whereSeparator: \.isNewline).suffix(12)
            .map { HermesDiagnosticsService.safeSummary(String($0.prefix(240))) }
            .filter { !$0.isEmpty }.suffix(3)
    }
}

/// What a finished turn left behind: opened pull requests, commits and its last test run.
struct TurnOutcomes: Equatable {
    var pullRequests: [ToolEvidence.PullRequest] = []
    var commits: [ToolEvidence.Commit] = []
    var tests: ToolEvidence.Tests?

    init(_ activity: [ActiveToolCall]) {
        for evidence in activity.compactMap(\.evidence) {
            if let pullRequest = evidence.pullRequest, !pullRequests.contains(pullRequest) {
                pullRequests.append(pullRequest)
            }
            if let commit = evidence.commit, !commits.contains(commit) { commits.append(commit) }
            // A later run replaces an earlier one: fixing a failure is the usual reason to rerun.
            if let tests = evidence.tests { self.tests = tests }
        }
    }

    /// Short form for the collapsed line: "PR #12 · 2 commits · tests passed".
    var summary: String? {
        let parts = [
            pullRequests.isEmpty ? nil : pullRequests.map { "PR #\($0.number)" }.joined(separator: ", "),
            commits.isEmpty ? nil : "\(commits.count) commit\(commits.count == 1 ? "" : "s")",
            tests.map { $0.succeeded ? "tests passed" : "tests failed" },
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var isEmpty: Bool { pullRequests.isEmpty && commits.isEmpty && tests == nil }
}
