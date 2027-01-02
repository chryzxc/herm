import Foundation

@MainActor
enum HumanDateFormatting {
    private static let parsedDates: NSCache<NSString, NSDate> = {
        let cache = NSCache<NSString, NSDate>()
        cache.countLimit = 4_096
        return cache
    }()

    static let dateAndTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.locale = .current
        return formatter
    }()

    static let timeOnly: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        formatter.locale = .current
        return formatter
    }()

    static func dateAndTime(_ date: Date) -> String {
        dateAndTime.string(from: date)
    }

    static func timeOnly(_ date: Date) -> String {
        timeOnly.string(from: date)
    }

    static func dateAndTime(_ rawValue: String) -> String {
        guard let date = date(rawValue) else { return rawValue }
        return dateAndTime(date)
    }

    static func date(_ rawValue: String) -> Date? {
        let key = rawValue as NSString
        if let date = parsedDates.object(forKey: key) { return date as Date }
        let parsed = ISO8601Parsing.fractionalDate(rawValue) ?? ISO8601Parsing.date(rawValue)
        if let parsed { parsedDates.setObject(parsed as NSDate, forKey: key) }
        return parsed
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter
    }()

    private static let relativeFullFormatter = RelativeDateTimeFormatter()

    /// "2 hours ago", for list rows that re-render on every scroll frame.
    static func relative(_ date: Date, now: Date = .now) -> String {
        relativeFullFormatter.localizedString(for: date, relativeTo: now)
    }

    /// "in 3 hr" / "2 days ago"; falls back to the raw value when it is not ISO 8601.
    static func relative(_ rawValue: String, now: Date = .now) -> String {
        guard let date = date(rawValue) else { return rawValue }
        return relativeFormatter.localizedString(for: date, relativeTo: now)
    }
}

@MainActor
enum CronScheduleFormatting {
    static func humanReadable(_ expression: String) -> String {
        if let interval = intervalDescription(expression) { return interval }
        let fields = expression.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard fields.count == 5 else { return "Custom schedule" }

        let minute = fields[0]
        let hour = fields[1]
        let dayOfMonth = fields[2]
        let month = fields[3]
        let dayOfWeek = fields[4]

        if minute.hasPrefix("*/"), hour == "*", dayOfMonth == "*", month == "*", dayOfWeek == "*",
            let interval = Int(minute.dropFirst(2)), interval > 0
        {
            return interval == 1 ? "Every minute" : "Every \(interval) minutes"
        }
        if hour.hasPrefix("*/"), dayOfMonth == "*", month == "*", dayOfWeek == "*",
            let interval = Int(hour.dropFirst(2)), let minuteValue = Int(minute), interval > 0,
            (0...59).contains(minuteValue)
        {
            let time = clockTime(hour: 0, minute: minuteValue)
            return interval == 1 ? "Every hour at \(time)" : "Every \(interval) hours at \(time)"
        }

        guard let hourValue = Int(hour), let minuteValue = Int(minute),
            (0...23).contains(hourValue), (0...59).contains(minuteValue)
        else {
            return "Custom schedule"
        }
        let time = clockTime(hour: hourValue, minute: minuteValue)
        if dayOfMonth == "*", month == "*", dayOfWeek == "*" { return "Every day at \(time)" }
        if dayOfMonth == "*", month == "*", dayOfWeek == "1-5" { return "Weekdays at \(time)" }
        if dayOfMonth == "*", month == "*", let weekday = weekdayName(dayOfWeek) {
            return "Every \(weekday) at \(time)"
        }
        if dayOfMonth != "*", month == "*", dayOfWeek == "*" {
            return "Day \(dayOfMonth) of every month at \(time)"
        }
        return "Custom schedule at \(time)"
    }

    /// Hermes interval schedules such as "every 15m", "every 1440m", "every 2h".
    private static func intervalDescription(_ expression: String) -> String? {
        let parts = expression.lowercased().split(separator: " ")
        guard parts.count == 2, parts[0] == "every", let unit = parts[1].last,
            let value = Int(parts[1].dropLast()), value > 0
        else { return nil }
        let minutes: Int
        switch unit {
        case "m": minutes = value
        case "h": minutes = value * 60
        case "d": minutes = value * 1_440
        default: return nil
        }
        if minutes % 10_080 == 0 { return minutes == 10_080 ? "Every week" : "Every \(minutes / 10_080) weeks" }
        if minutes % 1_440 == 0 { return minutes == 1_440 ? "Every day" : "Every \(minutes / 1_440) days" }
        if minutes % 60 == 0 { return minutes == 60 ? "Every hour" : "Every \(minutes / 60) hours" }
        return minutes == 1 ? "Every minute" : "Every \(minutes) minutes"
    }

    private static func clockTime(hour: Int, minute: Int) -> String {
        let normalizedHour = hour % 24
        let displayHour = normalizedHour % 12 == 0 ? 12 : normalizedHour % 12
        let suffix = normalizedHour >= 12 ? "PM" : "AM"
        return String(format: "%d:%02d %@", displayHour, minute, suffix)
    }

    private static func weekdayName(_ value: String) -> String? {
        switch value {
        case "0", "7": "Sunday"
        case "1": "Monday"
        case "2": "Tuesday"
        case "3": "Wednesday"
        case "4": "Thursday"
        case "5": "Friday"
        case "6": "Saturday"
        default: nil
        }
    }
}

enum CapabilitySource: String, Codable, Equatable {
    case gateway
    case cli
    case local
    case external
}

enum CapabilityCategory: String, Codable, CaseIterable, Hashable {
    case core
    case integration
    case review
    case security
}

enum CapabilityProvenance: String, Codable, Equatable {
    case hermesGateway
    case hermesCLI
    case localTool
    case external
}

enum CapabilityProbeState: String, Codable, Equatable {
    case verified
    case unverified
    case missing
    case unsupported
}

enum CapabilityAccessClassification: String, Codable, Equatable {
    case safeReadOnly
    case confirmedMutation
    case externalSetup
}

enum CapabilityAccess: String, Codable, Equatable {
    case readOnly
    case confirmedMutation
    case externalSetup
}

enum CapabilityAvailability: String, Codable, Equatable {
    case available
    case unsupported
    case unavailable
}

struct ApprovalPresentation: Equatable {
    let title: String
    let detail: String
    let detailIsCommand: Bool
    /// Why Hermes flagged the command (its `description`), shown under the command.
    var reason: String? = nil
    /// The decisions Hermes offers for this request, in order (once / session / always / deny).
    var choices: [String] = ApprovalChoice.all
    var requestID: String? = nil
    /// Hermes' safety check denied this; the owner may still override it once.
    var smartDenied = false
    /// A separate action body is for the in-app review only, never a notification.
    var actionPreview: String?

    static func from(payload: [String: Any]) -> ApprovalPresentation {
        let command = stringValue(in: payload, keys: ["command", "cmd"])
        // The description/reason is usually the safety rule that triggered the
        // approval (for example, "recursive delete"). Lead with the command so
        // every approval surface shows the exact action the user is deciding on.
        let detail =
            command
            ?? stringValue(in: payload, keys: ["message", "details", "description", "reason"])
            ?? "Herm wants to perform an action."

        let title =
            stringValue(in: payload, keys: ["title", "approval_title", "action_title"])
            ?? (command != nil ? "Run command" : "Review requested action")

        let description = stringValue(in: payload, keys: ["description", "reason"])
        let smartDenied = payload["smart_denied"] as? Bool == true
        // Mirror Hermes' `_approval_request_payload` when an older backend omits `choices`.
        var choices = (payload["choices"] as? [String])?.filter(ApprovalChoice.all.contains) ?? []
        if choices.isEmpty {
            choices = [ApprovalChoice.once]
            if !smartDenied, payload["allow_session"] as? Bool != false {
                choices.append(ApprovalChoice.session)
                if payload["allow_permanent"] as? Bool != false { choices.append(ApprovalChoice.always) }
            }
            choices.append(ApprovalChoice.deny)
        }
        let preview = stringValue(in: payload, keys: ["details"])
        return ApprovalPresentation(
            title: title,
            detail: detail,
            detailIsCommand: command != nil,
            reason: command != nil && description != detail ? description : nil,
            choices: choices,
            requestID: stringValue(in: payload, keys: ["request_id"]),
            smartDenied: smartDenied,
            actionPreview: preview == detail ? nil : preview
        )
    }

    static func alwaysAllowCaption(for presentation: ApprovalPresentation) -> String {
        guard presentation.detailIsCommand else {
            return "Hermes may limit this to the current session for content findings."
        }
        return "Always allow persists this command in Hermes' allowlist and never asks again."
    }

    static func alwaysAllowCaption(title: String, detail: String) -> String {
        alwaysAllowCaption(
            for: ApprovalPresentation(
                title: title,
                detail: detail,
                detailIsCommand: title == "Run command"
            ))
    }

    private static func stringValue(in payload: [String: Any], keys: [String]) -> String? {
        for key in keys {
            guard let value = payload[key] as? String else { continue }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }
}

enum ApprovalChoice {
    static let deny = "deny"
    static let once = "once"
    static let always = "always"
    static let session = "session"
    static let all = [once, session, always, deny]
}

enum ControlSource: String, Codable, Hashable {
    case hermesSession
    case hermesApproval
    case hermesClarification
    case hermesAgentRun
    case hermesCronJob
    case appleReminder
    case hermesProject
}

struct ControlReference: Identifiable, Codable, Hashable, Sendable {
    let id: String
    let source: ControlSource
    let sourceID: String
    var sessionID: String?
    var projectID: String?
    var clarificationRequestID: String?

    init(
        source: ControlSource, sourceID: String, sessionID: String? = nil, projectID: String? = nil,
        clarificationRequestID: String? = nil
    ) {
        self.source = source
        self.sourceID = sourceID
        self.sessionID = sessionID
        self.projectID = projectID
        self.clarificationRequestID = clarificationRequestID
        self.id = "\(source.rawValue):\(sourceID)"
    }
}

enum AttentionKind: String, Codable, CaseIterable {
    case approval
    case clarification
    case failure
    case completed
    case reminder
}

enum AttentionState: String, Codable {
    case open
    case snoozed
    case dismissed
    case resolved
}

enum AttentionAction: String, Codable, CaseIterable {
    case approve
    case deny
    case respond
    case resume
    case stop
    case open
    case dismiss
    case complete
}

struct AttentionItem: Identifiable, Codable, Equatable, Sendable {
    let id: String
    var reference: ControlReference
    let kind: AttentionKind
    var title: String
    var detail: String
    var createdAt: Date
    var state: AttentionState
    var actions: [AttentionAction]
    /// Hermes may offer safe, concrete replies for a clarification. Optional
    /// preserves compatibility with attention rows saved before choices were
    /// introduced.
    var choices: [String]? = nil
}

struct ReminderSummary: Identifiable, Codable, Equatable {
    let id: String
    let title: String
    let list: String?
    let dueDate: Date?
    let isOverdue: Bool
}

struct SessionSummary: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let storedSessionID: String?
    let profileID: String?
    let title: String
    let state: String
    let preview: String?
    let updatedAt: Date?
    let source: String?

    var appearsInSessionList: Bool { HermesSession.appearsInSessionList(source: source) }

    var displayPreview: String? {
        SessionPreviewPresentation.summary(preview)
    }

    var lastUpdatedAt: Date? { updatedAt }

    func projectConversation(profileID fallbackProfileID: String?) -> HermesSession {
        HermesSession(
            id: storedSessionID ?? id, profileID: profileID ?? fallbackProfileID, title: title,
            preview: displayPreview ?? "", startedAt: nil, updatedAt: updatedAt, messageCount: 0,
            source: source ?? "project")
    }

    var projectConversationID: ProfileScopedID {
        ProfileScopedID(profileID: profileID, resourceID: storedSessionID ?? id)
    }

    init(
        id: String, title: String, state: String, preview: String?, updatedAt: Date? = nil,
        profileID: String? = nil, storedSessionID: String? = nil, source: String? = nil
    ) {
        self.storedSessionID = storedSessionID
        self.id = id
        self.profileID = profileID
        self.title = title
        self.state = state
        self.preview = preview
        self.updatedAt = updatedAt
        self.source = source
    }
}

/// Stable, user-facing lifecycle semantics for session rows. Hermes may add
/// transport states over time; unknown or missing attribution must never look
/// like an idle/completed session.
enum SessionLifecycleStatus: String, CaseIterable, Equatable, Sendable {
    case active
    case completed
    case failed
    case stale
    case unavailable

    var label: String { rawValue.capitalized }
}

enum SessionLifecyclePresentation {
    static func status(for session: SessionSummary, refresh: ProjectionRefreshState? = nil) -> SessionLifecycleStatus {
        guard !session.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .unavailable }
        if refresh?.isStale == true { return .stale }
        if refresh?.lastSuccess == nil, refresh?.error != nil { return .unavailable }

        switch session.state
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
        {
        case "running", "active", "working", "busy", "streaming", "pending", "queued",
            "starting", "needs_approval", "needs_clarification", "waiting", "waiting_for_input":
            return .active
        case "completed", "complete", "done", "idle", "finished", "archived":
            return .completed
        case "failed", "failure", "error", "errored":
            return .failed
        default:
            return .unavailable
        }
    }

    static func detail(for session: SessionSummary, refresh: ProjectionRefreshState? = nil) -> String {
        status(for: session, refresh: refresh).label
    }

    static func rowLabel(for session: SessionSummary, isCurrent: Bool, refresh: ProjectionRefreshState? = nil) -> String
    {
        let lifecycle = detail(for: session, refresh: refresh)
        return isCurrent ? "Current · \(lifecycle)" : lifecycle
    }

    static func accessibilityLabel(for session: SessionSummary, refresh: ProjectionRefreshState? = nil) -> String {
        "\(detail(for: session, refresh: refresh)): \(session.title)"
    }

    static func accessibilityLabel(for session: SessionSummary, isCurrent: Bool, refresh: ProjectionRefreshState? = nil)
        -> String
    {
        "\(rowLabel(for: session, isCurrent: isCurrent, refresh: refresh)): \(session.title)"
    }
}

/// Session list rows are an operational summary, not a transport log. Hermes
/// can return the last response as a JSON envelope (for example a failed shell
/// command), which is useful in Activity but noisy and potentially sensitive in
/// navigation.
enum SessionPreviewPresentation {
    // NSCache synchronizes access from sidebar search workers and visible rows.
    private final class PreviewCache: @unchecked Sendable {
        let entries = NSCache<NSString, NSString>()
        init() {
            entries.countLimit = 1024
            entries.totalCostLimit = 1_048_576
        }
    }
    private static let cache = PreviewCache()

    static func summary(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        guard value.utf8.count <= 4096 else { return format(value) }
        let key = value as NSString
        if let saved = cache.entries.object(forKey: key) { return saved as String }
        guard let result = format(value) else { return nil }
        cache.entries.setObject(result as NSString, forKey: key, cost: value.utf8.count + result.utf8.count)
        return result
    }

    private static func format(_ input: String) -> String? {
        var value = input
        // Older Herm builds appended instruction blocks to prompts; Hermes
        // previews are truncated, so the closing marker is often missing.
        for marker in ["[Herm rendering context v1]", "<herm-simulator-preference>", "<herm-design>"] {
            if let context = value.range(of: marker) { value = String(value[..<context.lowerBound]) }
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
            let payload = try? JSONSerialization.jsonObject(with: data),
            let dictionary = payload as? [String: Any]
        {
            return summary(for: dictionary)
        }

        let normalized = trimmed.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        if normalized.lowercased().hasPrefix("blocked:") {
            return "Blocked — action needs approval"
        }
        if normalized.lowercased().hasPrefix("error:") {
            return "Session reported an error"
        }
        if normalized.hasPrefix("{") || normalized.hasPrefix("[") {
            return "Session activity updated"
        }
        return normalized
    }

    private static func summary(for payload: [String: Any]) -> String {
        let error = (payload["error"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let exitCode = payload["exit_code"] as? Int

        if let error, !error.isEmpty {
            let lowercaseError = error.lowercased()
            if lowercaseError.contains("blocked") || lowercaseError.contains("approval") {
                return "Blocked — action needs approval"
            }
            if lowercaseError.contains("permission") || lowercaseError.contains("denied") {
                return "Blocked — permission required"
            }
            return "Session command failed"
        }
        if let exitCode, exitCode != 0 {
            return "Command failed (exit code \(exitCode))"
        }
        if let state = payload["state"] as? String, !state.isEmpty {
            return state.replacingOccurrences(of: "_", with: " ").capitalized
        }
        return "Session activity updated"
    }
}

struct SessionActivityStep: Equatable, Sendable {
    let id: String
    let name: String
    let timestamp: Date
    var isCompletedReply = false
}

struct LatestActivityItem: Identifiable, Equatable, Sendable {
    let id: String
    let sessionID: String
    let sessionTitle: String
    let state: String
    let activityName: String
    let timestamp: Date
    var profileID: String? = nil
}

enum LatestActivityPresentation {
    static let maxMarkdownCharacters = 4_000

    static func boundedMarkdown(_ source: String) -> String {
        guard source.count > maxMarkdownCharacters else { return source }
        return String(source.prefix(maxMarkdownCharacters)) + "…"
    }
}

/// The Global overview's LATEST ACTIVITY strip is a cross-session activity
/// feed. A session may contribute multiple rows when several of its steps are
/// newer than the latest step from other sessions.
enum GlobalSessionActivityPresentation {
    static let defaultLimit = 10

    static func newestSteps(_ steps: [SessionActivityStep]) -> [SessionActivityStep] {
        guard steps.count > defaultLimit else { return steps }
        return Array(
            steps.sorted {
                $0.timestamp != $1.timestamp ? $0.timestamp > $1.timestamp : $0.id > $1.id
            }.prefix(defaultLimit))
    }

    static func latestActivity(
        _ sessions: [SessionSummary],
        stepsBySessionID: [String: [SessionActivityStep]],
        limit: Int = defaultLimit
    ) -> [LatestActivityItem] {
        guard limit > 0 else { return [] }
        var items: [LatestActivityItem] = []
        for session in sessions {
            for step in stepsBySessionID[session.id] ?? [] {
                if items.count == limit, let last = items.last,
                    step.timestamp < last.timestamp
                {
                    continue
                }
                let item = LatestActivityItem(
                    id: "\(session.id)|\(step.id)",
                    sessionID: session.id,
                    sessionTitle: session.title,
                    state: session.state,
                    activityName: step.name,
                    timestamp: step.timestamp,
                    profileID: session.profileID
                )
                let index = items.firstIndex { precedes(item, $0) } ?? items.endIndex
                if index < limit {
                    items.insert(item, at: index)
                    if items.count > limit { items.removeLast() }
                }
            }
        }
        return items
    }

    private static func precedes(_ lhs: LatestActivityItem, _ rhs: LatestActivityItem) -> Bool {
        if lhs.timestamp != rhs.timestamp { return lhs.timestamp > rhs.timestamp }
        return lhs.id > rhs.id
    }
}

// Keep the original internal name available to existing projections and tests
// while the global feed uses the more explicit type name above.
typealias SessionActivityPresentation = GlobalSessionActivityPresentation

struct AgentSummary: Identifiable, Codable, Equatable {
    let id: String
    let name: String
    let state: String
    let sessionID: String?
}

struct ProcessSummary: Identifiable, Codable, Equatable {
    let id: String
    let name: String
    let state: String
    let detail: String?
    /// The last line it printed (`process.list` output tail), so a long job shows what it is doing.
    var latestOutput: String? = nil
}

struct ProjectSummary: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let name: String
    let repoCount: Int
    let sessionCount: Int
    let sessionIDs: Set<String>
    let preview: String?
    let isActive: Bool
    var previewSessions: [SessionSummary]? = nil

    /// The gateway can expose internal/session buckets alongside real
    /// repo-backed projects. Those buckets must not claim ownership of a
    /// conversation in navigation or session metadata.
    var isRenderableProject: Bool {
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedName.isEmpty,
            normalizedName != "__no_project__",
            normalizedName != "tmp"
        else { return false }

        // Hermes gives every real project a generated `p_<hex>` id, so only a
        // generated-looking *name* (a bucket that defaulted to its id) is internal.
        return normalizedName.range(of: "^p_[0-9a-f]{8,}$", options: .regularExpression) == nil
    }
}

struct ControlSearchResult: Identifiable, Equatable {
    let id: String
    let reference: ControlReference
    let title: String
    let detail: String
    let sourceLabel: String
}

struct SessionTaskBoardKey: Hashable {
    let taskID: String
    let sessionIDs: Set<String>
}

struct SessionTaskBoardCacheEntry {
    let board: String?
    let expiresAt: Date
}

struct KanbanTaskSummary: Identifiable, Equatable {
    let id: String
    let boardSlug: String?
    let title: String
    var status: String
    let detail: String?
    let priority: String?
    var assignee: String?
    let sessionID: String?
    let startedAt: Date?
    let completedAt: Date?
    let currentStepKey: String?
    let latestEventKind: String?
    let latestEventNote: String?
    let latestEventAt: Date?
    let modelOverride: String?
    let providerOverride: String?
    let skills: [String]
    let workflowTemplateID: String?
    /// The directory the task ran in, usually a git worktree of the project.
    let workspacePath: String?
    /// The Hermes project (`p_<hex>`) the task belongs to, when it has one.
    let projectID: String?
    let tenant: String?
    let createdAt: Date?
    /// Tasks this one depends on, from the board's `link_counts.parents`.
    let parentCount: Int
    let knownParentCount: Int?
    var taskIdentity: KanbanTaskIdentity { KanbanTaskIdentity(boardSlug: boardSlug, taskID: id) }

    init(
        id: String, boardSlug: String? = nil, title: String, status: String, detail: String?, priority: String?,
        assignee: String?, sessionID: String? = nil, startedAt: Date? = nil, completedAt: Date? = nil,
        currentStepKey: String? = nil, latestEventKind: String? = nil, latestEventNote: String? = nil,
        latestEventAt: Date? = nil, modelOverride: String? = nil, providerOverride: String? = nil,
        skills: [String] = [], workflowTemplateID: String? = nil, workspacePath: String? = nil,
        projectID: String? = nil, createdAt: Date? = nil, parentCount: Int? = nil, tenant: String? = nil
    ) {
        self.projectID = projectID
        self.tenant = tenant
        self.createdAt = createdAt
        self.knownParentCount = parentCount
        self.parentCount = parentCount ?? 0
        self.id = id
        self.boardSlug = boardSlug
        self.title = title
        self.status = status
        self.detail = detail
        self.priority = priority
        self.assignee = assignee
        self.sessionID = sessionID
        self.startedAt = startedAt
        self.completedAt = completedAt
        self.currentStepKey = currentStepKey
        self.latestEventKind = latestEventKind
        self.latestEventNote = latestEventNote
        self.latestEventAt = latestEventAt
        self.modelOverride = modelOverride
        self.providerOverride = providerOverride
        self.skills = skills
        self.workflowTemplateID = workflowTemplateID
        self.workspacePath = workspacePath
    }

    func forCombinedBoard(id: String) -> Self {
        Self(
            id: id, boardSlug: boardSlug, title: title, status: status, detail: detail, priority: priority,
            assignee: assignee, startedAt: startedAt, currentStepKey: currentStepKey,
            latestEventAt: latestEventAt, createdAt: createdAt, parentCount: knownParentCount, tenant: tenant)
    }

}

struct KanbanRunSummary: Identifiable, Equatable {
    let id: String
    let boardSlug: String?
    let status: String
    let outcome: String?
    let profile: String?
    let summary: String?
    let elapsed: String?
    let stepKey: String?
    let error: String?
    let startedAt: Date?
    let endedAt: Date?

    init(
        id: String, boardSlug: String? = nil, status: String, outcome: String?, profile: String?, summary: String?,
        elapsed: String?, stepKey: String? = nil, error: String? = nil, startedAt: Date? = nil, endedAt: Date? = nil
    ) {
        self.id = id
        self.boardSlug = boardSlug
        self.status = status
        self.outcome = outcome
        self.profile = profile
        self.summary = summary
        self.elapsed = elapsed
        self.stepKey = stepKey
        self.error = error
        self.startedAt = startedAt
        self.endedAt = endedAt
    }
}

struct KanbanCommentSummary: Identifiable, Equatable {
    let id: String
    let author: String
    let body: String
    let createdAt: Date?
}

/// One `task_events` row. `note` is the human-readable part of the payload,
/// when Hermes supplied one; the raw kind is always kept for traceability.
struct KanbanEventSummary: Identifiable, Equatable {
    let id: String
    let kind: String
    let note: String?
    let runID: String?
    let createdAt: Date?
    /// `payload.assignee` on created/assigned events.
    var assignee: String? = nil
    var previousStatus: String? = nil
    var status: String? = nil
    var requestedStatus: String? = nil
    var blockKind: String? = nil
}

struct KanbanLinkedTaskDetail: Equatable {
    let title: String
    let status: String
    var result: String?
}

struct KanbanCardDiagnostic: Identifiable, Equatable {
    let id: String
    let severity: String
    let title: String
    let detail: String
    let runID: String?
    let suggestsComment: Bool
}

struct KanbanTaskDetail: Identifiable, Equatable {
    let id: String
    var boardSlug: String?
    let title: String
    let body: String?
    let status: String
    let priority: String?
    let assignee: String?
    var runs: [KanbanRunSummary]
    let modelOverride: String?
    let providerOverride: String?
    let tenant: String?
    // Fields below come from `kanban show --json`; older Hermes versions and
    // the summary fallback leave them empty.
    var latestSummary: String?
    var handoff: KanbanHandoff?
    var result: String?
    var lastFailureError: String?
    var skills: [String] = []
    var workflowTemplateID: String?
    var currentStepKey: String?
    var workspaceKind: String?
    var workspacePath: String?
    var branchName: String?
    var sessionID: String?
    var createdBy: String?
    var createdAt: Date?
    var startedAt: Date?
    var completedAt: Date?
    var parents: [String] = []
    var children: [String] = []
    var comments: [KanbanCommentSummary] = []
    var events: [KanbanEventSummary] = []
    var linkedTasks: [String: KanbanLinkedTaskDetail] = [:]
    var diagnostics: [KanbanCardDiagnostic] = []
    var attachments: [KanbanAttachmentSummary]?
    var currentRunStartedAt: Date?
    var lastHeartbeatAt: Date?
    var consecutiveFailures: Int?
    var maxRetries: Int?
    var hasActivityHistory: Bool { hasEvents && hasComments && hasRuns }
    var hasEvents = false
    var hasComments = false
    var hasRuns = false
    var supportsDashboardComments = false

    init(
        id: String, boardSlug: String? = nil, title: String, body: String?, status: String, priority: String?,
        assignee: String?, runs: [KanbanRunSummary], modelOverride: String? = nil, providerOverride: String? = nil,
        tenant: String? = nil
    ) {
        self.id = id
        self.boardSlug = boardSlug
        self.title = title
        self.body = body
        self.status = status
        self.priority = priority
        self.assignee = assignee
        self.runs = runs
        self.tenant = tenant
        self.modelOverride = modelOverride
        self.providerOverride = providerOverride
    }
}

extension KanbanTaskDetail {
    var needsHumanInput: Bool {
        let lane = KanbanBoardPresentation.lane(for: status)
        guard lane == .blocked || lane == .triage else { return false }
        return events.last { ["blocked", "block_loop_detected", "gave_up"].contains($0.kind) }?.blockKind
            == "needs_input"
    }

    /// Why a card stopped or was sent back, from Hermes' Kanban projection.
    struct BlockExplanation: Equatable {
        var kind: String?
        var reason: String?
        var lastError: String?
    }

    var blockExplanation: BlockExplanation? {
        let lane = KanbanBoardPresentation.lane(for: status)
        if lane == .todo {
            // A later queue or manual status change supersedes an old dependency event.
            guard
                let event = events.last(where: {
                    ["status", "unblocked", "ready", "promoted_manual", "dependency_wait", "claim_rejected"]
                        .contains($0.kind)
                })
            else { return nil }
            switch (event.kind, event.note) {
            case ("status", "ancestor_reopened"):
                return BlockExplanation(reason: "A prerequisite was reopened, so Hermes moved this task to Todo.")
            case ("claim_rejected", "parents_not_done"), ("dependency_wait", "parent_not_done"):
                return BlockExplanation(reason: "Hermes moved this task to Todo because a prerequisite was not done.")
            case ("dependency_wait", "parent_reopened"):
                return BlockExplanation(reason: "A prerequisite was reopened, so Hermes moved this task to Todo.")
            case ("dependency_wait", _):
                return BlockExplanation(reason: event.note ?? "Hermes recorded a wait on a prerequisite.")
            default:
                return nil
            }
        }
        guard lane == .blocked || lane == .triage else { return nil }
        let event = events.last { ["blocked", "gave_up", "block_loop_detected"].contains($0.kind) }
        let explanation = BlockExplanation(
            kind: event?.kind,
            reason: event?.note,
            lastError: lastFailureError.flatMap { $0 == event?.note ? nil : $0 }
        )
        return explanation == BlockExplanation() ? nil : explanation
    }
}

struct KanbanTaskIdentity: Hashable, Equatable {
    let boardSlug: String?
    let taskID: String
}

struct KanbanTaskContent: Equatable {
    var title: String
    var body: String
    var priority: Int
}

/// A cached task inspection. `detail` starts as the card summary and is
/// replaced by `kanban show`; it stays visible while a refresh is in flight.
struct KanbanTaskInspection: Equatable {
    var detail: KanbanTaskDetail
    var attachments: [KanbanAttachmentSummary] = []
    /// False when the attachment listing failed, as opposed to an empty list.
    var attachmentsAvailable = true
    var isLoading = false
    var error: String?
    var loadedAt: Date?
}

enum KanbanInspectorTab: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case activity = "Activity"
    case details = "Details"

    var id: String { rawValue }
}

struct KanbanStatsSummary: Equatable {
    let counts: [String: Int]
}

struct KanbanBoardSummary: Identifiable, Equatable {
    static func names(_ boards: [KanbanBoardSummary]) -> [String: String] {
        Dictionary(boards.map { ($0.slug, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    let slug: String
    let name: String
    let description: String?
    let isCurrent: Bool
    let archived: Bool
    let total: Int
    let counts: [String: Int]

    var id: String { slug }
}

/// A read-only projection of Hermes' Kanban list flags. Hermes remains the
/// canonical owner of filtering and ordering; the Dock only forwards options.
struct KanbanListFilter: Equatable, Sendable {
    var status: String?
    var assignee: String?
    var mine = false
    var sessionID: String?
    var includeArchived = false
    var sort: String?
}

/// Human-readable ordering choices exposed by the Kanban toolbar.
enum KanbanSortOption: String, CaseIterable, Identifiable {
    case updated
    case createdDesc = "created-desc"
    case priorityDesc = "priority-desc"
    case title

    var id: String { rawValue }
    var label: String {
        switch self {
        case .updated: "Updated"
        case .createdDesc: "Created"
        case .priorityDesc: "Priority"
        case .title: "Title"
        }
    }
}

struct KanbanFilterPresentation: Equatable {
    let status: String
    let assignee: String
    let mineOnly: Bool
    let sort: KanbanSortOption

    var isActive: Bool {
        status != "All" || assignee != "All" || mineOnly || sort != .updated
    }
}

/// Empty lanes start collapsed and lanes with work start expanded. Either can
/// be toggled locally; an empty lane that receives work expands unless the
/// person collapsed that lane while it had work.
struct KanbanLaneExpansionState: Equatable {
    var expandedEmptyLanes: Set<KanbanLane> = []
    var collapsedLanes: Set<KanbanLane> = []

    func isExpanded(_ lane: KanbanLane, hasTasks: Bool) -> Bool {
        hasTasks ? !collapsedLanes.contains(lane) : expandedEmptyLanes.contains(lane)
    }

    mutating func expand(_ lane: KanbanLane, hasTasks: Bool) {
        if hasTasks {
            collapsedLanes.remove(lane)
        } else {
            expandedEmptyLanes.insert(lane)
        }
    }

    mutating func collapse(_ lane: KanbanLane, hasTasks: Bool) {
        if hasTasks {
            collapsedLanes.insert(lane)
        } else {
            expandedEmptyLanes.remove(lane)
        }
    }
}

/// Identifies the authoritative scope of an in-flight session Kanban query.
/// Multiple workspace surfaces can observe the same session; identical reads
/// must share one request rather than canceling one another.
/// Stable archive order with lookups for session aliases and tool-observed cards.
struct SessionKanbanInventory: Sendable {
    private let tasks: [KanbanTaskSummary]
    private let bySession: [String: [Int]]
    private let byID: [String: [Int]]

    init(_ tasks: [KanbanTaskSummary]) {
        self.tasks = tasks
        var bySession: [String: [Int]] = [:]
        var byID: [String: [Int]] = [:]
        for (index, task) in tasks.enumerated() {
            if let session = task.sessionID { bySession[session, default: []].append(index) }
            byID[task.id, default: []].append(index)
        }
        self.bySession = bySession
        self.byID = byID
    }

    func contains(_ id: String) -> Bool { byID[id] != nil }

    func matching(aliases: Set<String>, observedIDs: [String]) -> [KanbanTaskSummary] {
        var indices = Set(aliases.flatMap { bySession[$0] ?? [] })
        for id in observedIDs {
            for index in byID[id] ?? [] where tasks[index].sessionID == nil { indices.insert(index) }
        }
        return indices.sorted().map { tasks[$0] }
    }
}

struct SessionKanbanProjectionRequest: Hashable {
    let sessionID: String?
    let boardSlug: String?
}

struct HermesReadOnlyStatus: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    let isAvailable: Bool
}

struct SessionUsageSummary: Equatable {
    let calls: Int
    let inputTokens: Int
    let outputTokens: Int
    let totalTokens: Int
    let contextUsed: Int?
    let contextMax: Int?
    let contextPercent: Double?
    let model: String?
    var reasoningTokens = 0
    /// Omitted by Hermes when there are no cache reads or timings; never shown as zero.
    var cacheHitPercent: Int? = nil
    var compactions = 0
    var averageLatencySeconds: Double? = nil
    var tokensPerSecond: Double? = nil
}

/// Hermes' `/api/analytics/usage` report. `totals` and `daily` carry the
/// main conversation loop only; auxiliary work (review, compression, titles,
/// vision…) lives in `tasks` and is folded into each model's figures.
struct TokenUsageReport: Equatable, Sendable {
    struct Day: Identifiable, Equatable, Sendable {
        let day: Date
        let inputTokens: Int
        let outputTokens: Int
        let cacheReadTokens: Int
        let reasoningTokens: Int
        let estimatedCost: Double
        let sessions: Int
        let apiCalls: Int
        var id: Date { day }
    }

    struct Task: Identifiable, Equatable, Sendable {
        let task: String
        let inputTokens: Int
        let outputTokens: Int
        let estimatedCost: Double
        let apiCalls: Int
        var id: String { task }
        var totalTokens: Int { inputTokens + outputTokens }
    }

    struct Model: Identifiable, Equatable, Sendable {
        let model: String
        let inputTokens: Int
        let outputTokens: Int
        let estimatedCost: Double
        let sessions: Int
        let apiCalls: Int
        let tasks: [Task]
        /// Raw analytics join key, independent of the display fallback above.
        var providerLookupKey: String = ""
        /// Hermes billing providers that served this model, busiest first.
        var providers: [String] = []
        var id: String { model }
        var totalTokens: Int { inputTokens + outputTokens }
    }

    struct Share: Identifiable, Equatable, Sendable {
        let name: String
        let count: Int
        let percentage: Double
        var id: String { name }
    }

    struct Provider: Identifiable, Equatable, Sendable {
        let provider: String
        let inputTokens: Int
        let outputTokens: Int
        let estimatedCost: Double
        var id: String { provider }
        var totalTokens: Int { inputTokens + outputTokens }
    }

    let days: Int
    let inputTokens: Int
    let outputTokens: Int
    let cacheReadTokens: Int
    let reasoningTokens: Int
    let estimatedCost: Double
    let actualCost: Double
    let sessions: Int
    let apiCalls: Int
    let daily: [Day]
    var models: [Model]
    let tasks: [Task]
    let tools: [Share]
    let skills: [Share]
    let skillLoads: Int
    let distinctSkills: Int
    /// Nil until same-period model/provider accounting has loaded successfully.
    var costRankedProviders: [Provider]? = nil

    var auxInputTokens: Int { tasks.reduce(0) { $0 + $1.inputTokens } }
    var auxOutputTokens: Int { tasks.reduce(0) { $0 + $1.outputTokens } }
    var auxCost: Double { tasks.reduce(0) { $0 + $1.estimatedCost } }
    /// Main loop plus auxiliary work, matching the per-model table.
    var totalInputTokens: Int { inputTokens + auxInputTokens }
    var totalOutputTokens: Int { outputTokens + auxOutputTokens }
    var totalTokens: Int { totalInputTokens + totalOutputTokens }
    /// Cache reads are reported separately from input; reasoning is already in output.
    var processedTokens: Int { totalTokens + cacheReadTokens }
    var totalCost: Double { estimatedCost + auxCost }
    var costRankedModels: [Model] {
        models.sorted {
            if $0.estimatedCost != $1.estimatedCost { return $0.estimatedCost > $1.estimatedCost }
            if $0.totalTokens != $1.totalTokens { return $0.totalTokens > $1.totalTokens }
            return $0.model < $1.model
        }
    }
    /// Share of prompt tokens served from the provider cache.
    var cacheHitRate: Double? {
        let prompt = inputTokens + cacheReadTokens
        return prompt > 0 ? Double(cacheReadTokens) / Double(prompt) : nil
    }
}

struct ProviderQuotaWindow: Identifiable, Equatable {
    let id: String
    let label: String
    let remainingPercent: Double?
    let remainingDisplay: String?
    let limitDisplay: String?
    let resetsAt: Date?
    let resetsDisplay: String?
    /// USD balance behind `remainingDisplay` for pay-as-you-go providers.
    var amount: Double? = nil

    var threshold: ProviderQuotaThreshold {
        guard let remainingPercent else { return .unknown }
        return Self.threshold(forRemaining: remainingPercent)
    }

    static func threshold(forRemaining remainingPercent: Double) -> ProviderQuotaThreshold {
        if remainingPercent <= 10 { return .critical }
        if remainingPercent <= 20 { return .warning }
        return .healthy
    }
}

struct ProviderQuotaSnapshot: Equatable {
    let provider: String
    let displayName: String
    let model: String?
    let updatedAt: Date
    let windows: [ProviderQuotaWindow]
    let safeDetail: String?
    /// Set when this account is an entry in Hermes' credential pool, which
    /// makes it removable through `hermes auth remove`.
    var hermesCredential: HermesPooledCredential? = nil
    var usesExternalCredentials = false

    func hasSameContent(as other: Self) -> Bool {
        provider == other.provider && displayName == other.displayName && model == other.model
            && windows == other.windows && safeDetail == other.safeDetail && hermesCredential == other.hermesCredential
            && usesExternalCredentials == other.usesExternalCredentials
    }
}

/// One entry of Hermes' credential pool (`hermes auth list <provider>`).
struct HermesPooledCredential: Equatable {
    /// Hermes provider id, such as `openai-codex`.
    let provider: String
    /// Stable pool entry id; `hermes auth remove` accepts it as the target.
    let id: String
    let label: String
    /// 1-based position as `hermes auth list` numbers it.
    let position: Int
    /// Profile whose pool owns the entry on a remote backend; nil on this Mac.
    var profile: String? = nil
}

enum ProviderQuotaThreshold: Equatable {
    case healthy, warning, critical, unknown
}

struct SessionContextCategory: Identifiable, Equatable {
    let id: String
    let label: String
    let tokens: Int
    let percent: Double?
}

struct SessionContextSummary: Equatable {
    let categories: [SessionContextCategory]
    let contextUsed: Int
    let contextMax: Int
    let contextPercent: Double?
    let estimatedTotal: Int
    let model: String?
    var compressionThresholdTokens: Int? = nil
    var compressionEnabled: Bool? = nil
    var contextEstimated: Bool = false
    /// Nil when Hermes sent no manifest (no live agent or an older runtime); [] means none were found.
    var files: [SessionContextFile]? = nil

    /// Tokens in the measured prompt that the category estimate does not account for.
    var unlistedTokens: Int { max(0, contextUsed - categories.reduce(0) { $0 + $1.tokens }) }
}

/// The `compression` settings that decide when Hermes compacts. Hermes keeps the live
/// trigger to itself, so Herm derives it from the same settings and labels it an estimate.
struct HermesCompactionPolicy: Equatable {
    let enabled: Bool
    let threshold: Double
    let tokenCap: Int?
    let modelThresholds: [String: Double]
    let usesBuiltInEngine: Bool

    /// Nil when `config.get` returned no configuration.
    init?(config: [String: Any]?) {
        guard let config else { return nil }
        let compression = config["compression"] as? [String: Any] ?? [:]
        func number(_ value: Any?) -> Double? {
            (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init)
        }
        switch compression["enabled"] {
        case let flag as Bool: enabled = flag
        case let text as String: enabled = ["true", "1", "yes", "on"].contains(text.lowercased())
        default: enabled = true
        }
        threshold = number(compression["threshold"]) ?? 0.5
        tokenCap = number(compression["threshold_tokens"]).flatMap { $0 >= 1 && $0 < 1e12 ? Int($0) : nil }
        modelThresholds = (compression["model_thresholds"] as? [String: Any] ?? [:]).compactMapValues(number)
        let engine = (config["context"] as? [String: Any])?["engine"] as? String ?? ""
        usesBuiltInEngine = ["", "compressor", "default"].contains(engine)
    }

    // ponytail: mirrors Hermes' ContextCompressor._derive_trigger without the output reservation or the
    // summary model's own limit; delete once `session.context_breakdown` reports `compression_threshold_tokens`.
    func triggerTokens(model: String, provider: String, window: Int) -> Int? {
        guard enabled, usesBuiltInEngine, window > 0 else { return nil }
        let provider = provider.lowercased()
        let override = modelThresholds.compactMap { key, value -> (rank: (Int, Int), value: Double)? in
            let parts = key.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            if parts.count == 1 { return model.contains(key) ? ((key.count, 0), value) : nil }
            guard parts[0].trimmingCharacters(in: .whitespaces).lowercased() == provider, model.contains(parts[1])
            else { return nil }
            return ((parts[1].count, 1), value)
        }.max { $0.rank < $1.rank }?.value
        // Hermes replaces the general ratio on these routes with values it does not publish.
        let hasHiddenRatio = provider == "openai-codex" || model.lowercased().contains("trinity-large-thinking")
        guard var ratio = override ?? (hasHiddenRatio ? nil : threshold), ratio > 0, ratio.isFinite else { return nil }
        if window < 512_000 { ratio = max(ratio, 0.75) }
        let share = Int(Double(window) * min(ratio, 1))
        let ceiling = Int(Double(window) * 0.85)
        var trigger = max(share, 64_000)
        if trigger > share, trigger > ceiling { trigger = max(share, ceiling) }
        if trigger >= window { trigger = ceiling }
        return min(trigger, tokenCap ?? trigger)
    }
}

/// Observed only by the context ring, so a compaction does not redraw every `DockModel` reader.
@MainActor
final class SessionCompactionState: ObservableObject {
    @Published var policy: (sessionID: String, policy: HermesCompactionPolicy)?
    @Published var last: SessionCompactionRecord?
}

/// A compaction this window saw happen. Shown only once a smaller reading confirms it.
struct SessionCompactionRecord: Equatable {
    let sessionID: String
    let isManual: Bool
    var beforeTokens: Int?
    var completedAt: Date?
    var afterTokens: Int?

    var confirmedReduction: (before: Int, after: Int)? {
        guard completedAt != nil, let beforeTokens, let afterTokens, afterTokens < beforeTokens else { return nil }
        return (beforeTokens, afterTokens)
    }

    /// Hermes' own figure from a progress line such as "Preflight compression: ~120,000 tokens >= …".
    static func reportedTokens(in text: String) -> Int? {
        guard let match = text.firstMatch(of: /~([0-9][0-9,]*) tokens/) else { return nil }
        return Int(match.1.filter { $0 != "," })
    }
}

/// One instruction file Hermes considered for the system prompt (`context_files`).
struct SessionContextFile: Equatable, Identifiable {
    let label: String
    let path: String
    let estimatedTokens: Int
    let status: String
    let loaded: Bool
    var id: String { path + ":" + label }

    /// Hermes' own wording for a file that did not load plainly; nil for an ordinary load.
    var note: String? {
        switch status {
        case "loaded": nil
        case "truncated": "Truncated: over the context-file size limit"
        case "flagged": "Loaded, but matched a prompt-injection pattern. Review the file."
        case "shadowed": "Not loaded: a higher-priority context file wins"
        case "blocked": "Not loaded: blocked by the prompt-injection scan"
        case "empty": "Not loaded: empty file"
        case "unreadable": "Not loaded: could not be read"
        case "suppressed": "Not loaded: the working directory fell back to the Hermes install"
        default: loaded ? nil : "Not loaded"
        }
    }

    var needsAttention: Bool { ["truncated", "flagged", "blocked", "unreadable"].contains(status) }
}

enum SessionTextActionStatus: String, Equatable {
    case queued
    case redirected
    case rejected
}

struct SessionTextActionResult: Equatable {
    let status: SessionTextActionStatus
    let text: String

    var wasAccepted: Bool { status != .rejected }
}

struct ProjectionRefreshState: Equatable {
    var lastSuccess: Date?
    var error: String?
    var isStale: Bool
    var isRefreshing: Bool
}

enum KanbanTaskAction: String, CaseIterable {
    case complete
    case block
    case unblock
    case archive
    case delete

    static func deleteWarning(for title: String) -> String {
        "This permanently deletes “\(title)”, its Kanban history, and its dependency links. This can’t be undone."
    }
}

enum KanbanMutationKind: String, CaseIterable, Identifiable {
    case comment
    case schedule
    case assign
    case reassign
    case promote
    case reclaim

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var capabilityID: String {
        HermesFeatureIDs.lookup("kanban.\(rawValue)")?.rawValue ?? rawValue
    }
}

struct KanbanSurfaceIdentity: Hashable {
    let model: ObjectIdentifier
    let combined: Bool
}

struct KanbanConfirmationScope: Equatable {
    let model: ObjectIdentifier
    let binding: UInt64
    let profile: String?
    let surface: ControlTab
    let board: String?
    var combined: Bool = false
}

struct KanbanMutationRequest: Identifiable {
    let task: KanbanTaskSummary
    let kind: KanbanMutationKind
    let value: String
    let reclaimFirst: Bool
    var scope: KanbanConfirmationScope? = nil
    var id: String { "\(kind.rawValue):\(task.id)" }
}

struct KanbanChangeRequest: Identifiable {
    let task: KanbanTaskSummary
    let action: KanbanTaskAction
    var scope: KanbanConfirmationScope? = nil
    var id: String { "\(action.rawValue):\(task.id)" }
}

struct TodaySnapshot: Equatable {
    var currentFocus: ControlReference?
    var attention: [AttentionItem]
    var dueReminders: [ReminderSummary]
    var activeSessions: [SessionSummary]
    var activeAgents: [AgentSummary]
    var scheduledJobs: [CronSummary]
    var developmentContext: RepositorySnapshot?
}

struct CronOwner: Codable, Equatable { let profileID: String? }

struct CronSummary: Identifiable, Codable, Equatable {
    var owner: CronOwner? = nil
    let id: String
    let name: String
    let schedule: String
    let enabled: Bool
    let nextRun: String?
    let sessionID: String?
    let delivery: String?
    let prompt: String?
    let report: String?
    let editableFields: Set<CronEditField>
    let lastRunAt: String?
    let lastStatus: String?
    let lastError: String?
    let details: CronJobDetails

    init(
        id: String, name: String, schedule: String, enabled: Bool, nextRun: String?, sessionID: String? = nil,
        delivery: String? = nil, prompt: String? = nil, report: String? = nil, editableFields: Set<CronEditField> = [],
        lastRunAt: String? = nil, lastStatus: String? = nil, lastError: String? = nil,
        details: CronJobDetails = CronJobDetails()
    ) {
        self.id = id
        self.name = name
        self.schedule = schedule
        self.enabled = enabled
        self.nextRun = nextRun
        self.sessionID = sessionID
        self.delivery = delivery
        self.prompt = prompt
        self.report = report
        self.editableFields = editableFields
        self.lastRunAt = lastRunAt
        self.lastStatus = lastStatus
        self.lastError = lastError
        self.details = details
    }
}

/// Secondary job configuration Hermes reports in `cron.manage list`; display-only.
struct CronJobDetails: Codable, Equatable {
    var model: String?
    var provider: String?
    var skills: [String] = []
    var toolsets: [String] = []
    var script: String?
    var workdir: String?
    var repeats: String?
    var deliveryError: String?
    var pausedReason: String?
    var noAgent: Bool?

    init(
        model: String? = nil, provider: String? = nil, skills: [String] = [], toolsets: [String] = [],
        script: String? = nil, workdir: String? = nil, repeats: String? = nil, deliveryError: String? = nil,
        pausedReason: String? = nil, noAgent: Bool? = nil
    ) {
        self.model = model
        self.provider = provider
        self.skills = skills
        self.toolsets = toolsets
        self.script = script
        self.workdir = workdir
        self.repeats = repeats
        self.deliveryError = deliveryError
        self.pausedReason = pausedReason
        self.noAgent = noAgent
    }

    init(row: [String: Any]) {
        func text(_ key: String) -> String? {
            (row[key] as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        }
        self.init(
            model: text("model"),
            provider: text("provider"),
            skills: row["skills"] as? [String] ?? [],
            toolsets: row["enabled_toolsets"] as? [String] ?? [],
            script: text("script"),
            workdir: text("workdir"),
            repeats: text("repeat"),
            deliveryError: text("last_delivery_error") ?? text("last_fire_error"),
            pausedReason: text("paused_reason"),
            noAgent: row["no_agent"] as? Bool
        )
    }
}

enum CronEditField: String, CaseIterable, Hashable, Identifiable, Codable {
    case name
    case schedule
    case prompt
    case deliver
    case workdir
    case model
    case provider

    var id: String { rawValue }
    var flag: String {
        switch self {
        case .name: "--name"
        case .schedule: "--schedule"
        case .prompt: "--prompt"
        case .deliver: "--deliver"
        case .workdir: "--workdir"
        case .model: "--model"
        case .provider: "--provider"
        }
    }
    var title: String { rawValue.uppercased() }
}

struct CronConfigurationDraft: Equatable {
    var delivery = "local"
    var workdir = ""
    var model = ""
    var provider = ""
    /// The job's own toolsets; nil leaves the job on the gateway's cron default.
    var toolsets: [String]?

    var parameters: [String: Any] {
        var result: [String: Any] = ["deliver": delivery.trimmingCharacters(in: .whitespacesAndNewlines)]
        if let toolsets { result["enabled_toolsets"] = toolsets }
        for (key, value) in [("workdir", workdir), ("model", model), ("provider", provider)] {
            let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { result[key] = clean }
        }
        return result
    }

    /// Hermes accepts several comma-separated delivery targets; none selected falls back to `local`.
    var deliveryTargets: [String] {
        let targets = delivery.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return targets.isEmpty ? ["local"] : targets.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// Checking adds a target; unchecking removes it but always leaves at least one, as Hermes desktop does.
    mutating func setDelivery(_ target: String, enabled: Bool) {
        let current = deliveryTargets
        if enabled {
            if !current.contains(target) { delivery = (current + [target]).joined(separator: ",") }
        } else if current.contains(target), current.count > 1 {
            delivery = current.filter { $0 != target }.joined(separator: ",")
        }
    }
}

/// The frequency presets in Hermes desktop's New cron dialog.
enum CronSchedulePreset: String, CaseIterable, Identifiable {
    case daily, weekdays, weekly, monthly, hourly, everyFifteenMinutes, custom

    var id: String { rawValue }

    var expression: String? {
        switch self {
        case .daily: "0 9 * * *"
        case .weekdays: "0 9 * * 1-5"
        case .weekly: "0 9 * * 1"
        case .monthly: "0 9 1 * *"
        case .hourly: "0 * * * *"
        case .everyFifteenMinutes: "*/15 * * * *"
        case .custom: nil
        }
    }

    var title: String {
        switch self {
        case .daily: "Daily"
        case .weekdays: "Weekdays"
        case .weekly: "Weekly"
        case .monthly: "Monthly"
        case .hourly: "Hourly"
        case .everyFifteenMinutes: "Every 15 minutes"
        case .custom: "Custom"
        }
    }

    var hint: String {
        switch self {
        case .daily: "Every day at 9:00 AM"
        case .weekdays: "Monday through Friday at 9:00 AM"
        case .weekly: "Every Monday at 9:00 AM"
        case .monthly: "The first day of each month at 9:00 AM"
        case .hourly: "At the top of every hour"
        case .everyFifteenMinutes: "Every 15 minutes"
        case .custom: "Cron syntax or natural language"
        }
    }
}

/// A delivery destination from `/api/cron/delivery-targets`: `local` plus each configured gateway platform.
struct CronDeliveryTarget: Equatable, Identifiable {
    let id: String
    let name: String
    let homeTargetSet: Bool

    var title: String { id == "local" ? "This desktop" : homeTargetSet ? name : "\(name) (no home channel)" }
}

/// One slot of a Hermes automation blueprint; the type decides which control the form shows.
struct CronBlueprintField: Equatable, Identifiable {
    enum Kind: String { case `enum`, text, time, weekdays }

    let name: String
    let kind: Kind
    let label: String
    let defaultValue: String?
    let options: [String]
    let help: String

    var id: String { name }
    var isDelivery: Bool { name == "deliver" }
}

/// A ready-made automation from the "Start from" menu; its fields replace the manual prompt/schedule form.
struct CronBlueprint: Equatable, Identifiable {
    let key: String
    let title: String
    let description: String
    let plugin: String?
    let fields: [CronBlueprintField]

    var id: String { key }

    /// Each field's default; an empty or `origin` delivery becomes `local`, as in Hermes desktop.
    var initialValues: [String: String] {
        Dictionary(
            uniqueKeysWithValues: fields.map { field in
                let seeded = field.defaultValue ?? ""
                return (field.name, field.isDelivery && (seeded.isEmpty || seeded == "origin") ? "local" : seeded)
            })
    }
}

/// A provider and its selectable models for a per-job model override.
struct CronModelProvider: Equatable, Identifiable {
    let slug: String
    let name: String
    let models: [String]

    var id: String { slug }
}

struct CronEditDraft: Equatable {
    var name: String
    var schedule: String
    var prompt: String
    var configuration: CronConfigurationDraft

    init(job: CronSummary) {
        name = job.name
        schedule = job.schedule
        prompt = job.prompt ?? ""
        configuration = CronConfigurationDraft(
            delivery: job.delivery ?? "local", workdir: job.details.workdir ?? "", model: job.details.model ?? "",
            provider: job.details.provider ?? "")
    }

    func changes(comparedTo job: CronSummary) -> [CronEditField: String] {
        var result: [CronEditField: String] = [:]
        if name != job.name { result[.name] = name }
        if schedule != job.schedule { result[.schedule] = schedule }
        if prompt != (job.prompt ?? "") { result[.prompt] = prompt }
        if configuration.delivery != (job.delivery ?? "local") { result[.deliver] = configuration.delivery }
        if configuration.workdir != (job.details.workdir ?? "") { result[.workdir] = configuration.workdir }
        if configuration.model != (job.details.model ?? "") { result[.model] = configuration.model }
        if configuration.provider != (job.details.provider ?? "") { result[.provider] = configuration.provider }
        if result[.model] == "" { result[.provider] = "" }
        return result
    }
}

enum CronSchedule {
    /// Local safety gate only; Hermes owns schedule grammar and validation.
    static func isValid(_ schedule: String) -> Bool {
        let trimmed = schedule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return schedule.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }
}

struct CronRunSummary: Identifiable, Hashable {
    let id: String
    let status: String
    let jobID: String?
    let source: String?
    let claimedAt: String?
    let error: String?
    let sessionID: String?
    let outputPreview: String?

    init(
        id: String, status: String, jobID: String?, source: String?, claimedAt: String?, error: String?,
        sessionID: String? = nil, outputPreview: String? = nil
    ) {
        self.id = id
        self.status = status
        self.jobID = jobID
        self.source = source
        self.claimedAt = claimedAt
        self.error = error
        self.sessionID = sessionID
        self.outputPreview = outputPreview
    }
}

struct CronReportDetail: Identifiable, Equatable {
    let id: String
    let jobID: String
    let title: String
    let markdown: String
}

struct CronReportRequest: Identifiable, Equatable {
    var profileID: String? = nil
    let job: CronSummary
    let sessionID: String
    var id: String { sessionID }
}

struct MCPServerSummary: Identifiable, Equatable {
    let id: String
    let name: String
    let transport: String
    let tools: String
    let isEnabled: Bool
}

struct CapabilityState: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    let isAvailable: Bool
    let recovery: String?
    let recoveryCommand: String?
    let source: CapabilitySource
    let access: CapabilityAccess
    let availability: CapabilityAvailability
    let category: CapabilityCategory
    let provenance: CapabilityProvenance
    let probeState: CapabilityProbeState
    let accessClassification: CapabilityAccessClassification
    let isStale: Bool

    init(
        id: String,
        title: String,
        detail: String,
        isAvailable: Bool,
        recovery: String?,
        recoveryCommand: String? = nil,
        source: CapabilitySource = .gateway,
        access: CapabilityAccess = .readOnly,
        availability: CapabilityAvailability? = nil,
        category: CapabilityCategory? = nil,
        provenance: CapabilityProvenance? = nil,
        probeState: CapabilityProbeState? = nil,
        accessClassification: CapabilityAccessClassification? = nil,
        isStale: Bool = false
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.isAvailable = isAvailable
        self.recovery = recovery
        self.recoveryCommand = recoveryCommand
        self.source = source
        self.access = access
        if isAvailable {
            self.availability = .available
        } else if availability == .unavailable {
            self.availability = .unavailable
        } else {
            self.availability = .unsupported
        }
        self.category = category ?? CapabilityCategory(readinessID: id)
        self.provenance = CapabilityProvenance(source: source)
        switch self.availability {
        case .available:
            self.probeState =
                probeState == .missing || probeState == .unsupported ? .unverified : (probeState ?? .unverified)
        case .unavailable:
            self.probeState = .missing
        case .unsupported:
            self.probeState = .unsupported
        }
        self.accessClassification = CapabilityAccessClassification(access: access)
        self.isStale = isStale
    }
}

extension CapabilityCategory {
    init(readinessID: String) {
        let id = readinessID.lowercased()
        if ["security", "gitleaks", "semgrep", "trivy", "snyk", "yara"].contains(where: id.contains) {
            self = .security
        } else if ["review", "ocr", "opencode"].contains(where: id.contains) {
            self = .review
        } else if ["integration", "reminder", "note", "calendar", "messaging", "email", "mcp", "kanban", "cron"]
            .contains(where: id.contains)
        {
            self = .integration
        } else {
            self = .core
        }
    }
}

extension CapabilityProvenance {
    init(source: CapabilitySource) {
        switch source {
        case .gateway: self = .hermesGateway
        case .cli: self = .hermesCLI
        case .local: self = .localTool
        case .external: self = .external
        }
    }
}

extension CapabilityAccessClassification {
    init(access: CapabilityAccess) {
        switch access {
        case .readOnly: self = .safeReadOnly
        case .confirmedMutation: self = .confirmedMutation
        case .externalSetup: self = .externalSetup
        }
    }
}

struct CapabilitySnapshot: Equatable {
    let states: [CapabilityState]
    let generatedAt: Date

    var totalCount: Int { states.count }
    var availableCount: Int { states.filter { $0.availability == .available }.count }
    var verifiedCount: Int { states.filter { $0.probeState == .verified }.count }
    var unverifiedCount: Int { states.filter { $0.probeState == .unverified }.count }
    var missingCount: Int { states.filter { $0.probeState == .missing }.count }
    var unsupportedCount: Int { states.filter { $0.probeState == .unsupported }.count }

    var sortedStates: [CapabilityState] {
        states.sorted {
            let leftCategory = CapabilityCategory.allCases.firstIndex(of: $0.category) ?? .max
            let rightCategory = CapabilityCategory.allCases.firstIndex(of: $1.category) ?? .max
            return (leftCategory, $0.title, $0.id) < (rightCategory, $1.title, $1.id)
        }
    }

    var statesByCategory: [CapabilityCategory: [CapabilityState]] {
        Dictionary(grouping: sortedStates, by: \.category)
    }

    func state(for id: String) -> CapabilityState? {
        states.first { $0.id == id }
    }
}

struct HermesDiagnostic: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    let isAvailable: Bool
}

struct KanbanDiagnosticSummary: Identifiable, Equatable {
    let id: String
    let severity: String
    let title: String
    let detail: String
    let taskID: String?
}

struct KanbanAttachmentSummary: Identifiable, Equatable {
    let id: String
    let name: String
    let kind: String?
    let sizeBytes: Int?
    var uploadedBy: String? = nil
    var createdAt: Date? = nil
    /// Local file Hermes stored the upload at; used for Open / Reveal.
    var storedPath: String? = nil
}

struct PromptBudgetSummary: Equatable {
    let totalTokens: Int
    let tokenLimit: Int?
    let percent: Double?
    let model: String?
}

struct ProjectFactsSummary: Equatable {
    let root: String?
    let manifests: [String]
    let packageManagers: [String]
    let verifyCommands: [String]
    let contextFiles: [String]
}

enum VerificationState: String, Equatable {
    case passed
    case failed
    case unverified
    case unknown
    case notApplicable
}

enum VerificationEvidenceText {
    static let maxLength = 160

    static func bounded(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxLength,
            trimmed.rangeOfCharacter(from: .controlCharacters) == nil
        else { return nil }
        let safe = HermesDiagnosticsService.safeSummary(trimmed)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !safe.isEmpty, safe.count <= maxLength else { return nil }
        return safe
    }
}

struct VerificationEvidenceSummary: Equatable {
    let command: String?
    let canonicalCommand: String?
    let kind: String?
    let scope: String?
    let status: String?
    let exitCode: Int?
    let outputSummary: String?

    // Optional provenance is preserved when the verification adapter provides it.
    // These fields deliberately do not imply that a missing value was observed.
    let adapter: String?
    let capturedAt: Date?
    let repositoryIdentity: String?
    let commitFingerprint: String?
    let targetFingerprint: String?
    let diffFingerprint: String?
    let rulesScopeDetail: String?
    let staleReason: String?
    /// Preserves stale precedence when an untrusted raw reason is rejected.
    /// The rejected value is never retained or rendered.
    let hasInvalidStaleReason: Bool

    init(
        command: String?, canonicalCommand: String?, kind: String?, scope: String?, status: String?, exitCode: Int?,
        outputSummary: String?, adapter: String? = nil, capturedAt: Date? = nil, repositoryIdentity: String? = nil,
        commitFingerprint: String? = nil, targetFingerprint: String? = nil, diffFingerprint: String? = nil,
        rulesScopeDetail: String? = nil, staleReason: String? = nil, hasInvalidStaleReason: Bool = false
    ) {
        self.command = command
        self.canonicalCommand = canonicalCommand
        self.kind = kind
        self.scope = scope
        self.status = status
        self.exitCode = exitCode
        self.outputSummary = outputSummary
        self.adapter = adapter
        self.capturedAt = capturedAt
        self.repositoryIdentity = repositoryIdentity
        self.commitFingerprint = commitFingerprint
        self.targetFingerprint = targetFingerprint
        self.diffFingerprint = diffFingerprint
        self.rulesScopeDetail = rulesScopeDetail
        self.staleReason = VerificationEvidenceText.bounded(staleReason)
        self.hasInvalidStaleReason = hasInvalidStaleReason || (staleReason != nil && self.staleReason == nil)
    }
}

struct VerificationSummary: Equatable {
    let state: VerificationState
    let evidence: VerificationEvidenceSummary?
}

struct HermesInsightsSummary: Equatable, Sendable {
    let days: Int
    let sessions: Int
    let messages: Int
}

struct HermesCheckpointSummary: Identifiable, Equatable, Sendable {
    let hash: String
    let timestamp: String
    let message: String
    var id: String { hash }
}

enum ControlTab: String, CaseIterable, Identifiable {
    case changes = "Source Control"
    case automations = "Automations"
    case projects = "Projects"
    case search = "Search"
    case tasks = "Tasks"
    case kanban = "Kanban"
    case officePreview = "Office Preview"
    case core = "Core"
    case quota = "Quota"
    case usage = "Usage"
    case calendar = "Calendar"
    case integrations = "Integrations"

    /// The fixed navigation strip is deliberately limited to the destinations
    /// used to orient, triage, and act on work. Everything else remains one
    /// click away in a grouped menu instead of competing for horizontal space.
    static let primaryNavigation: [ControlTab] = [.kanban]
    /// Keep the high-frequency global destinations directly visible; supporting
    /// operational views remain available through the scrollable More menu.
    static let globalNavigation: [ControlTab] = [
        .tasks, .kanban, .projects, .integrations, .quota, .usage, .calendar,
    ]
    static let sessionNavigation: [ControlTab] = [.changes]
    static let workspaceNavigation: [ControlTab] = [.projects]
    static let toolsNavigation: [ControlTab] = [.automations, .search, .officePreview, .core]

    static var secondaryNavigation: [ControlTab] {
        sessionNavigation + toolsNavigation
    }

    var id: String { rawValue }
    var tabLabel: String {
        switch self {
        case .changes: "Source Control"
        case .automations: "Automate"
        case .officePreview: "Office"
        case .core: "Settings"
        case .usage: "Activity"
        default: rawValue
        }
    }

    /// Terminology for the fullscreen navigation rail.
    var globalRailLabel: String {
        switch self {
        case .automations: "Automation"
        case .officePreview: "Office"
        case .core: "Settings"
        case .usage: "Activity"
        default: rawValue
        }
    }

    var icon: Ph {
        switch self {
        case .changes: .gitBranch
        case .automations: .clockCounterClockwise
        case .projects: .folder
        case .search: .magnifyingGlass
        case .tasks: .listChecks
        case .kanban: .kanban
        case .officePreview: .buildingOffice
        case .core: .gear
        case .quota: .gauge
        case .usage: .pulse
        case .calendar: .calendarBlank
        case .integrations: .puzzlePiece
        }
    }

    var pageHeaderTitle: String {
        switch self {
        case .changes: "Source Control"
        case .automations: "Automation"
        case .officePreview: "Office"
        case .core: "Settings"
        case .usage: "Activity"
        default: rawValue
        }
    }

    var pageHeaderSubtitle: String {
        switch self {
        case .changes: "Review local changes safely"
        case .automations: "Recurring work, visible at a glance"
        case .projects: "Repositories and connected sessions"
        case .search: "Search across connected Hermes sources"
        case .tasks: "Plan, assign, and review project work"
        case .kanban: "Move work through the board"
        case .officePreview: "Live bot assignments in a simulated 3D office"
        case .core: "Runtime health, permissions, and session tools"
        case .quota: "Provider capacity and reset windows"
        case .usage: "What shipped, what was worked on, and what it cost"
        case .calendar: "Your Mac calendar, reminders, and upcoming agent runs"
        case .integrations: "Messaging, skills, tools and connected services"
        }
    }
}

struct ControlTabBadgeState: Equatable {
    let changeCount: Int

    static func make(changeCount: Int = 0) -> ControlTabBadgeState {
        ControlTabBadgeState(changeCount: max(0, changeCount))
    }

    func count(for tab: ControlTab) -> Int {
        switch tab {
        case .changes: changeCount
        case .automations, .projects, .search, .tasks, .kanban, .officePreview, .core, .quota, .usage, .calendar,
            .integrations:
            0
        }
    }

    func isUrgent(for tab: ControlTab) -> Bool {
        switch tab {
        case .changes: changeCount > 0
        case .automations, .projects, .search, .tasks, .kanban, .officePreview, .core, .quota, .usage, .calendar,
            .integrations:
            false
        }
    }
}
