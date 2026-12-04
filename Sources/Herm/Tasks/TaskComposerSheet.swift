import SwiftUI

/// New task form. The task is created in Hermes Kanban, linked to the chosen
/// Hermes project so a Bot later works in that project's repository.
struct TaskComposerSheet: View {
    let projects: [TaskProjectEntry]
    /// `nil` means No project.
    let initialProjectID: String?
    let onCreate: (String, String, String?, String) async -> Bool
    let canCreate: (String, String?) -> Bool
    var failureReason: () -> String? = { nil }

    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var detail = ""
    @State private var projectID: String?
    @State private var isWorking = false
    @State private var failure: String?
    @State private var retry = TaskCreateRetry()

    init(
        projects: [TaskProjectEntry], initialProjectID: String?,
        canCreate: @escaping (String, String?) -> Bool,
        onCreate: @escaping (String, String, String?, String) async -> Bool,
        failureReason: @escaping () -> String? = { nil }
    ) {
        self.projects = projects
        self.initialProjectID = initialProjectID
        self.onCreate = onCreate
        self.canCreate = canCreate
        self.failureReason = failureReason
        _projectID = State(initialValue: initialProjectID)
    }

    private var canSubmit: Bool {
        !isWorking && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && canCreate(detail, projectID)
    }

    private var projectTitle: String {
        projectID.flatMap { id in projects.first { $0.id == id }?.name } ?? "No project"
    }

    var body: some View {
        DockModal(
            title: "New task",
            subtitle: "Adds a task to Hermes Kanban. Assign a Bot from the task when it is ready to run.",
            width: 480
        ) {
            labeledField("Title") {
                DockTextField("What needs doing?", text: $title).textFieldStyle(.dockGlass)
            }
            labeledField("Description", hint: "Optional context for the Bot that picks this up.") {
                DockTextField("Add details", text: $detail, axis: .vertical)
                    .lineLimit(3...8)
                    .textFieldStyle(.dockGlass)
            }
            labeledField("Project", hint: "The Bot works in this project's primary folder.") {
                DockMenuPicker(title: projectTitle, selection: $projectID) {
                    DockMenuOption("No project", value: String?.none)
                    ForEach(projects) { project in
                        DockMenuOption(project.name, value: Optional(project.id))
                    }
                }
            }
            if let failure { ModalNote(text: failure, icon: .warning, tone: .dockDestructive) }
        } footer: {
            modalActions(
                primaryTitle: "Create task", pendingTitle: "Creating…", isDisabled: !canSubmit, isPending: isWorking,
                onCancel: { dismiss() }, onPrimary: submit)
        }
    }

    private func submit() {
        guard canSubmit else { return }
        isWorking = true
        failure = nil
        Task { @MainActor in
            let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let body = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = retry.key(for: [cleanTitle, body, projectID])
            let ok = await onCreate(cleanTitle, body, projectID, key)
            isWorking = false
            if ok { dismiss() } else { failure = failureReason() ?? "Hermes could not create the task. Try again." }
        }
    }
}

struct TaskCreateRetry {
    private var payload: [String?]?
    private var key = UUID().uuidString

    mutating func key(for payload: [String?]) -> String {
        if self.payload != payload {
            self.payload = payload
            key = UUID().uuidString
        }
        return key
    }
}
