import Foundation

/// An allow-listed command sent through Hermes' authenticated `shell.exec` RPC.
/// Keeping executable words and arguments separate prevents views and models from
/// constructing ad-hoc shell expressions.
struct HermesCLICommand: Equatable {
    let words: [String]

    init(_ words: [String]) {
        self.words = words
    }

    static func bundledHermUpdate(_ repository: URL, enabled: Bool) -> Self {
        Self(["plugins", "install", repository.absoluteString, "--force", enabled ? "--enable" : "--no-enable"])
    }

    func rendered() throws -> String {
        guard !words.isEmpty else { throw HermesCLIError.invalidCommand }
        return try words.map(Self.quote).joined(separator: " ")
    }

    private static func quote(_ word: String) throws -> String {
        guard !word.unicodeScalars.contains(where: { $0.value == 0 }) else {
            throw HermesCLIError.invalidArgument
        }
        // The executable/subcommands are allow-listed by the adapter as well;
        // quoting them too keeps rendering uniform and testable.
        return "'\(word.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}

enum HermesCLIError: LocalizedError {
    case invalidCommand
    case invalidArgument
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .invalidCommand: "Hermes command is invalid."
        case .invalidArgument: "A Hermes command argument contains an unsupported null character."
        case .failed(let detail): detail
        }
    }
}

struct HermesCLIResult: Equatable, Sendable {
    let stdout: String
    let stderr: String
    let succeeded: Bool
}

extension KanbanTaskContent {
    fileprivate init(response: [String: Any], taskID: String) throws {
        guard let task = response["task"] as? [String: Any], task["id"] as? String == taskID,
            let title = task["title"] as? String, let priority = task["priority"] as? Int,
            let body = task["body"], body is String || body is NSNull
        else { throw HermesCLIError.failed("Hermes did not return the full task fields.") }
        self.init(title: title, body: body as? String ?? "", priority: priority)
    }
}

/// The only CLI projection boundary used by the Dock. It deliberately exposes
/// named Hermes operations rather than a public arbitrary-command API.
@MainActor
final class HermesCLIAdapter {
    private struct KanbanBoardRows: @unchecked Sendable {
        let index: Int
        let rows: [[String: Any]]
    }

    private let rpc: HermesControlRPC
    /// A board read is several MB and seconds of backend CPU (card bodies), and
    /// five pollers ask for it. Background polls join any read of the board
    /// started this recently; explicit refreshes always read fresh.
    var backgroundBoardReadReuse: TimeInterval = 10
    private var boardInventories: [Bool: (startedAt: Date, task: Task<[String], Error>)] = [:]
    private var boardReads: [String: (startedAt: Date, task: Task<KanbanBoardRows, Error>)] = [:]
    private var sessionKanbanRead: (startedAt: Date, task: Task<SessionKanbanInventory, Error>)?

    init(rpc: HermesControlRPC) {
        self.rpc = rpc
    }

    /// Uses Hermes' typed Kanban dashboard projection instead of `shell.exec`.
    /// That endpoint returns card summaries and is not subject to the control
    /// RPC's 4 KB stdout cap (full CLI rows include task bodies).
    func kanbanList(boardSlug: String? = nil, filter: KanbanListFilter = .init(), background: Bool = false) async throws
        -> HermesCLIResult
    {
        if let boardSlug, !boardSlug.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return try await kanbanList(forBoardSlugs: [boardSlug], filter: filter, background: background)
        }
        return try await kanbanListAggregate(filter: filter, background: background)
    }

    /// A long CLI receipt can be truncated by the shell relay. Confirm by the exact write key.
    func kanbanTaskForCreateKey(boardSlug: String, key: String) async throws -> [String: Any]? {
        let board = try await fetchKanbanBoardRows(
            index: 0, boardSlug: boardSlug, includeArchived: false, background: false)
        let matches = board.rows.filter {
            ($0["idempotency_key"] as? String) == key && ($0["status"] as? String) != "archived"
        }
        return matches.count == 1 ? matches.first : nil
    }

    /// The global Control Kanban projection. This intentionally enumerates all
    /// active boards; callers that have a board selection must use `kanbanList`.
    func kanbanListAggregate(filter: KanbanListFilter = .init(), background: Bool = false) async throws
        -> HermesCLIResult
    {
        let slugs = try await kanbanBoardSlugs(includeArchived: filter.includeArchived, background: background)
        return try await kanbanList(forBoardSlugs: slugs, filter: filter, background: background)
    }

    func kanbanLinkTask(id: String) async throws -> KanbanTaskSummary? {
        let inventory = try await rpc.fetchHTTP("/api/plugins/kanban/boards")
        let slugs = try HermesKanbanLinkInventory.boardSlugs(inventory, includeArchived: false)
        var matches: [[String: Any]] = []
        for slug in slugs {
            let path = try Self.kanbanBoardPath(slug) + "&include_archived=false"
            let response = try await rpc.fetchHTTP(path)
            matches += try HermesKanbanLinkInventory.rows(response, boardSlug: slug).filter {
                $0["id"] as? String == id
            }
        }
        guard matches.count <= 1 else { throw HermesKanbanLinkInventory.Ambiguous() }
        guard let row = matches.first else { return nil }
        guard let board = row["board_slug"] as? String,
            let title = (row["title"] as? String) ?? (row["t"] as? String),
            !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let task = ControlCenterModel.parseKanbanTaskSummary(row, boardSlug: board)
        else { throw HermesKanbanLinkInventory.Invalid() }
        return task
    }

    /// The workspace and session Activity share one indexed read of the archive.
    func sessionKanbanInventory(background: Bool, maximumAge: TimeInterval? = nil) async throws
        -> SessionKanbanInventory
    {
        if background, let read = sessionKanbanRead,
            Date().timeIntervalSince(read.startedAt) < (maximumAge ?? backgroundBoardReadReuse)
        {
            return try await read.task.value
        }
        let task = Task { [weak self] in
            guard let self else { throw CancellationError() }
            let slugs = try await kanbanBoardSlugs(includeArchived: true, background: background)
            let boards = try await fetchKanbanBoards(slugs, includeArchived: true, background: background)
            return await Task.detached(priority: .utility) {
                let rows = Self.sorted(boards.flatMap(\.rows), by: "updated")
                let tasks = rows.compactMap { ControlCenterModel.parseKanbanTaskSummary($0, boardSlug: nil) }
                return SessionKanbanInventory(tasks)
            }.value
        }
        sessionKanbanRead = (Date(), task)
        do {
            return try await task.value
        } catch {
            if sessionKanbanRead?.task == task { sessionKanbanRead = nil }
            throw error
        }
    }

    private func kanbanBoardSlugs(includeArchived: Bool, background: Bool) async throws -> [String] {
        if background, let read = boardInventories[includeArchived],
            Date().timeIntervalSince(read.startedAt) < backgroundBoardReadReuse
        {
            return try await read.task.value
        }
        let inventoryPath =
            includeArchived
            ? "/api/plugins/kanban/boards?include_archived=true" : "/api/plugins/kanban/boards"
        let task = Task { [rpc] in
            let inventory = try await rpc.fetchHTTP(inventoryPath)
            let boards = inventory["boards"] as? [[String: Any]] ?? []
            return boards.compactMap { board -> String? in
                guard includeArchived || !(board["archived"] as? Bool ?? false),
                    let slug = board["slug"] as? String, !slug.isEmpty
                else { return nil }
                return slug
            }
        }
        boardInventories[includeArchived] = (Date(), task)
        do {
            return try await task.value
        } catch {
            if boardInventories[includeArchived]?.task == task { boardInventories[includeArchived] = nil }
            throw error
        }
    }

    private func kanbanList(forBoardSlugs boardSlugs: [String], filter: KanbanListFilter, background: Bool) async throws
        -> HermesCLIResult
    {
        let fetchedBoards = try await fetchKanbanBoards(
            boardSlugs, includeArchived: filter.includeArchived, background: background)
        return try await Task.detached(priority: .utility) {
            var rows = fetchedBoards.flatMap(\.rows)
            rows = rows.filter { Self.matches($0, filter: filter) }
            if let sort = filter.sort { rows = Self.sorted(rows, by: sort) }
            let data = try JSONSerialization.data(withJSONObject: rows)
            return HermesCLIResult(stdout: String(decoding: data, as: UTF8.self), stderr: "", succeeded: true)
        }.value
    }

    private func fetchKanbanBoards(_ slugs: [String], includeArchived: Bool, background: Bool) async throws
        -> [KanbanBoardRows]
    {
        try await withThrowingTaskGroup(of: KanbanBoardRows.self, returning: [KanbanBoardRows].self) { group in
            var remaining = slugs.enumerated().makeIterator()
            func schedule(_ entry: (offset: Int, element: String)) {
                group.addTask {
                    try await self.fetchKanbanBoardRows(
                        index: entry.offset, boardSlug: entry.element, includeArchived: includeArchived,
                        background: background)
                }
            }
            for _ in 0..<4 {
                if let entry = remaining.next() { schedule(entry) }
            }
            var results: [KanbanBoardRows] = []
            for try await result in group {
                results.append(result)
                try Task.checkCancellation()
                if let entry = remaining.next() { schedule(entry) }
            }
            return results.sorted { $0.index < $1.index }
        }
    }

    private func invalidateKanbanReads() {
        boardInventories.removeAll()
        boardReads.removeAll()
        sessionKanbanRead = nil
    }

    private func fetchKanbanBoardRows(
        index: Int, boardSlug: String, includeArchived: Bool, background: Bool
    ) async throws -> KanbanBoardRows {
        let key = "\(boardSlug):\(includeArchived)"
        if background, let read = boardReads[key],
            Date().timeIntervalSince(read.startedAt) < backgroundBoardReadReuse
        {
            return KanbanBoardRows(index: index, rows: try await read.task.value.rows)
        }
        let path = try Self.kanbanBoardPath(boardSlug) + "&include_archived=\(includeArchived)"
        let task = Task { [rpc] in
            let response = try await rpc.fetchHTTP(path)
            let columns = response["columns"] as? [[String: Any]] ?? []
            let rows = columns.flatMap { $0["tasks"] as? [[String: Any]] ?? [] }.map { task in
                var task = task
                // The aggregate endpoint does not consistently include the owning
                // board on each card. Preserve the request scope for task actions.
                if task["board_slug"] == nil {
                    task["board_slug"] = boardSlug
                }
                return task
            }
            return KanbanBoardRows(index: 0, rows: rows)
        }
        boardReads[key] = (Date(), task)
        do {
            return KanbanBoardRows(index: index, rows: try await task.value.rows)
        } catch {
            if boardReads[key]?.task == task { boardReads[key] = nil }
            throw error
        }
    }

    private static func kanbanBoardPath(_ slug: String) throws -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let encoded = slug.addingPercentEncoding(withAllowedCharacters: allowed) else {
            throw HermesCLIError.invalidArgument
        }
        return "/api/plugins/kanban/board?board=\(encoded)"
    }

    nonisolated private static func matches(_ row: [String: Any], filter: KanbanListFilter) -> Bool {
        if !filter.includeArchived, row["status"] as? String == "archived" { return false }
        if let status = filter.status, row["status"] as? String != status { return false }
        if let assignee = filter.assignee, !assignee.isEmpty, row["assignee"] as? String != assignee { return false }
        if let sessionID = filter.sessionID, !sessionID.isEmpty, row["session_id"] as? String != sessionID {
            return false
        }
        // Do not approximate Hermes' identity-aware `--mine` filter with
        // "has an assignee". The dashboard projection must explicitly mark
        // ownership or the filter would silently show someone else's work.
        return !filter.mine || (row["is_mine"] as? Bool ?? row["mine"] as? Bool ?? false)
    }

    nonisolated private static func sorted(_ rows: [[String: Any]], by key: String) -> [[String: Any]] {
        guard
            key == "updated" || key == "created-desc" || key == "priority-desc" || key == "title" || key == "status"
                || key == "assignee"
        else { return rows }
        let formatter = ISO8601DateFormatter()
        // Parse each timestamp once, rather than for every sort comparison.
        let indexed = rows.enumerated().map {
            (
                index: $0.offset, row: $0.element,
                date: key == "updated"
                    ? updatedDate($0.element, formatter: formatter)
                    : key == "created-desc" ? createdDate($0.element, formatter: formatter) : nil
            )
        }
        return indexed.sorted { lhs, rhs in
            if key == "updated" || key == "created-desc" {
                switch (lhs.date, rhs.date) {
                case (let left?, let right?) where left != right: return left > right
                case (_?, nil): return true
                case (nil, _?): return false
                default: return lhs.index < rhs.index
                }
            }
            if key == "priority-desc" {
                let leftPriority = priority(lhs.row)
                let rightPriority = priority(rhs.row)
                switch (leftPriority, rightPriority) {
                case (let left?, let right?) where left != right: return left > right
                case (_?, nil): return true
                case (nil, _?): return false
                default: return lhs.index < rhs.index
                }
            }
            let comparison = ((lhs.row[key] as? String) ?? "").localizedCaseInsensitiveCompare(
                (rhs.row[key] as? String) ?? "")
            return comparison == .orderedSame ? lhs.index < rhs.index : comparison == .orderedAscending
        }.map(\.row)
    }

    nonisolated private static func updatedDate(_ row: [String: Any], formatter: ISO8601DateFormatter) -> Date? {
        for key in [
            "updated_at", "updatedAt", "updated", "last_updated_at", "latest_event_at", "completed_at", "started_at",
        ] {
            if let number = row[key] as? NSNumber { return Date(timeIntervalSince1970: number.doubleValue) }
            if let value = row[key] as? Double { return Date(timeIntervalSince1970: value) }
            if let value = row[key] as? String {
                if let timestamp = Double(value) { return Date(timeIntervalSince1970: timestamp) }
                if let date = formatter.date(from: value) { return date }
            }
        }
        return nil
    }

    nonisolated private static func createdDate(_ row: [String: Any], formatter: ISO8601DateFormatter) -> Date? {
        for key in ["created_at", "createdAt", "created"] {
            if let number = row[key] as? NSNumber { return Date(timeIntervalSince1970: number.doubleValue) }
            if let value = row[key] as? Double { return Date(timeIntervalSince1970: value) }
            if let value = row[key] as? String {
                if let timestamp = Double(value) { return Date(timeIntervalSince1970: timestamp) }
                if let date = formatter.date(from: value) { return date }
            }
        }
        return nil
    }

    nonisolated private static func priority(_ row: [String: Any]) -> Int? {
        if let number = row["priority"] as? NSNumber { return number.intValue }
        if let value = row["priority"] as? Int { return value }
        if let value = row["priority"] as? String { return Int(value) }
        return nil
    }
    func kanbanAssignees(boardSlug: String? = nil) async throws -> HermesCLIResult {
        try await run(kanbanWords(boardSlug: boardSlug, action: "assignees") + ["--json"])
    }
    func kanbanShow(boardSlug: String? = nil, taskID: String) async throws -> HermesCLIResult {
        try await run(kanbanWords(boardSlug: boardSlug, action: "show") + ["--json", taskID])
    }
    func kanbanRuns(boardSlug: String? = nil, taskID: String) async throws -> HermesCLIResult {
        try await run(kanbanWords(boardSlug: boardSlug, action: "runs") + ["--json", taskID])
    }
    func kanbanStats(boardSlug: String? = nil) async throws -> HermesCLIResult {
        try await run(kanbanWords(boardSlug: boardSlug, action: "stats") + ["--json"])
    }
    /// Lists boards through the Kanban dashboard API, the same surface that
    /// loads the board itself, so the board menu does not depend on the
    /// `shell.exec` capability probe. The rows keep the CLI's JSON shape.
    func kanbanBoardsOverHTTP(includeArchived: Bool = false) async throws -> HermesCLIResult {
        let path = includeArchived ? "/api/plugins/kanban/boards?include_archived=true" : "/api/plugins/kanban/boards"
        guard let boards = try await rpc.fetchHTTP(path)["boards"] as? [[String: Any]] else {
            throw HermesCLIError.failed("Hermes Kanban returned no board inventory.")
        }
        let data = try JSONSerialization.data(withJSONObject: boards)
        return HermesCLIResult(stdout: String(decoding: data, as: UTF8.self), stderr: "", succeeded: true)
    }
    /// Creates a board through the Kanban dashboard API (`POST /boards`).
    func kanbanCreateBoardOverHTTP(slug: String, name: String) async throws -> HermesCLIResult {
        _ = try await rpc.sendHTTP("POST", path: "/api/plugins/kanban/boards", body: ["slug": slug, "name": name])
        return HermesCLIResult(stdout: "", stderr: "", succeeded: true)
    }
    func kanbanBoards(includeArchived: Bool = false) async throws -> HermesCLIResult {
        var words = ["hermes", "kanban", "boards", "list", "--json"]
        if includeArchived { words.append("--all") }
        return try await run(words)
    }
    /// `boards` is filesystem-only in Hermes and ignores `--board`, so the
    /// words never carry a task-routing board.
    func kanbanCreateBoard(slug: String, name: String) async throws -> HermesCLIResult {
        try await run(["hermes", "kanban", "boards", "create", "--name=\(name)", "--", slug])
    }
    func kanbanDiagnostics(boardSlug: String? = nil, severity: String? = nil, taskID: String? = nil) async throws
        -> HermesCLIResult
    {
        var words = kanbanWords(boardSlug: boardSlug, action: "diagnostics") + ["--json"]
        if let severity, !severity.isEmpty { words += ["--severity", severity] }
        if let taskID, !taskID.isEmpty { words += ["--task", taskID] }
        return try await run(words)
    }
    func kanbanAttachments(boardSlug: String? = nil, taskID: String) async throws -> HermesCLIResult {
        try await run(kanbanWords(boardSlug: boardSlug, action: "attachments") + ["--json", taskID])
    }
    func promptSize(platform: String? = nil) async throws -> HermesCLIResult {
        var words = ["hermes", "prompt-size", "--json"]
        if let platform, !platform.isEmpty { words += ["--platform", platform] }
        return try await run(words)
    }
    func kanbanCreate(
        boardSlug: String? = nil, title: String, body: String?, projectID: String? = nil, parentID: String? = nil,
        additionalParentIDs: [String] = [], assignee: String? = nil, idempotencyKey: String? = nil,
        initialStatus: String? = nil, createdBy: String? = nil
    ) async throws
        -> HermesCLIResult
    {
        var words = kanbanWords(boardSlug: boardSlug, action: "create") + ["--json"]
        // Blocked keeps a task out of Ready, where the dispatcher would pick it up, until it's parked.
        if let initialStatus, !initialStatus.isEmpty { words.append("--initial-status=\(initialStatus)") }
        if let createdBy, !createdBy.isEmpty { words.append("--created-by=\(createdBy)") }
        // Hermes returns the existing task for a known key, so planning an item twice never duplicates it.
        if let idempotencyKey, !idempotencyKey.isEmpty { words.append("--idempotency-key=\(idempotencyKey)") }
        // Free text goes after `--` or as `--opt=value`: argparse would
        // otherwise read a title/body starting with "-" as an option.
        if let body, !body.isEmpty { words.append("--body=\(body)") }
        // Links the task to a Hermes project, anchoring its worktree in that project's repo.
        if let projectID, !projectID.isEmpty { words.append("--project=\(projectID)") }
        // The new task waits on its parent and starts once the parent is done.
        if let parentID, !parentID.isEmpty { words.append("--parent=\(parentID)") }
        for id in additionalParentIDs { words.append("--parent=\(id)") }
        if let assignee, !assignee.isEmpty { words.append("--assignee=\(assignee)") }
        words += ["--", title]
        return try await run(words)
    }
    /// The `origin` URL of a repository on the gateway's host, read through `shell.exec`, so a
    /// remote or SSH gateway's project paths resolve where they actually live.
    func gitOriginURL(path: String) async throws -> HermesCLIResult {
        try await run(["git", "-C", path, "remote", "get-url", "origin"])
    }
    func kanbanAttributeSession(taskID: String, sessionID: String) async throws -> HermesCLIResult {
        defer { invalidateKanbanReads() }
        return try await run([
            "bash", "\(NSHomeDirectory())/.hermes/scripts/kanban-attribute-session.sh", taskID, sessionID,
        ])
    }
    func configGetCommandAllowlist() async throws -> HermesCLIResult {
        try await run(["hermes", "config", "get", "command_allowlist"])
    }
    func kanbanComplete(boardSlug: String? = nil, taskID: String) async throws -> HermesCLIResult {
        try await run(
            kanbanWords(boardSlug: boardSlug, action: "complete") + [
                taskID, "--summary", "Completed from Hermes Control",
            ])
    }
    func kanbanBlock(boardSlug: String? = nil, taskID: String) async throws -> HermesCLIResult {
        try await run(kanbanWords(boardSlug: boardSlug, action: "block") + [taskID, "Blocked from Hermes Control"])
    }
    func kanbanUnblock(boardSlug: String? = nil, taskID: String, reason: String = "Unblocked from Hermes Control")
        async throws -> HermesCLIResult
    { try await run(kanbanWords(boardSlug: boardSlug, action: "unblock") + [taskID, "--reason", reason]) }
    func kanbanArchive(boardSlug: String? = nil, taskID: String) async throws -> HermesCLIResult {
        try await run(kanbanWords(boardSlug: boardSlug, action: "archive") + [taskID])
    }
    func kanbanComment(boardSlug: String? = nil, taskID: String, text: String) async throws -> HermesCLIResult {
        try await run(kanbanWords(boardSlug: boardSlug, action: "comment") + [taskID, "--", text])
    }

    func kanbanCommentOverHTTP(_ identity: KanbanTaskIdentity, text: String) async throws -> HermesCLIResult {
        guard let board = identity.boardSlug, !board.isEmpty, !identity.taskID.isEmpty,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw HermesCLIError.invalidArgument }
        let path = try kanbanTaskPath(identity.taskID, board: board, suffix: "/comments")
        defer { invalidateKanbanReads() }
        let receipt = try await rpc.sendHTTP("POST", path: path, body: ["body": text, "author": "Herm"])
        guard receipt["ok"] as? Bool == true else {
            throw HermesCLIError.failed("Hermes did not confirm the comment. Refresh Activity before retrying.")
        }
        return HermesCLIResult(stdout: "", stderr: "", succeeded: true)
    }

    func kanbanSchedule(boardSlug: String? = nil, taskID: String, reason: String) async throws -> HermesCLIResult {
        try await run(kanbanWords(boardSlug: boardSlug, action: "schedule") + [taskID, "--", reason])
    }
    func kanbanAssign(boardSlug: String? = nil, taskID: String, profile: String, reassign: Bool, reclaim: Bool)
        async throws -> HermesCLIResult
    {
        var words = kanbanWords(boardSlug: boardSlug, action: reassign ? "reassign" : "assign")
        if reassign && reclaim { words.append("--reclaim") }
        words += [taskID, profile]
        return try await run(words)
    }
    /// Moves a card the way the Hermes desktop board does on a lane drop:
    /// PATCH the plugin task route, which applies the workflow-aware
    /// transition (unblock, reopen review) rather than a raw status write.
    func kanbanMove(boardSlug: String? = nil, taskID: String, status: String) async throws -> HermesCLIResult {
        let path = try kanbanTaskPath(taskID, board: boardSlug)
        defer { invalidateKanbanReads() }
        _ = try await rpc.sendHTTP("PATCH", path: path, body: ["status": status])
        return HermesCLIResult(stdout: "", stderr: "", succeeded: true)
    }

    func tasksDetail(_ identity: KanbanTaskIdentity) async throws -> [String: Any] {
        guard let board = identity.boardSlug, !board.isEmpty else { throw HermesCLIError.invalidArgument }
        return try await rpc.fetchHTTP(kanbanTaskPath(identity.taskID, board: board))
    }

    func kanbanDelete(_ identity: KanbanTaskIdentity) async throws -> HermesCLIResult {
        guard let board = identity.boardSlug, !board.isEmpty, !identity.taskID.isEmpty else {
            throw HermesCLIError.invalidArgument
        }
        let path = try kanbanTaskPath(identity.taskID, board: board)
        defer { invalidateKanbanReads() }
        let receipt = try await rpc.sendHTTP("DELETE", path: path, body: [:])
        guard receipt["deleted"] as? Bool == true, receipt["task_id"] as? String == identity.taskID else {
            throw HermesCLIError.failed("Hermes did not confirm this deletion. Refresh the board before retrying.")
        }
        return HermesCLIResult(stdout: "", stderr: "", succeeded: true)
    }

    func kanbanTaskContent(_ identity: KanbanTaskIdentity) async throws -> KanbanTaskContent {
        let response = try await tasksDetail(identity)
        return try KanbanTaskContent(response: response, taskID: identity.taskID)
    }

    func kanbanEdit(
        _ identity: KanbanTaskIdentity, content: KanbanTaskContent, original: KanbanTaskContent
    ) async throws -> [String: Any] {
        let title = content.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let board = identity.boardSlug, !board.isEmpty, !title.isEmpty else {
            throw HermesCLIError.failed("A board and task title are required.")
        }
        var changes: [String: Any] = [:]
        if content.title != original.title { changes["title"] = title }
        if content.body != original.body { changes["body"] = content.body }
        if content.priority != original.priority { changes["priority"] = content.priority }
        guard !changes.isEmpty else { throw HermesCLIError.failed("No task fields changed.") }
        let path = try kanbanTaskPath(identity.taskID, board: board)
        defer { invalidateKanbanReads() }
        let response = try await rpc.sendHTTP("PATCH", path: path, body: changes)
        let saved = try KanbanTaskContent(response: response, taskID: identity.taskID)
        guard changes["title"] == nil || saved.title == title,
            changes["body"] == nil || saved.body == content.body,
            changes["priority"] == nil || saved.priority == content.priority
        else { throw HermesCLIError.failed("Hermes returned different task fields. Refresh the card before retrying.") }
        return response
    }

    private func kanbanTaskPath(_ taskID: String, board boardSlug: String?, suffix: String = "") throws -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let encodedID = taskID.addingPercentEncoding(withAllowedCharacters: allowed) else {
            throw HermesCLIError.invalidArgument
        }
        var path = "/api/plugins/kanban/tasks/\(encodedID)\(suffix)"
        if let boardSlug, !boardSlug.isEmpty {
            guard let encodedBoard = boardSlug.addingPercentEncoding(withAllowedCharacters: allowed) else {
                throw HermesCLIError.invalidArgument
            }
            path += "?board=\(encodedBoard)"
        }
        return path
    }
    func kanbanPromote(boardSlug: String? = nil, taskID: String, reason: String) async throws -> HermesCLIResult {
        try await run(kanbanWords(boardSlug: boardSlug, action: "promote") + [taskID, "--", reason])
    }
    func kanbanReclaim(boardSlug: String? = nil, taskID: String, reason: String) async throws -> HermesCLIResult {
        try await run(kanbanWords(boardSlug: boardSlug, action: "reclaim") + ["--reason=\(reason)", taskID])
    }

    /// Removes one entry from Hermes' credential pool. Hermes performs any
    /// source-specific cleanup (such as its singleton device-code login).
    /// Read-only: Hermes peeks each pool and marks the credential it would pick with `←`.
    /// `profileID` nil keeps the gateway's own profile.
    func authList(profileID: String? = nil) async throws -> HermesCLIResult {
        try await run(authWords(profileID) + ["list"])
    }
    private func authWords(_ profileID: String?) -> [String] {
        ["hermes"] + (profileID.map { ["--profile", $0] } ?? []) + ["auth"]
    }
    /// Moves a pooled credential to `priority` (0 = first pick under `fill_first`).
    func authPriority(
        provider: String, credentialID: String, priority: Int, profileID: String? = nil
    ) async throws -> HermesCLIResult {
        try await run(authWords(profileID) + ["priority", provider, credentialID, String(priority)])
    }
    func authRemove(provider: String, credentialID: String, profileID: String? = nil) async throws -> HermesCLIResult {
        try await run(authWords(profileID) + ["remove", provider, credentialID])
    }

    func profileDeleteHelp() async throws -> HermesCLIResult {
        try await run(["hermes", "profile", "delete", "--help"])
    }

    func sessionPinHelp(pinned: Bool) async throws -> HermesCLIResult {
        try await run(["hermes", "sessions", pinned ? "pin" : "unpin", "--help"])
    }

    func renameSavedSession(sessionID: String, title: String, profileID: String?) async throws {
        let help = try await run(["hermes", "sessions", "rename", "--help"])
        guard help.succeeded, help.stdout.contains("sessions rename"), help.stdout.contains("session_id"),
            help.stdout.contains("title")
        else { throw HermesCLIError.failed("Session renaming is unavailable.") }
        let result = try await run(
            ["hermes"] + (profileID.map { ["--profile", $0] } ?? [])
                + ["sessions", "rename", "--", sessionID, title])
        guard result.succeeded else {
            throw HermesCLIError.failed(
                HermesDiagnosticsService.safeSummary(
                    result.stderr.isEmpty ? result.stdout : result.stderr))
        }
    }

    func setSessionPinned(_ pinned: Bool, sessionID: String, profileID: String?) async throws -> HermesCLIResult {
        guard !sessionID.isEmpty else { throw HermesCLIError.invalidArgument }
        return try await run(
            ["hermes"] + (profileID.map { ["--profile", $0] } ?? [])
                + ["sessions", pinned ? "pin" : "unpin", "--", sessionID])
    }

    func deleteProfile(profileID: String) async throws -> HermesCLIResult {
        guard !profileID.isEmpty, profileID.lowercased() != "default" else {
            throw HermesCLIError.failed("The default Bot cannot be deleted.")
        }
        return try await run(["hermes", "profile", "delete", "--yes", "--", profileID])
    }

    func cronRun(jobID: String) async throws -> HermesCLIResult { try await run(["hermes", "cron", "run", jobID]) }
    func cronRuns(limit: Int = 20, jobID: String? = nil, profileID: String? = nil) async throws -> HermesCLIResult {
        try await run(
            ["hermes"] + (profileID.map { ["--profile", $0] } ?? []) + ["cron", "runs", "--limit", String(limit)]
                + (jobID.map { [$0] } ?? []))
    }
    func cronEdit(jobID: String, changes: [CronEditField: String], profileID: String? = nil) async throws
        -> HermesCLIResult
    {
        var words = ["hermes"] + (profileID.map { ["--profile", $0] } ?? []) + ["cron", "edit"]
        for field in CronEditField.allCases {
            if let value = changes[field] { words.append("\(field.flag)=\(value)") }
        }
        words.append(jobID)
        return try await run(words)
    }

    func mcpList() async throws -> HermesCLIResult { try await run(["hermes", "mcp", "list"]) }
    func enabledSkillsList() async throws -> HermesCLIResult {
        try await run(HermesFeatureContract.enabledSkillsCommand.words)
    }
    func mcpTest(name: String) async throws -> HermesCLIResult { try await run(["hermes", "mcp", "test", name]) }
    func openRouterUsageHelp(profileID: String?) async throws -> HermesCLIResult {
        try await run(["hermes", "--profile", HermesRemoteProviderService.profileName(profileID), "usage", "--help"])
    }
    func openRouterUsage(profileID: String?) async throws -> HermesCLIResult {
        try await run(
            ["hermes", "--profile", HermesRemoteProviderService.profileName(profileID)]
                + ["usage", "--provider", "openrouter", "--json"])
    }
    func journey() async throws -> HermesCLIResult { try await run(["hermes", "journey", "--json"]) }
    func sessionStats() async throws -> HermesCLIResult { try await run(["hermes", "sessions", "stats"]) }
    func memoryStatus() async throws -> HermesCLIResult { try await run(["hermes", "memory", "status"]) }
    func skinList() async throws -> HermesCLIResult { try await run(["hermes", "skin", "list"]) }
    func installedPetsList() async throws -> HermesCLIResult {
        try await run(["hermes", "pets", "list", "--installed"])
    }
    func emergencyStop(reason: String? = nil) async throws -> HermesCLIResult {
        var words = ["hermes", "pause"]
        if let reason, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            words.append("--reason=\(reason)")
        }
        return try await run(words)
    }
    func resumeEmergencyStop() async throws -> HermesCLIResult { try await run(["hermes", "resume"]) }

    private static let kanbanReadActions: Set<String> = [
        "assignees", "show", "runs", "stats", "diagnostics", "attachments", "boards", "list",
    ]

    static func isKanbanMutation(_ words: [String]) -> Bool {
        guard words.starts(with: ["hermes", "kanban"]) else { return false }
        var rest = words.dropFirst(2)
        if rest.first == "--board" { rest = rest.dropFirst(2) }
        return rest.first.map { !kanbanReadActions.contains($0) } ?? false
    }

    private func kanbanWords(boardSlug: String?, action: String) -> [String] {
        var words = ["hermes", "kanban"]
        if let boardSlug, !boardSlug.isEmpty { words += ["--board", boardSlug] }
        words.append(action)
        return words
    }

    private func run(_ words: [String]) async throws -> HermesCLIResult {
        // A card change must not be hidden behind the shared board read.
        defer { if Self.isKanbanMutation(words) { invalidateKanbanReads() } }
        let raw = try await rpc.runCommand(HermesCLICommand(words))
        let stdout = raw["stdout"] as? String ?? ""
        let stderr = HermesDiagnosticsService.safeSummary(raw["stderr"] as? String ?? "")
        let succeeded = AppleRemindersAdapter.shellResultSucceeded(raw)
        return HermesCLIResult(stdout: stdout, stderr: stderr, succeeded: succeeded)
    }
}
