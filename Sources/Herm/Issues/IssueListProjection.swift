import Foundation

struct IssueListProjection: Sendable {
    var visible: [GitHubIssueRecord] = []
    var groups: [(repository: String, issues: [GitHubIssueRecord])] = []
    var counts: [GitHubIssueFilter: Int] = [:]

    static func searchableText(_ issue: GitHubIssueRecord) -> String {
        [
            issue.title, issue.repository.id, issue.author, issue.body, issue.labels.joined(separator: " "),
            issue.assignees.joined(separator: " "), "#\(issue.number)",
        ].joined(separator: " ").lowercased()
    }

    static func build(
        records: [GitHubIssueRecord], searchText: [String], needle: String, viewer: String?, scope: String?,
        filter: GitHubIssueFilter, sort: GitHubBrowseSort, cancellable: Bool = false
    ) -> Self {
        var result = Self()
        for (index, record) in records.enumerated() {
            if cancellable && Task.isCancelled { return Self() }
            guard scope == nil || scope == record.repository.id else { continue }
            guard needle.isEmpty || searchText[index].contains(needle) else { continue }
            let authored = viewer.map { record.author.caseInsensitiveCompare($0) == .orderedSame } ?? false
            let assigned =
                viewer.map { login in
                    record.assignees.contains { $0.caseInsensitiveCompare(login) == .orderedSame }
                } ?? false
            result.counts[.all, default: 0] += 1
            if authored { result.counts[.authored, default: 0] += 1 }
            if assigned { result.counts[.assigned, default: 0] += 1 }
            if filter == .all || (filter == .authored && authored) || (filter == .assigned && assigned) {
                result.visible.append(record)
            }
        }
        result.visible.sort { lhs, rhs in
            if sort == .newest { return (lhs.createdAt ?? .distantPast) > (rhs.createdAt ?? .distantPast) }
            let left = lhs.updatedAt ?? .distantPast
            let right = rhs.updatedAt ?? .distantPast
            return left == right ? lhs.id < rhs.id : (sort == .oldest ? left < right : left > right)
        }
        var groupIndices: [String: Int] = [:]
        for issue in result.visible {
            let id = issue.repository.id
            if let index = groupIndices[id] {
                result.groups[index].issues.append(issue)
            } else {
                groupIndices[id] = result.groups.count
                result.groups.append((id, [issue]))
            }
        }
        return result
    }
}
