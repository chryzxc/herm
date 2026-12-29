import SwiftUI

struct GitHubConversationItem: Identifiable, Equatable, Sendable {
    enum Activity: Equatable, Sendable {
        case lifecycle, commit, reviewRequest, discussion
        case review(String)
    }

    let id: String
    let author: String
    let summary: String
    let body: String
    let date: Date?
    let url: URL?
    var avatarURL: URL? = nil
    var commitSHA: String? = nil
    var status: DockStatusIconState? = nil
    var activity: Activity = .discussion

    var timestamp: String {
        date?.formatted(date: .abbreviated, time: .standard) ?? "Time unavailable"
    }
}
struct GitHubConversationService: Sendable {
    let client: GitHubClient
    func load(_ reference: GitHubItemReference) async throws -> GitHubPage<GitHubConversationItem> {
        async let commentsLookup = client.pages(reference.issuePath + "/comments")
        async let timelineLookup = try? client.pages(reference.issuePath + "/timeline")
        let comments = try await commentsLookup
        let timeline = await timelineLookup
        var items = comments.rows.compactMap(Self.comment)
        items += (timeline?.rows ?? []).compactMap(Self.event)
        var coverage = comments.coverage
        coverage.partial = coverage.partial || timeline == nil || timeline?.coverage.partial == true
        if timeline == nil {
            coverage.message = "Some activity is unavailable. Showing loaded comments; refresh to retry."
        }
        let unique = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return GitHubPage(
            items: unique.values.sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }, coverage: coverage)
    }
    func post(_ body: String, to reference: GitHubItemReference) async throws -> GitHubConversationItem {
        let value = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count <= 10_000, !value.contains("\0") else { throw GitHubRequestError.malformed }
        guard
            let row = try await client.request(reference.issuePath + "/comments", method: "POST", body: ["body": value])
                as? [String: Any], let item = Self.comment(row)
        else { throw GitHubRequestError.malformed }
        return item
    }
    static func comment(_ row: [String: Any]) -> GitHubConversationItem? {
        guard let id = row["id"] else { return nil }
        return GitHubConversationItem(
            id: "comment:\(id)", author: (row["user"] as? [String: Any])?["login"] as? String ?? "Unknown",
            summary: "commented", body: row["body"] as? String ?? "", date: date(row["created_at"]),
            url: (row["html_url"] as? String).flatMap(URL.init),
            avatarURL: ((row["user"] as? [String: Any])?["avatar_url"] as? String).flatMap(URL.init))
    }
    static func event(_ row: [String: Any]) -> GitHubConversationItem? {
        guard let event = row["event"] as? String, event != "commented" else { return nil }
        let author =
            (row["actor"] as? [String: Any])?["login"] as? String ?? (row["user"] as? [String: Any])?["login"]
            as? String ?? (row["author"] as? [String: Any])?["name"] as? String ?? "Unknown"
        let label = (row["label"] as? [String: Any])?["name"] as? String ?? ""
        let summary: String
        switch event {
        case "closed": summary = "closed this"
        case "reopened": summary = "reopened this"
        case "assigned": summary = "assigned " + ((row["assignee"] as? [String: Any])?["login"] as? String ?? "")
        case "unassigned": summary = "removed an assignee"
        case "labeled": summary = "added label " + label
        case "unlabeled": summary = "removed label " + label
        case "milestoned": summary = "assigned a milestone"
        case "demilestoned": summary = "removed the milestone"
        case "reviewed":
            summary = (row["state"] as? String ?? "reviewed").replacingOccurrences(of: "_", with: " ").capitalized
        case "committed":
            summary = (row["message"] as? String ?? "Committed").components(separatedBy: "\n").first ?? "Committed"
        case "cross-referenced": summary = "referenced this in related work"
        case "merged": summary = "merged this pull request"
        case "ready_for_review": summary = "marked ready for review"
        case "convert_to_draft": summary = "converted to draft"
        case "review_requested": summary = "requested a review"
        default: return nil
        }
        guard let id = row["id"] ?? row["node_id"] ?? row["sha"] else { return nil }
        return GitHubConversationItem(
            id: "event:\(id)", author: author, summary: summary,
            body: event == "reviewed" ? row["body"] as? String ?? "" : "",
            date: date(row["created_at"] ?? row["submitted_at"] ?? row["committed_at"]),
            url: (row["html_url"] as? String).flatMap(URL.init),
            avatarURL: (((row["actor"] ?? row["user"] ?? row["author"]) as? [String: Any])?["avatar_url"] as? String)
                .flatMap(URL.init), status: DockStatusIconState.githubEvent(event))
    }
    private static func date(_ value: Any?) -> Date? {
        (value as? String).flatMap { try? Date($0, strategy: .iso8601) }
    }
}

@MainActor
final class GitHubConversationModel: ObservableObject {
    let reference: GitHubItemReference
    let service: GitHubConversationService
    @Published private(set) var items: [GitHubConversationItem] = []
    @Published private(set) var loading = false
    @Published private(set) var posting = false
    @Published private(set) var error: String?
    @Published private(set) var loaded = false
    @Published var draft = ""
    init(reference: GitHubItemReference, client: GitHubClient) {
        self.reference = reference
        service = GitHubConversationService(client: client)
    }
    func loadIfNeeded() async {
        guard !Task.isCancelled, !loaded, !loading else { return }
        // The view can be covered and uncovered before the request completes.
        // Let the already-started read finish for the model it belongs to.
        await Task { await refresh() }.value
    }

    func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let result = try await service.load(reference)
            try Task.checkCancellation()
            if result.coverage.partial {
                var retained = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
                for item in result.items { retained[item.id] = item }
                items = retained.values.sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
            } else {
                items = result.items
            }
            error = result.coverage.label
            loaded = true
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    func post() async -> Bool {
        guard !posting, !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, draft.count <= 10_000 else {
            return false
        }
        posting = true
        defer { posting = false }
        let submitted = draft
        do {
            let item = try await service.post(submitted, to: reference)
            if !items.contains(where: { $0.id == item.id }) { items.append(item) }
            if draft == submitted { draft = "" }
            error = nil
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}

struct GitHubTimelineView: View {
    let reference: GitHubItemReference
    let items: [GitHubConversationItem]
    var grouped = false
    var inspecting = false
    var commitCheckEvidence: DockCommitCheckEvidence? = nil
    var onOpenCommit: ((String) -> Void)? = nil
    var body: some View {
        LazyVStack(alignment: .leading, spacing: grouped ? 0 : 12) {
            ForEach(items) { item in
                let isEvent = item.body.isEmpty
                let avatarSize: CGFloat = isEvent ? 16 : 24
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 8) {
                        if let status = item.status {
                            DockStatusIcon(state: status, size: avatarSize)
                        } else {
                            AsyncImage(url: item.avatarURL) { phase in
                                if let image = phase.image {
                                    image.resizable().scaledToFill()
                                } else {
                                    DockIcon(.user, size: avatarSize - 10, color: Color.dockMetadataText)
                                        .frame(width: avatarSize, height: avatarSize)
                                        .background(Circle().fill(Color.dockSurface2))
                                }
                            }
                            .frame(width: avatarSize, height: avatarSize)
                            .clipShape(Circle())
                            .accessibilityHidden(true)
                        }
                        if inspecting {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.author).dockFont(.body).fontWeight(.semibold)
                                Text(item.timestamp).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                            }
                        } else {
                            Text(item.author).fontWeight(.semibold)
                            Text(item.summary).foregroundStyle(Color.dockSecondaryText).lineLimit(2)
                        }
                        if let sha = item.commitSHA, let onOpenCommit {
                            Button {
                                onOpenCommit(sha)
                            } label: {
                                DockCommitIdentifier(
                                    revision: sha, repositoryID: reference.repository.id,
                                    evidence: commitCheckEvidence)
                            }
                            .buttonStyle(.dockLink)
                            .help("Show commit diff")
                            .accessibilityLabel(
                                DockCommitPresentation.diffActionLabel(
                                    revision: sha, repositoryID: reference.repository.id,
                                    evidence: commitCheckEvidence))
                        }
                        Spacer(minLength: 8)
                        if !inspecting, let date = item.date {
                            Text(HumanDateFormatting.relative(date)).dockFont(.metadata).foregroundStyle(
                                Color.dockMetadataText)
                        }
                        if let url = item.url, inspecting || !isEvent || item.commitSHA != nil {
                            Link("GitHub", destination: url).buttonStyle(.dockLink)
                        }
                    }
                    if inspecting {
                        Text(item.summary).dockFont(.body).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, avatarSize + 8)
                    }
                    if !isEvent {
                        VStack(alignment: .leading, spacing: 8) {
                            GitHubDiscussionBody(source: item.body)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            AttachToChatMenu {
                                ChatContext(
                                    id: reference.id + ":" + item.id, title: reference.title + " · " + item.author,
                                    body:
                                        "\(reference.title)\n\(item.url?.absoluteString ?? reference.webURL.absoluteString)\n\n"
                                        + String(item.body.prefix(12_000)))
                            }
                        }.padding(.leading, avatarSize + 8)
                    }
                }.dockFont(isEvent ? .metadata : .body).foregroundStyle(Color.dockPrimaryText).tint(Color.dockAccent)
                    .modifier(GitHubTimelineRowSurface(grouped: grouped, compact: isEvent))
                if grouped, item.id != items.last?.id { Color.dockBorderLight.frame(height: DockLayout.hairline) }
            }
        }
    }
}

@MainActor
enum GitHubDiscussionMarkdown {
    private static let cache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 256
        cache.totalCostLimit = 8 * 1_024 * 1_024
        return cache
    }()
    private static var inFlight: [String: Task<String, Never>] = [:]

    static func cached(_ source: String) -> String? {
        cache.object(forKey: source as NSString).map { $0 as String }
    }

    static func prepare(_ source: String) async -> String? {
        if let cached = cached(source) { return cached }
        if let worker = inFlight[source] {
            let markdown = await worker.value
            return Task.isCancelled ? nil : markdown
        }
        let worker = Task.detached(priority: .userInitiated) {
            PullRequestDescriptionContent.markdownFromHTML(source)
        }
        inFlight[source] = worker
        let markdown = await worker.value
        cache.setObject(
            markdown as NSString, forKey: source as NSString, cost: source.utf8.count + markdown.utf8.count)
        inFlight[source] = nil
        return Task.isCancelled ? nil : markdown
    }
}

private struct GitHubDiscussionBody: View {
    let source: String
    @State private var prepared: (source: String, markdown: String)?

    var body: some View {
        if !source.contains("<") && !source.contains("&") {
            MarkdownMessageView(markdown: source)
        } else if let markdown =
            prepared?.source == source ? prepared?.markdown : GitHubDiscussionMarkdown.cached(source)
        {
            MarkdownMessageView(markdown: markdown)
        } else {
            DockLoadingIndicator().accessibilityLabel("Loading comment")
                .task(id: source) {
                    if let markdown = await GitHubDiscussionMarkdown.prepare(source) {
                        prepared = (source, markdown)
                    }
                }
        }
    }
}

struct GitHubConversationView: View {
    @ObservedObject var model: GitHubConversationModel
    @Environment(\.dockHostVisible) private var hostVisible
    @State private var confirm = false
    @State private var preview = false
    private var style: DockThemePalette { DockThemePalette(theme: DockThemeRuntime.current) }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                DockSectionHeader(title: "Conversation", count: model.loaded ? model.items.count : nil, style: style) {
                    DockIconButton(
                        icon: .arrowsClockwise, label: "Refresh conversation", isBusy: model.loading, size: 24,
                        style: style
                    ) { Task { await model.refresh() } }
                }
                VStack(alignment: .leading, spacing: 6) {
                    if let error = model.error { Text(error).foregroundStyle(Color.dockWarning) }
                    if !model.loaded {
                        Text(model.loading ? "Loading conversation…" : "Conversation unavailable. Refresh to retry.")
                            .foregroundStyle(Color.dockSecondaryText)
                    } else if model.items.isEmpty {
                        Text("No discussion yet. Add a comment below.").foregroundStyle(Color.dockSecondaryText)
                    }
                    GitHubTimelineView(reference: model.reference, items: model.items, grouped: true)
                }.frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
            }.dockCard(padding: 12)

            VStack(alignment: .leading, spacing: 10) {
                Text("Leave a comment").dockFont(.body, weight: .semibold)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 4) {
                        HStack(spacing: 2) {
                            DockTabButton(title: "Write", isSelected: !preview) { preview = false }
                            DockTabButton(title: "Preview", isSelected: preview) { preview = true }
                        }.dockTabTrack()
                        Spacer(minLength: 0)
                    }.dockPadding(8)
                    Color.dockBorderLight.frame(height: DockLayout.hairline)
                    Group {
                        if preview {
                            if model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text("Nothing to preview yet.").foregroundStyle(Color.dockSecondaryText)
                                    .frame(maxWidth: .infinity, minHeight: 140, alignment: .topLeading).dockPadding(12)
                            } else {
                                MarkdownMessageView(markdown: model.draft)
                                    .frame(maxWidth: 820, minHeight: 140, alignment: .topLeading).dockPadding(12)
                            }
                        } else {
                            TextEditor(text: $model.draft)
                                .dockFont(.body).scrollContentBackground(.hidden)
                                .dockPadding(8).frame(minHeight: 164)
                                .overlay(alignment: .topLeading) {
                                    if model.draft.isEmpty {
                                        Text("Write a comment…")
                                            .foregroundStyle(Color.dockMetadataText)
                                            .dockPadding(.horizontal, 13).dockPadding(.top, 16)
                                            .allowsHitTesting(false).accessibilityHidden(true)
                                    }
                                }
                                .accessibilityLabel("Comment body")
                        }
                    }
                }.background(DockThemeShape.action(theme: DockThemeRuntime.current).dockInputFill())
                HStack(spacing: 12) {
                    Text("\(model.draft.count)/10000")
                        .dockFont(.metadata)
                        .foregroundStyle(model.draft.count > 10_000 ? Color.dockWarning : Color.dockMetadataText)
                    Spacer(minLength: 0)
                    Button {
                        confirm = true
                    } label: {
                        GitHubActionLabel(title: model.posting ? "Posting…" : "Post comment", isBusy: model.posting)
                    }.buttonStyle(.dockPrimary)
                        .disabled(
                            model.posting || model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || model.draft.count > 10_000)
                }
            }.dockCard(padding: 12)
        }
        .dockFont(.body).foregroundStyle(Color.dockPrimaryText)
        .task(id: hostVisible) {
            if hostVisible { await model.loadIfNeeded() }
        }
        .confirmationDialog(
            "Post comment to \(model.reference.title)?", isPresented: $confirm, titleVisibility: .visible
        ) {
            Button("Post comment") { Task { _ = await model.post() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(model.draft)
        }
    }
}

private struct GitHubTimelineRowSurface: ViewModifier {
    let grouped: Bool
    var compact = false
    @ViewBuilder func body(content: Content) -> some View {
        if grouped { content.dockPadding(.vertical, compact ? 8 : 12) } else { content.dockCard(padding: 12) }
    }
}
