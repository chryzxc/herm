import SwiftUI

struct KanbanTaskEditSheet: View {
    struct Request: Identifiable {
        let id: KanbanTaskIdentity
        let binding: UInt64
    }

    let request: Request
    let control: ControlCenterModel
    @Environment(\.dismiss) private var dismiss
    @FocusState private var titleFocused: Bool
    @State private var original: KanbanTaskContent?
    @State private var title = ""
    @State private var description = ""
    @State private var priority = ""
    @State private var loadAttempt = 0
    @State private var error: String?
    @State private var isSaving = false

    private var edited: KanbanTaskContent? {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, let priority = Int(priority.trimmingCharacters(in: .whitespaces)) else { return nil }
        return KanbanTaskContent(
            title: title == original?.title ? title : cleanTitle, body: description, priority: priority)
    }

    var body: some View {
        DockModal(title: "Edit task", subtitle: "This updates the card without restarting any running worker.") {
            if original != nil {
                fields
            } else if error == nil {
                DockLoadingState(title: "Loading task…", detail: "Reading the full card from Hermes.")
            }
            if let error {
                Text(error)
                    .dockFont(.body)
                    .foregroundStyle(Color.dockWarning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } footer: {
            Button("Cancel") { dismiss() }
                .buttonStyle(.dockSecondary)
                .disabled(isSaving)
            Spacer()
            if original == nil, error != nil {
                Button("Retry") {
                    error = nil
                    loadAttempt += 1
                }
                .buttonStyle(.dockPrimary)
            } else {
                Button(isSaving ? "Saving…" : "Save changes", action: save)
                    .buttonStyle(.dockPrimary)
                    .disabled(isSaving || original == nil || edited == nil || edited == original)
            }
        }
        .disabled(isSaving)
        .interactiveDismissDisabled(isSaving)
        .task(id: loadAttempt) { await load() }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Title").dockFont(.metadata, weight: .semibold)
                DockTextField("Title", text: $title)
                    .textFieldStyle(.dockGlass)
                    .focused($titleFocused)
                    .accessibilityLabel("Title")
                    .onAppear { titleFocused = true }
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("Description").dockFont(.metadata, weight: .semibold)
                TextEditor(text: $description)
                    .dockFont(.body)
                    .foregroundStyle(Color.dockPrimaryText)
                    .scrollContentBackground(.hidden)
                    .frame(height: 128)
                    .dockPadding(6)
                    .dockWell(.sunken)
                    .accessibilityLabel("Description")
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("Priority").dockFont(.metadata, weight: .semibold)
                DockTextField("Priority", text: $priority)
                    .textFieldStyle(.dockGlass)
                    .frame(width: 100)
                    .accessibilityLabel("Priority")
                Text("Use a whole number. Higher numbers rank first.")
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText)
            }
        }
    }

    private func load() async {
        do {
            let content = try await control.loadKanbanTaskContent(request.id, binding: request.binding)
            guard !Task.isCancelled else { return }
            title = content.title
            description = content.body
            priority = String(content.priority)
            original = content
        } catch {
            guard !Task.isCancelled else { return }
            self.error = "Could not load the task. \(HermesDiagnosticsService.safeSummary(error.localizedDescription))"
        }
    }

    private func save() {
        guard !isSaving, let original, let edited, edited != original else { return }
        isSaving = true
        error = nil
        Task {
            error = await control.editKanbanTask(
                request.id, binding: request.binding, content: edited, original: original)
            isSaving = false
            if error == nil { dismiss() }
        }
    }
}
