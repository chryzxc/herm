import SwiftUI

struct SessionSubagentJournalRequest: Equatable {
    var workerID: String?
    enum Page { case overview, activity, files }
    var page = Page.overview
    let id = UUID()
}

enum SessionSubagentJournalProjection {
    enum Group: Int, CaseIterable {
        case running, failed, blocked, waiting, notCurrent, cancelled, interrupted, finished

        var title: String {
            switch self {
            case .running: "Running"
            case .failed: "Failed"
            case .blocked: "Blocked"
            case .cancelled: "Cancelled"
            case .interrupted: "Interrupted"
            case .waiting: "Waiting"
            case .notCurrent: "Status not current"
            case .finished: "Finished"
            }
        }

        init(_ worker: HermesSubagent) {
            let status = worker.status.lowercased()
                .replacingOccurrences(of: "-", with: "_").replacingOccurrences(of: " ", with: "_")
            switch status {
            case "failed", "error": self = .failed
            case "blocked": self = .blocked
            case "cancelled", "canceled": self = .cancelled
            case "interrupted", "aborted": self = .interrupted
            case "queued", "pending", "waiting", "needs_approval", "needs_clarification": self = .waiting
            case "stale", "unknown", "not_current": self = .notCurrent
            default:
                if DockModel.canonicalAgentStatus(status) == "interrupted" {
                    self = .interrupted
                } else if DockModel.canonicalAgentStatus(status) == "error" {
                    self = .failed
                } else if AgentActivityPresentation.isActiveStatus(worker.status) {
                    self = .running
                } else {
                    self = DockModel.isTerminalAgentStatus(status) ? .finished : .notCurrent
                }
            }
        }
    }

    static func ordered(_ workers: [HermesSubagent]) -> [HermesSubagent] {
        Group.allCases.flatMap { group in workers.filter { Group($0) == group } }
    }

    static func title(_ worker: HermesSubagent) -> String {
        worker.name ?? worker.profileID ?? worker.role ?? worker.modelRoute
            ?? SessionTraceProjection.taskTitle(worker.goal)
    }

    static func preview(_ worker: HermesSubagent, title: String) -> String? {
        [worker.summary, worker.latestActivity, worker.goal].compactMap { $0 }
            .first { !$0.isEmpty && $0 != title && SessionTraceProjection.taskTitle($0) != title }
    }

    /// Keep the action legible without using a workstation’s directory prefix as its label.
    /// The original text is still available in the expanded entry.
    static func actionLabel(_ title: String) -> String {
        title.split(whereSeparator: \.isWhitespace).map { token in
            guard token.hasPrefix("/"), let name = token.split(separator: "/").last else { return String(token) }
            return String(name)
        }.joined(separator: " ")
    }

    static func matches(_ row: SessionTraceRow, search: String) -> Bool {
        [row.title, row.toolName, row.context, row.result, row.input, row.outcome]
            .contains { $0?.localizedCaseInsensitiveContains(search) == true }
    }

    struct History: Sendable {
        let workerRow: SessionTraceRow?
        let events: [SessionTraceRow]
        let linkedRows: Set<String>
        let currentEvent: SessionTraceRow?
        let earlierEvents: [SessionTraceRow]

        init(
            workerID: String, turns: [SessionTraceTurn], captured: [AgentActivity] = [],
            stored: [SessionTraceRow] = []
        ) {
            let id = "agent:" + workerID
            var worker: SessionTraceRow?
            var traced: [SessionTraceRow] = []
            for turn in turns.reversed() {
                if Task.isCancelled { break }
                if worker == nil { worker = turn.rows.first { $0.id == id } }
                traced.append(contentsOf: turn.rows.reversed().lazy.filter { $0.parentID == id && $0.kind != .model })
            }
            workerRow = worker
            linkedRows = Set(traced.map(\.id))
            let reported = captured.filter { $0.agentID == workerID }
            let calls = SessionTraceProjection.agentCalls(reported)
            let pairedIDs = Set(calls.map(\.id))
            let actions = calls.map { Self.tool($0, workerID: workerID) }
            let boundaries = reported.compactMap { event -> SessionTraceRow? in
                if let call = event.traceCallID, pairedIDs.contains(call),
                    event.kind == "subagent.tool" || event.kind == "subagent.tool.complete"
                {
                    return nil
                }
                let title: String
                let detail: String?
                switch event.kind {
                case "subagent.start": (title, detail) = ("Worker started", nil)
                case "subagent.tool", "subagent.tool.complete":
                    title =
                        event.toolName.map {
                            AgentActivityPresentation.toolActivityTitle(name: $0, context: event.text)
                        } ?? "Tool activity"
                    detail = event.text
                case "subagent.progress": (title, detail) = ("Progress update", event.text)
                case "subagent.thinking": (title, detail) = ("Thinking started", nil)
                case "subagent.thinking.complete": (title, detail) = ("Thinking finished", nil)
                case "subagent.complete": (title, detail) = ("Worker finished", nil)
                case "subagent.cancelled", "subagent.canceled": (title, detail) = ("Worker cancelled", event.text)
                case "subagent.interrupt", "subagent.interrupted": (title, detail) = ("Worker interrupted", event.text)
                case "subagent.error": (title, detail) = ("Worker reported an error", event.text)
                default: return nil
                }
                let timing = event.traceTiming ?? .unavailable
                return SessionTraceRow(
                    id: "event:" + event.id.uuidString, parentID: id, kind: .marker, title: title,
                    start: timing == .unavailable ? nil : event.timestamp, end: event.timestamp,
                    timing: timing, outcome: event.kind == "subagent.error" ? "Error" : "Reported activity",
                    result: detail, diff: event.diffPreview, toolName: event.toolName,
                    context: event.kind == "subagent.tool" ? event.text : nil)
            }
            var merged: [SessionTraceRow] = []
            var indexByID: [String: Int] = [:]
            for row in traced + stored + actions + boundaries {
                if let index = indexByID[row.id] {
                    if merged[index].input?.isEmpty != false { merged[index].input = row.input }
                    if merged[index].result?.isEmpty != false { merged[index].result = row.result }
                    if merged[index].diff?.isEmpty != false { merged[index].diff = row.diff }
                    if merged[index].context?.isEmpty != false { merged[index].context = row.context }
                } else {
                    indexByID[row.id] = merged.count
                    merged.append(row)
                }
            }
            let sorted = merged.sorted { ($0.start ?? $0.end ?? .distantPast) > ($1.start ?? $1.end ?? .distantPast) }
            events = sorted
            let current = sorted.first(where: \.active)
            currentEvent = current
            earlierEvents = current.map { row in sorted.filter { $0.id != row.id } } ?? sorted
        }

        static func tool(_ call: ActiveToolCall, workerID: String) -> SessionTraceRow {
            var owned = call
            owned.agentID = workerID
            let timing = call.traceTiming ?? .unavailable
            return SessionTraceRow(
                id: "tool:" + SessionTraceProjection.callKey(owned), parentID: "agent:" + workerID,
                kind: .tool, title: AgentActivityPresentation.toolActivityTitle(name: call.name, context: call.context),
                start: timing == .unavailable ? nil : call.startedAt, end: call.completedAt,
                duration: call.traceDuration, timing: timing, outcome: call.traceOutcome ?? "Reported activity",
                input: call.input, result: call.result, diff: call.diffPreview, toolName: call.name,
                context: call.context.isEmpty ? call.input : call.context)
        }

        func current(connected: Bool, worker: HermesSubagent) -> SessionTraceRow? {
            guard connected, Group(worker) == .running else { return nil }
            return currentEvent
        }
    }
}

struct SessionSubagentJournal: View {
    @Environment(\.dockHostVisible) private var hostVisible
    @Environment(\.isEnabled) private var uncovered
    @Environment(\.expandedReviewRouter) private var router
    @StateObject private var visibility = SessionTraceWindowVisibility()
    @StateObject private var trace = SessionTraceModel()
    let model: DockModel
    let request: SessionSubagentJournalRequest
    var botMode: BotModeModel?
    var allowsExpand = true
    let onViewTimeline: (String, String) -> Void
    @State private var selectedID: String?
    @State private var networkWidth: CGFloat?
    @GestureState private var dragWidth: CGFloat = 0
    @State private var openEvent: String?
    @State private var query = ""
    @State private var conversationKey: SessionSubagentArchive.Key?
    @State private var page = SessionSubagentJournalRequest.Page.overview
    private var showsActivity: Bool { page == .activity }
    @State private var showsBrief = false
    @State private var showsResult = false
    @State private var archive: (key: SessionSubagentArchive.Key, result: Result<SessionSubagentArchive.Page, Error>)?
    @State private var history: (key: HistoryKey, value: SessionSubagentJournalProjection.History)?
    @State private var reloadArchive = 0
    @State private var sheet = false
    @State private var layerID: UUID?
    private struct ArchiveRequest: Equatable {
        let key: SessionSubagentArchive.Key
        let attempt: Int
    }
    private struct HistoryOwner: Equatable {
        let session: String
        let generation: Int
        let worker: String
    }

    private struct HistoryKey: Equatable {
        let owner: HistoryOwner
        let revision: UInt64
        let page: UUID?
        let summary: String?
    }

    private var archiveKey: SessionSubagentArchive.Key? {
        guard let selected, let id = selected.childSessionID, !id.isEmpty, !model.currentSessionIDs.contains(id)
        else { return nil }
        return .init(
            owner: WorkspaceIdentity.session(model), workerID: selected.id, sessionID: id,
            profileID: model.sessionProfileID ?? model.profileScopeID)
    }

    private var archiveRequest: ArchiveRequest? {
        guard page != .files, isVisible, trace.connected, let archiveKey else { return nil }
        return ArchiveRequest(key: archiveKey, attempt: reloadArchive)
    }
    private var storedArchive: Result<SessionSubagentArchive.Page, Error>? {
        archive.flatMap { archiveKey == $0.key ? $0.result : nil }
    }

    private var historyKey: HistoryKey? {
        guard page != .files, isVisible, let selected else { return nil }
        return HistoryKey(
            owner: HistoryOwner(
                session: WorkspaceIdentity.session(model), generation: model.sessionResumeGeneration,
                worker: selected.id),
            revision: trace.journalRevision, page: storedArchive.flatMap { try? $0.get().id }, summary: selected.summary
        )
    }
    private var isVisible: Bool { hostVisible && uncovered && visibility.isVisible && !sheet }

    private var workers: [HermesSubagent] { SessionSubagentJournalProjection.ordered(trace.journalWorkers) }
    private var selected: HermesSubagent? {
        let id = selectedID ?? request.workerID
        guard let id else { return workers.first }
        return workers.first { $0.id == id }
    }

    var body: some View {
        Group {
            if let selected {
                journal(selected)
            } else if trace.isLoading {
                DockLoadingState(title: "Loading subagents…").dockPadding(DockSpacing.inspectorInset)
            } else if let first = workers.first {
                VStack(alignment: .leading, spacing: 8) {
                    Text("The selected worker is no longer available.")
                    Button("Show other workers") { select(first.id) }.buttonStyle(.dockLink)
                }.dockPadding(DockSpacing.inspectorInset)
            } else {
                DockEmptyState(
                    title: trace.connected ? "No subagents yet" : "Worker history unavailable",
                    detail: trace.connected
                        ? "Ask the agent to delegate a task in this chat. Its workers and handoffs will appear here."
                        : "Reconnect the gateway to see current activity.", icon: .gitBranch
                ) {
                    Button("Check again") { trace.observe(model, readsJournalWorkers: true) }
                        .buttonStyle(.dockLink).disabled(!isVisible)
                }
                .dockPadding(DockSpacing.inspectorInset)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(Color.dockPrimaryText)
        .background(Color.dockCanvas)
        .onChange(of: request, initial: true) { _, request in
            select(request.workerID)
            page = request.page
        }
        .background { SessionTraceWindowVisibilityObserver(visibility: visibility) }
        .onChange(of: isVisible, initial: true) { _, visible in
            if visible { trace.observe(model, readsJournalWorkers: true) } else { trace.suspend() }
        }
        .dockSheet(isPresented: $sheet) {
            expanded { sheet = false }
                .frame(minWidth: 720, minHeight: 520)
                .modifier(ReviewSheetContext())
        }
        .task(id: archiveRequest) {
            guard let request = archiveRequest else { return }
            do {
                let page = try await SessionSubagentArchive.load(request.key, client: model.sessionRPCClient)
                guard !Task.isCancelled, archiveRequest == request else { return }
                archive = (request.key, .success(page))
            } catch {
                guard !Task.isCancelled, archiveRequest == request else { return }
                archive = (request.key, .failure(error))
            }
        }
        .task(id: historyKey) {
            guard let key = historyKey, history?.key != key else { return }
            let turns = trace.turns
            let captured = trace.journalActivity
            let stored = storedArchive.flatMap { try? $0.get().rows } ?? []
            let workerID = key.owner.worker
            let summary = key.summary
            let work = Task.detached(priority: .userInitiated) {
                SessionSubagentJournalProjection.History(
                    workerID: workerID, turns: turns, captured: captured,
                    stored: stored.filter { !($0.id.hasPrefix("child-update:") && $0.result == summary) })
            }
            let value = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard !Task.isCancelled, historyKey == key else { return }
            history = (key, value)
        }
        .onDisappear {
            trace.suspend()
            if let layerID, router?.layers.last?.id == layerID { router?.close(restoreFocus: false) }
            layerID = nil
        }
    }

    private func expanded(close: @escaping () -> Void) -> some View {
        DockExpandedPage(title: "Subagents", subtitle: "Work journal", windowBottomPadding: 0, close: close) {
            EmptyView()
        } content: {
            SessionSubagentJournal(
                model: model, request: .init(workerID: selected?.id, page: page), botMode: botMode,
                allowsExpand: false,
                onViewTimeline: { workerID, rowID in
                    close()
                    onViewTimeline(workerID, rowID)
                })
        }
    }

    private func expand() {
        let router = router
        if let router, router.present(expanded { router.close() }) {
            layerID = router.layers.last?.id
        } else {
            sheet = true
        }
    }

    private func select(_ id: String?) {
        conversationKey = nil
        query = ""
        selectedID = id
        showsBrief = false
        showsResult = false
        openEvent = nil
    }

    private func journal(_ worker: HermesSubagent) -> some View {
        let owner = HistoryOwner(
            session: WorkspaceIdentity.session(model), generation: model.sessionResumeGeneration, worker: worker.id)
        let prepared = history.flatMap { $0.key.owner == owner ? $0.value : nil }
        let group = SessionSubagentJournalProjection.Group(worker)
        return GeometryReader { geometry in
            let wide = geometry.size.width >= 720
            let maximum = geometry.size.width - 360
            let base = min(maximum, networkWidth ?? min(420, geometry.size.width * 0.44))
            let width = max(280, min(maximum, base + dragWidth))
            let listHeight: CGFloat? = wide ? nil : max(64, geometry.size.height * 0.47 - 68)
            let layout =
                wide
                ? AnyLayout(HStackLayout(alignment: .top, spacing: 0))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            layout {
                Group {
                    if let botMode {
                        DockObservedPane(model: botMode) { roster in
                            workerMap(
                                worker, listHeight: listHeight, bots: roster.botsByID, avatars: roster.avatarImages)
                        }
                    } else {
                        workerMap(worker, listHeight: listHeight)
                    }
                }
                .frame(width: wide ? width : nil)
                .overlay(alignment: .trailing) {
                    if wide { resizeHandle(base: base, maximum: maximum) }
                }
                VStack(spacing: 0) {
                    controls(workerID: worker.id, timeline: page == .files ? nil : prepared?.workerRow)
                        .dockPadding(.horizontal, DockSpacing.inspectorInset)
                        .dockPadding(.vertical, 8)
                    Color.dockBorderLight.frame(height: DockLayout.hairline)
                    if page == .files {
                        SessionWorkerFileView(
                            reports: trace.journalWorkers, revision: isVisible ? trace.workerRevision : nil,
                            preferredWorker: worker.id, botMode: botMode,
                            open: { id in
                                select(id)
                                page = .overview
                            }
                        )
                        .id(WorkspaceIdentity.session(model))
                        .id(model.sessionResumeGeneration)
                    } else {
                        details(worker, prepared: prepared, group: group)
                    }
                }
            }
        }
    }

    private func resizeHandle(base: CGFloat, maximum: CGFloat) -> some View {
        Rectangle().fill(dragWidth == 0 ? Color.dockBorder : Color.dockAccent)
            .frame(width: dragWidth == 0 ? 3 : 5, height: 36)
            .frame(width: 10).frame(maxHeight: .infinity).contentShape(Rectangle())
            .modifier(ColumnResizeCursor())
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .updating($dragWidth) { value, state, _ in state = value.translation.width }
                    .onEnded { value in networkWidth = min(maximum, max(280, base + value.translation.width)) }
            )
            .onTapGesture(count: 2) { networkWidth = nil }
            .help("Drag to resize the worker network. Double-click to reset.")
            .accessibilityElement().accessibilityLabel("Worker network width")
            .accessibilityValue("\(Int(base)) points")
            .accessibilityAdjustableAction { direction in
                networkWidth = min(maximum, max(280, base + (direction == .increment ? 20 : -20)))
            }
    }

    private func controls(workerID: String, timeline row: SessionTraceRow?) -> some View {
        HStack(spacing: 8) {
            DockSegmentedPicker(
                selection: $page, options: [(.overview, "Overview"), (.activity, "Activity"), (.files, "Files")])
            Spacer(minLength: 0)
            if let row {
                journalIcon(.arrowUpRight, label: "View worker in Timeline") {
                    onViewTimeline(workerID, row.id)
                }
            }
            if allowsExpand {
                journalIcon(.arrowsOutSimple, label: "Expand work journal", action: expand)
            }
        }
    }

    private func details(
        _ worker: HermesSubagent, prepared: SessionSubagentJournalProjection.History?,
        group: SessionSubagentJournalProjection.Group
    ) -> some View {
        let status = SessionSubagentJournalProjection.Group(worker, connected: trace.connected)
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                if let key = archiveKey {
                    Button("Open worker conversation") { conversationKey = key }
                        .buttonStyle(.dockLink)
                        .dockPopover(
                            isPresented: Binding(
                                get: { conversationKey == key }, set: { if !$0 { conversationKey = nil } }
                            )
                        ) {
                            conversation(key).dockPadding(14).frame(width: 420, height: 360).dockMenuSurface()
                        }
                        .onChange(of: key) { _, _ in conversationKey = nil }
                }
                if let botMode, let profile = worker.profileID {
                    DockObservedPane(model: botMode) { roster in
                        let bot = roster.botsByID[profile]
                        SessionSubagentIdentity(
                            worker: worker, showsActivity: showsActivity, status: status, bot: bot,
                            avatar: bot.flatMap { roster.avatarImages[$0.id] })
                    }
                } else {
                    SessionSubagentIdentity(worker: worker, showsActivity: showsActivity, status: status)
                }
                if showsActivity {
                    DockSearchField(placeholder: "Search activity", text: $query)
                }
            }
            .dockPadding(DockSpacing.inspectorInset)
            ScrollView {
                if showsActivity {
                    if let prepared {
                        ledger(worker, history: prepared, group: group, archiveResult: storedArchive)
                    } else {
                        DockLoadingState(title: "Reading activity…").dockPadding(DockSpacing.inspectorInset)
                    }
                } else {
                    overview(worker, history: prepared)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .id(worker.id + (showsActivity ? ":events" : ":overview"))
        }
    }

    private func conversation(_ key: SessionSubagentArchive.Key) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Worker conversation · Read only").dockFont(.body, weight: .semibold)
            if key != archiveKey || !trace.connected {
                Text("Conversation unavailable")
            } else if case .success(let page) = storedArchive {
                if page.partial { Text("Latest messages only").foregroundStyle(Color.dockSecondaryText) }
                if page.messages.isEmpty { Text("No recorded messages") }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(page.messages.indices, id: \.self) { index in
                            let message = page.messages[index]
                            Divider()
                            Text(message.author).dockFont(.metadata, weight: .medium)
                            Text(verbatim: message.text).textSelection(.enabled)
                        }
                    }
                }
            } else if case .failure = storedArchive {
                Text("Conversation unavailable")
                Button("Retry") {
                    archive = nil
                    reloadArchive &+= 1
                }.buttonStyle(.dockSecondary)
            } else {
                DockLoadingState(title: "Reading conversation…")
            }
        }
        .dockFont(.body).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func workerMap(
        _ worker: HermesSubagent, listHeight: CGFloat?, bots: [String: BotSummary] = [:], avatars: [String: Data] = [:]
    ) -> some View {
        SessionSubagentMap(
            workers: workers, selection: worker.id, connected: trace.connected, bots: bots, avatars: avatars,
            listHeight: listHeight, activity: trace.journalActivity, select: select)
    }

    private func overview(_ worker: HermesSubagent, history: SessionSubagentJournalProjection.History?) -> some View {
        let current = history?.current(connected: trace.connected, worker: worker)
        return VStack(alignment: .leading, spacing: 16) {
            if !worker.goal.isEmpty {
                document("Assignment", worker.goal, expanded: $showsBrief)
            }
            if let result = worker.summary, !result.isEmpty {
                document("Result", result, expanded: $showsResult)
            } else if let latest = current?.title ?? worker.latestActivity, !latest.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(current == nil ? "Last reported" : "Current action").dockFont(.body, weight: .semibold)
                    Text(verbatim: latest).dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                        .textSelection(.enabled)
                }
            }
            if let history {
                let recent = history.earlierEvents.prefix(3)
                if !recent.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        Color.dockBorderLight.frame(height: DockLayout.hairline).dockPadding(.bottom, 12)
                        HStack {
                            Text("Recent activity").dockFont(.body, weight: .semibold)
                            Spacer()
                            Button("View all") { page = .activity }.buttonStyle(.dockLink)
                        }
                        .dockPadding(.bottom, 6)
                        ForEach(recent) { event in
                            eventRow(event, workerID: worker.id, linked: history.linkedRows.contains(event.id))
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dockPadding(.horizontal, DockSpacing.inspectorInset)
        .dockPadding(.bottom, DockSpacing.inspectorInset)
    }

    private func journalIcon(_ icon: Ph, label: String, action: @escaping () -> Void) -> some View {
        DockIconButton(
            icon: icon, label: label, size: 24,
            style: DockThemePalette(theme: DockThemeRuntime.current), action: action)
    }

    private func document(_ title: String, _ markdown: String, expanded: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Button {
                expanded.wrappedValue.toggle()
            } label: {
                HStack(spacing: 6) {
                    Text(title).dockFont(.body, weight: .semibold)
                    DockIcon(expanded.wrappedValue ? .caretDown : .caretRight, size: 10, color: .dockSecondaryText)
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .accessibilityValue(expanded.wrappedValue ? "Expanded" : "Collapsed")
            if expanded.wrappedValue {
                MarkdownMessageView(markdown: markdown, bodySize: DockTypography.size(.body)).equatable()
                    .frame(maxWidth: 640, alignment: .leading)
            } else {
                Text(verbatim: markdown).dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func ledger(
        _ worker: HermesSubagent, history: SessionSubagentJournalProjection.History,
        group: SessionSubagentJournalProjection.Group,
        archiveResult: Result<SessionSubagentArchive.Page, Error>?
    ) -> some View {
        let current = history.current(connected: trace.connected, worker: worker)
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let earlier =
            search.isEmpty
            ? (current == nil ? history.events : history.earlierEvents)
            : history.events.filter { SessionSubagentJournalProjection.matches($0, search: search) }
        return LazyVStack(alignment: .leading, spacing: 0) {
            if search.isEmpty, let current {
                ledgerHeader("Current action")
                eventRow(current, workerID: worker.id, linked: history.linkedRows.contains(current.id))
            } else if search.isEmpty, group == .running,
                !earlier.contains(where: { $0.result == worker.latestActivity && $0.result != nil })
            {
                ledgerHeader("Last reported")
                if let latest = worker.latestActivity, !latest.isEmpty {
                    Text(SessionSubagentJournalProjection.actionLabel(latest))
                        .dockFont(.body).lineLimit(2).help(latest)
                        .dockPadding(.vertical, 8)
                } else {
                    Text("No current action reported").dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                        .dockPadding(.vertical, 8)
                }
            }
            ledgerHeader(search.isEmpty ? "Event history" : "Matches", count: earlier.count)
                .dockPadding(.top, current != nil || group == .running ? 12 : 0)
            if earlier.isEmpty && !search.isEmpty {
                Text("No matching activity").dockFont(.body).foregroundStyle(Color.dockSecondaryText)
            } else if earlier.isEmpty && (archiveRequest == nil || archiveResult != nil) {
                Text(
                    worker.childSessionID == nil
                        ? "No worker events have been received for this session."
                        : "No activity is available yet in this worker’s journal."
                )
                .dockFont(.body).foregroundStyle(Color.dockSecondaryText).dockPadding(.vertical, 6)
            } else {
                ForEach(earlier) { event in
                    eventRow(event, workerID: worker.id, linked: history.linkedRows.contains(event.id))
                }
            }
            if case .failure(let error) = archiveResult {
                Text(HermesDiagnosticsService.safeSummary(error.localizedDescription))
                    .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).dockPadding(.top, 6)
                Button("Retry stored history") {
                    archive = nil
                    reloadArchive &+= 1
                }.buttonStyle(.dockLink).disabled(archiveRequest == nil)
            } else if archiveRequest != nil && archiveResult == nil {
                DockLoadingState(title: "Reading stored activity…").dockPadding(.vertical, 6)
            } else if case .success(let page) = archiveResult, page.partial {
                Text("Showing recent stored activity.").dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText).dockPadding(.top, 6)
            }
        }
        .dockPadding(DockSpacing.inspectorInset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func ledgerHeader(_ title: String, count: Int? = nil) -> some View {
        HStack(spacing: 6) {
            Text(title).dockFont(.body, weight: .semibold)
            if let count {
                Text(count, format: .number).dockFont(.metadata).monospacedDigit()
                    .foregroundStyle(Color.dockMetadataText)
            }
        }
        .dockPadding(.bottom, 6)
    }

    private func traceLink(_ workerID: String, rowID: String, label: String) -> some View {
        Button {
            onViewTimeline(workerID, rowID)
        } label: {
            Label(label, systemImage: "arrow.up.right")
        }
        .buttonStyle(.dockLink)
    }

    @ViewBuilder private func eventIcon(_ row: SessionTraceRow) -> some View {
        if !row.failed, let name = row.toolName, TurnActivityView.isFileTool(name), let path = row.context,
            let image = ArtifactFileIcon.inlineImage(forPath: path, size: 14)
        {
            Image(nsImage: image)
        } else {
            DockIcon(
                row.failed ? .warningCircle : row.toolName.map(TurnActivityView.icon(for:)) ?? .clock,
                size: 13, color: row.failed ? .dockDestructive : row.active ? .dockInfo : .dockSecondaryText)
        }
    }

    private func eventRow(_ row: SessionTraceRow, workerID: String, linked: Bool) -> some View {
        let expanded = openEvent == row.id
        let title = SessionSubagentJournalProjection.actionLabel(row.title)
        let date = row.start ?? (row.timing == .unavailable ? nil : row.end)
        let time = date?.formatted(date: .omitted, time: .shortened)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                openEvent = expanded ? nil : row.id
            } label: {
                HStack(spacing: 8) {
                    eventIcon(row)
                        .frame(width: 26, height: 26)
                        .dockWell()
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).dockFont(.body, weight: row.active || row.failed ? .semibold : .regular)
                            .lineLimit(2).truncationMode(.tail)
                        if row.kind == .marker, row.toolName == nil, let detail = row.result, !detail.isEmpty {
                            Text(detail).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).lineLimit(2)
                        }
                    }
                    Spacer(minLength: 0)
                    if row.failed {
                        Text("Failed").dockFont(.metadata).foregroundStyle(Color.dockDestructive)
                    } else if row.active {
                        Text("Running").dockFont(.metadata).foregroundStyle(Color.dockInfo)
                    }
                    if let time {
                        Text(time).dockFont(.metadata).monospacedDigit().fixedSize()
                            .foregroundStyle(Color.dockMetadataText)
                    }
                    DockIcon(expanded ? .caretDown : .caretRight, size: 9, color: .dockMetadataText)
                }
                .dockPadding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .accessibilityValue(
                [
                    row.active ? "Running" : row.status, time ?? "Time unavailable",
                    expanded ? "Expanded" : "Collapsed",
                ].joined(separator: ", ")
            )
            .help(row.title)
            if expanded {
                VStack(alignment: .leading, spacing: 10) {
                    if title != row.title {
                        Text(row.title).dockFont(.body).textSelection(.enabled)
                    }
                    Text(
                        [
                            date?.formatted(date: .abbreviated, time: .shortened) ?? "Time unavailable",
                            row.active ? "Running" : row.status,
                        ].joined(separator: " · ")
                    )
                    .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                    payload(
                        row.kind == .marker ? "Reported detail" : "Output",
                        row.result, section: .result, kind: row.kind)
                    payload("Diff", row.diff, section: .diff, kind: row.kind)
                    payload("Input", row.input, section: .input, kind: row.kind)
                    if linked { traceLink(workerID, rowID: row.id, label: "View step in Timeline") }
                }
                .dockPadding(.leading, 24).dockPadding(.vertical, 8)
            }
        }
        .background(alignment: .leading) {
            Rectangle().fill(Color.dockBorder).frame(width: 1).padding(.leading, 13)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private func payload(
        _ label: String, _ value: String?, section: SessionTraceProjection.DetailSection, kind: SessionTraceRow.Kind
    ) -> some View {
        if let markdown = SessionTraceProjection.detailMarkdown(value, section: section, kind: kind) {
            VStack(alignment: .leading, spacing: 4) {
                Text(label).dockFont(.metadata, weight: .semibold).foregroundStyle(Color.dockSecondaryText)
                MarkdownMessageView(markdown: markdown, bodySize: DockTypography.size(.body)).equatable()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
