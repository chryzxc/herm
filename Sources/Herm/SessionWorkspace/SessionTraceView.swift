import AppKit
import Combine
import SwiftUI

struct SessionTraceView: View, Equatable {
    /// Not observed: streaming changes reach the timeline only through the
    /// throttled projection below, never as a re-render per token.
    let model: DockModel
    var isVisible = true
    @Binding private var focus: SessionTraceFocus?
    private let focusRevision: UUID?
    @StateObject private var trace = SessionTraceModel()
    @StateObject private var windowVisibility = SessionTraceWindowVisibility()
    private let themeRevision: Int
    init(
        model: DockModel, isVisible: Bool = true, focus: Binding<SessionTraceFocus?> = .constant(nil),
        trace: @autoclosure @escaping () -> SessionTraceModel = SessionTraceModel()
    ) {
        self.model = model
        self.isVisible = isVisible
        _focus = focus
        focusRevision = focus.wrappedValue?.id
        themeRevision = DockThemeRuntime.revision
        _trace = StateObject(wrappedValue: trace())
    }
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model === rhs.model && lhs.isVisible == rhs.isVisible && lhs.themeRevision == rhs.themeRevision
            && lhs.focusRevision == rhs.focusRevision
    }
    @Environment(\.expandedReviewRouter) private var router
    /// The inspector stays mounted when collapsed, and an expanded review can cover it.
    @Environment(\.dockHostVisible) private var panelVisible
    @Environment(\.isEnabled) private var uncovered
    @State private var expandedSheet = false
    @State private var expandedLayer: UUID?
    @State private var expandedSelection: SessionTraceSelection?
    /// Hidden timelines neither project nor tick; the expanded copy keeps the feed alive.
    private var inlineVisible: Bool { isVisible && panelVisible && uncovered && windowVisibility.isVisible }
    private var active: Bool { inlineVisible || (isVisible && trace.isExpanded && windowVisibility.isVisible) }

    var body: some View {
        SessionTraceCanvas(
            turns: trace.turns, connected: trace.connected, projectionRevision: trace.projectionCount,
            availableSessionIDs: trace.sessionIDs, isVisible: inlineVisible,
            isLoading: trace.isLoading, listMaxHeight: 420, expand: expand, openSession: open,
            focus: focus, didFocus: { focus = nil }, coverage: trace.coverage,
            loadEarlierHistory: { trace.loadEarlierHistory() }
        )
        // Cards need a gutter or their borders clip against the panel edges.
        .dockPadding(.horizontal, 16)
        .background { SessionTraceWindowVisibilityObserver(visibility: windowVisibility) }
        .dockSheet(isPresented: $expandedSheet) {
            SessionTraceExpanded(trace: trace, visibility: windowVisibility, selection: expandedSelection, open: open) {
                expandedSheet = false
            }
            .frame(minWidth: 900, minHeight: 640)
            .modifier(ReviewSheetContext())
        }
        .onAppear { if active { trace.observe(model, readsEarlierHistory: true) } }
        .onChange(of: active) { _, active in
            if active { trace.observe(model, readsEarlierHistory: true) } else { trace.suspend() }
        }
        // A tab or session change must not leave an expanded copy holding this trace.
        .onDisappear {
            trace.suspend()
            if let expandedLayer, router?.layers.last?.id == expandedLayer {
                router?.close(restoreFocus: false)
            }
            expandedLayer = nil
        }
    }

    private func open(_ id: String, _ profileID: String?) {
        if let profileID {
            Task {
                _ = await model.resumeSession(
                    HermesSession(
                        id: id, title: "Bot conversation", preview: "", startedAt: nil, messageCount: 0,
                        source: "hermes-bot"),
                    reportFailure: true, profileID: profileID)
            }
            return
        }
        if let session = model.sessions.first(where: { $0.id == id }) {
            model.resumeSession(session)
        }
    }

    /// Full-workspace layer when there is room; a sheet otherwise.
    private func expand(_ selection: SessionTraceSelection) {
        expandedSelection = selection
        let router = router
        let shown =
            router?.present(
                SessionTraceExpanded(trace: trace, visibility: windowVisibility, selection: selection, open: open) {
                    router?.close()
                }
            ) ?? false
        if shown { expandedLayer = router?.layers.last?.id } else { expandedSheet = true }
    }
}

struct SessionTraceSelection {
    let turnID: String?
    let laneID: String?
    let rowID: String?
}

/// The same projection, uncapped, over the whole workspace. The inspector's
/// timeline stays mounted and keeps feeding `trace`.
private struct SessionTraceExpanded: View {
    @ObservedObject var trace: SessionTraceModel
    @ObservedObject var visibility: SessionTraceWindowVisibility
    let selection: SessionTraceSelection?
    let open: (String, String?) -> Void
    let close: () -> Void

    var body: some View {
        DockExpandedPage(title: "Timeline", subtitle: "Session execution", close: close) {
            SessionTraceCanvas(
                turns: trace.turns, connected: trace.connected, projectionRevision: trace.projectionCount,
                availableSessionIDs: trace.sessionIDs, isVisible: visibility.isVisible, isLoading: trace.isLoading,
                initialView: selection,
                openSession: { id, profile in
                    close()
                    open(id, profile)
                }, coverage: trace.coverage, loadEarlierHistory: { trace.loadEarlierHistory() }
            )
            .dockPadding(.horizontal, 16)
        }
        .background { SessionTraceWindowVisibilityObserver(visibility: visibility) }
        .onAppear { trace.isExpanded = true }
        .onDisappear { trace.isExpanded = false }
    }
}

/// Plays a finished trace back from its origin; `resumedAt == nil` means paused.
struct SessionTraceReplay: Equatable {
    var position: Double = 0
    var resumedAt: Date? = nil
    var speed: Double = 1

    func time(at now: Date, span: Double) -> Double {
        min(span, position + (resumedAt.map { max(0, now.timeIntervalSince($0)) * speed } ?? 0))
    }
    func playing(at now: Date, span: Double) -> Bool {
        resumedAt != nil && time(at: now, span: span) < span
    }
    mutating func pause(at now: Date, span: Double) {
        position = time(at: now, span: span)
        resumedAt = nil
    }
    mutating func play(at now: Date, span: Double) {
        if time(at: now, span: span) >= span { position = 0 }
        resumedAt = now
    }
    mutating func setSpeed(_ value: Double, at now: Date, span: Double) {
        if resumedAt != nil {
            position = time(at: now, span: span)
            resumedAt = now
        }
        speed = value
    }
    /// The part of a step already reached by the playhead; nil before it starts.
    static func visibleElapsed(offset: Double, elapsed: Double, at time: Double) -> Double? {
        time < offset ? nil : min(elapsed, time - offset)
    }
}

/// Value-only surface: fixture rendering exercises the same layout as live sessions.
struct SessionTraceCanvas: View {
    @Environment(\.dockWorkspaceScale) private var workspaceScale
    @Environment(\.chatContextRouter) private var router
    #if DEBUG
        @Environment(\.conversationRowEvaluation) private var evaluation
    #endif
    let turns: [SessionTraceTurn]
    let connected: Bool
    var projectionRevision = 0
    var availableSessionIDs = Set<String>()
    var isVisible = true
    var isLoading = false
    var initialSelectionID: String? = nil
    var initialView: SessionTraceSelection? = nil
    /// Inspector cap; expanded pages give the trace all remaining space.
    var listMaxHeight: CGFloat? = nil
    var expand: ((SessionTraceSelection) -> Void)? = nil
    var openSession: (String, String?) -> Void = { _, _ in }
    var focus: SessionTraceFocus? = nil
    var didFocus: () -> Void = {}
    var coverage: SessionTraceModel.HistoryCoverage = .complete
    var loadEarlierHistory: () -> Void = {}
    private var focusTarget: String? {
        guard isVisible, let focus, let turn = currentTurn else { return nil }
        return focus.target(in: turn.rows)
    }
    @State private var selectedTurnID: String? = SessionTraceProjection.allTurnsID
    @State private var selectedRowID: String?
    @State private var inspectingFailure = false
    @State private var selectionRevision = 0
    // Keep recorded work visible until the user folds a branch.
    @State private var disclosureOverrides = Set<String>()
    /// Activity lane whose steps the waterfall is limited to.
    @State private var laneFilter: String?
    @State private var search = ""
    @State private var query = ""
    @State private var follow = true
    @State private var fitted = false
    @State private var isZoomed = false
    @State private var fittedSpan: Double = 30
    /// Observed only by plot drawing, so scrolling never re-renders the labels.
    @State private var scroll = SessionTraceScroll()
    @State private var rowViewport = SessionTraceRowViewport()
    @State private var preparation = SessionTracePreparationCache()
    @State private var allActivity: SessionTracePreparationCache.AllActivity?
    @State private var restoredInitialView = false
    @State private var searched:
        (input: SessionTracePreparationCache.Search, rows: [(row: SessionTraceRow, depth: Int)])?
    @State private var replay: SessionTraceReplay?
    @State private var speed: Double = 1
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let rowHeight = SessionTraceRowViewport.rowHeight
    private let speeds: [Double] = [0.5, 1, 1.5, 2, 4]
    private var showsAll: Bool { selectedTurnID == SessionTraceProjection.allTurnsID }
    private var wantsAllWorker: Bool {
        showsAll && turns.lazy.map { $0.rows.count }.reduce(0, +) > 240
    }
    private var allActivityRevision: Int? { wantsAllWorker && isVisible ? projectionRevision : nil }

    private var currentTurn: SessionTraceTurn? {
        showsAll
            ? (wantsAllWorker ? allActivity?.turn ?? preparation.lastCombined : preparation.combined(turns))
            : turns.first { $0.id == selectedTurnID } ?? turns.last
    }
    private var animates: Bool { !reduceMotion && DockThemeStyle.current.animates }

    var body: some View {
        let turn = currentTurn
        #if DEBUG
            let _ = evaluation?("timeline-canvas", 0)
        #endif
        return GeometryReader { geometry in
            let labelWidth = min(380, max(150, geometry.size.width * 0.54))
            VStack(spacing: 0) {
                header(turn)
                if let turn {
                    if geometry.size.width < 620 || geometry.size.height < 900 || listMaxHeight != nil {
                        ScrollView(.vertical) {
                            trace(turn, size: geometry.size, labelWidth: labelWidth)
                        }
                    } else {
                        trace(turn, size: geometry.size, labelWidth: labelWidth)
                    }
                } else if isLoading || wantsAllWorker {
                    DockLoadingState(title: "Loading timeline…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    DockEmptyState(
                        title: connected ? "No activity yet" : "Timeline unavailable",
                        detail: connected
                            ? "Send a message to see agent and tool activity here."
                            : "Connect to Hermes Agent to load session activity.",
                        icon: connected ? .pulse : .warning
                    )
                    .dockPadding(.vertical, DockSpacing.group)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .background(Color.dockCanvas)
        }
        .onAppear {
            if let turn, !turn.rows.contains(where: \.active) {
                fittedSpan = extent(turn)
                fitted = true
                follow = false
            }
        }
        .onChange(of: follow) { _, value in
            if !value, selectedTurnID == nil { selectedTurnID = turn?.id }
        }
        .task(id: search) {
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            query = search
        }
        .task(id: allActivityRevision) {
            guard allActivityRevision != nil else { return }
            let turns = turns
            let prefix = allActivity?.prefix
            let worker = Task.detached(priority: .utility) {
                SessionTracePreparationCache.AllActivity.build(turns, reusing: prefix)
            }
            let prepared = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            allActivity = prepared
        }
        // Park a finished replay so the clock stops ticking.
        .task(id: replay) {
            guard let replay, replay.resumedAt != nil, let turn else { return }
            let span = extent(turn)
            let remaining = (span - replay.time(at: Date(), span: span)) / replay.speed
            do { try await Task.sleep(for: .seconds(max(0, remaining))) } catch { return }
            self.replay?.pause(at: Date(), span: span)
        }
        .onChange(of: turn?.id) { previous, _ in
            selectedRowID = nil
            disclosureOverrides = []
            laneFilter = nil
            scroll.x = 0
            fitted = false
            isZoomed = false
            replay = nil
            if previous == nil, let turn, !turn.rows.contains(where: \.active) {
                fittedSpan = extent(turn)
                fitted = true
                follow = false
            }
        }
        .task { if let initialView { selectedTurnID = initialView.turnID } }
        .task(id: turn?.id) {
            guard !restoredInitialView, let turn else { return }
            if let initialView {
                guard turn.id == (initialView.turnID ?? turns.last?.id) else { return }
                laneFilter = initialView.laneID
                select(initialView.rowID)
            } else if let initialSelectionID {
                select(initialSelectionID)
            }
            restoredInitialView = true
        }
        .task(id: Target(rowID: focusTarget, requestID: isVisible ? focus?.id : nil, showsAll: showsAll)) {
            guard isVisible, let focus else { return }
            guard showsAll else {
                selectedTurnID = SessionTraceProjection.allTurnsID
                return
            }
            guard let target = focusTarget else { return }
            search = ""
            query = ""
            laneFilter = "agent:" + focus.workerID
            if target == "agent:" + focus.workerID { disclosureOverrides.remove(target) }
            select(target)
            didFocus()
        }
    }

    private struct Target: Equatable {
        let rowID: String?
        let requestID: UUID?
        let showsAll: Bool
    }

    // MARK: Header

    private func header(_ turn: SessionTraceTurn?) -> some View {
        HStack(spacing: 8) {
            DockMenu {
                Button("All activity", icon: .pulse) { selectedTurnID = SessionTraceProjection.allTurnsID }
                Divider()
                ForEach(turns.reversed()) { item in
                    Button(item.title.isEmpty ? "Session request" : item.title, icon: .chatCircle) {
                        selectedTurnID = item.id
                        follow = false
                    }
                }
                Divider()
                Button("Follow current turn", icon: .crosshair) {
                    selectedTurnID = nil
                    follow = true
                }
            } label: {
                HStack(spacing: 5) {
                    Text(showsAll ? "All activity" : (turn?.title.isEmpty == false ? turn!.title : "Session request"))
                        .lineLimit(1)
                    DockIcon(.caretDown, size: 10, color: .dockSecondaryText)
                        .accessibilityHidden(true)
                }
                .dockFont(.body, weight: .semibold)
            }
            .fixedSize(horizontal: false, vertical: true)
            .disabled(turns.isEmpty)
            .help("Choose a request")
            Spacer(minLength: 4)
            if coverage == .loading {
                DockIconLabel("Loading earlier activity", icon: .clockCounterClockwise)
                    .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).lineLimit(1)
            } else if coverage == .partial || coverage == .more {
                Button(
                    coverage == .partial ? "Retry earlier activity" : "Load earlier activity",
                    action: loadEarlierHistory
                )
                .buttonStyle(.dockLink).disabled(!connected)
            }
            if let expand {
                DockIconButton(icon: .arrowsOutSimple, label: "Expand timeline", hasBackground: false, size: 24) {
                    expand(SessionTraceSelection(turnID: selectedTurnID, laneID: laneFilter, rowID: selectedRowID))
                }
            }
        }
        .dockPadding(.vertical, 10)
    }

    /// Search, Fit and Live act only on the steps, so they sit on the Steps header.
    private func stepControls(rows: [SessionTraceRow], matches: Int?, slowest: String?) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DockSpacing.tight) {
                searchField(matches: matches)
                stepActions(rows, slowest: slowest)
                    .fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: DockSpacing.tight) {
                searchField(matches: matches)
                stepActions(rows, slowest: slowest)
            }
        }
    }

    private func stepActions(_ rows: [SessionTraceRow], slowest: String?) -> some View {
        DockChipFlow(hugsContent: true) {
            Button(fitted ? "Zoom in" : "Fit time") {
                if fitted {
                    if let turn = currentTurn { fittedSpan = extent(turn) }
                    fitted = false
                    isZoomed = true
                    follow = false
                    if let selectedRowID { select(selectedRowID) }
                } else {
                    fit()
                }
            }
            .buttonStyle(.dockSecondary).disabled(turns.isEmpty)
            .help(fitted ? "Zoom in to individual steps" : "Fit the whole request in view")
            Button {
                follow.toggle()
                if follow {
                    fitted = false
                    isZoomed = false
                    if !showsAll { selectedTurnID = nil }
                }
            } label: {
                HStack(spacing: 5) {
                    Circle().fill(follow ? Color.dockSuccess : Color.dockSecondaryText)
                        .frame(width: 6, height: 6)
                    Text("Live")
                }
            }
            .buttonStyle(.dockSecondary)
            .dockToggleIndicator(follow)
            .help("Follow new activity as it arrives. Scrolling the timeline turns this off.")
            .accessibilityLabel("Live tracking")
            .accessibilityValue(follow ? "On" : "Off")
            if let slowest {
                DockMenu {
                    Button("Show slowest step", icon: .timer) { revealStep(slowest) }
                } label: {
                    DockIconButtonLabel(icon: .dotsThree, hasBackground: false)
                }
                .help("Trace navigation")
                .accessibilityLabel("Trace navigation")
            }
            if let next = SessionTraceNavigation.nextFailure(in: rows, after: selectedRowID) {
                Button("Next error") {
                    search = ""
                    query = ""
                    select(next)
                }.buttonStyle(.dockSecondary)
                if let selectedRowID, rows.contains(where: { $0.id == selectedRowID && $0.failed }) {
                    Button("Trace failure") { inspectingFailure = true }
                        .buttonStyle(.dockSecondary)
                        .dockPopover(isPresented: $inspectingFailure) {
                            failurePath(selectedRowID).frame(width: 360, height: 260).dockMenuSurface()
                        }
                        .onChange(of: selectedRowID) { _, _ in inspectingFailure = false }
                }
            }
        }
    }

    private func failurePath(_ id: String) -> some View {
        let events =
            currentTurn?.rows.map { row in
                SessionFailurePath.Event(
                    id: row.id, parent: row.parentID, title: row.title, failed: row.failed,
                    start: row.timing == .unavailable ? nil : row.start,
                    end: row.timing == .unavailable ? nil : row.end)
            } ?? []
        return ScrollView {
            if let path = SessionFailurePath(id: id, events: events) {
                SessionFailurePathView(
                    path: path,
                    select: { target in
                        inspectingFailure = false
                        if currentTurn?.rows.contains(where: { $0.id == target }) == true { revealStep(target) }
                    }, display: { DockModel.safeUserDiagnostic($0) }
                )
                .buttonStyle(.dockLink).dockFont(.body).dockPadding(14)
            } else {
                Text("Failure no longer available").dockPadding(14)
            }
        }
    }

    private func searchField(matches: Int?) -> some View {
        DockSearchField(
            placeholder: "Find steps (⌘F)", text: $search, accessibilityDescription: "Find steps",
            resultLabel: matches.map { "\($0) found" }, focus: $searchFocused
        )
        .frame(minWidth: 152, maxWidth: .infinity)
        .help("Find steps and their parents (⌘F)")
        .background {
            Button("Search steps") { searchFocused = true }
                .keyboardShortcut("f", modifiers: .command).hidden()
        }
    }

    // MARK: Trace

    /// Everything on the time axis that moves with the clock.
    private struct Frame {
        let origin: Date
        let span: Double
        let replayTime: Double?
        let scale: CGFloat
        let width: CGFloat
        let playhead: CGFloat?
    }

    private func frame(_ bounds: SessionTraceTimeBounds, now: Date, plotWidth: CGFloat) -> Frame {
        let span = bounds.span(at: now)
        let replayTime = replay?.time(at: now, span: span)
        let usableWidth = max(20, plotWidth - 96)
        let fitScale = usableWidth / max(1, max(fittedSpan, span))
        let detailedScale = min(12, 100_000 / span)
        let zoomScale = min(100_000 / span, max(detailedScale, usableWidth / max(1, fittedSpan) * 4))
        let scale = fitted ? fitScale : isZoomed ? zoomScale : detailedScale
        let playhead: CGFloat? =
            replayTime.map { $0 * scale }
            ?? (bounds.hasTimedActivity ? span * scale : nil)
        return Frame(
            origin: bounds.origin, span: span, replayTime: replayTime, scale: scale,
            width: max(plotWidth, span * scale + 96), playhead: playhead)
    }

    /// Ticks only while something moves; labels and details stay outside it.
    private func clock<Content: View>(_ live: Bool, @ViewBuilder _ content: @escaping (Date) -> Content)
        -> some View
    {
        // The shared clock holds through a live scroll and while no Herm window
        // is on screen; `.animation` kept ticking through both.
        DockMotionTimeline(
            rate: animates ? 10 : 1,
            paused: !isVisible || (!live && replay?.resumedAt == nil)
        ) { content($0.date) }
    }

    private func trace(_ turn: SessionTraceTurn, size: CGSize, labelWidth: CGFloat)
        -> some View
    {
        let all = wantsAllWorker ? allActivity : nil
        let prepared = all?.prepared ?? preparation.prepare(turn)
        let crew = prepared.crew
        let lanes = prepared.lanes
        let filterLane = lanes.lanes.first { $0.id == laneFilter }
        let steps =
            filterLane.map { lane in
                let actorIDs = lane.actorIDs
                return SessionActivityLanes.scoped(turn.rows) { actorIDs.contains(crew.ownerByRow[$0.id] ?? $0.id) }
            } ?? turn.rows
        let searchInput =
            isVisible && !query.isEmpty
            ? SessionTracePreparationCache.Search(turnID: turn.id, laneID: filterLane?.id, rows: steps, query: query)
            : nil
        let visible =
            query.isEmpty
            ? (filterLane == nil && disclosureOverrides.isEmpty ? all?.visible : nil)
                ?? preparation.visible(steps, collapsed: disclosureOverrides)
            : (searched.flatMap {
                $0.input.turnID == turn.id && $0.input.laneID == filterLane?.id && $0.input.query == query
                    ? $0.rows : nil
            } ?? [])
        let bounds = prepared.bounds
        let live = connected && turn.rows.contains(where: \.active)
        let plotWidth = max(100, size.width - 16 - labelWidth)
        return VStack(spacing: DockSpacing.group) {
            if bounds.hasTiming {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Run flow").dockFont(.body, weight: .semibold)
                    clock(live) { now in
                        let frame = frame(bounds, now: now, plotWidth: plotWidth)
                        SessionTraceOverview(
                            spans: prepared.overview, origin: bounds.origin, now: now, span: frame.span,
                            scale: frame.scale, plotWidth: plotWidth, playhead: frame.playhead, scroll: scroll,
                            navigate: { seconds in
                                follow = false
                                scroll.show(x: CGFloat(seconds) * frame.scale - plotWidth / 2)
                            })
                    }
                }
                .dockPadding(.horizontal, 8)
            }
            metrics(prepared, live: live)
            VStack(spacing: 0) {
                workHeader(lanes.lanes, filter: filterLane, count: steps.count)
                stepControls(rows: steps, matches: query.isEmpty ? nil : visible.count, slowest: prepared.slowestID)
                    .dockPadding(.horizontal, 4).dockPadding(.vertical, 6)
                Group {
                    HStack(spacing: 0) {
                        Text("Work and outcome").dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                            .dockPadding(.leading, 4)
                            .frame(width: labelWidth, alignment: .leading)
                        Color.dockBorderLight.frame(width: 0.5)
                        clock(live) { now in
                            let frame = frame(bounds, now: now, plotWidth: plotWidth)
                            SessionTraceScrolled(scroll: scroll) { offset in
                                ruler(width: plotWidth, scale: frame.scale, playhead: frame.playhead, offset: offset)
                            }
                        }
                        .frame(width: plotWidth - 0.5, alignment: .leading).clipped()
                        Spacer(minLength: 0)
                    }
                    .frame(height: 26)
                    .background(Color.dockSurface2.opacity(0.5))
                    .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }
                    waterfall(
                        visible, turn: turn, bounds: bounds, live: live, labelWidth: labelWidth,
                        plotWidth: plotWidth, prepared: prepared
                    )
                    .frame(
                        height: listMaxHeight.map { min($0, max(220, size.height - 260)) }
                            ?? (size.width < 620 || size.height < 900 ? max(300, size.height - 230) : nil)
                    )
                    .frame(minHeight: 160, maxHeight: .infinity)
                    .id(turn.id)
                    footer(turn)
                    if replay != nil {
                        clock(false) { now in
                            let span = bounds.span(at: now)
                            DockSlider(
                                value: Binding(
                                    get: { replay?.time(at: now, span: span) ?? 0 },
                                    set: { replay = SessionTraceReplay(position: $0, speed: speed) }),
                                range: 0...span
                            ).accessibilityLabel("Replay position")
                                .dockPadding(.horizontal, 8).dockPadding(.bottom, 6)
                        }
                    }
                }
            }
            .dockCard(padding: 8)
            if listMaxHeight != nil {
                Spacer(minLength: 0)
            }
        }
        .task(id: searchInput) {
            guard let searchInput, searched?.input != searchInput else { return }
            let worker = Task.detached(priority: .userInitiated) { searchInput.matches() }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            searched = (searchInput, result)
        }
    }

    private func workHeader(_ lanes: [SessionActivityLanes.Lane], filter: SessionActivityLanes.Lane?, count: Int)
        -> some View
    {
        HStack(spacing: 6) {
            Text("Trace").dockFont(.body, weight: .semibold)
            Text(count, format: .number).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                .accessibilityLabel("\(count) execution rows")
            Spacer(minLength: 0)
            if lanes.count > 1 {
                DockMenu {
                    Button("Everyone") { changeScope(nil) }
                    Divider()
                    ForEach(lanes) { lane in
                        Button(lane.name) { changeScope(lane.id) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(filter?.name ?? "Everyone").lineLimit(1).dockFont(.control)
                        DockIcon(.caretDown, size: 10, color: .dockSecondaryText)
                    }
                }
                .help("Filter execution by worker")
            }
        }
        .dockPadding(.horizontal, 4).dockPadding(.vertical, 4)
    }

    private func changeScope(_ id: String?) {
        laneFilter = id
        let lane = currentTurn.flatMap { turn in preparation.prepare(turn).lanes.lanes.first { $0.id == id } }
        if let row = lane?.actors.last?.row { disclosureOverrides.remove(row.id) }
        select(lane?.actors.last?.id)
    }

    private func isCollapsed(_ row: SessionTraceRow) -> Bool {
        disclosureOverrides.contains(row.id)
    }

    private func metrics(_ prepared: SessionTracePreparationCache.Prepared, live: Bool) -> some View {
        let bounds = prepared.bounds
        let stats = prepared.counts
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                DockIcon(.clock, size: 14, color: .dockSecondaryText)
                clock(live) { now in
                    Text(bounds.hasTiming ? Self.tickLabel(bounds.span(at: now)) : "—")
                        .dockFont(.body, weight: .semibold).monospacedDigit()
                }
                Text("elapsed").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                Spacer(minLength: 4)
                if stats.errors > 0 {
                    Label {
                        Text("\(stats.errors) \(stats.errors == 1 ? "error" : "errors")")
                    } icon: {
                        DockIcon(.warningCircle, size: 12, color: .dockDestructive)
                    }
                    .dockFont(.metadata).foregroundStyle(Color.dockDestructive)
                }
            }
            DockChipFlow {
                summaryFact(stats.models.formatted(), "model calls")
                    .help("Derived model spans plus delegate-reported calls. The final reply is not counted.")
                summaryFact(stats.tools.formatted(), "tool calls")
                if stats.workers > 0 { summaryFact(stats.workers.formatted(), "subagents") }
                if let tokens = stats.tokens {
                    summaryFact(compact(tokens), "reported tokens").help("Tokens reported by delegates")
                }
            }
        }
        .dockPadding(.horizontal, 8).dockPadding(.vertical, 7)
        .overlay(alignment: .top) { Color.dockBorderLight.frame(height: 0.5) }
    }

    private func summaryFact(_ value: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(value).dockFont(.metadata, weight: .semibold).monospacedDigit()
            Text(label).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private func ruler(width: CGFloat, scale: CGFloat, playhead: CGFloat?, offset: CGFloat) -> some View {
        Canvas { context, size in
            let step = Self.tickStep(scale)
            for tick in stride(
                from: ceil(offset / scale / step) * step, through: Double((offset + width) / scale), by: step)
            {
                context.draw(
                    Text(Self.tickLabel(tick)).font(DockTypography.font(.metadata, scale: workspaceScale))
                        .foregroundColor(Color.dockSecondaryText),
                    at: CGPoint(x: tick * scale - offset + 6, y: size.height / 2), anchor: .leading)
            }
            if let playhead {
                context.fill(
                    Path(ellipseIn: CGRect(x: playhead - offset - 3.5, y: size.height - 7, width: 7, height: 7)),
                    with: .color(Color.dockPrimaryText))
            }
        }.frame(width: width, height: 30)
    }

    private func waterfall(
        _ items: [(row: SessionTraceRow, depth: Int)], turn: SessionTraceTurn, bounds: SessionTraceTimeBounds,
        live: Bool,
        labelWidth: CGFloat, plotWidth: CGFloat, prepared: SessionTracePreparationCache.Prepared
    ) -> some View {
        let slowest = prepared.slowestID
        let childIDs = prepared.parentIDs
        let last = items.last?.row.id
        return ScrollViewReader { vertical in
            ScrollView(.vertical) {
                HStack(alignment: .top, spacing: 0) {
                    SessionTraceRowWindow(viewport: rowViewport.rowWindow, items: items) { row, depth in
                        stepLabel(
                            row, depth: depth,
                            hasChildren: childIDs.contains(row.id)
                        )
                        .modifier(
                            SessionTraceHover(enabled: isVisible) {
                                detail(row, owner: row.parentID.flatMap { prepared.byID[$0] }, origin: bounds.origin)
                            }
                        )
                        .id("trace-label:" + row.id)
                    }.frame(width: labelWidth)
                    Color.dockBorderLight.frame(width: 0.5)
                    clock(live) { now in
                        let frame = frame(bounds, now: now, plotWidth: plotWidth)
                        bars(items, frame: frame, now: now, slowest: slowest, plotWidth: plotWidth, prepared: prepared)
                    }
                }
                .frame(height: CGFloat(items.count) * rowHeight)
                .background { SessionTraceViewportObserver(viewport: rowViewport) }
                .background {
                    SessionTraceScrollObserver(scroll: nil) { if isVisible { follow = false } }
                }
                Color.clear.frame(height: 0)
                    .id("trace-vertical-tail")
                if items.isEmpty {
                    Text("No matching steps").dockFont(.body)
                        .foregroundStyle(Color.dockSecondaryText).dockPadding(20)
                }
            }
            .frame(maxHeight: .infinity)
            // Live keeps the end of the waterfall in view as rows arrive.
            .onChange(of: last) { _, id in
                guard follow, id != nil else { return }
                withAnimation(animates ? .dockEase(duration: 0.25) : nil) {
                    vertical.scrollTo("trace-vertical-tail", anchor: .bottom)
                }
            }
            .onChange(of: follow) { _, value in
                guard value, last != nil else { return }
                vertical.scrollTo("trace-vertical-tail", anchor: .bottom)
            }
            .onAppear {
                if follow, last != nil { vertical.scrollTo("trace-vertical-tail", anchor: .bottom) }
            }
            .onChange(of: selectionRevision) { _, _ in
                guard let id = selectedRowID else { return }
                Task { @MainActor in
                    await Task.yield()
                    guard selectedRowID == id else { return }
                    guard let index = items.firstIndex(where: { $0.row.id == id }) else { return }
                    rowViewport.scroll(to: index, centered: true)
                }
            }
        }
    }

    private func bars(
        _ items: [(row: SessionTraceRow, depth: Int)], frame: Frame, now: Date, slowest: String?, plotWidth: CGFloat,
        prepared: SessionTracePreparationCache.Prepared
    ) -> some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                VStack(spacing: 0) {
                    SessionTraceRowWindow(viewport: rowViewport.rowWindow, items: items) { row, _ in
                        barRow(
                            row, frame: frame, now: now, slowest: row.id == slowest,
                            owner: row.parentID.flatMap { prepared.byID[$0] }, plotWidth: plotWidth)
                    }
                    HStack {
                        Spacer(minLength: 0)
                        Color.clear.frame(width: 1, height: 1).id("trace-tail")
                    }
                }
                .frame(width: frame.width)
                .background(alignment: .topLeading) {
                    SessionTracePlotViewport(
                        scroll: scroll, viewport: rowViewport,
                        width: plotWidth, height: CGFloat(items.count) * rowHeight
                    ) { offset, height in
                        grid(
                            width: plotWidth, height: height, scale: frame.scale,
                            playhead: frame.playhead, offset: offset)
                    }
                }
                .background {
                    SessionTraceScrollObserver(scroll: scroll) { if isVisible { follow = false } }
                }
                .overlay(alignment: .topLeading) {
                    SessionTraceRowWindow(viewport: rowViewport.rowWindow, items: items) { row, _ in
                        edgeRow(
                            row, frame: frame, now: now, plotWidth: plotWidth,
                            owner: row.parentID.flatMap { prepared.byID[$0] })
                    }
                    .frame(width: plotWidth)
                    .modifier(SessionTracePinnedToViewport(scroll: scroll))
                    .accessibilityHidden(true)
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 3).onChanged { _ in follow = false }
            )
            .onChange(of: frame.span.rounded(.down)) { _, _ in
                if follow {
                    withAnimation(animates ? .dockEase(duration: 0.35) : nil) {
                        reader.scrollTo("trace-tail", anchor: .trailing)
                    }
                }
            }
            .onAppear { if follow { reader.scrollTo("trace-tail", anchor: .trailing) } }
            .onChange(of: follow) { _, value in
                if value { reader.scrollTo("trace-tail", anchor: .trailing) }
            }
            .task(id: selectionRevision) {
                await Task.yield()
                guard !Task.isCancelled,
                    let row = items.first(where: { $0.row.id == selectedRowID })?.row,
                    let start = row.start, let elapsed = row.elapsed(at: now)
                else { return }
                scroll.reveal(
                    SessionTraceBarLayout(
                        offset: start.timeIntervalSince(frame.origin), elapsed: elapsed,
                        scale: frame.scale, contentWidth: frame.width))
            }
        }
    }

    private func stepLabel(_ row: SessionTraceRow, depth: Int, hasChildren: Bool) -> some View {
        #if DEBUG
            let _ = evaluation?("timeline-label", 0)
        #endif
        return HStack(spacing: 4) {
            if hasChildren {
                Button {
                    withAnimation(animates ? .dockEase(duration: 0.2) : nil) {
                        if !disclosureOverrides.insert(row.id).inserted { disclosureOverrides.remove(row.id) }
                    }
                } label: {
                    DockIcon(.caretRight, size: 10, color: .dockSecondaryText)
                        .rotationEffect(
                            .degrees(isCollapsed(row) && query.isEmpty ? 0 : 90)
                        )
                        .frame(width: 16, height: 28)
                }
                .buttonStyle(.dockHover).disabled(!query.isEmpty)
                .accessibilityLabel(
                    "\(isCollapsed(row) ? "Expand" : "Collapse") \(row.title)")
            } else {
                Color.clear.frame(width: 16)
            }
            Button {
                select(row.id)
            } label: {
                HStack(spacing: 7) {
                    stepIcon(row)
                        .frame(width: 20, height: 20)
                        .background(tile(row), in: RoundedRectangle(cornerRadius: 5))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title(row))
                            .dockFont(.body, weight: hasChildren ? .semibold : .regular)
                            .foregroundStyle(row.kind == .model ? Color.dockSecondaryText : Color.dockPrimaryText)
                            .lineLimit(1)
                        if row.kind == .agent || row.failed || row.active {
                            Text(row.active ? "Running" : row.status)
                                .dockFont(.metadata).foregroundStyle(statusColor(row)).lineLimit(1)
                        }
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 0)
                }
                .frame(height: rowHeight).contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            if row.kind == .agent, let related = row.relatedSessionID,
                row.crewProfileID != nil || availableSessionIDs.contains(related)
            {
                Button {
                    openSession(related, row.crewProfileID)
                } label: {
                    DockIcon(.arrowSquareOut, size: 11, color: Color.dockSecondaryText)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.dockHover)
                .accessibilityLabel("Open \(row.title)'s conversation")
            }
        }
        .dockPadding(.leading, CGFloat(min(depth, 5)) * 14)
        .dockPadding(.trailing, 8)
        .background {
            Canvas { context, size in
                guard depth > 0 else { return }
                var path = Path()
                for level in 0..<min(depth, 5) {
                    let x = CGFloat(level) * 14 + 8
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                }
                context.stroke(path, with: .color(Color.dockBorderLight), lineWidth: 0.5)
            }.allowsHitTesting(false)
        }
        .frame(height: rowHeight)
        .background(selectedRowID == row.id ? Color.dockSurface2 : Color.clear)
    }

    private func barTiming(
        _ row: SessionTraceRow, frame: Frame, now: Date
    ) -> (full: TimeInterval?, visible: TimeInterval?, offset: TimeInterval) {
        let full = row.elapsed(at: now)
        let offset = row.start?.timeIntervalSince(frame.origin) ?? 0
        let visible =
            frame.replayTime.map { time in
                full.flatMap { SessionTraceReplay.visibleElapsed(offset: offset, elapsed: $0, at: time) }
            } ?? full
        return (full, visible, offset)
    }

    private func barRow(
        _ row: SessionTraceRow, frame: Frame, now: Date, slowest: Bool, owner: SessionTraceRow?, plotWidth: CGFloat
    ) -> some View {
        #if DEBUG
            let _ = evaluation?("timeline-bar", 0)
        #endif
        let timing = barTiming(row, frame: frame, now: now)
        return ZStack(alignment: .leading) {
            if row.start != nil, let elapsed = timing.visible {
                let layout = SessionTraceBarLayout(
                    offset: timing.offset, elapsed: elapsed, scale: frame.scale, contentWidth: frame.width)
                SessionTraceViewportSide(scroll: scroll, layout: layout, plotWidth: plotWidth) { side in
                    ZStack(alignment: .leading) {
                        Button {
                            select(row.id)
                        } label: {
                            bar(row, width: layout.width)
                        }
                        .buttonStyle(.dockHover)
                        HStack(spacing: 6) {
                            Text(barLabel(row, elapsed: elapsed)).dockFont(.metadata).monospacedDigit()
                                .foregroundStyle(Color.dockSecondaryText)
                            if slowest, frame.replayTime.map({ $0 >= timing.offset + (timing.full ?? 0) }) ?? true {
                                Text("Slowest")
                                    .dockStatusPill(tint: DockAccentColor.amber.fill)
                            }
                        }
                        .fixedSize()
                        .offset(x: layout.width + 6).allowsHitTesting(false)
                    }
                    .opacity(side == nil ? 1 : 0)
                    .allowsHitTesting(side == nil)
                }
                .offset(x: layout.x)
            }
        }
        .frame(width: frame.width, height: rowHeight, alignment: .leading)
        .contentShape(Rectangle())
        .modifier(SessionTraceHover(enabled: isVisible) { detail(row, owner: owner, origin: frame.origin) })
        .background(selectedRowID == row.id ? Color.dockSurface2 : Color.clear)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(row.title), \(row.status), \(timing.full.map(time) ?? "timing unavailable"), \(row.timing.rawValue) timing"
        )
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { select(row.id) }
    }

    private func edgeRow(
        _ row: SessionTraceRow, frame: Frame, now: Date, plotWidth: CGFloat, owner: SessionTraceRow?
    ) -> some View {
        let timing = barTiming(row, frame: frame, now: now)
        // A visible bar has no edge button. Reserve its slot anyway so later
        // rows with missing timing or offscreen buttons stay beside their label.
        return ZStack(alignment: .leading) {
            if row.start != nil, let elapsed = timing.visible {
                let layout = SessionTraceBarLayout(
                    offset: timing.offset, elapsed: elapsed, scale: frame.scale, contentWidth: frame.width)
                SessionTraceViewportSide(scroll: scroll, layout: layout, plotWidth: plotWidth) { side in
                    if let side {
                        Button {
                            select(row.id)
                        } label: {
                            Label(
                                barLabel(row, elapsed: elapsed),
                                systemImage: side == .earlier ? "arrow.left" : "arrow.right"
                            )
                            .dockFont(.metadata).monospacedDigit()
                        }
                        .buttonStyle(.dockCompact)
                        .accessibilityHint(
                            side == .earlier
                                ? "Show this step earlier in the timeline" : "Show this step later in the timeline"
                        )
                        .modifier(
                            SessionTraceHover(enabled: isVisible) { detail(row, owner: owner, origin: frame.origin) }
                        )
                        .dockPadding(.horizontal, 6)
                        .frame(maxWidth: .infinity, alignment: side == .earlier ? .leading : .trailing)
                    }
                }
            } else if row.start == nil || timing.full == nil {
                // Missing intervals stay explicit; future replay steps remain hidden.
                Text(row.active ? "Running · timing unavailable" : "No timing")
                    .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                    .dockPadding(.leading, 8)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: plotWidth, height: rowHeight, alignment: .leading)
    }

    private func bar(_ row: SessionTraceRow, width: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 4)
        let fill: Color =
            row.failed
            ? DockAccentColor.coral.fill
            : row.kind == .turn ? Color.dockSecondaryText : tone(row).fill
        let opacity: Double =
            switch row.kind {
            case .turn: 0.22
            case .thinking, .marker: 0.55
            case .agent: 0.5
            case .model: 0.75
            default: 0.9
            }
        return shape.fill(fill.opacity(opacity))
            .overlay {
                if row.kind == .turn || row.kind == .agent {
                    SessionTraceHatching()
                        .stroke(fill.opacity(0.5), lineWidth: 0.6)
                        .clipShape(shape)
                }
            }
            .overlay(alignment: .trailing) {
                if row.active {
                    Capsule().fill(tone(row).color).frame(width: 2).dockPadding(.vertical, 2)
                }
            }
            .overlay {
                shape.stroke(
                    selectedRowID == row.id ? Color.dockPrimaryText : Color.clear, lineWidth: 1.5)
            }
            .overlay {
                if row.failed, width > 18 {
                    DockIcon(.x, size: 10, color: .dockOnAccentText).accessibilityHidden(true)
                }
            }
            .frame(width: width, height: row.kind == .turn ? 16 : 18)
            .animation(animates && row.active ? .linear(duration: 0.1) : nil, value: width)
            .contentShape(Rectangle())
    }

    private func grid(width: CGFloat, height: CGFloat, scale: CGFloat, playhead: CGFloat?, offset: CGFloat)
        -> some View
    {
        Canvas { context, _ in
            let step = Self.tickStep(scale)
            for tick in stride(
                from: floor(offset / scale / step) * step, through: Double((offset + width) / scale), by: step)
            {
                var path = Path()
                path.move(to: CGPoint(x: tick * scale - offset, y: 0))
                path.addLine(to: CGPoint(x: tick * scale - offset, y: height))
                context.stroke(path, with: .color(Color.dockBorderLight), lineWidth: 0.5)
            }
            if let playhead {
                var path = Path()
                path.move(to: CGPoint(x: playhead - offset, y: 0))
                path.addLine(to: CGPoint(x: playhead - offset, y: height))
                context.stroke(
                    path, with: .color(Color.dockPrimaryText.opacity(0.65)), lineWidth: 1)
            }
        }.frame(width: width, height: height).allowsHitTesting(false)
    }

    // MARK: Detail

    private func detail(_ row: SessionTraceRow, owner: SessionTraceRow?, origin: Date) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                stepIcon(row)
                    .frame(width: 24, height: 24)
                    .background(tile(row), in: RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title(row)).dockFont(.body, weight: .semibold).lineLimit(2)
                    if let subtitle = detailSubtitle(row, owner: owner) {
                        Text(subtitle).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                            .lineLimit(2).truncationMode(.middle)
                    }
                }
                .layoutPriority(1)
                statusPill(row)
                Spacer(minLength: 4)

            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    detailGrid(row, origin: origin, now: Date())
                    detailSection("Last reported", icon: .pulse, row.activity, .input, row)
                    detailSection(row.kind == .agent ? "Goal" : "Input", icon: .arrowLineDown, row.input, .input, row)
                    detailSection(
                        row.kind == .agent ? "Summary" : "Result", icon: row.failed ? .xCircle : .arrowLineUp,
                        row.result, .result, row)
                    detailSection("Diff", icon: .gitDiff, row.diff, .diff, row)
                    if let related = row.relatedSessionID {
                        if row.crewProfileID != nil || availableSessionIDs.contains(related) {
                            Button("Open conversation") { openSession(related, row.crewProfileID) }
                                .buttonStyle(.dockLink)
                        } else {
                            Text("Session · " + related).dockFont(.metadata)
                                .textSelection(.enabled)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .dockPadding(12)
        .frame(width: 340, height: 260)
        .accessibilityIdentifier("timeline-step-preview")
    }

    private func statusPill(_ row: SessionTraceRow) -> some View {
        let color = statusColor(row)
        return Text(row.status)
            .dockStatusPill(tint: color)
            .lineLimit(1).fixedSize()
            .accessibilityLabel(row.status)
    }

    private func detailGrid(_ row: SessionTraceRow, origin: Date, now: Date) -> some View {
        var cells: [(String, String)] = []
        if row.kind != .marker, let duration = row.elapsed(at: now) {
            cells.append(("Duration", time(duration)))
        }
        if let start = row.start {
            cells.append(("Started", "+" + time(max(0, start.timeIntervalSince(origin)))))
        }
        if let value = row.inputTokens { cells.append(("Tokens in", compact(value))) }
        if let value = row.outputTokens { cells.append(("Tokens out", compact(value))) }
        if let value = row.apiCalls { cells.append(("Model calls", "\(value)")) }
        cells.append(
            (
                "Timing",
                row.kind == .model
                    ? "Derived"
                    : row.timing == .runtime
                        ? "Runtime" : row.timing == .observed ? "Observed" : "Unavailable"
            ))
        return LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3),
            alignment: .leading, spacing: 10
        ) {
            ForEach(cells, id: \.0) { cell in
                VStack(alignment: .leading, spacing: 2) {
                    Text(cell.0).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                    Text(cell.1).dockFont(size: 14, weight: .medium).monospacedDigit()
                }
                .accessibilityElement(children: .combine)
            }
        }
        .dockPadding(10)
        .dockWell(.sunken)
    }

    /// Owner agent and the tool's file or command context, when they add something.
    private func detailSubtitle(_ row: SessionTraceRow, owner parent: SessionTraceRow?) -> String? {
        let owner = parent?.kind == .agent ? parent : nil
        let parts = [
            owner.map { $0.title + ($0.model.map { " · " + $0 } ?? "") } ?? (row.kind == .agent ? row.model : nil),
            row.context.flatMap { $0.isEmpty || $0 == row.title ? nil : $0 },
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder private func detailSection(
        _ title: String, icon: Ph, _ value: String?,
        _ section: SessionTraceProjection.DetailSection, _ row: SessionTraceRow
    ) -> some View {
        if let value, !value.isEmpty {
            let sample = value.prefix(1500)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    DockIcon(icon, size: 11, color: row.failed ? .dockDestructive : .dockSecondaryText)
                    Text(title).dockFont(.metadata, weight: .semibold)
                    Spacer(minLength: 0)
                    if sample.endIndex != value.endIndex {
                        DockCopyButton(
                            value, accessibilityLabel: "Copy full \(title.lowercased())", presentation: .toolbarIcon
                        )
                        .buttonStyle(.dockHover)
                    }
                }
                Text(sample.endIndex == value.endIndex ? String(sample) : String(sample) + "…")
                    .dockFont(.body).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Footer

    private func footer(_ turn: SessionTraceTurn) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DockSpacing.tight) {
                replayControls(turn)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 8)
                footerLegend(turn)
            }
            VStack(alignment: .leading, spacing: DockSpacing.tight) {
                replayControls(turn)
                footerLegend(turn)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
        .dockPadding(.vertical, 4)
        .overlay(alignment: .top) { Color.dockBorderLight.frame(height: 0.5) }
    }

    private func replayControls(_ turn: SessionTraceTurn) -> some View {
        let finished = !turn.rows.contains(where: \.active) && turn.rows.contains { $0.start != nil }
        let span = extent(turn)
        return DockChipFlow(hugsContent: true) {
            Button {
                let now = Date()
                var next = replay ?? SessionTraceReplay(speed: speed)
                if next.playing(at: now, span: span) {
                    next.pause(at: now, span: span)
                } else {
                    if replay == nil { fit() }
                    next.play(at: now, span: span)
                }
                replay = next
            } label: {
                DockIconLabel(
                    replay?.resumedAt != nil ? "Pause" : "Replay",
                    icon: replay?.resumedAt != nil ? .pause : .play
                )
            }
            .buttonStyle(.dockSecondary)
            .disabled(!finished)
            .help(finished ? "Replay this request" : "Replay is available once the request finishes")
            .accessibilityLabel(replay?.resumedAt != nil ? "Pause replay" : "Play replay")
            DockIconButton(icon: .arrowCounterClockwise, label: "Replay from the start", hasBackground: false) {
                if replay == nil { fit() }
                replay = SessionTraceReplay(resumedAt: Date(), speed: speed)
            }
            .disabled(!finished)
            DockMenu {
                ForEach(speeds, id: \.self) { value in
                    Button {
                        speed = value
                        replay?.setSpeed(value, at: Date(), span: span)
                    } label: {
                        if value == speed {
                            DockIconLabel(speedLabel(value), icon: .check)
                        } else {
                            Text(speedLabel(value))
                        }
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Text(speedLabel(speed)).monospacedDigit()
                    DockIcon(.caretDown, size: 10, color: .dockSecondaryText).accessibilityHidden(true)
                }
                .dockFont(.control)
                .dockToolInset()
            }
            .fixedSize()
            .disabled(!finished).help("Replay speed")
            .accessibilityLabel("Replay speed")
            .accessibilityValue(speedLabel(speed))
            if replay != nil {
                Button("Exit replay") { replay = nil }.buttonStyle(.dockSecondary)
            }
        }
    }

    private func footerLegend(_ turn: SessionTraceTurn) -> some View {
        HStack(spacing: 6) {
            coverage(turn)
            legend("Model", fills: [DockAccentColor.violet.fill.opacity(0.75)])
            legend(
                "Tools",
                fills: [DockAccentColor.teal, .orange, .blue].map { $0.fill.opacity(0.9) })
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func legend(_ title: String, fills: [Color]) -> some View {
        HStack(spacing: 4) {
            HStack(spacing: 0) {
                ForEach(fills.indices, id: \.self) { fills[$0].frame(width: 12 / CGFloat(fills.count)) }
            }
            .frame(width: 12, height: 8).clipShape(RoundedRectangle(cornerRadius: 2))
            Text(title).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
        }
        .fixedSize()
    }

    @ViewBuilder private func coverage(_ turn: SessionTraceTurn) -> some View {
        if !connected {
            Label("Not current", systemImage: "wifi.slash")
                .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).fixedSize()
                .help("Not connected to Hermes · this timeline is not current")
        } else if turn.rows.contains(where: { $0.kind != .turn && $0.timing == .unavailable }) {
            Image(systemName: "clock.badge.questionmark")
                .foregroundStyle(Color.dockSecondaryText)
                .help("Partial trace · some steps have no timing")
                .accessibilityLabel("Partial trace, some steps have no timing")
        }
    }

    // MARK: Helpers

    private func fit() {
        if let turn = currentTurn { fittedSpan = extent(turn) }
        fitted = true
        isZoomed = false
        follow = false
        scroll.reset()
    }

    private func revealStep(_ id: String?) {
        guard let id else { return }
        laneFilter = nil
        search = ""
        query = ""
        select(id)
    }

    private func select(_ id: String?) {
        if id != nil { follow = false }
        if let id, let turn = currentTurn {
            let byID = (wantsAllWorker ? allActivity?.prepared : nil)?.byID ?? preparation.prepare(turn).byID
            var parent = byID[id]?.parentID
            var visited = Set<String>()
            while let ancestor = parent, visited.insert(ancestor).inserted {
                if let row = byID[ancestor], isCollapsed(row) {
                    if !disclosureOverrides.insert(ancestor).inserted { disclosureOverrides.remove(ancestor) }
                }
                parent = byID[ancestor]?.parentID
            }
        }
        withAnimation(animates ? .dockEase(duration: 0.2) : nil) { selectedRowID = id }
        selectionRevision &+= 1
    }
    private func extent(_ turn: SessionTraceTurn) -> Double {
        let bounds = (wantsAllWorker ? allActivity?.prepared : nil)?.bounds ?? preparation.prepare(turn).bounds
        return bounds.span(at: .now)
    }

    private func statusColor(_ row: SessionTraceRow) -> Color {
        if row.failed { return .dockDestructive }
        if row.outcome == "Succeeded" { return .dockSuccess }
        if row.active { return .dockInfo }
        return .dockSecondaryText
    }

    private func barLabel(_ row: SessionTraceRow, elapsed: Double) -> String {
        if row.kind == .marker { return "Event" }
        // Restored steps carry only Hermes' finish stamp; never print a made-up 0s.
        if !row.active, row.duration == nil, row.start != nil, row.start == row.end { return "Finished" }
        let tokens = [row.inputTokens, row.outputTokens].compactMap { $0 }
        return tokens.isEmpty
            ? time(elapsed) : time(elapsed) + " · " + compact(tokens.reduce(0, +)) + " tok"
    }

    /// Leave room for readable compact labels.
    nonisolated static func tickStep(_ scale: CGFloat) -> Double {
        let target = 96 / Double(max(scale, 0.0001))
        let steps: [Double] = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600]
        return steps.first { $0 >= target } ?? ceil(target / 3600) * 3600
    }
    nonisolated static func tickLabel(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let parts = [(total / 3600, "h"), (total % 3600 / 60, "m"), (total % 60, "s")]
            .filter { $0.0 > 0 }.map { "\($0.0)\($0.1)" }
        return parts.isEmpty ? "0s" : parts.joined(separator: " ")
    }
    private func time(_ seconds: Double) -> String {
        if seconds >= 60 {
            return String(format: "%dm %02ds", Int(seconds) / 60, Int(seconds) % 60)
        }
        return seconds < 10 ? String(format: "%.1fs", seconds) : String(format: "%.0fs", seconds)
    }
    private func compact(_ value: Int) -> String {
        if value >= 1_000_000 { return String(format: "%.1fM", Double(value) / 1_000_000) }
        if value >= 1_000 { return String(format: "%.1fk", Double(value) / 1_000) }
        return "\(value)"
    }
    private func speedLabel(_ value: Double) -> String {
        value == value.rounded() ? String(format: "%.0f×", value) : String(format: "%.1f×", value)
    }
    /// Same glyphs as the chat's activity list, file tools included.
    /// The dispatched Bot, when the row names one Herm knows.
    private func bot(_ row: SessionTraceRow) -> BotSummary? {
        guard row.kind == .agent, let id = row.crewProfileID else { return nil }
        return router?.bots?.bots.first { $0.id == id }
    }
    /// Transcript fallbacks such as "Bot Chat" give way to the Bot's real name.
    private func title(_ row: SessionTraceRow) -> String { bot(row)?.name ?? row.title }
    @ViewBuilder private func stepIcon(_ row: SessionTraceRow) -> some View {
        if !row.failed, let bot = bot(row) {
            BotAvatarView(bot: bot, imageData: router?.bots?.avatarImages[bot.id], size: 18, animated: false)
        } else if !row.failed, let name = row.toolName, TurnActivityView.isFileTool(name),
            let path = row.context,
            let image = ArtifactFileIcon.inlineImage(forPath: path, size: 14)
        {
            Image(nsImage: image).frame(width: 16, height: 16)
        } else {
            DockIcon(
                icon(row), size: 13,
                color: row.failed
                    ? Color.dockDestructive
                    : row.kind == .turn ? Color.dockSecondaryText : tone(row).color)
        }
    }
    private func tile(_ row: SessionTraceRow) -> Color {
        row.kind == .turn ? Color.dockSurface2 : tone(row).fill.opacity(0.16)
    }
    private func icon(_ row: SessionTraceRow) -> Ph {
        if row.failed { return .xCircle }
        switch row.kind {
        case .turn: return .chatText
        case .agent: return .usersThree
        case .model: return .cpu
        case .tool: return row.toolName.map(TurnActivityView.icon(for:)) ?? .wrench
        case .thinking: return .brain
        case .compaction: return .arrowsInSimple
        case .marker: return .dotOutline
        }
    }
    /// Tools take their type's hue; delegates and model calls take their owner's.
    private func tone(_ row: SessionTraceRow) -> DockAccentColor {
        if row.failed { return .coral }
        switch row.kind {
        case .tool: return row.toolName.map(Self.toolTone) ?? .violet
        case .thinking: return .pink
        case .compaction: return .amber
        default: break
        }
        let owner = row.kind == .agent ? row.id : row.parentID ?? row.id
        guard owner.hasPrefix("agent:") else { return .violet }
        return DockAccentColor.identity(for: String(owner.dropFirst(6)))
    }
    /// Follows the chat's icon families so a glyph and its bar always agree.
    static func toolTone(_ name: String) -> DockAccentColor {
        switch TurnActivityView.icon(for: name) {
        case .terminal: .teal
        case .pencilSimple: .orange
        case .fileText: .blue
        case .magnifyingGlass: .cyan
        case .image: .tangerine
        case .listChecks: .amber
        case .usersThree: .pink
        case .globe: .indigo
        case .brain: .green
        default:
            // Coral stays reserved for failures.
            DockAccentColor.identity(for: name.lowercased()) == .coral
                ? .violet : DockAccentColor.identity(for: name.lowercased())
        }
    }
}

private struct SessionTraceHatching: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        for x in stride(from: -rect.height, through: rect.width, by: 7) {
            path.move(to: CGPoint(x: x, y: rect.height))
            path.addLine(to: CGPoint(x: x + rect.height, y: 0))
        }
        return path
    }
}

/// Trackpad/wheel navigation must release follow just like dragging the scrollbar.
@MainActor final class SessionTraceScroll: ObservableObject {
    @Published var x: CGFloat = 0
    weak var host: NSView?

    func reveal(_ bar: SessionTraceBarLayout) {
        guard let scroll = host?.enclosingScrollView, let document = scroll.documentView,
            let x = bar.revealOffset(in: scroll.contentView.bounds, contentWidth: document.bounds.width)
        else { return }
        move(to: x, in: scroll)
    }

    func reset() { show(x: 0) }

    func show(x: CGFloat) {
        guard let scroll = host?.enclosingScrollView, let document = scroll.documentView else { return }
        move(to: max(0, min(x, document.bounds.width - scroll.contentView.bounds.width)), in: scroll)
    }

    private func move(to x: CGFloat, in scroll: NSScrollView) {
        scroll.contentView.scroll(to: NSPoint(x: x, y: scroll.contentView.bounds.minY))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
}

/// Native scrolling places the bars. Only crossing a viewport edge changes a row's presentation.
private struct SessionTraceViewportSide<Content: View>: View {
    let scroll: SessionTraceScroll
    let layout: SessionTraceBarLayout
    let plotWidth: CGFloat
    @ViewBuilder let content: (SessionTraceBarLayout.Offscreen?) -> Content
    @State private var side: SessionTraceBarLayout.Offscreen?

    var body: some View {
        content(side).onReceive(
            scroll.$x.map { layout.offscreen(in: CGRect(x: $0, y: 0, width: plotWidth, height: 1)) }
                .removeDuplicates()
        ) { next in
            if side != next { side = next }
        }
    }
}

private struct SessionTracePinnedToViewport: ViewModifier {
    @ObservedObject var scroll: SessionTraceScroll
    func body(content: Content) -> some View { content.offset(x: scroll.x) }
}

/// Observes horizontal position only where drawing depends on it.
private struct SessionTraceScrolled<Content: View>: View {
    @ObservedObject var scroll: SessionTraceScroll
    @ViewBuilder let content: (CGFloat) -> Content
    var body: some View { content(scroll.x) }
}

/// Reads the native horizontal scroll position (programmatic scrolls included)
/// and reports user wheel scrolling on either axis, which turns Live off.
private struct SessionTraceScrollObserver: NSViewRepresentable {
    let scroll: SessionTraceScroll?
    let onUserScroll: () -> Void
    func makeNSView(context: Context) -> Observer {
        let view = Observer()
        view.scroll = scroll
        view.onUserScroll = onUserScroll
        return view
    }
    func updateNSView(_ view: Observer, context: Context) {
        view.scroll = scroll
        view.onUserScroll = onUserScroll
    }
    static func dismantleNSView(_ view: Observer, coordinator: ()) { view.stop() }

    final class Observer: NSView {
        var scroll: SessionTraceScroll?
        var onUserScroll: (() -> Void)?
        private var monitor: Any?
        private var boundsObserver: NSObjectProtocol?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            if let clip = enclosingScrollView?.contentView {
                clip.postsBoundsChangedNotifications = true
                boundsObserver = NotificationCenter.default.addObserver(
                    forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report() }
                }
                report()
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) {
                [weak self] event in
                if let self, let window = self.window, event.window === window,
                    let clip = self.enclosingScrollView,
                    clip.bounds.contains(clip.convert(event.locationInWindow, from: nil)),
                    abs(event.scrollingDeltaX) > 0 || abs(event.scrollingDeltaY) > 0,
                    event.momentumPhase.isEmpty
                {
                    self.onUserScroll?()
                }
                return event
            }
        }
        private func report() {
            guard let clip = enclosingScrollView?.contentView, let scroll else { return }
            scroll.host = self
            let x = max(0, clip.bounds.origin.x)
            if abs(scroll.x - x) > 0.25 { scroll.x = x }
        }
        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
            monitor = nil
            boundsObserver = nil
        }
    }
}
