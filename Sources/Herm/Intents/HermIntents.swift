import AppIntents

/// Stages text in the composer without sending it.
struct AskHermIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Herm"
    static let description = IntentDescription("Opens Herm with your text ready in the composer.")
    static let openAppWhenRun = true

    @Parameter(title: "Text") var text: String?

    @MainActor
    func perform() async throws -> some IntentResult {
        HermDelegate.current?.stageAndShow(text ?? "")
        return .result()
    }
}

struct OpenHermNeedsYouIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Needs You"
    static let description = IntentDescription("Opens the Needs you list in Herm.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        HermDelegate.current?.openNeedsYou()
        return .result()
    }
}

enum HermIntentError: Error, CustomLocalizedStringResourceConvertible {
    case unavailable
    case taskCreationFailed
    case approvalUnavailable
    case projectUnavailable

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .unavailable: "Herm is not ready. Open Herm and check its connection to Hermes."
        case .projectUnavailable: "That project is unavailable in the current Herm workspace."
        case .taskCreationFailed: "Hermes could not create the task. Check Herm for details."
        case .approvalUnavailable:
            "That approval is no longer available or could not be confirmed. Open Herm to review it."
        }
    }
}

struct CreateKanbanTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Create Kanban Task"
    static let description = IntentDescription("Creates a task in a Hermes Kanban board.")

    @Parameter(title: "Title") var taskTitle: String
    @Parameter(title: "Description") var taskDescription: String?
    @Parameter(title: "Board") var board: String?

    @MainActor
    func perform() async throws -> some IntentResult {
        let input = try HermIntentTaskInput(title: taskTitle, body: taskDescription ?? "", board: board)
        guard let delegate = HermDelegate.current else { throw HermIntentError.unavailable }
        try await confirmHermAction("Create this task in Hermes Kanban?")
        guard await delegate.createIntentKanbanTask(title: input.title, body: input.body, board: input.board) else {
            throw HermIntentError.taskCreationFailed
        }
        return .result()
    }
}

enum HermApprovalDecision: String, AppEnum {
    case approve, deny
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Decision")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .approve: "Approve once", .deny: "Deny",
    ]
}

struct AnswerApprovalIntent: AppIntent {
    static let title: LocalizedStringResource = "Answer Approval"
    static let description = IntentDescription("Reviews an approval for a selected Herm session.")

    @Parameter(title: "Session") var session: HermSessionEntity
    @Parameter(title: "Decision") var decision: HermApprovalDecision

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let delegate = HermDelegate.current else { throw HermIntentError.unavailable }
        let (target, record, connection) = try delegate.intentApproval(for: session.id)
        try await confirmHermAction(
            decision == .approve
                ? "Approve this request once? Review its details in Herm before confirming."
                : "Deny this pending request?")
        guard
            await delegate.answerIntentApproval(
                target, record: record, connection: connection, sessionID: session.id, approve: decision == .approve)
        else { throw HermIntentError.approvalUnavailable }
        return .result()
    }
}

struct StartProjectSessionIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Project Session"
    static let description = IntentDescription("Creates a Herm session in a project and stages an optional prompt.")

    @Parameter(title: "Project") var project: HermProjectEntity
    @Parameter(title: "Prompt") var prompt: String?

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<HermSessionEntity> {
        guard let delegate = HermDelegate.current else { throw HermIntentError.unavailable }
        let session = try await delegate.startIntentProjectSession(projectID: project.id, prompt: prompt ?? "")
        return .result(value: session)
    }
}

struct GetHermAgentStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Herm Agent Status"
    static let description = IntentDescription("Reports running agents, sessions and pending approvals in Herm.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        guard let delegate = HermDelegate.current else { throw HermIntentError.unavailable }
        let status = try await delegate.intentAgentStatus()
        return .result(value: status, dialog: IntentDialog(stringLiteral: status))
    }
}

extension AppIntent {
    fileprivate func confirmHermAction(_ dialog: IntentDialog) async throws {
        if #available(macOS 15.0, *) {
            try await requestConfirmation(dialog: dialog)
        } else {
            try await requestConfirmation()
        }
    }
}

struct HermShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskHermIntent(), phrases: ["Ask \(.applicationName)", "Open \(.applicationName)"],
            shortTitle: "Ask Herm", systemImageName: "bubble.left.and.text.bubble.right")
        AppShortcut(
            intent: OpenHermNeedsYouIntent(), phrases: ["Open Needs You in \(.applicationName)"],
            shortTitle: "Open Needs You", systemImageName: "checklist")
        AppShortcut(
            intent: CreateKanbanTaskIntent(), phrases: ["Create a task in \(.applicationName)"],
            shortTitle: "Create Task", systemImageName: "plus.rectangle.on.rectangle")
        AppShortcut(
            intent: AnswerApprovalIntent(), phrases: ["Answer an approval in \(.applicationName)"],
            shortTitle: "Answer Approval", systemImageName: "checkmark.shield")
        AppShortcut(
            intent: StartProjectSessionIntent(), phrases: ["Start a project session in \(.applicationName)"],
            shortTitle: "Start Session", systemImageName: "folder.badge.plus")
        AppShortcut(
            intent: GetHermAgentStatusIntent(), phrases: ["Get agent status in \(.applicationName)"],
            shortTitle: "Agent Status", systemImageName: "waveform.path")
    }
}
