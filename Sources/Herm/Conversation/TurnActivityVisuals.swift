import SwiftUI

/// What a finished turn spent its time on, from the recorded steps only.
struct TurnActivityDigest: Equatable {
    enum Kind: Int, CaseIterable {
        case thinking, reading, editing, command, web, agents, other

        init(_ toolName: String) {
            if toolName == ActiveToolCall.thinkingName {
                self = .thinking
                return
            }
            switch TurnActivityView.icon(for: toolName) {
            case .terminal: self = .command
            case .pencilSimple: self = .editing
            case .fileText, .magnifyingGlass, .image: self = .reading
            case .usersThree: self = .agents
            case .globe: self = .web
            default: self = .other
            }
        }

        var icon: Ph {
            switch self {
            case .thinking: .brain
            case .reading: .fileText
            case .editing: .pencilSimple
            case .command: .terminal
            case .web: .globe
            case .agents: .usersThree
            case .other: .wrench
            }
        }

        /// Thinking stays neutral so the hues belong to work that touched something.
        var accent: DockAccentColor? {
            switch self {
            case .thinking: nil
            case .reading: .teal
            case .editing: .amber
            case .command: .blue
            case .web: .violet
            case .agents: .pink
            case .other: .cyan
            }
        }

        func label(_ count: Int) -> String {
            let noun =
                switch self {
                case .thinking: "thought"
                case .reading: "read"
                case .editing: "edit"
                case .command: "command"
                case .web: "web step"
                case .agents: "agent step"
                case .other: "other step"
                }
            return "\(count) \(noun)\(count == 1 ? "" : "s")"
        }
    }

    struct Count: Equatable, Identifiable {
        let kind: Kind
        var count: Int
        var id: Int { kind.rawValue }
    }

    /// One step's place in the turn, as fractions of the measured span.
    struct Mark: Equatable {
        let kind: Kind
        let start: Double
        let end: Double
        let failed: Bool
    }

    private(set) var counts: [Count] = []
    private(set) var marks: [Mark] = []
    private(set) var added = 0
    private(set) var removed = 0
    private(set) var failures = 0

    init(_ activity: [ActiveToolCall]) {
        let steps = activity.filter { $0.name != ActiveToolCall.compactionName }
        counts = Self.counts(steps)
        var timed: [(call: ActiveToolCall, end: Date)] = []
        for call in steps {
            if call.didFail { failures += 1 }
            if let stats = call.diffStats {
                added += stats.added
                removed += stats.removed
            }
            if call.traceTiming != .unavailable, let end = call.completedAt, end >= call.startedAt {
                timed.append((call, end))
            }
        }
        // A partial timeline would misplace the remaining steps, so draw all of them or none.
        guard steps.count >= 3, timed.count == steps.count,
            let start = timed.map(\.call.startedAt).min(), let end = timed.map(\.end).max(),
            end.timeIntervalSince(start) >= 1
        else { return }
        let span = end.timeIntervalSince(start)
        marks = timed.map { call, end in
            Mark(
                kind: Kind(call.name), start: call.startedAt.timeIntervalSince(start) / span,
                end: end.timeIntervalSince(start) / span, failed: call.didFail)
        }
    }

    /// Counts alone, cheap enough for every update of a running turn.
    static func counts(_ activity: [ActiveToolCall]) -> [Count] {
        var totals: [Kind: Int] = [:]
        for call in activity where call.name != ActiveToolCall.compactionName {
            totals[Kind(call.name), default: 0] += 1
        }
        return Kind.allCases.compactMap { kind in totals[kind].map { Count(kind: kind, count: $0) } }
    }

    var spokenSummary: String {
        var parts = counts.map { $0.kind.label($0.count) }
        if added + removed > 0 { parts.append("\(added) lines added, \(removed) removed") }
        if failures > 0 { parts.append("\(failures) failed") }
        return parts.joined(separator: ", ")
    }
}

/// A finished turn at a glance: when each step ran, then what the steps were.
struct TurnActivityRibbon: View {
    let digest: TurnActivityDigest

    var body: some View {
        VStack(alignment: .leading, spacing: DockSpacing.tight) {
            if !digest.marks.isEmpty {
                Canvas { context, size in
                    context.fill(
                        Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2),
                        with: .color(.dockBorderLight))
                    for mark in digest.marks {
                        let width = max(3, (mark.end - mark.start) * size.width - 1)
                        let x = min(mark.start * size.width, size.width - width)
                        context.fill(
                            Path(
                                roundedRect: CGRect(x: x, y: 0, width: width, height: size.height),
                                cornerRadius: min(width, size.height) / 2),
                            with: .color(mark.kind.accent?.fill ?? .dockMetadataText))
                    }
                    // A failure marks where its step ended, so a long one does not read as an alarm.
                    // Ticks draw last so an overlapping step cannot cover them.
                    for mark in digest.marks where mark.failed {
                        let x = min(max(0, mark.end * size.width - 3), size.width - 3)
                        context.fill(
                            Path(CGRect(x: x, y: 0, width: 3, height: size.height)), with: .color(.dockDestructive))
                    }
                }
                .frame(maxWidth: 420)
                .frame(height: 5)
                .help("When each step ran during this turn")
            }
            DockChipFlow(spacing: DockSpacing.control) {
                ForEach(digest.counts) { item in
                    HStack(spacing: DockSpacing.micro) {
                        DockIcon(item.kind.icon, size: 11, color: item.kind.accent?.color ?? .dockMetadataText)
                        Text(item.kind.label(item.count))
                    }
                }
                if digest.added + digest.removed > 0 {
                    HStack(spacing: DockSpacing.micro) {
                        Text("+\(digest.added)").foregroundStyle(Color.dockSuccess)
                        Text("−\(digest.removed)").foregroundStyle(Color.dockDestructive)
                    }
                }
                if digest.failures > 0 {
                    HStack(spacing: DockSpacing.micro) {
                        DockIcon(.warningCircle, size: 11, color: .dockDestructive)
                        Text("\(digest.failures) failed").foregroundStyle(Color.dockDestructive)
                    }
                }
            }
            .dockFont(.metadata).monospacedDigit()
            .foregroundStyle(Color.dockMetadataText)
        }
        .dockPadding(.bottom, DockSpacing.tight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(digest.spokenSummary)
    }
}

/// Shared time axis for workers one step started. Only reported times are placed.
struct SubagentLanes: Equatable {
    let start: Date
    private let settledEnd: Date

    init?(_ workers: [HermesSubagent]) {
        let starts = workers.compactMap(\.startedAt)
        guard workers.count > 1, starts.count == workers.count, let start = starts.min() else { return nil }
        self.start = start
        settledEnd = workers.compactMap(Self.end).max() ?? start
    }

    static func end(_ worker: HermesSubagent) -> Date? {
        guard !worker.isRunning else { return nil }
        guard let start = worker.startedAt, let duration = worker.elapsed(at: start) else { return nil }
        return start.addingTimeInterval(duration)
    }

    /// Nil when the worker finished without a reported end.
    func range(_ worker: HermesSubagent, live: Bool, now: Date) -> ClosedRange<Double>? {
        guard let began = worker.startedAt, let ended = worker.isRunning ? now : Self.end(worker) else { return nil }
        let span = max(1, (live ? max(now, settledEnd) : settledEnd).timeIntervalSince(start))
        let lower = min(1, max(0, began.timeIntervalSince(start) / span))
        return lower...min(1, max(lower, ended.timeIntervalSince(start) / span))
    }
}

/// What the latest reply is doing now: a background process it started, otherwise its last step.
struct TurnCurrentStep: View {
    let activity: [ActiveToolCall]
    /// Off while the turn is open, which already lists its steps.
    let showsLast: Bool
    @ObservedObject var processes: SessionBackgroundProcesses

    struct Running: Equatable {
        let process: ProcessSummary
        /// Known only when this turn started the process, not when it just checked on it.
        let since: Date?
        let others: Int
    }

    /// Matched by the ID Hermes gave the process, so one left over from an earlier turn, such as
    /// a dev server, never makes a finished reply look busy.
    static func running(
        _ processes: [ProcessSummary], in activity: [ActiveToolCall]
    ) -> Running? {
        guard !processes.isEmpty else { return nil }
        let calls = activity.filter { $0.result != nil }
        let linked = processes.filter { process in
            !process.id.isEmpty && calls.contains { $0.result?.contains(process.id) == true }
        }
        guard let process = linked.last else { return nil }
        let start = calls.first {
            $0.name == "terminal" && $0.result.flatMap(DockModel.dispatchProcessID) == process.id
        }
        return Running(process: process, since: start?.startedAt, others: linked.count - 1)
    }

    static func lastStep(_ activity: [ActiveToolCall]) -> String? {
        activity.last {
            $0.name != ActiveToolCall.thinkingName && $0.name != ActiveToolCall.compactionName
        }.map { AgentActivityPresentation.toolActivityTitle(name: $0.name, context: $0.context) }
    }

    var body: some View {
        Group {
            if let running = Self.running(processes.running, in: activity) {
                HStack(spacing: 6) {
                    DockStatusDot(tone: .working, size: 7, pulses: true)
                    if let since = running.since {
                        ConversationRoughElapsedTime(since: since) { line(running, elapsed: $0) }
                    } else {
                        line(running, elapsed: nil)
                    }
                }
            } else if showsLast, let last = Self.lastStep(activity) {
                Text("· Last: \(last)").help(last)
            }
        }
        .dockFont(.metadata).monospacedDigit().lineLimit(1).truncationMode(.tail)
    }

    private func line(_ running: Running, elapsed: String?) -> some View {
        let name = AgentActivityPresentation.toolActivityTitle(name: "terminal", context: running.process.name)
        let detail = DockModel.safeUserDiagnostic(running.process.latestOutput ?? name)
        let state = [
            running.others > 0 ? "\(running.others + 1) running in background" : "Running in background",
            elapsed.map { "for \($0)" },
        ].compactMap { $0 }.joined(separator: " ")
        return Text("\(Text(state).foregroundStyle(Color.dockPrimaryText)) · \(detail)")
            .help("\(name)\n\(detail)")
    }
}

/// Workers without a roster avatar share a face seed and follow the selected appearance.
/// Only running workers animate.
struct SubagentAvatar: View {
    /// Keeps one recorded expression per appearance, with a different phase per worker.
    static let defaultFaceSeed = "subagent-25"

    let worker: HermesSubagent
    var bot: BotSummary?
    var imageData: Data?
    let state: DockStatusIconState
    var size: CGFloat = 26
    /// Off where the status is already written beside the avatar.
    var showsStatus = true
    var appearanceStore = BotAppearanceStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dockWorkspaceScale) private var workspaceScale

    private var isRunning: Bool { state == .running }

    var body: some View {
        // The working ring already says running; an uploaded picture has no ring.
        let hasRing = bot.map { BotAvatarView.showsHermFace(imageData, id: $0.id) } ?? true
        Group {
            if let bot {
                BotAvatarView(
                    bot: bot, imageData: imageData, size: size, animated: isRunning, animatesToolRing: true,
                    mood: isRunning ? .tool : .idle, orbits: false)
            } else {
                defaultFace
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if showsStatus, !isRunning || !hasRing {
                DockStatusIcon(state: state, size: 11)
                    .padding(1)
                    .background(Circle().fill(Color.dockOpaqueCanvas))
                    .offset(x: 3, y: 3)
                    .id(state)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .animation(DockMotion.animation(reduceMotion: reduceMotion), value: state)
        .help(bot?.name ?? "")
        .accessibilityHidden(true)
    }

    private var defaultFace: some View {
        let points = DockWorkspaceScale.points(size, scale: workspaceScale)
        let mood: BotMood = isRunning ? .tool : .idle
        return BotFaceMark(
            id: worker.id, size: points, animated: isRunning, mood: mood, showsToolRing: false,
            source: .profile(worker.profileID), faceSeed: Self.defaultFaceSeed, appearanceStore: appearanceStore
        )
        .botStatusMotion(
            BotStatusMotion(mood: mood), size: points, profileID: worker.profileID, mood: mood, beatID: worker.id
        )
        .overlay {
            if isRunning {
                DockLayerMotion(kind: .botToolRing(avatarSize: points), color: .dockAccent)
                    .frame(width: points * 1.2, height: points * 1.2)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// Workers one step started, from Hermes' own subagent state. Each opens its journal.
/// Rows keep their start order so finishing workers never move under the pointer.
struct SubagentWorkerList: View {
    static let visibleLimit = 6
    let workers: [HermesSubagent]
    var botsByID: [String: BotSummary] = [:]
    var avatars: [String: Data] = [:]
    @State private var showsAll = false

    /// One turn shows each worker once, under the first of its steps that involved it.
    static func placed(
        _ workers: [String: [HermesSubagent]], in activity: [ActiveToolCall]
    ) -> [String: [HermesSubagent]] {
        var shown: Set<String> = []
        var result: [String: [HermesSubagent]] = [:]
        for call in activity {
            guard let started = workers[call.id]?.filter({ shown.insert($0.id).inserted }), !started.isEmpty
            else { continue }
            result[call.id] = started
        }
        return result
    }

    /// The card names the worker, so its step says what happened instead of repeating the ID.
    static func managedTitle(_ call: ActiveToolCall) -> String? {
        let done = call.isComplete && !call.didFail
        switch call.managedSubagent?.action {
        case "stop": return done ? "Asked subagent to stop" : "Stop subagent"
        case "steer": return done ? "Sent subagent new instructions" : "Steer subagent"
        case "continue": return done ? "Continued subagent" : "Continue subagent"
        default: return nil
        }
    }
    @Environment(\.sessionPreviewWorkspace) private var previewWorkspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let lanes = SubagentLanes(workers)
        let live = workers.contains(where: \.isRunning)
        let visible = showsAll ? workers : Array(workers.prefix(Self.visibleLimit))
        VStack(alignment: .leading, spacing: DockSpacing.micro) {
            if workers.count > 1 { header }
            ForEach(visible) { worker in
                let bot = worker.profileID.flatMap { botsByID[$0] }
                SubagentWorkerRow(
                    worker: worker, lanes: lanes, isLive: lanes != nil && live, bot: bot,
                    avatar: bot.flatMap { avatars[$0.id] }, workspace: previewWorkspace
                )
                .equatable()
            }
            if workers.count > Self.visibleLimit {
                Button(showsAll ? "Show fewer" : "Show \(workers.count - Self.visibleLimit) more") {
                    withAnimation(DockMotion.disclosure(reduceMotion: reduceMotion)) { showsAll.toggle() }
                }
                .buttonStyle(.dockHover)
                .dockFont(.metadata)
                .foregroundStyle(Color.dockSecondaryText)
                .dockPadding(.leading, DockSpacing.control)
            }
        }
        .dockPadding(DockSpacing.tight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .dockWell()
    }

    private var header: some View {
        HStack(spacing: DockSpacing.tight) {
            Text("\(workers.count) subagents").dockFont(.body, weight: .medium)
                .foregroundStyle(Color.dockPrimaryText)
            Spacer(minLength: DockSpacing.tight)
            Text(Self.tally(workers)).dockFont(.metadata).monospacedDigit()
                .foregroundStyle(Color.dockSecondaryText)
                .contentTransition(.numericText())
                .animation(DockMotion.animation(reduceMotion: reduceMotion), value: Self.tally(workers))
        }
        .lineLimit(1)
        .dockPadding(.horizontal, DockSpacing.control)
        .dockPadding(.vertical, DockSpacing.micro)
        .accessibilityElement(children: .combine)
    }

    static func tally(_ workers: [HermesSubagent]) -> String {
        let groups = Dictionary(grouping: workers, by: SessionSubagentJournalProjection.Group.init)
        return SessionSubagentJournalProjection.Group.allCases.compactMap { group in
            groups[group].map { "\($0.count) \(group.title.lowercased())" }
        }.joined(separator: " · ")
    }

    static func metrics(_ worker: HermesSubagent) -> String {
        let tokens = (worker.inputTokens ?? 0) + (worker.outputTokens ?? 0)
        return [
            worker.toolCount > 0 ? "\(worker.toolCount) tool\(worker.toolCount == 1 ? "" : "s")" : nil,
            worker.filesWritten.isEmpty
                ? nil : "\(worker.filesWritten.count) file\(worker.filesWritten.count == 1 ? "" : "s") written",
            tokens > 0 ? "\(UsageWorkspaceView.tokens(tokens)) tokens" : nil,
        ].compactMap { $0 }.joined(separator: " · ")
    }
}

/// One worker's card. Equatable, so a change to one worker leaves the others alone, and the
/// clock redraws only the time and the lane, not the scrubbed detail or its layout.
private struct SubagentWorkerRow: View, Equatable {
    @State private var inspecting = false
    #if DEBUG
        @Environment(\.conversationRowEvaluation) private var evaluation
    #endif
    let worker: HermesSubagent
    let lanes: SubagentLanes?
    /// The shared axis still grows because one of the group is running.
    let isLive: Bool
    let bot: BotSummary?
    let avatar: Data?
    let workspace: String?
    private let themeRevision = DockThemeRuntime.revision

    init(
        worker: HermesSubagent, lanes: SubagentLanes?, isLive: Bool, bot: BotSummary?, avatar: Data?,
        workspace: String?
    ) {
        self.worker = worker
        self.lanes = lanes
        self.isLive = isLive
        self.bot = bot
        self.avatar = avatar
        self.workspace = workspace
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.worker == rhs.worker && lhs.lanes == rhs.lanes && lhs.isLive == rhs.isLive && lhs.bot == rhs.bot
            && lhs.avatar == rhs.avatar && lhs.workspace == rhs.workspace && lhs.themeRevision == rhs.themeRevision
    }

    var body: some View {
        let _ = HermPerformanceRecorder.countBody("SubagentWorkerRow")
        #if DEBUG
            let _ = evaluation?("subagent-row", 0)
        #endif
        if let workspace {
            Button {
                inspecting = true
            } label: {
                row
            }
            .buttonStyle(.dockHover)
            .help("Inspect this worker")
            .popover(isPresented: $inspecting) {
                VStack(alignment: .leading, spacing: 12) {
                    SessionWorkerPeek(
                        title: DockModel.safeUserDiagnostic(SessionSubagentJournalProjection.title(worker)),
                        status: SessionSubagentJournalProjection.Group(worker).title,
                        assignment: DockModel.safeUserDiagnostic(worker.goal),
                        detail: (worker.summary ?? worker.latestActivity).map { DockModel.safeUserDiagnostic($0) },
                        metrics: SubagentWorkerList.metrics(worker))
                    Button("Open worker journal") {
                        inspecting = false
                        SessionMessageTabs.shared.open(.subagents(.init(workerID: worker.id)), in: workspace)
                    }.buttonStyle(.dockLink)
                }
                .dockFont(.body).dockPadding(14).frame(width: 340).dockMenuSurface()
            }
            .onChange(of: worker.id) { _, _ in inspecting = false }
            .onChange(of: workspace) { _, _ in inspecting = false }
        } else {
            row
        }
    }

    private var row: some View {
        let record = RichHostActionRouter.ResolvedRecord(subagent: worker) {}
        let group = SessionSubagentJournalProjection.Group(worker)
        let state: DockStatusIconState =
            switch group {
            case .blocked: .blocked
            case .waiting: .pending
            case .cancelled, .interrupted: .closed
            default: record.status ?? .unknown
            }
        let title = worker.name ?? SessionTraceProjection.taskTitle(worker.goal)
        let detail = DockModel.safeUserDiagnostic(record.detail)
        return HStack(alignment: .top, spacing: DockSpacing.control) {
            SubagentAvatar(worker: worker, bot: bot, imageData: avatar, state: state)
                .environment(\.botExpressionLoops, true)
                .dockPadding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: DockSpacing.control) {
                    Text(title).dockFont(.body).foregroundStyle(Color.dockPrimaryText)
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    TimelineView(.dockMotion(rate: 1, paused: !worker.isRunning || worker.startedAt == nil)) {
                        context in
                        Text(status(state, label: group.title, now: context.date))
                            .dockFont(.metadata).monospacedDigit()
                            .foregroundStyle(state == .failed ? Color.dockDestructive : Color.dockSecondaryText)
                            .fixedSize()
                    }
                }
                secondLine(detail == title ? "" : detail)
                if let lanes {
                    TimelineView(.dockMotion(rate: 1, paused: !isLive)) { context in
                        DockLaneBar(
                            range: lanes.range(worker, live: isLive, now: context.date), tint: state.color,
                            isRunning: state == .running)
                    }
                }
            }
        }
        .dockPadding(.horizontal, DockSpacing.control)
        .dockPadding(.vertical, DockSpacing.micro)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(record.statusLabel ?? "")
    }

    private func status(_ state: DockStatusIconState, label: String?, now: Date) -> String {
        let elapsed = worker.elapsed(at: now)
        // Running and finished read from the icon and time; anything else is named.
        let label = [.running, .complete].contains(state) && elapsed != nil ? nil : label
        return [label, elapsed.map(BotDispatchCard.clock)].compactMap { $0 }.joined(separator: " · ")
    }

    /// Activity and metrics share a line when both stay readable, else metrics drop below.
    @ViewBuilder
    private func secondLine(_ detail: String) -> some View {
        let model = worker.model.flatMap { $0.isEmpty ? nil : $0 }
        let metrics = SubagentWorkerList.metrics(worker)
        // "Reading server/routes/uploads.ts" shows the file's own icon.
        let file = detail.split(separator: " ").last.flatMap {
            ArtifactFileIcon.inlineImage(forPath: String($0), size: 12)
        }
        let activity = HStack(spacing: DockSpacing.micro) {
            if let file { Image(nsImage: file).accessibilityHidden(true) }
            Text(detail).lineLimit(1).truncationMode(.tail)
        }
        let facts = HStack(spacing: DockSpacing.micro) {
            if let model {
                if let mark = ProviderMark(modelName: model) { ProviderMarkBadge(mark: mark, size: 15, tile: false) }
                Text(model.split(separator: "/").last.map(String.init) ?? model)
                    .foregroundStyle(Color.dockSecondaryText).help(model)
            }
            if !metrics.isEmpty { Text(model == nil ? metrics : "· \(metrics)").monospacedDigit() }
        }
        .lineLimit(1)
        let hasFacts = model != nil || !metrics.isEmpty
        Group {
            if detail.isEmpty {
                if hasFacts { facts }
            } else if !hasFacts {
                activity
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: DockSpacing.group) {
                        activity.frame(minWidth: 160, idealWidth: 160, maxWidth: .infinity, alignment: .leading)
                        facts.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        activity
                        facts
                    }
                }
            }
        }
        .dockFont(.metadata)
        .foregroundStyle(Color.dockMetadataText)
    }
}
