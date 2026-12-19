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
    var allActions: [WorkspaceAction] { (try? JSONDecoder().decode([WorkspaceAction].self, from: actionData)) ?? [] }
    var profileActions: [WorkspaceAction] {
        let ids = actionPrompts.savedPrompts(for: model.profileScopeID).map(\.id)
        return allActions.filter { item in item.promptID.map(ids.contains) ?? true }
    }
    var visibleActions: [WorkspaceAction] {
        commandPanes.commandConversation === model && commandPanes.commandGatewayID == nil
            ? profileActions.filter { $0.visible(in: activeSessionRepositoryPath) } : []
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
                do { try model.restoreSavedPrompt(record) } catch {
                    model.reportAttachmentError(error.localizedDescription)
                    return
                }
                model.requestComposerFocus()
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
    var workspaceActions: some View {
        let items = visibleActions
        return HStack(spacing: 2) {
            if let first = items.first {
                Button {
                    runWorkspaceAction(first)
                } label: {
                    Text(first.icon).dockFont(.body)
                }
                .buttonStyle(.dockHover).help(first.title).accessibilityLabel(first.title)
            }
            DockMenu {
                if let latest = lastActionResult, items.contains(where: { $0.id == latest.id }) {
                    Text(latest.status).dockFont(.metadata)
                }
                ForEach(items) { item in
                    Button(item.icon + "  " + item.title + (item.key.isEmpty ? "" : "   ⌃⌥⌘" + item.key)) {
                        runWorkspaceAction(item)
                    }
                }
                Button("New action…") { editingAction = WorkspaceAction(project: activeSessionRepositoryPath) }
                if !profileActions.isEmpty {
                    DockMenu {
                        ForEach(profileActions) { item in
                            Button(item.title + " · " + (item.project ?? "Global")) { editingAction = item }
                        }
                    } label: {
                        Text("Manage actions")
                    }
                }
            } label: {
                DockIcon(
                    items.isEmpty ? .play : .caretDown, size: DockLayout.toolbarIconSize, color: .dockSecondaryText)
            }
            .help("Workspace actions").accessibilityLabel("Workspace actions")
        }.background {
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
        DockModal(title: "Workspace action", subtitle: action.project ?? "All projects", width: 460, contentPadding: 16)
        {
            HStack {
                DockTextField("Icon", text: $action.icon).frame(width: 52)
                DockTextField("Name", text: $action.title)
            }.textFieldStyle(.dockGlass)
            HStack {
                DockMenu {
                    ForEach(WorkspaceAction.Kind.allCases, id: \.self) { kind in
                        Button(kind.rawValue.capitalized) {
                            guard kind != action.kind else { return }
                            action.kind = kind
                            action.value = ""
                            action.promptID = nil
                        }
                    }
                } label: {
                    Text(action.kind.rawValue.capitalized)
                }
                DockMenu {
                    Button("All projects") { action.project = nil }
                    if let project { Button(project) { action.project = project } }
                } label: {
                    Text("Scope")
                }
                DockMenu {
                    Button("None") { action.key = "" }
                    ForEach(1...9, id: \.self) { n in Button("⌃⌥⌘\(n)") { action.key = String(n) } }
                } label: {
                    Text(action.key.isEmpty ? "Shortcut" : "⌃⌥⌘" + action.key)
                }
            }
            if action.kind == .prompt {
                if action.promptID == nil && !action.value.isEmpty {
                    DockTextField("Prompt", text: $action.value).textFieldStyle(.dockGlass)
                }
                if saved.isEmpty {
                    Text("Save a draft in Saved prompts first.").dockFont(.metadata).foregroundStyle(
                        Color.dockSecondaryText)
                } else {
                    DockMenu {
                        ForEach(saved) { record in
                            Button(record.savedName ?? "Prompt") {
                                if action.title.isEmpty { action.title = record.savedName ?? "Prompt" }
                                action.linkPrompt(record.id)
                            }
                        }
                    } label: {
                        Text(saved.first(where: { $0.id == action.promptID })?.savedName ?? "Choose saved prompt")
                    }
                }
            } else {
                DockTextField(action.kind == .url ? "https://…" : "Command", text: $action.value).textFieldStyle(
                    .dockGlass)
            }
            Text(conflict ? "Shortcut already used" : "Stored locally. Do not include secrets.").dockFont(.metadata)
                .foregroundStyle(Color.dockSecondaryText)
            HStack {
                if remaining.count < actions.count { Button("Remove") { save(remaining) } }
                Spacer()
                Button("Cancel") { dismiss() }
                Group {
                    Button("Make primary") { save([action] + remaining) }
                    Button("Save") {
                        var updated = remaining
                        updated.insert(action, at: actions.firstIndex { $0.id == action.id } ?? remaining.count)
                        save(updated)
                    }
                }.disabled(
                    conflict || action.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || !action.hasPayload(availablePrompts: saved.map(\.id)) || action.icon.count != 1)
            }.buttonStyle(.dockHover)
        }
    }
}
