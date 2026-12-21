import Combine
import SwiftUI

/// Keep transcript publications out of session filtering and grouping.
/// A bot's identity on a tile, shown only when several bots share the board.
struct SessionDashboardBot: Equatable {
    let summary: BotSummary
    let image: Data?
}

/// Owns the board projection so it is rebuilt once per snapshot or seen-state
/// change, and filtered once per search edit, instead of on every render.
@MainActor
final class SessionDashboardBoardModel: ObservableObject {
    private struct Presentation: Equatable, Sendable {
        let board: SessionDashboardBoard
        let visible: SessionDashboardVisibleRows
        let query: String
        let project: String?
    }

    @Published private var presentation: Presentation?
    var hasLoaded: Bool { presentation != nil }
    var board: SessionDashboardBoard { presentation?.board ?? SessionDashboardBoard() }
    var visible: SessionDashboardVisibleRows { presentation?.visible ?? SessionDashboardVisibleRows() }
    func resultsMatch(query: String, project: String?) -> Bool {
        guard let presentation else { return false }
        return presentation.query == query && presentation.project == project
            && self.query == query && self.project == project
    }

    private var latestBoard: SessionDashboardBoard?
    private var query = ""
    private var project: String?
    private var subscription: AnyCancellable?
    private var boardTask: Task<Void, Never>?
    private var filterTask: Task<Void, Never>?
    private static let synchronousRowLimit = 64

    private let tilesOnly: Bool

    init(sidebar: SessionNavSidebarModel, tilesOnly: Bool = false) {
        self.tilesOnly = tilesOnly
        rebuild(sidebar.snapshot)
        subscription = sidebar.$snapshot
            .removeDuplicates(by: SessionDashboardProjection.sameBoardInputs)
            .dropFirst()
            .sink { [weak self] in self?.rebuild($0) }
    }

    deinit {
        boardTask?.cancel()
        filterTask?.cancel()
    }

    func filter(query: String, project: String?) {
        guard query != self.query || project != self.project else { return }
        self.query = query
        self.project = project
        refilter()
    }

    private func rebuild(_ snapshot: SessionNavSidebarSnapshot) {
        let tilesOnly = tilesOnly
        rebuild(count: snapshot.unreadInventory.sessions.count) {
            SessionDashboardBoard(snapshot: snapshot, reusing: $0, tilesOnly: tilesOnly)
        }
    }

    init(gateway: SecondaryGatewayWorkspace) {
        tilesOnly = true
        rebuild(gateway)
        subscription = gateway.activityChanges
            .merge(with: gateway.model.sidebarSessionSeenStore.objectWillChange.map { _ in () })
            .debounce(for: .milliseconds(40), scheduler: DispatchQueue.main)
            .sink { [weak self, weak gateway] in
                if let gateway { self?.rebuild(gateway) }
            }
    }

    func rebuild(_ gateway: SecondaryGatewayWorkspace) {
        let input = SessionDashboardRemoteInput(gateway)
        rebuild(count: input.sessions.count) { SessionDashboardBoard(remote: input, reusing: $0) }
    }

    private func rebuild(
        count: Int, build: @escaping @Sendable (SessionDashboardBoard?) -> SessionDashboardBoard
    ) {
        boardTask?.cancel()
        if count <= Self.synchronousRowLimit {
            latestBoard = build(latestBoard)
            refilter()
            return
        }
        let previous = latestBoard
        boardTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) {
                build(previous)
            }
            let board = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled else { return }
            latestBoard = board
            refilter()
        }
    }

    private func refilter() {
        filterTask?.cancel()
        guard let board = latestBoard else { return }
        let query = query
        let project = project
        if board.rows.count <= Self.synchronousRowLimit {
            let next = Presentation(
                board: board, visible: board.visibleRows(query: query, project: project), query: query, project: project
            )
            if next != presentation { presentation = next }
            return
        }
        let previous = presentation
        filterTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { () -> Presentation? in
                let next = Presentation(
                    board: board, visible: board.visibleRows(query: query, project: project),
                    query: query, project: project)
                return next == previous ? nil : next
            }
            let next = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled else { return }
            if let next { presentation = next }
        }
    }
}

struct SessionDashboardList: View, Equatable {
    /// Not observed: the board is projected once per snapshot in `rebuild`, not on every render.
    enum Source: Equatable {
        case primary(SessionNavSidebarModel)
        case remote(SecondaryGatewayWorkspace)

        static func == (lhs: Self, rhs: Self) -> Bool {
            switch (lhs, rhs) {
            case (.primary(let a), .primary(let b)): a === b
            case (.remote(let a), .remote(let b)): a === b
            default: false
            }
        }
    }
    let source: Source
    private var gateway: SecondaryGatewayWorkspace? {
        if case .remote(let gateway) = source { return gateway }
        return nil
    }
    let selection: SessionDashboardSelection
    let isCurrent: Bool
    let onSelect: (HermesSession) -> Void
    let client: HermesRPCClientProtocol?
    let model: DockModel?
    let tileBots: [String: SessionDashboardBot]
    @State private var query = ""
    @State private var project: String?
    @State private var section: SessionDashboardSection?
    @State private var collapsed: Set<SessionDashboardSection> = []
    @StateObject private var projection: SessionDashboardBoardModel
    private var board: SessionDashboardBoard { projection.board }
    private var visible: SessionDashboardVisibleRows { projection.visible }
    private var style: DockThemePalette { DockThemePalette(theme: DockThemeRuntime.current) }
    private let displayedSections: [SessionDashboardSection] = [.attention, .review, .working]

    init(
        source: Source,
        selection: SessionDashboardSelection, isCurrent: Bool,
        onSelect: @escaping (HermesSession) -> Void, client: HermesRPCClientProtocol? = nil,
        model: DockModel? = nil, tileBots: [String: SessionDashboardBot] = [:], attentionVisit: UUID? = nil
    ) {
        self.source = source
        self.selection = selection
        self.isCurrent = isCurrent
        self.onSelect = onSelect
        self.client = client
        self.model = model
        self.tileBots = tileBots
        _section = State(initialValue: attentionVisit == nil ? nil : .attention)
        switch source {
        case .remote(let gateway):
            _projection = StateObject(wrappedValue: SessionDashboardBoardModel(gateway: gateway))
        case .primary(let sidebar):
            _projection = StateObject(wrappedValue: SessionDashboardBoardModel(sidebar: sidebar, tilesOnly: true))
        }
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.source == rhs.source
            && lhs.selection == rhs.selection && lhs.isCurrent == rhs.isCurrent
            && lhs.tileBots == rhs.tileBots
    }

    var body: some View {
        let counts = visible.counts
        let groups = displayedSections.filter { section == nil || $0 == section }
        let isEmpty = groups.allSatisfy { visible.members($0).isEmpty }
        return VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    searchField.frame(width: 240)
                    projectFilter
                    Spacer(minLength: 16)
                    statusFilter(counts).fixedSize()
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        searchField
                        projectFilter
                        Spacer(minLength: 0)
                    }
                    ScrollView(.horizontal) { statusFilter(counts) }
                        .scrollIndicators(.hidden)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .dockPadding(.horizontal, 20)
            .dockPadding(.vertical, 12)
            HoverPausingScrollView(pausesAllHitTesting: false) {
                if !projection.hasLoaded {
                    DockLoadingState(title: "Loading sessions…")
                } else if isEmpty {
                    emptyState
                }
                // One grid keeps every card in the same container. A card that changes
                // section is re-created in its new slot; a matched-geometry ghost of the
                // old one lingered with the old status.
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 320), spacing: 16, alignment: .top)],
                    alignment: .leading, spacing: 16
                ) {
                    ForEach(groups) { group in
                        let members = visible.members(group)
                        if !members.isEmpty {
                            Section {
                                if !collapsed.contains(group) {
                                    ForEach(members, id: \.session.scopedID) { row in
                                        sessionRow(row)
                                    }
                                }
                            } header: {
                                sectionHeader(group, members: members)
                            }
                        }
                    }
                }
                .dockPadding(.horizontal, 20)
                .dockPadding(.bottom, 20)
            }
        }
        .onChange(of: gateway?.projects) { _, _ in if let gateway { projection.rebuild(gateway) } }
        .onChange(of: gateway?.sidebarPrompts) { _, _ in if let gateway { projection.rebuild(gateway) } }
        .onChange(of: query) { _, value in projection.filter(query: value, project: project) }
        .onChange(of: project) { _, value in projection.filter(query: query, project: value) }
    }

    private func sectionHeader(_ group: SessionDashboardSection, members: [SessionDashboardRow]) -> some View {
        DockSectionHeader(
            title: group.rawValue, count: members.count,
            isExpanded: Binding(
                get: { !collapsed.contains(group) },
                set: { if $0 { collapsed.remove(group) } else { collapsed.insert(group) } }),
            style: style, titleRole: .navigation
        ) {
            Spacer(minLength: 0)
            if group == .review, let model {
                DockIconButton(icon: .checks, label: "Mark all as read", size: 24, style: style) {
                    guard projection.resultsMatch(query: query, project: project) else { return }
                    markRead(members.map(\.session), model: model)
                }
                .disabled(!isCurrent || !projection.resultsMatch(query: query, project: project))
                .help("Mark all as read")
            }
        }
    }

    private func markRead(_ sessions: [HermesSession], model: DockModel) {
        guard isCurrent else { return }
        if let gateway {
            gateway.markRead(sessions)
        } else {
            model.markSessionsRead(sessions, seenStore: model.sidebarSessionSeenStore, at: .now)
        }
    }

    private func sessionRow(_ row: SessionDashboardRow) -> some View {
        SessionDashboardCard(
            row: row, isCurrent: isCurrent, isLoadingSession: selection.isLoading,
            request: board.attention[row.id], activity: board.activity[row.id],
            profileID: board.profileScopeID, client: client,
            runtimeIDs: board.runtimeIDs[row.id] ?? [],
            isGatewayLive: board.live.contains(row.id) || board.remoteLive.contains(row.session.scopedID),
            onStopped: gateway?.refresh,
            model: model, bot: tileBots[row.session.profileID ?? "default"],
            onMarkRead: model.map { model in { markRead([row.session], model: model) } },
            onRespond: { onSelect(row.session) }
        )
        .equatable()
        .dockPauseHitTestingWhileScrolling()
    }

    private var searchField: some View {
        DockSearchField(placeholder: "Search sessions", text: $query)
            .frame(minWidth: 140, maxWidth: 320)
    }

    private var projectFilter: some View {
        DockMenuPicker(title: project ?? "All projects", selection: $project) {
            DockMenuOption("All projects", value: nil as String?)
            ForEach(board.projectNames, id: \.self) { name in
                DockMenuOption(name, value: Optional(name))
            }
        }
    }

    private func statusFilter(_ counts: [SessionDashboardSection: Int]) -> some View {
        DockSegmentedPicker(
            selection: $section,
            options: [(nil, "All \(displayedSections.reduce(0) { $0 + counts[$1, default: 0] })")]
                + displayedSections.map { group in
                    (Optional(group), counts[group].map { "\(group.rawValue) \($0)" } ?? group.rawValue)
                })
    }

    private var emptyState: some View {
        let filtered = !query.isEmpty || project != nil || section != nil
        return DockEmptyState(
            title: filtered ? "No matching chats" : "No active chats",
            detail: !isCurrent
                ? "Activity is not current. Refresh to retry."
                : filtered ? "Try another search, project or status." : "Find settled chats in the chat list."
        ) {
            if filtered {
                Button("Clear filters") {
                    query = ""
                    project = nil
                    section = nil
                }.buttonStyle(.dockSecondary)
            }
        }
        .dockPadding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}
