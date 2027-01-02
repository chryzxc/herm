import SwiftUI

/// Freeze the destination when the form opens, not when the user submits it.
struct TaskComposerDestination {
    let control: ControlCenterModel
    let binding: UInt64
    let profile: String?

    @MainActor init(control: ControlCenterModel) {
        self.control = control
        binding = control.clientBindingGeneration
        profile = control.projectProfileID
    }

    @MainActor var isCurrent: Bool {
        binding == control.clientBindingGeneration && profile == control.projectProfileID
    }
}

struct GatewayTaskComposer: View {
    @State private var destination: TaskComposerDestination
    let projects: [TaskProjectEntry]
    let projectID: String?
    let gatewayName: String?
    @State private var verification: ProjectionRefreshState?

    init(
        destination: TaskComposerDestination, projects: [TaskProjectEntry], projectID: String?,
        gatewayName: String? = nil
    ) {
        _destination = State(initialValue: destination)
        self.projects = projects
        self.projectID = projectID
        self.gatewayName = gatewayName
    }

    var body: some View {
        let control = destination.control
        let _ = verification
        TaskComposerSheet(
            projects: projects, initialProjectID: projectID, gatewayName: gatewayName,
            canCreate: { destination.isCurrent && control.canCreateTasks(body: $0, projectID: $1, assigned: false) },
            onCreate: { title, body, projectID, key in
                await control.createProjectTask(
                    title: title, body: body, projectID: projectID, idempotencyKey: key,
                    expectedBinding: destination.binding, expectedProfile: destination.profile
                ).isConfirmed
            },
            failureReason: { control.lastError },
            availability: {
                guard destination.isCurrent else { return "The gateway or profile changed. Reopen New task." }
                return control.taskCreationBlocker(projectID: nil)
            }
        )
        .onReceive(control.$projectionRefreshStates.map { $0["kanban.create"] }.removeDuplicates()) {
            verification = $0
        }
        .task { if destination.isCurrent { control.refreshTaskCreationCapabilities() } }
    }
}

/// New task for pages that combine gateways: the menu picks which gateway owns the task.
struct GatewayNewTaskMenu: View {
    let sources: [GatewayReportSource]
    @State private var request: Request?

    private struct Request: Identifiable {
        let id: String
        let gatewayName: String
        let destination: TaskComposerDestination
        let projects: [TaskProjectEntry]
    }

    var body: some View {
        DockMenu(primary: true) {
            ForEach(sources) { source in
                Button(source.name) { open(source) }
            }
        } label: {
            HStack(spacing: 6) {
                DockIconLabel("New task", icon: .plus)
                DockIcon(.caretDown, size: 8)
            }
        }
        .fixedSize()
        .help("Choose the gateway for the new task")
        .dockSheet(item: $request) { request in
            GatewayTaskComposer(
                destination: request.destination, projects: request.projects, projectID: nil,
                gatewayName: request.gatewayName)
        }
    }

    private func open(_ source: GatewayReportSource) {
        let control = source.control
        request = Request(
            id: source.id, gatewayName: source.name, destination: TaskComposerDestination(control: control),
            projects: TaskWorkspacePresentation.make(
                tasks: control.globalKanbanTasks, projects: control.projects, scope: .all
            ).projects)
    }
}

/// New task form. The task is created in Hermes Kanban, linked to the chosen
/// Hermes project so a Bot later works in that project's repository.
struct TaskComposerSheet: View {
    let projects: [TaskProjectEntry]
    /// `nil` means No project.
    let initialProjectID: String?
    let gatewayName: String?
    let onCreate: (String, String, String?, String) async -> Bool
    let canCreate: (String, String?) -> Bool
    var failureReason: () -> String? = { nil }
    let availability: () -> String?

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isTitleFocused: Bool
    @State private var title = ""
    @State private var detail = ""
    @State private var projectID: String?
    @State private var isWorking = false
    @State private var failure: String?
    @State private var retry = TaskCreateRetry()

    init(
        projects: [TaskProjectEntry], initialProjectID: String?, gatewayName: String? = nil,
        canCreate: @escaping (String, String?) -> Bool,
        onCreate: @escaping (String, String, String?, String) async -> Bool,
        failureReason: @escaping () -> String? = { nil },
        availability: @escaping () -> String? = { nil }
    ) {
        self.projects = projects
        self.initialProjectID = initialProjectID
        self.gatewayName = gatewayName
        self.onCreate = onCreate
        self.canCreate = canCreate
        self.failureReason = failureReason
        self.availability = availability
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
            title: gatewayName.map { "New task on \($0)" } ?? "New task",
            subtitle: "The task stays parked in Kanban until you choose Assign and start.",
            width: 480
        ) {
            labeledField("Title") {
                DockTextField("What needs doing?", text: $title)
                    .textFieldStyle(.dockGlass)
                    .focused($isTitleFocused)
            }
            labeledField("Description", hint: "Optional") {
                DockTextField("Add context or what done looks like", text: $detail, axis: .vertical)
                    .lineLimit(3...8)
                    .textFieldStyle(.dockGlass)
            }
            labeledField("Project") {
                DockMenu(outlined: true) {
                    DockMenuChoices(selection: $projectID) {
                        DockMenuOption("No project", value: String?.none)
                        ForEach(projects) { project in
                            DockMenuOption(project.name, value: Optional(project.id))
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        DockIcon(projectID == nil ? .folderDashed : .folder, size: 14)
                        Text(projectTitle).lineLimit(1)
                        DockIcon(.caretDown, size: 9, color: .dockMetadataText)
                    }
                }
                .accessibilityLabel("Project")
                .accessibilityValue(projectTitle)
                ModalNote(text: "A Bot works in the project’s primary folder when one is selected.")
            }
            if let failure {
                ModalNote(text: failure, icon: .warning, tone: .dockDestructive)
            } else if let reason = availability() {
                ModalNote(text: reason, icon: .info)
            }
        } footer: {
            modalActions(
                primaryTitle: "Create task", pendingTitle: "Creating…", isDisabled: !canSubmit, isPending: isWorking,
                onCancel: { dismiss() }, onPrimary: submit)
        }
        .onAppear { isTitleFocused = true }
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
