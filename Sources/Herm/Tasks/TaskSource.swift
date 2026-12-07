import Foundation

/// The tool an item or task came from. Herm reads GitHub and recognizes existing GitLab and Jira links.
enum TaskSourceKind: String, CaseIterable, Identifiable, Sendable {
    case github
    case gitlab
    case jira
    case asana
    case clickUp = "clickup"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .github: "GitHub"
        case .gitlab: "GitLab"
        case .jira: "Jira"
        case .asana: "Asana"
        case .clickUp: "ClickUp"
        }
    }
}

/// A local GitHub preference stored in the existing per-gateway opted-out set.
enum TaskSourcePreferences {
    /// One choice per gateway: each gateway has its own projects.
    static func storageKey(for gateway: GatewayConnectionSettings) -> String {
        "herm.tasks.disabledSources." + gatewayScope(gateway)
    }

    /// A stable identity for the gateway. Not the settings ID: an unsaved Local connection gets a
    /// fresh UUID on every launch, which would forget the choice.
    static func gatewayScope(_ gateway: GatewayConnectionSettings) -> String {
        switch gateway.mode {
        case .local: return "local"
        case .remote, .cloud: return "\(gateway.mode.rawValue):\(gateway.remoteURL.lowercased())"
        case .ssh:
            let user = gateway.sshUser.isEmpty ? "" : gateway.sshUser + "@"
            let profile = gateway.remoteProfile.isEmpty ? "" : "/" + gateway.remoteProfile
            return "ssh:\(user)\(gateway.sshHost.lowercased()):\(gateway.sshPort)\(profile)"
        }
    }

    static func disabled(from raw: String) -> Set<TaskSourceKind> {
        Set(raw.split(separator: ",").compactMap { TaskSourceKind(rawValue: String($0)) })
    }

    static func raw(disabled: Set<TaskSourceKind>) -> String {
        disabled.map(\.rawValue).sorted().joined(separator: ",")
    }

    static func toggled(_ raw: String, _ kind: TaskSourceKind, enabled: Bool) -> String {
        var set = disabled(from: raw)
        if enabled { set.remove(kind) } else { set.insert(kind) }
        return Self.raw(disabled: set)
    }
}

/// Shared palette families for Tasks. Each color names a category, never decoration: the tool an
/// item involves the person and which project it belongs to. Tools show their own logos.
enum TaskAccent {
    /// Assignments are teal across Herm; review outcomes violet.
    static func reason(_ reason: TaskSourceReason) -> DockAccentColor {
        switch reason {
        case .assigned: .teal
        case .reviewRequested: .violet
        case .newInRepository: .blue
        case .mentioned: .amber
        }
    }

    /// The same project keeps the same color in the sidebar, section headers and task pills.
    static func project(_ id: String) -> DockAccentColor { .identity(for: id) }
}

/// Where suggestions show. Inbox holds direct asks from every repository: assignments and review
/// requests. A project holds everything for its repositories, mentions included, because a mention
/// is context about the project rather than a request of the person. Everything (the To plan page)
/// is every project's items plus direct asks from elsewhere.
enum TaskSuggestionPlace: Equatable {
    case inbox
    case project(String)
    case everything

    var filters: [TaskSourceFilter] {
        switch self {
        case .inbox: [.all, .assigned, .reviewRequested, .newInRepository]
        case .project, .everything: TaskSourceFilter.allCases
        }
    }
}

/// Local, per-gateway memory for suggestions: what the person hid and what they have already seen.
/// Hermes never sees it; GitHub items are not Hermes data.
enum TaskSuggestionMemory {
    static func hiddenKey(for gateway: GatewayConnectionSettings) -> String {
        "herm.tasks.hiddenSuggestions." + TaskSourcePreferences.gatewayScope(gateway)
    }

    static func seenKey(for gateway: GatewayConnectionSettings) -> String {
        "herm.tasks.seenSuggestions." + TaskSourcePreferences.gatewayScope(gateway)
    }
    /// Oldest hides are forgotten past this, so the preference stays small.
    static let hiddenLimit = 300

    /// Hidden items, each with the reason it had when hidden. Stored as `reason url` lines.
    static func hidden(from raw: String) -> [String: TaskSourceReason] {
        var result: [String: TaskSourceReason] = [:]
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let reason = TaskSourceReason(rawValue: String(parts[0])) else { continue }
            result[String(parts[1])] = reason
        }
        return result
    }

    static func hiding(_ raw: String, _ item: TaskSourceItem) -> String {
        var lines = raw.split(separator: "\n").map(String.init).filter { !$0.hasSuffix(" " + item.id) }
        lines.append("\(item.reason.rawValue) \(item.id)")
        return lines.suffix(hiddenLimit).joined(separator: "\n")
    }

    static func showing(_ raw: String, _ item: TaskSourceItem) -> String {
        raw.split(separator: "\n").map(String.init).filter { !$0.hasSuffix(" " + item.id) }.joined(separator: "\n")
    }

    /// A hidden item stays hidden through ordinary activity and comes back only when it asks more
    /// of the person than when it was hidden: a mention that becomes a review request or an
    /// assignment, or a review request that becomes an assignment.
    static func isHidden(_ item: TaskSourceItem, in hidden: [String: TaskSourceReason]) -> Bool {
        guard let reason = hidden[item.id] else { return false }
        return !(item.reason < reason)
    }

    static func seen(from raw: String) -> Set<String> {
        Set(raw.split(separator: "\n").map(String.init))
    }

    /// The seen set is replaced, not grown: it only has to answer "is anything here new".
    static func raw(seen ids: [String]) -> String { ids.sorted().joined(separator: "\n") }
}

/// The reason filter above the incoming list.
enum TaskSourceFilter: String, CaseIterable, Hashable {
    case all, assigned, reviewRequested, newInRepository, mentioned

    var title: String {
        switch self {
        case .all: "All"
        case .assigned: "Assigned"
        case .reviewRequested: "Review"
        case .newInRepository: "Unassigned"
        case .mentioned: "Mentioned"
        }
    }

    var help: String {
        switch self {
        case .all: "Everything here"
        case .assigned: "Issues and pull requests assigned to you"
        case .reviewRequested: "Pull requests waiting on your review"
        case .newInRepository: "Issues others opened in your repositories that nobody is assigned to yet"
        case .mentioned: "Items that mention you, updated in the last 30 days"
        }
    }

    func matches(_ item: TaskSourceItem) -> Bool {
        switch self {
        case .all: true
        case .assigned: item.reason == .assigned
        case .reviewRequested: item.reason == .reviewRequested
        case .newInRepository: item.reason == .newInRepository
        case .mentioned: item.reason == .mentioned
        }
    }
}

/// Why an item is in the person's incoming list.
enum TaskSourceReason: String, Sendable, Comparable {
    case assigned
    case reviewRequested
    /// An open issue someone else filed in the person's own repository, with nobody assigned:
    /// as the owner, it's theirs to pick up or hand out.
    case newInRepository
    case mentioned

    var title: String {
        switch self {
        case .assigned: "Assigned to you"
        case .reviewRequested: "Review requested"
        case .newInRepository: "Unassigned"
        case .mentioned: "Mentioned"
        }
    }

    var help: String {
        switch self {
        case .assigned: "Assigned to you"
        case .reviewRequested: "Your review is requested"
        case .newInRepository: "Opened by someone else in your repository; nobody is assigned yet"
        case .mentioned: "You're mentioned in it"
        }
    }

    /// Assigned work is the most direct claim on the person, mentions the least.
    private var rank: Int {
        switch self {
        case .assigned: 0
        case .reviewRequested: 1
        case .newInRepository: 2
        case .mentioned: 3
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }
}

/// One open GitHub issue or pull request that involves the person.
struct TaskSourceItem: Identifiable, Equatable, Sendable {
    let kind: TaskSourceKind
    let repository: String
    let number: Int
    let isPullRequest: Bool
    let title: String
    let body: String
    let url: URL
    let updatedAt: Date?
    var reason: TaskSourceReason
    let labels: [String]
    /// GitHub's own label colors (hex without `#`), keyed by label name.
    var labelColors: [String: String] = [:]
    var githubItemID: Int? = nil
    var providerReference: String? = nil
    var providerStatus: TaskSourceStatus? = nil

    var id: String { url.absoluteString }
    var reference: String { providerReference ?? "\(repository)#\(number)" }
}

/// Task bodies are read on every render of the Tasks page (pills, planned-item matching); each
/// distinct body is parsed once. Bounded: it starts over past `limit` bodies.
final class TaskBodyParseCache<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Value?] = [:]
    private let limit = 4000

    func value(for body: String, _ make: (String) -> Value?) -> Value? {
        lock.lock()
        if let hit = values[body] {
            lock.unlock()
            return hit
        }
        lock.unlock()
        let made = make(body)
        lock.lock()
        if values.count >= limit { values.removeAll(keepingCapacity: true) }
        values[body] = made
        lock.unlock()
        return made
    }
}

private let taskSourceLinkCache = TaskBodyParseCache<TaskSourceLink>()
private let taskSourceStatusCache = TaskBodyParseCache<TaskSourceStatus>()

/// A source link found in a task. The first `Source: <url>` line of the body is authoritative;
/// planned tasks and older imports both write one.
/// The item's own status in its tool, live on a suggestion or saved on an imported task.
/// It never moves the Hermes task between lanes.
struct TaskSourceStatus: Equatable, Sendable {
    enum Category: Equatable, Sendable {
        case todo, inProgress, review, blocked, done
    }

    let title: String
    let category: Category

    static let marker = "Status:"

    static func reported(_ raw: Any?, category: Category? = nil) -> TaskSourceStatus? {
        guard let raw = raw as? String else { return nil }
        let clean = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !clean.isEmpty else { return nil }
        return .init(title: String(clean.prefix(80)), category: category ?? Self.category(for: clean))
    }

    static func find(in body: String?) -> TaskSourceStatus? {
        guard let body else { return nil }
        return taskSourceStatusCache.value(for: body, scan)
    }

    private static func scan(_ body: String) -> TaskSourceStatus? {
        let lines = body.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
        let source = "Source: "
        guard lines.count >= 2, lines[0].hasPrefix(source),
            TaskSourceLink.parse(String(lines[0].dropFirst(source.count))) != nil,
            lines[1].hasPrefix(marker)
        else { return nil }
        let value = lines[1].dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty, value.count <= 40 else { return nil }
        return TaskSourceStatus(title: value, category: category(for: value))
    }

    /// Tools name statuses freely, so match words, most specific first. Unknown names are to do:
    /// a neutral pill rather than a guess that the work is moving.
    static func category(for title: String) -> Category {
        let text = title.lowercased()
        func has(_ words: String...) -> Bool { words.contains { text.contains($0) } }
        if has("done", "closed", "resolved", "merged", "complete", "released", "won't", "cancel") { return .done }
        if has("block", "on hold", "waiting", "impediment") { return .blocked }
        if has("review", "qa", "testing", "verify", "approval") { return .review }
        if has("progress", "doing", "develop", "started", "active", "draft", "implement") { return .inProgress }
        return .todo
    }
}

struct TaskSourceLink: Equatable, Sendable {
    let kind: TaskSourceKind?
    let url: URL
    /// `owner/repo#12`, `group/project!7`, `PROJ-123`, or the host when the shape is unknown.
    let label: String
    /// GitHub only: what the REST issues endpoint needs to read the item's current state.
    let githubPath: String?

    static let marker = "Source:"

    static func find(in body: String?) -> TaskSourceLink? {
        guard let body else { return nil }
        return taskSourceLinkCache.value(for: body, scan)
    }

    private static func scan(_ body: String) -> TaskSourceLink? {
        for line in body.split(separator: "\n", omittingEmptySubsequences: true).prefix(40) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix(marker) else { continue }
            let value = trimmed.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)
            // Tolerate a markdown link or angle brackets around the URL.
            let cleaned = value.trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
            let candidate = cleaned.range(of: #"https?://[^\s)\]>]+"#, options: .regularExpression).map {
                String(cleaned[$0])
            }
            if let candidate, let link = parse(candidate) { return link }
        }
        return nil
    }

    static func parse(_ string: String) -> TaskSourceLink? {
        guard let url = URL(string: string), let scheme = url.scheme?.lowercased(),
            scheme == "https" || scheme == "http", let host = url.host?.lowercased()
        else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        if host == "github.com", parts.count >= 4, ["issues", "pull"].contains(parts[2]), let number = Int(parts[3]) {
            let repository = "\(parts[0])/\(parts[1])"
            return TaskSourceLink(
                kind: .github, url: url, label: "\(repository)#\(number)",
                githubPath: "/repos/\(repository)/issues/\(number)")
        }
        if host.contains("gitlab"), let dash = parts.firstIndex(of: "-"), dash > 0, parts.count > dash + 2,
            let number = Int(parts[dash + 2])
        {
            let project = parts[..<dash].joined(separator: "/")
            let sigil = parts[dash + 1] == "merge_requests" ? "!" : "#"
            return TaskSourceLink(kind: .gitlab, url: url, label: "\(project)\(sigil)\(number)", githubPath: nil)
        }
        if host.hasSuffix("atlassian.net") || host.contains("jira") {
            let key = url.absoluteString.range(of: #"[A-Z][A-Z0-9]+-[0-9]+"#, options: .regularExpression).map {
                String(url.absoluteString[$0])
            }
            return TaskSourceLink(kind: .jira, url: url, label: key ?? host, githubPath: nil)
        }
        let kind: TaskSourceKind? = host == "app.asana.com" ? .asana : host == "app.clickup.com" ? .clickUp : nil
        return TaskSourceLink(
            kind: kind, url: url, label: kind.map { "\($0.title) #\(parts.last ?? "")" } ?? host, githubPath: nil)
    }
}

enum TaskSourcePresentation {
    /// Search queries for the incoming list, most direct first. A row found by several keeps the
    /// most direct reason.
    /// Mentions never expire on GitHub, so an old @-mention in a stranger's repository would sit
    /// here forever. Only mentions with activity in this window are asked for.
    static let mentionWindowDays = 30

    /// GitHub rejects search queries longer than 256 characters.
    static let maxSearchQueryLength = 256

    /// `projectRepositories` (`owner/name`) adds unassigned issues others opened in the repositories
    /// of Hermes projects, so organisation repositories count as the person's own too.
    static func searchQueries(viewer: String, projectRepositories: [String] = [], now: Date = Date())
        -> [(reason: TaskSourceReason, query: String)]
    {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let since = calendar.date(byAdding: .day, value: -mentionWindowDays, to: now) ?? now
        let day = since.formatted(.iso8601.year().month().day().dateSeparator(.dash))
        let unassigned = "is:open is:issue archived:false no:assignee -author:\(viewer)"
        let repositories = Set(projectRepositories.map { $0.lowercased() }).sorted()
        var queries: [(reason: TaskSourceReason, query: String)] = [
            (.assigned, "is:open archived:false assignee:\(viewer)"),
            (.reviewRequested, "is:open is:pr archived:false review-requested:\(viewer)"),
            (.newInRepository, "\(unassigned) user:\(viewer)"),
        ]
        if !repositories.isEmpty {
            let mention = "is:open archived:false mentions:\(viewer) updated:>=\(day)"
            let scoped = mention + repositories.map { " repo:\($0)" }.joined()
            // The list only shows project mentions. Prefer one scoped search without adding extra batches.
            queries.append((.mentioned, scoped.count <= maxSearchQueryLength ? scoped : mention))
        }
        // Repositories under the person's own account are already covered by `user:`.
        let others = repositories.filter { !$0.hasPrefix(viewer.lowercased() + "/") }
        var batch = unassigned
        for repository in others {
            let term = " repo:\(repository)"
            if batch.count + term.count > maxSearchQueryLength, batch != unassigned {
                queries.append((.newInRepository, batch))
                batch = unassigned
            }
            guard batch.count + term.count <= maxSearchQueryLength else { continue }
            batch += term
        }
        if batch != unassigned { queries.append((.newInRepository, batch)) }
        return queries
    }

    static func item(from row: [String: Any], reason: TaskSourceReason) -> TaskSourceItem? {
        guard let number = row["number"] as? Int, number > 0,
            let title = (row["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
            let urlString = row["html_url"] as? String, let link = TaskSourceLink.parse(urlString),
            link.kind == .github
        else { return nil }
        let repository = String(link.label.prefix { $0 != "#" })
        let labelRows = (row["labels"] as? [[String: Any]]) ?? []
        let labels = labelRows.compactMap { $0["name"] as? String }
        let labelColors = Dictionary(
            labelRows.compactMap { row in
                (row["name"] as? String).flatMap { name in
                    (row["color"] as? String).map { (name, $0) }
                }
            },
            uniquingKeysWith: { first, _ in first })
        let isPullRequest = row["pull_request"] != nil
        let status: TaskSourceStatus? =
            switch row["state"] as? String {
            case "closed": .reported("Closed", category: .done)
            case "open" where isPullRequest && row["draft"] as? Bool == true: .reported("Draft", category: .inProgress)
            case "open": .reported("Open", category: .todo)
            default: nil
            }
        return TaskSourceItem(
            kind: .github, repository: repository, number: number, isPullRequest: isPullRequest,
            title: title, body: (row["body"] as? String) ?? "", url: link.url,
            updatedAt: (row["updated_at"] as? String).flatMap { try? Date($0, strategy: .iso8601) },
            reason: reason, labels: labels, labelColors: labelColors, githubItemID: row["id"] as? Int,
            providerStatus: status)
    }

    /// Merges the per-query results, keeping each item once with its most direct reason, newest first.
    static func merge(_ batches: [[TaskSourceItem]]) -> [TaskSourceItem] {
        var byID: [String: TaskSourceItem] = [:]
        for item in batches.joined() {
            if let existing = byID[item.id], existing.reason <= item.reason { continue }
            byID[item.id] = item
        }
        return byID.values.sorted {
            ($0.updatedAt ?? .distantPast, $1.id) > ($1.updatedAt ?? .distantPast, $0.id)
        }
    }

    /// Task IDs keyed by the source URL they carry, so an item knows it is already planned.
    static func plannedTasks(_ tasks: [KanbanTaskSummary]) -> [String: KanbanTaskSummary] {
        var planned: [String: KanbanTaskSummary] = [:]
        for task in tasks {
            guard let link = TaskSourceLink.find(in: task.detail) else { continue }
            let key = link.url.absoluteString
            // Prefer an open task over a finished one for the same item.
            if let existing = planned[key], KanbanBoardPresentation.lane(for: existing.status) != .done { continue }
            planned[key] = task
        }
        return planned
    }

    struct Group: Identifiable, Equatable {
        /// Nil for repositories no Hermes project points at.
        let projectID: String?
        let title: String
        let items: [TaskSourceItem]
        var id: String { projectID ?? "other" }
    }

    /// Items grouped by the Hermes project whose repository they live in; the rest go last.
    /// Unplanned, unhidden items for one place, newest activity first (the order GitHub returned).
    static func suggestions(
        _ items: [TaskSourceItem], in place: TaskSuggestionPlace, projectByRepository: [String: String],
        planned: [String: KanbanTaskSummary], hidden: [String: TaskSourceReason]
    ) -> (visible: [TaskSourceItem], hidden: [TaskSourceItem]) {
        let here = items.filter { item in
            guard planned[item.id] == nil else { return false }
            switch place {
            // Unassigned issues in a project's repository belong to that project, not your Inbox.
            case .inbox:
                return item.reason != .mentioned
                    && !(item.reason == .newInRepository && project(of: item, projectByRepository) != nil)
            case .project(let id): return project(of: item, projectByRepository) == id
            case .everything: return isRelevant(item, projectByRepository: projectByRepository)
            }
        }
        let isHidden = { (item: TaskSourceItem) in TaskSuggestionMemory.isHidden(item, in: hidden) }
        return (here.filter { !isHidden($0) }, here.filter(isHidden))
    }

    /// Visible suggestions per project, for the sidebar: a project with something to plan is active.
    static func toPlanByProject(
        _ items: [TaskSourceItem], projectByRepository: [String: String], planned: [String: KanbanTaskSummary],
        hidden: [String: TaskSourceReason]
    ) -> [String: Int] {
        var counts: [String: Int] = [:]
        for item in items where planned[item.id] == nil && !TaskSuggestionMemory.isHidden(item, in: hidden) {
            guard let project = project(of: item, projectByRepository) else { continue }
            counts[project, default: 0] += 1
        }
        return counts
    }

    /// Outside your projects, only direct asks count: an assignment or a review request is work
    /// someone handed you; a mention in a repository you haven't added to Hermes is not.
    static func isRelevant(_ item: TaskSourceItem, projectByRepository: [String: String]) -> Bool {
        item.reason != .mentioned || project(of: item, projectByRepository) != nil
    }

    /// The Hermes project an item's repository belongs to.
    static func project(of item: TaskSourceItem, _ projectByRepository: [String: String]) -> String? {
        item.kind == .github ? projectByRepository[item.repository.lowercased()] : nil
    }

    static func groups(
        _ items: [TaskSourceItem], projectByRepository: [String: String], projectNames: [String: String]
    ) -> [Group] {
        var buckets: [String?: [TaskSourceItem]] = [:]
        for item in items {
            guard isRelevant(item, projectByRepository: projectByRepository) else { continue }
            buckets[project(of: item, projectByRepository), default: []].append(item)
        }
        let projects = buckets.keys.compactMap { $0 }.sorted {
            (projectNames[$0] ?? $0).localizedStandardCompare(projectNames[$1] ?? $1) == .orderedAscending
        }
        var groups = projects.map {
            Group(projectID: $0, title: projectNames[$0] ?? "Project", items: buckets[$0] ?? [])
        }
        if let other = buckets[nil], !other.isEmpty {
            groups.append(Group(projectID: nil, title: "Others", items: other))
        }
        return groups
    }

    /// Longest issue body copied into a task; the source link keeps the full text one click away.
    static let bodyLimit = 4000

    static func taskBody(for item: TaskSourceItem) -> String {
        var body = "\(TaskSourceLink.marker) \(item.url.absoluteString)\n"
        if item.kind == .github, let id = item.githubItemID,
            let tracked = TaskSourceTracking.Link(url: item.url.absoluteString, itemID: id)
        {
            body = tracked.header + "\n"
        }
        let kind =
            item.kind == .github
            ? (item.isPullRequest ? "GitHub pull request" : "GitHub issue")
            : "\(item.kind.title) item"
        body += "\(kind) \(item.reference) (\(item.reason.title.lowercased()))\n"
        let text = item.body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            body += "\n" + (text.count > bodyLimit ? String(text.prefix(bodyLimit)) + "\n\n…" : text)
        }
        return body
    }
}
