import Foundation

struct WorkRecordFilter: Equatable {
    enum Kind: String, CaseIterable {
        case merges = "Merged PRs"
        case tasks = "Tasks done"
        case commits = "Commits"
        case sessions = "Sessions"
        case runs = "Runs"
        case failures = "Failed runs"

        func count(in range: WorkRange) -> Int {
            switch self {
            case .merges: range.pullRequests.count
            case .tasks: range.tasks.count
            case .commits: range.commits.count
            case .sessions: range.sessions.count
            case .runs: range.runs.count
            case .failures: range.runs.filter(\.isFailure).count
            }
        }
    }

    var kind: Kind?
    var query = ""
    var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    mutating func toggle(_ choice: Kind) {
        kind = kind == choice ? nil : choice
    }

    /// Only record lists are scoped. Period charts and usage always use the original range.
    func records(in range: WorkRange, jobNames: [String: String]) -> WorkRange {
        let search = term
        guard kind != nil || !search.isEmpty else { return range }
        func matches(_ value: String) -> Bool {
            search.isEmpty || value.localizedStandardContains(search)
        }
        var result = WorkRange()
        if kind == nil || kind == .merges {
            result.pullRequests = range.pullRequests.filter { matches("\($0.repo) #\($0.number) \($0.title)") }
            if search.isEmpty { result.pullRequestsByRepository = range.pullRequestsByRepository }
        }
        if kind == nil || kind == .tasks {
            result.tasks = range.tasks.filter { matches($0.title) || matches($0.assignee ?? "") }
        }
        if kind == nil || kind == .commits {
            result.commits = range.commits.filter { matches($0.subject) || matches($0.hash) || matches($0.repo) }
            if search.isEmpty { result.repos = range.repos }
        }
        if kind == nil || kind == .sessions {
            result.sessions = range.sessions.filter { matches($0.title) }
        }
        if kind == nil || kind == .runs || kind == .failures {
            result.runs = range.runs.filter { run in
                let id = run.jobID ?? run.id
                return (kind != .failures || run.isFailure) && matches(jobNames[id] ?? id)
            }
        }
        return result
    }
}
