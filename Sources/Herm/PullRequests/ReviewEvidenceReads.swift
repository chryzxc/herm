import Foundation

extension PullRequestCenterAPI {
    /// A merge date is not a release. GitHub must confirm ancestry against a published tag.
    func publishedRelease(containing record: PullRequestRecord) async -> GitHubRepositoryRelease? {
        guard record.mergedAt != nil else { return nil }
        let base = record.repository.apiRepositoryPath
        do {
            guard let pull = try await client.request(base + "/pulls/\(record.number)") as? [String: Any],
                pull["merged"] as? Bool == true, let revision = pull["merge_commit_sha"] as? String,
                revision.count == 40, revision.allSatisfy(\.isHexDigit), !Task.isCancelled,
                let rows = try await client.request(base + "/releases", query: ["per_page": "10"]) as? [[String: Any]],
                let row = rows.first(where: { $0["draft"] as? Bool == false && $0["published_at"] is String })
            else { return nil }
            let release = try GitHubRepositoryRelease.parse(row, repository: record.repository)
            guard !Task.isCancelled, !release.tag.contains(".."),
                release.tag.allSatisfy({ $0.isLetter || $0.isNumber || ".-_".contains($0) }),
                let comparison = try await client.request(base + "/compare/\(revision)...\(release.tag)")
                    as? [String: Any],
                let status = comparison["status"] as? String, ["ahead", "identical"].contains(status)
            else { return nil }
            return release
        } catch { return nil }
    }
}

enum ReviewWorkflowRead {
    static func edges(for record: PullRequestRecord) async -> [WorkflowEdge] {
        guard record.localPath.hasPrefix("/"), let head = record.headRevision,
            head.count == 40, head.allSatisfy(\.isHexDigit)
        else { return [] }
        let listing = await RepositoryService.runGit(
            path: record.localPath,
            arguments: ["ls-tree", "--name-only", head + ":.github/workflows"])
        guard listing.exitCode == 0 else { return [] }
        var found: [WorkflowEdge] = []
        for file in listing.output.split(separator: "\n").prefix(12)
        where file.hasSuffix(".yaml") || file.hasSuffix(".yml") {
            guard !Task.isCancelled, !file.contains("/") else { return [] }
            let blob = await RepositoryService.runGit(
                path: record.localPath,
                arguments: ["show", head + ":.github/workflows/" + String(file)], trimOutput: false,
                maxOutputBytes: 128_000)
            if blob.exitCode == 0, blob.output.utf8.count < 128_000 {
                found += WorkflowEdge.parse(blob.output, source: String(file))
            }
        }
        return Array(Set(found)).sorted { ($0.source, $0.job, $0.needs) < ($1.source, $1.job, $1.needs) }
    }
}

extension GitHubCheckSummary {
    var investigationReference: String {
        let label = String(name.filter { !$0.isNewline }.prefix(240))
        guard let url = detailsURL, url.scheme == "https", url.user == nil, url.password == nil,
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return label }
        components.query = nil
        components.fragment = nil
        return label + " " + (components.url?.absoluteString ?? "")
    }
}
