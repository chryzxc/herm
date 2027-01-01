import SwiftUI

extension SessionSubagentJournalProjection.Group {
    init(_ worker: HermesSubagent, connected: Bool) {
        self.init(worker)
        if !connected && (self == .running || self == .waiting || self == .blocked) { self = .notCurrent }
    }

    var marker: (icon: Ph, color: Color) {
        switch self {
        case .running: (.pulse, .dockInfo)
        case .failed: (.warningCircle, .dockDestructive)
        case .blocked: (.warningCircle, .dockWarning)
        case .cancelled, .interrupted: (.x, .dockSecondaryText)
        case .waiting: (.clock, .dockWarning)
        case .notCurrent: (.question, .dockSecondaryText)
        case .finished: (.checkCircle, .dockSuccess)
        }
    }
}

/// All rows share one time domain, even when the roster is filtered.
struct SessionWorkerTimeline {
    var intervals: [String: DateInterval] = [:]
    let domain: DateInterval?

    init(workers: [HermesSubagent], connected: Bool, now: Date) {
        for worker in workers {
            guard let start = worker.startedAt else { continue }
            let group = SessionSubagentJournalProjection.Group(worker, connected: connected)
            let end: Date
            if let completion = worker.completedAt {
                end = completion
            } else if group == .running {
                end = now
            } else if group == .finished || group == .failed || group == .cancelled || group == .interrupted,
                let duration = worker.durationSeconds, duration.isFinite, duration >= 0
            {
                end = start.addingTimeInterval(duration)
            } else {
                continue
            }
            guard end >= start else { continue }
            intervals[worker.id] = DateInterval(start: start, end: end)
        }
        if let first = intervals.values.map(\.start).min(), let last = intervals.values.map(\.end).max(), last > first {
            domain = DateInterval(start: first, end: last)
        } else {
            domain = nil
        }
    }
}

struct SessionSubagentMap: View {
    private typealias Status = SessionSubagentJournalProjection.Group
    let workers: [HermesSubagent]
    let selection: String
    let connected: Bool
    let bots: [String: BotSummary]
    let avatars: [String: Data]
    let listHeight: CGFloat?
    let activity: [AgentActivity]
    let select: (String) -> Void
    @State private var filter: Status?
    @State private var showsNetwork = false

    private func status(_ worker: HermesSubagent) -> Status { Status(worker, connected: connected) }

    private var activeFilter: Status? {
        guard let filter, workers.contains(where: { $0.id == selection && status($0) == filter }) else { return nil }
        return filter
    }

    var body: some View {
        let category = activeFilter
        let visible = workers.filter { category == nil || status($0) == category }
        let live = !showsNetwork && connected && workers.contains { status($0) == .running && $0.startedAt != nil }
        TimelineView(.periodic(from: live ? .now : .distantFuture, by: 5)) { tick in
            let timeline = SessionWorkerTimeline(workers: workers, connected: connected, now: tick.date)
            VStack(alignment: .leading, spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        statusMenu(category, count: visible.count)
                        Spacer(minLength: 0)
                        layoutPicker
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        statusMenu(category, count: visible.count)
                        layoutPicker
                    }
                }
                if !showsNetwork, let domain = timeline.domain {
                    Text("\(time(domain.start)) – \(time(domain.end))")
                        .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).monospacedDigit()
                        .lineLimit(1).help("Time range shared by all worker bars")
                }
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        if showsNetwork {
                            network(visible)
                        } else {
                            LazyVStack(spacing: 0) {
                                ForEach(visible) { worker in
                                    node(worker, timeline: timeline).id(worker.id)
                                }
                            }
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: listHeight.map { min($0, CGFloat(visible.count) * 62 + (showsNetwork ? 76 : 0)) })
                    .onChange(of: showsNetwork) { proxy.scrollTo(selection) }
                    .onChange(of: visible.map(\.id), initial: true) { _, _ in proxy.scrollTo(selection) }
                    .onChange(of: selection) { _, id in proxy.scrollTo(id) }
                }
            }
        }
        .dockPadding(.horizontal, DockSpacing.inspectorInset)
        .dockPadding(.vertical, 12)
        .overlay(alignment: listHeight == nil ? .trailing : .bottom) {
            if listHeight == nil {
                Color.dockBorder.frame(width: DockLayout.hairline)
            } else {
                Color.dockBorder.frame(height: DockLayout.hairline)
            }
        }
        .onChange(of: category) { _, value in filter = value }
    }

    private func network(_ visible: [HermesSubagent]) -> some View {
        let index = Dictionary(visible.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let handoffs = activity.reversed().lazy.compactMap { event -> SessionHandoff? in
            guard let target = event.handoffTarget, DockModel.safeUserDiagnostic(target) == target,
                let source = event.agentID, DockModel.safeUserDiagnostic(source) == source,
                index[source] != nil || index[target] != nil || visible.count == workers.count
            else { return nil }
            return SessionHandoff(
                id: event.id, source: source, destination: target,
                confirmed: event.traceOutcome == "Succeeded"
                    || (event.kind == "subagent.complete" && event.traceOutcome == nil))
        }.prefix(5)
        let nodes = visible.map { worker in
            let group = status(worker)
            let title = worker.profileID.flatMap { bots[$0]?.name } ?? SessionSubagentJournalProjection.title(worker)
            let detail = SessionSubagentJournalProjection.preview(worker, title: title)
            return SessionConstellation.Node(
                id: worker.id, title: DockModel.safeUserDiagnostic(title), status: group.title,
                parent: worker.parentID, call: worker.spawnCallID, live: group == .running,
                detail: detail.map { DockModel.safeUserDiagnostic($0) }, tint: group.marker.color)
        }
        return SessionConstellation(
            nodes: nodes, handoffs: Array(handoffs), selection: selection,
            avatar: { id, size in
                guard let worker = index[id] else { return AnyView(EmptyView()) }
                let bot = worker.profileID.flatMap { bots[$0] }
                return AnyView(
                    SubagentAvatar(
                        worker: worker, bot: bot, imageData: bot.flatMap { avatars[$0.id] },
                        state: status(worker) == .running ? .running : .unknown, size: size, showsStatus: false))
            }, select: select
        ).dockFont(.body)
    }

    private func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .standard) }

    private var layoutPicker: some View {
        DockSegmentedPicker(selection: $showsNetwork, options: [(false, "Timing"), (true, "Network")], height: 24)
            .fixedSize()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Worker view")
    }

    private func statusMenu(_ category: Status?, count: Int) -> some View {
        DockMenu(outlined: true) {
            Button("All workers (\(workers.count))") { filter = nil }
            ForEach(Status.allCases, id: \.self) { group in
                let matches = workers.filter { status($0) == group }
                if let first = matches.first {
                    Button("\(group.title) (\(matches.count))") {
                        filter = group
                        if !matches.contains(where: { $0.id == selection }) { select(first.id) }
                    }
                }
            }
        } label: {
            DockMenuLabel("\(category?.title ?? "All workers") (\(count))")
        }
        .fixedSize()
        .help("Filter workers by status")
    }

    private func node(_ worker: HermesSubagent, timeline: SessionWorkerTimeline) -> some View {
        let selected = worker.id == selection
        let bot = worker.profileID.flatMap { bots[$0] }
        let title = bot?.name ?? SessionSubagentJournalProjection.title(worker)
        let group = status(worker)
        let preview = SessionSubagentJournalProjection.preview(worker, title: title)
        return Button {
            select(worker.id)
        } label: {
            HStack(spacing: 10) {
                SubagentAvatar(
                    worker: worker, bot: bot, imageData: bot.flatMap { avatars[$0.id] },
                    state: group == .running ? .running : .unknown, size: 32, showsStatus: false)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(title).dockFont(.body, weight: .semibold).lineLimit(1)
                        Spacer(minLength: 0)
                        HStack(spacing: 4) {
                            DockIcon(group.marker.icon, size: 13, color: group.marker.color).accessibilityHidden(true)
                            Text(group.title).dockFont(.metadata).foregroundStyle(group.marker.color)
                        }.fixedSize()
                    }
                    if let preview {
                        Text(verbatim: preview).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).lineLimit(
                            1)
                    }
                    if let domain = timeline.domain {
                        intervalBar(timeline.intervals[worker.id], domain: domain, tint: group.marker.color)
                    }
                }
                .frame(minHeight: 44)
            }
            .dockListRow(isHighlighted: selected)
        }
        .buttonStyle(.dockHover)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(title)
    }

    private func intervalBar(_ span: DateInterval?, domain: DateInterval, tint: Color) -> some View {
        Canvas { context, size in
            guard let span else { return }
            let scale = size.width / domain.duration
            let width = min(size.width, max(2, span.duration * scale))
            let x = min(size.width - width, span.start.timeIntervalSince(domain.start) * scale)
            context.fill(
                Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 2),
                with: .color(.dockBorderLight))
            context.fill(
                Path(roundedRect: CGRect(x: x, y: 0, width: width, height: size.height), cornerRadius: 2),
                with: .color(tint))
        }
        .frame(height: 4)
        .accessibilityLabel(span.map { "\(time($0.start)) to \(time($0.end))" } ?? "Timing unavailable")
    }
}
