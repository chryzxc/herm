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

    init(sidebar: SessionNavSidebarModel) {
        rebuild(sidebar.snapshot)
        subscription = sidebar.$snapshot.dropFirst().sink { [weak self] in self?.rebuild($0) }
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
        boardTask?.cancel()
        let count =
            snapshot.inputs.sessions.count + snapshot.inputs.pinnedSessions.count
            + snapshot.allBotConversations.count + snapshot.inputs.activeSessions.count
        if count <= Self.synchronousRowLimit {
            latestBoard = SessionDashboardBoard(snapshot: snapshot, reusing: latestBoard)
            refilter()
            return
        }
        let previous = latestBoard
        boardTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) {
                SessionDashboardBoard(snapshot: snapshot, reusing: previous)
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
    let sidebar: SessionNavSidebarModel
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
        sidebar: SessionNavSidebarModel, selection: SessionDashboardSelection, isCurrent: Bool,
        onSelect: @escaping (HermesSession) -> Void, client: HermesRPCClientProtocol? = nil,
        model: DockModel? = nil, tileBots: [String: SessionDashboardBot] = [:], attentionVisit: UUID? = nil
    ) {
        self.sidebar = sidebar
        self.selection = selection
        self.isCurrent = isCurrent
        self.onSelect = onSelect
        self.client = client
        self.model = model
        self.tileBots = tileBots
        _section = State(initialValue: attentionVisit == nil ? nil : .attention)
        _projection = StateObject(wrappedValue: SessionDashboardBoardModel(sidebar: sidebar))
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sidebar === rhs.sidebar && lhs.selection == rhs.selection && lhs.isCurrent == rhs.isCurrent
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
            .dockPadding(.vertical, 16)
            HoverPausingScrollView(pausesAllHitTesting: false) {
                if !projection.hasLoaded {
                    DockLoadingState(title: "Loading sessions…")
                } else if isEmpty {
                    emptyState(
                        query.isEmpty && project == nil ? "No sessions to show" : "No matching sessions",
                        detail: isCurrent
                            ? "There are no chats needing attention, review, or in progress."
                            : "Activity is not current. Refresh to retry.")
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
        .onChange(of: query) { _, value in projection.filter(query: value, project: project) }
        .onChange(of: project) { _, value in projection.filter(query: query, project: value) }
    }

    private func sectionHeader(_ group: SessionDashboardSection, members: [SessionDashboardRow]) -> some View {
        DockSectionHeader(
            title: group.rawValue, count: members.count,
            isExpanded: Binding(
                get: { !collapsed.contains(group) },
                set: { if $0 { collapsed.remove(group) } else { collapsed.insert(group) } }),
            style: style
        ) {
            Spacer(minLength: 0)
            if group == .review, let model {
                DockIconButton(icon: .checks, label: "Mark all as read", size: 24, style: style) {
                    guard projection.resultsMatch(query: query, project: project) else { return }
                    model.markSessionsRead(members.map(\.session), at: .now)
                }
                .disabled(!projection.resultsMatch(query: query, project: project))
                .help("Mark all as read")
            }
        }
    }

    private func sessionRow(_ row: SessionDashboardRow) -> some View {
        SessionDashboardCard(
            row: row, isCurrent: isCurrent, isLoadingSession: selection.isLoading,
            request: board.attention[row.id], activity: board.activity[row.id],
            profileID: board.profileScopeID, client: client,
            runtimeIDs: board.runtimeIDs[row.id] ?? [],
            isGatewayLive: board.live.contains(row.id),
            model: model, bot: tileBots[row.session.profileID ?? "default"], onRespond: { onSelect(row.session) }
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
            options: [(nil, "All")]
                + displayedSections.map { group in
                    (Optional(group), counts[group].map { "\(group.rawValue) \($0)" } ?? group.rawValue)
                })
    }

    private func emptyState(_ title: String, detail: String) -> some View {
        DockEmptyState(title: title, detail: detail)
            .dockPadding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

}
