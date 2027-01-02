import SwiftUI

@MainActor
final class ChatWorkflows: ObservableObject {
    struct Choice {
        let scope: String
        let draft: FactoryWorkflow
    }
    @Published var selection: Choice?
    @Published var request: Choice?
    @Published var reveal: FactoryWorkspace.Submission?
    var unsavedChat = UUID()
    private var recordedScopes = Set<String>()
    /// Identities of new chats that were saved since, so a launch still in flight records in the right chat.
    private var savedChats: [String: String] = [:]

    static func unsavedIdentity(_ model: DockModel) -> String {
        WorkspaceIdentity.session(model) + "." + model.composer.workflows.unsavedChat.uuidString
    }

    private func current(_ scope: String) -> String {
        guard let chat = savedChats.first(where: { scope.hasSuffix($0.key) }) else { return scope }
        return scope.dropLast(chat.key.count) + chat.value
    }

    func recordLatest(_ run: Data?, scope: String, defaults: UserDefaults = .standard) {
        let scope = current(scope)
        recordedScopes.insert(scope)
        defaults.set(run, forKey: scope + ".latest")
    }

    /// Carries workflow state from a new chat to the identity it receives when saved.
    func bind(unsaved: String, to saved: String, defaults: UserDefaults = .standard) {
        savedChats[unsaved] = saved
        for old in recordedScopes where old.hasSuffix(unsaved) {
            recordedScopes.remove(old)
            guard let run = defaults.data(forKey: old + ".latest") else { continue }
            recordLatest(run, scope: old, defaults: defaults)
            defaults.removeObject(forKey: old + ".latest")
        }
        if let choice = selection { selection = .init(scope: current(choice.scope), draft: choice.draft) }
        if let choice = request { request = .init(scope: current(choice.scope), draft: choice.draft) }
    }

    static func storage(_ model: DockModel, _ control: ControlCenterModel) -> String {
        "herm.factory.\(model.gatewaySettings.id).\(control.projectProfileID ?? "default")"
    }

    static func scope(_ model: DockModel, _ control: ControlCenterModel) -> String {
        let chat = model.navigationSessionID == nil ? unsavedIdentity(model) : WorkspaceIdentity.session(model)
        return storage(model, control) + ".chat." + chat
    }
}

struct ChatWorkflowMenu: View {
    let model: DockModel
    let control: ControlCenterModel
    let open: () -> Void
    /// Closes the attachment menu that hosts this row.
    let dismiss: () -> Void
    @AppStorage private var saved: Data
    init(
        model: DockModel, control: ControlCenterModel, open: @escaping () -> Void, dismiss: @escaping () -> Void
    ) {
        self.model = model
        self.control = control
        self.open = open
        self.dismiss = dismiss
        _saved = AppStorage(wrappedValue: Data(), ChatWorkflows.storage(model, control) + ".templates")
    }
    private func choose(_ draft: FactoryWorkflow, edit: Bool = false) {
        let choice = ChatWorkflows.Choice(scope: ChatWorkflows.scope(model, control), draft: draft)
        dismiss()
        if edit {
            model.composer.workflows.request = choice
            open()
        } else {
            model.composer.workflows.selection = choice
        }
    }
    var body: some View {
        DockMenu {
            Button("Open workflows") {
                dismiss()
                open()
            }
            Button("Create workflow…") { choose(FactoryWorkflow(), edit: true) }
            Button("Build from message…") {
                if let draft = FactoryWorkflow.described(model.composer.text) { choose(draft, edit: true) }
            }.disabled(FactoryWorkflow.described(model.composer.text) == nil)
            if let templates = try? JSONDecoder().decode([FactoryWorkflow].self, from: saved), !templates.isEmpty {
                Divider()
                ForEach(Array(templates.indices.reversed()), id: \.self) { i in
                    let value = templates[i]
                    let version = templates[...i].filter { $0.name == value.name }.count
                    Button("\(value.name) · v\(version)") { choose(value) }
                }
            }
            Divider()
            ForEach(FactoryWorkflow.Starter.allCases, id: \.self) { starter in
                Button(starter.rawValue) { choose(starter.make()) }
            }
        } label: {
            AttachmentSubmenuLabel(title: "Workflows", icon: .flowArrow)
        }
        .accessibilityLabel("Workflows")
    }
}

struct ChatWorkflowStrip: View {
    @ObservedObject var state: ChatWorkflows
    let control: ControlCenterModel
    let scope: String
    let open: () -> Void
    @AppStorage private var record: Data
    init(state: ChatWorkflows, control: ControlCenterModel, scope: String, open: @escaping () -> Void) {
        self.state = state
        self.control = control
        self.scope = scope
        self.open = open
        _record = AppStorage(wrappedValue: Data(), scope + ".latest")
    }
    var body: some View {
        if let choice = state.selection, choice.scope == scope {
            HStack {
                Button {
                    state.request = .init(scope: scope, draft: choice.draft.forChat(""))
                    open()
                } label: {
                    DockIconLabel(choice.draft.name, icon: .flowArrow).lineLimit(1)
                }.buttonStyle(.dockLink).help(choice.draft.name)
                Text(choice.draft.forChat("…").chatPrompt == nil ? "Review before launch" : "Next message")
                    .foregroundStyle(Color.dockSecondaryText).fixedSize()
                Spacer(minLength: 0)
                DockIconButton(icon: .x, label: "Remove workflow") { state.selection = nil }
            }.dockFont(.metadata)
                .dockPadding(.leading, 14)
                .dockPadding(.trailing, 8)
                .dockPadding(.vertical, 2)
        }
        if let run = try? JSONDecoder().decode(FactoryWorkspace.Submission.self, from: record) {
            WorkflowRunStrip(
                control: control, run: run,
                open: {
                    state.reveal = run
                    open()
                }
            ) { record = Data() }
            .id(run.key)
            .dockPadding(.horizontal, 14)
            .dockPadding(.vertical, 6)
        }
    }
}

private struct WorkflowRunStrip: View {
    let control: ControlCenterModel
    let run: FactoryWorkspace.Submission
    let open: () -> Void
    let dismiss: () -> Void
    @State private var tasks: [String: KanbanTaskSummary] = [:]
    @Environment(\.dockHostVisible) private var hostVisible
    var body: some View {
        let status = FactoryWorkflow.progress(run.ids.map { tasks[$0]?.status })
        DisclosureGroup {
            ForEach(run.ids, id: \.self) { id in
                HStack {
                    Text(tasks[id]?.title ?? id).lineLimit(2)
                    KanbanTenantPill(tenant: tasks[id]?.tenant)
                    Spacer()
                    Text(tasks[id]?.status ?? "Unavailable")
                }
            }
            HStack {
                Button("View workflow", action: open).buttonStyle(.dockLink)
                Button("Hide progress", action: dismiss).buttonStyle(.dockLink)
            }
        } label: {
            HStack {
                Text(run.draft.name).lineLimit(1)
                Spacer()
                Text(status).foregroundStyle(Color.dockSecondaryText)
            }
        }.dockFont(.metadata)
            .onReceive(control.$globalKanbanTasks.combineLatest(control.$globalKanbanIsCurrent)) { rows, current in
                var values: [String: KanbanTaskSummary] = [:]
                let ids = Set(run.ids)
                if current {
                    for row in rows where row.boardSlug == "default" && ids.contains(row.id) { values[row.id] = row }
                }
                tasks = values
            }.task(id: hostVisible) {
                guard hostVisible else { return }
                // A failed, blocked or missing task may never finish, so slow down while nothing changes.
                var delay = WorkspaceRefreshDelay(seconds: 15, maximum: 300)
                var previous: [String?]?
                while !Task.isCancelled {
                    let states = run.ids.map { tasks[$0]?.status }
                    if FactoryWorkflow.isFinished(states) { return }
                    control.refreshGlobalKanban(trigger: .background)
                    do { try await Task.sleep(for: delay.next(changed: states != previous)) } catch { return }
                    previous = states
                }
            }
    }
}
