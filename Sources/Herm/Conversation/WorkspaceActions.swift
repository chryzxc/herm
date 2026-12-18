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
    var visibleActions: [WorkspaceAction] {
        commandPanes.commandConversation === model && commandPanes.commandGatewayID == nil
            ? allActions.filter { $0.visible(in: activeSessionRepositoryPath) } : []
    }
    var localActionsAllowed: Bool {
        GatewayConnectionStore.isLocalBackend && model.secondaryGatewaySettings == nil
            && commandPanes.commandGatewayID == nil
    }
    var actionHistory: [String] {
        let items = visibleActions
        return recentActions.filter { entry in items.contains { $0.id == entry.id } }.map(\.status)
    }
    func recordAction(_ item: WorkspaceAction, _ result: String) {
        recentActions = Array(
            ([(item.id, "\(Date.now.formatted(date: .omitted, time: .shortened)) · \(item.title) · \(result)")]
                + recentActions).prefix(8))
    }
    func runWorkspaceAction(_ item: WorkspaceAction) {
        guard commandPanes.commandGatewayID == nil, visibleActions.contains(item) else { return }
        switch item.kind {
        case .prompt:
            model.stageDraft(item.value)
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
                if let latest = actionHistory.first { Text(latest).dockFont(.metadata) }
                ForEach(items) { item in
                    Button(item.icon + "  " + item.title + (item.key.isEmpty ? "" : "   ⌃⌥⌘" + item.key)) {
                        runWorkspaceAction(item)
                    }
                }
                Button("New action…") { editingAction = WorkspaceAction(project: activeSessionRepositoryPath) }
                if !allActions.isEmpty {
                    DockMenu {
                        ForEach(allActions) { item in
                            Button(item.title + " · " + (item.project ?? "Global")) { editingAction = item }
                        }
                    } label: {
                        Text("Manage actions")
                    }
                }
                if !actionHistory.isEmpty {
                    DockMenu {
                        ForEach(Array(actionHistory.enumerated()), id: \.offset) { entry in
                            Text(entry.element).dockFont(.metadata)
                        }
                    } label: {
                        Text("Recent activity")
                    }
                }
            } label: {
                DockIcon(
                    items.isEmpty ? .play : .caretDown, size: DockLayout.toolbarIconSize, color: .dockSecondaryText)
            }
            .help(actionHistory.first ?? "Workspace actions").accessibilityLabel("Workspace actions")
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
        let conflict = action.conflicts(with: actions)
        DockModal(title: "Workspace action", subtitle: action.project ?? "All projects", width: 460, contentPadding: 16)
        {
            HStack {
                DockTextField("Icon", text: $action.icon).frame(width: 52)
                DockTextField("Name", text: $action.title)
            }.textFieldStyle(.dockGlass)
            HStack {
                DockMenu {
                    ForEach(WorkspaceAction.Kind.allCases, id: \.self) { kind in
                        Button(kind.rawValue.capitalized) { action.kind = kind }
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
            DockTextField(action.kind == .url ? "https://…" : "Prompt or command", text: $action.value).textFieldStyle(
                .dockGlass)
            if action.kind == .prompt {
                DockMenu {
                    ForEach(prompts.records.filter { $0.savedName != nil && $0.destination.profileID == profile }) {
                        record in
                        Button(record.savedName ?? "Prompt") {
                            action.title = record.savedName ?? "Prompt"
                            action.value = record.text
                        }
                    }
                } label: {
                    Text("Use saved prompt text")
                }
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
                        || action.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || action.icon.count != 1 || (action.kind == .url && action.url == nil))
            }.buttonStyle(.dockHover)
        }
    }
}
