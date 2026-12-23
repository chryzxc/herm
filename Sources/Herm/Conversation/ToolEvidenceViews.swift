import SwiftUI

/// Results a finished turn left behind, shown when the turn is opened.
struct TurnOutcomesCard: View {
    static let visibleCommits = 3
    let outcomes: TurnOutcomes
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(outcomes.pullRequests, id: \.url) { pullRequest in
                Button {
                    openURL(pullRequest.url)
                } label: {
                    row(
                        .gitPullRequest, color: .dockSuccess,
                        title: "Opened pull request #\(String(pullRequest.number))"
                    ) {
                        Text(pullRequest.repository).truncationMode(.middle)
                        DockIcon(.arrowSquareOut, size: 11, color: .dockMetadataText)
                    }
                }
                .buttonStyle(.dockHover)
                .help(pullRequest.url.absoluteString)
            }
            ForEach(outcomes.commits.suffix(Self.visibleCommits), id: \.hash) { commit in
                row(.gitCommit, color: .dockSecondaryText, title: commit.subject) {
                    if commit.added + commit.removed > 0 {
                        Text("+\(commit.added)").foregroundStyle(Color.dockSuccess)
                        Text("−\(commit.removed)").foregroundStyle(Color.dockDestructive)
                    }
                    Text(commit.hash).dockFont(.metadata, design: .monospaced)
                }
                .help("Committed to \(commit.branch)")
            }
            if outcomes.commits.count > Self.visibleCommits {
                Text("\(outcomes.commits.count - Self.visibleCommits) earlier commits in the steps")
                    .dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                    .dockPadding(.leading, 30).dockPadding(.bottom, DockSpacing.micro)
            }
            if let tests = outcomes.tests {
                // Issues are not a share of the tests, so only real parts are drawn.
                let drawsMeter = tests.issues == 0 && tests.failed + tests.skipped > 0
                // The meter gives way before the words do.
                ViewThatFits(in: .horizontal) {
                    if drawsMeter { testRow(tests, meter: true) }
                    testRow(tests, meter: false)
                }
                .help("The last test run in this turn")
            }
        }
        .dockPadding(DockSpacing.micro)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dockWell()
        .dockPadding(.bottom, DockSpacing.tight)
    }

    private func testRow(_ tests: ToolEvidence.Tests, meter: Bool) -> some View {
        row(
            tests.succeeded ? .checkCircle : .xCircle, color: tests.succeeded ? .dockSuccess : .dockDestructive,
            title: tests.succeeded ? "Tests passed" : "Tests failed"
        ) {
            if meter {
                DockSegmentMeter(segments: [
                    .init(count: tests.passed, state: .complete), .init(count: tests.failed, state: .failed),
                    .init(count: tests.skipped, state: .pending),
                ])
                .frame(width: 64)
            }
            Text(tests.label).monospacedDigit()
        }
    }

    private func row<Detail: View>(
        _ icon: Ph, color: Color, title: String, @ViewBuilder detail: () -> Detail
    ) -> some View {
        HStack(spacing: DockSpacing.tight) {
            DockIcon(icon, size: 14, color: color).frame(width: 16)
            Text(title).dockFont(.body, weight: .medium).foregroundStyle(Color.dockPrimaryText)
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: DockSpacing.control)
            HStack(spacing: DockSpacing.tight) { detail() }
                .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                .lineLimit(1).layoutPriority(1)
        }
        .dockPadding(.horizontal, DockSpacing.control)
        .dockPadding(.vertical, 5)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Detail under one step: the sites a search returned, or why a command failed.
struct ToolEvidenceDetail: View {
    static let visibleSources = 5
    let evidence: ToolEvidence
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: DockSpacing.micro) {
            if !evidence.sources.isEmpty {
                DockChipFlow(spacing: DockSpacing.micro) {
                    ForEach(evidence.sources.prefix(Self.visibleSources), id: \.host) { source in
                        Button {
                            openURL(source.url)
                        } label: {
                            DockMetadataPill(text: source.host, compact: true)
                        }
                        .buttonStyle(.dockHover)
                        .help("\(source.title)\n\(source.url.absoluteString)")
                        .accessibilityLabel("Open \(source.title), \(source.host)")
                    }
                    if evidence.sources.count > Self.visibleSources {
                        Text("+\(evidence.sources.count - Self.visibleSources) more")
                            .dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                            .dockPadding(.vertical, 2)
                    }
                }
            }
            if !evidence.failureTail.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(evidence.failureTail.enumerated()), id: \.offset) { _, line in
                        Text(line).lineLimit(1).truncationMode(.tail)
                    }
                }
                .dockFont(.metadata, design: .monospaced)
                .foregroundStyle(Color.dockSecondaryText)
                .textSelection(.enabled)
                .dockPadding(.leading, DockSpacing.control)
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color.dockDestructive.opacity(0.6)).frame(width: 2)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Last output: \(evidence.failureTail.joined(separator: ". "))")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Step counts for a turn still running. Icons carry the kind; the full words are in the tooltip.
struct LiveStepCounts: View {
    let counts: [TurnActivityDigest.Count]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: DockSpacing.control) {
            ForEach(counts) { item in
                HStack(spacing: 3) {
                    DockIcon(item.kind.icon, size: 11, color: item.kind.accent?.color ?? .dockMetadataText)
                    Text("\(item.count)").contentTransition(.numericText())
                }
                .transition(.opacity)
            }
        }
        .dockFont(.metadata).monospacedDigit()
        .foregroundStyle(Color.dockMetadataText)
        .fixedSize()
        .animation(DockMotion.animation(reduceMotion: reduceMotion), value: counts)
        .help(spoken)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var spoken: String { counts.map { $0.kind.label($0.count) }.joined(separator: ", ") }
}
