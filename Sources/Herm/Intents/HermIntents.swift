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

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .unavailable: "Herm is not ready. Open Herm and check its connection to Hermes."
        case .taskCreationFailed: "Hermes could not create the task. Check Herm for details."
        case .approvalUnavailable: "That approval is no longer available or could not be confirmed. Open Herm to review it."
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
        .approve: "Approve once", .deny: "Deny"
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
        let (target, summary, record) = try delegate.intentApproval(for: session.id)
        let action = decision == .approve ? "Approve once" : "Deny"
        try await requestConfirmation(dialog: IntentDialog(stringLiteral: "\(action): \(summary)"))
        guard await delegate.answerIntentApproval(target, summary: summary, record: record, sessionID: session.id, approve: decision == .approve) else {
            throw HermIntentError.approvalUnavailable
        }
        return .result()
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
    }
}
