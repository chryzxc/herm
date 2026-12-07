import AppKit
import Combine
import Foundation
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceActivitySidebar: View {
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.dockWorkspaceScale) var workspaceScale
    static let projectsPageSize = 25
    enum AutomationHistoryScope: String, CaseIterable, Identifiable {
        case selected
        case all

        var id: Self { self }
        var title: String { self == .selected ? "Selected" : "All runs" }
    }

    struct AutomationHistoryPresentation {
        static func selectedJobID(currentID: String?, jobs: [CronSummary]) -> String? {
            guard !jobs.isEmpty else { return nil }
            if let currentID, jobs.contains(where: { $0.id == currentID }) { return currentID }
            return jobs.first?.id
        }

        static func runs(_ runs: [CronRunSummary], scope: AutomationHistoryScope, selectedJobID: String?)
            -> [CronRunSummary]
        {
            guard scope == .selected, let selectedJobID else { return runs }
            return runs.filter { $0.jobID == selectedJobID }
        }
    }

    let model: DockModel
    @ObservedObject var botMode: BotModeModel
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var control: ControlCenterModel
    @ObservedObject var workflow: DeveloperWorkflowModel
    @ObservedObject var dockThemeStore: DockThemeStore
    @Environment(\.dockHostVisible) var hostVisible
    var onClose: () -> Void = {}
    var onOpenArtifacts: () -> Void = {}
    var onRestartDock: () -> Void = {}
    /// The host can route the exact project row to its owning conversation.
    let onSessionOpened: (String) -> Void
    let onOpenProjectConversation: ((SessionSummary) -> Void)?
    /// Settings › Bots hands its chat buttons back to the host's Bots page.
    var onOpenBotChat: (BotSummary) -> Void = { _ in }
    var onOpenRecentBotSession: (BotSummary, BotChatReference) -> Void = { _, _ in }
    var onOpenOfficeTimeline: ((HermesSession) -> Void)?
    let gatewayName: String?
    let reportSources: [GatewayReportSource]
    let combinedKanban: Bool
    let combinedTasks: Bool
    let onOpenGatewayTask: (GatewayReportSource, KanbanTaskSummary) -> Void
    let onOpenGatewayTaskScope: (GatewayReportSource, TaskScope) -> Void
    let gatewayTaskInspector: ((GatewayTaskOverview.Row, KanbanTaskSummary, @escaping () -> Void) -> AnyView)?
    let inspectedGatewayTask: KanbanTaskSummary?
    let inspectedGatewayBinding: UInt64?
    @State private var reportGatewayIDs: [ControlTab: String] = [:]
    var reportGatewayID: String? {
        get { reportGatewayIDs[selectedMode] }
        nonmutating set { reportGatewayIDs[selectedMode] = newValue }
    }
    var visibleReportSources: [GatewayReportSource] {
        let sources =
            reportSources.isEmpty
            ? [GatewayReportSource(id: model.gatewaySettings.id, name: model.gatewaySettings.name, control: control)]
            : reportSources
        return GatewayReportSource.visible(sources, selection: reportGatewayID)
    }

    var showsGatewayReport: Bool {
        selectedMode == .quota || selectedMode == .search || (selectedMode == .usage && activityTab == .spend)
    }

    var pageGatewayPicker: GatewayPagePicker? {
        guard showsGatewayReport else { return gatewayPicker }
        guard reportSources.count > 1 else { return nil }
        return GatewayPagePicker(
            options: [.all] + reportSources.map(\.option),
            selection: Binding(
                get: { reportSources.first(where: { $0.id == reportGatewayID })?.id },
                set: { reportGatewayID = $0 }))
    }

    let gatewayPicker: GatewayPagePicker?
    var showsHeader = true
    var showsModePicker = true
    @State var selectedMode: ControlTab = .kanban
    @StateObject var integrationsWorkspace: IntegrationsWorkspaceState
    let integrationGateways: [IntegrationGatewaySource]
    @Binding private var integrationGatewayID: String?
    let rosterSources: [BotRosterSource]
    let activeRosterGatewayID: String?
    let onOpenRosterBot: ((BotRosterSource, BotSummary) -> Void)?
    let onOpenRosterSession: ((BotRosterSource, BotSummary, BotChatReference) -> Void)?

    struct IntegrationGatewaySource {
        let option: GatewayPagePicker.Option
        let workspace: () -> IntegrationsWorkspaceState
    }

    var selectedIntegrationsWorkspace: IntegrationsWorkspaceState {
        integrationGateways.first { $0.option.id == integrationGatewayID }?.workspace() ?? integrationsWorkspace
    }

    var integrationsGatewayPicker: GatewayPagePicker? {
        guard !integrationGateways.isEmpty else { return nil }
        return GatewayPagePicker(
            options: [.init(id: nil, name: model.gatewaySettings.name, isLocal: model.sharesMacWorkspace)]
                + integrationGateways.map(\.option),
            selection: Binding(
                get: { integrationGateways.first { $0.option.id == integrationGatewayID }?.option.id },
                set: { id in
                    let destination =
                        integrationGateways.first { $0.option.id == id }?.workspace()
                        ?? integrationsWorkspace
                    selectedIntegrationsWorkspace.requestGatewayChange(to: destination) { integrationGatewayID = id }
                }))
    }
    @ObservedObject var commandPalettePresentation: DockActionPalettePresentation
    @State var searchQuery = ""
    @State var selectedModelID = ""
    @State var selectedAgentID: String?
    @State var selectedRepositoryDiff: RepositoryDiff?
    @State var codeDocument: RepositoryFileDocument?
    @State var selectedRepositoryFile: RepositoryFileChange?
    @State var selectedProjectSessionID: String?
    @State var codeWorkspaceError: String?
    @State var isLoadingRepositoryDiff = false
    @State var isRefreshingRepository = false
    @State var showingRepositoryPicker = false
    @State var cronRemovalRequest: CronSummary?
    @State var isShowingCronRemovalConfirmation = false
    @State var cronRunRequest: CronSummary?
    @State var isShowingCronRunConfirmation = false
    @State var isShowingAutomationComposer = false
    @State var selectedCronJobID: String?
    @State var automationHistoryScope: AutomationHistoryScope = .selected
    @State var automationName = ""
    @State var automationSchedule = ""
    @State var automationPrompt = ""
    @State var isShowingAutomationConfirmation = false
    @State var isShowingMCPReloadConfirmation = false
    @State var kanbanTitle = ""
    @State var kanbanBody = ""
    @State var isShowingKanbanComposer = false
    @State var isShowingKanbanBoardCreate = false
    @State var kanbanTaskEditRequest: KanbanTaskEditSheet.Request?
    @State var kanbanAttachmentPreview: KanbanAttachmentSummary?
    @State var isShowingKanbanConfirmation = false
    @State var kanbanChangeRequest: KanbanChangeRequest?
    @State var isShowingKanbanChangeConfirmation = false
    @State var selectedKanbanTask: KanbanTaskSummary?
    @State var receiptSelectedTask: KanbanTaskIdentity?
    @State var taskScope: TaskScope = .all
    @State var taskReviewRoute: TaskReviewRoute?
    @State var isShowingTaskComposer = false
    @State var kanbanInspectorTab: KanbanInspectorTab = .overview
    @State var kanbanMutationRequest: KanbanMutationRequest?
    @State var cronEditJob: CronSummary?
    @State var cronReportRequest: CronReportRequest?
    @State var expandedCronReportIDs: Set<String> = []
    @State var isShowingAllSkills = false
    @State var expandedSettingsCapabilityCategories: Set<CapabilityCategory> = [.core]
    @ObservedObject var appUpdater = HermAppUpdater.shared
    @State var isInsightsExpanded = false
    @State var isCapabilitiesExpanded = true
    @State var isSetupExpanded = true
    @State var isSessionCockpitExpanded = false
    @State var isSessionActionsExpanded = false
    @State var isDiagnosticsExpanded = false
    @State var isLearningExpanded = false
    @State var isRuntimeConfigurationExpanded = true
    @State var kanbanStatusFilter = "All"
    @State var isShowingKanbanStatusFilter = false
    @State var kanbanAssigneeFilter = "All"
    @State var isShowingKanbanAssigneeFilter = false
    @State var kanbanMineOnly = false
    @State var kanbanCurrentSessionOnly = false
    @State var kanbanSort = "updated"
    @State var kanbanDiagnosticSeverity = "ALL"
    @State var isKanbanHealthExpanded = false
    @State var sessionSteerText = ""
    @State var sessionSteerFeedback: String?
    @State var backgroundTaskPrompt = ""
    @State var isStartingBackgroundTask = false
    @State var sessionRenameText = ""
    @State var sessionRedirectText = ""
    @State var sessionBranchName = ""
    @State var sessionCompressTopic = ""
    @State var isShowingUndoConfirmation = false
    @State var isShowingBranchConfirmation = false
    @State var isShowingCompressConfirmation = false
    @State var isShowingDelegationConfirmation = false
    @State var handoffFocus = ""
    @State var isShowingHandoffConfirmation = false
    @State var pendingProcess: ProcessStopConfirmation?
    @State var pendingAgentID: String?
    @State var isShowingDockRestartConfirmation = false
    /// Read on appear: `status` is a blocking XPC call, and a `@State` default re-runs on every init.
    @State var opensAtLogin = false
    @State var isShowingEmergencyStopConfirmation = false
    // Persisted so a skin change, which can rebuild this view, keeps the open Settings tab.
    @AppStorage("herm.settings.category") var selectedSettingsCategory: SettingsCategory = .general
    @State var isShowingEmergencyResumeConfirmation = false
    @State var checkpointForRestore: RestoreCheckpoint?
    @State var pendingProjectMutation: ProjectMutation?
    @State var isShowingProjectMutationConfirmation = false
    @State var pendingProjectFolder: URL?
    @State var isShowingProjectCreationConfirmation = false
    @State var projectsDisplayLimit = WorkspaceActivitySidebar.projectsPageSize
    @StateObject var commandCenterPreferences = CommandCenterPreferencesStore()
    @StateObject var taskSources: TaskSourceModel
    struct SourcePlanKey: Hashable {
        let binding: UInt64
        let profile: String?
        let itemID: String
        let githubItemID: Int?
    }

    struct SourcePlanIntent {
        let item: TaskSourceItem
        let projectID: String?
        let assignee: String?

        func unavailableReason(projects: Set<String>, bots: Set<String>) -> String? {
            if let projectID, !projects.contains(projectID) { return "The original project is unavailable." }
            if let assignee, !bots.contains(assignee) { return "The original Bot is unavailable." }
            return nil
        }
    }

    @State var pendingSourcePlans: [SourcePlanKey: SourcePlanIntent] = [:]
    @AppStorage var disabledTaskSourcesRaw: String
    @AppStorage var hiddenTaskSuggestionsRaw: String
    @AppStorage var seenTaskSuggestionsRaw: String
    @State var isShowingTaskSources = false
    @State var taskProviderTokenRequest: TaskProviderTokenSheet.Request?

    @AppStorage(DockPanel.hideFromScreenSharingKey) var hidesFromScreenSharing = false
    @AppStorage(OnDeviceAssist.explainApprovalsKey) var explainsApprovalsOnDevice = false
    @AppStorage(OnDeviceAssist.summarizeRepliesKey) var summarizesRepliesOnDevice = false
    @AppStorage(OnDeviceAssist.nameSessionsKey) var namesSessionsOnDevice = true
    @AppStorage(SessionSpotlightIndex.enabledKey) var showsSessionsInSpotlight = false
    @AppStorage(ApprovalAuthGate.key) var requiresAuthForBroadApprovals = false
    @AppStorage(HermDelegate.keepAwakeKey) var keepsAwakeWhileWorking = false
    @AppStorage("dock.activity.tab") var activityTab = ActivityTab.work
    @AppStorage(DoubleTapShortcut.workspaceKey) var workspaceShortcut = DoubleTapShortcut.command
    @AppStorage(DoubleTapShortcut.notchKey) var notchShortcut = DoubleTapShortcut.option
    @AppStorage(DesktopCaptureShortcut.key) var windowCaptureChord = QuickCaptureChord.off
    @AppStorage(QuickCaptureChord.key) var captureChord = QuickCaptureChord.optionSpace
    @AppStorage(VoiceWakeShortcut.key) var voiceChord = VoiceWakeShortcut.defaultChord
    @AppStorage("hermes.notch.side") var notchSide: EdgeDockSide = .right
    @ObservedObject var agentUpdateService: HermesUpdateService

    init(
        model: DockModel,
        commandPalettePresentation: DockActionPalettePresentation = DockActionPalettePresentation(),
        botMode: BotModeModel,
        store: WorkspaceStore,
        control: ControlCenterModel,
        workflow: DeveloperWorkflowModel,
        dockThemeStore: DockThemeStore = .shared,
        onClose: @escaping () -> Void = {},
        onRestartDock: @escaping () -> Void = {},
        onOpenArtifacts: @escaping () -> Void = {},
        onOpenProjectConversation: ((SessionSummary) -> Void)? = nil,
        onSessionOpened: @escaping (String) -> Void = { _ in },
        onOpenBotChat: @escaping (BotSummary) -> Void = { _ in },
        onOpenRecentBotSession: @escaping (BotSummary, BotChatReference) -> Void = { _, _ in },
        onOpenOfficeTimeline: ((HermesSession) -> Void)? = nil,
        showsHeader: Bool = true,
        showsModePicker: Bool = true,
        initialMode: ControlTab = .kanban,
        initialTaskScope: TaskScope = .all,
        needsYouVisit: UUID? = nil,
        agentUpdateService: HermesUpdateService,
        integrationsWorkspace: IntegrationsWorkspaceState? = nil,
        integrationGateways: [IntegrationGatewaySource] = [],
        integrationGatewayID: Binding<String?> = .constant(nil),
        rosterSources: [BotRosterSource] = [],
        activeRosterGatewayID: String? = nil,
        onOpenRosterBot: ((BotRosterSource, BotSummary) -> Void)? = nil,
        onOpenRosterSession: ((BotRosterSource, BotSummary, BotChatReference) -> Void)? = nil,
        gatewayName: String? = nil,
        gatewayPicker: GatewayPagePicker? = nil,
        reportSources: [GatewayReportSource] = [],
        combinedKanban: Bool = false,
        combinedTasks: Bool = false,
        onOpenGatewayTask: @escaping (GatewayReportSource, KanbanTaskSummary) -> Void = { _, _ in },
        onOpenGatewayTaskScope: @escaping (GatewayReportSource, TaskScope) -> Void = { _, _ in },
        gatewayTaskInspector: ((GatewayTaskOverview.Row, KanbanTaskSummary, @escaping () -> Void) -> AnyView)? = nil,
        inspectedGatewayTask: KanbanTaskSummary? = nil,
        inspectedGatewayBinding: UInt64? = nil
    ) {
        let gateway = model.gatewaySettings
        _taskSources = StateObject(wrappedValue: control.taskSuggestionSources)
        _disabledTaskSourcesRaw = AppStorage(wrappedValue: "", TaskSourcePreferences.storageKey(for: gateway))
        _hiddenTaskSuggestionsRaw = AppStorage(wrappedValue: "", TaskSuggestionMemory.hiddenKey(for: gateway))
        _seenTaskSuggestionsRaw = AppStorage(wrappedValue: "", TaskSuggestionMemory.seenKey(for: gateway))
        _integrationsWorkspace = StateObject(
            wrappedValue: integrationsWorkspace
                ?? IntegrationsWorkspaceState(client: model.controlRPCClient, store: store))
        self.model = model
        self.commandPalettePresentation = commandPalettePresentation
        self.botMode = botMode
        self.store = store
        self.control = control
        self.workflow = workflow
        self.dockThemeStore = dockThemeStore
        self.onClose = onClose
        self.onRestartDock = onRestartDock
        self.onOpenArtifacts = onOpenArtifacts
        self.onSessionOpened = onSessionOpened
        self.onOpenProjectConversation = onOpenProjectConversation
        self.onOpenBotChat = onOpenBotChat
        self.onOpenRecentBotSession = onOpenRecentBotSession
        self.onOpenOfficeTimeline = onOpenOfficeTimeline
        self.integrationGateways = integrationGateways
        _integrationGatewayID = integrationGatewayID
        self.rosterSources = rosterSources
        self.activeRosterGatewayID = activeRosterGatewayID
        self.onOpenRosterBot = onOpenRosterBot
        self.onOpenRosterSession = onOpenRosterSession
        self.gatewayName = gatewayName
        self.gatewayPicker = gatewayPicker
        self.reportSources = reportSources
        self.combinedKanban = combinedKanban
        self.combinedTasks = combinedTasks
        self.onOpenGatewayTask = onOpenGatewayTask
        self.onOpenGatewayTaskScope = onOpenGatewayTaskScope
        self.gatewayTaskInspector = gatewayTaskInspector
        self.inspectedGatewayTask = inspectedGatewayTask
        self.inspectedGatewayBinding = inspectedGatewayBinding
        self.showsHeader = showsHeader
        self.showsModePicker = showsModePicker
        self.agentUpdateService = agentUpdateService
        self.initialMode = initialMode
        self.needsYouVisit = needsYouVisit
        _selectedMode = State(initialValue: initialMode)
        _taskScope = State(initialValue: initialTaskScope.isToPlan && !control.usesMacSources ? .all : initialTaskScope)
    }

    /// The host's sidenav tab. Followed in place rather than by rebuilding the
    /// sidebar, which reset its state and re-ran its refresh task per switch.
    let initialMode: ControlTab
    let needsYouVisit: UUID?

    enum ProjectMutation: String, Identifiable {
        case activate, archive, delete
        var id: Self { self }
    }

    @AppStorage("herm.settingsRailCollapsed") var isSettingsRailCollapsed = false
    /// Set in the window: page toolbars move up into the title row like a native toolbar.
    @Environment(\.dockTitleRow) var titleRow

    @StateObject private var confirmedAction = DockAsyncAction()
    @State private var activityRevision = 0
    @State var sidebarVisibilityID = UUID()

    @ViewBuilder var body: some View {
        let _ = activityRevision
        if let task = inspectedGatewayTask,
            inspectedGatewayBinding == control.clientBindingGeneration,
            let current = control.globalKanbanTasks.first(where: {
                $0.taskIdentity == (selectedKanbanTask ?? task).taskIdentity
            })
        {
            workspaceDialogs(
                sessionDialogs(
                    schedulerAndBoardDialogs(
                        kanbanDetailPanel(
                            current,
                            presentation: KanbanBoardPresentation.makeSnapshot(
                                tasks: [], bots: botMode.bots, visibleBots: botMode.visibleBots)
                        )
                        .task(id: task.taskIdentity) {
                            control.refreshTaskCreationCapabilities()
                            selectKanbanTask(current)
                        }
                    )))
        } else if inspectedGatewayTask != nil {
            VStack(spacing: 12) {
                DockEmptyState(
                    title: "Task unavailable", detail: "Refresh Tasks and reopen the task.", icon: .listChecks)
                Button("Close", action: onClose).buttonStyle(.dockSecondary)
            }
            .dockPadding(16)
        } else {
            workspaceDialogs(sessionDialogs(schedulerAndBoardDialogs(sidebarPresentation)))
        }
    }

    private var sidebarPresentation: some View {
        observedSidebar
            .onChange(of: integrationGateways.map(\.option.id)) { _, ids in
                if let integrationGatewayID, !ids.contains(integrationGatewayID) { self.integrationGatewayID = nil }
            }
            .onChange(of: needsYouVisit, initial: true) { _, visit in
                guard visit != nil else { return }
                taskScope = .inbox
                selectedKanbanTask = nil
                taskReviewRoute = nil
            }
            .onChange(of: selectedMode) { _, _ in
                taskReviewRoute = nil
                clearKanbanRequests()
            }
            .onChange(of: control.clientBindingGeneration) { _, _ in clearKanbanRequests() }
            .onChange(of: combinedKanban) { _, _ in clearKanbanRequests() }
            .onChange(of: control.projectProfileID) { _, _ in clearKanbanRequests() }
            .onChange(of: control.selectedKanbanBoardSlug) { _, _ in clearKanbanRequests() }
            .onChange(of: taskSourceScope, initial: true) { _, scope in
                guard scope != nil else {
                    if !combinedTasks && taskScope.isToPlan { taskScope = .all }
                    isShowingTaskSources = false
                    return
                }
                taskSources.updateScope(scope)
                if selectedMode == .tasks && hostVisible { refreshTaskSources() }
            }
            .onReceive(pageModelChanges) { _ in
                guard hostVisible else { return }
                activityRevision &+= 1
            }
            .overlay(alignment: .bottomTrailing) {
                if confirmedAction.isPending {
                    HStack(spacing: 6) {
                        DockLoadingIndicator().controlSize(.small)
                        Text("Applying change…").dockFont(.body)
                    }
                    .dockPadding(10)
                    .dockFloatingSurface(
                        RoundedRectangle(cornerRadius: DockLayout.controlRadius), tint: .dockSurface2,
                        stroke: .dockBorderLight
                    )
                    .dockPadding(12)
                    .accessibilityElement(children: .combine)
                    .allowsHitTesting(false)
                }
            }
            .onAppear { commandPalettePresentation.installActionHandler(run) }
            .onDisappear { commandPalettePresentation.actionHandler = nil }
            .dockSheet(item: $kanbanMutationRequest) { request in
                KanbanMutationEditor(
                    request: request, assignees: control.kanbanAssignees,
                    isPending: control.isActionPending(control.kanbanActionID(request.kind, task: request.task))
                ) { updated in
                    guard let scope = request.scope, scope == kanbanConfirmationScope else { return }
                    control.mutateKanban(updated, scoped: scope.surface == .tasks)
                }
            }
            .dockSheet(isPresented: $isShowingKanbanBoardCreate) {
                KanbanBoardCreateSheet(control: control)
            }
            .dockSheet(item: $kanbanTaskEditRequest) { request in
                KanbanTaskEditSheet(request: request, control: control)
            }
            .dockSheet(item: $kanbanAttachmentPreview) { attachment in
                KanbanAttachmentPreview(attachment: attachment, model: model)
            }
            .dockSheet(item: $cronEditJob) { job in
                CronEditEditor(job: job, control: control)
            }
            .dockSheet(item: $cronReportRequest) { request in
                CronReportDetailSheet(request: request, control: control)
            }
            .dockSheet(isPresented: $isShowingAutomationComposer) {
                automationComposer
            }
    }

    private func clearKanbanRequests() {
        kanbanTaskEditRequest = nil
        kanbanMutationRequest = nil
        kanbanChangeRequest = nil
        isShowingKanbanChangeConfirmation = false
    }

    var kanbanConfirmationScope: KanbanConfirmationScope {
        KanbanConfirmationScope(
            model: ObjectIdentifier(control), binding: control.clientBindingGeneration,
            profile: control.projectProfileID, surface: selectedMode, board: control.selectedKanbanBoardSlug,
            combined: combinedKanban)
    }

    private func schedulerAndBoardDialogs(_ content: some View) -> some View {
        content
            .confirmationDialog("Remove Scheduled Job?", isPresented: $isShowingCronRemovalConfirmation) {
                if let job = cronRemovalRequest {
                    Button("Remove Job", role: .destructive) { control.removeCron(job) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if let job = cronRemovalRequest {
                    Text("Hermes will remove ‘\(job.name)’ from the scheduler.")
                }
            }
            .confirmationDialog("Run Scheduled Job Now?", isPresented: $isShowingCronRunConfirmation) {
                if let job = cronRunRequest {
                    Button("Run Job Now") { control.runCronNow(job) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if let job = cronRunRequest {
                    Text("Hermes will start ‘\(job.name)’ immediately, in addition to its normal schedule.")
                }
            }
            .confirmationDialog("Create Scheduled Job?", isPresented: $isShowingAutomationConfirmation) {
                Button("Create Job") {
                    confirmedAction.perform {
                        if await control.createCron(
                            name: automationName, schedule: automationSchedule, prompt: automationPrompt)
                        {
                            automationName = ""
                            automationSchedule = ""
                            automationPrompt = ""
                            isShowingAutomationComposer = false
                            control.refresh()
                            control.refreshCronRuns()
                            reconcileSelectedCronJob()
                        }
                    }
                }.disabled(confirmedAction.isPending)
                    .disabled(control.isActionPending("cron.create"))
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Hermes will create ‘\(automationName)’ on schedule ‘\(automationSchedule)’.")
            }
            .confirmationDialog("Reload MCP Tools?", isPresented: $isShowingMCPReloadConfirmation) {
                Button("Reload MCP Tools") { control.reloadMCP() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    "Hermes will invalidate the active session's cached MCP tool snapshot and reload configured servers."
                )
            }
            .confirmationDialog("Create Kanban Task?", isPresented: $isShowingKanbanConfirmation) {
                Button("Create Kanban Task") {
                    confirmedAction.perform {
                        if await control.createKanbanTask(title: kanbanTitle, body: kanbanBody) {
                            kanbanTitle = ""
                            kanbanBody = ""
                            isShowingKanbanComposer = false
                        }
                    }
                }.disabled(confirmedAction.isPending)
                    .disabled(control.isCreatingKanbanTask)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Hermes will create this task in the authoritative Kanban board through its CLI.")
            }
            .confirmationDialog(
                kanbanChangeRequest?.action == .delete ? "Delete this Kanban task?" : "Change Kanban Task?",
                isPresented: $isShowingKanbanChangeConfirmation
            ) {
                if let request = kanbanChangeRequest {
                    Button(kanbanActionTitle(for: request.action), role: request.action == .delete ? .destructive : nil)
                    {
                        guard let scope = request.scope, scope == kanbanConfirmationScope else { return }
                        control.updateKanbanTask(request.task, action: request.action, scoped: scope.surface == .tasks)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if let request = kanbanChangeRequest {
                    if request.action == .delete {
                        Text(KanbanTaskAction.deleteWarning(for: request.task.title))
                    } else {
                        Text(
                            verbatim:
                                "Hermes will \(request.action.rawValue) ‘\(request.task.title)’ on the authoritative Kanban board."
                        )
                    }
                }
            }
    }

    private func sessionDialogs(_ content: some View) -> some View {
        content
            .confirmationDialog("Undo Last Turn?", isPresented: $isShowingUndoConfirmation) {
                Button("Undo Last Turn", role: .destructive) {
                    confirmedAction.perform { _ = await control.undoActiveSession() }
                }.disabled(confirmedAction.isPending)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    "Hermes will remove the latest real user turn and its following output. This cannot be recovered through Herm."
                )
            }
            .confirmationDialog("Create Session Branch?", isPresented: $isShowingBranchConfirmation) {
                Button("Create Branch") {
                    confirmedAction.perform { _ = await control.branchActiveSession(name: sessionBranchName) }
                }.disabled(confirmedAction.isPending)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Hermes will create a new session branch from the current conversation.")
            }
            .confirmationDialog("Compress Session Context?", isPresented: $isShowingCompressConfirmation) {
                Button("Compress Context") {
                    confirmedAction.perform {
                        _ = await control.compressActiveSession(focusTopic: sessionCompressTopic)
                    }
                }.disabled(confirmedAction.isPending)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Hermes will summarize the current session context. The session remains authoritative.")
            }
            .confirmationDialog("Create Herm Handoff?", isPresented: $isShowingHandoffConfirmation) {
                Button("Create Handoff") {
                    let prompt = workflow.handoffPrompt(
                        focus: handoffFocus, verification: control.verification, review: workflow.review)
                    confirmedAction.perform {
                        if await control.startBackgroundTask(prompt, kind: .handoff) {
                            handoffFocus = ""
                        }
                    }
                }.disabled(confirmedAction.isPending)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    "Hermes will prepare a no-edit Markdown handoff in the current session. The result stays in the current Herm runtime until you copy or explicitly send it elsewhere."
                )
            }
            .confirmationDialog("Change Global Delegation?", isPresented: $isShowingDelegationConfirmation) {
                Button(control.delegationPaused ? "Resume Delegation" : "Pause Delegation") {
                    confirmedAction.perform { _ = await control.pauseDelegation(!control.delegationPaused) }
                }.disabled(confirmedAction.isPending)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This changes delegation for Hermes globally, not only for the current session.")
            }
            .confirmationDialog("Pause New Hermes Work?", isPresented: $isShowingEmergencyStopConfirmation) {
                Button("Pause New Work", role: .destructive) {
                    control.engageEmergencyStop(reason: "Paused from Herm")
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Hermes will stop new cron, Kanban, and gateway turns. In-flight work will continue.")
            }
            .confirmationDialog("Resume New Hermes Work?", isPresented: $isShowingEmergencyResumeConfirmation) {
                Button("Resume New Work") {
                    control.releaseEmergencyStop()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Hermes will resume accepting new cron, Kanban, and gateway turns globally.")
            }
            .confirmationDialog(
                "Restore Session Checkpoint?",
                isPresented: Binding(
                    get: { checkpointForRestore != nil },
                    set: {
                        if !$0 {
                            control.cancelRestoreCheckpoint()
                            checkpointForRestore = nil
                        }
                    })
            ) {
                if let checkpoint = checkpointForRestore {
                    Button("Restore Checkpoint", role: .destructive) {
                        confirmedAction.perform {
                            _ = await control.restoreCheckpoint(checkpoint)
                            checkpointForRestore = nil
                        }
                    }.disabled(confirmedAction.isPending)
                }
                Button("Cancel", role: .cancel) {
                    control.cancelRestoreCheckpoint()
                    checkpointForRestore = nil
                }
            } message: {
                if let checkpoint = checkpointForRestore {
                    Text(
                        "Hermes will restore this session to checkpoint \(checkpoint.hash). Changes after that checkpoint cannot be recovered through Herm."
                    )
                }
            }
    }

    private func workspaceDialogs(_ content: some View) -> some View {
        content
            .confirmationDialog("Change Project?", isPresented: $isShowingProjectMutationConfirmation) {
                if let mutation = pendingProjectMutation, let project = control.selectedProject {
                    switch mutation {
                    case .activate:
                        Button("Set Active Project") {
                            confirmedAction.perform { _ = await control.setActiveProject(project) }
                        }.disabled(confirmedAction.isPending)
                    case .archive:
                        Button("Archive Project", role: .destructive) {
                            confirmedAction.perform { _ = await control.archiveProject(project) }
                        }.disabled(confirmedAction.isPending)
                    case .delete:
                        Button("Delete Project", role: .destructive) {
                            confirmedAction.perform { _ = await control.deleteProject(project) }
                        }.disabled(confirmedAction.isPending)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if let mutation = pendingProjectMutation, let project = control.selectedProject {
                    Text(projectMutationMessage(mutation, project: project))
                }
            }
            .confirmationDialog("Create Project?", isPresented: $isShowingProjectCreationConfirmation) {
                if let folder = pendingProjectFolder {
                    Button("Create Project") {
                        let name = folder.lastPathComponent
                        confirmedAction.perform { _ = await control.createProject(name: name, folder: folder.path) }
                    }.disabled(confirmedAction.isPending)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if let folder = pendingProjectFolder {
                    Text("Hermes will create a project named \(folder.lastPathComponent) for this folder.")
                }
            }
            .confirmationDialog(
                "Stop Hermes Process?",
                isPresented: Binding<Bool>(get: { pendingProcess != nil }, set: { if !$0 { pendingProcess = nil } })
            ) {
                if let confirmation = pendingProcess {
                    Button("Stop \(confirmation.process.name)", role: .destructive) {
                        confirmedAction.perform {
                            _ = await control.killProcess(confirmation)
                            pendingProcess = nil
                        }
                    }.disabled(confirmedAction.isPending)
                }
                Button("Cancel", role: .cancel) { pendingProcess = nil }
            } message: {
                Text("Hermes will terminate only the selected process in the active session.")
            }
            .confirmationDialog(
                "Interrupt Hermes Agent?",
                isPresented: Binding<Bool>(get: { pendingAgentID != nil }, set: { if !$0 { pendingAgentID = nil } })
            ) {
                if let agentID = pendingAgentID {
                    Button("Interrupt Agent", role: .destructive) {
                        confirmedAction.perform {
                            _ = await control.interruptSubagent(agentID)
                            pendingAgentID = nil
                        }
                    }.disabled(confirmedAction.isPending)
                }
                Button("Cancel", role: .cancel) { pendingAgentID = nil }
            } message: {
                Text(
                    "Hermes will interrupt the selected native subagent. Synthesized placeholders are not interruptible."
                )
            }
    }

    private var pageModelChanges: AnyPublisher<Void, Never> {
        var sources = [
            DockModel.change(model.$sessionID), DockModel.change(model.$sessionStorageID),
            DockModel.change(model.$profileScopeID), DockModel.change(model.$status),
            DockModel.change(model.$approvalText),
        ]
        switch selectedMode {
        case .core:
            sources += [
                DockModel.change(model.$runtimeConfiguration), DockModel.change(model.$isLoadingRuntimeConfiguration),
                DockModel.change(model.$runtimeConfigurationError), DockModel.change(model.$defaultReasoningVariant),
                DockModel.change(model.$runtimeModelOptions), DockModel.change(model.$completionNotificationsEnabled),
            ]
            if selectedSettingsCategory == .session {
                sources.append(DockModel.change(model.activityPresentation.$revision))
            }
        case .changes:
            sources.append(DockModel.change(model.activityPresentation.$revision))
        case .projects:
            sources += [DockModel.change(model.$isRestoringSession), DockModel.change(model.$isCreatingSession)]
        case .kanban:
            sources.append(DockModel.change(model.$observedKanbanTaskRevision))
        case .officePreview:
            sources += [
                DockModel.change(model.$observedKanbanTaskRevision), DockModel.change(model.$sessionProfileID),
                DockModel.change(model.$activeBotProfileID),
                DockModel.change(model.$botActivityRevision),
                model.selectedSessionPresentationChanges(id: model.sessionID, profileID: model.sessionProfileID),
                model.liveBotWorkUpdates,
            ]
        case .quota:
            sources.append(DockModel.change(model.$runtimeConfiguration))
        default:
            break
        }
        return Publishers.MergeMany(sources)
            .debounce(for: .milliseconds(1), scheduler: DispatchQueue.main).eraseToAnyPublisher()
    }

}
