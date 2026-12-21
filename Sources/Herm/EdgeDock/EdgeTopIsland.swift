import SwiftUI

/// The collapsed top island: two ears flank the camera housing, which stays
/// dark and empty. The shell fill lives in EdgeNotchView so it can grow into the preview.
struct EdgeIslandRail: View {
    @AppStorage(NotchDisplayStyle.defaultsKey) private var displayStyle: NotchDisplayStyle = .defaultStyle
    let activity: EdgeNotchActivity
    let notchWidth: CGFloat
    let ears: (left: CGFloat, right: CGFloat)
    let height: CGFloat
    /// The wake-word microphone sits after the faces, in its own slot.
    var wakeStatus: EdgeWakeIndicator.Status?
    /// A reminder due within the hour, counting down beside the primary mark.
    var countdown: VoiceTimer?
    var botAvatars: [String: BotAvatarSource] = [:]
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                // Extras (finished/blocked) left, the primary status right.
                EdgeNotchStatusIndicator(
                    activity: activity, style: displayStyle, axis: .horizontal, part: .badges, botAvatars: botAvatars
                )
                .dockPadding(.leading, EdgeNotchState.islandBadgeInset)
                .frame(width: ears.left, height: height)
                Color.clear.frame(width: notchWidth, height: height)
                HStack(spacing: 0) {
                    EdgeNotchStatusIndicator(
                        activity: activity, style: displayStyle, axis: .horizontal, part: .primary,
                        botAvatars: botAvatars
                    )
                    .frame(maxWidth: .infinity)
                    if let countdown {
                        VoiceTimerCountdown(timer: countdown)
                            .frame(width: EdgeNotchState.countdownSlot, height: height, alignment: .leading)
                            .transition(.opacity)
                    }
                    if let wakeStatus {
                        EdgeWakeIndicator(status: wakeStatus)
                            .frame(width: EdgeNotchState.wakeSlot, height: height)
                            .dockPadding(.trailing, EdgeNotchState.wakeEdgeInset)
                            .transition(.opacity)
                    }
                }
                .frame(width: ears.right, height: height)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
    }
}

/// The two toolbar groups must both fit beside the centered camera housing.
struct EdgeIslandToolbarLayout: Layout {
    let cameraWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let leading = subviews[0].sizeThatFits(.unspecified)
        let trailing = subviews[1].sizeThatFits(.unspecified)
        let minimumWidth = cameraWidth + 2 * (DockSpacing.micro + max(leading.width, trailing.width))
        return CGSize(
            width: max(proposal.width ?? 0, minimumWidth),
            height: max(leading.height, trailing.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: .unspecified)
        subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
    }
}

/// The open top workspace's reserved menu-bar band. Left of the camera: the
/// Bots working right now and what they are doing. Right of it: what needs
/// you, what finished, and quota. It reads the notch's own state, so the band
/// and the collapsed island never disagree.
struct EdgeIslandStatusStrip: View {
    private static let palette = DockThemePalette(theme: .island)

    @AppStorage(NotchDisplayStyle.defaultsKey) private var displayStyle: NotchDisplayStyle = .defaultStyle
    @ObservedObject var state: EdgeNotchState
    let control: ControlCenterModel
    @State private var quota: QuotaSummary?
    let height: CGFloat
    let openTask: (EdgeNotchTask) -> Void
    let openQuota: () -> Void

    /// Faces shown before the rest collapse into a "+N" count.
    static let crewLimit = 3
    static let avatarSize: CGFloat = 22

    struct CrewMember: Identifiable {
        let task: EdgeNotchTask
        let bot: BotSummary
        var id: String { task.botPresentationID }
    }

    /// One face per working Bot, in task order, so a Bot running two sessions shows once.
    static func crew(_ tasks: [EdgeNotchTask], bots: [BotSummary]) -> [CrewMember] {
        var seen = Set<String>()
        return tasks.compactMap { task in
            guard task.isStatusCurrent, task.phase == .working, let bot = task.bot(in: bots),
                seen.insert(task.botPresentationID).inserted
            else { return nil }
            return CrewMember(task: task, bot: bot)
        }
    }

    struct QuotaSummary: Equatable {
        let provider: String
        let window: String
        let percent: Double
        let reset: String?

        static func lowest(in snapshots: [ProviderQuotaSnapshot]) -> Self? {
            var lowest: Self?
            for snapshot in snapshots {
                for window in snapshot.windows {
                    guard let value = window.remainingPercent, value.isFinite else { continue }
                    let percent = min(100, max(0, value))
                    guard percent < (lowest?.percent ?? .infinity) else { continue }
                    lowest = Self(
                        provider: snapshot.displayName, window: window.label, percent: percent,
                        reset: window.resetsDisplay)
                }
            }
            return lowest
        }
    }

    typealias Sections = [EdgeNotchTask.Section: [EdgeNotchTask]]

    static func sections(_ tasks: [EdgeNotchTask]) -> Sections {
        Dictionary(grouping: tasks.filter(\.isStatusCurrent), by: \.section)
    }

    var body: some View {
        let sections = Self.sections(state.tasks)
        let crew = Self.crew(sections[.inProgress] ?? [], bots: state.bots)
        let announcement = state.showingAnnouncement ? state.glimpseTasks.first : nil
        let task = announcement ?? sections[.inProgress]?.first
        GeometryReader { proxy in
            let gap = state.notchSize.width + 24
            let side = max(0, (proxy.size.width - gap) / 2)
            HStack(spacing: gap) {
                HStack(spacing: 8) {
                    if crew.isEmpty {
                        EdgeNotchStatusIndicator(
                            activity: state.railActivity, style: displayStyle, axis: .horizontal, part: .primary,
                            botAvatars: state.railBotAvatars)
                    } else {
                        crewStack(crew)
                    }
                    if let task {
                        headline(task, announcement: announcement != nil, width: side)
                    } else {
                        Text(state.railActivity.title).dockFont(.body).lineLimit(1)
                    }
                }
                .frame(width: side, alignment: .leading)
                .clipped()
                ViewThatFits(in: .horizontal) {
                    controls(sections, mode: .full)
                    controls(sections, mode: .compact)
                    controls(sections, mode: .minimal)
                }
                .frame(width: side, alignment: .trailing)
            }
            .frame(height: height)
        }
        .frame(height: height)
        .foregroundStyle(Self.palette.primaryText)
        .buttonStyle(.dockHover)
        .dockThemedRoot(surface: .cameraNotch)
        .onReceive(control.$providerQuotas) { snapshots in
            let next = QuotaSummary.lowest(in: snapshots)
            if quota != next { quota = next }
        }
    }

    private func headline(_ task: EdgeNotchTask, announcement: Bool, width: CGFloat) -> some View {
        let detail = [task.statusLabel, task.title, task.gatewayName].compactMap { $0 }.joined(separator: " · ")
        return Button {
            openTask(task)
        } label: {
            HStack(spacing: 8) {
                if announcement {
                    Text(task.statusLabel)
                        .dockFont(.metadata, weight: .medium)
                        .foregroundStyle(task.tone.color(in: .island))
                        .frame(maxWidth: width * 0.32, alignment: .leading)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Text(task.title)
                    .dockFont(.body, weight: .medium)
                    .foregroundStyle(Self.palette.primaryText)
                    .truncationMode(.tail)
                if width >= 320, let gateway = task.gatewayName {
                    HStack(spacing: 4) {
                        DockIcon(.stackSimple, size: 12)
                        Text(gateway).dockFont(.metadata).truncationMode(.middle)
                    }
                    .foregroundStyle(Self.palette.secondaryText)
                    .frame(maxWidth: 108, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
            .lineLimit(1)
            .frame(height: min(height, 28))
            .contentShape(Rectangle())
        }
        .help(detail)
        .accessibilityLabel(detail)
    }

    private enum ControlMode { case full, compact, minimal }

    private func controls(_ sections: Sections, mode: ControlMode) -> some View {
        let attention = sections[.attention] ?? []
        let finished = sections[.finished] ?? []
        let running = sections[.inProgress]?.count ?? 0
        return DockToolGroup {
            if !sections.isEmpty {
                DockMenu {
                    ForEach(EdgeNotchTask.Section.allCases, id: \.self) { section in
                        if let tasks = sections[section] {
                            DockMenuSection(section.title) {
                                ForEach(tasks, id: \.presentationID) { task in
                                    activityRow(task)
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        if mode == .minimal, !attention.isEmpty {
                            DockIcon(.warningCircle, size: 15, weight: .fill, color: Self.palette.warning)
                        } else {
                            DockIcon(
                                .pulse, size: 15, color: running > 0 ? Self.palette.info : Self.palette.secondaryText)
                        }
                        if mode != .minimal {
                            Text(running > 0 ? "\(running) running" : "Activity")
                                .dockFont(.metadata, weight: .medium)
                                .monospacedDigit()
                                .foregroundStyle(Self.palette.primaryText)
                        }
                        DockIcon(.caretDown, size: 10, color: Self.palette.secondaryText)
                    }
                    .dockPadding(.horizontal, 5)
                    .frame(height: min(height, 28))
                }
                .help("Browse activity across gateways")
                .accessibilityLabel(
                    "Activity, \(running) running, \(attention.count) need attention, \(finished.count) finished")
            }
            if mode != .minimal {
                chip(.warningCircle, "Needs you", tasks: attention, tint: Self.palette.warning, labeled: mode == .full)
                chip(.checkCircle, "Finished", tasks: finished, tint: Self.palette.success, labeled: mode == .full)
            }
            if let quota {
                if !sections.isEmpty {
                    Self.palette.divider.frame(width: 1, height: 14).dockPadding(.horizontal, 4)
                }
                quotaButton(quota, showProvider: mode == .full)
            }
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func activityRow(_ task: EdgeNotchTask) -> some View {
        let context = [task.bot(in: state.bots)?.name, task.gatewayName, task.statusLabel]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return Button {
            openTask(task)
        } label: {
            HStack(spacing: 8) {
                DockStatusDot(tone: task.tone, muted: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(task.title).lineLimit(1)
                    if !context.isEmpty {
                        Text(context).dockFont(.metadata).foregroundStyle(Self.palette.secondaryText).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if task.isCurrent { DockIcon(.check, size: 12).accessibilityLabel("Current") }
            }
            .frame(width: 290, alignment: .leading)
            .dockPadding(.vertical, 4)
        }
        .help(task.title)
    }

    /// Overlapping faces of the working Bots; each opens the session it is running.
    private func crewStack(_ crew: [CrewMember]) -> some View {
        HStack(spacing: -6) {
            ForEach(crew.prefix(Self.crewLimit)) { member in
                let image = member.task.avatar(in: state.bots, images: state.avatarImages)?.imageData
                Button {
                    openTask(member.task)
                } label: {
                    BotNotchFaceMotion(
                        face: AnyView(
                            BotAvatarView(
                                bot: member.bot,
                                imageData: image,
                                size: Self.avatarSize, animated: false, animatesToolRing: true, orbits: true,
                                statusMotion: false)),
                        size: Self.avatarSize, mood: .tool, cue: 0,
                        turnSlot: BotAvatarView.showsHermFace(image, id: member.bot.id)
                            ? crew.firstIndex(where: { $0.id == member.id }) : nil, profileID: member.bot.id
                    )
                    .botFaceFrame(Self.avatarSize)
                    .contentShape(Rectangle())
                }
                .help("\(member.bot.name) · \(member.task.title)")
                .accessibilityLabel("\(member.bot.name), working on \(member.task.title)")
            }
            if crew.count > Self.crewLimit {
                Text("+\(crew.count - Self.crewLimit)")
                    .dockFont(.metadata, weight: .semibold)
                    .monospacedDigit()
                    .dockPadding(.leading, 10)
                    .help("\(crew.count) Bots working")
            }
        }
    }

    @ViewBuilder
    private func chip(_ icon: Ph, _ title: String, tasks: [EdgeNotchTask], tint: Color, labeled: Bool) -> some View {
        if let first = tasks.first {
            Button {
                openTask(first)
            } label: {
                HStack(spacing: 5) {
                    DockIcon(icon, size: 14, weight: .fill, color: tint)
                    if labeled { Text(title).dockFont(.metadata).foregroundStyle(Self.palette.secondaryText) }
                    Text("\(tasks.count)").dockFont(.metadata, weight: .semibold)
                        .monospacedDigit().foregroundStyle(Self.palette.primaryText)
                }
                .dockPadding(.horizontal, 6)
                .frame(height: min(height, 28))
                .contentShape(Rectangle())
            }
            .accessibilityLabel("\(title), \(tasks.count). Open \(first.title)")
            .help("\(title) · \(tasks.count) · Open \(first.title)")
        }
    }

    private func quotaButton(_ value: QuotaSummary, showProvider: Bool) -> some View {
        let percent = "\(Int(value.percent.rounded()))%"
        let detail = [value.provider, value.window, "\(percent) quota left", value.reset]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let threshold = ProviderQuotaWindow.threshold(forRemaining: value.percent)
        return Button(action: openQuota) {
            HStack(spacing: 6) {
                QuotaRingArc(
                    arc: .init(label: value.window, remaining: value.percent, threshold: threshold), lineWidth: 2
                )
                .frame(width: 13, height: 13)
                .accessibilityHidden(true)
                if showProvider {
                    Text(value.provider).dockFont(.metadata).foregroundStyle(Self.palette.secondaryText)
                        .frame(maxWidth: 90).fixedSize(horizontal: true, vertical: false)
                }
                Text(percent).dockFont(.metadata, weight: .medium).monospacedDigit()
                    .foregroundStyle(
                        threshold == .healthy
                            ? Self.palette.primaryText
                            : Self.palette.color(
                                threshold == .critical ? .coral : .orange))
            }
            .dockPadding(.horizontal, 6)
            .frame(height: min(height, 28))
            .contentShape(Rectangle())
        }
        .help(detail)
        .accessibilityLabel(detail)
    }
}

/// The collapsed notch's cue that on-device wake listening is active.
struct EdgeWakeIndicator: View {
    static let accessibilityStatus = "Listening for the wake word"

    enum Status {
        case standby, listening, unavailable

        var icon: Ph { self == .unavailable ? .microphoneSlash : .microphone }
    }

    let status: Status
    @DockChromeTheme private var theme

    var body: some View {
        let palette = DockThemePalette(theme: theme)
        let listening = status == .listening
        let microphone = PhosphorShape(icon: status.icon, weight: .fill)
        microphone.fill(listening ? palette.primaryText : palette.secondaryText)
            .background {
                if theme.usesNativeMaterial {
                    microphone.stroke(palette.onAccent, lineWidth: DockLayout.hairline * 2)
                }
            }
            .frame(width: EdgeNotchState.wakeGlyphSize, height: EdgeNotchState.wakeGlyphSize)
            .frame(width: EdgeNotchState.wakeSlot, height: EdgeNotchState.wakeSlot)
            .background {
                if listening {
                    DockLayerMotion(kind: .breathe(period: 2.4), color: palette.primaryText.opacity(0.24))
                }
            }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}
