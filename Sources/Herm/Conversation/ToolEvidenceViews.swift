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
                    row(title: "Opened pull request #\(String(pullRequest.number))") {
                        ToolArtwork.brand("github")
                    } detail: {
                        Text(pullRequest.repository).truncationMode(.middle)
                        DockIcon(.arrowSquareOut, size: 11, color: .dockMetadataText)
                    }
                }
                .buttonStyle(.dockHover)
                .help(pullRequest.url.absoluteString)
            }
            ForEach(outcomes.commits.suffix(Self.visibleCommits), id: \.hash) { commit in
                row(title: commit.subject) {
                    ToolArtwork.file("git")
                } detail: {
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
        row(title: tests.succeeded ? "Tests passed" : "Tests failed") {
            DockStatusIcon(state: tests.succeeded ? .complete : .failed)
        } detail: {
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

    private func row<Icon: View, Detail: View>(
        title: String, @ViewBuilder icon: () -> Icon, @ViewBuilder detail: () -> Detail
    ) -> some View {
        HStack(spacing: DockSpacing.tight) {
            icon().frame(width: 16, height: 16).accessibilityHidden(true)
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
    @State private var hoveredSource: URL?
    @FocusState private var focusedSource: URL?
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
                            HStack(spacing: DockSpacing.micro) {
                                WebsiteIcon(url: source.url)
                                Text(source.host).foregroundStyle(Color.dockPrimaryText)
                            }
                            .dockPill(compact: true, outline: .dockBorderLight)
                        }
                        .buttonStyle(.dockHover)
                        .help("\(source.title)\n\(source.url.absoluteString)")
                        .accessibilityLabel("Open \(source.title), \(source.host)")
                        .focused($focusedSource, equals: source.url)
                        .onHover { inside in
                            if inside {
                                hoveredSource = source.url
                            } else if hoveredSource == source.url {
                                hoveredSource = nil
                            }
                        }
                    }
                    if evidence.sources.count > Self.visibleSources {
                        Text("+\(evidence.sources.count - Self.visibleSources) more")
                            .dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                            .dockPadding(.vertical, 2)
                    }
                }
            }
            if let url = hoveredSource ?? focusedSource, let source = evidence.sources.first(where: { $0.url == url }) {
                VStack(alignment: .leading, spacing: DockSpacing.micro) {
                    Text(verbatim: source.title).dockFont(.body).lineLimit(2)
                    Text(verbatim: url.absoluteString).dockFont(.metadata).lineLimit(2).truncationMode(.middle)
                }.foregroundStyle(Color.dockSecondaryText)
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

/// The real mark of what a step used: the terminal, Git, Python, or a connected app.
/// Nil when Herm bundles no artwork for it, so the row keeps its plain icon.
struct ToolArtwork: View {
    enum Source: Equatable {
        case file(String)
        case brand(String)
    }
    let source: Source

    init(_ source: Source) { self.source = source }

    static func file(_ key: String) -> ToolArtwork { .init(.file(key)) }
    static func brand(_ name: String) -> ToolArtwork { .init(.brand(name)) }

    init?(tool: String, context: String) {
        guard let source = Self.source(tool: tool, context: context) else { return nil }
        self.source = source
    }

    static func source(tool: String, context: String) -> Source? {
        let name = tool.lowercased().replacingOccurrences(of: "-", with: "_")
        switch name {
        case "terminal", "shell", "exec", "exec_command":
            // The program a command starts with, after any `cd … &&`.
            let command = context.components(separatedBy: "&&").first {
                !$0.trimmingCharacters(in: .whitespaces).hasPrefix("cd ")
            }
            switch command?.split(whereSeparator: \.isWhitespace).first {
            case "git": return .file("git")
            case "gh": return .brand("github")
            case "npm", "npx": return .file("npm")
            case "pnpm": return .file("pnpm")
            case "yarn": return .file("yarn")
            case "bun", "bunx": return .file("bun")
            case "node": return .file("nodejs")
            case "python", "python3", "pytest": return .file("python")
            case "swift", "xcodebuild": return .file("swift")
            case "docker": return .file("docker")
            case "make": return .file("makefile")
            default: return .file("console")
            }
        case "execute_code": return .file("python")
        default:
            // Connected apps name themselves: `mcp__slack__post_message`, `connectors__jira__search`.
            let parts = name.components(separatedBy: "__")
            guard parts.count > 2, ["mcp", "connectors"].contains(parts[0]) else { return nil }
            return parts.dropFirst().dropLast().lazy.compactMap { apps[$0] }.first.map(Source.brand)
        }
    }

    private static let apps = [
        "github": "github", "gitlab": "gitlab-color", "slack": "slack-color", "jira": "jira-color",
        "asana": "asana-color", "clickup": "clickup-color", "discord": "discord-color",
        "telegram": "telegram-color", "teams": "teams-color", "vercel": "vercel", "huggingface": "huggingface-color",
    ]

    var body: some View {
        switch source {
        case .file(let key):
            if let image = ArtifactFileIcon.inlineImage(named: key, size: 14) { Image(nsImage: image) }
        case .brand(let name):
            if let image = ProviderMark.image(named: name) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                    .foregroundStyle(Color.dockPrimaryText).frame(width: 14, height: 14)
            }
        }
    }
}

/// A site's own icon, shared with links in messages. A globe holds its place until it loads.
struct WebsiteIcon: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        Group {
            if MarkdownWebsiteIcon.host(for: url) == "github.com" {
                ToolArtwork.brand("github")
            } else if let image {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                DockIcon(.globe, size: 12, color: .dockMetadataText)
            }
        }
        .frame(width: 13, height: 13)
        .task(id: url) { image = await MarkdownWebsiteIcon.image(for: url) }
        .accessibilityHidden(true)
    }
}
