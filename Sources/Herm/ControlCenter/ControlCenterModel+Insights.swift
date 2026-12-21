import Combine
import Foundation

extension ControlCenterModel {
    func refreshReadOnlyHealth() {
        guard let cli else { return }
        let generation = UUID()
        let bindingGeneration = clientBindingGeneration
        let clientIdentity = dockModel.map { ObjectIdentifier($0.controlRPCClient) }
        guard isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration) else { return }
        journeyGeneration = generation
        Task {
            if capabilityAvailable("journey.timeline"),
                let result = try? await cli.journey(), result.succeeded,
                generation == journeyGeneration,
                isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration)
            {
                journeyNodes = Self.parseJourneyNodes(result.stdout)
            }
            if capabilityAvailable("sessions.stats"),
                let result = try? await cli.sessionStats(), generation == journeyGeneration,
                isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration)
            {
                sessionStoreStatus = Self.readOnlyStatus(id: "sessions.stats", title: "Session store", result: result)
            }
            if capabilityAvailable("memory.status"),
                let result = try? await cli.memoryStatus(), generation == journeyGeneration,
                isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration)
            {
                memoryHealthStatus = Self.readOnlyStatus(id: "memory.status", title: "Memory health", result: result)
            }
        }
    }

    /// Keep expensive analytics alive across tab changes and prioritize the visible breakdown.
    @discardableResult
    func refreshSpend(force: Bool = false) -> Task<Void, Never> {
        if let spendRefreshTask { return spendRefreshTask }
        let bindingGeneration = clientBindingGeneration
        let task = Task { @MainActor in
            defer {
                if bindingGeneration == clientBindingGeneration { spendRefreshTask = nil }
            }
            let usageState = refreshState(for: "token.usage")
            if force || tokenUsage == nil || usageState?.isStale == true
                || refreshState(for: "usage.providers")?.error != nil
                || (usageState?.lastSuccess?.timeIntervalSinceNow ?? -.infinity) < -60
            {
                await refreshTokenUsage(days: UsageWorkspaceView.reportDays)?.value
            }
            guard !Task.isCancelled, bindingGeneration == clientBindingGeneration else { return }
            let yearState = refreshState(for: "usage.year")
            if force || yearActivity == nil || yearState?.isStale == true
                || (yearState?.lastSuccess?.timeIntervalSinceNow ?? -.infinity) < -60
            {
                await refreshYearActivity()
            }
            await providerUsageTask?.value
        }
        spendRefreshTask = task
        return task
    }

    @discardableResult
    func refreshTokenUsage(days: Int) -> Task<Void, Never>? {
        if tokenUsageDays == days, let tokenUsageTask { return tokenUsageTask }
        tokenUsageTask?.cancel()
        providerUsageTask?.cancel()
        providerUsageTask = nil
        let generation = UUID()
        let bindingGeneration = clientBindingGeneration
        let clientIdentity = dockModel.map { ObjectIdentifier($0.controlRPCClient) }
        tokenUsageGeneration = generation
        guard let rpc else {
            recordProjectionUnavailable("token.usage")
            return nil
        }
        tokenUsageDays = days
        beginProjectionRefresh("token.usage")
        let task = Task { @MainActor in
            defer { if generation == tokenUsageGeneration { tokenUsageTask = nil } }
            do {
                let result = try await rpc.usageAnalytics(days: days)
                guard generation == tokenUsageGeneration,
                    isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration)
                else { return }
                let baseReport = try await UsageReportProjection.monthly(result)
                guard !Task.isCancelled, generation == tokenUsageGeneration,
                    isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration)
                else { return }
                tokenUsage = baseReport
                recordProjectionSuccess("token.usage", count: tokenUsage?.sessions ?? 0)
                // Slower provider accounting enriches the visible report without blocking yearly activity.
                beginProjectionRefresh("usage.providers")
                providerUsageTask = Task { @MainActor in
                    defer { if generation == tokenUsageGeneration { providerUsageTask = nil } }
                    do {
                        let modelData = try await rpc.modelAnalytics(days: days)
                        guard generation == tokenUsageGeneration,
                            isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration)
                        else { return }
                        let report = try await UsageReportProjection.enrich(baseReport, models: modelData)
                        guard !Task.isCancelled, generation == tokenUsageGeneration,
                            isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration)
                        else { return }
                        guard let providers = report.costRankedProviders else {
                            throw HermesGateway.GatewayError.malformedResponse
                        }
                        tokenUsage = report
                        recordProjectionSuccess("usage.providers", count: providers.count)
                    } catch {
                        guard !Task.isCancelled, generation == tokenUsageGeneration,
                            isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration)
                        else { return }
                        recordProjectionFailure("usage.providers", error: error.localizedDescription)
                    }
                }
            } catch {
                guard !Task.isCancelled, generation == tokenUsageGeneration,
                    isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration)
                else { return }
                recordProjectionFailure("token.usage", error: error.localizedDescription)
                if refreshState(for: "usage.providers")?.isRefreshing == true {
                    recordProjectionFailure("usage.providers", error: error.localizedDescription)
                }
            }
        }
        tokenUsageTask = task
        return task
    }

    func refreshYearActivity() async {
        let generation = UUID()
        yearActivityGeneration = generation
        let bindingGeneration = clientBindingGeneration
        let clientIdentity = dockModel.map { ObjectIdentifier($0.controlRPCClient) }
        guard let rpc else {
            recordProjectionUnavailable("usage.year")
            return
        }
        beginProjectionRefresh("usage.year")
        do {
            let result = try await rpc.usageAnalytics(days: 365)
            guard generation == yearActivityGeneration,
                isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration)
            else { return }
            let days = try await UsageReportProjection.daily(result)
            guard !Task.isCancelled, generation == yearActivityGeneration,
                isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration)
            else { return }
            guard let days else { throw HermesGateway.GatewayError.malformedResponse }
            yearActivity = days
            recordProjectionSuccess("usage.year", count: yearActivity?.count ?? 0)
        } catch {
            guard !Task.isCancelled, generation == yearActivityGeneration,
                isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration)
            else { return }
            recordProjectionFailure("usage.year", error: error.localizedDescription)
        }
    }

    /// Shares in-flight month reads and reuses successful sources for one minute.
    func refreshWorkCalendar(
        month: Date, repoPaths: [String], force: Bool = false,
        loadPullRequests: @escaping @Sendable (Date, Date) async throws -> [WorkPullRequest] = { start, end in
            try await GitHubCodeHostService().mergedPullRequests(since: start, until: end)
        }
    ) {
        let calendar = Calendar.current
        let monthStart = calendar.dateInterval(of: .month, for: month)?.start ?? calendar.startOfDay(for: month)
        let monthEnd = calendar.date(byAdding: .month, value: 1, to: monthStart) ?? monthStart
        workCalendarRepoPaths = usesMacSources ? repoPaths : []
        let paths = workCalendarRepoPaths(monthStart: monthStart, monthEnd: monthEnd)
        if workCalendarMonth == monthStart, workCalendarTask != nil,
            paths.isSubset(of: workCalendarPaths[monthStart] ?? [])
        {
            return
        }
        workCalendarTask?.cancel()
        workCalendarTask = nil
        workCalendarBuildTask?.cancel()
        workCalendarBuildGeneration = UUID()
        workCalendarBuildNeedsSuccess = false
        workCalendarGeneration = UUID()
        workCalendarMonth = monthStart
        workCalendarRecentMonths.removeAll { $0 == monthStart }
        workCalendarRecentMonths.append(monthStart)
        if workCalendarRecentMonths.count > 3 {
            let expired = workCalendarRecentMonths.removeFirst()
            workCalendarSources[expired] = nil
            workCalendarLoadedAt[expired] = nil
            workCalendarPaths[expired] = nil
        }
        if globalKanbanTasks.isEmpty { refreshGlobalKanban(trigger: .background) }
        if cronRuns.isEmpty { refreshCronRuns() }
        if !force, workCalendarSources[monthStart] != nil,
            paths.isSubset(of: workCalendarPaths[monthStart] ?? []),
            (workCalendarLoadedAt[monthStart]?.timeIntervalSinceNow ?? -.infinity) > -60
        {
            workCalendarBuildNeedsSuccess = true
            rebuildWorkCalendar()
            return
        }
        workCalendarLoadedAt[monthStart] = nil
        let generation = UUID()
        let bindingGeneration = clientBindingGeneration
        let clientIdentity = dockModel.map { ObjectIdentifier($0.controlRPCClient) }
        workCalendarGeneration = generation
        guard let rpc else {
            recordProjectionUnavailable("work.calendar")
            return
        }
        beginProjectionRefresh("work.calendar")
        workCalendarPaths[monthStart] = paths
        if workCalendarSources[monthStart] != nil { rebuildWorkCalendar() }
        workCalendarTask = Task { @MainActor in
            defer { if generation == workCalendarGeneration { workCalendarTask = nil } }
            do {
                let readsMacSources = usesMacSources
                async let commits =
                    readsMacSources ? RepositoryService.commits(paths: paths, since: monthStart, until: monthEnd) : []
                async let pullRequests = readsMacSources ? loadPullRequests(monthStart, monthEnd) : []
                async let sessions = Self.workCalendarSessions(rpc: rpc, since: monthStart)
                let usageDays = (calendar.dateComponents([.day], from: monthStart, to: Date()).day ?? -1) + 1
                async let usage = Self.workCalendarUsage(rpc: rpc, days: usageDays)
                let fetched = (
                    sessions: try await sessions,
                    commits: workCalendarSources[monthStart]?.commits ?? [],
                    pullRequests: workCalendarSources[monthStart]?.pullRequests ?? [],
                    usage: workCalendarSources[monthStart]?.usage ?? []
                )
                guard !Task.isCancelled, generation == workCalendarGeneration,
                    isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration)
                else { return }
                workCalendarSources[monthStart] = fetched
                rebuildWorkCalendar()
                let fetchedCommits = await commits
                let fetchedPullRequests = try? await pullRequests
                guard !Task.isCancelled, generation == workCalendarGeneration,
                    isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration),
                    workCalendarSources[monthStart] != nil
                else { return }
                workCalendarSources[monthStart]?.commits = fetchedCommits
                if let fetchedPullRequests { workCalendarSources[monthStart]?.pullRequests = fetchedPullRequests }
                rebuildWorkCalendar()
                let fetchedUsage = await usage
                guard !Task.isCancelled, generation == workCalendarGeneration,
                    isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration),
                    workCalendarSources[monthStart] != nil
                else { return }
                workCalendarSources[monthStart]?.usage = fetchedUsage
                if fetchedPullRequests != nil {
                    workCalendarLoadedAt[monthStart] = Date()
                    workCalendarBuildNeedsSuccess = true
                } else {
                    recordProjectionFailure(
                        "work.calendar",
                        error: "GitHub activity could not be refreshed. Pull requests may be missing or outdated.")
                }
                rebuildWorkCalendar()
            } catch {
                guard generation == workCalendarGeneration,
                    isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration)
                else { return }
                workCalendarLoadedAt[monthStart] = nil
                recordProjectionFailure("work.calendar", error: error.localizedDescription)
            }
        }
    }

    /// Usage is best-effort: older Hermes builds lack the web server.
    private static func workCalendarUsage(rpc: HermesControlRPC, days: Int) async -> [TokenUsageReport.Day] {
        guard (1...365).contains(days), let result = try? await rpc.usageAnalytics(days: days) else { return [] }
        return (try? await UsageReportProjection.daily(result)) ?? []
    }

    /// Hermes' projects are the working directories its sessions ran in, the same list the PR center reads.
    /// Kanban tasks add the worktrees they actually ran in, which often belong to repos no session is wired to.
    func workCalendarRepoPaths(monthStart: Date, monthEnd: Date) -> Set<String> {
        guard usesMacSources else { return [] }
        let taskPaths = globalKanbanTasks.compactMap { task -> String? in
            guard let at = task.completedAt ?? task.startedAt, at >= monthStart, at < monthEnd else { return nil }
            return task.workspacePath
        }
        return Set(workCalendarRepoPaths + projects.filter(\.isRenderableProject).map(\.name) + taskPaths).filter {
            !$0.isEmpty
        }
    }

    /// Re-folds the live Kanban and cron projections into the cached month.
    /// Projects or task worktrees that landed after the git read trigger one re-read.
    func rebuildWorkCalendar() {
        guard let month = workCalendarMonth, let sources = workCalendarSources[month] else { return }
        let monthEnd = Calendar.current.date(byAdding: .month, value: 1, to: month) ?? month
        if !workCalendarRepoPaths(monthStart: month, monthEnd: monthEnd).isSubset(of: workCalendarPaths[month] ?? []) {
            refreshWorkCalendar(month: month, repoPaths: workCalendarRepoPaths, force: true)
            return
        }
        let input = WorkCalendarBuildInput(
            month: month, sessions: sources.sessions, tasks: globalKanbanTasks, commits: sources.commits,
            pullRequests: sources.pullRequests, runs: cronRuns, usage: sources.usage)
        let generation = UUID()
        let binding = clientBindingGeneration
        workCalendarBuildGeneration = generation
        workCalendarBuildTask?.cancel()
        workCalendarBuildTask = Task { @MainActor [weak self] in
            let worker = Task.detached(priority: .utility) { input.build() }
            let result = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard let self, !Task.isCancelled, generation == workCalendarBuildGeneration,
                binding == clientBindingGeneration, workCalendarMonth == month
            else { return }
            workCalendarBuildTask = nil
            if result.index != workCalendar { workCalendar = result.index }
            if workCalendarBuildNeedsSuccess {
                workCalendarBuildNeedsSuccess = false
                recordProjectionSuccess("work.calendar", count: result.index.activeDays)
            }
        }
    }

    /// Pages `/api/sessions` newest-first and stops at the first page that
    /// reaches past `since`, so a month view never reads the whole history.
    static func workCalendarSessions(rpc: HermesControlRPC, since: Date) async throws -> [SessionSummary] {
        var sessions: [SessionSummary] = []
        var offset = 0
        for _ in 0..<50 {
            try Task.checkCancellation()
            let page = try await rpc.sessionPages(limit: 100, offset: offset, order: "recent")
            guard let rows = page["data"] as? [[String: Any]] else {
                throw HermesGateway.GatewayError.malformedResponse
            }
            var reachedPast = false
            for row in rows {
                guard let id = row["id"] as? String else { continue }
                let date =
                    activityDate(row["last_activity_at"]) ?? activityDate(row["updated_at"])
                    ?? activityDate(row["last_active"]) ?? activityDate(row["started_at"])
                guard let date else { continue }
                if date < since {
                    reachedPast = true
                    continue
                }
                let title = (row["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled chat"
                sessions.append(
                    SessionSummary(
                        id: id, title: title, state: row["state"] as? String ?? "idle",
                        preview: row["preview"] as? String, updatedAt: date))
            }
            offset += rows.count
            if rows.isEmpty || reachedPast || parseHasMore(page) != true { break }
        }
        return sessions
    }

    func refreshSessionCockpit(for requestedSessionID: String? = nil, quiet: Bool = false) {
        let generation = UUID()
        let bindingGeneration = clientBindingGeneration
        let clientIdentity = dockModel.map { ObjectIdentifier($0.controlRPCClient) }
        sessionCockpitGeneration = generation
        let sessionID = requestedSessionID ?? conversationModel?.sessionID
        guard capabilityAvailable("rpc-sessions"), let rpc, let sessionID, !sessionID.isEmpty else {
            sessionCockpitSessionID = nil
            if sessionUsage != nil { sessionUsage = nil }
            if sessionContext != nil { sessionContext = nil }
            return
        }
        if sessionCockpitSessionID != sessionID {
            sessionUsage = nil
            sessionContext = nil
            checkpoints = []
            restoreCheckpoints = []
            restoreCheckpointState = .idle
            checkpointDiff = nil
        }
        sessionCockpitSessionID = sessionID
        Task { @MainActor in
            let usage = try? await rpc.sessionUsage(sessionID: sessionID)
            let context = try? await rpc.sessionContextBreakdown(sessionID: sessionID)
            guard generation == sessionCockpitGeneration,
                sessionCockpitSessionID == sessionID,
                isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration),
                requestedSessionID != nil || conversationModel?.sessionID == sessionID
            else { return }
            if let usage {
                let parsed = Self.parseSessionUsage(usage)
                if sessionUsage != parsed { sessionUsage = parsed }
            }
            if let context {
                let parsed = Self.parseSessionContext(context)
                if sessionContext != parsed { sessionContext = parsed }
            }
            if usage != nil || context != nil {
                let state = refreshState(for: "session.cockpit")
                if !quiet || state?.lastSuccess == nil || state?.error != nil || state?.isStale == true
                    || state?.isRefreshing == true
                {
                    recordProjectionSuccess("session.cockpit")
                }
            }
        }
        refreshCheckpoints(sessionID: sessionID, quiet: quiet)
    }

    func refreshCheckpoints(
        sessionID: String? = nil,
        projectID requestedProjectID: String? = nil,
        selectionID requestedSelectionID: String? = nil,
        quiet: Bool = false
    ) {
        guard let rpc, let resolvedSessionID = sessionID ?? conversationModel?.sessionID, !resolvedSessionID.isEmpty
        else {
            checkpoints = []
            restoreCheckpoints = []
            restoreCheckpointState = .idle
            checkpointDiff = nil
            return
        }
        let generation = UUID()
        checkpointsGeneration = generation
        let bindingGeneration = clientBindingGeneration
        let clientIdentity = dockModel.map { ObjectIdentifier($0.controlRPCClient) }
        let showLoading = !quiet || isLoadingCheckpoints
        if !quiet { isLoadingCheckpoints = true }
        Task {
            defer {
                if showLoading, generation == checkpointsGeneration { isLoadingCheckpoints = false }
            }
            guard let result = try? await rpc.listRestoreCheckpoints(sessionID: resolvedSessionID),
                generation == checkpointsGeneration,
                isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration),
                sessionID != nil || conversationModel?.sessionID == resolvedSessionID
            else { return }
            let parsed = Self.parseCheckpoints(result)
            if checkpoints != parsed { checkpoints = parsed }
            let projectID = requestedProjectID ?? projectIDBySessionID[resolvedSessionID]
            let selectionID = requestedSelectionID ?? currentFocus?.sourceID
            let eligible = RestoreCheckpointEligibility.eligible(
                checkpoints.compactMap { row in
                    RestoreCheckpoint(
                        sessionID: resolvedSessionID,
                        projectID: projectID,
                        selectionID: selectionID,
                        hash: row.hash,
                        timestamp: row.timestamp,
                        message: row.message
                    )
                },
                sessionID: resolvedSessionID,
                projectID: projectID,
                selectionID: selectionID
            )
            if restoreCheckpoints != eligible { restoreCheckpoints = eligible }
            if checkpoints.isEmpty, checkpointDiff != nil { checkpointDiff = nil }
        }
    }

    func loadCheckpointDiff(_ checkpoint: HermesCheckpointSummary) {
        guard let rpc, let sessionID = conversationModel?.sessionID, !sessionID.isEmpty else { return }
        let generation = checkpointsGeneration
        Task {
            guard let result = try? await rpc.rollbackDiff(sessionID: sessionID, hash: checkpoint.hash),
                generation == checkpointsGeneration,
                let diff = result["diff"] as? String, diff.utf8.count <= 4_096
            else { return }
            checkpointDiff = diff
        }
    }

    func loadCheckpointDiff(_ checkpoint: RestoreCheckpoint) {
        guard let rpc, let sessionID = conversationModel?.sessionID ?? Optional(checkpoint.sessionID),
            !sessionID.isEmpty
        else {
            return
        }
        let generation = checkpointsGeneration
        Task {
            guard let result = try? await rpc.rollbackDiff(sessionID: sessionID, hash: checkpoint.hash),
                generation == checkpointsGeneration,
                let diff = result["diff"] as? String, diff.utf8.count <= 4_096
            else { return }
            checkpointDiff = diff
        }
    }

    func restoreCheckpoint(
        _ checkpoint: RestoreCheckpoint,
        projectID requestedProjectID: String? = nil,
        selectionID requestedSelectionID: String? = nil
    ) async -> Bool {
        guard let rpc, let sessionID = conversationModel?.sessionID ?? Optional(checkpoint.sessionID),
            !sessionID.isEmpty,
            conversationModel?.status != .working,
            RestoreCheckpointEligibility.isEligible(
                checkpoint,
                sessionID: sessionID,
                projectID: requestedProjectID ?? projectIDBySessionID[sessionID],
                selectionID: requestedSelectionID ?? currentFocus?.sourceID
            ),
            restoreCheckpointCoordinator.begin(checkpoint)
        else { return false }
        restoreCheckpointState = restoreCheckpointCoordinator.state
        do {
            let result = try await rpc.restoreCheckpoint(sessionID: sessionID, hash: checkpoint.hash)
            if result["success"] as? Bool == false {
                let message = Self.safeUserDiagnostic(
                    result["error"] as? String ?? "Hermes rejected the checkpoint restore.")
                restoreCheckpointCoordinator.fail(message)
                restoreCheckpointState = restoreCheckpointCoordinator.state
                lastError = message
                return false
            }
            restoreCheckpointCoordinator.succeed()
            restoreCheckpointState = restoreCheckpointCoordinator.state
            refreshCheckpoints(
                sessionID: sessionID,
                projectID: checkpoint.projectID,
                selectionID: checkpoint.selectionID
            )
            return true
        } catch {
            let message = HermesDiagnosticsService.safeSummary(Self.safeUserDiagnostic(error.localizedDescription))
            restoreCheckpointCoordinator.fail(message)
            restoreCheckpointState = restoreCheckpointCoordinator.state
            lastError = message
            return false
        }
    }

    func cancelRestoreCheckpoint() {
        restoreCheckpointCoordinator.cancel()
        restoreCheckpointState = restoreCheckpointCoordinator.state
    }

    func steerActiveSession(_ text: String) async -> SessionTextActionResult? {
        guard let dockModel = conversationModel,
            dockModel.status == .working,
            capabilityAvailable("rpc-sessions"),
            let rpc,
            let sessionID = dockModel.sessionID,
            !sessionID.isEmpty
        else { return nil }
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else { return nil }
        let actionID = sessionSteerActionID(sessionID)
        guard beginAction(actionID) else { return nil }
        defer { finishAction(actionID) }
        do {
            let result = try await rpc.steer(sessionID: sessionID, text: cleanText)
            guard dockModel.sessionID == sessionID else { return nil }
            guard let rawStatus = result["status"] as? String,
                let status = SessionTextActionStatus(rawValue: rawStatus.lowercased())
            else {
                reportActionError("Could not steer session", message: "Hermes returned an invalid steering response.")
                return nil
            }
            guard status == .queued || status == .rejected else {
                reportActionError("Could not steer session", message: "Hermes returned an invalid steering status.")
                return nil
            }
            let action = SessionTextActionResult(status: status, text: cleanText)
            if !action.wasAccepted {
                reportActionError("Could not steer session", message: "Hermes rejected the steering correction.")
            }
            return action
        } catch {
            reportActionError(
                "Could not steer session",
                message: HermesDiagnosticsService.safeSummary(Self.safeUserDiagnostic(error.localizedDescription)))
            return nil
        }
    }
}
