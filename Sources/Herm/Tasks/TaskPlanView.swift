import AppKit
import SwiftUI

/// Where the inline editor sits and what a new line would wait on.
struct TaskPlanDraft: Equatable {
    let sectionID: String
    let projectID: String?
    /// The chain the editor follows, or nil at the end of an empty section.
    let chainID: KanbanTaskIdentity?
    /// The editor sits after this line's subtree; nil means after the whole chain.
    let anchorLineID: KanbanTaskIdentity?
    var depth: Int
    var text = ""
}

/// The project plan as an outline you write: each chain is a task and the
/// work that waits on it, indented underneath.
struct TaskPlanView: View {
    let sections: [TaskPlanSection]
    let projectNames: [TaskProjectEntry]
    let bots: [BotSummary]
    let visibleBots: [BotSummary]
    let avatarImages: [String: Data]
    let selectedTaskID: KanbanTaskIdentity?
    var revealTaskID: KanbanTaskIdentity?
    var onRevealFinished: (KanbanTaskIdentity) -> Void = { _ in }
    let parkedTasks: Set<KanbanTaskIdentity>
    let canCreate: (String?, KanbanTaskIdentity?, Bool) -> Bool
    let canAssign: (KanbanTaskSummary) -> Bool
    let canStart: (KanbanTaskSummary) -> Bool
    let canComplete: (KanbanTaskSummary) -> Bool
    let isPending: (KanbanTaskSummary) -> Bool
    /// Inbox lists work waiting on the person; it does not take new lines.
    let allowsWriting: Bool
    let showsProjectTags: Bool
    let onSelect: (KanbanTaskSummary) -> Void
    let onAssign: (KanbanTaskSummary, String?) -> Void
    /// Marks a task done; offered when its tool already says the item is finished.
    var onComplete: ((KanbanTaskSummary) -> Void)?
    let onCreate: (String, String?, KanbanTaskIdentity?, String?, String) async -> Bool
    let onDemand: (KanbanTaskSummary, Bool) -> Void
    var moveTargets: (KanbanTaskSummary) -> [KanbanLane] = { _ in [] }
    var onMove: (KanbanTaskSummary, KanbanLane) -> Void = { _, _ in }
    @State private var retry = TaskCreateRetry()
    /// Shown above the outline in the same scroll, such as Inbox's Needs you heading.
    var header: AnyView?
    /// Shown below the outline in the same scroll, such as the GitHub suggestions.
    var footer: AnyView?
    var gatewayBadge: GatewayPagePicker.Option?

    @State private var draft: TaskPlanDraft?
    @State private var isSubmitting = false
    @State private var collapsedChains: Set<KanbanTaskIdentity> = []
    @State private var openFinished: Set<String> = []
    @State private var highlight: KanbanTaskIdentity?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var draftFocused: Bool

    /// One indent step; also the width of the status column.
    static let indent: CGFloat = 22
    static let columnMaxWidth: CGFloat = 900

    var body: some View {
        // Lazy, and each section's chains are direct children of the stack, so only the rows near
        // the viewport are built while scrolling.
        let botLookup = KanbanBoardPresentation.makeSnapshot(tasks: [], bots: bots, visibleBots: visibleBots)
        let target = TaskPlanOutline.revealTarget(revealTaskID, in: sections)
        return ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let header { header }
                    ForEach(sections) { section in
                        sectionView(section, botLookup: botLookup)
                    }
                    if let footer { footer }
                }
                .dockPadding(.top, 18)
                .dockPadding(.bottom, 40)
                .taskReadingColumn()
            }
            .task(id: target) {
                guard let target else { return }
                collapsedChains.remove(target.chain)
                if let section = target.finishedSection { openFinished.insert(section) }
                // The new scope (or a just-expanded chain) must mount before scrolling.
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(DockMotion.scroll(reduceMotion: reduceMotion)) {
                    scroll.scrollTo(target.row, anchor: .center)
                    highlight = target.row
                }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                withAnimation(reduceMotion ? nil : .dockEase(duration: 0.28)) { highlight = nil }
                onRevealFinished(target.row)
            }
        }
    }

    // MARK: Sections and chains

    @ViewBuilder private func sectionView(
        _ section: TaskPlanSection, botLookup: KanbanBoardPresentation.Snapshot
    ) -> some View {
        Group {
            if let title = section.title {
                HStack(spacing: 7) {
                    DockIcon(
                        section.projectID == nil ? .folderDashed : .folder, size: 13,
                        color: section.projectID.map { TaskAccent.project($0).color } ?? Color.dockSecondaryText)
                    Text(title)
                        .dockFont(.navigation, weight: .semibold)
                        .foregroundStyle(Color.dockPrimaryText)
                }
                .accessibilityAddTraits(.isHeader)
                .dockPadding(.top, 12)
                .dockPadding(.bottom, 4)
            }
            ForEach(section.chains) { chain in
                chainView(chain, in: section, botLookup: botLookup)
            }
            if let draft, draft.sectionID == section.id,
                draft.chainID == nil || !section.chains.contains(where: { $0.id == draft.chainID })
            {
                editor(context: section.chains.last?.lines ?? [])
                    .dockPadding(.top, 10)
            } else if allowsWriting, canOpenDraft(projectID: section.projectID) {
                newChainButton(section)
            }
            if !section.finished.isEmpty {
                finishedFold(section, botLookup: botLookup)
            }
        }
    }

    private func chainView(
        _ chain: TaskPlanChain, in section: TaskPlanSection, botLookup: KanbanBoardPresentation.Snapshot
    ) -> some View {
        let isPlan = chain.lines.count > 1
        let collapsed = collapsedChains.contains(chain.id)
        let lines = collapsed ? [chain.head] : chain.lines
        return LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(lines) { line in
                lineView(
                    line, chain: chain, section: section, isHeading: isPlan && line.id == chain.id,
                    botLookup: botLookup)
                if let draft, draft.chainID == chain.id, draft.anchorLineID != nil,
                    lastLineOfSubtree(draft.anchorLineID, in: chain) == line.id, !collapsed
                {
                    editor(context: context(for: draft, in: chain))
                }
            }
            if let draft, draft.chainID == chain.id, draft.anchorLineID == nil, !collapsed {
                editor(context: chain.lines)
            }
        }
        .dockPadding(.top, isPlan ? 14 : 2)
    }

    private func lineView(
        _ line: TaskPlanLine, chain: TaskPlanChain, section: TaskPlanSection, isHeading: Bool,
        botLookup: KanbanBoardPresentation.Snapshot
    ) -> some View {
        let bot = botLookup.visibleBot(for: line.task.assignee)
        return TaskPlanLineRow(
            line: line,
            isHeading: isHeading,
            progress: isHeading ? (chain.doneCount, chain.lines.count) : nil,
            isCollapsed: collapsedChains.contains(chain.id),
            projectName: showsProjectTags
                ? TaskWorkspacePresentation.projectName(for: line.task.projectID, projects: projectNames) : nil,
            bot: bot,
            avatarImage: bot.flatMap { avatarImages[$0.id] },
            assignableBots: !isPending(line.task)
                && (parkedTasks.contains(line.id) ? canStart(line.task) : canAssign(line.task))
                ? visibleBots.filter {
                    !parkedTasks.contains(line.id) || line.task.assignee == nil || $0.id == line.task.assignee
                } : [],
            isParked: parkedTasks.contains(line.id),
            isSelected: line.id == selectedTaskID || line.id == highlight,
            canAddAfter: allowsWriting
                && (canOpenDraft(projectID: line.task.projectID)
                    || canOpenDraft(projectID: line.task.projectID, parent: line.id)),
            onSelect: onSelect,
            onAssign: onAssign,
            onComplete: canComplete(line.task) && !isPending(line.task) ? onComplete : nil,
            onToggle: {
                withAnimation(.dockEase(duration: 0.18)) {
                    if collapsedChains.contains(chain.id) {
                        collapsedChains.remove(chain.id)
                    } else {
                        collapsedChains.insert(chain.id)
                    }
                }
            },
            onAddAfter: {
                collapsedChains.remove(chain.id)
                openDraft(
                    TaskPlanDraft(
                        sectionID: section.id, projectID: section.projectID ?? line.task.projectID,
                        chainID: chain.id, anchorLineID: line.id, depth: line.depth + 1))
            },
            gatewayBadge: gatewayBadge, moveTargets: moveTargets(line.task), onMove: onMove
        )
        .equatable()
        .id(line.id)
        .onAppear { onDemand(line.task, true) }
        .onDisappear { onDemand(line.task, false) }
        .onChange(of: line.task) { _, task in onDemand(task, true) }
    }

    private func newChainButton(_ section: TaskPlanSection) -> some View {
        Button {
            openDraft(
                TaskPlanDraft(
                    sectionID: section.id, projectID: section.projectID, chainID: nil, anchorLineID: nil, depth: 0))
        } label: {
            HStack(spacing: 8) {
                DockIcon(.plus, size: 12, color: Color.dockMetadataText)
                    .frame(width: Self.indent)
                Text(section.chains.isEmpty ? "Write the first task…" : "Add a task…")
                    .dockFont(.body, weight: .medium)
                    .foregroundStyle(Color.dockPrimaryText)
                Spacer(minLength: 0)
            }
            .frame(height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .help("Write a new task here. Press Tab to make it wait on the task above.")
        .dockPadding(.top, 10)
        .accessibilityLabel(section.title.map { "Add a task to \($0)" } ?? "Add a task")
    }

    private func finishedFold(_ section: TaskPlanSection, botLookup: KanbanBoardPresentation.Snapshot) -> some View {
        let isOpen = openFinished.contains(section.id)
        let count = section.finished.reduce(0) { $0 + $1.lines.count }
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.dockEase(duration: 0.18)) {
                    if isOpen { openFinished.remove(section.id) } else { openFinished.insert(section.id) }
                }
            } label: {
                HStack(spacing: 8) {
                    DockIcon(isOpen ? .caretDown : .caretRight, size: 10, color: Color.dockMetadataText)
                        .frame(width: Self.indent)
                    Text(count == 1 ? "1 finished task" : "\(count) finished tasks")
                    Spacer(minLength: 0)
                }
                .dockFont(.metadata, weight: .medium)
                .foregroundStyle(Color.dockMetadataText)
                .frame(height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .help(isOpen ? "Hide finished tasks" : "Show finished tasks")
            if isOpen {
                ForEach(section.finished) { chain in
                    ForEach(chain.lines) { line in
                        lineView(line, chain: chain, section: section, isHeading: false, botLookup: botLookup)
                    }
                }
            }
        }
        .dockPadding(.top, 18)
    }

    // MARK: Inline editor
    private func canOpenDraft(projectID: String?, parent: KanbanTaskIdentity? = nil) -> Bool {
        canCreate(projectID, parent, false) || (!visibleBots.isEmpty && canCreate(projectID, parent, true))
    }

    private func editor(context: [TaskPlanLine]) -> some View {
        let maxDepth = TaskPlanOutline.maxDepthForNewLine(after: context)
        let depth = min(draft?.depth ?? 0, maxDepth)
        let parent = TaskPlanOutline.parentForNewLine(after: context, depth: depth)
        let mentionText = draft?.text ?? ""
        let canAssign = canCreate(draft?.projectID, parent?.id, true)
        let candidates = mentionCandidates(in: mentionText)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Color.clear.frame(width: CGFloat(depth) * Self.indent, height: 1)
                Circle()
                    .strokeBorder(Color.dockMetadataText, style: StrokeStyle(lineWidth: 1.4, dash: [2.5, 2]))
                    .frame(width: 14, height: 14)
                    .frame(width: 16)
                TextField(
                    "",
                    text: Binding(get: { draft?.text ?? "" }, set: { draft?.text = $0 }),
                    prompt: Text(depth == 0 ? "New task" : "Next step").foregroundStyle(Color.dockMetadataText)
                )
                .textFieldStyle(.plain)
                .dockFont(.body, weight: .medium)
                .foregroundStyle(Color.dockPrimaryText)
                .focused($draftFocused)
                .disabled(isSubmitting)
                .onSubmit {
                    if canAssign, let candidate = candidates.first,
                        TaskPlanOutline.parseDraft(mentionText, botIDs: visibleBots.map(\.id)).assignee == nil
                    {
                        pickMention(candidate)
                    } else {
                        submit(context: context, depth: depth)
                    }
                }
                .onKeyPress(.tab, phases: .down) { press in
                    let next = press.modifiers.contains(.shift) ? depth - 1 : depth + 1
                    draft?.depth = max(0, min(next, maxDepth))
                    return .handled
                }
                .onExitCommand { closeDraft() }
                if isSubmitting { DockLoadingIndicator().controlSize(.small) }
            }
            .dockPadding(.horizontal, 8)
            .frame(height: 34)
            .dockCard(padding: 0, isActive: true)
            .animation(.dockEase(duration: 0.14), value: depth)
            if !candidates.isEmpty && !isSubmitting {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(candidates) { bot in
                        Button {
                            pickMention(bot)
                        } label: {
                            HStack(spacing: 8) {
                                BotAvatarView(bot: bot, imageData: avatarImages[bot.id], size: 18, animated: false)
                                Text(bot.name).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.dockSecondary)
                        .disabled(!canAssign)
                    }
                    if !canAssign {
                        Text("Creating this task with a Bot is unavailable right now.")
                            .dockFont(.metadata)
                            .foregroundStyle(Color.dockMetadataText)
                    }
                }
                .dockPadding(.leading, CGFloat(depth) * Self.indent + 32)
            }
            hints(waitsOn: parent?.task.title)
                .dockPadding(.leading, CGFloat(depth) * Self.indent + 32)
        }
        .dockPadding(.vertical, 4)
    }

    private func mentionCandidates(in text: String) -> [BotSummary] {
        guard let range = TaskPlanOutline.draftMention(in: text) else { return [] }
        let query = String(text[range].dropFirst())
        return Array(
            visibleBots.filter {
                query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
                    || $0.id.localizedCaseInsensitiveContains(query)
            }.prefix(6))
    }

    private func pickMention(_ bot: BotSummary) {
        guard let text = draft?.text, let range = TaskPlanOutline.draftMention(in: text) else { return }
        draft?.text = text.replacingCharacters(in: range, with: "@\(bot.id) ")
        draftFocused = true
    }

    private func hints(waitsOn title: String?) -> some View {
        HStack(spacing: 12) {
            if let title {
                Text("Waits on “\(title)”")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(Color.dockSecondaryText)
            } else {
                Text("Starts on its own")
                    .foregroundStyle(Color.dockSecondaryText)
            }
            hint("return", "add")
            hint("tab", "wait on the line above")
            hint("⇧ tab", "outdent")
            if !visibleBots.isEmpty { hint("@name", "assign a Bot") }
            hint("esc", "close")
        }
        .dockFont(.compactStatus, weight: .medium)
        .foregroundStyle(Color.dockMetadataText)
    }

    private func hint(_ key: String, _ action: String) -> some View {
        HStack(spacing: 4) {
            Text(key).dockPill()
            Text(action)
        }
        .fixedSize()
        .help("Press \(key) to \(action)")
    }

    private func openDraft(_ newDraft: TaskPlanDraft) {
        draft = newDraft
        retry = TaskCreateRetry()
        DispatchQueue.main.async { draftFocused = true }
    }

    private func closeDraft() {
        draft = nil
        draftFocused = false
    }

    private func submit(context: [TaskPlanLine], depth: Int) {
        guard let current = draft, !isSubmitting else { return }
        let parsed = TaskPlanOutline.parseDraft(current.text, botIDs: visibleBots.map(\.id))
        guard !parsed.title.trimmingCharacters(in: .whitespaces).isEmpty else {
            closeDraft()
            return
        }
        let parent = TaskPlanOutline.parentForNewLine(after: context, depth: depth).map {
            KanbanTaskIdentity(boardSlug: $0.task.boardSlug, taskID: $0.task.id)
        }
        guard depth == 0 || parent != nil,
            canCreate(current.projectID, parent, parsed.assignee != nil)
        else { return }
        let key = retry.key(for: [parsed.title, current.projectID, parent?.boardSlug, parent?.taskID, parsed.assignee])
        isSubmitting = true
        Task {
            let created = await onCreate(parsed.title, current.projectID, parent, parsed.assignee, key)
            isSubmitting = false
            // Keep writing: the editor stays at the same depth for the next line.
            if created {
                retry = TaskCreateRetry()
                if draft?.sectionID == current.sectionID { draft?.text = "" }
            }
            draftFocused = true
        }
    }

    // MARK: Outline geometry

    /// The editor opened from a line sits after everything under that line.
    private func lastLineOfSubtree(_ lineID: KanbanTaskIdentity?, in chain: TaskPlanChain) -> KanbanTaskIdentity? {
        guard let lineID, let start = chain.lines.firstIndex(where: { $0.id == lineID }) else { return nil }
        let depth = chain.lines[start].depth
        var end = start
        while end + 1 < chain.lines.count, chain.lines[end + 1].depth > depth { end += 1 }
        return chain.lines[end].id
    }

    private func context(for draft: TaskPlanDraft, in chain: TaskPlanChain) -> [TaskPlanLine] {
        guard let last = lastLineOfSubtree(draft.anchorLineID, in: chain),
            let end = chain.lines.firstIndex(where: { $0.id == last })
        else { return chain.lines }
        return Array(chain.lines[...end])
    }
}

/// One outline line: status, title, then who has it and how urgent it is.
struct TaskPlanLineRow: View, Equatable {
    let line: TaskPlanLine
    let isHeading: Bool
    let progress: (done: Int, total: Int)?
    let isCollapsed: Bool
    let projectName: String?
    let bot: BotSummary?
    /// Only this row's avatar: comparing every Bot's image data per row made scrolling heavy.
    let avatarImage: Data?
    let assignableBots: [BotSummary]
    let isParked: Bool
    let isSelected: Bool
    let canAddAfter: Bool
    let onSelect: (KanbanTaskSummary) -> Void
    let onAssign: (KanbanTaskSummary, String?) -> Void
    let onComplete: ((KanbanTaskSummary) -> Void)?
    let onToggle: () -> Void
    let onAddAfter: () -> Void
    var gatewayBadge: GatewayPagePicker.Option?
    var moveTargets: [KanbanLane] = []
    var onMove: (KanbanTaskSummary, KanbanLane) -> Void = { _, _ in }

    @State private var isHovered = false
    @State private var isCompact = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.line == rhs.line && lhs.isHeading == rhs.isHeading && lhs.progress?.done == rhs.progress?.done
            && lhs.progress?.total == rhs.progress?.total && lhs.isCollapsed == rhs.isCollapsed
            && lhs.projectName == rhs.projectName && lhs.bot == rhs.bot && lhs.avatarImage == rhs.avatarImage
            && lhs.assignableBots == rhs.assignableBots && lhs.isSelected == rhs.isSelected
            && lhs.canAddAfter == rhs.canAddAfter && lhs.isParked == rhs.isParked
            && (lhs.onComplete == nil) == (rhs.onComplete == nil) && lhs.gatewayBadge == rhs.gatewayBadge
            && lhs.moveTargets == rhs.moveTargets
    }

    private var task: KanbanTaskSummary { line.task }
    private var source: TaskSourceLink? { TaskSourceLink.find(in: task.detail) }
    private var sourceStatus: TaskSourceStatus? { TaskSourceStatus.find(in: task.detail) }
    private var statusTitle: String { isParked ? "Not started" : TaskWorkspacePresentation.title(for: line.lane) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous)
        HStack(spacing: 8) {
            if line.depth > 0 {
                Color.clear.frame(width: CGFloat(line.depth - 1) * TaskPlanView.indent, height: 1)
                TaskPlanElbow()
                    .stroke(Color.dockBorder, style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round))
                    .frame(width: TaskPlanView.indent - 8, height: 30)
            }
            statusMark
            titleButton
            trailing
        }
        .dockPadding(.horizontal, 8)
        .frame(minHeight: isCompact && gatewayBadge != nil ? 46 : (isHeading ? 34 : 30))
        .onGeometryChange(for: Bool.self) {
            $0.size.width < 460
        } action: {
            isCompact = $0
        }
        .dockSelectionBackground(
            shape, active: isSelected, fill: DockThemePalette(theme: DockThemeRuntime.current).selectedFill,
            allowsInvert: false
        )
        .onHover { isHovered = $0 }
        .dockContextMenu {
            Button("Details", icon: .fileText) { onSelect(task) }
            if !line.isDone, !assignableBots.isEmpty {
                DockMenu(assignmentTitle, icon: .userCircle) { assignmentOptions }
            }
            if !moveTargets.isEmpty {
                DockMenu("Move to", icon: .arrowRight) {
                    TaskMoveOptions(targets: moveTargets, showsVerb: false) { onMove(task, $0) }
                }
            }
            if canAddAfter { Button("Add a step after this", icon: .plus) { onAddAfter() } }
            AttachToChatMenu { ChatContext(kanbanTask: task) }
            Divider()
            Button("Copy task ID", icon: .copy) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(task.id, forType: .string)
            }
        }
    }

    @ViewBuilder private var statusMark: some View {
        if isHeading {
            Button(action: onToggle) {
                DockIcon(line.lane.icon, size: 15, weight: line.isDone ? .fill : .regular, color: line.lane.color)
                    .frame(width: 16, height: 16)
                    .overlay(alignment: .leading) {
                        DockIcon(isCollapsed ? .caretRight : .caretDown, size: 8, color: Color.dockMetadataText)
                            .offset(x: -12)
                            .opacity(isHovered || isCollapsed ? 1 : 0)
                    }
            }
            .buttonStyle(.dockHover)
            .help(isCollapsed ? "Show the steps" : "Hide the steps")
            .accessibilityLabel(isCollapsed ? "Expand \(task.title)" : "Collapse \(task.title)")
        } else {
            DockIcon(line.lane.icon, size: 14, weight: line.isDone ? .fill : .regular, color: line.lane.color)
                .frame(width: 16, height: 16)
                .help(statusTitle)
        }
    }

    private var titleButton: some View {
        Button {
            onSelect(task)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(task.title)
                        .dockFont(isHeading ? .navigation : .body, weight: isHeading ? .semibold : .regular)
                        .foregroundStyle(line.isDone ? Color.dockMetadataText : Color.dockPrimaryText)
                        .strikethrough(line.isDone && !isHeading, color: Color.dockMetadataText.opacity(0.6))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                    if line.lane != .done, line.lane != .todo, line.lane != .ready {
                        Text(statusTitle)
                            .dockFont(.compactStatus, weight: .semibold)
                            .foregroundStyle(
                                isParked ? Color.dockMetadataText : Color.dockPrimaryText
                            )
                            .dockPill(
                                tint: isParked ? nil : line.lane.color, emphasized: !isParked && line.lane != .triage
                            )
                            .fixedSize()
                            .help(
                                isParked
                                    ? "No Bot will start this until you assign one"
                                    : "Status in Hermes Kanban")
                    }
                    if line.otherOpenParents > 0 {
                        Text(
                            line.otherOpenParents == 1
                                ? "also waits on 1 more" : "also waits on \(line.otherOpenParents) more"
                        )
                        .dockFont(.compactStatus, weight: .medium)
                        .foregroundStyle(Color.dockMetadataText)
                        .fixedSize()
                        .help("This task also waits on tasks shown elsewhere in the plan")
                    }
                    if let kind = source?.kind, let status = sourceStatus {
                        Text("\(status.title) · saved")
                            .dockFont(.compactStatus, weight: .medium)
                            .lineLimit(1)
                            .dockPill(tint: status.category.tint, emphasized: status.category != .todo)
                            .fixedSize()
                            .help("Saved status from \(kind.title). It isn't updated automatically.")
                            .accessibilityLabel("Saved \(kind.title) status: \(status.title)")
                    }
                    if let projectName {
                        HStack(spacing: 4) {
                            DockIcon(
                                .folder, size: 10,
                                color: task.projectID.map { TaskAccent.project($0).color } ?? Color.dockMetadataText)
                            Text(projectName).lineLimit(1)
                        }
                        .dockFont(.compactStatus, weight: .medium)
                        .foregroundStyle(Color.dockSecondaryText)
                        .dockPill()
                        .fixedSize()
                        .help("Project")
                    }
                    if !isCompact, let gatewayBadge {
                        GatewaySessionPill(name: gatewayBadge.name, isLocal: gatewayBadge.isLocal)
                            .fixedSize()
                    }
                    Spacer(minLength: 8)
                }
                if isCompact, let gatewayBadge {
                    GatewaySessionPill(name: gatewayBadge.name, isLocal: gatewayBadge.isLocal)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
        .help("\(task.title)\nClick for details · \(task.id)")
        .accessibilityLabel(
            [task.title, statusTitle, gatewayBadge.map { "Gateway: \($0.name)" }].compactMap { $0 }.joined(
                separator: ", ")
        )
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var trailing: some View {
        HStack(spacing: 12) {
            if let onComplete, line.lane != .done, line.lane != .running,
                let source, source.kind != .github, sourceStatus?.category == .done
            {
                Button("Mark done") { onComplete(task) }
                    .buttonStyle(.dockLink)
                    .dockFont(.metadata)
                    .help(
                        "Saved status from \(source.kind?.title ?? "its tool") says finished. Check before marking done."
                    )
            }
            if canAddAfter {
                Button(action: onAddAfter) {
                    DockIcon(.plus, size: 12, color: Color.dockSecondaryText)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.dockHover)
                .opacity(isHovered ? 1 : 0)
                .help("Add a step that waits on this")
                .accessibilityLabel("Add a step after \(task.title)")
            }
            if let progress {
                Text("\(progress.done) of \(progress.total) done")
                    .dockFont(.metadata)
                    .monospacedDigit()
                    .foregroundStyle(Color.dockMetadataText)
                    .frame(width: 84, alignment: .trailing)
                    .help("Steps finished in this chain")
            }
            Group {
                if let source, let kind = source.kind {
                    Link(destination: source.url) {
                        HStack(spacing: DockSpacing.tight) {
                            TaskSourceLogo(kind: kind, isOn: true, size: 13, tiled: false)
                            Text(kind.title)
                                .dockFont(.metadata)
                        }
                        .fixedSize()
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.dockLink)
                    .help("Open \(source.label) in \(kind.title)")
                    .accessibilityLabel("Open \(source.label) in \(kind.title)")
                } else {
                    Color.clear.frame(width: 22, height: 22).accessibilityHidden(true)
                }
            }
            assigneeControl
                .frame(width: isCompact ? 124 : 144, alignment: .leading)
            TaskPriorityBars(priority: task.priority)
        }
    }

    @ViewBuilder private var assigneeControl: some View {
        if line.isDone {
            assigneeLabel
                .help(task.assignee.map { "Assigned to \($0)" } ?? "Not assigned to a Bot")
        } else {
            DockMenu {
                TaskAssignmentOptions(
                    task: task, bots: assignableBots, isParked: isParked, showsGuidance: true, onAssign: onAssign)
            } label: {
                HStack(spacing: 4) {
                    assigneeLabel
                    DockIcon(.caretDown, size: 8, color: .dockMetadataText)
                        .accessibilityHidden(true)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .help(task.assignee.map { "Assigned to \($0). Click to change." } ?? "Assign a Bot to work on this")
        }
    }

    private var assignmentTitle: String {
        if isParked { return task.assignee == nil ? "Assign and start" : "Start" }
        return task.assignee == nil ? "Assign" : "Reassign"
    }

    private var assignmentOptions: some View {
        TaskAssignmentOptions(task: task, bots: assignableBots, isParked: isParked, onAssign: onAssign)
    }

    private var assigneeLabel: some View {
        HStack(spacing: 6) {
            if let bot {
                BotAvatarView(bot: bot, imageData: avatarImage, size: 18, animated: false)
                Text(isParked ? "Start: \(bot.name)" : "Reassign: \(bot.name)").foregroundStyle(Color.dockSecondaryText)
            } else if let name = task.assignee, !name.isEmpty {
                KanbanAssigneeInitialAvatar(assignee: name, size: 18)
                Text(isParked ? "Start: \(name)" : "Reassign: \(name)").foregroundStyle(Color.dockSecondaryText)
            } else {
                DockIcon(.userCirclePlus, size: 16, color: Color.dockMetadataText)
                Text(isParked ? "Assign and start" : "Assign").foregroundStyle(Color.dockMetadataText)
            }
        }
        .dockFont(.metadata)
        .lineLimit(1)
        .truncationMode(.tail)
    }
}

/// The hook that ties a line to the line it waits on.
struct TaskPlanElbow: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let x = rect.minX + 6
        path.move(to: CGPoint(x: x, y: rect.minY - 4))
        path.addLine(to: CGPoint(x: x, y: rect.midY - 4))
        path.addQuadCurve(to: CGPoint(x: x + 4, y: rect.midY), control: CGPoint(x: x, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

/// Three ascending bars; filled bars mark the Hermes priority bucket.
struct TaskPriorityBars: View {
    let priority: String?
    var showsValue = false

    var body: some View {
        let level = TaskWorkspacePresentation.priorityLevel(priority)
        let tint: Color = level == 3 ? .dockWarning : .dockPrimaryText
        let label = priority.map { "Priority \($0)" } ?? "No priority"
        HStack(spacing: 3) {
            HStack(alignment: .bottom, spacing: 1.5) {
                ForEach(1...3, id: \.self) { bar in
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(bar <= level ? tint : Color.dockMetadataText.opacity(0.3))
                        .frame(width: 3, height: CGFloat(4 + bar * 3))
                }
            }
            .frame(width: 14, height: 13, alignment: .bottom)
            if showsValue, let priority {
                Text(priority)
                    .monospacedDigit()
                    .foregroundStyle(level == 3 ? tint : Color.dockSecondaryText)
            }
        }
        .help(label)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }
}

extension TaskSourceStatus.Category {
    /// Board lane colors, so a tool's In Review reads like Hermes' Review.
    var tint: Color {
        switch self {
        case .todo: Color.dockMetadataText
        case .inProgress: KanbanLane.running.color
        case .review: KanbanLane.review.color
        case .blocked: KanbanLane.blocked.color
        case .done: KanbanLane.done.color
        }
    }
}

struct TaskMoveOptions: View {
    let targets: [KanbanLane]
    var showsVerb = true
    let onMove: (KanbanLane) -> Void

    var body: some View {
        ForEach(targets) { lane in
            let title = TaskWorkspacePresentation.title(for: lane)
            Button(showsVerb ? "Move to \(title)" : title, icon: .arrowRight) { onMove(lane) }
        }
    }
}

/// The shared Bot choices in the outline, context menu, and combined task list.
struct TaskAssignmentOptions: View {
    let task: KanbanTaskSummary
    let bots: [BotSummary]
    let isParked: Bool
    var showsGuidance = false
    let onAssign: (KanbanTaskSummary, String?) -> Void

    @ViewBuilder var body: some View {
        if showsGuidance {
            if bots.isEmpty {
                DockMenuSection("Assignment unavailable") {
                    Text(
                        isParked
                            ? "Starting this task is unavailable right now." : "No Bots can be assigned right now."
                    )
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockMetadataText)
                    .dockPadding(.horizontal, 8)
                    .dockPadding(.vertical, 4)
                }
            }
            if isParked, !bots.isEmpty {
                DockMenuSection("Start task") {
                    Text("The Bot starts when the task is ready.")
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockMetadataText)
                        .dockPadding(.horizontal, 8)
                }
            }
        }
        ForEach(bots) { candidate in
            Button {
                onAssign(task, candidate.id)
            } label: {
                HStack(spacing: 8) {
                    BotMenuAvatar(bot: candidate)
                    Text(
                        isParked
                            ? (task.assignee == nil
                                ? "Assign and start: \(candidate.name)" : "Start: \(candidate.name)")
                            : candidate.name)
                }
            }
            .disabled(
                isParked ? task.assignee != nil && task.assignee != candidate.id : task.assignee == candidate.id
            )
        }
        if !bots.isEmpty, !isParked, let assignee = task.assignee, !assignee.isEmpty {
            Divider()
            Button("Unassign") { onAssign(task, nil) }
        }
    }
}
