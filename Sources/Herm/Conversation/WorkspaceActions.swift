import SwiftUI

private let captureAttribute = "com.apple.metadata:kMDItemIsScreenCapture"
func latestScreenshot() -> URL? {
    let location =
        UserDefaults.standard.persistentDomain(forName: "com.apple.screencapture")?["location"] as? String
        ?? "~/Desktop"
    let folder = URL(fileURLWithPath: (location as NSString).expandingTildeInPath)
    let files = try? FileManager.default.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: [.creationDateKey, .isRegularFileKey, .isSymbolicLinkKey],
        options: .skipsHiddenFiles)
    return files?.compactMap { file -> (URL, Date)? in
        guard ["png", "jpg", "jpeg", "heic", "tiff"].contains(file.pathExtension.lowercased()),
            let info = try? file.resourceValues(forKeys: [.creationDateKey, .isRegularFileKey, .isSymbolicLinkKey]),
            info.isRegularFile == true, info.isSymbolicLink != true, let date = info.creationDate,
            getxattr(file.path, captureAttribute, nil, 0, 0, XATTR_NOFOLLOW) > 0
        else { return nil }
        return (file, date)
    }.max { $0.1 < $1.1 }?.0
}

extension DockPopover {
    var allActions: [WorkspaceAction] {
        guard !actionData.isEmpty else { return [] }
        return (try? JSONDecoder().decode([WorkspaceAction].self, from: actionData)) ?? []
    }
    var profileActions: [WorkspaceAction] {
        let actions = allActions
        guard actions.contains(where: { $0.promptID != nil }) else { return actions }
        let ids = Set(actionPrompts.savedPrompts(for: model.profileScopeID).map(\.id))
        return actions.filter { item in item.promptID.map(ids.contains) ?? true }
    }
    var visibleActions: [WorkspaceAction] {
        guard canShowWorkspaceActions else { return [] }
        return actionsForCurrentProject(profileActions)
    }
    private func actionsForCurrentProject(_ items: [WorkspaceAction]) -> [WorkspaceAction] {
        guard !items.isEmpty else { return [] }
        let path = activeSessionRepositoryPath
        return items.filter { $0.visible(in: path) }
    }
    var localActionsAllowed: Bool {
        GatewayConnectionStore.isLocalBackend && model.secondaryGatewaySettings == nil
            && commandPanes.commandGatewayID == nil
    }
    func recordAction(_ item: WorkspaceAction, _ result: String) {
        CommandCenterPreferencesStore.shared.recordAction(DockAction.workspace(item.id).id)
        lastActionResult = (item.id, "\(item.title) · \(result)")
    }
    func runWorkspaceAction(_ item: WorkspaceAction) {
        guard commandPanes.commandGatewayID == nil, visibleActions.contains(item) else { return }
        switch item.kind {
        case .prompt:
            if let id = item.promptID {
                guard let record = actionPrompts.savedPrompts(for: model.profileScopeID).first(where: { $0.id == id })
                else { return }
                let target = model
                Task { @MainActor in
                    do {
                        try await target.restoreSavedPrompt(record) {
                            canShowWorkspaceActions && model === target
                        }
                        target.requestComposerFocus()
                        recordAction(item, "Drafted")
                    } catch {
                        guard canShowWorkspaceActions, model === target else { return }
                        target.reportAttachmentError(DockModel.safeUserDiagnostic(error.localizedDescription))
                    }
                }
                return
            } else {
                model.stageDraft(item.value)
            }
            recordAction(item, "Drafted")
        case .url:
            guard let url = item.url else { return recordAction(item, "Invalid URL") }
            ExternalOpen.open(url)
            recordAction(item, "Requested open")
        case .terminal:
            guard localActionsAllowed, let terminal = richHostRouter.terminal else {
                return recordAction(item, "Needs local session")
            }
            pendingRun = (item, terminal)
        }
    }
    var canShowWorkspaceActions: Bool {
        commandPanes.commandGatewayID == nil && commandPanes.commandConversation === model
    }

    private func actionHelp(_ item: WorkspaceAction) -> String {
        switch item.kind {
        case .prompt: "Add the prompt to your draft without sending it."
        case .url: "Open the link in your default browser."
        case .terminal: "Review the command and working directory before running it."
        }
    }

    var workspaceActionsMenu: some View {
        let actions = profileActions
        let items = canShowWorkspaceActions ? actionsForCurrentProject(actions) : []
        return DockMenu("Workspace actions", icon: .play) {
            if let latest = lastActionResult, items.contains(where: { $0.id == latest.id }) {
                Text(latest.status).dockFont(.metadata)
            }
            ForEach(items) { item in
                Button {
                    runWorkspaceAction(item)
                } label: {
                    Label {
                        Text(item.title + (item.key.isEmpty ? "" : "   ⌃⌥⌘" + item.key))
                    } icon: {
                        Text(item.icon)
                    }
                }
                .help(actionHelp(item))
            }
            Button("New action…", icon: .plus) { editingAction = WorkspaceAction(project: activeSessionRepositoryPath) }
            if !actions.isEmpty {
                DockMenu {
                    ForEach(actions) { item in
                        Button(item.title + " · " + (item.project ?? "Global"), icon: .pencilSimple) {
                            editingAction = item
                        }
                    }
                } label: {
                    Label("Manage actions", icon: .slidersHorizontal)
                }
                .help("Edit or remove an action, including actions from other projects.")
            }
        }
    }

    @ViewBuilder
    var primaryWorkspaceAction: some View {
        let items = visibleActions
        if let first = items.first {
            Button {
                runWorkspaceAction(first)
            } label: {
                Text(first.icon).dockFont(.body)
            }
            .buttonStyle(.dockHover)
            .help("\(first.title) — \(actionHelp(first))")
            .accessibilityLabel(first.title)
            // Keep shortcuts active even when the menu is closed.
            .background {
                ForEach(items) { item in
                    if let key = item.key.first {
                        Button(item.title) { runWorkspaceAction(item) }.keyboardShortcut(
                            KeyEquivalent(key), modifiers: [.command, .option, .control]
                        ).buttonStyle(.dockHover).frame(width: 0, height: 0).clipped().accessibilityHidden(true)
                    }
                }
            }
        }
    }
}

struct ActionEditor: View {
    @State var action: WorkspaceAction
    let project: String?
    let profile: String?
    let actions: [WorkspaceAction]
    let save: ([WorkspaceAction]) -> Void
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var prompts = QuickDraftStore.shared
    var body: some View {
        let remaining = actions.filter { $0.id != action.id }
        let conflict = action.conflicts(
            with: actions.filter { item in
                guard let id = item.promptID else { return true }
                return prompts.records.contains { $0.id == id && $0.savedName != nil }
            })
        let saved = prompts.savedPrompts(for: profile)
        let editing = remaining.count < actions.count
        let invalid =
            conflict || action.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !action.hasPayload(availablePrompts: saved.map(\.id)) || action.icon.count != 1
        DockModal(title: editing ? "Edit workspace action" : "New workspace action", width: 480) {
            HStack(spacing: 12) {
                labeledField("Icon") {
                    DockTextField("Icon", text: $action.icon).frame(width: 54)
                }
                labeledField("Name") {
                    DockTextField("Action name", text: $action.title)
                }
            }.textFieldStyle(.dockGlass)

            VStack(alignment: .leading, spacing: 10) {
                DockSegmentedPicker(
                    selection: kindSelection, options: [(.prompt, "Prompt"), (.terminal, "Terminal"), (.url, "URL")])
                if action.kind == .prompt {
                    if action.promptID == nil && !action.value.isEmpty {
                        DockTextField("Prompt", text: $action.value).textFieldStyle(.dockGlass)
                    }
                    if saved.isEmpty {
                        ModalNote(text: "Save a draft in Saved prompts first.")
                    } else {
                        DockMenu(outlined: true) {
                            ForEach(saved) { record in
                                Button(record.savedName ?? "Prompt") {
                                    if action.title.isEmpty { action.title = record.savedName ?? "Prompt" }
                                    action.linkPrompt(record.id)
                                }
                            }
                        } label: {
                            menuLabel(
                                saved.first(where: { $0.id == action.promptID })?.savedName ?? "Choose saved prompt")
                        }.accessibilityLabel("Saved prompt")
                            .accessibilityValue(saved.first(where: { $0.id == action.promptID })?.savedName ?? "None")
                    }
                } else {
                    DockTextField(action.kind == .url ? "https://…" : "Terminal command", text: $action.value)
                        .textFieldStyle(.dockGlass)
                }
            }

            HStack(spacing: 12) {
                labeledField("Scope") {
                    DockMenu(outlined: true) {
                        Button("All projects") { action.project = nil }
                        if let project { Button(project) { action.project = project } }
                    } label: {
                        menuLabel(action.project ?? "All projects")
                    }.help(action.project ?? "All projects")
                }
                labeledField("Shortcut") {
                    DockMenu(outlined: true) {
                        Button("None") { action.key = "" }
                        ForEach(1...9, id: \.self) { n in Button("⌃⌥⌘\(n)") { action.key = String(n) } }
                    } label: {
                        menuLabel(action.key.isEmpty ? "None" : "⌃⌥⌘" + action.key)
                    }
                }.frame(width: 132)
            }
            if !remaining.isEmpty && actions.first?.id != action.id {
                Toggle("Make primary", isOn: $makePrimary).toggleStyle(DockCheckboxStyle())
                    .help("Show this action in the toolbar wherever its scope applies.")
            }
            if conflict {
                ModalNote(text: "Shortcut already in use. Choose another or select None.", tone: .dockDestructive)
            } else if action.icon.count != 1 {
                ModalNote(text: "Use one character or emoji for the icon.", tone: .dockDestructive)
            } else if action.kind == .url && !action.value.isEmpty && action.url == nil {
                ModalNote(text: "Enter an HTTP or HTTPS URL without credentials.", tone: .dockDestructive)
            } else {
                ModalNote(text: "Stored locally. Do not include secrets.")
            }
        } footer: {
            if editing {
                Button("Remove", role: .destructive) { save(remaining) }.buttonStyle(.dockSecondary)
            }
            modalActions(
                primaryTitle: "Save", isDisabled: invalid, isPending: false, onCancel: { dismiss() },
                onPrimary: {
                    var updated = remaining
                    let index = actions.firstIndex { $0.id == action.id } ?? remaining.count
                    updated.insert(action, at: makePrimary ? 0 : index)
                    save(updated)
                })
        }
    }

    @State private var makePrimary = false

    private var kindSelection: Binding<WorkspaceAction.Kind> {
        Binding(
            get: { action.kind },
            set: { kind in
                guard kind != action.kind else { return }
                action.kind = kind
                action.value = ""
                action.promptID = nil
            })
    }

    private func menuLabel(_ value: String) -> some View {
        HStack(spacing: 6) {
            Text(value).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            DockIcon(.caretUpDown, size: 11, color: .dockMetadataText)
        }
    }
}
