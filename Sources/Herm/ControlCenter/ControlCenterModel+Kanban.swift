import Combine
import Foundation

extension ControlCenterModel {
    func refreshKanban(filter: KanbanListFilter? = nil) {
        refreshKanban(filter: filter, scope: .visible, trigger: .user)
    }

    func refreshKanban(
        filter: KanbanListFilter?,
        scope: KanbanRefreshScope,
        trigger: KanbanRefreshTrigger
    ) {
        // A capability probe is advisory and can still be in flight when the
        // Kanban tab first appears. The list request itself is authoritative;
        // do not make the initial load (or an explicit retry) silently fail
        // just because that separate probe has not completed yet.
        guard let cli else {
            if !scope.isAggregate || selectedKanbanBoardSlug == nil { recordProjectionUnavailable("kanban.board") }
            if scope.isAggregate { recordProjectionUnavailable("kanban.global") }
            if scope.isAggregate { globalKanbanIsCurrent = false }
            return
        }
        let actionID = scope.isAggregate ? aggregateKanbanRefreshActionID : visibleKanbanRefreshActionID
        switch trigger {
        case .user:
            guard beginAction(actionID) else {
                if !scope.isAggregate {
                    queuedVisibleKanbanFilter = filter ?? kanbanFilter
                    visibleKanbanRefreshGeneration = UUID()
                }
                return
            }
        case .background:
            // A poll must not replace the generation for an explicit refresh.
            // User refreshes are allowed to supersede a poll, but not vice versa.
            guard !pendingActionIDs.contains(actionID) else { return }
            guard kanbanRefreshInFlight.insert(scope).inserted else { return }
        }
        let shouldPublishRefreshState =
            (!scope.isAggregate || selectedKanbanBoardSlug == nil)
            && (trigger == .user || projectionRefreshStates["kanban.board"] == nil)
        if shouldPublishRefreshState {
            beginProjectionRefresh("kanban.board")
        }
        // The notch polls the aggregate every 5s even with the workspace
        // closed. A healthy, unchanged poll must publish nothing, or every
        // view observing this model re-renders mid-scroll.
        let globalState = projectionRefreshStates["kanban.global"]
        let quietAggregate =
            scope.isAggregate && trigger == .background && globalKanbanIsCurrent
            && globalState?.lastSuccess != nil && globalState?.error == nil && globalState?.isStale == false
        if scope.isAggregate, !quietAggregate {
            globalKanbanIsCurrent = false
            beginProjectionRefresh("kanban.global")
        }
        let requestedBoardSlug = scope.isAggregate ? nil : selectedKanbanBoardSlug
        // Global aggregation deliberately omits --board; session activity has
        // its own board-aware projection and never uses this request.
        // loading. Clearing here turns a transient refresh race into the
        // false "This board is clear" state seen in the UI; the published
        // replacement below remains generation-checked.
        if let filter, !scope.isAggregate, kanbanFilter != filter {
            kanbanFilter = filter
        }
        let activeFilter = scope.isAggregate ? (filter ?? KanbanListFilter()) : kanbanFilter
        let generation = UUID()
        if scope.isAggregate {
            aggregateKanbanRefreshGeneration = generation
        } else {
            visibleKanbanRefreshGeneration = generation
        }
        let bindingGeneration = clientBindingGeneration
        Task {
            defer {
                if bindingGeneration == clientBindingGeneration {
                    switch trigger {
                    case .user:
                        finishAction(actionID)
                        if !scope.isAggregate, let filter = queuedVisibleKanbanFilter {
                            queuedVisibleKanbanFilter = nil
                            refreshVisibleKanban(filter: filter)
                        }
                    case .background: kanbanRefreshInFlight.remove(scope)
                    }
                }
            }
            do {
                // `hermes kanban list --json` is the canonical complete board
                // projection. Query it once: splitting an unfiltered board
                // into assumed status lanes delays publication until every
                // request completes and drops any future Hermes status value.
                let result =
                    scope.isAggregate
                    ? try await cli.kanbanListAggregate(filter: activeFilter, background: trigger == .background)
                    : try await cli.kanbanList(
                        boardSlug: requestedBoardSlug, filter: activeFilter, background: trigger == .background)
                // The notch's 5s poll usually returns identical bytes; skip
                // re-parsing and comparing every card when nothing changed.
                if quietAggregate, !shouldPublishRefreshState, result.succeeded,
                    result.stdout == lastAggregateKanbanStdout,
                    isCurrentKanbanRefresh(generation, scope: scope, boardSlug: requestedBoardSlug)
                {
                    return
                }
                let parsed =
                    result.succeeded
                    ? await Self.parseKanbanTasksOffMain(result.stdout, boardSlug: requestedBoardSlug)
                    : nil
                guard result.succeeded else {
                    guard isCurrentKanbanRefresh(generation, scope: scope, boardSlug: requestedBoardSlug) else {
                        return
                    }
                    let message =
                        Self.safeUserDiagnostic(result.stderr).isEmpty
                        ? "Hermes Kanban is unavailable." : Self.safeUserDiagnostic(result.stderr)
                    if !scope.isAggregate || selectedKanbanBoardSlug == nil {
                        recordProjectionFailure("kanban.board", error: message)
                    }
                    if scope.isAggregate { recordProjectionFailure("kanban.global", error: message) }
                    lastError = message
                    return
                }
                guard isCurrentKanbanRefresh(generation, scope: scope, boardSlug: requestedBoardSlug) else { return }
                guard let parsedTasks = parsed else {
                    let message = "Hermes returned malformed Kanban data."
                    if !scope.isAggregate || selectedKanbanBoardSlug == nil {
                        recordProjectionFailure("kanban.board", error: message)
                    }
                    if scope.isAggregate { recordProjectionFailure("kanban.global", error: message) }
                    lastError = message
                    return
                }
                var refreshedTasks = parsedTasks
                // A successful `kanban show <id>` in the current session is
                // exact evidence that the card exists even when a stale or
                // filtered list response omitted it. Recover that card by ID;
                // never synthesize cards from titles or assignees.
                if !scope.isAggregate {
                    let knownIDs = Set(refreshedTasks.map(\.id))
                    let observedIDs = conversationModel?.observedKanbanTaskIDs ?? []
                    for taskID in observedIDs where !knownIDs.contains(taskID) {
                        let missKey = "\(requestedBoardSlug ?? "")|\(taskID)"
                        guard !unrecoverableKanbanTaskIDs.contains(missKey),
                            let shown = try? await cli.kanbanShow(boardSlug: requestedBoardSlug, taskID: taskID)
                        else { continue }
                        guard shown.succeeded,
                            let task = Self.parseKanbanTaskSummary(shown.stdout, boardSlug: requestedBoardSlug)
                        else {
                            unrecoverableKanbanTaskIDs.insert(missKey)
                            continue
                        }
                        refreshedTasks.append(task)
                    }
                }
                // Automatic polling commonly returns the same board. Avoid
                // publishing an unchanged array: the Kanban surface observes
                // this model, so an unnecessary publish forces SwiftUI to
                // re-diff every visible lane while the user is scrolling.
                // Comparing ~1000 cards took the main thread ~50ms per poll.
                let (published, visible) = (globalKanbanTasks, kanbanTasks)
                let (globalDiffers, visibleDiffers) = await Task.detached(priority: .utility) { [refreshedTasks] in
                    (published != refreshedTasks, visible != refreshedTasks)
                }.value
                guard isCurrentKanbanRefresh(generation, scope: scope, boardSlug: requestedBoardSlug) else { return }
                // An edit landing during the compare fails the identity check
                // below (Array == short-circuits on shared storage) and republishes.
                var taskDataChanged = false
                if scope.isAggregate {
                    if globalDiffers || globalKanbanTasks != published {
                        globalKanbanTasks = refreshedTasks
                        taskDataChanged = true
                    }
                    if !globalKanbanIsCurrent { globalKanbanIsCurrent = true }
                    // Before board inventory has selected a board, the
                    // aggregate is the only valid visible projection.
                    if selectedKanbanBoardSlug == nil, visibleDiffers || kanbanTasks != visible {
                        kanbanTasks = refreshedTasks
                        taskDataChanged = true
                    }
                } else if visibleDiffers || kanbanTasks != visible {
                    kanbanTasks = refreshedTasks
                    taskDataChanged = true
                }
                if scope.isAggregate { lastAggregateKanbanStdout = result.stdout }
                if !scope.isAggregate || selectedKanbanBoardSlug == nil {
                    let boardState = projectionRefreshStates["kanban.board"]
                    if taskDataChanged || boardState?.lastSuccess == nil || boardState?.isStale == true
                        || boardState?.isRefreshing == true
                    {
                        recordProjectionSuccess("kanban.board")
                    }
                }
                if scope.isAggregate, !quietAggregate || taskDataChanged { recordProjectionSuccess("kanban.global") }
                if trigger == .user {
                    refreshKanbanSupportingProjections()
                }
            } catch {
                guard isCurrentKanbanRefresh(generation, scope: scope, boardSlug: requestedBoardSlug) else { return }
                let message = HermesDiagnosticsService.safeSummary(Self.safeUserDiagnostic(error.localizedDescription))
                if !scope.isAggregate || selectedKanbanBoardSlug == nil {
                    recordProjectionFailure("kanban.board", error: message)
                }
                if scope.isAggregate { recordProjectionFailure("kanban.global", error: message) }
                lastError = message
            }
        }
    }

    func isCurrentKanbanRefresh(_ generation: UUID, scope: KanbanRefreshScope, boardSlug: String?) -> Bool {
        let currentGeneration = scope.isAggregate ? aggregateKanbanRefreshGeneration : visibleKanbanRefreshGeneration
        return generation == currentGeneration && (scope.isAggregate || boardSlug == selectedKanbanBoardSlug)
    }

    func refreshKanbanSupportingProjections() {
        refreshKanbanStats()
        refreshKanbanAssignees()
        refreshKanbanBoards()
        refreshKanbanDiagnostics()
    }

    /// The global Kanban surface must never inherit a hidden session scope
    /// left behind by the session-activity shortcut. Keep the user's ordinary
    /// status, assignee, mine, archive, and sort choices, but make ownership
    /// explicit at this boundary.
    static func globalKanbanFilter(_ filter: KanbanListFilter) -> KanbanListFilter {
        var global = filter
        global.sessionID = nil
        return global
    }

    static func reconcileProjectRefresh(current: [ProjectSummary], incoming: [ProjectSummary]) -> [ProjectSummary] {
        var seen = Set<String>()
        let deduplicated = incoming.filter { seen.insert($0.id).inserted }
        guard !current.isEmpty else { return deduplicated.sorted { $0.id < $1.id } }

        let currentIDs = current.map(\.id)
        let incomingIDs = deduplicated.map(\.id)
        let incomingByID = Dictionary(deduplicated.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rowsUnchanged =
            current.count == deduplicated.count
            && current.allSatisfy { incomingByID[$0.id] == $0 }
        if rowsUnchanged {
            return current
        }
        if Set(currentIDs) == Set(incomingIDs) {
            return incomingIDs == currentIDs
                ? currentIDs.compactMap { incomingByID[$0] }
                : deduplicated
        }
        let currentIDSet = Set(currentIDs)
        let retained = currentIDs.compactMap { incomingByID[$0] }
        let newProjects =
            deduplicated
            .filter { !currentIDSet.contains($0.id) }
            .sorted { $0.id < $1.id }
        return retained + newProjects
    }

    /// Refreshes the global Kanban projection. Board inventory and board
    /// selection are global controls, so they must never resurrect a session
    /// filter retained from an Activity shortcut.
    func refreshGlobalKanban(filter: KanbanListFilter? = nil, trigger: KanbanRefreshTrigger = .user) {
        refreshKanban(
            filter: Self.globalKanbanFilter(filter ?? KanbanListFilter()),
            scope: .aggregate,
            trigger: trigger
        )
    }

    /// Refreshes the user-visible Kanban list using the selected board and
    /// explicit UI filters. Unlike aggregate hydration, this preserves a
    /// deliberate session-only filter.
    func refreshVisibleKanban(
        filter: KanbanListFilter? = nil,
        trigger: KanbanRefreshTrigger = .user
    ) {
        refreshKanban(filter: filter ?? kanbanFilter, scope: .visible, trigger: trigger)
    }

    /// Refreshes the Kanban projection for the currently focused session without
    /// mutating the global board projection used by the Kanban tab.
    /// `quiet` is the chat's background poll: it publishes only when the
    /// session's cards changed, since every publish re-renders the whole
    /// chat view and stutters a transcript being scrolled.
    func refreshSessionKanban(for sessionID: String? = nil, quiet: Bool = false, reuseInventory: Bool = false) {
        let candidateSessionID = sessionID ?? conversationModel?.sessionID
        let requestedSessionID =
            candidateSessionID == conversationModel?.sessionID
            ? conversationModel?.kanbanSessionID
            : candidateSessionID
        // Session activity spans boards, independently of the global selector.
        let requestedBoardSlug: String? = nil
        let requested = SessionKanbanProjectionRequest(
            sessionID: requestedSessionID,
            boardSlug: requestedBoardSlug
        )
        if Self.shouldCoalesceSessionKanbanRefresh(
            activeRequest: sessionKanbanRequest,
            hasInFlightTask: sessionKanbanTask != nil,
            requested: requested
        ) {
            if !quiet { sessionKanbanRefreshPending = true }
            return
        }
        let generation = UUID()
        let isNewProjection =
            sessionKanbanSessionID != requestedSessionID || sessionKanbanBoardSlug != requestedBoardSlug
        sessionKanbanTask?.cancel()
        sessionKanbanTask = nil
        sessionKanbanRefreshPending = false
        sessionKanbanRefreshGeneration = generation
        sessionKanbanRequest = requested
        if isNewProjection {
            sessionKanbanTasks = sessionKanbanTasksByRequest[requested] ?? []
        }
        if sessionKanbanSessionID != requestedSessionID { sessionKanbanSessionID = requestedSessionID }
        sessionKanbanBoardSlug = requestedBoardSlug
        if !quiet { beginProjectionRefresh("kanban.session") }

        guard
            Self.shouldAttemptSessionKanbanQuery(
                sessionID: requestedSessionID,
                hasCLI: cli != nil
            ),
            let requestedSessionID,
            let cli
        else {
            if !quiet {
                recordProjectionFailure("kanban.session", error: "Kanban is unavailable for the current session.")
            }
            return
        }

        // Capture attribution before suspension; another session may become active
        // while list/show requests are in flight.
        let activeAliases = Set((conversationModel?.botActivitySessionIDs ?? []).compactMap { $0 })
        let isActiveSession = activeAliases.contains(requestedSessionID)
        let aliases = (isActiveSession ? activeAliases : []).union([requestedSessionID])
        let evidenceOwner = isActiveSession ? conversationModel : nil
        let evidence = evidenceOwner?.captureKanbanEvidence()
        let knownTasks = sessionKanbanTasksByRequest[requested] ?? []
        sessionKanbanTask = Task { @MainActor [weak self, weak evidenceOwner] in
            guard let self else { return }
            defer {
                if generation == self.sessionKanbanRefreshGeneration {
                    self.sessionKanbanTask = nil
                    self.sessionKanbanRequest = nil
                    if self.sessionKanbanRefreshPending {
                        self.sessionKanbanRefreshPending = false
                        self.refreshSessionKanban(for: requestedSessionID)
                    }
                }
            }
            do {
                if quiet, let cache = conversationModel?.sessionTranscriptCache {
                    guard await cache.waitForBackgroundReadWindow(), !Task.isCancelled,
                        generation == sessionKanbanRefreshGeneration
                    else { return }
                }
                let observedIDs: [String]
                if let evidence, let evidenceOwner {
                    observedIDs = await evidenceOwner.resolveKanbanEvidence(evidence)
                } else {
                    observedIDs = []
                }
                guard !Task.isCancelled, generation == sessionKanbanRefreshGeneration else { return }
                let unresolved = Set(observedIDs).subtracting(knownTasks.lazy.map(\.id)).contains {
                    !unrecoverableKanbanTaskIDs.contains("|\($0)")
                }
                let maximumAge = Self.sessionKanbanBackstopAge(
                    quiet: quiet, knownTasks: knownTasks, hasUnresolvedReference: unresolved)
                let inventory = try await cli.sessionKanbanInventory(
                    background: quiet || reuseInventory, maximumAge: maximumAge)
                guard
                    Self.isCurrentSessionKanbanResult(
                        generationMatches: generation == self.sessionKanbanRefreshGeneration,
                        publishedSessionID: self.sessionKanbanSessionID,
                        requestedSessionID: requestedSessionID,
                        publishedBoardSlug: self.sessionKanbanBoardSlug,
                        requestedBoardSlug: requestedBoardSlug
                    )
                else { return }
                // A card may carry any of the session's aliases (runtime,
                // storage or attribution ID), so match them all.
                var sessionTasks = inventory.matching(aliases: aliases, observedIDs: observedIDs)

                // Hermes agents can create a card through the kanban toolset
                // without persisting the originating chat session on the
                // task row. If this session explicitly ran `kanban show
                // <task-id>`, that exact command is stronger attribution
                // evidence than the missing database field. Enrich only
                // those exact IDs; never match by assignee or title.
                // Cards already in the list were judged above; only look up the
                // missing ones, or rehydrating a busy session takes minutes.
                for taskID in observedIDs where !inventory.contains(taskID) {
                    guard !Task.isCancelled else { return }
                    let missKey = "\(requestedBoardSlug ?? "")|\(taskID)"
                    guard !self.unrecoverableKanbanTaskIDs.contains(missKey),
                        let shown = try? await cli.kanbanShow(boardSlug: requestedBoardSlug, taskID: taskID)
                    else { continue }
                    guard shown.succeeded,
                        // A card owned by another session (e.g. an id that
                        // merely appeared in `kanban list` output) is not ours.
                        Self.parseKanbanTaskSummary(shown.stdout, boardSlug: requestedBoardSlug)
                            .map({ $0.sessionID.map(aliases.contains) ?? true }) ?? false,
                        let task = Self.parseKanbanTaskSummary(
                            shown.stdout,
                            boardSlug: requestedBoardSlug,
                            sessionID: requestedSessionID
                        )
                    else {
                        self.unrecoverableKanbanTaskIDs.insert(missKey)
                        continue
                    }
                    sessionTasks.append(task)
                }
                guard !Task.isCancelled,
                    Self.isCurrentSessionKanbanResult(
                        generationMatches: generation == self.sessionKanbanRefreshGeneration,
                        publishedSessionID: self.sessionKanbanSessionID,
                        requestedSessionID: requestedSessionID,
                        publishedBoardSlug: self.sessionKanbanBoardSlug,
                        requestedBoardSlug: requestedBoardSlug
                    )
                else { return }
                self.sessionKanbanTasksByRequest[requested] = sessionTasks
                let changed = self.sessionKanbanTasks != sessionTasks
                if changed { self.sessionKanbanTasks = sessionTasks }
                // Quiet polls still bump lastSuccess on real changes so card details refresh.
                if !quiet || changed { self.recordProjectionSuccess("kanban.session") }
                if requestedSessionID == self.conversationModel?.kanbanSessionID {
                    await self.syncKanbanEventsIntoChat(sessionTasks, cli: cli)
                }
            } catch {
                guard generation == self.sessionKanbanRefreshGeneration,
                    self.sessionKanbanSessionID == requestedSessionID, !quiet
                else { return }
                self.recordProjectionFailure(
                    "kanban.session", error: Self.safeUserDiagnostic(error.localizedDescription))
            }
        }
    }

    static func sessionKanbanBackstopAge(
        quiet: Bool, knownTasks: [KanbanTaskSummary], hasUnresolvedReference: Bool
    ) -> TimeInterval? {
        guard quiet, !hasUnresolvedReference else { return nil }
        let finished: Set<String> = ["done", "archived", "completed", "cancelled", "canceled"]
        return knownTasks.allSatisfy { finished.contains($0.status.lowercased()) } ? 90 : nil
    }

    static func shouldCoalesceSessionKanbanRefresh(
        activeRequest: SessionKanbanProjectionRequest?,
        hasInFlightTask: Bool,
        requested: SessionKanbanProjectionRequest
    ) -> Bool {
        hasInFlightTask && activeRequest == requested
    }

    /// A session Activity result belongs to the request that created its
    /// projection. The global board selector is populated asynchronously and
    /// must not invalidate an otherwise current session-scoped list response.
    static func isCurrentSessionKanbanResult(
        generationMatches: Bool,
        publishedSessionID: String?,
        requestedSessionID: String,
        publishedBoardSlug: String?,
        requestedBoardSlug: String?
    ) -> Bool {
        generationMatches
            && publishedSessionID == requestedSessionID
            && publishedBoardSlug == requestedBoardSlug
    }

    /// The read-only list request is authoritative. Capability probes can be
    /// delayed or stale and must not suppress a session-scoped Activity query.
    static func shouldAttemptSessionKanbanQuery(sessionID: String?, hasCLI: Bool) -> Bool {
        guard let sessionID = sessionID?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return hasCLI && !sessionID.isEmpty
    }

    var canCreateKanbanBoard: Bool {
        kanbanBoardsUseHTTP || capabilityAvailable("kanban.boardCreate")
    }

    func refreshKanbanBoards() {
        guard let cli else { return }
        guard beginAction(refreshKanbanBoardsActionID) else { return }
        let generation = UUID()
        kanbanBoardsGeneration = generation
        let projection = "kanban.boards"
        beginProjectionRefresh(projection)
        let cliListingAvailable = capabilityAvailable("kanban.boards")
        Task {
            defer { finishAction(refreshKanbanBoardsActionID) }
            do {
                let result: HermesCLIResult
                let usesHTTP: Bool
                if let http = try? await cli.kanbanBoardsOverHTTP() {
                    result = http
                    usesHTTP = true
                } else if cliListingAvailable {
                    result = try await cli.kanbanBoards()
                    usesHTTP = false
                } else {
                    guard generation == kanbanBoardsGeneration else { return }
                    kanbanBoardsUseHTTP = false
                    recordProjectionFailure(projection, error: "Hermes Kanban boards are unavailable.")
                    return
                }
                guard generation == kanbanBoardsGeneration else { return }
                kanbanBoardsUseHTTP = usesHTTP
                guard result.succeeded else {
                    let diagnostic = Self.safeUserDiagnostic(result.stderr)
                    recordProjectionFailure(
                        projection, error: diagnostic.isEmpty ? "Hermes Kanban boards are unavailable." : diagnostic)
                    return
                }
                let boards = Self.parseKanbanBoards(result.stdout)
                recordProjectionSuccess(projection, count: boards.count)
                if kanbanBoards != boards {
                    kanbanBoards = boards
                }
                let previousSelection = selectedKanbanBoardSlug
                if let selected = selectedKanbanBoardSlug,
                    boards.contains(where: { $0.slug == selected && !$0.archived })
                {
                    // Preserve an explicitly selected Dock board even when the
                    // shared Hermes default changes elsewhere.
                } else {
                    selectedKanbanBoardSlug =
                        boards.first(where: { $0.isCurrent && !$0.archived })?.slug
                        ?? boards.first(where: { !$0.archived })?.slug
                }
                let inventoryRefreshPlan = Self.boardInventoryRefreshPlan(
                    previousSelection: previousSelection,
                    resolvedSelection: selectedKanbanBoardSlug
                )
                if inventoryRefreshPlan.refreshBoard {
                    // Keep eager aggregate hydration separate from the
                    // visible board-scoped list.
                    refreshVisibleKanban(trigger: .background)
                }
                if inventoryRefreshPlan.refreshSession {
                    refreshSessionKanban(for: conversationModel?.kanbanSessionID)
                }
            } catch {
                guard generation == kanbanBoardsGeneration else { return }
                recordProjectionFailure(projection, error: Self.safeUserDiagnostic(error.localizedDescription))
            }
        }
    }

    /// A Hermes board slug for a display name: lowercase ASCII letters, digits,
    /// hyphens and underscores, at most 64 characters, not starting with `-`/`_`.
    nonisolated static func kanbanBoardSlug(for name: String) -> String? {
        let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        var slug = ""
        for scalar in folded.unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) || scalar == "_" {
                slug.unicodeScalars.append(scalar)
            } else if !slug.hasSuffix("-") {
                slug.append("-")
            }
        }
        let trimmed = String(slug.drop { $0 == "-" || $0 == "_" }.prefix(64))
        let result = trimmed.hasSuffix("-") ? String(trimmed.dropLast()) : trimmed
        return result.isEmpty ? nil : result
    }

    /// Creates a board through Hermes and selects it. Returns a user-facing
    /// error, or nil once Hermes confirmed the board.
    func createKanbanBoard(name: String) async -> String? {
        guard let cli, canCreateKanbanBoard else {
            return "This Hermes Agent cannot create Kanban boards."
        }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let slug = Self.kanbanBoardSlug(for: cleanName) else {
            return "Enter a board name with at least one letter or number."
        }
        if let existing = kanbanBoards.first(where: { $0.slug == slug }) {
            return existing.archived
                ? "An archived board already uses “\(slug)”. Choose another name."
                : "“\(existing.name)” already uses “\(slug)”. Choose another name."
        }
        do {
            let result =
                kanbanBoardsUseHTTP
                ? try await cli.kanbanCreateBoardOverHTTP(slug: slug, name: cleanName)
                : try await cli.kanbanCreateBoard(slug: slug, name: cleanName)
            guard result.succeeded else {
                let detail = Self.safeUserDiagnostic(result.stderr)
                return detail.isEmpty ? "Hermes Kanban could not create the board." : detail
            }
        } catch {
            return HermesDiagnosticsService.safeSummary(Self.safeUserDiagnostic(error.localizedDescription))
        }
        // Inventory refresh keeps an explicit selection once the board is listed.
        selectKanbanBoard(slug: slug)
        refreshKanbanBoards()
        return nil
    }

    func selectKanbanBoard(_ board: KanbanBoardSummary) {
        guard !board.archived else { return }
        selectKanbanBoard(slug: board.slug)
    }

    func selectKanbanBoard(slug: String) {
        guard selectedKanbanBoardSlug != slug else { return }
        selectedKanbanBoardSlug = slug
        visibleKanbanRefreshGeneration = UUID()
        kanbanStatsGeneration = UUID()
        kanbanAssigneesGeneration = UUID()
        kanbanDetailGeneration = UUID()
        kanbanDiagnosticsGeneration = UUID()
        kanbanAttachmentsGeneration = UUID()
        kanbanTasks = []
        kanbanDetail = nil
        kanbanDetailTaskIdentity = nil
        kanbanDetailError = nil
        kanbanStats = nil
        kanbanAssignees = []
        kanbanDiagnostics = []
        kanbanAttachments = []
        loadingKanbanDetailTaskID = nil
        refreshVisibleKanban()
        refreshSessionKanban(for: conversationModel?.kanbanSessionID)
        refreshKanbanDiagnostics()
    }

    func revealKanbanTask(_ task: KanbanTaskSummary) {
        kanbanFilter = KanbanListFilter()
        if let slug = task.boardSlug, selectedKanbanBoardSlug != slug {
            selectKanbanBoard(slug: slug)
        }
        refreshVisibleKanban(filter: KanbanListFilter())
        requestedKanbanTask = task
    }

    /// Board inventory establishes the global board selector. It must not
    /// restart the independently scoped session Activity request; explicit
    /// user board selection is handled by `selectKanbanBoard(_:)` instead.
    static func boardInventoryRefreshPlan(
        previousSelection: String?,
        resolvedSelection: String?
    ) -> (refreshBoard: Bool, refreshSession: Bool) {
        let selectionChanged = previousSelection != resolvedSelection && resolvedSelection != nil
        return (refreshBoard: selectionChanged, refreshSession: false)
    }

    func refreshKanbanAssignees() {
        guard let cli, capabilityAvailable("kanban.assignees") else { return }
        let generation = UUID()
        let requestedBoardSlug = selectedKanbanBoardSlug
        kanbanAssigneesGeneration = generation
        Task {
            guard let result = try? await cli.kanbanAssignees(boardSlug: requestedBoardSlug),
                result.succeeded,
                generation == kanbanAssigneesGeneration,
                requestedBoardSlug == selectedKanbanBoardSlug
            else { return }
            let assignees = Self.parseKanbanAssignees(result.stdout)
            if kanbanAssignees != assignees {
                kanbanAssignees = assignees
            }
        }
    }

    func refreshKanbanDiagnostics(severity: String? = nil) {
        guard let cli, capabilityAvailable("kanban") else { return }
        let generation = UUID()
        let requestedBoardSlug = selectedKanbanBoardSlug
        kanbanDiagnosticsGeneration = generation
        beginProjectionRefresh("kanban.diagnostics")
        Task {
            do {
                let result = try await cli.kanbanDiagnostics(boardSlug: requestedBoardSlug, severity: severity)
                guard generation == kanbanDiagnosticsGeneration,
                    requestedBoardSlug == selectedKanbanBoardSlug
                else { return }
                guard result.succeeded else {
                    recordProjectionFailure("kanban.diagnostics", error: Self.safeUserDiagnostic(result.stderr))
                    return
                }
                let diagnostics = Self.parseKanbanDiagnostics(
                    result.stdout, boardSlug: requestedBoardSlug, severity: severity)
                if kanbanDiagnostics != diagnostics {
                    kanbanDiagnostics = diagnostics
                }
                recordProjectionSuccess("kanban.diagnostics")
            } catch {
                guard generation == kanbanDiagnosticsGeneration else { return }
                recordProjectionFailure(
                    "kanban.diagnostics", error: Self.safeUserDiagnostic(error.localizedDescription))
            }
        }
    }

    func refreshKanbanAttachments(for taskID: String, boardSlug: String? = nil) {
        guard let cli else { return }
        let generation = UUID()
        let requestedBoardSlug = boardSlug ?? selectedKanbanBoardSlug
        kanbanAttachmentsGeneration = generation
        beginProjectionRefresh("kanban.attachments")
        Task {
            do {
                let result = try await cli.kanbanAttachments(boardSlug: requestedBoardSlug, taskID: taskID)
                guard generation == kanbanAttachmentsGeneration,
                    kanbanDetailTaskIdentity == KanbanTaskIdentity(boardSlug: requestedBoardSlug, taskID: taskID)
                else { return }
                guard result.succeeded,
                    let data = result.stdout.data(using: .utf8),
                    let value = try? JSONSerialization.jsonObject(with: data)
                else {
                    recordProjectionFailure("kanban.attachments", error: Self.safeUserDiagnostic(result.stderr))
                    return
                }
                kanbanAttachments = Self.parseKanbanAttachments(value, boardSlug: requestedBoardSlug, taskID: taskID)
                recordProjectionSuccess("kanban.attachments")
            } catch {
                guard generation == kanbanAttachmentsGeneration else { return }
                recordProjectionFailure(
                    "kanban.attachments", error: Self.safeUserDiagnostic(error.localizedDescription))
            }
        }
    }

    func loadKanbanTask(_ task: KanbanTaskSummary, scoped: Bool = false) {
        let generation = UUID()
        let requestedBoardSlug = scoped ? task.boardSlug : task.boardSlug ?? selectedKanbanBoardSlug
        let identity = KanbanTaskIdentity(boardSlug: requestedBoardSlug, taskID: task.id)
        kanbanDetailGeneration = generation
        kanbanDetailTaskIdentity = identity
        loadingKanbanDetailTaskID = task.id
        kanbanDetail = Self.fallbackKanbanTaskDetail(task, boardSlug: requestedBoardSlug)
        kanbanDetailError = nil
        kanbanAttachmentsGeneration = UUID()
        kanbanAttachments = []
        guard let cli, !scoped || requestedBoardSlug?.isEmpty == false else {
            loadingKanbanDetailTaskID = nil
            kanbanDetailError = "Hermes task details are unavailable. Showing the board summary."
            return
        }
        Task {
            defer {
                if generation == kanbanDetailGeneration {
                    loadingKanbanDetailTaskID = nil
                }
            }
            do {
                let fetched: (detail: KanbanTaskDetail?, error: String?)
                if scoped && !capabilityAvailable("kanban.boardArgument") {
                    let detail = try? await fetchKanbanHTTPDetail(task, boardSlug: requestedBoardSlug, using: cli)
                    fetched = (detail, detail == nil ? "Task details are unavailable. Showing the task summary." : nil)
                } else {
                    fetched = try await fetchKanbanTaskDetail(task, boardSlug: requestedBoardSlug, cli: cli)
                }
                guard generation == kanbanDetailGeneration else { return }
                if let error = fetched.error {
                    kanbanDetailError = error
                    return
                }
                guard kanbanDetailTaskIdentity == identity, let detail = fetched.detail else { return }
                kanbanDetail = detail
                if !scoped, detail.attachments == nil {
                    refreshKanbanAttachments(for: task.id, boardSlug: requestedBoardSlug)
                }
            } catch {
                guard generation == kanbanDetailGeneration,
                    kanbanDetailTaskIdentity == identity
                else { return }
                kanbanDetailError = HermesDiagnosticsService.safeSummary(
                    Self.safeUserDiagnostic(error.localizedDescription))
            }
        }
    }

    private func fetchKanbanHTTPDetail(
        _ task: KanbanTaskSummary, boardSlug: String?, using cli: HermesCLIAdapter
    ) async throws -> KanbanTaskDetail? {
        let key = KanbanTaskIdentity(boardSlug: boardSlug, taskID: task.id)
        let response = try await cli.tasksDetail(key)
        guard let row = response["task"] as? [String: Any], row["id"] as? String == key.taskID,
            [response, row].allSatisfy({ fields in
                ["board_slug", "board"].allSatisfy { fields[$0] == nil || fields[$0] as? String == boardSlug }
            }),
            var detail = Self.parseKanbanTaskDetail(response, fallback: task, boardSlug: boardSlug)
        else { return nil }
        detail.supportsDashboardComments = response["comments"] is [[String: Any]]
        return detail
    }

    /// Silent re-read of the open card for the live Activity tab: unlike
    /// `loadKanbanTask` it keeps the current detail on screen and drops errors.
    func refreshKanbanTaskQuietly(_ task: KanbanTaskSummary, scoped: Bool = false) async {
        guard let cli else { return }
        let generation = kanbanDetailGeneration
        let boardSlug = scoped ? task.boardSlug : task.boardSlug ?? selectedKanbanBoardSlug
        guard !scoped || boardSlug?.isEmpty == false else { return }
        let identity = KanbanTaskIdentity(boardSlug: boardSlug, taskID: task.id)
        guard kanbanDetailTaskIdentity == identity, loadingKanbanDetailTaskID == nil else { return }
        let detail =
            if scoped && !capabilityAvailable("kanban.boardArgument") {
                try? await fetchKanbanHTTPDetail(task, boardSlug: boardSlug, using: cli)
            } else {
                try? await fetchKanbanTaskDetail(task, boardSlug: boardSlug, cli: cli).detail
            }
        guard generation == kanbanDetailGeneration, let detail, kanbanDetailTaskIdentity == identity
        else { return }
        if detail != kanbanDetail { kanbanDetail = detail }
        if kanbanDetailError != nil { kanbanDetailError = nil }
    }

    /// Hermes posts only terminal kanban events to chat, so handoffs (picked
    /// up, review requested, changes requested…) are read from each session
    /// card's history and inserted as the same notice cards. A card is
    /// re-read only when its latest event moved; reloading the transcript
    /// (new first message) starts over.
    func syncKanbanEventsIntoChat(_ tasks: [KanbanTaskSummary], cli: HermesCLIAdapter) async {
        guard let dockModel = conversationModel, let floor = dockModel.messages.first else { return }
        if kanbanChatSyncAnchor != floor.id {
            kanbanChatSyncAnchor = floor.id
            kanbanChatSyncedEventAt = [:]
            // A reload of the same chat keeps its discovered feeds; cached
            // cards skip discovery, so only a new chat starts over.
            if kanbanChatSyncSessionID != dockModel.kanbanSessionID {
                kanbanChatSyncSessionID = dockModel.kanbanSessionID
                kanbanChatFeeds = [:]
                kanbanChatCheckedSessionIDs = []
            }
        }
        for task in tasks
        where (task.latestEventAt ?? .distantFuture) >= floor.timestamp
            && kanbanChatSyncedEventAt[task.id] != task.latestEventAt
        {
            // A live external turn reloads the transcript every few seconds,
            // minting a new anchor each time. Re-insert from the last read of
            // an unchanged card instead of spawning `kanban show` again.
            if let cached = kanbanChatDetailCache[task.id], cached.eventAt == task.latestEventAt {
                kanbanChatSyncedEventAt[task.id] = task.latestEventAt
                dockModel.insertKanbanBoardNotices(KanbanNotice.boardEventNotices(for: cached.detail))
                continue
            }
            guard let detail = try? await fetchKanbanTaskDetail(task, boardSlug: task.boardSlug, cli: cli).detail else {
                continue
            }
            kanbanChatDetailCache[task.id] = (task.latestEventAt, detail)
            guard kanbanChatSyncAnchor == floor.id else { continue }
            kanbanChatSyncedEventAt[task.id] = task.latestEventAt
            dockModel.insertKanbanBoardNotices(KanbanNotice.boardEventNotices(for: detail))
            await discoverFeedSessions(mentioning: task.id, anchor: floor.id)
        }
        await syncFeedSessionsIntoChat(anchor: floor.id)
    }

    /// Plugins (workflow runners, supervisors…) may narrate a card's progress
    /// into a session of their own. Such a feed is a session with no user
    /// turns that names this chat's card; any session with a prompt is a
    /// conversation or worker run, not a feed.
    func discoverFeedSessions(mentioning taskID: String, anchor: UUID) async {
        guard let rpc, let dockModel = conversationModel,
            let hits = try? await rpc.searchSessions(query: taskID)
        else { return }
        let own = Set(dockModel.botActivitySessionIDs.compactMap { $0 })
        for hit in hits {
            guard let id = hit["session_id"] as? String, !own.contains(id),
                kanbanChatCheckedSessionIDs.insert(id).inserted,
                let rows = try? await rpc.sessionMessages(sessionID: id, latest: true)["data"] as? [[String: Any]],
                Self.isFeedSession(rows), kanbanChatSyncAnchor == anchor
            else { continue }
            kanbanChatFeeds[id] = (hit["source"] as? String).flatMap(Self.nonEmpty) ?? "feed"
        }
    }

    static func isFeedSession(_ rows: [[String: Any]]) -> Bool {
        !rows.isEmpty && !rows.contains { ($0["role"] as? String) == "user" }
    }

    /// Merges each feed into this chat by timestamp, so a run reads where it
    /// was started instead of only in a side session.
    func syncFeedSessionsIntoChat(anchor: UUID) async {
        guard let rpc else { return }
        for (feedID, source) in kanbanChatFeeds.sorted(by: { $0.key < $1.key }) {
            guard let rows = try? await rpc.sessionMessages(sessionID: feedID, latest: true)["data"] as? [[String: Any]]
            else { continue }
            guard kanbanChatSyncAnchor == anchor, let dockModel = conversationModel else { return }
            let feed = DockModel.parseMessages(
                TranscriptHistoryPaging.displayRows(fromStoredRows: rows),
                defaultBotProfileID: source,
                defaultBotDisplayName: source
            ).messages.map {
                ChatMessage(
                    role: .hermes, text: $0.text, timestamp: $0.timestamp,
                    systemEvent: .feed(source: source, text: $0.text))
            }
            dockModel.insertTimelineMessages(feed)
        }
    }

    /// Card detail for the session Activity panel and chat kanban notices;
    /// leaves the board's selected `kanbanDetail` untouched.
    func sessionKanbanTaskDetail(_ task: KanbanTaskSummary, sessionIDs: Set<String> = []) async -> KanbanTaskDetail? {
        guard let cli else { return nil }
        let key = SessionTaskBoardKey(taskID: task.id, sessionIDs: sessionIDs)
        let binding = clientBindingGeneration
        let boardSlug: String?
        if let explicit = task.boardSlug {
            boardSlug = explicit
        } else {
            boardSlug = await resolveSessionTaskBoard(key) {
                guard
                    let result = try? await cli.kanbanListAggregate(
                        filter: KanbanListFilter(includeArchived: true), background: true), result.succeeded,
                    let tasks = await Self.parseKanbanTasksOffMain(result.stdout, boardSlug: nil)
                else { return nil }
                return tasks
            }
            guard boardSlug != nil else { return nil }
        }
        guard clientBindingGeneration == binding else { return nil }
        let detail = try? await fetchKanbanTaskDetail(task, boardSlug: boardSlug, cli: cli).detail
        guard clientBindingGeneration == binding else { return nil }
        if detail == nil, task.boardSlug == nil { sessionTaskBoards[key] = nil }
        return detail
    }

    func resolveSessionTaskBoard(
        _ key: SessionTaskBoardKey, load: @escaping @MainActor () async -> [KanbanTaskSummary]?
    ) async -> String? {
        if let cached = sessionTaskBoards[key], cached.expiresAt > Date() { return cached.board }
        let binding = clientBindingGeneration
        let inventory: (id: UUID, binding: UInt64, task: Task<[KanbanTaskSummary]?, Never>)
        if let current = sessionTaskBoardInventory, current.binding == binding {
            inventory = current
        } else {
            inventory = (UUID(), binding, Task { await load() })
            sessionTaskBoardInventory = inventory
        }
        let tasks = await inventory.task.value
        if sessionTaskBoardInventory?.id == inventory.id { sessionTaskBoardInventory = nil }
        guard let tasks, binding == clientBindingGeneration else { return nil }
        let board = Self.sessionTaskBoard(taskID: key.taskID, sessionIDs: key.sessionIDs, tasks: tasks)
        sessionTaskBoards[key] = SessionTaskBoardCacheEntry(board: board, expiresAt: Date().addingTimeInterval(60))
        return board
    }

    static func sessionTaskBoard(taskID: String, sessionIDs: Set<String>, tasks: [KanbanTaskSummary]) -> String? {
        let matching = tasks.filter { $0.id == taskID }
        let attributed = matching.filter { $0.sessionID.map(sessionIDs.contains) ?? false }
        let candidates = attributed.isEmpty ? matching : attributed
        let boards = Set(candidates.compactMap(\.boardSlug))
        return boards.count == 1 ? boards.first : nil
    }

    /// Prefer the board's detail endpoint. Fall back to `show` for older gateways.
    func fetchKanbanTaskDetail(
        _ task: KanbanTaskSummary,
        boardSlug: String?,
        cli: HermesCLIAdapter
    ) async throws -> (detail: KanbanTaskDetail?, error: String?) {
        if let detail = try? await fetchKanbanHTTPDetail(task, boardSlug: boardSlug, using: cli) {
            return (detail, nil)
        }
        let taskResult = try await cli.kanbanShow(boardSlug: boardSlug, taskID: task.id)
        guard taskResult.succeeded else {
            let safeError = HermesDiagnosticsService.safeSummary(taskResult.stderr)
            return (
                nil, safeError.isEmpty ? "Hermes task details are unavailable. Showing the board summary." : safeError
            )
        }
        guard var detail = Self.parseKanbanTaskDetail(taskResult.stdout, fallback: task, boardSlug: boardSlug),
            detail.id == task.id
        else { return (nil, "Hermes did not return structured task details. Showing the board summary.") }
        if detail.runs.isEmpty, capabilityAvailable("kanban.taskRuns"),
            let runsResult = try? await cli.kanbanRuns(boardSlug: boardSlug, taskID: task.id)
        {
            if runsResult.succeeded {
                detail =
                    Self.enrichedKanbanTaskDetail(
                        detail,
                        runs: Self.parseKanbanRuns(runsResult.stdout, boardSlug: boardSlug),
                        boardSlug: boardSlug
                    ) ?? detail
            }
        }
        return (detail, nil)
    }

    /// Loads detail and attachments for an inspector outside the Kanban page.
    /// The cached entry (or the card summary) stays visible while refreshing.
    func inspectKanbanTask(_ task: KanbanTaskSummary) {
        let identity = KanbanTaskIdentity(boardSlug: task.boardSlug, taskID: task.id)
        var entry =
            kanbanTaskInspections[identity]
            ?? KanbanTaskInspection(detail: Self.fallbackKanbanTaskDetail(task, boardSlug: task.boardSlug))
        guard let cli else {
            entry.error = "Hermes task details are unavailable. Showing the board summary."
            storeKanbanTaskInspection(entry, for: identity)
            return
        }
        entry.isLoading = true
        entry.error = nil
        storeKanbanTaskInspection(entry, for: identity)
        let generation = UUID()
        kanbanTaskInspectionGenerations[identity] = generation
        Task {
            async let attachmentsResult = try? cli.kanbanAttachments(boardSlug: task.boardSlug, taskID: task.id)
            var next = kanbanTaskInspections[identity] ?? entry
            do {
                let fetched = try await fetchKanbanTaskDetail(task, boardSlug: task.boardSlug, cli: cli)
                if let detail = fetched.detail { next.detail = detail }
                next.error = fetched.error
            } catch {
                next.error = HermesDiagnosticsService.safeSummary(Self.safeUserDiagnostic(error.localizedDescription))
            }
            if let result = await attachmentsResult, result.succeeded,
                let data = result.stdout.data(using: .utf8),
                let value = try? JSONSerialization.jsonObject(with: data)
            {
                next.attachments = Self.parseKanbanAttachments(value, boardSlug: task.boardSlug, taskID: task.id)
                next.attachmentsAvailable = true
            } else {
                next.attachmentsAvailable = false
            }
            guard kanbanTaskInspectionGenerations[identity] == generation else { return }
            kanbanTaskInspectionGenerations[identity] = nil
            next.isLoading = false
            next.loadedAt = Date()
            storeKanbanTaskInspection(next, for: identity)
        }
    }

    func storeKanbanTaskInspection(_ entry: KanbanTaskInspection, for identity: KanbanTaskIdentity) {
        kanbanTaskInspectionOrder.removeAll { $0 == identity }
        kanbanTaskInspectionOrder.append(identity)
        var next = kanbanTaskInspections
        next[identity] = entry
        // Bounded LRU. In-flight entries are never evicted.
        while kanbanTaskInspectionOrder.count > Self.kanbanTaskInspectionLimit,
            let index = kanbanTaskInspectionOrder.firstIndex(where: { kanbanTaskInspectionGenerations[$0] == nil })
        {
            next[kanbanTaskInspectionOrder.remove(at: index)] = nil
        }
        if next != kanbanTaskInspections { kanbanTaskInspections = next }
    }

    func refreshKanbanStats() {
        guard let cli, capabilityAvailable("kanban.stats") else { return }
        let generation = UUID()
        let requestedBoardSlug = selectedKanbanBoardSlug
        kanbanStatsGeneration = generation
        Task {
            guard let result = try? await cli.kanbanStats(boardSlug: requestedBoardSlug),
                result.succeeded,
                generation == kanbanStatsGeneration,
                requestedBoardSlug == selectedKanbanBoardSlug
            else { return }
            let stats = Self.parseKanbanStats(result.stdout)
            if kanbanStats != stats {
                kanbanStats = stats
            }
        }
    }

    func demandTasksDetail(_ task: KanbanTaskSummary, mounted: Bool) {
        let key = task.taskIdentity
        guard key.boardSlug != nil else { return }
        taskLinks.mounted[key] = mounted ? task : nil
        if mounted { drainTasksDetailDemand() }
    }

    func refreshTasksDetailDemand() {
        taskLinks.revision &+= 1
        taskLinks.attempted = []
        drainTasksDetailDemand()
    }

    private func drainTasksDetailDemand() {
        guard let cli else { return }
        let binding = clientBindingGeneration
        let revision = taskLinks.revision
        for (key, task) in taskLinks.mounted {
            guard taskLinks.inFlight.count < 4 else { break }
            guard !taskLinks.inFlight.contains(key), taskLinks.attempted.insert(key).inserted else { continue }
            if task.knownParentCount == 0 && !Self.tasksParkCandidate(task) {
                if taskLinks.parentLinks[key] != [] { taskLinks.parentLinks[key] = [] }
                if taskLinks.parks[key] != nil { taskLinks.parks.removeValue(forKey: key) }
                if taskLinks.failures.contains(key) { taskLinks.failures.remove(key) }
                continue
            }
            taskLinks.inFlight.insert(key)
            Task {
                let response = try? await cli.tasksDetail(key)
                guard binding == clientBindingGeneration else { return }
                taskLinks.inFlight.remove(key)
                defer { drainTasksDetailDemand() }
                guard revision == taskLinks.revision else { return }
                guard let response, let evidence = Self.tasksDetailEvidence(response, for: key) else {
                    if !taskLinks.failures.contains(key) { taskLinks.failures.insert(key) }
                    return
                }
                if taskLinks.parentLinks[key] != evidence.parents { taskLinks.parentLinks[key] = evidence.parents }
                guard evidence.parkEvidenceAvailable else {
                    taskLinks.failures.insert(key)
                    return
                }
                if taskLinks.parks[key] != evidence.parkEpisode { taskLinks.parks[key] = evidence.parkEpisode }
                if taskLinks.failures.contains(key) { taskLinks.failures.remove(key) }
            }
        }
    }

    nonisolated static func tasksParkCandidate(_ task: KanbanTaskSummary) -> Bool {
        task.status == "scheduled" || task.status == "blocked"
    }

    /// The GitHub repository behind a Hermes project path. Local gateways share this Mac's disk;
    /// remote, SSH and cloud gateways are asked over `shell.exec`, and answer nil when they can't.
    func projectGitHubRemote(path: String) async -> GitHubRepositoryReference? {
        if usesMacSources { return await RepositoryService.githubRemote(path: path) }
        guard let cli, let result = try? await cli.gitOriginURL(path: path), result.succeeded
        else { return nil }
        return GitHubRemoteParser.parse(result.stdout)
    }

    /// Parent IDs from `kanban show --json`, or nil when the output is not a task.
    static func kanbanParentIDs(fromShowOutput output: String) -> [String]? {
        guard let data = output.data(using: .utf8),
            let value = try? JSONSerialization.jsonObject(with: data),
            let envelope = kanbanShowEnvelope(from: value)
        else { return nil }
        return kanbanStringList(envelope["parents"])
    }

    struct TasksCreateReceipt: Equatable {
        let id: String
        let status: String
        let board: String
    }

    enum TasksCreateOutcome: Equatable {
        case confirmed(TasksCreateReceipt)
        case uncertain
        case rejected

        var isConfirmed: Bool {
            if case .confirmed = self { return true }
            return false
        }
    }

    func canCreateTasks(
        body: String = "", projectID: String?, parent: KanbanTaskIdentity? = nil, assigned: Bool
    ) -> Bool {
        taskCreationBlocker(
            needsBody: !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            projectID: projectID, parent: parent, assigned: assigned) == nil
    }

    /// This read is independent of the broad gateway capability sweep.
    func refreshTaskCreationCapabilities(force: Bool = false) {
        guard let rpc, taskCreationProbe == nil else { return }
        let key = "kanban.create"
        if !force, let state = refreshState(for: key), state.error == nil,
            let checkedAt = state.lastSuccess, Date.now.timeIntervalSince(checkedAt) < 60
        {
            return
        }
        let binding = clientBindingGeneration
        beginProjectionRefresh(key)
        taskCreationProbe = Task { [weak self] in
            guard let self else { return }
            defer { if clientBindingGeneration == binding { taskCreationProbe = nil } }
            do {
                let states = try await capabilityService.probeKanbanCreation(rpc: rpc)
                guard !Task.isCancelled, clientBindingGeneration == binding else { return }
                taskCreationCapabilities = states
                installCapabilities(capabilities)
                recordProjectionSuccess(key, count: states.filter(\.isAvailable).count)
            } catch {
                guard !Task.isCancelled, clientBindingGeneration == binding else { return }
                recordProjectionFailure(key, error: HermesDiagnosticsService.safeSummary(error.localizedDescription))
            }
        }
    }

    func taskCreationBlocker(
        needsBody: Bool = false, projectID: String?, parent: KanbanTaskIdentity? = nil, assigned: Bool = false
    ) -> String? {
        guard cli != nil else { return "Connect to Hermes to create tasks." }
        guard !isCreatingKanbanTask else { return "Another task is being created." }
        let verification = refreshState(for: "kanban.create")
        if verification?.error != nil {
            return "Couldn’t verify Kanban task creation on this gateway. Use Refresh to check again."
        }
        guard capabilities.contains(where: { $0.id == "kanban.create" }) else {
            if verification?.isRefreshing == true { return "Checking Kanban task creation…" }
            return "Kanban access isn’t verified yet. Use Refresh to check again."
        }
        guard capabilityAvailable("kanban.create"), capabilityAvailable("kanban.boardArgument") else {
            return "Couldn’t verify Kanban task creation on this gateway. Use Refresh to check again."
        }
        guard capabilityAvailable("kanban.create.idempotency") else {
            return "This gateway doesn’t support creating tasks with a safe retry key."
        }
        if needsBody, !capabilityAvailable("kanban.create.body") {
            return "This gateway can’t add a description or source link to a new task."
        }
        if projectID != nil, !capabilityAvailable("kanban.create.project") {
            return "This gateway can’t link a new task to a project."
        }
        if let parent, parent.boardSlug?.isEmpty != false || !capabilityAvailable("kanban.create.parent") {
            return "The parent task’s board or the dependency option is unavailable."
        }
        if assigned {
            return capabilityAvailable("kanban.create.assignee") ? nil : "This gateway can’t assign a Bot on creation."
        }
        return capabilityAvailable("kanban.create.park")
            ? nil : "This gateway can’t create a task without starting a Bot."
    }

    func createProjectTask(
        title: String, body: String, projectID: String?, parent: KanbanTaskIdentity? = nil, assignee: String? = nil,
        additionalParentIDs: [String] = [], hold: Bool = false,
        idempotencyKey: String, expectedBinding: UInt64? = nil, expectedProfile: String? = nil
    ) async -> TasksCreateOutcome {
        guard
            expectedBinding == nil
                || (expectedBinding == clientBindingGeneration && expectedProfile == projectProfileID)
        else { return .rejected }
        guard !isCreatingKanbanTask else {
            reportActionError(
                "Could not create task", message: "Another task is being created. Try again when it finishes.")
            return .rejected
        }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let board = parent == nil ? "default" : parent?.boardSlug
        let parks = (assignee ?? "").isEmpty
        guard let cli, let board, !title.isEmpty, !idempotencyKey.isEmpty,
            additionalParentIDs.isEmpty || parent != nil, !hold || capabilityAvailable("kanban.create.park"),
            canCreateTasks(body: body, projectID: projectID, parent: parent, assigned: !parks)
        else {
            reportActionError(
                "Could not create task", message: "The board or required Kanban create options are unavailable.")
            return .rejected
        }
        let binding = clientBindingGeneration
        lastError = nil
        isCreatingKanbanTask = true
        defer { if binding == clientBindingGeneration { isCreatingKanbanTask = false } }
        let result = try? await cli.kanbanCreate(
            boardSlug: board, title: title, body: body, projectID: projectID, parentID: parent?.taskID,
            additionalParentIDs: additionalParentIDs, assignee: assignee, idempotencyKey: idempotencyKey,
            initialStatus: (parks || hold) ? "blocked" : nil,
            createdBy: parks ? Self.tasksCreator : nil)
        guard binding == clientBindingGeneration,
            expectedBinding == nil || expectedProfile == projectProfileID
        else { return .uncertain }
        if let result, !result.succeeded {
            let message = Self.safeUserDiagnostic(result.stderr)
            reportActionError(
                "Could not create task", message: message.isEmpty ? "Hermes could not create the task." : message)
            return .rejected
        }
        var receipt = result.flatMap { Self.tasksCreateReceipt($0.stdout, board: board) }
        if receipt == nil, let row = try? await cli.kanbanTaskForCreateKey(boardSlug: board, key: idempotencyKey) {
            receipt = Self.tasksCreateReceipt(row, board: board)
        }
        guard binding == clientBindingGeneration,
            expectedBinding == nil || expectedProfile == projectProfileID
        else { return .uncertain }
        refreshKanban()
        refreshGlobalKanban()
        guard let receipt else {
            reportActionError(
                "Task unconfirmed", message: "Hermes did not confirm the task; refresh before trying again.")
            return .uncertain
        }
        return .confirmed(receipt)
    }

    func createKanbanTask(title: String, body: String) async -> Bool {
        await createKanbanTask(title: title, body: body, boardSlug: selectedKanbanBoardSlug)
    }

    func createKanbanTask(title: String, body: String, boardSlug: String?, attributeToCurrentSession: Bool = true) async
        -> Bool
    {
        guard let cli, capabilityAvailable("kanban.create"), !isCreatingKanbanTask,
            boardSlug == nil || capabilityAvailable("kanban.boardArgument"),
            body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || capabilityAvailable("kanban.create.body")
        else {

            reportActionError(
                "Could not create task", message: "Kanban is unavailable because Hermes Control is not connected.")
            return false
        }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            reportActionError("Could not create task", message: "Enter a Kanban task title before creating it.")
            return false
        }
        let cleanBody = body.trimmingCharacters(in: .whitespacesAndNewlines)

        lastError = nil
        isCreatingKanbanTask = true
        defer { isCreatingKanbanTask = false }
        do {
            let result = try await cli.kanbanCreate(
                boardSlug: boardSlug,
                title: cleanTitle,
                body: cleanBody.isEmpty ? nil : cleanBody
            )
            guard result.succeeded else {
                reportActionError(
                    "Could not create task",
                    message:
                        Self.safeUserDiagnostic(result.stderr).isEmpty
                        ? "Hermes Kanban could not create the task." : Self.safeUserDiagnostic(result.stderr))
                return false
            }
            if attributeToCurrentSession, let sessionID = conversationModel?.kanbanSessionID, !sessionID.isEmpty,
                (boardSlug ?? "").isEmpty,
                // The attribution script lives in this Mac's Hermes home; a remote backend has none.
                usesMacSources,
                let taskID = Self.kanbanTaskID(fromCreateOutput: result.stdout)
            {
                try? await cli.kanbanAttributeSession(taskID: taskID, sessionID: sessionID)
            }

            refreshKanban()
            refreshGlobalKanban()
            return true
        } catch {
            reportActionError(
                "Could not create task",
                message: HermesDiagnosticsService.safeSummary(Self.safeUserDiagnostic(error.localizedDescription)))
            return false
        }
    }

    nonisolated static let parkedTaskReason = "Planned in Herm. Assign a Bot to start."
    nonisolated static let tasksCreator = "Herm Tasks"

    nonisolated static func tasksCreateAcknowledged(_ output: String, board: String) -> Bool {
        tasksCreateReceipt(output, board: board) != nil
    }

    nonisolated static func tasksCreateReceipt(_ output: String, board: String) -> TasksCreateReceipt? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any] else {
            return nil
        }
        return tasksCreateReceipt(object, board: board)
    }

    private nonisolated static func tasksCreateReceipt(_ object: [String: Any], board: String) -> TasksCreateReceipt? {
        guard let id = object["id"] as? String, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let status = object["status"] as? String, !status.isEmpty
        else { return nil }
        guard ["board_slug", "board"].allSatisfy({ object[$0] == nil || object[$0] as? String == board })
        else { return nil }
        return TasksCreateReceipt(id: id, status: status, board: board)
    }

    static func kanbanTaskID(fromCreateOutput output: String) -> String? {
        if let data = output.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let id = object["id"] as? String
        {
            return id
        }
        return output.range(of: #""id"\s*:\s*"(t_[A-Za-z0-9_-]+)""#, options: .regularExpression)
            .flatMap { range in
                String(output[range]).components(separatedBy: "\"").last { !$0.isEmpty && !$0.contains(":") }
            }
    }

    func updateKanbanTask(_ task: KanbanTaskSummary, action: KanbanTaskAction, scoped: Bool = false) {
        let board = task.boardSlug ?? selectedKanbanBoardSlug
        guard let cli, canMutateKanbanTask(action, task: task, scoped: scoped) else { return }
        let actionID = kanbanWriteID(task)
        let binding = clientBindingGeneration
        guard beginAction(actionID) else { return }
        Task {
            defer { finishAction(actionID) }
            do {
                let result: HermesCLIResult
                switch action {
                case .complete:
                    result = try await cli.kanbanComplete(
                        boardSlug: board, taskID: task.id)
                case .block:
                    result = try await cli.kanbanBlock(
                        boardSlug: board, taskID: task.id)
                case .unblock:
                    guard
                        await canReleaseKanbanTask(
                            task, board: board, using: cli, binding: binding, errorTitle: "Could not unblock task",
                            cliWrite: true)
                    else { return }
                    result = try await cli.kanbanUnblock(
                        boardSlug: board, taskID: task.id)
                case .archive:
                    result = try await cli.kanbanArchive(
                        boardSlug: board, taskID: task.id)
                case .delete:
                    result = try await cli.kanbanDelete(.init(boardSlug: board, taskID: task.id))
                }
                guard binding == clientBindingGeneration else { return }
                guard result.succeeded else {
                    reportActionError(
                        "Could not update task",
                        message:
                            Self.safeUserDiagnostic(result.stderr).isEmpty
                            ? "Hermes Kanban could not update the task." : Self.safeUserDiagnostic(result.stderr))
                    return
                }
                refreshKanban()
                refreshGlobalKanban()
            } catch {
                guard binding == clientBindingGeneration else { return }
                if action == .delete {
                    refreshKanban()
                    refreshGlobalKanban()
                }
                reportActionError(
                    "Could not update task",
                    message: HermesDiagnosticsService.safeSummary(Self.safeUserDiagnostic(error.localizedDescription)))
            }
        }
    }

    func mutateKanban(_ request: KanbanMutationRequest, scoped: Bool = false, onSuccess: (() -> Void)? = nil) {
        let board = request.task.boardSlug ?? selectedKanbanBoardSlug
        guard let cli,
            canRunKanbanMutation(request.kind, task: request.task, scoped: scoped, reclaimFirst: request.reclaimFirst)
        else {
            reportActionError(
                "Could not update task",
                message: "\(request.kind.title.capitalized) is unavailable through the installed Hermes CLI.")
            return
        }
        let value = request.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            reportActionError("Could not update task", message: "Enter a value before updating this Kanban task.")
            return
        }
        let actionID = kanbanWriteID(request.task)
        let binding = clientBindingGeneration
        let commentIdentity = request.kind == .comment ? dashboardCommentIdentity(request.task, scoped: scoped) : nil
        guard beginAction(actionID) else { return }
        Task {
            defer { if binding == clientBindingGeneration { finishAction(actionID) } }
            do {
                let result: HermesCLIResult
                switch request.kind {
                case .comment:
                    if let commentIdentity {
                        result = try await cli.kanbanCommentOverHTTP(commentIdentity, text: value)
                    } else {
                        result = try await cli.kanbanComment(boardSlug: board, taskID: request.task.id, text: value)
                    }
                case .schedule:
                    result = try await cli.kanbanSchedule(
                        boardSlug: board, taskID: request.task.id,
                        reason: value)
                case .assign:
                    result = try await cli.kanbanAssign(
                        boardSlug: board, taskID: request.task.id,
                        profile: value, reassign: false, reclaim: false)
                case .reassign:
                    result = try await cli.kanbanAssign(
                        boardSlug: board, taskID: request.task.id,
                        profile: value, reassign: true, reclaim: request.reclaimFirst)
                case .promote:
                    guard
                        await canReleaseKanbanTask(
                            request.task, board: board, using: cli, binding: binding,
                            errorTitle: "Could not promote task",
                            cliWrite: true
                        )
                    else {
                        return
                    }
                    result = try await cli.kanbanPromote(
                        boardSlug: board, taskID: request.task.id,
                        reason: value)
                case .reclaim:
                    result = try await cli.kanbanReclaim(
                        boardSlug: board, taskID: request.task.id,
                        reason: value)
                }
                guard binding == clientBindingGeneration else { return }
                guard result.succeeded else {
                    reportActionError(
                        "Could not update task",
                        message:
                            Self.safeUserDiagnostic(result.stderr).isEmpty
                            ? "Hermes Kanban could not update the task." : Self.safeUserDiagnostic(result.stderr))
                    return
                }
                onSuccess?()
                refreshKanban()
                let identity = KanbanTaskIdentity(boardSlug: board, taskID: request.task.id)
                if request.kind == .comment {
                    await refreshKanbanTaskQuietly(request.task, scoped: scoped)
                } else if !scoped || kanbanDetailTaskIdentity == identity {
                    loadKanbanTask(request.task, scoped: scoped)
                }
                refreshGlobalKanban()
            } catch {
                guard binding == clientBindingGeneration else { return }
                reportActionError(
                    "Could not update task",
                    message: HermesDiagnosticsService.safeSummary(Self.safeUserDiagnostic(error.localizedDescription)))
            }
        }
    }

    func kanbanMoveActionID(_ task: KanbanTaskSummary) -> String { kanbanWriteID(task) }

    func canMutateKanbanTask(_ action: KanbanTaskAction) -> Bool {
        capabilityAvailable("kanban.\(action.rawValue)")
    }

    func canRunKanbanMutation(_ kind: KanbanMutationKind) -> Bool {
        capabilityAvailable(kind.capabilityID)
    }

    private func canWriteKanbanTask(_ task: KanbanTaskSummary, scoped: Bool) -> Bool {
        guard cli != nil else { return false }
        if scoped { return task.boardSlug?.isEmpty == false && capabilityAvailable("kanban.boardArgument") }
        return (task.boardSlug ?? selectedKanbanBoardSlug) == nil || capabilityAvailable("kanban.boardArgument")
    }

    private func canReleaseViaCLI(board: String?) -> Bool {
        board?.isEmpty == false && capabilityAvailable("kanban.boardArgument")
    }

    func canMutateKanbanTask(_ action: KanbanTaskAction, task: KanbanTaskSummary, scoped: Bool = false) -> Bool {
        if action == .delete {
            let board = scoped ? task.boardSlug : task.boardSlug ?? selectedKanbanBoardSlug
            return cli != nil && board?.isEmpty == false
                && Self.kanbanMoveReady(refreshState(for: scoped ? "kanban.global" : "kanban.board"))
        }
        return canWriteKanbanTask(task, scoped: scoped) && canMutateKanbanTask(action)
            && (action != .unblock
                || (canReleaseViaCLI(board: scoped ? task.boardSlug : task.boardSlug ?? selectedKanbanBoardSlug)
                    && !isTasksPark(task)))
    }

    func canRunKanbanMutation(
        _ kind: KanbanMutationKind, task: KanbanTaskSummary, scoped: Bool, reclaimFirst: Bool = false
    ) -> Bool {
        if kind == .comment, dashboardCommentIdentity(task, scoped: scoped) != nil { return cli != nil }
        return canWriteKanbanTask(task, scoped: scoped) && canRunKanbanMutation(kind)
            && (!reclaimFirst || capabilityAvailable("kanban.reassign.reclaim"))
            && (kind != .promote
                || (canReleaseViaCLI(board: scoped ? task.boardSlug : task.boardSlug ?? selectedKanbanBoardSlug)
                    && !isTasksPark(task)))
            && (![.assign, .reassign, .reclaim].contains(kind) || !tasksParkWriteUncertain(task, scoped: scoped))
    }

    private func dashboardCommentIdentity(_ task: KanbanTaskSummary, scoped: Bool) -> KanbanTaskIdentity? {
        let board = scoped ? task.boardSlug : task.boardSlug ?? selectedKanbanBoardSlug
        let identity = KanbanTaskIdentity(boardSlug: board, taskID: task.id)
        guard board?.isEmpty == false, kanbanDetailTaskIdentity == identity,
            kanbanDetail?.supportsDashboardComments == true
        else { return nil }
        return identity
    }

    func canAssignKanbanTask(_ task: KanbanTaskSummary, scoped: Bool = false) -> Bool {
        canWriteKanbanTask(task, scoped: scoped) && capabilityAvailable("kanban.reassign.reclaim")
            && !tasksParkWriteUncertain(task, scoped: scoped)
    }

    private func tasksParkWriteUncertain(_ task: KanbanTaskSummary, scoped: Bool) -> Bool {
        let identity = task.taskIdentity
        guard Self.tasksParkCandidate(task) else { return false }
        let knownPark = taskLinks.parks[identity] != nil
        guard scoped || knownPark else { return false }
        return taskLinks.failures.contains(identity) || taskLinks.inFlight.contains(identity)
            || (!knownPark && taskLinks.parentLinks[identity] == nil)
    }

    func canStartTasksPark(_ task: KanbanTaskSummary) -> Bool {
        canWriteKanbanTask(task, scoped: true) && canStartTasksPark && isTasksPark(task)
            && !tasksParkWriteUncertain(task, scoped: true)
    }

    var canMoveKanbanTasks: Bool {
        cli != nil && Self.kanbanMoveReady(refreshState(for: "kanban.board"))
    }

    static func kanbanMoveReady(_ state: ProjectionRefreshState?) -> Bool {
        // Refreshing a loaded board does not invalidate its task routes. A failed read still blocks writes.
        state?.lastSuccess != nil && state?.error == nil
    }

    func loadKanbanTaskContent(_ identity: KanbanTaskIdentity, binding: UInt64) async throws -> KanbanTaskContent {
        guard let cli, binding == clientBindingGeneration else {
            throw HermesCLIError.failed("The Kanban gateway changed. Reopen the task to edit it.")
        }
        return try await cli.kanbanTaskContent(identity)
    }

    func editKanbanTask(
        _ identity: KanbanTaskIdentity, binding: UInt64, content: KanbanTaskContent, original: KanbanTaskContent
    ) async -> String? {
        guard let cli, binding == clientBindingGeneration, canMoveKanbanTasks else {
            return "Task editing is unavailable. Refresh the board and try again."
        }
        let action = kanbanWriteID(identity)
        guard beginAction(action) else { return "Another change is in progress. Try again when it finishes." }
        defer { if binding == clientBindingGeneration { finishAction(action) } }
        do {
            let response = try await cli.kanbanEdit(identity, content: content, original: original)
            guard binding == clientBindingGeneration else { return "The Kanban gateway changed during the save." }
            refreshKanban()
            refreshGlobalKanban()
            if kanbanDetailTaskIdentity == identity, let row = response["task"] as? [String: Any],
                let task = Self.parseKanbanTaskSummary(row, boardSlug: identity.boardSlug)
            {
                loadKanbanTask(task)
            }
            return nil
        } catch {
            return "Could not confirm the save. \(HermesDiagnosticsService.safeSummary(error.localizedDescription))"
        }
    }

    /// Drag-to-move for Triage/Todo/Ready. Keep the current card in place until
    /// Hermes accepts the transition, then refresh the authoritative board.
    func kanbanTaskMoveTargets(_ task: KanbanTaskSummary, scope: KanbanRefreshScope) -> [KanbanLane] {
        guard !isTasksPark(task), !isActionPending(kanbanMoveActionID(task)) else { return [] }
        if scope.isAggregate {
            guard task.boardSlug?.isEmpty == false, Self.kanbanMoveReady(refreshState(for: "kanban.global"))
            else { return [] }
        } else if !canMoveKanbanTasks {
            return []
        }
        return KanbanInspectorPresentation.moveTargets(from: task.status)
    }

    func moveKanbanTask(_ task: KanbanTaskSummary, to lane: KanbanLane, scope: KanbanRefreshScope = .visible) {
        let board = scope.isAggregate ? task.boardSlug : task.boardSlug ?? selectedKanbanBoardSlug
        let ready =
            scope.isAggregate
            ? Self.kanbanMoveReady(refreshState(for: "kanban.global")) && board?.isEmpty == false
                && globalKanbanTasks.contains { $0.taskIdentity == task.taskIdentity && $0.status == task.status }
            : canMoveKanbanTasks
        guard let cli, ready else {
            reportActionError(
                "Could not move task", message: "Moving Kanban tasks is unavailable through the installed Hermes.")
            return
        }
        guard case .move = KanbanBoardPresentation.dropOutcome(taskStatus: task.status, target: lane) else { return }
        let actionID = kanbanWriteID(task)
        let binding = clientBindingGeneration
        guard !isTasksPark(task), beginAction(actionID) else { return }
        Task {
            defer { finishAction(actionID) }
            do {
                guard
                    await canReleaseKanbanTask(
                        task, board: board, using: cli, binding: binding, errorTitle: "Could not move task")
                else { return }
                _ = try await cli.kanbanMove(boardSlug: board, taskID: task.id, status: lane.status)
            } catch {
                reportActionError(
                    "Could not move task",
                    message: HermesDiagnosticsService.safeSummary(Self.safeUserDiagnostic(error.localizedDescription)))
            }
            if !scope.isAggregate { refreshKanban() }
            refreshGlobalKanban()
        }
    }

    /// One-step assignment, as in the Hermes desktop assignee menu: reassign
    /// and reclaim a live worker first so a running card can change hands.
    /// `nil` unassigns.
    func assignKanbanTask(_ task: KanbanTaskSummary, to profile: String?, scoped: Bool = false) {
        let board = task.boardSlug ?? selectedKanbanBoardSlug
        guard let cli, canAssignKanbanTask(task, scoped: scoped) else {
            reportActionError(
                "Could not assign task",
                message: "Assigning Kanban tasks is unavailable through the installed Hermes CLI.")
            return
        }
        guard task.assignee != profile else { return }
        let actionID = kanbanWriteID(task)
        guard beginAction(actionID) else { return }
        Task {
            defer { finishAction(actionID) }
            do {
                let result = try await cli.kanbanAssign(
                    boardSlug: board,
                    taskID: task.id,
                    profile: profile ?? "none",
                    reassign: true,
                    reclaim: true
                )
                if !result.succeeded {
                    let message = Self.safeUserDiagnostic(result.stderr)
                    reportActionError(
                        "Could not assign task",
                        message: message.isEmpty ? "Hermes Kanban could not assign the task." : message)
                }
            } catch {
                reportActionError(
                    "Could not assign task",
                    message: HermesDiagnosticsService.safeSummary(Self.safeUserDiagnostic(error.localizedDescription)))
            }
            refreshKanban()
            refreshGlobalKanban()
        }
    }

    func isTasksPark(_ task: KanbanTaskSummary) -> Bool {
        Self.tasksParkCandidate(task) && taskLinks.parks[task.taskIdentity] != nil
    }

    var canStartTasksPark: Bool {
        capabilityAvailable("kanban.boardArgument") && canRunKanbanMutation(.assign) && canMutateKanbanTask(.unblock)
    }

    func startTasksPark(_ task: KanbanTaskSummary, with profile: String) {
        let key = task.taskIdentity
        guard let cli, let board = key.boardSlug, canStartTasksPark(task), !profile.isEmpty,
            let episode = taskLinks.parks[key]
        else { return }
        let binding = clientBindingGeneration
        let action = kanbanWriteID(task)
        guard beginAction(action) else { return }
        Task {
            defer {
                if binding == clientBindingGeneration {
                    finishAction(action)
                    refreshKanban()
                    refreshGlobalKanban()
                }
            }
            var assigned = false
            do {
                let before = try await cli.tasksDetail(key)
                guard binding == clientBindingGeneration else { return }
                guard let evidence = Self.tasksDetailEvidence(before, for: key), evidence.parkEvidenceAvailable,
                    evidence.parkEpisode == episode,
                    evidence.assignee == nil || evidence.assignee == profile,
                    task.assignee == nil || task.assignee == evidence.assignee, canStartTasksPark
                else { throw HermesCLIError.invalidArgument }
                if evidence.assignee != profile {
                    let result = try await cli.kanbanAssign(
                        boardSlug: board, taskID: key.taskID, profile: profile, reassign: false, reclaim: false)
                    guard binding == clientBindingGeneration else { return }
                    guard result.succeeded else { throw HermesCLIError.invalidArgument }
                }
                assigned = true
                let after = try await cli.tasksDetail(key)
                guard binding == clientBindingGeneration else { return }
                guard let current = Self.tasksDetailEvidence(after, for: key), current.parkEvidenceAvailable,
                    current.parkEpisode == episode,
                    current.assignee == profile, canStartTasksPark
                else { throw HermesCLIError.invalidArgument }
                let started = try await cli.kanbanUnblock(
                    boardSlug: board, taskID: key.taskID, reason: "Started in Herm")
                guard started.succeeded else { throw HermesCLIError.invalidArgument }
            } catch {
                guard binding == clientBindingGeneration else { return }
                reportActionError(
                    assigned ? "Assigned but not started" : "Could not start task",
                    message: "Refresh the task before trying Start again.")
            }
        }
    }

    func kanbanWriteID(_ task: KanbanTaskSummary) -> String {
        kanbanWriteID(.init(boardSlug: task.boardSlug ?? selectedKanbanBoardSlug, taskID: task.id))
    }

    private func kanbanWriteID(_ identity: KanbanTaskIdentity) -> String {
        let board = identity.boardSlug ?? "default"
        return "kanban.write:\(board.count):\(board):\(identity.taskID)"
    }

    /// The single-board UI consumes its existing per-card action IDs.
    func kanbanBoardPendingActionIDs(for tasks: [KanbanTaskSummary]) -> Set<String> {
        Set(
            tasks.filter { pendingActionIDs.contains(kanbanWriteID($0)) }.flatMap { task in
                KanbanTaskAction.allCases.map { "kanban.\($0.rawValue):\(task.id)" }
                    + ["kanban.reassign:\(task.id)"]
            })
    }

    private func canReleaseKanbanTask(
        _ task: KanbanTaskSummary, board: String?, using cli: HermesCLIAdapter, binding: UInt64,
        errorTitle: String, cliWrite: Bool = false
    ) async -> Bool {
        guard binding == clientBindingGeneration else { return false }
        // Both transports must use an explicit board; CLI commands additionally
        // require support for pinning it with --board.
        guard let board, !board.isEmpty else {
            reportActionError(
                errorTitle, message: "Herm couldn’t identify the task’s board. Refresh the board and try again.")
            return false
        }
        guard !cliWrite || canReleaseViaCLI(board: board) else {
            reportActionError(errorTitle, message: "This gateway doesn’t support the command on a specific board.")
            return false
        }
        let key = KanbanTaskIdentity(boardSlug: board, taskID: task.id)
        var evidence: TasksDetailEvidence?
        var readError: String?
        do {
            evidence = Self.tasksDetailEvidence(try await cli.tasksDetail(key), for: key)
        } catch {
            readError = Self.safeUserDiagnostic(error.localizedDescription)
        }
        guard binding == clientBindingGeneration else { return false }
        if evidence?.parkEvidenceAvailable != true, canReleaseViaCLI(board: board),
            let output = try? await cli.kanbanShow(boardSlug: board, taskID: task.id), output.succeeded,
            let data = output.stdout.data(using: .utf8),
            var row = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
            let parents = row["parents"] as? [String], let events = row["events"] as? [[String: Any]]
        {
            row["links"] = ["parents": parents]
            row["events"] = events.enumerated().map { index, event in
                var event = event
                event["id"] = index
                if let payload = event["payload"] as? String, let data = payload.data(using: .utf8),
                    let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                {
                    event["payload"] = parsed
                }
                return event
            }
            if let fallback = Self.tasksDetailEvidence(row, for: key) {
                evidence = fallback
                readError = nil
            }
        }
        guard binding == clientBindingGeneration else { return false }
        guard let evidence, evidence.parkEvidenceAvailable else {
            let message =
                if let readError, !readError.isEmpty {
                    "Couldn’t load task details from Hermes. \(readError)"
                } else if evidence == nil {
                    "Hermes returned task details Herm couldn’t verify. No status change was sent."
                } else {
                    "Hermes didn’t provide enough task history to tell whether this card is parked. No status change was sent."
                }
            reportActionError(errorTitle, message: message)
            return false
        }
        guard evidence.parkEpisode == nil else {
            reportActionError(errorTitle, message: "This task is parked and can’t be moved from Kanban.")
            return false
        }
        return true
    }
}
