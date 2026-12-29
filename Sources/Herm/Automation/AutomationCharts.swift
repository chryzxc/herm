import SwiftUI

private typealias Outcome = AutomationWorkspaceRowPresentation

func automationRunInk(_ value: AutomationWorkspaceRowPresentation.Result) -> Color {
    switch value {
    case .failed: Color.dockDestructive
    case .succeeded: Color.dockSuccess
    case .running: DockStatusTone.working.color
    default: Color.dockMetadataText
    }
}

struct AutomationColumns: View {
    let width: CGFloat
    @Binding var sortByName: Bool
    var body: some View {
        HStack(spacing: 12) {
            sortButton("Automation", byName: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Owner").frame(width: 130, alignment: .leading)
            if width >= 1060 { Text("Schedule").frame(width: 160, alignment: .leading) }
            sortButton("Next run", byName: false)
                .frame(width: 110, alignment: .leading)
            Text("Last result").frame(width: 118, alignment: .leading)
            Text("Recent runs →").frame(width: 134, alignment: .leading)
            Text("Status").frame(width: 74, alignment: .leading)
        }.dockFont(.metadata, weight: .medium).foregroundStyle(Color.dockMetadataText).dockPadding(.horizontal, 20)
            .frame(height: 28)
    }

    private func sortButton(_ title: String, byName: Bool) -> some View {
        let selected = sortByName == byName
        return Button {
            sortByName = byName
        } label: {
            HStack(spacing: DockSpacing.tight) {
                Text(title)
                DockIcon(selected ? .arrowUp : .arrowsDownUp, size: 11)
            }
        }
        .buttonStyle(.dockHover)
        .accessibilityLabel(byName ? "Sort by automation name" : "Sort by next run")
        .accessibilityValue(selected ? "Ascending" : "")
    }
}

struct AutomationScheduleRow: View {
    let item: ScheduleItem
    let width: CGFloat
    let bot: BotSummary?
    let avatar: Data?
    private var owner: some View {
        HStack(spacing: 6) {
            if let bot { BotAvatarView(bot: bot, imageData: avatar, size: 20, animated: false) }
            Text(item.owner).lineLimit(1)
        }.help(item.owner + " · " + item.id.profile)
    }
    private var next: String {
        item.job.enabled ? item.job.nextRun.map { HumanDateFormatting.relative($0) } ?? "Not reported" : "—"
    }
    private var status: some View {
        Text(item.state.rawValue).foregroundStyle(
            item.state == .paused
                ? Color.dockMetadataText : item.state == .overdue ? Color.dockWarning : Color.dockSuccess)
    }
    private var cadence: String { CronScheduleFormatting.humanReadable(item.job.schedule) }
    private var title: some View {
        Text(item.job.name).dockFont(.body, weight: .semibold).foregroundStyle(Color.dockPrimaryText).lineLimit(2).help(
            item.job.name)
    }
    var body: some View {
        let result = Outcome.make(job: item.job, latestRun: item.runs.first).result
        let last = Text(result == .unknown ? "Unconfirmed" : result.title).foregroundStyle(automationRunInk(result))
        return Group {
            if width >= 860 {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        title
                        if width < 1060 { Text(cadence).lineLimit(1) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    owner.frame(width: 130, alignment: .leading)
                    if width >= 1060 { Text(cadence).lineLimit(2).frame(width: 160, alignment: .leading) }
                    Text(next).foregroundStyle(DockCategoryTone.automation.color).frame(width: 110, alignment: .leading)
                    last.frame(width: 118, alignment: .leading)
                    trail.frame(width: 134, alignment: .leading)
                    status.frame(width: 74, alignment: .leading)
                }
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        title
                        Spacer()
                        status
                    }
                    HStack {
                        owner
                        Spacer()
                        Text(cadence)
                        Text(next)
                    }
                    HStack {
                        last
                        Spacer()
                        trail
                    }
                }
            }
        }.dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).dockPadding(.horizontal, 20).dockPadding(
            .vertical, 8
        ).frame(minHeight: 46).contentShape(Rectangle()).overlay(alignment: .bottom) {
            Color.dockBorderLight.frame(height: DockLayout.hairline)
        }
    }
    @ViewBuilder private var trail: some View {
        let runs = Array(item.runs.prefix(20).reversed())
        if runs.isEmpty {
            Text("No history loaded").foregroundStyle(Color.dockMetadataText)
        } else {
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(runs) { run in
                    let result = Outcome.result(for: run)
                    RoundedRectangle(cornerRadius: 1.5).fill(automationRunInk(result)).frame(
                        width: 4, height: result == .failed ? 19 : result == .succeeded ? 13 : 6)
                }
            }.accessibilityElement(children: .ignore).accessibilityLabel(
                "Recent runs, oldest first: " + runs.map { Outcome.result(for: $0).title }.joined(separator: ", ")
            ).help("Last \(runs.count) loaded runs, oldest first. Tall: failed. Medium: succeeded. Short: other.")
        }
    }
}

struct AutomationRunTimeline: View {
    let trace: AutomationRunTrace
    var stale = false
    let open: (CronRunSummary) -> Void
    @FocusState private var focusedID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack { summary }
                VStack(alignment: .leading, spacing: 4) { summary }
            }.frame(minHeight: 28)
            GeometryReader { bounds in
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 0) {
                            ForEach(trace.runs.reversed()) { run in
                                mark(run, width: max(28, bounds.size.width / CGFloat(max(1, trace.runs.count))))
                            }
                        }.frame(height: 64)
                    }
                    .defaultScrollAnchor(.trailing)
                    .onChange(of: trace.selected?.id, initial: true) { _, id in
                        if let id { proxy.scrollTo(id, anchor: .center) }
                    }
                    .onAppear { if let selected = trace.selected { focusedID = selected.id } }
                }
            }.frame(height: 78)
            HStack {
                Text("Oldest first")
                Spacer()
                if stale {
                    Text("History not current").foregroundStyle(Color.dockWarning)
                } else if let index = trace.runs.firstIndex(where: { $0.id == trace.selected?.id }) {
                    Text("Run \(trace.runs.count - index) of \(trace.runs.count)")
                } else {
                    Text("Latest")
                }
            }.dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
        }.dockPadding(.horizontal, 20).dockPadding(.vertical, 10)
    }

    @ViewBuilder private var summary: some View {
        Text("\(trace.succeeded) succeeded · \(trace.failures.count) failed · \(trace.other) other")
            .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
        if let failure = trace.nextFailure {
            let cycling = trace.selected.map { Outcome.result(for: $0) == .failed } == true
            Button(cycling ? "Next failure" : "Latest failure") {
                open(failure)
            }.buttonStyle(.dockLink)
        }
    }

    private func mark(_ run: CronRunSummary, width: CGFloat) -> some View {
        let result = Outcome.result(for: run)
        let tint = automationRunInk(result)
        let active = trace.selected?.id == run.id
        let time = run.claimedAt.map(HumanDateFormatting.dateAndTime) ?? "Time unavailable"
        let offset: CGFloat = result == .failed ? 20 : result == .succeeded ? -20 : 0
        return Button {
            open(run)
        } label: {
            ZStack {
                Color.dockBorder.frame(height: 1)
                if offset != 0 {
                    Rectangle().fill(tint).frame(width: 4, height: 12).offset(y: offset * 0.3)
                    DockIcon(result == .failed ? .warningCircle : .check, size: 14, color: tint).offset(y: offset)
                } else if result == .running {
                    DockIcon(.pulse, size: 16, color: tint)
                } else {
                    Circle().strokeBorder(tint, lineWidth: 2).frame(width: 10, height: 10)
                }
            }
            .frame(width: width, height: 64)
            .background(Rectangle().dockSelectionFill(active, fallback: active ? Color.dockAccentMuted : .clear))
            .overlay(alignment: .bottom) { if active { Color.dockAccent.frame(height: 2) } }
            .overlay(alignment: .top) { if focusedID == run.id { Color.dockPrimaryText.frame(height: 2) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover).focused($focusedID, equals: run.id)
        .onKeyPress(.leftArrow) { move(from: run, by: 1) }
        .onKeyPress(.rightArrow) { move(from: run, by: -1) }
        .help("\(time) · \(result.title)")
        .accessibilityLabel("Inspect \(time), \(result.title), run \(run.id)")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func move(from run: CronRunSummary, by offset: Int) -> KeyPress.Result {
        guard let index = trace.runs.firstIndex(where: { $0.id == run.id }),
            trace.runs.indices.contains(index + offset)
        else { return .ignored }
        let target = trace.runs[index + offset]
        focusedID = target.id
        open(target)
        return .handled
    }
}
