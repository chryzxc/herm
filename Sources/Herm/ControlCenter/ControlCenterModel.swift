import Combine
import Foundation

@MainActor
final class ProviderQuotaFreshness: ObservableObject {
    @Published var checkedAt: [String: Date] = [:]
}

@MainActor
final class ControlCenterModel: ObservableObject {
    let providerQuotaFreshness = ProviderQuotaFreshness()
    lazy var workspacePresentationChanges = makeWorkspacePresentationChanges()
    var interruptionCoordinator: HermInterruptionCoordinator? { dockModel?.interruptionCoordinator }
    let pet = HermesPetModel()
    @Published var integrationDestination: IntegrationDestination?
    @Published var requestedRepositoryReview: QuickDestination?
    @Published var requestedAutomationDidNavigate = false
    @Published var requestedAutomationOwner: CronOwner?
    @Published var automationNavigationError: String?
    @Published var requestedAutomationJobID: String?
    // Secondary automation contexts never follow a different launch profile on refresh.
    var automationOnly = false
    @Published var routineProfileID: String?
    @Published var routineActions = Set<String>()
    @Published var routineRunRequestIDs = Set<String>()
    var routineInventoryTask: Task<[CronSummary], Error>?
    var routineInventoryToken = UUID()
    var routineInventoryConsumers = 0
    var routineInventoryProfileID: String?
    @Published var unavailableRoutineActions = Set<String>()
    @Published var routineActionErrors: [String: String] = [:]
    var triggeredRoutineIDs = Set<String>()
    var uncertainRoutineIDs = Set<String>()
    var triggeredRoutineRevisions: [String: String] = [:]
    var routineReportClient: HermesControlRPC? { rpc }
    let gatewayService = HermesGatewayLifecycleModel()
    @Published var attention: [AttentionItem] = []
    var attentionStateSubscription: AnyCancellable?
    @Published var reminders: [ReminderSummary] = []
    var lastCreatedCronJobID: String?
    @Published var cronJobs: [CronSummary] = []
    @Published var cronRuns: [CronRunSummary] = []
    @Published var cronHistoryAvailable = false
    /// Per-job history. The global `cronRuns` feed is capped, so high-frequency
    /// jobs crowd daily/weekly jobs out of it entirely.
    @Published var cronRunsByJob: [String: [CronRunSummary]] = [:]
    @Published var mcpServers: [MCPServerSummary] = []
    @Published var mcpTestResults: [String: String] = [:]
    @Published var mcpInventoryAvailable = false
    @Published var commandAllowlistEntries: [String]?
    @Published var activeSessions: [SessionSummary] = []
    @Published var latestActivities: [LatestActivityItem] = []
    @Published var currentFocus: ControlReference?
    @Published var activeAgents: [AgentSummary] = []
    @Published var delegationPaused = false
    @Published var processes: [ProcessSummary] = []
    @Published var projects: [ProjectSummary] = []
    @Published var projectIDBySessionID: [String: String] = [:]
    /// Memberships resolved from `projects.project_sessions`. The project tree
    /// may omit these IDs on later refreshes, so retain them separately from
    /// the transient tree projection.
    var resolvedProjectIDBySessionID: [String: String] = [:]
    @Published var searchResults: [ControlSearchResult] = []
    @Published var isSearching = false
    /// Invalidate dependency lookups without comparing board arrays in the inspector.
    private(set) var kanbanInventoryRevision: UInt64 = 0
    @Published var kanbanTasks: [KanbanTaskSummary] = [] {
        didSet {
            lastAggregateKanbanStdout = nil
            kanbanInventoryRevision &+= 1
        }
    }
    /// Canonical unfiltered aggregate, independent of the board page's visible filters.
    @Published var globalKanbanTasks: [KanbanTaskSummary] = [] {
        didSet {
            lastAggregateKanbanStdout = nil
            kanbanInventoryRevision &+= 1
        }
    }
    /// Raw output behind the current aggregate projection. Any task write
    /// clears it, so an identical poll can skip parsing and comparison.
    var lastAggregateKanbanStdout: String?
    @Published var globalKanbanIsCurrent = false
    /// Parent links for the Tasks plan outline, observed only by the Tasks page.
    let taskLinks = TaskLinkStore()
    lazy var taskSuggestionSources = TaskSourceModel()
    @Published var requestedKanbanTask: KanbanTaskSummary?
    @Published var sessionKanbanTasks: [KanbanTaskSummary] = []
    @Published var sessionKanbanSessionID: String?
    @Published var kanbanDetail: KanbanTaskDetail?
    @Published var kanbanDetailTaskIdentity: KanbanTaskIdentity?
    @Published var kanbanDetailError: String?
    @Published var kanbanStats: KanbanStatsSummary?
    @Published var kanbanAssignees: [String] = []
    @Published var kanbanBoards: [KanbanBoardSummary] = []
    /// True once the board inventory loaded over the Kanban dashboard API,
    /// which also accepts board creation.
    @Published var kanbanBoardsUseHTTP = false
    @Published var selectedKanbanBoardSlug: String?
    @Published var kanbanFilter = KanbanListFilter()
    @Published var journeyNodes: [HermesJourneyNode] = []
    @Published var sessionStoreStatus: HermesReadOnlyStatus?
    @Published var memoryHealthStatus: HermesReadOnlyStatus?
    @Published var sessionUsage: SessionUsageSummary?
    @Published var sessionContext: SessionContextSummary?
    /// A year of daily usage for the heatmap, independent of the range picker.
    @Published var yearActivity: [TokenUsageReport.Day]?
    var yearActivityGeneration = UUID()
    var tokenUsageGeneration = UUID()
    var tokenUsageTask: Task<Void, Never>?
    var tokenUsageDays: Int?
    var spendRefreshTask: Task<Void, Never>?
    var providerUsageTask: Task<Void, Never>?
    @Published var workCalendar: WorkCalendarIndex?
    /// Fetched sessions/commits/usage per month start; Kanban and cron runs are
    /// folded in from the live projections at build time.
    var workCalendarSources:
        [Date: (
            sessions: [SessionSummary], commits: [WorkCommit], pullRequests: [WorkPullRequest],
            usage: [TokenUsageReport.Day]
        )] = [:]
    var workCalendarMonth: Date?
    /// Paths each cached month's git read covered, so newly seen worktrees trigger one re-read.
    var workCalendarPaths: [Date: Set<String>] = [:]
    var workCalendarRepoPaths: [String] = []
    var workCalendarGeneration = UUID()
    var workCalendarTask: Task<Void, Never>?
    var workCalendarBuildGeneration = UUID()
    var workCalendarBuildTask: Task<Void, Never>?
    var workCalendarBuildNeedsSuccess = false
    var workCalendarLoadedAt: [Date: Date] = [:]
    var workCalendarRecentMonths: [Date] = []
    @Published var providerQuotas: [ProviderQuotaSnapshot] = []
    /// Hermes' provider catalog (Settings → Providers); nil until first loaded.
    /// It is the source of truth for which quota providers the Quota page offers.
    @Published var hermesProviderRows: [HermesProviderRow]?
    /// Snapshots exactly as the providers reported them. `providerQuotas` is
    /// derived from these plus the user's nicknames and display order, so a
    /// rename or reorder never needs another provider read.
    var reportedProviderQuotas: [ProviderQuotaSnapshot] = []
    /// Safe per-provider diagnostics from the last quota refresh, keyed by
    /// catalog provider id. Providers without an entry connected successfully;
    /// missing providers render disabled with their diagnostic, never invented.
    @Published var providerQuotaDiagnostics: [String: String] = [:]
    @Published var kanbanDiagnostics: [KanbanDiagnosticSummary] = []
    @Published var kanbanAttachments: [KanbanAttachmentSummary] = []
    /// Keyed task detail for inspectors that sit beside the Kanban page (the
    /// 3D office). Separate from `kanbanDetail`, so the two never clobber.
    @Published var kanbanTaskInspections: [KanbanTaskIdentity: KanbanTaskInspection] = [:]
    @Published var promptBudget: PromptBudgetSummary?
    @Published var projectFacts: ProjectFactsSummary?
    @Published var verification: VerificationSummary?
    @Published var appearanceProjection: AppearanceCLIProjection.Inventory?
    @Published var appearanceProjectionAvailable = false
    @Published var insightsSummary: HermesInsightsSummary?
    @Published var checkpoints: [HermesCheckpointSummary] = []
    @Published var restoreCheckpoints: [RestoreCheckpoint] = []
    @Published var restoreCheckpointState: RestoreCheckpointState = .idle
    @Published var checkpointDiff: String?
    @Published var isLoadingCheckpoints = false
    @Published var emergencyStopActive: Bool?
    @Published var emergencyStopMessage: String?
    @Published var developmentContext: RepositorySnapshot?
    @Published var loadingKanbanDetailTaskID: String?
    @Published var isCreatingKanbanTask = false
    @Published var projectSessions: [SessionSummary] = []
    /// Authoritative session rows keyed by project. Unlike `projects.tree`,
    /// this projection contains every session in a project, not just a count
    /// or a short preview.
    @Published var projectSessionsByProjectID: [String: [SessionSummary]] = [:]
    @Published var isRefreshingProjectNavigation = false
    var projectNavigationReads: [String: UUID] = [:]
    var projectSessionReads: [ProfileScopedID: (UUID, Task<[SessionSummary], Error>)] = [:]
    @Published var selectedProjectID: String?
    /// Profile scope used exclusively by the Projects projection and its
    /// mutations. Other Control tabs remain gateway-global by design.
    @Published var projectProfileID: String?
    @Published var projectProfileScopeUnavailable = false
    /// Keeps the Projects detail view stable while its background projection is
    /// refreshing. A selected project can briefly be absent from a partial
    /// `projects.tree` response, but that must not dismiss the user's detail.
    @Published var selectedProject: ProjectSummary?
    @Published var capabilities: [CapabilityState] = []
    var capabilitySnapshotGeneratedAt: Date = .distantPast
    @Published var diagnostics: [HermesDiagnostic] = []
    @Published var isRefreshing = false
    @Published var pendingActionIDs: Set<String> = []
    @Published var lastError: String?
    /// Failures of quota-card actions (such as removing a Hermes-pooled
    /// account), keyed by provider id and shown on that card.
    @Published var providerQuotaActionErrors: [String: String] = [:]
    /// `provider/id` of each pooled credential Hermes currently selects.
    @Published var hermesActiveCredentialKeys: Set<String> = []
    var projectionSuccessDates: [String: Date] = [:]
    @Published var projectionRefreshStates: [String: ProjectionRefreshState] = [:]
    @Published var projectionStates: [String: HermesProjectionState<Int>] = [:]

    weak var dockModel: DockModel?
    var usesMacSources: Bool {
        dockModel?.sharesMacWorkspace ?? GatewayConnectionStore.isLocalBackend
    }
    /// The visible conversation can differ from the workspace that owns the gateway and indexes.
    weak var focusedConversation: DockModel? {
        didSet { if oldValue !== focusedConversation { processOwnerChanges.send() } }
    }
    var conversationModel: DockModel? { focusedConversation ?? dockModel }
    var kanbanChatSyncAnchor: UUID?
    var kanbanChatSyncSessionID: String?
    var kanbanChatSyncedEventAt: [String: Date?] = [:]
    /// Last `kanban show` per card, keyed by its `latestEventAt`; survives anchor resets.
    var kanbanChatDetailCache: [String: (eventAt: Date?, detail: KanbanTaskDetail)] = [:]
    /// Feed session ID → its Hermes source, and every session already judged.
    var kanbanChatFeeds: [String: String] = [:]
    var kanbanChatCheckedSessionIDs: Set<String> = []
    var rpc: HermesControlRPC?
    /// Desktop-parity editor for Hermes `config.yaml`, over the same backend.
    lazy var configEditor = HermesConfigEditor(
        profile: { [weak self] in self?.dockModel?.profileScopeID }, rpc: { [weak self] in self?.rpc })
    lazy var poolRotation = HermesPoolRotationModel(
        service: { [weak self] in
            guard let self, let rpc else { return nil }
            let profile = dockModel?.profileScopeID
            if !usesMacSources {
                return HermesPoolRotationService(rpc: rpc, profile: HermesRemoteProviderService.profileName(profile))
            }
            return HermesPoolRotationService(rpc: rpc, profile: profile)
        },
        onSaved: { [weak self] in Task { await self?.configEditor.load(forceSchema: false) } }
    )
    var cli: HermesCLIAdapter?
    var refreshTask: Task<Void, Never>?
    var sidebarCapabilityTask: Task<Void, Never>?
    var taskCreationProbe: Task<Void, Never>?
    var taskCreationCapabilities: [CapabilityState] = []
    let processOwnerChanges = PassthroughSubject<Void, Never>()
    var verifiedProcessSessionID: String? {
        didSet { if oldValue != verifiedProcessSessionID { processOwnerChanges.send() } }
    }
    var latestActivityRefreshTask: Task<Void, Never>?
    var latestActivityRefreshID: UUID?
    var visibleSidebarTabs: [UUID: ControlTab] = [:]
    let dashboardActivityDemand = DockPresentationDemand()
    var isLatestActivityRequested: Bool {
        dashboardActivityDemand.hasVisibleHost || visibleSidebarTabs.values.contains(.officePreview)
    }
    var latestActivityCache: [String: LatestActivityCacheEntry] = [:]
    var eventRefreshTask: Task<Void, Never>?
    var pendingEventRefreshes: Set<EventRefresh> = []
    var invalidatedProjectSessionIDs: Set<String> = []
    var inFlightEventRefreshes: Set<EventRefresh> = []
    var refreshGeneration: UInt64 = 0
    var clientBindingGeneration: UInt64 = 0
    var taskReviewProfileGeneration = UUID()
    var searchTask: Task<Void, Never>?
    var searchGeneration = UUID()
    var aggregateKanbanRefreshGeneration = UUID()
    var visibleKanbanRefreshGeneration = UUID()
    var queuedVisibleKanbanFilter: KanbanListFilter?
    var hasKanbanReadInFlight: Bool { !kanbanRefreshInFlight.isEmpty }
    var kanbanRefreshInFlight: Set<KanbanRefreshScope> = []
    var quotaPollSchedule = QuotaPollSchedule()
    var providerQuotaReadsInFlight = 0
    var sessionKanbanRefreshGeneration = UUID()
    var sessionKanbanTask: Task<Void, Never>?
    var sessionKanbanRequest: SessionKanbanProjectionRequest?
    var sessionKanbanRefreshPending = false
    var sessionKanbanBoardSlug: String?
    /// Last successful session Activity snapshots. Session navigation swaps the
    /// published projection, but must not make already loaded work disappear
    /// while the same read-only query refreshes in the background.
    var sessionKanbanTasksByRequest: [SessionKanbanProjectionRequest: [KanbanTaskSummary]] = [:]
    var sessionTaskBoards: [SessionTaskBoardKey: SessionTaskBoardCacheEntry] = [:]
    var sessionTaskBoardInventory: (id: UUID, binding: UInt64, task: Task<[KanbanTaskSummary]?, Never>)?
    /// Observed card IDs (`board|id`) whose `kanban show` returned no usable
    /// card. Each lookup spawns a Hermes CLI process, so polling must not
    /// retry them on every refresh.
    // ponytail: cleared only on app restart; add expiry if a missed card can later appear.
    var unrecoverableKanbanTaskIDs: Set<String> = []
    var kanbanBoardsGeneration = UUID()
    var kanbanStatsGeneration = UUID()
    var kanbanAssigneesGeneration = UUID()
    var kanbanDetailGeneration = UUID()
    var kanbanTaskInspectionGenerations: [KanbanTaskIdentity: UUID] = [:]
    var kanbanTaskInspectionOrder: [KanbanTaskIdentity] = []
    var kanbanDiagnosticsGeneration = UUID()
    var kanbanAttachmentsGeneration = UUID()
    var promptBudgetGeneration = UUID()
    var projectFactsGeneration = UUID()
    var verificationGeneration = UUID()
    var appearanceProjectionGeneration = UUID()
    var checkpointsGeneration = UUID()
    let restoreCheckpointCoordinator = RestoreCheckpointCoordinator()
    var projectSessionsGeneration = UUID()
    var projectNavigationRefreshGeneration: UUID?
    var pendingProjectNavigationSessions: [String: [SessionSummary]] = [:]
    var completedProjectNavigationIDs: Set<String> = []
    var projectNavigationRefreshIDs: Set<String> = []
    var projectMembershipGeneration = UUID()
    var cronRunsGeneration = UUID()
    var mcpInventoryGeneration = UUID()
    var journeyGeneration = UUID()
    var sessionCockpitGeneration = UUID()
    var providerQuotaGeneration = UUID()
    var sessionCockpitSessionID: String?
    var sessionProcessesGeneration = UUID()
    var processSessionID: String? {
        didSet { if oldValue != processSessionID { processOwnerChanges.send() } }
    }
    var knownAttention: [String: AttentionItem] = [:]
    var eventSubscription: UUID?
    let capabilityService = HermesCapabilityService()
    let diagnosticsService = HermesDiagnosticsService()
    var remindersAdapter: AppleRemindersAdapter?
    let presentationDefaults: UserDefaults
    let providerNicknameStore = ProviderNicknameStore()
    static let providerQuotaOrderKey = "dock.quota.displayOrder"
    let presentationKey = "hermes.control.attention.presentation.v1"
    let snoozeKey = "hermes.control.attention.snooze.v1"
    /// The mutating project RPCs have no capability probe (and `rpc-projects` can be
    /// unavailable when the probe times out), so attempt them whenever Hermes is
    /// connected and surface the RPC's own error on failure.
    var projectMutationsAvailable: Bool { rpc != nil }

    #if DEBUG
    #endif

    var reloadMCPActionID: String { "mcp.reload" }
    var refreshKanbanActionID: String { "kanban.refresh" }
    var aggregateKanbanRefreshActionID: String { "kanban.refresh.aggregate" }
    var visibleKanbanRefreshActionID: String { "kanban.refresh.visible" }
    var refreshKanbanBoardsActionID: String { "kanban.boards.refresh" }
    var emergencyStopActionID: String { "dispatch.pause" }
    @Published var tokenUsage: TokenUsageReport? {
        didSet { applyProviderQuotaPresentation() }
    }

    init(
        rpc: HermesControlRPC? = nil, capabilities: [CapabilityState] = [],
        presentationDefaults: UserDefaults = .standard
    ) {
        self.rpc = rpc
        self.presentationDefaults = presentationDefaults
        self.cli = rpc.map(HermesCLIAdapter.init)
        self.capabilities = capabilities
        if !capabilities.isEmpty {
            capabilitySnapshotGeneratedAt = .now
        }
        let stored = presentationDefaults.dictionary(forKey: presentationKey) as? [String: String] ?? [:]
        let storedSnoozes = presentationDefaults.dictionary(forKey: snoozeKey) as? [String: Double] ?? [:]
        for (id, rawState) in stored {
            if let state = AttentionState(rawValue: rawState) {
                let snoozedUntil = storedSnoozes[id].map(Date.init(timeIntervalSince1970:))
                let effectiveState: AttentionState =
                    state == .snoozed && (snoozedUntil ?? .distantPast) <= .now ? .open : state
                knownAttention[id] = AttentionItem(
                    id: id,
                    reference: Self.restoredAttentionReference(for: id),
                    kind: .completed,
                    title: "Previously reviewed item",
                    detail: "This item will return if Hermes reports it again.",
                    createdAt: Date.distantPast,
                    state: effectiveState,
                    actions: [.open]
                )
            }
        }
    }

    /// Every quota service the Dock reads, by stable reader id.
    static let quotaReaders: [(id: String, read: @Sendable () async throws -> [String: Any])] = [
        ("codex-hermes", CodexQuotaService.readHermes),
        ("hermes-pool", HermesPoolQuotaService.read),
        ("opencode", OpenCodeQuotaService.read),
        ("glm", GLMQuotaService.read),
        ("deepseek", DeepSeekQuotaService.read),
        ("kimi", KimiQuotaService.read),
        ("openrouter", OpenRouterQuotaService.read),
        ("claude", ClaudeQuotaService.read),
        ("antigravity", AntigravityQuotaService.read),
    ]

    /// The reader that last reported each snapshot's provider id.
    var providerQuotaReaderIDs: [String: String] = [:]

    static let hermesPrimaryCredentialsKey = "quota.hermesPrimaryCredentials"

    static let kanbanTaskInspectionLimit = 24

}
