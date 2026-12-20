import SwiftUI

extension SessionRailCard {
    @ViewBuilder func summaryItem(_ section: SessionOverviewSection, expanded: Binding<Bool>) -> some View {
        switch section {
        case .attention:
            if !summary.attention.isEmpty {
                SessionRailSummarySection(
                    expanded: expanded,
                    title: section.title, icon: .warning, count: summary.attention.count, iconColor: .dockWarning
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(summary.attention) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title).dockFont(.body, weight: .semibold)
                                Text(item.detail).textSelection(.enabled).foregroundStyle(Color.dockSecondaryText)
                            }
                        }
                        Button("Respond in chat", action: onRespondInChat).buttonStyle(.dockLink)
                    }
                }
            }
        case .tasks:
            if let plan = summary.plan {
                SessionRailSummarySection(
                    expanded: expanded,
                    title: section.title, icon: .listChecks, detail: "\(plan.done)/\(plan.items.count)",
                    subtitle: plan.inProgress.map { "In progress: \($0.content)" }
                ) {
                    TodoPlanTaskList(plan: plan, isWorking: summary.isWorking)
                }
            }
        case .plans:
            if let lead = summary.plans.first {
                SessionRailSummarySection(
                    expanded: expanded,
                    title: summary.plans.count == 1 ? "Plan" : "Plans", icon: .treeStructure,
                    detail: lead.total.map { "\(lead.done ?? 0)/\($0)" },
                    warning: summary.plans.contains(where: \.isMissing) ? "Plan file unavailable" : nil,
                    subtitle: lead.total == nil ? "No progress yet" : lead.nextUp.map { "Next up: \($0)" }
                ) {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(summary.plans) { plan in
                            SessionRailPlanRow(
                                plan: plan, onOpen: { onOpenPlan(plan) }, onTrack: { onTrackPlan(plan) },
                                onUnlink: { onUnlinkPlan(plan) })
                        }
                    }
                }
            }
        case .processes:
            if !summary.processes.isEmpty {
                let running = summary.runningProcessCount
                SessionRailSummarySection(
                    expanded: expanded,
                    title: section.title, icon: .terminal,
                    detail: running > 0 ? "\(running) running" : "Finished",
                    subtitle: summary.processes.last { $0.state == "running" }?.latestOutput
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(summary.processes) { process in
                            SessionRailProcessRow(process: process)
                        }
                    }
                }
            }
        case .subagents:
            if !summary.subagents.isEmpty {
                let running = summary.runningSubagentCount
                SessionRailSummarySection(
                    expanded: expanded,
                    title: section.title, icon: .usersThree, count: summary.subagents.count,
                    detail: running > 0 ? "\(running) running" : nil
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(SessionSubagentJournalProjection.ordered(summary.subagents)) { agent in
                            Button {
                                onOpenSubagents(agent.id)
                            } label: {
                                HStack(spacing: 6) {
                                    SessionRailSubagentRow(agent: agent)
                                    DockIcon(.caretRight, size: 10, color: .dockMetadataText)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.dockHover)
                            .accessibilityHint("Opens this subagent’s work journal")
                        }
                    }
                } footer: {
                    Button("Open work journal") { onOpenSubagents(nil) }.buttonStyle(.dockLink)
                }
            }
        case .checkpoints:
            if !summary.checkpoints.isEmpty {
                SessionRailSummarySection(
                    expanded: expanded,
                    title: section.title, icon: .clockCounterClockwise, count: summary.checkpoints.count,
                    subtitle: summary.checkpoints.first.flatMap(SessionRailCheckpointRow.relativeTime).map {
                        "Latest \($0)"
                    }
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(summary.checkpoints) { checkpoint in
                            SessionRailCheckpointRow(
                                checkpoint: checkpoint,
                                canRestore: !summary.isWorking && !summary.isRestoringCheckpoint,
                                onRestore: { onRestoreCheckpoint(checkpoint) })
                        }
                    }
                }
            }
        case .outputs:
            if !summary.outputs.isEmpty || summary.outputsError != nil {
                SessionRailSummarySection(
                    expanded: expanded,
                    title: section.title, icon: .files, count: summary.outputs.count,
                    warning: summary.outputsError == nil
                        ? nil : (summary.outputs.isEmpty ? "Unavailable" : "May be out of date")
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        if summary.outputsError != nil {
                            Text("Outputs unavailable. Refresh to retry.").foregroundStyle(Color.dockWarning)
                        }
                        ForEach(summary.outputs) { record in
                            Button {
                                onOpenOutput(record)
                            } label: {
                                SessionRailOutputRow(record: record)
                            }
                            .buttonStyle(.dockHover)
                            .help("Preview in a new tab")
                        }
                    }
                } footer: {
                    Button("View all outputs", action: onViewAllOutputs).buttonStyle(.dockLink)
                }
            }
        case .context:
            if !summary.contextFiles.isEmpty {
                let loaded = summary.contextFiles.count(where: \.loaded)
                SessionRailSummarySection(
                    expanded: expanded,
                    title: section.title, icon: .fileText, detail: "\(loaded)/\(summary.contextFiles.count)",
                    subtitle: summary.contextFiles.contains(where: \.needsAttention) ? "Some files need review" : nil
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(summary.contextFiles) { file in
                            SessionRailContextFileRow(file: file)
                        }
                        Text("Instruction files Hermes considered for this session’s system prompt.")
                            .dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                    }
                }
            }
        case .pins:
            if !summary.pins.isEmpty {
                SessionRailSummarySection(
                    expanded: expanded,
                    title: section.title, icon: .pushPin, count: summary.pins.count,
                    warning: summary.pinsError == nil ? nil : "May be out of date"
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        if summary.pinsError != nil {
                            Text("Pinned items may be out of date. Refresh to retry.").foregroundStyle(
                                Color.dockWarning)
                        }
                        ForEach(summary.pins) { pin in
                            SessionRailPinnedItem(pin: pin, onView: onViewPin)
                        }
                    }
                }
            }
        case .workspace:
            if let workspace = summary.workspace {
                SessionRailSummarySection(
                    expanded: expanded, title: section.title, icon: .folder, iconColor: DockAccentColor.amber.color
                ) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .top, spacing: 8) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(URL(fileURLWithPath: workspace.path).lastPathComponent)
                                    .dockFont(.body, weight: .semibold)
                                Text((workspace.path as NSString).abbreviatingWithTildeInPath)
                                    .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                            }
                            .textSelection(.enabled)
                            Spacer(minLength: 0)
                            DockCopyButton(
                                workspace.path, accessibilityLabel: "Copy workspace path", presentation: .icon
                            )
                            .buttonStyle(.dockHover)
                        }
                        if let branch = workspace.branch, !branch.isEmpty {
                            HStack(alignment: .top, spacing: 8) {
                                DockIcon(.gitBranch, size: 14, color: DockAccentColor.violet.color)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Branch").dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                                    Text(branch).dockFont(.body, design: .monospaced).textSelection(.enabled)
                                }
                                Spacer(minLength: 0)
                                DockCopyButton(branch, accessibilityLabel: "Copy branch name", presentation: .icon)
                                    .buttonStyle(.dockHover)
                            }
                        }
                        if let commit = workspace.latestCommit {
                            HStack(alignment: .top, spacing: 8) {
                                DockIcon(.gitCommit, size: 14, color: .dockMetadataText).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Latest commit").dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                                    DockCommitSummary(value: commit).foregroundStyle(Color.dockSecondaryText)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
            }
        case .changes: changeSection(expanded)
        case .pullRequests: pullRequestSection(expanded)
        }
    }
}

/// All summary disclosures use the rail's existing bounded inline presentation.
struct SessionRailSummarySection<Content: View, Footer: View>: View {
    let title: String
    let icon: Ph
    var count: Int? = nil
    var detail: String? = nil
    var fileName: String? = nil
    var iconColor: Color = .dockSecondaryText
    var warning: String?
    var subtitle: String? = nil
    @ViewBuilder let content: () -> Content
    @ViewBuilder var footer: () -> Footer
    @Binding var expanded: Bool

    init(
        expanded: Binding<Bool>, title: String, icon: Ph, count: Int? = nil, detail: String? = nil,
        fileName: String? = nil,
        iconColor: Color = .dockSecondaryText, warning: String? = nil, subtitle: String? = nil,
        @ViewBuilder content: @escaping () -> Content, @ViewBuilder footer: @escaping () -> Footer
    ) {
        self._expanded = expanded
        self.title = title
        self.icon = icon
        self.count = count
        self.detail = detail
        self.fileName = fileName
        self.iconColor = iconColor
        self.warning = warning
        self.subtitle = subtitle
        self.content = content
        self.footer = footer
    }

    init(
        expanded: Binding<Bool>, title: String, icon: Ph, count: Int? = nil, detail: String? = nil,
        fileName: String? = nil,
        iconColor: Color = .dockSecondaryText, warning: String? = nil, subtitle: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) where Footer == EmptyView {
        self.init(
            expanded: expanded, title: title, icon: icon, count: count, detail: detail, fileName: fileName,
            iconColor: iconColor,
            warning: warning, subtitle: subtitle,
            content: content, footer: { EmptyView() })
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                SessionRailExpandedContent { content() }
                footer()
            }.dockPadding(.top, 8)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Group {
                    if let fileName, let image = ArtifactFileIcon.image(for: fileName) {
                        Image(nsImage: image).renderingMode(.original)
                            .resizable().interpolation(.high).scaledToFit()
                    } else {
                        DockIcon(
                            icon, size: 14, weight: expanded ? .fill : .regular,
                            color: expanded ? .dockPrimaryText : iconColor)
                    }
                }
                .frame(width: 14, height: 14).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).lineLimit(2).truncationMode(.middle)
                    if let warning {
                        Text(warning).dockFont(.metadata).foregroundStyle(Color.dockWarning)
                    } else if let subtitle {
                        Text(subtitle).dockFont(.metadata).foregroundStyle(Color.dockAccent)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
                if let detail {
                    Text(detail).foregroundStyle(Color.dockMetadataText).monospacedDigit().fixedSize()
                } else if let count {
                    Text(count.formatted()).foregroundStyle(Color.dockMetadataText).monospacedDigit().fixedSize()
                }
            }
        }
        .disclosureGroupStyle(DockDisclosureGroupStyle(alignment: .top, animatesExpansion: false))
        .dockFont(.body)
    }
}

private struct SessionRailContextFileRow: View {
    let file: SessionContextFile

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            DockIcon(
                file.needsAttention ? .warningCircle : file.loaded ? .checkCircle : .minusCircle, size: 14,
                color: file.needsAttention ? .dockWarning : file.loaded ? .dockSuccess : .dockMetadataText
            )
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(file.label).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(file.loaded ? Color.dockPrimaryText : Color.dockSecondaryText)
                if let note = file.note {
                    Text(note).dockFont(.metadata)
                        .foregroundStyle(file.needsAttention ? Color.dockWarning : Color.dockMetadataText)
                }
            }
            Spacer(minLength: 0)
            if file.loaded {
                Text(SessionTokenFormatting.formatCompact(file.estimatedTokens))
                    .foregroundStyle(Color.dockMetadataText).monospacedDigit().fixedSize()
            }
        }
        .help((file.path as NSString).abbreviatingWithTildeInPath)
        .accessibilityElement(children: .combine)
    }
}

private struct SessionRailProcessRow: View {
    let process: ProcessSummary

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Group {
                if process.state == "running" {
                    DockStatusDot(tone: .working, size: 7, pulses: true)
                } else {
                    // An exit is not a success claim; stopped and exited stay neutral.
                    DockIcon(
                        process.state == "killed" ? .minusCircle : .checkCircle, size: 14, color: .dockMetadataText)
                }
            }
            .frame(width: 14, height: 14).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(process.name).lineLimit(1).truncationMode(.middle).dockFont(.body, design: .monospaced)
                if process.state == "running", let latest = process.latestOutput {
                    Text(latest).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).lineLimit(1)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
            Text(process.state.capitalized).foregroundStyle(Color.dockMetadataText).fixedSize()
        }
        .help(process.detail ?? process.name)
        .accessibilityElement(children: .combine)
    }
}

private struct SessionRailSubagentRow: View {
    let agent: HermesSubagent

    private var isActive: Bool { AgentActivityPresentation.isActiveStatus(agent.status) }
    private var failed: Bool {
        let status = agent.status.lowercased()
        return status.contains("fail") || status.contains("error")
    }
    private var finished: Bool { ["complete", "completed", "done"].contains(agent.status.lowercased()) }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Group {
                if isActive {
                    DockStatusDot(tone: .working, size: 7, pulses: true)
                } else {
                    DockIcon(
                        failed ? .warningCircle : finished ? .checkCircle : .minusCircle, size: 14,
                        color: failed ? .dockWarning : finished ? .dockSuccess : .dockMetadataText)
                }
            }
            .frame(width: 14, height: 14).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(agent.name ?? agent.role ?? SessionTraceProjection.taskTitle(agent.goal))
                    .lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 0)
            Group {
                if finished, let duration = agent.durationSeconds, duration.isFinite, duration >= 0 {
                    Text(TurnActivityView.stepDuration(duration))
                } else if !finished {
                    Text(
                        agent.status.lowercased() == "stale"
                            ? "Status not current" : agent.status.replacingOccurrences(of: "_", with: " ").capitalized)
                }
            }
            .foregroundStyle(failed ? Color.dockWarning : Color.dockMetadataText).monospacedDigit().fixedSize()
        }
        .padding(.leading, CGFloat(min(agent.depth, 3)) * 12)
        .help(agent.goal)
        .accessibilityElement(children: .combine)
    }
}

private struct SessionRailCheckpointRow: View {
    let checkpoint: RestoreCheckpoint
    let canRestore: Bool
    let onRestore: () -> Void

    private static let iso8601 = ISO8601DateFormatter()

    /// Hermes stamps checkpoints with git's strict ISO-8601 author date.
    static func relativeTime(_ checkpoint: RestoreCheckpoint) -> String? {
        iso8601.date(from: checkpoint.timestamp)?.formatted(.relative(presentation: .named))
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            DockIcon(.gitCommit, size: 14, color: .dockMetadataText).frame(width: 14, height: 14)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(checkpoint.message.isEmpty ? String(checkpoint.hash.prefix(7)) : checkpoint.message)
                    .lineLimit(1).truncationMode(.tail).help(checkpoint.hash)
                if let time = Self.relativeTime(checkpoint) {
                    Text(time).dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                }
            }
            Spacer(minLength: 0)
            Button("Restore…", action: onRestore).buttonStyle(.dockLink).dockFont(.metadata).disabled(!canRestore)
                .help(
                    canRestore
                        ? "Restore files and rewind the chat to this checkpoint"
                        : "Wait for the turn to finish")
        }
    }
}

/// One plan: its progress from the file's checkboxes, or a way to ask Hermes to keep them.
private struct SessionRailPlanRow: View {
    let plan: SessionPlan
    let onOpen: () -> Void
    let onTrack: () -> Void
    let onUnlink: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: onOpen) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(plan.title).dockFont(.body, weight: .semibold).lineLimit(2)
                        Text(plan.fileName).dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                    DockIcon(.arrowSquareIn, size: 12, color: .dockMetadataText).accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .disabled(plan.isMissing)
            .help("Open this plan in a file tab, in Plan view.")
            status
        }
        .contextMenu {
            if plan.isLinked { Button("Remove from rail", icon: .minusCircle, action: onUnlink) }
        }
    }

    @ViewBuilder
    private var status: some View {
        if plan.isMissing {
            Text("File not found.").dockFont(.metadata).foregroundStyle(Color.dockWarning)
            Button("Remove from rail", action: onUnlink).buttonStyle(.dockLink)
                .help("The linked file was moved or deleted. Remove it from this session’s rail.")
        } else if let total = plan.total, total > 0 {
            let done = plan.done ?? 0
            DockProgressBar(fraction: Double(done) / Double(total), tint: DockStatusTone.complete.color)
                .accessibilityLabel("\(done) of \(total) done")
            HStack(spacing: 6) {
                Text("\(done)/\(total) done").foregroundStyle(Color.dockMetadataText)
                if plan.blocked > 0 {
                    Text("\(plan.blocked) blocked").foregroundStyle(DockStatusTone.attention.color)
                }
                if plan.source == .taskList {
                    Text("from task list").foregroundStyle(Color.dockMetadataText)
                        .help(
                            "The plan has no checkboxes, so this counts the session’s Hermes task list where tasks name the plan’s steps."
                        )
                }
            }
            .dockFont(.metadata).monospacedDigit()
            if let next = plan.nextUp {
                Text("Next up: \(next)").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).lineLimit(2)
            }
        } else {
            Text("No progress yet: neither the plan nor the task list marks its steps.")
                .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
            Button("Track progress", action: onTrack).buttonStyle(.dockLink)
                .help(
                    "Add a request to the chat composer asking Hermes to name its task list after this plan’s steps, so progress shows here. Herm never edits the plan."
                )
        }
    }
}

private struct SessionRailOutputRow: View {
    let record: ArtifactRecord

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Group {
                if record.kind == .file || record.kind == .image, let image = ArtifactFileIcon.image(for: record.label)
                {
                    Image(nsImage: image).renderingMode(.original).resizable().interpolation(.high).scaledToFit()
                } else {
                    DockIcon(record.kind == .interactive ? .squaresFour : .link, size: 14, color: .dockSecondaryText)
                }
            }
            .frame(width: 14, height: 14).accessibilityHidden(true)
            Text(record.label).lineLimit(2).truncationMode(.middle)
            Spacer(minLength: 0)
            DockIcon(.arrowSquareIn, size: 12, color: .dockMetadataText).accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// The session inspector tab for one rail output; the rail itself only lists them.
struct SessionOutputPreview: View {
    let record: ArtifactRecord
    let model: DockModel
    @State private var preview: ArtifactTextPreview.Content?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(record.label).dockFont(.body, weight: .semibold).textSelection(.enabled)
                Text(record.location).dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                    .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            }
            if record.generated == nil, record.unavailableBookmark == nil {
                HStack(spacing: 8) {
                    Button {
                        ArtifactOpener.open(record.value)
                    } label: {
                        DockIconLabel(record.kind == .link ? "Open link" : "Open", icon: .arrowSquareOut)
                    }
                    .buttonStyle(.dockSecondary)
                    DockCopyButton(
                        record.value, label: "Copy \(record.kind == .link ? "link" : "path")",
                        accessibilityLabel: "Copy \(record.kind == .link ? "link" : "path")",
                        presentation: .iconAndText, iconSize: 12, color: .dockPrimaryText
                    )
                    .buttonStyle(.dockSecondary)
                }
                .dockButtonSize(.compact)
            }
            content
        }
        .task(id: record.id) {
            guard record.kind == .file else { return }
            guard let url = ArtifactOpener.url(record.value), url.isFileURL else {
                preview = .binary
                return
            }
            let result = await Task.detached { ArtifactTextPreview.Content.load(url) }.value
            guard !Task.isCancelled else { return }
            preview = result
        }
    }

    @ViewBuilder private var content: some View {
        if let generated = record.generated {
            RichArtifactPreview(model: model, generated: generated)
        } else if record.unavailableBookmark != nil {
            Text("Source unavailable. Refresh to retry.").foregroundStyle(Color.dockWarning)
        } else if record.kind == .image, let url = ArtifactOpener.url(record.value) {
            ArtifactImagePreview(url: url, maximumPixelSize: 1600) {
                Text("Image preview unavailable").foregroundStyle(Color.dockMetadataText)
            }.scaledToFit().frame(maxWidth: .infinity)
        } else if let preview {
            switch preview {
            case .text(let text, let truncated):
                if ["md", "markdown"].contains(URL(fileURLWithPath: record.label).pathExtension.lowercased()) {
                    MarkdownMessageView(markdown: text, cacheKey: "artifact:\(record.id)")
                } else {
                    Text(text).dockFont(.metadata, design: .monospaced).textSelection(.enabled)
                }
                if truncated {
                    Text("Preview truncated — open the file to see the rest.").foregroundStyle(Color.dockMetadataText)
                }
            case .missing:
                Text("File no longer available").foregroundStyle(Color.dockWarning)
            case .binary:
                Text("No text preview available").foregroundStyle(Color.dockMetadataText)
            }
        } else if record.kind == .file {
            Text("Loading preview…").foregroundStyle(Color.dockMetadataText)
        } else {
            Text(record.value).textSelection(.enabled)
        }
    }
}
