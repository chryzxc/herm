import SwiftUI

struct ReleaseTrain: View {
    let current: PullRequestRecord
    let records: [PullRequestRecord]
    let api: PullRequestCenterAPI
    let open: (String) -> Void
    @State private var expanded = false
    @State private var release: GitHubRepositoryRelease?

    var body: some View {
        DisclosureGroup("Release train and PR dependencies", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                stop("Development", current.isDraft ? "Draft" : current.headBranch + " → " + current.baseBranch)
                stop(
                    "Review",
                    current.reviewDecision ?? (current.reviewsAvailable ? "No decision reported" : "Unavailable"))
                stop(
                    "Tests",
                    current.checksAvailable
                        ? "\(current.checks.filter(\.isFailure).count) failed, \(current.checks.filter(\.isPending).count) pending of \(current.checks.count) checks"
                        : "Check coverage incomplete")
                stop(
                    "Release",
                    current.mergedAt == nil
                        ? "Not merged · \(current.mergeState ?? current.state)"
                        : release?.tag ?? "Merged · release not verified")
                if let release { Link(release.name, destination: release.url).buttonStyle(.dockLink) }
                Divider()
                relationships
            }.dockPadding(8)
        }.dockFont(.body)
            .task(id: expanded && current.mergedAt != nil) {
                guard expanded, current.mergedAt != nil else { return }
                let verified = await api.publishedRelease(containing: current)
                if !Task.isCancelled { release = verified }
            }
    }

    private func stop(_ label: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).dockFont(.body, weight: .semibold).frame(width: 92, alignment: .leading)
            Text(detail).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let url = current.webURL { Link("#" + current.displayNumber, destination: url).buttonStyle(.dockLink) }
        }
    }

    private var relationships: some View {
        let rows = records.filter { $0.repository.id == current.repository.id }
        let edges = Dictionary(
            rows.map { ($0.number, ReviewRelationships.dependencies($0.body)) }, uniquingKeysWith: { first, _ in first }
        )
        let plan = ReviewRelationships.order(edges)
        return VStack(alignment: .leading, spacing: 6) {
            Text("Proposed order · declared dependencies in loaded PRs only").dockFont(.metadata)
            ForEach(plan.ordered + plan.blocked, id: \.self) { number in
                if let row = rows.first(where: { $0.number == number }) {
                    Button("#\(row.displayNumber)  \(row.title)") { open(row.id) }.buttonStyle(.dockLink)
                    ForEach(edges[number] ?? [], id: \.self) { dependency in
                        if let other = rows.first(where: { $0.number == dependency }) {
                            Button("↳ Depends on #\(other.displayNumber)") { open(other.id) }.buttonStyle(.dockLink)
                        } else {
                            Link(
                                "↳ #\(String(dependency)) · not loaded",
                                destination: current.repository.webURL.appendingPathComponent("pull/\(dependency)")
                            )
                            .buttonStyle(.dockLink)
                        }
                    }
                    if plan.blocked.contains(number) {
                        Text("Order unresolved: cycle or missing dependency").foregroundStyle(Color.dockWarning)
                    }
                }
            }
        }
    }
}
