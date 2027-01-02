import AppKit
import Foundation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

extension WorkspaceActivitySidebar {
    @ViewBuilder
    var kanbanContent: some View {
        if combinedKanban {
            VStack(spacing: 0) {
                pageHeader
                GatewayKanbanBoard(sources: reportSources, onOpen: onOpenGatewayTask)
                    .dockPadding(.horizontal, 16)
                    .dockPadding(.bottom, 12)
            }
            .task(id: selectedMode == .kanban && hostVisible) {
                guard selectedMode == .kanban && hostVisible else { return }
                // New task offers each gateway's projects, which load on first visit.
                for source in reportSources where source.control.refreshState(for: "projects")?.lastSuccess == nil {
                    await source.control.refreshEventActivity()
                }
            }
        } else {
            singleGatewayKanbanContent
        }
    }

    private var singleGatewayKanbanContent: some View {
        VStack(spacing: 0) {
            pageHeader
            AdaptiveSplit(
                breakpoint: 940, primaryMinWidth: 560, secondaryMinWidth: KanbanInspectorPresentation.minimumWidth,
                secondaryIdealWidth: KanbanInspectorPresentation.preferredWidth,
                showsSecondary: selectedKanbanTask != nil, onBack: nil
            ) {
                // Header and toolbar stay fixed; the board takes the remaining
                // height so each lane scrolls its own cards.
                VStack(alignment: .leading, spacing: 0) {

                    VStack(alignment: .leading, spacing: 12) {
                        if titleRow == nil { kanbanToolbar }

                        if control.capabilityAvailable("kanban.create"), !kanbanCurrentSessionOnly,
                            isShowingKanbanComposer
                        {
                            createKanbanTaskForm
                                .transition(DockMotion.reveal(from: .top, reduceMotion: reduceMotion))
                        } else if kanbanCurrentSessionOnly {
                            DockIconLabel(
                                "Session cards must be created by a session-aware Kanban worker. Manual CLI cards are global.",
                                icon: .link
                            )
                            .dockFont(.compactStatus, weight: .regular)
                            .foregroundStyle(Color.dockMetadataText)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        if !control.kanbanDiagnostics.isEmpty {
                            DisclosureGroup(isExpanded: $isKanbanHealthExpanded) {
                                VStack(alignment: .leading, spacing: 6) {
                                    ForEach(control.kanbanDiagnostics) { diagnostic in
                                        Button {
                                            if let taskID = diagnostic.taskID,
                                                let task = control.kanbanTasks.first(where: { $0.id == taskID })
                                            {
                                                selectKanbanTask(task)
                                            }
                                        } label: {
                                            HStack(spacing: 6) {
                                                Text(diagnostic.severity.uppercased())
                                                    .foregroundStyle(
                                                        diagnostic.severity.lowercased() == "error"
                                                            ? Color.dockDestructive : Color.dockWarning)
                                                Text(diagnostic.title)
                                                    .foregroundStyle(Color.dockSecondaryText)
                                                    .lineLimit(1)
                                                Spacer()
                                                if diagnostic.taskID != nil { DockIcon(.caretRight) }
                                            }
                                            .dockFont(.metadata)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .dockPadding(.horizontal, DockSpacing.control)
                                            .dockPadding(.vertical, 5)
                                        }
                                        .buttonStyle(.dockHover)
                                        .disabled(diagnostic.taskID == nil)
                                    }
                                }
                                .dockPadding(.top, 5)
                            } label: {
                                HStack(spacing: 7) {
                                    DockIcon(.stethoscope)
                                        .foregroundStyle(Color.dockWarning)
                                    Text("Kanban health")
                                        .dockFont(.metadata, weight: .semibold)
                                    Text("\(control.kanbanDiagnostics.count)")
                                        .dockFont(.compactStatus, weight: .regular, design: .monospaced)
                                        .foregroundStyle(Color.dockMetadataText)
                                    Spacer()
                                    DockMenu(kanbanDiagnosticSeverity) {
                                        ForEach(["ALL", "ERROR", "WARNING", "INFO"], id: \.self) { severity in
                                            Button(severity) {
                                                kanbanDiagnosticSeverity = severity
                                                control.refreshKanbanDiagnostics(
                                                    severity: severity == "ALL" ? nil : severity.lowercased())
                                            }
                                        }
                                    }
                                    .dockFont(.compactStatus, weight: .regular)
                                    DockIconButton(
                                        icon: .arrowsClockwise, label: "Refresh board diagnostics", hasBackground: false
                                    ) {
                                        control.refreshKanbanDiagnostics(
                                            severity: kanbanDiagnosticSeverity == "ALL"
                                                ? nil : kanbanDiagnosticSeverity.lowercased())
                                    }
                                }
                            }
                            .disclosureGroupStyle(DockDisclosureGroupStyle())
                            .dockPadding(.horizontal, 10)
                            .dockPadding(.vertical, 7)
                            .background(Color.dockWarning.opacity(0.06))
                            .clipShape(RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous))
                        }

                        kanbanBoard
                            .frame(maxHeight: .infinity)
                        if let state = control.refreshState(for: "kanban.board"), let error = state.error {
                            HStack(alignment: .top, spacing: 8) {
                                DockIcon(.warning)
                                    .dockFont(.body, weight: .medium)
                                Text(state.isStale ? "Showing the last successful board. \(error)" : error)
                                    .dockFont(.navigation)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .foregroundStyle(Color.dockWarning)
                            .dockPadding(.horizontal, 10)
                            .dockPadding(.vertical, 9)
                            .background(Color.dockWarning.opacity(0.07))
                            .overlay(
                                RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous).stroke(
                                    Color.dockWarning.opacity(0.34), lineWidth: 0.5)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous))
                        }
                    }
                    .dockPadding(.horizontal, 16)
                    .dockPadding(.bottom, 12)
                    .frame(maxHeight: .infinity, alignment: .top)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onChange(of: control.requestedKanbanTask, initial: true) { _, task in
                    guard let task else { return }
                    control.requestedKanbanTask = nil
                    kanbanStatusFilter = "All"
                    kanbanAssigneeFilter = "All"
                    kanbanMineOnly = false
                    kanbanCurrentSessionOnly = false
                    applyKanbanFilters()
                    selectKanbanTask(task)
                }
                .onChange(of: control.kanbanTasks) { _, tasks in
                    // Board navigation clears the old list while fetching the new
                    // board. Keep a notch-selected card through that transition.
                    if tasks.isEmpty, control.isKanbanRefreshPending { return }
                    guard let selected = selectedKanbanTask else { return }
                    let board = selected.boardSlug ?? control.selectedKanbanBoardSlug
                    selectedKanbanTask = tasks.first {
                        $0.id == selected.id && ($0.boardSlug ?? control.selectedKanbanBoardSlug) == board
                    }
                }

            } secondary: {
                if let task = selectedKanbanTask {
                    // Bot lookup only; card details are not needed by the inspector.
                    kanbanDetailPanel(
                        task,
                        presentation: KanbanBoardPresentation.makeSnapshot(
                            tasks: [],
                            bots: botMode.bots,
                            visibleBots: botMode.visibleBots
                        )
                    )
                    .animation(.dockEase(duration: 0.2), value: selectedKanbanTask?.id)
                    .transition(DockMotion.reveal(from: .trailing, reduceMotion: reduceMotion))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: selectedMode == .kanban && hostVisible) {
            guard selectedMode == .kanban && hostVisible else { return }
            applyKanbanFilters(trigger: .background)
            while !Task.isCancelled {
                let hasLiveCards = control.kanbanTasks.contains {
                    ["running", "claimed", "in_progress", "blocked", "review", "waiting"].contains(
                        $0.status.lowercased())
                }
                try? await Task.sleep(for: hasLiveCards ? .seconds(5) : .seconds(15))
                guard !Task.isCancelled, selectedMode == .kanban else { return }
                applyKanbanFilters(trigger: .background)
            }
        }
    }

    var kanbanBoard: some View {
        KanbanBoardView(
            tasks: control.kanbanTasks,
            bots: botMode.bots,
            visibleBots: botMode.visibleBots,
            avatarImages: botMode.avatarImages,
            selectedTaskID: selectedKanbanTask?.id,
            selectedBoardSlug: control.selectedKanbanBoardSlug,
            isLoadingBoard: control.kanbanTasks.isEmpty && control.refreshState(for: "kanban.board")?.lastSuccess == nil
                && (control.isKanbanRefreshPending || control.refreshState(for: "kanban.board")?.isRefreshing == true),
            unblockTaskIDs: Set(
                control.kanbanTasks.filter {
                    control.canMutateKanbanTask(.unblock, task: $0)
                }.map(\.id)),
            actions: KanbanCardActionAvailability(
                details: true,
                edit: control.canMoveKanbanTasks,
                complete: control.canMutateKanbanTask(.complete),
                block: control.canMutateKanbanTask(.block),
                unblock: control.canMutateKanbanTask(.unblock),
                archive: control.canMutateKanbanTask(.archive),
                delete: control.canMoveKanbanTasks,
                move: control.canMoveKanbanTasks,
                assign: control.capabilityAvailable("kanban.reassign.reclaim")
                    && control.capabilityAvailable("kanban.boardArgument")
            ),
            pendingActionIDs: control.kanbanBoardPendingActionIDs(for: control.kanbanTasks),
            loadingDetailTaskID: control.loadingKanbanDetailTaskID,
            onSelect: { selectKanbanTask($0) },
            onAction: { requestKanbanAction($0, action: $1) },
            onDrop: { dropKanbanTask($0, on: $1) },
            onAssign: { control.assignKanbanTask($0, to: $1) },
            onEdit: requestKanbanEdit
        )
        .equatable()
    }

    var kanbanToolbar: some View {
        kanbanToolbarControls
            .dockPadding(.horizontal, 10)
            .dockPadding(.vertical, 8)
            .dockPaneTint(Color.dockSurface.opacity(0.28))
            .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }
    }

    @ViewBuilder
    var kanbanToolbarControls: some View {
        if combinedKanban {
            HStack(spacing: DockSpacing.control) {
                gatewayPicker
                GatewayNewTaskMenu(sources: reportSources)
            }
            .dockButtonSize(.compact)
        } else {
            singleGatewayKanbanToolbar
        }
    }

    private var singleGatewayKanbanToolbar: some View {
        HStack(spacing: 8) {
            // The floating window shows the picker in the page header instead.
            if titleRow != nil { gatewayPicker }
            DockMenu {
                if control.kanbanBoards.isEmpty {
                    Text(
                        control.isActionPending(control.refreshKanbanBoardsActionID)
                            ? "Loading boards…" : "Board inventory unavailable")
                } else {
                    ForEach(control.kanbanBoards.filter { !$0.archived }) { board in
                        Button {
                            control.selectKanbanBoard(board)
                            selectedKanbanTask = nil
                        } label: {
                            HStack {
                                Text(board.name)
                                if board.slug == control.selectedKanbanBoardSlug {
                                    Spacer()
                                    Ph.check.image()
                                }
                            }
                        }
                    }
                }
                if control.canCreateKanbanBoard {
                    Divider()
                    Button("New board…", icon: .plus) { isShowingKanbanBoardCreate = true }
                }
            } label: {
                kanbanToolbarChip(
                    control.kanbanBoards.first(where: { $0.slug == control.selectedKanbanBoardSlug })?.name
                        ?? control.selectedKanbanBoardSlug
                        ?? "Current board",
                    icon: .kanban
                )
            }
            .buttonStyle(.dockHover)
            .fixedSize()
            .help(
                control.refreshState(for: "kanban.boards")?.isStale == true
                    ? "Board inventory could not refresh. Showing the last available boards."
                    : "Select or create a Kanban board"
            )

            kanbanFilterControls

            if kanbanFiltersAreActive {
                DockIconButton(icon: .xCircle, label: "Clear Kanban filters", hasBackground: false) {
                    kanbanStatusFilter = "All"
                    kanbanAssigneeFilter = "All"
                    kanbanMineOnly = false
                    kanbanSort = "updated"
                    applyKanbanFilters()
                }
            }

            Spacer(minLength: 8)

            if !kanbanCurrentSessionOnly {
                let canCreate = control.capabilityAvailable("kanban.create")
                Button {
                    withAnimation(.dockEase(duration: 0.2)) {
                        isShowingKanbanComposer.toggle()
                    }
                } label: {
                    DockIconLabel(
                        isShowingKanbanComposer ? "Close" : "Add task", icon: isShowingKanbanComposer ? .x : .plus)
                }
                .buttonStyle(.dockPrimary)
                .dockFont(.metadata, weight: .semibold)
                .fixedSize()
                .disabled(!canCreate)
                .help(
                    canCreate
                        ? "Add a task to this board"
                        : "Kanban task creation isn’t verified on this gateway. Use Refresh to check again.")
            }
        }
    }

    var kanbanFiltersAreActive: Bool {
        kanbanStatusFilter != "All" || kanbanAssigneeFilter != "All" || kanbanMineOnly || kanbanSort != "updated"
    }

    func kanbanToolbarChip(_ title: String, icon: Ph) -> some View {
        HStack(spacing: 5) {
            DockIcon(icon)
                .dockFont(.compactStatus, weight: .semibold)
            Text(title)
                .lineLimit(1)
                .truncationMode(.middle)
            DockIcon(.caretDown)
                .dockFont(size: 8, weight: .bold)
        }
        .dockFont(.metadata, weight: .semibold)
        .foregroundStyle(Color.dockSecondaryText)
        .dockPadding(.horizontal, 8)
        .dockPadding(.vertical, 6)
        .background(Capsule().dockSurfaceFill(Color.dockSurface2.opacity(0.76)))
        .clipShape(Capsule())
    }

    var kanbanFilterControls: some View {
        HStack(spacing: 6) {
            Button {
                isShowingKanbanStatusFilter.toggle()
            } label: {
                kanbanFilterChip(kanbanStatusFilter == "All" ? "Status" : kanbanStatusFilter, icon: .funnelSimple)
            }
            .dockPopover(isPresented: $isShowingKanbanStatusFilter, arrowEdge: .bottom) {
                kanbanStatusPopover
            }
            Button {
                isShowingKanbanAssigneeFilter.toggle()
            } label: {
                kanbanFilterChip(kanbanAssigneeFilter == "All" ? "Assignee" : kanbanAssigneeFilter, icon: .users)
            }
            .dockPopover(isPresented: $isShowingKanbanAssigneeFilter, arrowEdge: .bottom) {
                kanbanAssigneePopover
            }
            Button {
                kanbanMineOnly.toggle()
                applyKanbanFilters()
            } label: {
                kanbanFilterChip("Mine", icon: .user, isSelected: kanbanMineOnly)
            }
            .dockToggleIndicator(kanbanMineOnly)
            .accessibilityValue(kanbanMineOnly ? "On" : "Off")
            DockMenu {
                ForEach(["updated", "created-desc", "priority-desc", "title"], id: \.self) { value in
                    Button(kanbanSortLabel(value)) {
                        kanbanSort = value
                        applyKanbanFilters()
                    }
                }
            } label: {
                kanbanFilterChip(kanbanSort == "updated" ? "Sort" : kanbanSortLabel(kanbanSort), icon: .arrowsDownUp)
            }
            .fixedSize()
        }
        .buttonStyle(.dockHover)
        .dockFont(.metadata, weight: .semibold)
        .disabled(control.isKanbanRefreshPending)
    }

    var kanbanAssigneeOptions: [String] {
        Set(
            control.kanbanAssignees
                + control.kanbanTasks.compactMap { task in
                    guard let assignee = task.assignee?.trimmingCharacters(in: .whitespacesAndNewlines),
                        !assignee.isEmpty
                    else { return nil }
                    return assignee
                }
        ).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func kanbanSortLabel(_ value: String) -> String {
        switch value {
        case "created-desc": "Created"
        case "priority-desc": "Priority"
        case "title": "Title"
        default: "Updated"
        }
    }

    func kanbanFilterChip(_ title: String, icon: Ph, isSelected: Bool = false) -> some View {
        HStack(spacing: 6) {
            DockIcon(icon)
                .dockFont(.metadata, weight: .semibold)
            Text(title)
                .lineLimit(1)
            DockIcon(.caretDown)
                .dockFont(size: 8, weight: .bold)
        }
        .foregroundStyle(isSelected ? Color.dockAccent : Color.dockSecondaryText)
        .dockPadding(.horizontal, 9)
        .dockPadding(.vertical, 7)
        .background(isSelected ? Color.dockAccent.opacity(0.14) : Color.dockSurface.opacity(0.72))
        .clipShape(Capsule())
        .overlay {
            Capsule().stroke(isSelected ? Color.dockAccent.opacity(0.28) : Color.dockBorderLight, lineWidth: 0.5)
        }
    }

    var kanbanStatusPopover: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                DockIcon(.circlesFour)
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(Color.dockAccent)
                Text("STATUS")
                    .dockFont(.metadata, weight: .bold)
                    .tracking(0.9)
                    .foregroundStyle(Color.dockMetadataText)
                Spacer()
                Text("\(KanbanLane.allCases.count)")
                    .dockFont(.compactStatus, weight: .semibold, design: .monospaced)
                    .foregroundStyle(Color.dockMetadataText)
            }
            .dockPadding(.horizontal, 12)
            .dockPadding(.vertical, 11)
            .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }

            ScrollView {
                LazyVStack(spacing: 3) {
                    kanbanStatusRow(nil, title: "All statuses", isSelected: kanbanStatusFilter == "All")
                    ForEach(KanbanLane.allCases) { lane in
                        kanbanStatusRow(lane, title: lane.rawValue, isSelected: kanbanStatusFilter == lane.rawValue)
                    }
                }
                .dockPadding(8)
            }
            .frame(maxHeight: 320)
        }
        .frame(width: 270)
        .background(Color.dockCanvas)
    }

    func kanbanStatusRow(_ lane: KanbanLane?, title: String, isSelected: Bool) -> some View {
        Button {
            kanbanStatusFilter = lane?.rawValue ?? "All"
            isShowingKanbanStatusFilter = false
            applyKanbanFilters()
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill((lane?.color ?? Color.dockAccent).opacity(0.18))
                    if let lane {
                        DockIcon(lane.icon)
                            .foregroundStyle(lane.color)
                    } else {
                        DockIcon(.circlesFour)
                            .dockFont(.metadata, weight: .semibold)
                            .foregroundStyle(Color.dockAccent)
                    }
                }
                .frame(width: 30, height: 30)
                Text(title)
                    .dockFont(.navigation, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if isSelected {
                    DockIcon(.check)
                        .dockFont(.body, weight: .bold)
                        .foregroundStyle(Color.dockAccent)
                }
            }
            .dockPadding(.horizontal, 8)
            .dockPadding(.vertical, 5)
            .background(isSelected ? Color.dockAccent.opacity(0.11) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
    }

    var kanbanAssigneePopover: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                DockIcon(.users)
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(Color.dockAccent)
                Text("ASSIGNEE")
                    .dockFont(.metadata, weight: .bold)
                    .tracking(0.9)
                    .foregroundStyle(Color.dockMetadataText)
                Spacer()
                Text("\(kanbanAssigneeOptions.count)")
                    .dockFont(.compactStatus, weight: .semibold, design: .monospaced)
                    .foregroundStyle(Color.dockMetadataText)
            }
            .dockPadding(.horizontal, 12)
            .dockPadding(.vertical, 11)
            .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }

            ScrollView {
                LazyVStack(spacing: 3) {
                    kanbanAssigneeRow("All", isSelected: kanbanAssigneeFilter == "All")
                    ForEach(kanbanAssigneeOptions, id: \.self) { assignee in
                        kanbanAssigneeRow(assignee, isSelected: kanbanAssigneeFilter == assignee)
                    }
                }
                .dockPadding(8)
            }
            .frame(maxHeight: 320)
        }
        .frame(width: 270)
        .background(Color.dockCanvas)
    }

    func kanbanAssigneeRow(_ assignee: String, isSelected: Bool) -> some View {
        Button {
            kanbanAssigneeFilter = assignee
            isShowingKanbanAssigneeFilter = false
            applyKanbanFilters()
        } label: {
            HStack(spacing: 10) {
                if assignee == "All" {
                    ZStack {
                        RoundedRectangle(cornerRadius: DockLayout.controlRadius - 1, style: .continuous)
                            .fill(Color.dockAccent.opacity(0.18))
                        DockIcon(.users)
                            .dockFont(.body, weight: .semibold)
                            .foregroundStyle(Color.dockAccent)
                    }
                    .frame(width: 30, height: 30)
                } else {
                    if let bot = botMode.visibleBots.first(where: {
                        $0.id.caseInsensitiveCompare(assignee) == .orderedSame
                    }) {
                        BotAvatarView(bot: bot, imageData: botMode.avatarImages[bot.id], size: 30)
                    } else {
                        KanbanAssigneeInitialAvatar(assignee: assignee)
                    }
                }
                Text(assignee == "All" ? "All assignees" : assignee)
                    .dockFont(.navigation, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if isSelected {
                    DockIcon(.check)
                        .dockFont(.body, weight: .bold)
                        .foregroundStyle(Color.dockAccent)
                }
            }
            .dockPadding(.horizontal, 8)
            .dockPadding(.vertical, 5)
            .background(isSelected ? Color.dockAccent.opacity(0.11) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.dockHover)
    }

    func applyKanbanFilters(
        trigger: ControlCenterModel.KanbanRefreshTrigger = .user
    ) {
        if combinedKanban {
            for source in reportSources { source.control.refreshGlobalKanban(trigger: trigger) }
            return
        }
        control.refreshVisibleKanban(
            filter: KanbanListFilter(
                status: kanbanStatusFilter == "All" ? nil : kanbanStatusFilter.lowercased(),
                assignee: kanbanAssigneeFilter == "All" ? nil : kanbanAssigneeFilter,
                mine: kanbanMineOnly,
                sessionID: kanbanCurrentSessionOnly ? model.kanbanSessionID : nil,
                sort: kanbanSort
            ), trigger: trigger)
    }

    var createKanbanTaskForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                DockIcon(.plus)
                    .dockFont(.metadata, weight: .bold)
                    .foregroundStyle(Color.dockAccent)
                Text("ADD TASK")
                    .dockFont(.body, weight: .semibold)
                    .tracking(1.1)
                    .foregroundStyle(Color.dockSecondaryText)
            }
            HStack(spacing: 8) {
                dockTextField("What needs to be done?", text: $kanbanTitle)
                Button {
                    isShowingKanbanConfirmation = true
                } label: {
                    Group {
                        if control.isCreatingKanbanTask {
                            DockLoadingIndicator(color: .dockPrimaryText).controlSize(.small)
                        } else {
                            DockIcon(.arrowUpRight)
                                .dockFont(.navigation, weight: .bold)
                        }
                    }
                }
                .buttonStyle(.dockPrimary)
                .opacity(canCreateKanbanTask && !control.isCreatingKanbanTask ? 1 : 0.42)
                .disabled(!canCreateKanbanTask || control.isCreatingKanbanTask)
                .help("Create task")
            }
            .dockButtonSize(.standard)
            DockTextField("Add context for Herm (optional)", text: $kanbanBody, axis: .vertical)
                .lineLimit(1...3)
                .textFieldStyle(.plain)
                .dockFont(.navigation)
                .foregroundStyle(Color.dockPrimaryText)
                .dockPadding(.horizontal, 10)
                .dockPadding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous).dockSurfaceFill(
                        Color.dockSurface)
                )
                .clipShape(RoundedRectangle(cornerRadius: DockLayout.controlRadius, style: .continuous))
        }
        .dockCard(padding: 12)
    }

    func selectKanbanTask(_ task: KanbanTaskSummary) {
        selectedKanbanTask = task
        kanbanInspectorTab = .overview
        loadSelectedKanbanDetail(task)
    }

    func loadSelectedKanbanDetail(_ task: KanbanTaskSummary) {
        control.loadKanbanTask(task, scoped: selectedMode == .tasks)
    }

    func kanbanEditIdentity(_ task: KanbanTaskSummary) -> KanbanTaskIdentity? {
        guard selectedMode == .kanban, !combinedKanban,
            let board = task.boardSlug ?? control.selectedKanbanBoardSlug, !board.isEmpty
        else { return nil }
        return KanbanTaskIdentity(boardSlug: board, taskID: task.id)
    }

    func requestKanbanEdit(_ task: KanbanTaskSummary) {
        guard let identity = kanbanEditIdentity(task), control.canMoveKanbanTasks,
            !control.isActionPending(control.kanbanWriteID(task))
        else { return }
        kanbanTaskEditRequest = .init(id: identity, binding: control.clientBindingGeneration)
    }

    /// Done and Blocked release a worker claim, so a drop there goes through
    /// the same confirmation as the card menu; other lanes move immediately.
    func dropKanbanTask(_ task: KanbanTaskSummary, on lane: KanbanLane) {
        // Lanes a card cannot enter already refuse the drag with the
        // forbidden cursor, so `.none` and `.refused` never reach here.
        switch KanbanBoardPresentation.dropOutcome(taskStatus: task.status, target: lane) {
        case .move(let lane):
            control.moveKanbanTask(task, to: lane)
        case .confirm(let action):
            requestKanbanAction(task, action: action)
        case .none, .refused:
            break
        }
    }

    func requestKanbanAction(_ task: KanbanTaskSummary, action: KanbanTaskAction) {
        kanbanChangeRequest = KanbanChangeRequest(task: task, action: action, scope: kanbanConfirmationScope)
        isShowingKanbanChangeConfirmation = true
    }

    func kanbanMetadataPill(_ value: String, tint: Color) -> some View {
        Text(value).dockPill(tint: tint)
    }

    func kanbanAssigneePill(
        _ assignee: String,
        presentation: KanbanBoardPresentation.Snapshot
    ) -> some View {
        HStack(spacing: 5) {
            if let bot = presentation.visibleBot(for: assignee) {
                BotAvatarView(bot: bot, imageData: botMode.avatarImages[bot.id], size: 18)
            } else {
                KanbanAssigneeInitialAvatar(assignee: assignee, size: 18)
            }
            Text(assignee)
                .lineLimit(1)
        }
        .dockPill(tint: .dockSecondaryText)
    }

    func kanbanModelMetadataRow(_ metadata: KanbanModelMetadataPresentation) -> some View {
        HStack(spacing: 5) {
            DockIcon(metadata.isOverride ? .arrowsClockwise : .cpu)
                .dockFont(.metadata, weight: .semibold)
            if metadata.isOverride { Text("OVERRIDE ·") }
            ProviderLabel(metadata.provider, title: metadata.label)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .dockFont(.compactStatus, weight: .medium, design: .monospaced)
        .foregroundStyle(metadata.isOverride ? Color.dockWarning : Color.dockMetadataText)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func isRedundantKanbanStatus(_ event: String, for lane: KanbanLane) -> Bool {
        let normalizedEvent =
            event
            .lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: " ", with: "")
        let normalizedLane = lane.rawValue.lowercased()
        return normalizedEvent == normalizedLane
            || (lane == .done && ["complete", "completed", "archived"].contains(normalizedEvent))
            || (lane == .blocked && ["failed", "error"].contains(normalizedEvent))
    }

    func kanbanDetailPanel(
        _ task: KanbanTaskSummary,
        presentation: KanbanBoardPresentation.Snapshot
    ) -> some View {
        let lane = KanbanBoardPresentation.lane(for: task.status)
        let scoped = selectedMode == .tasks
        let board = scoped ? task.boardSlug : task.boardSlug ?? control.selectedKanbanBoardSlug
        let identity = KanbanTaskIdentity(boardSlug: board, taskID: task.id)
        let isCurrentDetail = control.kanbanDetailTaskIdentity == identity
        let cached = isCurrentDetail ? control.kanbanDetail : nil
        let detail = cached ?? ControlCenterModel.fallbackKanbanTaskDetail(task, boardSlug: board)
        let isRefreshing = isCurrentDetail && control.loadingKanbanDetailTaskID == task.id
        let hasCurrentHandoff =
            cached?.status == task.status && !isRefreshing && control.kanbanDetailError == nil
            && (task.latestEventAt == nil
                || (detail.events.last?.createdAt ?? .distantPast) >= (task.latestEventAt ?? .distantPast))
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    kanbanInspectorStatus(task, lane: lane).fixedSize()
                    if let priority = detail.priority ?? task.priority {
                        kanbanMetadataPill("P\(priority)", tint: .dockSecondaryText)
                            .accessibilityLabel("Priority \(priority)")
                    }
                    Text(verbatim: detail.id)
                        .dockFont(.compactStatus, design: .monospaced)
                        .foregroundStyle(Color.dockMetadataText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(detail.id)
                    kanbanCopyButton(detail.id, help: "Copy task ID · \(detail.id)")
                    Spacer(minLength: 0)
                    DockToolGroup {
                        if kanbanEditIdentity(task) != nil, kanbanRecovery(for: task, lane: lane) == nil {
                            DockIconButton(icon: .pencilSimple, label: "Edit task") { requestKanbanEdit(task) }
                                .disabled(
                                    !control.canMoveKanbanTasks || control.isActionPending(control.kanbanWriteID(task)))
                        }
                        AttachToChatMenu(icon: true) { ChatContext(kanbanTask: task) }
                        DockIconButton(icon: .arrowsClockwise, label: "Refresh details", isBusy: isRefreshing) {
                            loadSelectedKanbanDetail(task)
                        }
                        DockMenu {
                            kanbanDetailActions(task, detail: detail, lane: lane)
                        } label: {
                            DockIconButtonLabel(icon: .dotsThree, hasBackground: false)
                        }
                        .buttonStyle(.dockHover)
                        .fixedSize()
                        .help("Task actions")
                        .accessibilityLabel("Task actions")
                        DockIconButton(icon: .x, label: "Close task details") {
                            if inspectedGatewayTask != nil { onClose() } else { selectedKanbanTask = nil }
                        }
                    }
                }
                Text(verbatim: detail.title)
                    .dockFont(.pageTitle, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                    .lineLimit(3)
                    .help(detail.title)
                    .textSelection(.enabled)
                KanbanTenantPill(tenant: detail.tenant)
            }
            .foregroundStyle(Color.dockSecondaryText)
            .dockPadding(.horizontal, 16)
            .dockPadding(.top, 16)
            .dockPadding(.bottom, 12)

            HStack(spacing: 2) {
                ForEach(KanbanInspectorTab.allCases) { tab in
                    DockTabButton(
                        title: tab.rawValue,
                        isSelected: kanbanInspectorTab == tab, fillsWidth: true
                    ) { kanbanInspectorTab = tab }
                }
            }
            .dockTabTrack()
            .dockPadding(.horizontal, 16)
            .dockPadding(.bottom, 8)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Task details tabs")

            KanbanInspectorBody { draft in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 16) {
                        if isCurrentDetail, let error = control.kanbanDetailError, !error.isEmpty {
                            HStack(spacing: 8) {
                                DockIcon(.warning)
                                Text(error).lineLimit(3)
                                Spacer()
                                Button("Retry") { loadSelectedKanbanDetail(task) }
                                    .buttonStyle(.dockCompact)
                            }
                            .dockFont(.metadata)
                            .foregroundStyle(Color.dockWarning)
                        }

                        if kanbanInspectorTab == .overview {
                            kanbanOverviewContent(
                                task, detail: detail, lane: lane, presentation: presentation,
                                handoff: hasCurrentHandoff ? detail.handoff : nil, isRefreshingHandoff: isRefreshing)
                        } else if kanbanInspectorTab == .details {
                            kanbanFacts(task, detail: detail, presentation: presentation)
                        } else {
                            kanbanActivitySection(
                                task,
                                detail,
                                isRefreshing: isRefreshing, draft: draft
                            )
                            .task(id: "\(scoped):\(board ?? ""):\(detail.id):\(hostVisible)") {
                                guard hostVisible else { return }
                                // ponytail: 4s poll of task details; Hermes has no per-task push stream.
                                while !Task.isCancelled, !["done", "archived"].contains(task.status.lowercased()) {
                                    try? await Task.sleep(for: .seconds(4))
                                    if Task.isCancelled { break }
                                    await control.refreshKanbanTaskQuietly(task, scoped: scoped)
                                }
                            }
                        }
                    }
                    .dockPadding(16)
                    .frame(maxWidth: 700, alignment: .topLeading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(kanbanInspectorTab)
            }
            .id(identity)
            .id(control.clientBindingGeneration)
            .id(control.projectProfileID)
            .id(ObjectIdentifier(control))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .disclosureGroupStyle(DockDisclosureGroupStyle())
        .background(Color.dockCanvas)
        .overlay(alignment: .leading) { Color.dockBorder.frame(width: DockLayout.paneDivider) }
        .onChange(of: task) { previous, current in
            let eventChanged =
                previous.latestEventAt != current.latestEventAt
                || previous.latestEventKind != current.latestEventKind
                || previous.latestEventNote != current.latestEventNote
            let hasStatusContext = [.triage, .todo, .blocked, .review, .done].contains(lane)
            guard hostVisible, previous.taskIdentity == current.taskIdentity,
                previous.status != current.status || (hasStatusContext && eventChanged)
            else { return }
            loadSelectedKanbanDetail(current)
        }
    }

    func kanbanAttachmentSection(_ attachments: [KanbanAttachmentSummary]) -> some View {
        kanbanInspectorSection("Attachments") {
            ForEach(attachments) { attachment in
                Button {
                    kanbanAttachmentPreview = attachment
                } label: {
                    HStack(spacing: 7) {
                        DockIcon(.paperclip)
                        Text(attachment.name).underline().lineLimit(1)
                        Spacer(minLength: 4)
                        if let size = attachment.sizeBytes {
                            Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockSecondaryText)
                    .dockPadding(.horizontal, DockSpacing.control)
                    .dockPadding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.dockHover)
                .help("Preview \(attachment.name)")
            }
        }
    }

    func kanbanActivitySection(
        _ task: KanbanTaskSummary, _ detail: KanbanTaskDetail, isRefreshing: Bool, draft: Binding<String>
    ) -> some View {
        let scoped = selectedMode == .tasks
        let canComment = control.canRunKanbanMutation(.comment, task: task, scoped: scoped)
        return VStack(alignment: .leading, spacing: 14) {
            if let why = detail.blockExplanation {
                kanbanBlockExplanation(
                    why, title: kanbanBlockTitle(detail, lane: KanbanBoardPresentation.lane(for: task.status)))
            }
            kanbanInspectorSection(detail.hasComments ? "Comments (\(detail.comments.count))" : "Comments") {
                KanbanCommentComposer(
                    text: draft,
                    isAvailable: canComment,
                    isRefreshing: isRefreshing,
                    isPending: control.isActionPending(control.kanbanWriteID(task))
                ) { text, onSuccess in
                    control.mutateKanban(
                        KanbanMutationRequest(task: task, kind: .comment, value: text, reclaimFirst: false),
                        scoped: scoped, onSuccess: onSuccess)
                }
                .id(task.taskIdentity)
                kanbanCommentHistory(detail, isRefreshing: isRefreshing)
            }
            if !detail.diagnostics.isEmpty || !detail.parents.isEmpty || !detail.children.isEmpty
                || (detail.currentStepKey ?? task.currentStepKey) != nil
            {
                DisclosureGroup("Task context") {
                    VStack(alignment: .leading, spacing: 12) {
                        if let step = detail.currentStepKey ?? task.currentStepKey, !step.isEmpty {
                            kanbanInspectorSection("Current step") {
                                Text(step).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                            }
                        }
                        kanbanCardDiagnostics(task, detail: detail)
                        kanbanDependencies(detail)
                    }
                    .dockPadding(.top, 6)
                }
                .id(task.taskIdentity)
            }
            if detail.events.isEmpty, let event = task.latestEventKind, !event.isEmpty {
                kanbanInspectorSection("Latest board event") {
                    kanbanActivityRow(
                        event.replacingOccurrences(of: "_", with: " ").capitalized,
                        date: task.latestEventAt,
                        text: KanbanInspectorPresentation.readableEventNote(task.latestEventNote, kind: event),
                        icon: .clockCounterClockwise)
                }
            }
            if detail.hasEvents || detail.hasRuns || !isRefreshing {
                kanbanActivityHistory(detail)
            }
        }
        .foregroundStyle(Color.dockPrimaryText)
    }

    @ViewBuilder
    private func kanbanCommentHistory(_ detail: KanbanTaskDetail, isRefreshing: Bool) -> some View {
        if detail.comments.isEmpty {
            Text(
                isRefreshing
                    ? "Loading comments…"
                    : detail.hasComments ? "No comments yet." : "Hermes did not return comments for this card."
            )
            .dockFont(.metadata)
            .foregroundStyle(Color.dockMetadataText)
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(detail.comments.reversed()) { comment in
                    kanbanActivityRow(
                        comment.author, date: comment.createdAt, text: comment.body,
                        icon: .chatCircle, isComment: true)
                }
            }
        }
    }

    private func kanbanActivityHistory(_ detail: KanbanTaskDetail) -> some View {
        Group {
            DisclosureGroup(
                detail.hasEvents ? "Event timeline (\(detail.events.count))" : "Event timeline",
                isExpanded: $kanbanTimelineExpanded
            ) {
                if detail.events.isEmpty {
                    Text(detail.hasEvents ? "No events were recorded." : "Hermes did not return the event timeline.")
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockMetadataText)
                } else {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(detail.events.reversed()) { event in
                            kanbanActivityRow(
                                event.kind.replacingOccurrences(of: "_", with: " ").capitalized,
                                date: event.createdAt,
                                text: KanbanInspectorPresentation.readableEventNote(event.note, kind: event.kind),
                                icon: kanbanTimelineIcon(event.kind),
                                context: KanbanInspectorPresentation.eventContext(event))
                        }
                    }
                }
            }
            .id(detail.id)
            DisclosureGroup(
                detail.hasRuns ? "Run history (\(detail.runs.count))" : "Run history", isExpanded: $kanbanRunsExpanded
            ) {
                kanbanRunHistory(detail)
            }
            .id(detail.id)
        }
    }

    private func kanbanTimelineIcon(_ kind: String) -> Ph {
        switch kind {
        case "blocked", "block_loop_detected", "gave_up": .warning
        case "completed": .checkCircle
        case "created": .plus
        case "commented": .chatCircle
        case "status", "unblocked", "dependency_wait": .arrowRight
        default: .clockCounterClockwise
        }
    }

    private func kanbanActivityRow(
        _ title: String, date: Date?, text: String?, icon: Ph, isComment: Bool = false, context: [String] = []
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            DockIcon(icon, size: 13, color: .dockMetadataText)
                .frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Text(verbatim: title).fixedSize()
                        Spacer(minLength: 0)
                        if let date { kanbanActivityDate(date).fixedSize() }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: title)
                        if let date { kanbanActivityDate(date) }
                    }
                }
                .dockFont(.metadata, weight: .semibold)
                if !context.isEmpty {
                    Text(context.joined(separator: " · "))
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockMetadataText)
                }
                if let text {
                    KanbanInspectorText(
                        text: text, role: .metadata, limit: 260,
                        disclosureTitle: isComment ? "Full comment" : "Full note", rendersMarkdown: isComment)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .dockPadding(.vertical, 8)
        .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }
    }

    private func kanbanActivityDate(_ date: Date) -> some View {
        let fullDate = date.formatted(date: .abbreviated, time: .standard)
        return Text(date, format: .dateTime.month(.abbreviated).day().hour().minute())
            .dockFont(.compactStatus)
            .foregroundStyle(Color.dockMetadataText)
            .help(fullDate)
            .accessibilityLabel(fullDate)
    }

    private func kanbanRunHistory(_ detail: KanbanTaskDetail) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if detail.runs.isEmpty {
                Text(detail.hasRuns ? "No worker runs were recorded." : "Hermes did not return run history.")
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockMetadataText)
            } else {
                ForEach(detail.runs) { run in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Run \(run.id)").foregroundStyle(Color.dockSecondaryText)
                            Text(run.status.capitalized)
                            if let outcome = run.outcome, outcome != run.status {
                                Text(outcome.replacingOccurrences(of: "_", with: " "))
                                    .foregroundStyle(Color.dockSecondaryText)
                            }
                            Spacer()
                            if let elapsed = run.elapsed { Text(elapsed) }
                        }
                        .dockFont(.metadata, weight: .semibold)
                        .foregroundStyle(Color.dockAccent)
                        if let profile = run.profile {
                            Text(profile).dockFont(.compactStatus, weight: .regular, design: .monospaced)
                                .foregroundStyle(Color.dockMetadataText)
                        }
                        if let start = run.startedAt {
                            Text("Started \(start.formatted(date: .abbreviated, time: .standard))")
                                .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                        }
                        if let end = run.endedAt {
                            Text("Ended \(end.formatted(date: .abbreviated, time: .standard))")
                                .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                        }
                        if let step = run.stepKey { Text("Step: \(step)").dockFont(.metadata) }
                        if let summary = run.summary {
                            Text(summary).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                        }
                        if let error = run.error, error != run.summary {
                            DisclosureGroup("Run error") { Text(verbatim: error).textSelection(.enabled) }
                                .dockFont(.metadata)
                        }
                    }
                    .dockPadding(.vertical, 7)
                    .overlay(alignment: .bottom) { Color.dockBorderLight.frame(height: 0.5) }
                }
            }
        }
    }

    func kanbanBlockTitle(_ detail: KanbanTaskDetail, lane: KanbanLane) -> String {
        if detail.needsHumanInput { return "Waiting for your input" }
        switch lane {
        case .blocked: return "Why blocked"
        case .triage: return "Previous blocker"
        default: return "Last prerequisite hold"
        }
    }

    func kanbanBlockExplanation(_ why: KanbanTaskDetail.BlockExplanation, title: String) -> some View {
        kanbanBlockContent(why, title: title)
            .frame(maxWidth: .infinity, alignment: .leading)
            .dockPadding(12)
            .dockWell()
    }

    func kanbanBlockContent(_ why: KanbanTaskDetail.BlockExplanation, title: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            DockIconLabel(title, icon: .warning)
                .dockFont(.navigation, weight: .semibold)
                .foregroundStyle(Color.dockWarning)
                .accessibilityAddTraits(.isHeader)
            let reason = KanbanInspectorPresentation.readableEventNote(why.reason, kind: why.kind)
            KanbanInspectorText(
                text: reason ?? "Hermes did not record a reason.",
                role: .metadata, limit: 220, disclosureTitle: "Full explanation")
            if let error = why.lastError, error != why.reason {
                DisclosureGroup("Last run error") {
                    Text(verbatim: error).dockFont(.metadata).textSelection(.enabled)
                }
            }
        }
    }

    func kanbanInspectorSection<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .dockFont(.navigation, weight: .semibold)
                .foregroundStyle(Color.dockPrimaryText)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var canCreateKanbanTask: Bool {
        !kanbanTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func kanbanActionTitle(for action: KanbanTaskAction) -> String {
        switch action {
        case .complete: "Mark Done"
        case .block: "Block"
        case .unblock: "Retry task"
        case .archive: "Archive"
        case .delete: "Delete task"
        }
    }

    func kanbanActionIcon(for action: KanbanTaskAction) -> Ph {
        switch action {
        case .complete: .check
        case .block: .pause
        case .unblock: .arrowUUpLeft
        case .archive: .archive
        case .delete: .trash
        }
    }
}

// Keep an unsent reply across tab changes, scoped to this inspector instance.
private struct KanbanInspectorBody<Content: View>: View {
    @State private var draft = ""
    @ViewBuilder let content: (Binding<String>) -> Content

    var body: some View { content($draft) }
}
