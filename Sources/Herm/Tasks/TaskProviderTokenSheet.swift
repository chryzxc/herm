import SwiftUI

/// The draft is owned by the workspace sheet and never persisted before submission.
struct TaskProviderTokenSheet: View {
    struct Request: Identifiable {
        let source: TaskSourceKind
        let namespace: String
        var id: TaskSourceKind { source }
    }

    private struct JiraSiteDraft: Identifiable {
        let id = UUID()
        var url = ""
        var cloudID = ""

        var entry: TaskProviderCredential.JiraSite? {
            let trimmed = cloudID.trimmingCharacters(in: .whitespacesAndNewlines)
            let uuid = UUID(uuidString: trimmed)
            guard let origin = TaskProviderCredential.jiraOrigin(url), trimmed.isEmpty || uuid != nil else {
                return nil
            }
            return .init(site: origin.absoluteString, cloudID: uuid)
        }
    }

    let source: TaskSourceKind
    let isChecking: Bool
    let loadDetails: @MainActor () async throws -> TaskProviderManualDetails?
    var prefersSessionOnly = false
    let onSave: (TaskProviderCredential, Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dockWorkspaceScale) private var workspaceScale
    @State private var email = ""
    @State private var sites = [JiraSiteDraft()]
    @State private var token = ""
    @State private var hasSavedToken = false
    @State private var isLoadingDetails = true
    @State private var detailsUnavailable = false
    @State private var sessionOnly = false
    @FocusState private var focus: Field?

    private enum Field { case email, token }

    var body: some View {
        DockModal(
            title: hasSavedToken ? "Update \(source.title) connection" : "Connect \(source.title) to Tasks",
            subtitle: "This connection is separate from Integrations."
        ) {
            formFields
                .disabled(isLoadingDetails)
            Toggle("Use until Herm quits", isOn: $sessionOnly)
            ModalNote(
                text: sessionOnly
                    ? "Herm keeps this token in memory for this run and leaves any Keychain token unchanged."
                    : "Herm saves this token in this Mac’s Keychain.")
            if detailsUnavailable {
                ModalNote(
                    text: "Couldn’t load the saved account. Enter the details and a token to continue.",
                    tone: .dockWarning)
            }
        } footer: {
            modalActions(
                primaryTitle: "Save and fetch", isDisabled: !canSave, isPending: false,
                onCancel: { dismiss() }, onPrimary: save)
        }
        .task {
            sessionOnly = prefersSessionOnly
            await loadSavedDetails()
        }
    }

    private var formFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            if source == .jira {
                labeledField("Atlassian account email") {
                    TextField("Email address", text: $email)
                        .textFieldStyle(.dockGlass)
                        .focused($focus, equals: .email)
                }
                jiraSiteFields
            }
            labeledField(source == .jira ? "Atlassian API token" : "Personal API token") {
                SecureField(hasSavedToken ? "Leave blank to keep the saved token" : "Paste token", text: $token)
                    .textFieldStyle(.dockGlass)
                    .focused($focus, equals: .token)
            }
            if source == .gitlab {
                ModalNote(text: "Use a GitLab.com token with the read_api scope.")
            }
        }
    }

    private var jiraSiteFields: some View {
        labeledField("Jira Cloud sites") {
            ModalNote(
                text: "Use one token for sites it can access. For a scoped token, enter the Cloud ID for each site.")
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach($sites) { $site in
                            HStack(spacing: 8) {
                                TextField("example.atlassian.net", text: $site.url)
                                    .textFieldStyle(.dockGlass)
                                    .accessibilityLabel("Jira Cloud site URL")
                                TextField("Cloud ID", text: $site.cloudID)
                                    .textFieldStyle(.dockGlass)
                                    .accessibilityLabel("Cloud ID for \(site.url)")
                                if sites.count > 1 {
                                    let id = site.id
                                    Button {
                                        sites.removeAll { $0.id == id }
                                    } label: {
                                        DockIconButtonLabel(icon: .x, hasBackground: false)
                                    }
                                    .buttonStyle(.dockHover)
                                    .help("Remove site")
                                    .accessibilityLabel("Remove Jira site \(site.url)")
                                }
                            }
                            .id(site.id)
                        }
                    }
                }
                .frame(height: DockWorkspaceScale.points(min(CGFloat(sites.count) * 38, 152), scale: workspaceScale))
                .onChange(of: sites.last?.id) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .bottom) }
                }
                if sites.count < TaskProviderCredential.maxJiraSites {
                    Button("Add site") {
                        let site = JiraSiteDraft()
                        sites.append(site)
                    }
                    .buttonStyle(.dockLink)
                }
            }
        }
    }

    private var draft: TaskProviderCredential {
        TaskProviderCredential(
            site: "", email: email.trimmingCharacters(in: .whitespacesAndNewlines),
            token: token.trimmingCharacters(in: .whitespacesAndNewlines), jiraSites: sites.compactMap(\.entry))
    }

    private var canSave: Bool {
        let credential = draft
        guard !isChecking, !isLoadingDetails, hasSavedToken || !credential.token.isEmpty else { return false }
        return source != .jira
            || (credential.email.contains("@") && credential.configuredJiraSites.count == sites.count
                && credential.resolvedJiraSites != nil)
    }

    private func loadSavedDetails() async {
        do {
            let details = try await loadDetails()
            guard !Task.isCancelled else { return }
            if let details {
                hasSavedToken = true
                sessionOnly = details.sessionOnly
                email = details.email
                if !details.jiraSites.isEmpty {
                    sites = details.jiraSites.map { .init(url: $0.site, cloudID: $0.cloudID?.uuidString ?? "") }
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            detailsUnavailable = true
        }
        isLoadingDetails = false
        focus = source == .jira && !hasSavedToken ? .email : .token
    }

    private func save() {
        guard canSave else { return }
        onSave(draft, sessionOnly)
        token = ""
        dismiss()
    }
}
