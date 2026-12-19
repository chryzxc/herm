import SwiftUI

enum GitHubBrowseState: String, CaseIterable, Identifiable, Codable {
    case open = "Open"
    case closed = "Closed"
    case all = "History"
    var id: Self { self }
    var qualifier: String {
        switch self {
        case .open: "is:open"
        case .closed: "is:closed"
        case .all: ""
        }
    }
}
enum GitHubBrowseSort: String, CaseIterable, Identifiable, Codable {
    case updated = "Recently updated"
    case oldest = "Oldest updated"
    case newest = "Newest created"
    var id: Self { self }
}
struct GitHubBrowseOptions: Codable, Equatable {
    var repository = ""
    var state: GitHubBrowseState = .open
    var sort: GitHubBrowseSort = .updated
    var label = ""
    var milestone = ""
    var assignee = ""
    var usesCustomQuery: Bool {
        !repository.isEmpty || state != .open || !label.isEmpty || !milestone.isEmpty || !assignee.isEmpty
    }
    func query(kind: GitHubItemKind, viewer: String?) throws -> String {
        var parts = [kind == .issue ? "is:issue" : "is:pr", state.qualifier]
        if !repository.isEmpty {
            guard GitHubReferenceParser.repository(repository) != nil else { throw GitHubRequestError.malformed }
            parts.append("repo:" + repository)
        } else {
            guard let viewer, !viewer.isEmpty else { throw GitHubRequestError.unauthorized }
            parts.append("involves:" + viewer)
        }
        for (name, value) in [("label", label), ("milestone", milestone), ("assignee", assignee)] where !value.isEmpty {
            guard !value.contains("\n"), !value.contains("\""), !value.contains("\\"), value.count <= 200 else {
                throw GitHubRequestError.malformed
            }
            parts.append(name + ":\"" + value + "\"")
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

struct GitHubBrowseControls: View {
    let kind: GitHubItemKind
    let client: GitHubClient
    let repositories: [GitHubRepositoryReference]
    @Binding var options: GitHubBrowseOptions
    let refresh: () -> Void
    let onCreated: (GitHubItemReference) -> Void
    var isLoading = false
    @State private var editing = false
    @State private var filters = false
    @State private var draft = GitHubBrowseOptions()

    private var scopeTitle: String {
        if !options.repository.isEmpty { return options.repository }
        return kind == .issue ? "Your work" : "My work"
    }

    var body: some View {
        HStack(spacing: 4) {
            DockMenu(outlined: true) {
                DockMenuCheckRow(
                    title: kind == .issue ? "Your work and projects" : "My work",
                    isSelected: options.repository.isEmpty
                ) {
                    options.repository = ""
                    refresh()
                }
                ForEach(repositories) { repo in
                    DockMenuCheckRow(title: repo.id, isSelected: options.repository == repo.id) {
                        options.repository = repo.id
                        refresh()
                    }
                }
                Divider()
                Button("Repository and metadata filters…", icon: .funnel) {
                    draft = options
                    filters = true
                }
            } label: {
                menuLabel(scopeTitle, truncation: .middle)
            }
            .help("Repository scope: \(scopeTitle)")
            .accessibilityLabel("Repository scope")
            .accessibilityValue(scopeTitle)

            DockMenu(outlined: true) {
                DockMenuChoices(selection: $options.state) {
                    ForEach(GitHubBrowseState.allCases) { state in
                        DockMenuOption(state.rawValue, value: state)
                    }
                }
            } label: {
                menuLabel(options.state.rawValue)
            }
            .fixedSize()
            .layoutPriority(1)
            .help("Filter by state")
            .accessibilityLabel("State")
            .accessibilityValue(options.state.rawValue)
            .disabled(isLoading)
            .onChange(of: options.state) { _, _ in refresh() }

            Spacer(minLength: 0)
            DockMenu {
                DockMenuSection("Sort by") {
                    ForEach(GitHubBrowseSort.allCases) { sort in
                        DockMenuCheckRow(title: sort.rawValue, isSelected: options.sort == sort) {
                            options.sort = sort
                        }
                    }
                }
            } label: {
                DockIconButtonLabel(icon: .sliders, hasBackground: false)
            }
            .fixedSize()
            .help("Sort")
            .accessibilityLabel("Sort")
            .accessibilityValue(options.sort.rawValue)
            DockIconButton(
                icon: .arrowClockwise, label: kind == .issue ? "Refresh issues" : "Refresh pull requests",
                isBusy: isLoading, hasBackground: false, style: DockThemePalette(theme: DockThemeRuntime.current),
                action: refresh
            )
            .fixedSize()
            Button("New") { editing = true }
                .buttonStyle(.dockSecondary)
                .fixedSize()
                .help(kind == .issue ? "Create issue" : "Create draft pull request")
        }.dockFont(.body)
            .dockSheet(isPresented: $editing) {
                GitHubItemEditor(
                    kind: kind, client: client, repositories: repositories,
                    initialRepository: GitHubReferenceParser.repository(options.repository), onSaved: onCreated)
            }
            .dockSheet(isPresented: $filters) {
                DockModal(
                    title: "GitHub filters", subtitle: "Leave repository blank for your GitHub activity", width: 440
                ) {
                    TextField("owner/repository", text: $draft.repository).textFieldStyle(.dockGlass)
                    TextField("Label", text: $draft.label).textFieldStyle(.dockGlass)
                    TextField("Milestone", text: $draft.milestone).textFieldStyle(.dockGlass)
                    TextField("Assignee", text: $draft.assignee).textFieldStyle(.dockGlass)
                } footer: {
                    Button("Cancel") { filters = false }.buttonStyle(.dockSecondary)
                    Spacer()
                    Button("Apply filters") {
                        options = draft
                        filters = false
                        refresh()
                    }.buttonStyle(.dockPrimary).disabled(
                        !draft.repository.isEmpty && GitHubReferenceParser.repository(draft.repository) == nil)
                }
            }
    }

    private func menuLabel(_ title: String, truncation: Text.TruncationMode = .tail) -> some View {
        HStack(spacing: 5) {
            Text(title).lineLimit(1).truncationMode(truncation)
            DockIcon(.caretDown, size: 9, color: .dockMetadataText)
        }
    }
}
