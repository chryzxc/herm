import SwiftUI

private typealias Outcome = AutomationWorkspaceRowPresentation

private func ink(_ value: Outcome.Result) -> Color {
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
        let last = Text(result == .unknown ? "Unconfirmed" : result.title).foregroundStyle(ink(result))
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
                    RoundedRectangle(cornerRadius: 1.5).fill(ink(result)).frame(
                        width: 4, height: result == .failed ? 19 : result == .succeeded ? 13 : 6)
                }
            }.accessibilityElement(children: .ignore).accessibilityLabel(
                "Recent runs, oldest first: " + runs.map { Outcome.result(for: $0).title }.joined(separator: ", ")
            ).help("Last \(runs.count) loaded runs, oldest first. Tall: failed. Medium: succeeded. Short: other.")
        }
    }
}

struct AutomationRunTimeline: View {
    let runs: [CronRunSummary]
    let open: (CronRunSummary) -> Void
    var body: some View {
        let recent = Array(runs.prefix(20).reversed())
        let outcomes = recent.map { Outcome.result(for: $0) }
        let ok = outcomes.count { $0 == .succeeded }
        let failed = outcomes.count { $0 == .failed }
        return VStack(alignment: .leading, spacing: 8) {
            Text("\(ok) succeeded · \(failed) failed · \(recent.count-ok-failed) other").dockFont(.metadata)
                .foregroundStyle(Color.dockSecondaryText)
            GeometryReader { geo in
                HStack(spacing: 0) {
                    ForEach([ok, failed, recent.count - ok - failed].indices, id: \.self) { i in
                        let count = [ok, failed, recent.count - ok - failed][i]
                        Rectangle().fill([Color.dockSuccess, Color.dockDestructive, Color.dockMetadataText][i]).frame(
                            width: geo.size.width * CGFloat(count) / CGFloat(max(1, recent.count)))
                    }
                }
            }.frame(height: 5).accessibilityHidden(true)
            GeometryReader { bounds in
                ScrollView(.horizontal, showsIndicators: true) {
                    HStack(spacing: 4) {
                        ForEach(recent) { run in
                            let result = Outcome.result(for: run)
                            let time = run.claimedAt.map(HumanDateFormatting.dateAndTime) ?? "Time unavailable"
                            Button {
                                open(run)
                            } label: {
                                Text(result == .failed ? "!" : result == .succeeded ? "✓" : "·").dockFont(
                                    .body, weight: .semibold
                                ).foregroundStyle(ink(result)).frame(
                                    width: max(24, (bounds.size.width + 4) / CGFloat(max(1, recent.count)) - 4),
                                    height: 26
                                ).background(
                                    ink(result).opacity(0.12)
                                ).contentShape(Rectangle())
                            }.buttonStyle(.dockHover).help("\(time) · \(result.title)").accessibilityLabel(
                                "Open \(time), \(result.title)")
                        }
                    }.dockPadding(.bottom, 4)
                }.defaultScrollAnchor(.trailing)
            }.frame(height: 34)
            HStack {
                Text("Oldest of \(recent.count)")
                Spacer()
                Text("Latest")
            }.dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
        }.dockPadding(.horizontal, 24).dockPadding(.vertical, 8)
    }
}
