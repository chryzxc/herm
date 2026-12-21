import Combine
import SwiftUI

struct ScheduleKey: Hashable {
    let profile: String
    let job: String
}

enum ScheduleScope: Hashable {
    case everyone, bots
    case profile(String)
    func includes(_ id: String) -> Bool {
        switch self {
        case .everyone: true
        case .bots: id != "default"
        case .profile(let profile): id == profile
        }
    }
}

enum ScheduleState: String, CaseIterable, Identifiable {
    case all = "All"
    case active = "Active"
    case overdue = "Overdue"
    case paused = "Paused"
    case failed = "Last run failed"

    @MainActor func includes(_ item: ScheduleItem) -> Bool {
        if self == .failed {
            return AutomationWorkspaceRowPresentation.make(job: item.job, latestRun: item.runs.first).result == .failed
        }
        return self == .all || self == item.state
    }

    var id: String { rawValue }
    @MainActor static func classify(_ job: CronSummary, now: Date) -> Self {
        guard job.enabled else { return .paused }
        return AutomationWorkspaceRowPresentation.isOverdue(job, now: now) ? .overdue : .active
    }
}

struct ScheduleItem: Identifiable {
    let id: ScheduleKey
    let owner: String
    let job: CronSummary
    let state: ScheduleState
    let runs: [CronRunSummary]
    let next: Date?
    func matches(_ query: String) -> Bool {
        query.isEmpty || [owner, job.name, job.id].contains { $0.localizedCaseInsensitiveContains(query) }
    }
}

/// Each model holds one profile's history, confirmations, in-flight requests and capabilities.
/// Never merge its raw job IDs into the primary control center.
@MainActor final class AutomationInventory: ObservableObject {
    private(set) var contexts: [String: ControlCenterModel] = [:]
    private var rootObserver: AnyCancellable?
    private var observers: [String: AnyCancellable] = [:]
    @Published private(set) var loading = false
    private var generation = UUID()
    func load(_ profiles: [String], root: ControlCenterModel) async {
        if rootObserver == nil {
            rootObserver = Publishers.MergeMany([
                root.$cronJobs.map { _ in () }.eraseToAnyPublisher(),
                root.$cronRuns.map { _ in () }.eraseToAnyPublisher(),
                root.$cronRunsByJob.map { _ in () }.eraseToAnyPublisher(),
                root.$projectionRefreshStates.map { _ in () }.eraseToAnyPublisher(),
                root.$requestedAutomationDidNavigate.map { _ in () }.eraseToAnyPublisher(),
                root.$requestedAutomationJobID.map { _ in () }.eraseToAnyPublisher(),
                root.$isRefreshing.map { _ in () }.eraseToAnyPublisher(),
            ]).sink { [weak self] _ in self?.objectWillChange.send() }
        }
        let token = UUID()
        generation = token
        let secondary = profiles.filter { $0 != (root.routineProfileID ?? "default") }
        loading = true
        defer { if token == generation { loading = false } }
        contexts = contexts.filter { secondary.contains($0.key) }
        observers = observers.filter { secondary.contains($0.key) }
        guard let rpc = root.rpc else { return }
        for id in secondary {
            if contexts[id] == nil {
                let model = ControlCenterModel(rpc: rpc, capabilities: root.capabilities)
                model.routineProfileID = id
                model.automationOnly = true
                contexts[id] = model
                observers[id] = model.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
            }
            contexts[id]?.capabilities = root.capabilities
        }
        // Bound concurrent gateway reads. Only the selected job requests detailed history.
        for offset in stride(from: 0, to: secondary.count, by: 3) {
            guard !Task.isCancelled, token == generation else { return }
            let batch = secondary.dropFirst(offset).prefix(3).compactMap { contexts[$0] }
            await withTaskGroup(of: Void.self) { group in
                for model in batch {
                    group.addTask { await Self.loadProfile(model) }
                }
            }
        }
    }
    private static func loadProfile(_ model: ControlCenterModel) async {
        await model.refreshRoutineInventory(profileID: model.routineProfileID)
        if !Task.isCancelled, !model.cronJobs.isEmpty { model.refreshCronRuns() }
    }
}

struct AutomationWorkspaceView: View {
    let control: ControlCenterModel
    @State private var binding: String?
    var bots: [BotSummary] = []
    var avatarImages: [String: Data] = [:]
    var gatewayPicker: GatewayPagePicker?
    var gatewayName: String?
    var body: some View {
        AutomationBoard(
            control: control, bots: bots, avatarImages: avatarImages, gatewayPicker: gatewayPicker,
            gatewayName: gatewayName
        )
        .id(binding ?? "\(control.clientBindingGeneration)/\(control.routineProfileID ?? "default")")
        .onReceive(control.$routineProfileID) { profile in
            binding = "\(control.clientBindingGeneration)/\(profile ?? "default")"
        }
    }
}

extension EnvironmentValues {
    @Entry var automationWorkflowKey: ScheduleKey? = nil
    @Entry var visitAutomation: (ScheduleKey?) -> Void = { _ in }
}

private struct AutomationBoard: View {
    @Environment(\.automationWorkflowKey) private var workflow
    @Environment(\.visitAutomation) private var visitAutomation
    @Environment(\.dockHostVisible) private var visible
    let control: ControlCenterModel
    let bots: [BotSummary]
    let avatarImages: [String: Data]
    let gatewayPicker: GatewayPagePicker?
    let gatewayName: String?
    @StateObject private var inventory = AutomationInventory()
    @State private var scope = ScheduleScope.everyone
    @State private var status = ScheduleState.all
    @State private var query = ""
    @State private var selection: ScheduleKey?
    @State private var creating = false
    @State private var revision = UUID()
    @State private var sortByName = false
    private var primary: String { control.routineProfileID ?? "default" }
    private var profiles: [String] {
        ["default"] + Set(bots.filter { !$0.isDefault }.map(\.id) + [primary]).subtracting(["default"]).sorted()
    }
    private func name(_ id: String) -> String {
        id == "default" ? "Main agent" : bots.first { $0.id == id }?.name ?? id
    }
    private func context(_ id: String) -> ControlCenterModel? { id == primary ? control : inventory.contexts[id] }
    private var items: [ScheduleItem] {
        let now = Date()
        return profiles.flatMap { id -> [ScheduleItem] in
            guard let model = context(id) else { return [] }
            let feed = Dictionary(grouping: model.cronRuns, by: \.jobID)
            return model.cronJobs.map { job in
                ScheduleItem(
                    id: ScheduleKey(profile: id, job: job.id), owner: name(id), job: job,
                    state: ScheduleState.classify(job, now: now),
                    runs: model.cronRunsByJob[job.id] ?? feed[job.id] ?? [],
                    next: job.enabled ? job.nextRun.flatMap(HumanDateFormatting.date) : nil)
            }
        }
    }
    private var failures: [String] {
        profiles.filter { scope.includes($0) && context($0)?.refreshState(for: "cron.jobs")?.error != nil }
    }
    private func refresh() {
        revision = UUID()
        control.refresh()
        control.refreshCronRuns()
    }
    private func reveal(_ id: String, profile: String?) {
        let key = ScheduleKey(profile: profile ?? "default", job: id)
        if !scope.includes(key.profile) { scope = .everyone }
        status = .all
        query = ""
        selection = key
        if workflow != nil { visitAutomation(nil) }
    }
    private func navigate() {
        guard control.requestedAutomationDidNavigate, let id = control.requestedAutomationJobID,
            control.requestedAutomationMatchesInventory()
        else { return }
        reveal(id, profile: control.routineProfileID)
        control.requestedAutomationJobID = nil
        control.requestedAutomationOwner = nil
        control.requestedAutomationDidNavigate = false
    }
    private var preferred: String? {
        guard case .profile(let id) = scope else { return nil }
        return id == "default" ? bots.first(where: \.isDefault)?.id ?? id : id
    }
    var body: some View {
        let all = items
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let scoped = all.filter { scope.includes($0.id.profile) && $0.matches(term) }
        let rows = scoped.filter { status.includes($0) }.sorted { lhs, rhs in
            if !sortByName && lhs.next != rhs.next {
                return (lhs.next ?? .distantFuture) < (rhs.next ?? .distantFuture)
            }
            return lhs.job.name.localizedStandardCompare(rhs.job.name) == .orderedAscending
        }
        return VStack(spacing: 0) {
            DockPageHeader(
                title: "Automation",
                subtitle: gatewayName.map { "Schedules on \($0)" } ?? "Recurring work across profiles",
                onRefresh: refresh, isRefreshing: inventory.loading || control.isRefreshing, windowBottomPadding: 0
            ) {
                gatewayPicker
                Button {
                    creating = true
                } label: {
                    DockIconLabel("New automation", icon: .plus)
                }.buttonStyle(.dockPrimary).disabled(!control.cronControlAvailable)
            }
            GeometryReader { geo in
                if let workflow {
                    if let item = all.first(where: { $0.id == workflow }) {
                        AutomationWorkflowView(item: item).id(workflow)
                    } else if inventory.loading || control.isRefreshing {
                        DockLoadingState(title: "Loading workflow…")
                    } else {
                        DockEmptyState(title: "Automation unavailable", icon: .flowArrow) {
                            Button("All automations") { visitAutomation(nil) }.buttonStyle(.dockLink)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else if let current = rows.first(where: { $0.id == selection }) {
                    if AutomationWorkspaceLayout.usesPersistentInspector(width: geo.size.width) {
                        DockWorkspaceSplit(
                            leading: GeometryReader { pane in
                                overview(rows, scoped: scoped, all: all, width: pane.size.width, current: current.id)
                            }, trailing: detail(current, compact: false),
                            initialLeadingWidth: geo.size.width - 480,
                            minimumLeadingWidth: max(540, geo.size.width - 620 - DockLayout.paneDivider),
                            minimumTrailingWidth: 410)
                    } else {
                        detail(current, compact: true)
                    }
                } else {
                    overview(rows, scoped: scoped, all: all, width: geo.size.width, current: nil)
                }
            }
        }
        .background(Color.dockCanvas)
        .task(id: LoadKey(ids: profiles, revision: revision, visible: visible)) {
            guard visible else { return }
            if case .profile(let id) = scope, !profiles.contains(id) { scope = .everyone }
            await inventory.load(profiles, root: control)
        }
        .onChange(of: control.requestedAutomationDidNavigate, initial: true) { _, _ in navigate() }
        .onChange(of: control.requestedAutomationJobID) { _, _ in navigate() }
        .dockSheet(isPresented: $creating) {
            AutomationCreationSheet(control: control, bots: bots, avatarImages: avatarImages, preferredOwner: preferred)
            { id, profile in
                reveal(id, profile: profile)
                revision = UUID()
            }
        }
    }
    private struct LoadKey: Equatable {
        let ids: [String]
        let revision: UUID
        let visible: Bool
    }
    @ViewBuilder private func detail(_ item: ScheduleItem, compact: Bool) -> some View {
        if let model = context(item.id.profile) {
            AutomationSelectionView(
                control: model, selectedJobID: item.id.job, ownerName: item.owner,
                compact: compact, close: { selection = nil },
                showWorkflow: {
                    if compact { selection = nil }
                    visitAutomation(item.id)
                },
                integrate: { control.integrationDestination = $0 }
            ).id(item.id)
        }
    }
    private func overview(
        _ rows: [ScheduleItem], scoped: [ScheduleItem], all: [ScheduleItem], width: CGFloat, current: ScheduleKey?
    ) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: DockSpacing.control) {
                HStack(spacing: DockSpacing.control) {
                    if width >= 1000 {
                        DockSectionLabel(title: "Schedules", count: rows.count)
                        filters(scoped)
                        Spacer()
                    }
                    ownerPicker(all, width: width).layoutPriority(1)
                    DockSearchField(placeholder: "Name, owner or job ID", text: $query).frame(maxWidth: 280)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if width < 1000 {
                    ScrollView(.horizontal) { filters(scoped) }.fixedSize(horizontal: false, vertical: true)
                }
                if !failures.isEmpty && !rows.isEmpty {
                    let warning = "Couldn’t refresh " + failures.map(name).joined(separator: ", ")
                    HStack(spacing: DockSpacing.control) {
                        Text(warning).dockFont(.metadata).lineLimit(1).foregroundStyle(Color.dockWarning).help(warning)
                        Button("Retry", action: refresh).buttonStyle(.dockLink)
                            .disabled(inventory.loading || control.isRefreshing)
                    }
                }
            }.dockPadding(.horizontal, DockSpacing.section).dockPadding(.vertical, DockSpacing.group)
            if rows.isEmpty {
                emptySchedules(hasSchedules: !all.isEmpty)
                    .dockPadding(.horizontal, DockSpacing.section)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if width >= 860 { AutomationColumns(width: width, sortByName: $sortByName) }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { item in
                                let bot = bots.first {
                                    item.id.profile == "default" ? $0.isDefault : $0.id == item.id.profile
                                }
                                Button {
                                    selection = item.id
                                } label: {
                                    AutomationScheduleRow(
                                        item: item, width: width, bot: bot, avatar: bot.flatMap { avatarImages[$0.id] })
                                }.buttonStyle(.dockHover).background(
                                    current == item.id ? Color.dockSurface2 : Color.dockCanvas
                                )
                                .overlay(alignment: .leading) {
                                    if current == item.id { DockCategoryTone.automation.color.frame(width: 3) }
                                }
                                .accessibilityAddTraits(current == item.id ? .isSelected : []).id(item.id)
                            }
                        }
                    }.onChange(of: current, initial: true) { _, key in
                        guard let key else { return }
                        proxy.scrollTo(key)
                    }
                }
            }
        }
    }

    @ViewBuilder private func emptySchedules(hasSchedules: Bool) -> some View {
        if inventory.loading || control.isRefreshing {
            DockLoadingState(title: "Loading schedules…")
        } else if !failures.isEmpty {
            DockEmptyState(
                title: "Schedules unavailable",
                detail: "Couldn’t refresh " + failures.map(name).joined(separator: ", "),
                icon: .warning
            ) {
                Button("Retry", action: refresh).buttonStyle(.dockSecondary)
                if hasSchedules { clearFilters }
            }
        } else if hasSchedules {
            DockEmptyState(title: "No matching schedules", icon: .magnifyingGlass) { clearFilters }
        } else {
            DockEmptyState(
                title: "No automations",
                detail: control.cronControlAvailable ? "Choose New automation to schedule recurring work." : nil,
                icon: .flowArrow)
        }
    }

    private var clearFilters: some View {
        Button("Clear filters") {
            query = ""
            scope = .everyone
            status = .all
        }.buttonStyle(.dockLink)
    }
    private func filters(_ rows: [ScheduleItem]) -> some View {
        DockTabBar(
            options: ScheduleState.allCases, selection: $status,
            title: { state in
                let count = rows.count { state.includes($0) }
                return "\(state.rawValue) \(count)"
            })
    }
    private func ownerPicker(_ rows: [ScheduleItem], width: CGFloat) -> some View {
        let counts = Dictionary(grouping: rows, by: { $0.id.profile }).mapValues(\.count)
        let choices: [(value: ScheduleScope, title: String)] =
            [
                (.everyone, "Everyone (\(rows.count))"),
                (.bots, "All agents (\(rows.count - (counts["default"] ?? 0)))"),
            ]
            + profiles.map { id in
                (ScheduleScope.profile(id), "\(name(id)) (\(counts[id] ?? 0))")
            }
        let title = choices.first { $0.value == scope }?.title ?? "Everyone"
        return DockMenuPicker(title: title, selection: $scope, maxTitleWidth: width >= 860 ? 136 : 98, quietChip: true)
        {
            ForEach(choices.indices, id: \.self) { index in
                DockMenuOption(choices[index].title, value: choices[index].value)
            }
        }
        .accessibilityLabel("Filter by automation owner")
        .accessibilityValue(title)
        .help("Filter by automation owner")

    }
}
