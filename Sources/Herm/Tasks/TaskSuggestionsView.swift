import SwiftUI

/// The scrollable To plan list. The host chooses the items and supplies the actions.
struct TaskSuggestionsSection: View {
    let title: String
    let place: TaskSuggestionPlace
    let groups: [TaskSourcePresentation.Group]
    let hidden: [TaskSourceItem]
    let loadState: TaskSourceModel.LoadState
    let hasSources: Bool
    /// The project a hidden item would be planned into, where the list spans projects.
    let projectOf: (TaskSourceItem) -> String?
    let planning: Set<String>
    let isRetry: (TaskSourceItem) -> Bool
    let retryReason: (TaskSourceItem) -> String?
    let onCheckTasks: () -> Void
    let planBlocker: (TaskSourceItem, String?, Bool) -> String?
    let bots: [BotSummary]
    let onPlan: (_ item: TaskSourceItem, _ projectID: String?, _ assignee: String?) -> Void
    let onHide: (TaskSourceItem) -> Void
    let onShow: (TaskSourceItem) -> Void
    let onChooseSources: () -> Void
    let onShowEveryProject: () -> Void

    @State private var filter = TaskSourceFilter.all
    @State private var isCollapsed: Bool
    @State private var showsHidden = false
    @State private var expandedProjects: Set<String?> = []

    init(
        title: String, place: TaskSuggestionPlace, groups: [TaskSourcePresentation.Group], hidden: [TaskSourceItem],
        loadState: TaskSourceModel.LoadState, hasSources: Bool, planning: Set<String>,
        isRetry: @escaping (TaskSourceItem) -> Bool,
        retryReason: @escaping (TaskSourceItem) -> String?, onCheckTasks: @escaping () -> Void,
        planBlocker: @escaping (TaskSourceItem, String?, Bool) -> String?,
        bots: [BotSummary], startsCollapsed: Bool = false,
        projectOf: @escaping (TaskSourceItem) -> String? = { _ in nil },
        onPlan: @escaping (TaskSourceItem, String?, String?) -> Void, onHide: @escaping (TaskSourceItem) -> Void,
        onShow: @escaping (TaskSourceItem) -> Void, onChooseSources: @escaping () -> Void,
        onShowEveryProject: @escaping () -> Void
    ) {
        self.title = title
        self.place = place
        self.groups = groups
        self.hidden = hidden
        self.loadState = loadState
        self.hasSources = hasSources
        self.planning = planning
        self.isRetry = isRetry
        self.retryReason = retryReason
        self.onCheckTasks = onCheckTasks
        self.planBlocker = planBlocker
        self.bots = bots
        self.projectOf = projectOf
        self.onPlan = onPlan
        self.onHide = onHide
        self.onShow = onShow
        self.onChooseSources = onChooseSources
        self.onShowEveryProject = onShowEveryProject
        _isCollapsed = State(initialValue: startsCollapsed)
    }

    private var items: [TaskSourceItem] { groups.flatMap(\.items) }
    private var isLoading: Bool { loadState == .loading || loadState == .idle }

    var body: some View {
        ScrollView {
            // Rows must be children of the scroll view's lazy stack, not nested
            // in a layout container that has to measure an entire project.
            LazyVStack(alignment: .leading, spacing: 0) {
                if place.projectID != nil {
                    Button("Show every project", action: onShowEveryProject)
                        .buttonStyle(.dockLink)
                        .dockFont(.metadata)
                        .help("Clear the project filter")
                }
                header.dockPadding(.top, 16)
                if !isCollapsed {
                    Spacer(minLength: 0).frame(height: 16)
                    content
                }
            }
            .dockPadding(.bottom, 40)
            .taskReadingColumn()
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.dockEase(duration: 0.18)) { isCollapsed.toggle() }
            } label: {
                HStack(spacing: 7) {
                    DockIcon(isCollapsed ? .caretRight : .caretDown, size: 9, color: Color.dockMetadataText)
                        .frame(width: 10)
                    DockIcon(.tray, size: 14, color: Color.dockMetadataText)
                    Text(title)
                        .dockFont(.navigation, weight: .semibold)
                        .foregroundStyle(Color.dockPrimaryText)
                    if !items.isEmpty {
                        Text("\(items.count)")
                            .dockFont(.compactStatus)
                            .foregroundStyle(Color.dockMetadataText)
                            .monospacedDigit()
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .help(isCollapsed ? "Show suggestions" : "Hide suggestions")
            .accessibilityLabel("\(title), \(items.count) to plan")
            // A fixed slot, so the spinner never moves the row.
            DockLoadingIndicator()
                .controlSize(.mini)
                .opacity(hasSources && loadState == .loading && !items.isEmpty ? 1 : 0)
                .frame(width: 14)
            Spacer(minLength: 8)
            if !isCollapsed, !items.isEmpty { filterPicker }
        }
    }

    @ViewBuilder private var filterPicker: some View {
        let options = place.filters.compactMap { option -> (TaskSourceFilter, String)? in
            let count = items.filter(option.matches).count
            // A reason with nothing in it is noise; keep All and the current choice.
            guard option == .all || option == filter || count > 0 else { return nil }
            return (option, "\(option.title) \(count)")
        }
        if options.count > 2 || filter != .all {
            DockMenu(outlined: true) {
                ForEach(options, id: \.0) { option in
                    DockMenuCheckRow(title: option.1, isSelected: filter == option.0) { filter = option.0 }
                }
            } label: {
                HStack(spacing: DockSpacing.tight) {
                    DockIcon(.caretDown, size: 10)
                    Text(filter.title)
                }
            }
            .dockButtonSize(.compact)
            .fixedSize()
            .help("Filter by why it involves you. \(filter.title): \(filter.help)")
        }
    }

    @ViewBuilder private var content: some View {
        if !hasSources {
            line("No suggestion sources are connected.", action: ("Choose sources", onChooseSources))
        } else {
            if case .failed(let message, let stale) = loadState {
                HStack(alignment: .top, spacing: 8) {
                    DockIcon(.warning)
                    Text(stale ? "Some suggestions are from the last successful read. \(message)" : message)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .dockFont(.metadata)
                .foregroundStyle(Color.dockWarning)
                .frame(maxWidth: .infinity, alignment: .leading)
                .dockCard(padding: 10)
                .dockPadding(.bottom, 8)
            }
            if items.isEmpty, isLoading {
                HStack(spacing: 8) {
                    DockLoadingIndicator().controlSize(.small)
                    Text("Reading sources…")
                }
                .dockFont(.metadata)
                .foregroundStyle(Color.dockMetadataText)
            } else if items.isEmpty {
                if case .failed = loadState {
                } else {
                    line(
                        place.projectID == nil
                            ? "Nothing from your tools is waiting to be planned."
                            : "Nothing open in this project involves you.")
                }
            } else {
                let visible = visibleEntries
                if visible.isEmpty {
                    line("Nothing \(filter.title.lowercased()) here.")
                } else {
                    ForEach(visible) { entry in
                        switch entry {
                        case .heading(let projectID, let title, let count, let followsItems):
                            groupHeader(projectID: projectID, title: title, count: count)
                                .dockPadding(.top, followsItems ? DockSpacing.group : 0)
                        case .item(let item, let projectID):
                            row(item, projectID: projectID, isHidden: false)
                        }
                    }
                }
            }
            hiddenFooter
        }
    }

    private enum Entry: Identifiable {
        enum ID: Hashable {
            case heading(String?)
            case item(String)
        }

        case heading(projectID: String?, title: String, count: Int, followsItems: Bool)
        case item(TaskSourceItem, projectID: String?)

        var id: ID {
            switch self {
            case .heading(let projectID, _, _, _): .heading(projectID)
            case .item(let item, _): .item(item.id)
            }
        }
    }

    // Flatten the data, not the views: ForEach has exactly one lazy child per entry.
    private var visibleEntries: [Entry] {
        var entries: [Entry] = []
        for group in groups {
            let matching = group.items.filter(filter.matches)
            guard !matching.isEmpty else { continue }
            if place.projectID == nil {
                let followsItems = if case .item? = entries.last { true } else { false }
                entries.append(
                    .heading(
                        projectID: group.projectID, title: group.title, count: matching.count,
                        followsItems: followsItems))
                guard expandedProjects.contains(group.projectID) else { continue }
            }
            entries.append(contentsOf: matching.map { .item($0, projectID: group.projectID) })
        }
        return entries
    }

    private func groupHeader(projectID: String?, title: String, count: Int) -> some View {
        let expanded = expandedProjects.contains(projectID)
        return Button {
            if expanded { expandedProjects.remove(projectID) } else { expandedProjects.insert(projectID) }
        } label: {
            HStack(spacing: 6) {
                DockIcon(expanded ? .caretDown : .caretRight, size: 9, color: Color.dockMetadataText)
                DockIcon(
                    projectID == nil ? .folderDashed : .folder, size: 15,
                    color: projectID.map { TaskAccent.project($0).color } ?? Color.dockMetadataText)
                Text(title)
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(Color.dockSecondaryText)
                Text("\(count)")
                    .dockFont(.compactStatus).monospacedDigit()
                    .foregroundStyle(Color.dockMetadataText)
            }
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .accessibilityLabel("\(title), \(count) suggestions")
        .accessibilityValue(expanded ? "Expanded" : "Collapsed")
        .help(expanded ? "Collapse \(title)" : "Expand \(title)")
    }

    private func row(_ item: TaskSourceItem, projectID: String?, isHidden: Bool) -> some View {
        TaskSourceRow(
            item: item, projectID: projectID, isPlanning: planning.contains(item.id), isRetry: isRetry(item),
            retryReason: retryReason(item), onCheckTasks: onCheckTasks,
            planBlocker: planBlocker, bots: bots,
            isHidden: isHidden, onPlan: onPlan, onHide: { onHide(item) }, onShow: { onShow(item) })
    }

    @ViewBuilder private var hiddenFooter: some View {
        if !hidden.isEmpty {
            Button(showsHidden ? "Hide the hidden items" : "Hidden (\(hidden.count))") {
                withAnimation(.dockEase(duration: 0.18)) { showsHidden.toggle() }
            }
            .buttonStyle(.dockLink)
            .dockFont(.metadata)
            .help(showsHidden ? "Collapse the hidden items" : "Items you hid. Show one to put it back.")
            .dockPadding(.top, 10)
            if showsHidden {
                ForEach(hidden) { item in
                    row(item, projectID: place.projectID ?? projectOf(item), isHidden: true)
                }
            }
        }
    }

    private func line(_ text: String, action: (String, () -> Void)? = nil) -> some View {
        HStack(spacing: 10) {
            Text(text)
                .dockFont(size: 12)
                .foregroundStyle(Color.dockSecondaryText)
            if let action {
                Button(action.0, action: action.1).buttonStyle(.dockLink).dockFont(size: 12)
            }
        }
    }
}

extension TaskSuggestionPlace {
    var projectID: String? {
        if case .project(let id) = self { return id }
        return nil
    }
}

/// The Tasks header's Sources button and its settings popover.
struct TaskSourcesButton: View {
    @Environment(\.dockWorkspaceScale) private var workspaceScale

    let githubEnabled: Bool
    let viewer: String?
    let githubState: TaskSourceModel.LoadState
    var githubSearchLimitReached = false
    var githubCoolingDown = false
    @Binding var isPresented: Bool
    let onToggle: (Bool) -> Void
    let onRefresh: () -> Void
    let onEditToken: (TaskSourceKind) -> Void
    var providerModel: TaskSourceModel? = nil

    private var needsAttention: Bool {
        githubState.isFailure || providerModel?.providers.values.contains { $0.state.isFailure } == true
    }

    private var sources: [TaskSourceKind] { [.github] + TaskSourceModel.externalSources }

    func isSourceActive(_ source: TaskSourceKind) -> Bool {
        if source == .github { return githubEnabled && viewer != nil }
        return providerModel?.providers[source]?.connected == true
    }

    private var sourceAccessibilityStatus: String {
        var statuses = sources.map { source in
            isSourceActive(source) ? "\(source.title) active" : "\(source.title) inactive"
        }
        if needsAttention { statuses.append("Needs attention") }
        return statuses.joined(separator: ", ")
    }

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 4) {
                ForEach(sources) { source in
                    TaskSourceLogo(
                        kind: source, isOn: isSourceActive(source),
                        size: DockWorkspaceScale.points(13, scale: workspaceScale), tiled: false)
                }
            }
            .overlay(alignment: .topTrailing) {
                if needsAttention {
                    Circle().fill(Color.dockWarning).frame(width: 6, height: 6).offset(x: 5, y: -3)
                }
            }
        }
        .buttonStyle(.dockSecondary)
        .help(
            needsAttention
                ? "A suggestion source needs attention."
                : "Manage suggestion sources"
        )
        .accessibilityLabel("Sources")
        .accessibilityValue(sourceAccessibilityStatus)
        .dockPopover(isPresented: $isPresented, arrowEdge: .bottom) {
            TaskSourceSettings(
                githubEnabled: githubEnabled, viewer: viewer, githubState: githubState,
                githubSearchLimitReached: githubSearchLimitReached, githubCoolingDown: githubCoolingDown,
                warns: needsAttention,
                onToggle: onToggle, onRefresh: onRefresh,
                onEditToken: { source in
                    isPresented = false
                    onEditToken(source)
                }, providerModel: providerModel)
        }
    }
}

/// A tool's own logo in its real colors on a neutral tile. GitHub's mark is monochrome and follows
/// the theme's ink, as on github.com. Off tools are shown desaturated.
struct TaskSourceLogo: View {
    let kind: TaskSourceKind
    let isOn: Bool
    var size: CGFloat = 28
    /// Off for inline use beside text, where a tile would read as a button.
    var tiled = true

    var body: some View {
        Group {
            if let image = ProviderMark.image(named: logo) {
                Image(nsImage: image)
                    .resizable()
                    .renderingMode(image.isTemplate ? .template : .original)
                    .interpolation(.high)
                    .scaledToFit()
                    .foregroundStyle(Color.dockPrimaryText)
            } else {
                Text(kind.title.prefix(1)).dockFont(.metadata, weight: .semibold)
            }
        }
        .frame(width: tiled ? size * 0.62 : size, height: tiled ? size * 0.62 : size)
        .saturation(isOn ? 1 : 0)
        .opacity(isOn ? 1 : 0.45)
        .frame(width: size, height: size)
        .modifier(LogoTile(tiled: tiled, radius: size * 0.26))
        .accessibilityHidden(true)
    }

    private var logo: String {
        switch kind {
        case .github: "github"
        case .gitlab: "gitlab-color"
        case .jira: "jira-color"
        case .asana: "asana-color"
        case .clickUp: "clickup-color"
        }
    }
}

private struct LogoTile: ViewModifier {
    let tiled: Bool
    let radius: CGFloat

    func body(content: Content) -> some View {
        if tiled { content.dockWell(radius: radius) } else { content }
    }
}

/// One issue, pull request or merge request with its plan action.
struct TaskSourceRow: View {
    @Environment(\.openGitHubItem) private var openGitHubItem
    @Environment(\.openURL) private var openURL
    @Environment(\.dockWorkspaceScale) private var workspaceScale

    let item: TaskSourceItem
    let projectID: String?
    let isPlanning: Bool
    let isRetry: Bool
    let retryReason: String?
    let onCheckTasks: () -> Void
    let planBlocker: (TaskSourceItem, String?, Bool) -> String?
    let bots: [BotSummary]
    /// Rows listed under Hidden offer Show instead of Plan.
    let isHidden: Bool
    let onPlan: (TaskSourceItem, String?, String?) -> Void
    let onHide: () -> Void
    let onShow: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            // Every item here is open (finished ones are never suggested), so it takes the open color.
            DockIcon(item.isPullRequest ? .gitPullRequest : .record, size: 13, color: Color.dockSuccess)
                .help(
                    item.isPullRequest ? "Open pull request" : "Open issue"
                )
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 2 }
            VStack(alignment: .leading, spacing: 4) {
                titleLink
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                DockChipFlow(spacing: 6) {
                    // Source pill: which tool this comes from, matching the pill on planned tasks.
                    HStack(spacing: 4) {
                        TaskSourceLogo(kind: item.kind, isOn: true, size: 11, tiled: false)
                        Text(item.reference).monospacedDigit()
                    }
                    .dockPill()
                    .help("From \(item.kind.title): \(item.reference)")
                    if let status = item.providerStatus {
                        Text(verbatim: status.title)
                            .dockFont(.compactStatus, weight: .semibold)
                            .foregroundStyle(Color.dockPrimaryText)
                            .dockPill(tint: status.category.tint, emphasized: status.category != .todo)
                            .help(
                                item.kind == .asana
                                    ? "Asana section or completion state" : "Status in \(item.kind.title)")
                    }
                    Text(item.reason.title)
                        .dockFont(.compactStatus, weight: .semibold)
                        .foregroundStyle(TaskAccent.reason(item.reason).color)
                        .dockPill(tint: TaskAccent.reason(item.reason).color)
                        .help("\(item.reason.help) in \(item.kind.title)")

                    if let updated = item.updatedAt {
                        Text("updated \(updated.formatted(.relative(presentation: .named)))")
                            .help(
                                "Last activity in \(item.kind.title): \(updated.formatted(date: .abbreviated, time: .shortened))"
                            )
                    }
                    ForEach(item.labels.prefix(2), id: \.self) { label in
                        DockMetadataPill(text: label, colorHex: item.labelColors[label], compact: true)
                            .help("GitHub label")
                    }
                }
                .dockFont(.metadata)
                .foregroundStyle(Color.dockMetadataText)
                .lineLimit(1)
                if let retryReason, !isHidden {
                    Text("\(retryReason) The previous Plan may have created a task.")
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockSecondaryText)
                    Button("Check All tasks", action: onCheckTasks)
                        .buttonStyle(.dockLink)
                        .dockFont(.metadata)
                }
            }
            Spacer(minLength: 8)
            actions
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
        }
        .dockPadding(.vertical, 10)
        .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }
    }

    @ViewBuilder private var titleLink: some View {
        if let reference = GitHubMarkdownLink.reference(for: item.url) {
            Button(item.title) { openGitHubItem(reference) }
                .buttonStyle(.dockLink)
                .help(item.isPullRequest ? "Open pull request details in Herm" : "Open issue details in Herm")
        } else {
            Link(item.title, destination: item.url)
                .buttonStyle(.dockLink)
        }
    }

    var actions: some View {
        HStack(spacing: DockSpacing.control) {
            planAction
            if item.kind == .github || (!isHidden && !isPlanning) { moreActions }
        }
        .dockButtonSize(.compact)
        .fixedSize()
    }

    @ViewBuilder private var planAction: some View {
        if isHidden {
            Button("Show", action: onShow)
                .buttonStyle(.dockSecondary)
                .help("Put this back in the list")
        } else if isPlanning {
            HStack(spacing: 6) {
                DockLoadingIndicator().controlSize(.mini)
                Text("Planning…")
            }
            .dockFont(.metadata)
            .foregroundStyle(Color.dockMetadataText)
        } else {
            HStack(spacing: DockSpacing.micro) {
                let blocker = planBlocker(item, projectID, false)
                Button(isRetry ? "Retry Plan" : "Create task") { onPlan(item, projectID, nil) }
                    .buttonStyle(.dockPrimary)
                    .disabled(blocker != nil)
                    .help(blocker ?? createHelp)
                if !isRetry, !bots.isEmpty, planBlocker(item, projectID, true) == nil {
                    assignMenu
                }
            }
        }
    }

    private var assignMenu: some View {
        DockMenu(outlined: true) {
            DockMenuSection("Create and assign") {
                ForEach(bots) { bot in
                    Button {
                        onPlan(item, projectID, bot.id)
                    } label: {
                        HStack(spacing: DockSpacing.control) {
                            BotMenuAvatar(bot: bot)
                            Text(bot.name)
                        }
                    }
                }
            }
        } label: {
            DockIcon(.caretDown, size: 8)
        }
        .dockIconOnlyAction()
        .help("Create a task and assign it to a Bot")
        .accessibilityLabel("Create and assign \(item.reference)")
    }

    private var moreActions: some View {
        DockMenu {
            if item.kind == .github {
                Button {
                    openURL(item.url)
                } label: {
                    DockIconLabel("Open on GitHub", icon: .arrowSquareOut)
                }
            }
            if !isHidden && !isPlanning {
                Button(action: onHide) {
                    HStack(spacing: DockSpacing.tight) {
                        DockIcon(.x, size: 11)
                            .frame(width: DockWorkspaceScale.points(DockIconLabel.iconSize, scale: workspaceScale))
                        Text("Hide suggestion")
                    }
                }
                .help("It comes back if you're later assigned or asked to review it.")
            }
        } label: {
            DockIconButtonLabel(icon: .dotsThree, hasBackground: false)
        }
        .help("More suggestion actions")
        .accessibilityLabel("More actions for \(item.reference)")
    }

    private var createHelp: String {
        isRetry ? "Repeat the original project and Bot choice." : "Create a Kanban task without starting a Bot."
    }
}

struct TaskSourceSettings: View {
    let githubEnabled: Bool
    let viewer: String?
    let githubState: TaskSourceModel.LoadState
    let githubSearchLimitReached: Bool
    let githubCoolingDown: Bool
    let warns: Bool
    let onToggle: (Bool) -> Void
    let onRefresh: () -> Void
    let onEditToken: (TaskSourceKind) -> Void
    let providerModel: TaskSourceModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Suggestion sources")
                .dockFont(.rowTitle)
                .foregroundStyle(Color.dockPrimaryText)
            Text("Choose what appears in To plan. Nothing becomes a task until you plan it.")
                .dockFont(.metadata)
                .foregroundStyle(Color.dockMetadataText)
                .fixedSize(horizontal: false, vertical: true)
                .dockPadding(.top, 2)
                .dockPadding(.bottom, DockSpacing.control)
            githubRow
            if githubEnabled || providerModel?.hasExternalAccounts == true {
                VStack(alignment: .leading, spacing: DockSpacing.micro) {
                    if case .failed(let message, let stale) = githubState {
                        Text(message).foregroundStyle(Color.dockWarning)
                        if stale { Text("Suggestions may be incomplete or out of date.") }
                    }
                    if githubEnabled && githubSearchLimitReached {
                        Text(
                            "Automatic searches show up to 300 recent matches per search. Refresh to check up to 1,000."
                        )
                        .foregroundStyle(Color.dockMetadataText)
                    }
                    Button(refreshTitle, action: onRefresh)
                        .buttonStyle(.dockSecondary)
                        .disabled(githubState == .loading || (githubCoolingDown && !canRefreshOtherSources))
                }
                .dockFont(.metadata)
                .fixedSize(horizontal: false, vertical: true)
                .dockPadding(.leading, 32)
            }
            if let providerModel {
                Divider().dockPadding(.vertical, DockSpacing.control)
                TaskProviderAccountSettings(model: providerModel, onEditToken: onEditToken)
            }
        }
        .dockButtonSize(.inline)
        .dockPadding(DockSpacing.group)
        .frame(width: 380)
    }

    private var githubRow: some View {
        HStack(alignment: .center, spacing: DockSpacing.control) {
            TaskSourceLogo(kind: .github, isOn: githubEnabled, size: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text("GitHub")
                    .dockFont(.metadata, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                Text(githubDetail)
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockMetadataText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle(isOn: Binding(get: { githubEnabled }, set: onToggle)) { EmptyView() }
                .toggleStyle(.dockSwitch)
                .controlSize(.small)
                .accessibilityLabel("Use GitHub in Tasks")
                .help(githubEnabled ? "Stop reading GitHub in Tasks" : "Read GitHub issues and pull requests")
        }
        .dockPadding(.vertical, 6)
    }

    private var refreshTitle: String {
        if githubState == .loading { return "Refreshing…" }
        if githubCoolingDown {
            return canRefreshOtherSources ? "Refresh other sources" : "Waiting for GitHub…"
        }
        return warns ? "Retry sources" : "Refresh suggestions"
    }

    private var canRefreshOtherSources: Bool { providerModel?.hasExternalAccounts == true }

    private var githubDetail: String {
        guard githubEnabled else { return "Off for this gateway" }
        return viewer.map { "Read-only · @\($0)" } ?? "Read-only issues and pull requests"
    }
}
