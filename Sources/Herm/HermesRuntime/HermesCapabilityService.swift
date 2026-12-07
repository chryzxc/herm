import Foundation

private final class CapabilityProbeResultBox: @unchecked Sendable {
    enum Outcome: Sendable {
        case completed([CapabilityState])
        case timedOut
    }

    private let lock = NSLock()
    private var continuation: CheckedContinuation<Outcome, Never>?
    private var result: Outcome?
    private var started = false
    private var startContinuation: CheckedContinuation<Void, Never>?

    func markStarted() {
        lock.lock()
        guard !started else {
            lock.unlock()
            return
        }
        started = true
        let continuation = startContinuation
        startContinuation = nil
        lock.unlock()
        continuation?.resume()
    }

    func waitUntilStarted() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if started {
                lock.unlock()
                continuation.resume()
            } else {
                startContinuation = continuation
                lock.unlock()
            }
        }
    }

    func wait() async -> Outcome {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let result {
                lock.unlock()
                continuation.resume(returning: result)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    @discardableResult
    func finish(_ result: Outcome) -> Bool {
        lock.lock()
        guard self.result == nil else {
            lock.unlock()
            return false
        }
        self.result = result
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: result)
        return true
    }

    var hasTimedOut: Bool {
        lock.lock()
        defer { lock.unlock() }
        if case .timedOut? = result { return true }
        return false
    }
}

@MainActor
final class HermesCapabilityService {
    private let probeTimeout: Duration

    private struct CacheKey: Hashable {
        let clientID: ObjectIdentifier
        let remindersAvailable: Bool
        let sessionID: String?
    }

    private struct ProbeSpec: @unchecked Sendable {
        let key: String
        let method: HermesFeatureIDs.ID
        let params: [String: Any]
    }

    private struct ProbeResponse: @unchecked Sendable {
        let value: [String: Any]?
    }

    private struct ClientBox: @unchecked Sendable {
        let client: HermesRPCClientProtocol
    }

    private struct CachedSnapshot {
        let client: HermesRPCClientProtocol
        let snapshot: CapabilitySnapshot
    }

    private var cachedSnapshots: [CacheKey: CachedSnapshot] = [:]
    private var latestPublishedSnapshots: [ObjectIdentifier: CachedSnapshot] = [:]
    private var probeGeneration = 0
    private var timedOutGenerations: Set<Int> = []
    private var activeProbe: Task<[CapabilityState], Never>?

    init(probeTimeout: Duration = .seconds(10)) {
        self.probeTimeout = probeTimeout
    }

    func invalidate() {
        activeProbe?.cancel()
        activeProbe = nil
        cachedSnapshots.removeAll()
        latestPublishedSnapshots.removeAll()
        timedOutGenerations.removeAll()
        probeGeneration += 1
    }

    func probe(
        client: HermesRPCClientProtocol,
        remindersAvailable: Bool,
        sessionID: String? = nil,
        forceRefresh: Bool = false,
        cacheMaxAge: TimeInterval? = nil
    ) async -> [CapabilityState] {
        let clientID = ObjectIdentifier(client)
        let activeSessionID = Self.normalizedSessionID(sessionID)
        let cacheKey = CacheKey(clientID: clientID, remindersAvailable: remindersAvailable, sessionID: activeSessionID)
        if !forceRefresh,
            let cached = cachedSnapshots[cacheKey],
            cached.client === client,
            cacheMaxAge.map({ (0..<$0).contains(Date().timeIntervalSince(cached.snapshot.generatedAt)) }) ?? true
        {
            return cached.snapshot.states
        }

        activeProbe?.cancel()
        probeGeneration += 1
        let generation = probeGeneration
        let timeout = probeTimeout
        // Do not race structured child tasks here: a task group waits for all
        // children before returning, so a transport that ignores cancellation
        // would make the timeout path wait forever. The protocol has no
        // cancellation API; cancellation is best-effort at the task boundary.
        let resultBox = CapabilityProbeResultBox()
        let worker = Task { @MainActor [weak self] in
            guard let self else {
                resultBox.finish(.completed([]))
                return [CapabilityState]()
            }
            let states = await self.probeBounded(
                client: client,
                remindersAvailable: remindersAvailable,
                sessionID: activeSessionID,
                cacheKey: cacheKey,
                generation: generation,
                resultBox: resultBox
            )
            resultBox.finish(.completed(states))
            return states
        }
        activeProbe = worker
        let timeoutTask = Task.detached { [resultBox, worker] in
            await resultBox.waitUntilStarted()
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            guard resultBox.finish(.timedOut) else { return }
            worker.cancel()
        }
        let outcome = await resultBox.wait()
        timeoutTask.cancel()
        switch outcome {
        case .timedOut:
            timedOutGenerations.insert(generation)
            worker.cancel()
            guard generation == probeGeneration else {
                return latestPublishedSnapshots[clientID]?.client === client
                    ? latestPublishedSnapshots[clientID]!.snapshot.states
                    : []
            }
            probeGeneration += 1
            let stale =
                cachedSnapshots[cacheKey]?.client === client
                ? Self.markStale(cachedSnapshots[cacheKey]!.snapshot.states)
                : []
            return stale
        case .completed(let states):
            if activeProbe == worker { activeProbe = nil }
            return states
        }
    }

    func cachedGlobalProbeDate(client: HermesRPCClientProtocol, remindersAvailable: Bool) -> Date? {
        let key = CacheKey(clientID: ObjectIdentifier(client), remindersAvailable: remindersAvailable, sessionID: nil)
        return cachedSnapshots[key]?.snapshot.generatedAt
    }

    static func activityCapability(available: Bool) -> CapabilityState {
        productionMetadata(
            CapabilityState(
                id: HermesFeatureIDs.ID.rpcActivity.rawValue,
                title: "Activity inspection",
                detail: available
                    ? "Process and activity inspection is available" : "process.list is unsupported or unavailable",
                isAvailable: available,
                recovery: available ? nil : "Upgrade Hermes to expose process activity to Herm."
            ))
    }

    private static func normalizedSessionID(_ sessionID: String?) -> String? {
        let normalized = sessionID?.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized?.isEmpty == false ? normalized : nil
    }

    private static func markStale(_ states: [CapabilityState]) -> [CapabilityState] {
        states.map { state in
            CapabilityState(
                id: state.id,
                title: state.title,
                detail: "Probe timed out; showing the last successful snapshot. \(state.detail)",
                isAvailable: state.isAvailable,
                recovery: state.recovery ?? "Reconnect Hermes and refresh Core.",
                recoveryCommand: state.recoveryCommand,
                source: state.source,
                access: state.access,
                availability: state.availability,
                category: state.category,
                provenance: state.provenance,
                probeState: state.probeState,
                accessClassification: state.accessClassification,
                isStale: true
            )
        }
    }

    private func probeBounded(
        client: HermesRPCClientProtocol,
        remindersAvailable: Bool,
        sessionID: String?,
        cacheKey: CacheKey,
        generation: Int,
        resultBox: CapabilityProbeResultBox
    ) async -> [CapabilityState] {
        guard generation == probeGeneration, !timedOutGenerations.contains(generation), !Task.isCancelled else {
            resultBox.markStarted()
            return []
        }
        let specs: [(String, HermesFeatureIDs.ID, [String: Any])] =
            [
                ("session", HermesFeatureIDs.ID.sessionActiveList, [:]),
                // Fast and in-process: whether prompts carry Herm's rules inline (`HermPlugin`) must not wait
                // behind the shell probes, which a loaded machine can push past the batch timeout.
                ("plugins", HermesFeatureIDs.ID.pluginsList, [:]),
                // The roster RPC is fast and read-only; probing it before the
                // slow shell.exec probes keeps it inside the batch's bounded
                // timeout instead of starving at the end of the serial queue.
                // Kanban backs the primary Control/Activity projection. Probe it
                // before the long tail of optional shell integrations so the
                // bounded capability pass cannot time out before reaching it.
                ("kanban", HermesFeatureIDs.ID.shellExec, ["command": "hermes kanban list --help"]),
                // Every other Kanban command is probed in one parallel shell call. Run one by one, their
                // 1.5s starts pushed the action capabilities past the sweep's timeout, so a working
                // Hermes showed "No actions available" and a disabled New task.
                ("kanbanHelp", HermesFeatureIDs.ID.shellExec, ["command": Self.kanbanHelpScript]),
                ("profiles", HermesFeatureIDs.ID.profilesList, ["limit": 100]),
                ("scheduling", HermesFeatureIDs.ID.cronManage, ["action": "list"]),
                ("projects", HermesFeatureIDs.ID.projectsTree, [:]), ("tools", HermesFeatureIDs.ID.toolsList, [:]),
                ("config", HermesFeatureIDs.ID.configShow, [:]),
                ("version", HermesFeatureIDs.ID.shellExec, ["command": "hermes --version"]),
                ("skills", HermesFeatureIDs.ID.shellExec, ["command": "hermes skills list --enabled-only"]),
                ("notes", HermesFeatureIDs.ID.shellExec, ["command": "memo --version"]),
                ("email", HermesFeatureIDs.ID.shellExec, ["command": "himalaya --version"]),
                ("messaging", HermesFeatureIDs.ID.shellExec, ["command": "imsg --version"]),
                ("mcp", HermesFeatureIDs.ID.shellExec, ["command": "hermes mcp list"]),
                ("cronRunNow", HermesFeatureIDs.ID.shellExec, ["command": "hermes cron run --help"]),
                ("cronEdit", HermesFeatureIDs.ID.shellExec, ["command": "hermes cron edit --help"]),
                ("mcpTest", HermesFeatureIDs.ID.shellExec, ["command": "hermes mcp test --help"]),
                ("diagnosticsStatus", HermesFeatureIDs.ID.shellExec, ["command": "hermes status --help"]),
                ("monitoringStatus", HermesFeatureIDs.ID.shellExec, ["command": "hermes monitoring status --help"]),
                ("checkpointStatus", HermesFeatureIDs.ID.shellExec, ["command": "hermes checkpoints status --help"]),
                ("hooksList", HermesFeatureIDs.ID.shellExec, ["command": "hermes hooks list --help"]),
                ("journey", HermesFeatureIDs.ID.shellExec, ["command": "hermes journey --help"]),
                ("sessionStats", HermesFeatureIDs.ID.shellExec, ["command": "hermes sessions stats --help"]),
                ("memoryStatus", HermesFeatureIDs.ID.shellExec, ["command": "hermes memory status --help"]),
            ] + (sessionID.map { [("activity", HermesFeatureIDs.ID.processList, ["session_id": $0])] } ?? [])
        let results = await requestBatch(
            client,
            specs: specs.map { ProbeSpec(key: $0.0, method: $0.1, params: $0.2) },
            generation: generation,
            resultBox: resultBox,
            // Keep the sweep serial. A timed-out transport is allowed to
            // ignore cancellation, so parallel replacement requests would
            // let overlapping generations exceed the bounded request budget.
            limit: 1,
            onFirstRequest: { resultBox.markStarted() }
        )
        let sessionRPC = results["session"] ?? nil
        let schedulingRPC = results["scheduling"] ?? nil
        let activityRPC = results["activity"] ?? nil
        let projectsRPC = results["projects"] ?? nil
        let toolResult = results["tools"] ?? nil
        let pluginResult = results["plugins"] ?? nil
        HermPlugin.note(pluginResult)
        let configResult = results["config"] ?? nil
        let versionResult = results["version"] ?? nil
        let skillsResult = results["skills"] ?? nil
        let kanbanResult = results["kanban"] ?? nil
        let kanbanHelp = Self.parseKanbanHelp(results["kanbanHelp"] ?? nil)
        let kanbanDetails = kanbanHelp["show"]
        let kanbanRuns = kanbanHelp["runs"]
        let kanbanStats = kanbanHelp["stats"]
        let kanbanAssignees = kanbanHelp["assignees"]
        let kanbanBoards = kanbanHelp["boards_list"]
        let kanbanBoardCreate = kanbanHelp["boards_create"]
        let kanbanComplete = kanbanHelp["complete"]
        let kanbanBlock = kanbanHelp["block"]
        let kanbanUnblock = kanbanHelp["unblock"]
        let kanbanArchive = kanbanHelp["archive"]
        let kanbanComment = kanbanHelp["comment"]
        let kanbanSchedule = kanbanHelp["schedule"]
        let kanbanAssign = kanbanHelp["assign"]
        let kanbanReassign = kanbanHelp["reassign"]
        let kanbanPromote = kanbanHelp["promote"]
        let kanbanReclaim = kanbanHelp["reclaim"]
        let notesResult = results["notes"] ?? nil
        let emailResult = results["email"] ?? nil
        let imessageResult = results["messaging"] ?? nil
        let mcpResult = results["mcp"] ?? nil
        let cronRunNow = results["cronRunNow"] ?? nil
        let cronEdit = results["cronEdit"] ?? nil
        let mcpTest = results["mcpTest"] ?? nil
        let diagnosticsStatus = results["diagnosticsStatus"] ?? nil
        let monitoringStatus = results["monitoringStatus"] ?? nil
        let checkpointStatus = results["checkpointStatus"] ?? nil
        let hooksList = results["hooksList"] ?? nil
        let journey = results["journey"] ?? nil
        let sessionStats = results["sessionStats"] ?? nil
        let memoryStatus = results["memoryStatus"] ?? nil
        let profilesResult = results["profiles"] ?? nil
        let notesAvailable = Self.shellResultSucceeded(notesResult)
        let skillsAvailable = Self.shellResultSucceeded(skillsResult)
        let versionOutput = (versionResult?["stdout"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let emailAvailable = Self.shellResultSucceeded(emailResult)
        let messagingAvailable = Self.shellResultSucceeded(imessageResult)
        let mcpAvailable = Self.shellResultSucceeded(mcpResult)
        let kanbanAvailable =
            Self.shellResultSucceeded(kanbanResult)
            && ((kanbanResult?["stdout"] as? String)?.localizedCaseInsensitiveContains("--json") == true)
        let mcpOutput = (mcpResult?["stdout"] as? String) ?? ""
        let hasMCPServers = mcpAvailable && !mcpOutput.localizedCaseInsensitiveContains("No MCP servers configured")
        let version =
            (configResult?["version"] as? String)
            ?? (configResult?["hermes_version"] as? String)
            ?? (Self.shellResultSucceeded(versionResult) ? versionOutput : nil)

        let rawStates: [CapabilityState] = [
            CapabilityState(
                id: HermesFeatureIDs.ID.gateway.rawValue,
                title: "Hermes gateway",
                detail: configResult == nil ? "Gateway health is unavailable" : "Gateway is responding",
                isAvailable: configResult != nil,
                recovery: configResult == nil ? "Reconnect Hermes and refresh Core." : nil,
                recoveryCommand: configResult == nil ? "hermes gateway start" : nil
            ),
            CapabilityState(
                id: HermesFeatureIDs.ID.bots.rawValue,
                title: "Hermes Bots",
                detail: profilesResult == nil
                    ? "profiles.list is unsupported or unavailable" : "Hermes profile roster is available",
                isAvailable: profilesResult != nil,
                recovery: profilesResult == nil ? "Upgrade Hermes to enable Bot Mode." : nil
            ),
            CapabilityState(
                id: HermesFeatureIDs.ID.hermesVersion.rawValue,
                title: "Hermes version",
                detail: version ?? "Version information is unavailable",
                isAvailable: version != nil,
                recovery: version == nil ? "Update Hermes manually if a newer version is required." : nil,
                recoveryCommand: version == nil ? "hermes update" : nil,
                source: .cli,
                access: .externalSetup
            ),
            CapabilityState(
                id: HermesFeatureIDs.ID.rpcSessions.rawValue,
                title: "Session control",
                detail: sessionRPC == nil
                    ? "session.active_list is unsupported or unavailable"
                    : "Session listing and activation RPCs are available",
                isAvailable: sessionRPC != nil,
                recovery: sessionRPC == nil ? "Upgrade Hermes or use Ask to manage sessions through the agent." : nil
            ),
            CapabilityState(
                id: HermesFeatureIDs.ID.rpcScheduling.rawValue,
                title: "Cron control",
                detail: schedulingRPC == nil
                    ? "cron.manage is unsupported or unavailable" : "Cron listing and controls are available",
                isAvailable: schedulingRPC != nil,
                recovery: schedulingRPC == nil ? "Upgrade Hermes or manage scheduled work through the Hermes CLI." : nil
            ),
            Self.activityCapability(available: activityRPC != nil),
            CapabilityState(
                id: HermesFeatureIDs.ID.rpcProjects.rawValue,
                title: "Project control",
                detail: projectsRPC == nil
                    ? "projects.tree is unsupported or unavailable" : "Project and repository context is available",
                isAvailable: projectsRPC != nil,
                recovery: projectsRPC == nil ? "Upgrade Hermes or open project context through Ask." : nil
            ),
            CapabilityState(
                id: HermesFeatureIDs.ID.reminders.rawValue,
                title: "Apple Reminders",
                detail: remindersAvailable ? "Connected through remindctl" : "remindctl is unavailable or unauthorized",
                isAvailable: remindersAvailable,
                recovery: remindersAvailable ? nil : "Install remindctl and authorize Reminders access.",
                source: .external,
                access: .externalSetup,
                availability: remindersAvailable ? .available : .unavailable
            ),
            CapabilityState(
                id: HermesFeatureIDs.ID.notes.rawValue,
                title: "Apple Notes",
                detail: notesAvailable
                    ? "Available through memo and the Hermes apple-notes skill" : "memo is unavailable or unauthorized",
                isAvailable: notesAvailable,
                recovery: notesAvailable ? nil : "Install memo and authorize Notes access.",
                recoveryCommand: notesAvailable
                    ? nil : "brew tap antoniorodr/memo && brew install antoniorodr/memo/memo",
                source: .external,
                access: .externalSetup,
                availability: notesAvailable ? .available : .unavailable
            ),
            CapabilityState(
                id: HermesFeatureIDs.ID.tools.rawValue,
                title: "Hermes tools",
                detail: toolResult == nil ? "Tool catalogue is unavailable" : "Tool catalogue available",
                isAvailable: toolResult != nil,
                recovery: toolResult == nil ? "This Hermes version may not support tools.list." : nil
            ),
            CapabilityState(
                id: HermesFeatureIDs.ID.plugins.rawValue,
                title: "Hermes plugins",
                detail: pluginResult == nil ? "Plugin catalogue is unavailable" : "Plugin catalogue available",
                isAvailable: pluginResult != nil,
                recovery: pluginResult == nil ? "This Hermes version may not support plugins.list." : nil
            ),
            CapabilityState(
                id: HermesFeatureIDs.ID.skills.rawValue,
                title: "Hermes skills",
                detail: skillsAvailable ? "Enabled skills catalogue available" : "Skills catalogue is unavailable",
                isAvailable: skillsAvailable,
                recovery: skillsAvailable ? nil : "This Hermes installation may not support skills listing.",
                source: .cli
            ),
            CapabilityState(
                id: HermesFeatureIDs.ID.calendar.rawValue,
                title: "Calendar",
                detail: "No Hermes Calendar provider is configured",
                isAvailable: false,
                recovery: "Calendar integration is planned for a future provider.",
                source: .external,
                access: .externalSetup,
                availability: .unavailable
            ),
            CapabilityState(
                id: HermesFeatureIDs.ID.messaging.rawValue,
                title: "Messaging",
                detail: messagingAvailable
                    ? "iMessage CLI is available through Hermes" : "imsg is unavailable or unauthorized",
                isAvailable: messagingAvailable,
                recovery: messagingAvailable ? nil : "Install imsg and grant Messages access.",
                recoveryCommand: messagingAvailable ? nil : "brew install steipete/tap/imsg",
                source: .external,
                access: .externalSetup,
                availability: messagingAvailable ? .available : .unavailable
            ),
            CapabilityState(
                id: HermesFeatureIDs.ID.email.rawValue,
                title: "Email",
                detail: emailAvailable
                    ? "Email CLI is available through Hermes" : "himalaya is unavailable or unconfigured",
                isAvailable: emailAvailable,
                recovery: emailAvailable ? nil : "Install and configure himalaya before enabling email actions.",
                recoveryCommand: emailAvailable ? nil : "brew install himalaya",
                source: .external,
                access: .externalSetup,
                availability: emailAvailable ? .available : .unavailable
            ),
            CapabilityState(
                id: HermesFeatureIDs.ID.kanban.rawValue,
                title: "Hermes Kanban",
                detail: kanbanAvailable
                    ? "Kanban CLI is available through Hermes shell; desktop RPC is unavailable"
                    : "Kanban CLI is unavailable",
                isAvailable: kanbanAvailable,
                recovery: kanbanAvailable
                    ? "Use Hermes Kanban prompts for actions; Herm does not duplicate the board."
                    : "Install or enable Hermes Kanban before using Kanban actions.",
                source: .cli,
                access: .confirmedMutation
            ),
            CapabilityState(
                id: HermesFeatureIDs.ID.mcp.rawValue,
                title: "Third-party MCP",
                detail: !mcpAvailable
                    ? "MCP configuration is unavailable"
                    : (hasMCPServers
                        ? "Configured MCP servers are available through Hermes" : "No MCP servers are configured"),
                isAvailable: hasMCPServers,
                recovery: !mcpAvailable
                    ? "Reconnect Hermes and configure MCP servers there."
                    : (hasMCPServers ? nil : "Configure an MCP server in Hermes before using third-party actions."),
                source: .external,
                access: .externalSetup,
                availability: !mcpAvailable || !hasMCPServers ? .unavailable : .available
            ),
            cliCapability(
                id: HermesFeatureIDs.ID.kanbanTaskDetails.rawValue,
                title: "Kanban task details",
                commandResult: kanbanDetails,
                recovery: "This Hermes version does not expose JSON Kanban task details.",
                access: .readOnly
            ),
            cliCapability(
                id: HermesFeatureIDs.ID.kanbanTaskRuns.rawValue,
                title: "Kanban task runs",
                commandResult: kanbanRuns,
                recovery: "This Hermes version does not expose Kanban run history.",
                access: .readOnly
            ),
            cliCapability(
                id: HermesFeatureIDs.ID.kanbanStats.rawValue,
                title: "Kanban statistics",
                commandResult: kanbanStats,
                recovery: "This Hermes version does not expose Kanban statistics.",
                access: .readOnly
            ),
            cliCapability(
                id: HermesFeatureIDs.ID.kanbanFilters.rawValue,
                title: "Kanban list filters",
                commandResult: kanbanResult,
                recovery: "This Hermes version does not expose the filters used by Herm.",
                access: .readOnly,
                requiredHelpTerms: ["--status", "--assignee", "--mine", "--session", "--sort", "--json"]
            ),
            cliCapability(
                id: HermesFeatureIDs.ID.kanbanAssignees.rawValue,
                title: "Kanban assignee directory",
                commandResult: kanbanAssignees,
                recovery: "This Hermes version does not expose JSON Kanban assignees.",
                access: .readOnly,
                requiredHelpTerms: ["--json"]
            ),
            cliCapability(
                id: HermesFeatureIDs.ID.kanbanBoards.rawValue,
                title: "Kanban board directory",
                commandResult: kanbanBoards,
                recovery: "This Hermes version does not expose JSON Kanban board listing.",
                access: .readOnly,
                requiredHelpTerms: ["list", "--json"]
            ),
            cliCapability(
                id: HermesFeatureIDs.ID.kanbanBoardCreate.rawValue, title: "Create Kanban board",
                commandResult: kanbanBoardCreate,
                recovery: "This Hermes version does not expose Kanban board creation.", access: .confirmedMutation,
                requiredHelpTerms: ["slug", "--name"]),
            cliCapability(
                id: HermesFeatureIDs.ID.kanbanComplete.rawValue, title: "Complete Kanban task",
                commandResult: kanbanComplete, recovery: "This Hermes version does not expose Kanban completion.",
                access: .confirmedMutation, requiredHelpTerms: ["task_id", "--summary"]),
            cliCapability(
                id: HermesFeatureIDs.ID.kanbanBlock.rawValue, title: "Block Kanban task", commandResult: kanbanBlock,
                recovery: "This Hermes version does not expose Kanban blocking.", access: .confirmedMutation,
                requiredHelpTerms: ["task_id", "reason"]),
            kanbanUnblockCapability(kanbanUnblock),
            cliCapability(
                id: HermesFeatureIDs.ID.kanbanArchive.rawValue, title: "Archive Kanban task",
                commandResult: kanbanArchive, recovery: "This Hermes version does not expose Kanban archiving.",
                access: .confirmedMutation, requiredHelpTerms: ["task_id"]),
            cliCapability(
                id: HermesFeatureIDs.ID.kanbanComment.rawValue, title: "Comment on Kanban task",
                commandResult: kanbanComment, recovery: "This Hermes version does not expose Kanban comments.",
                access: .confirmedMutation, requiredHelpTerms: ["task_id", "text"]),
            cliCapability(
                id: HermesFeatureIDs.ID.kanbanSchedule.rawValue, title: "Schedule Kanban task",
                commandResult: kanbanSchedule, recovery: "This Hermes version does not expose Kanban scheduling.",
                access: .confirmedMutation, requiredHelpTerms: ["task_id", "reason"]),
            cliCapability(
                id: HermesFeatureIDs.ID.kanbanAssign.rawValue, title: "Assign Kanban task", commandResult: kanbanAssign,
                recovery: "This Hermes version does not expose Kanban assignment.", access: .confirmedMutation,
                requiredHelpTerms: ["task_id", "profile"]),
            cliCapability(
                id: HermesFeatureIDs.ID.kanbanReassign.rawValue, title: "Reassign Kanban task",
                commandResult: kanbanReassign, recovery: "This Hermes version does not expose Kanban reassignment.",
                access: .confirmedMutation, requiredHelpTerms: ["task_id", "profile"]),
            cliCapability(
                id: HermesFeatureIDs.ID.kanbanReassignReclaim.rawValue, title: "Reassign and reclaim Kanban task",
                commandResult: kanbanReassign, recovery: "This Hermes version cannot reclaim on reassignment.",
                access: .confirmedMutation, requiredHelpTerms: ["task_id", "profile", "--reclaim"]),
            cliCapability(
                id: HermesFeatureIDs.ID.kanbanPromote.rawValue, title: "Promote Kanban task",
                commandResult: kanbanPromote, recovery: "This Hermes version does not expose Kanban promotion.",
                access: .confirmedMutation, requiredHelpTerms: ["task_id", "reason"]),
            cliCapability(
                id: HermesFeatureIDs.ID.kanbanReclaim.rawValue, title: "Reclaim Kanban task",
                commandResult: kanbanReclaim, recovery: "This Hermes version does not expose Kanban reclaim.",
                access: .confirmedMutation, requiredHelpTerms: ["task_id", "--reason"]),
            cliCapability(
                id: HermesFeatureIDs.ID.cronRunNow.rawValue,
                title: "Run scheduled job now",
                commandResult: cronRunNow,
                recovery: "This Hermes version does not expose confirmed cron run-now support.",
                access: .confirmedMutation,
                requiredHelpTerms: ["job_id"]
            ),
            cliCapability(
                id: HermesFeatureIDs.ID.cronEdit.rawValue,
                title: "Edit scheduled job",
                commandResult: cronEdit,
                recovery: "This Hermes version does not expose scheduled-job editing.",
                access: .confirmedMutation,
                requiredHelpTerms: ["job_id", "--schedule", "--prompt", "--name"]
            ),
            cliCapability(
                id: HermesFeatureIDs.ID.mcpTest.rawValue,
                title: "Test MCP connection",
                commandResult: mcpTest,
                recovery: "This Hermes version does not expose MCP connection testing.",
                access: .readOnly
            ),
            cliCapability(
                id: HermesFeatureIDs.ID.diagnosticsStatus.rawValue,
                title: "Hermes health diagnostics",
                commandResult: diagnosticsStatus,
                recovery: "This Hermes version does not expose status diagnostics.",
                access: .readOnly
            ),
            cliCapability(
                id: HermesFeatureIDs.ID.diagnosticsMonitoring.rawValue,
                title: "Gateway monitoring status",
                commandResult: monitoringStatus,
                recovery: "This Hermes version does not expose monitoring status.",
                access: .readOnly
            ),
            cliCapability(
                id: HermesFeatureIDs.ID.diagnosticsCheckpoints.rawValue,
                title: "Checkpoint storage status",
                commandResult: checkpointStatus,
                recovery: "This Hermes version does not expose checkpoint status.",
                access: .readOnly
            ),
            cliCapability(
                id: HermesFeatureIDs.ID.diagnosticsHooks.rawValue,
                title: "Shell hook status",
                commandResult: hooksList,
                recovery: "This Hermes version does not expose shell hook status.",
                access: .readOnly
            ),
            cliCapability(
                id: HermesFeatureIDs.ID.journeyTimeline.rawValue,
                title: "Hermes journey timeline",
                commandResult: journey,
                recovery: "This Hermes version does not expose the Journey timeline.",
                access: .readOnly,
                requiredHelpTerms: ["--json"]
            ),
            cliCapability(
                id: HermesFeatureIDs.ID.sessionsStats.rawValue,
                title: "Session store statistics",
                commandResult: sessionStats,
                recovery: "This Hermes version does not expose session-store statistics.",
                access: .readOnly
            ),
            cliCapability(
                id: HermesFeatureIDs.ID.memoryStatus.rawValue,
                title: "Memory health",
                commandResult: memoryStatus,
                recovery: "This Hermes version does not expose memory health status.",
                access: .readOnly
            ),
        ]

        let states = (rawStates + kanbanCreationCapabilities(kanbanHelp)).map(Self.productionMetadata)
        guard generation == probeGeneration, !timedOutGenerations.contains(generation), !Task.isCancelled else {
            return latestPublishedSnapshots[ObjectIdentifier(client)]?.client === client
                ? latestPublishedSnapshots[ObjectIdentifier(client)]!.snapshot.states
                : []
        }
        let snapshot = CapabilitySnapshot(states: states, generatedAt: Date())
        let cachedSnapshot = CachedSnapshot(client: client, snapshot: snapshot)
        cachedSnapshots[cacheKey] = cachedSnapshot
        latestPublishedSnapshots[ObjectIdentifier(client)] = cachedSnapshot
        return states
    }

    private func requestBatch(
        _ client: HermesRPCClientProtocol,
        specs: [ProbeSpec],
        generation: Int,
        resultBox: CapabilityProbeResultBox,
        limit: Int,
        onFirstRequest: @escaping @MainActor () -> Void
    ) async -> [String: [String: Any]?] {
        await withTaskGroup(of: (String, ProbeResponse).self, returning: [String: [String: Any]?].self) { group in
            let boxedClient = ClientBox(client: client)
            var iterator = specs.makeIterator()
            var results: [String: [String: Any]?] = [:]
            var inFlight = 0
            func add(_ spec: ProbeSpec) {
                inFlight += 1
                group.addTask {
                    guard !Task.isCancelled else { return (spec.key, ProbeResponse(value: nil)) }
                    await onFirstRequest()
                    let response = await self.requestResponse(boxedClient.client, spec: spec)
                    return (spec.key, response)
                }
            }
            // Start exactly one request. Besides avoiding an unnecessary
            // burst when a transport is unavailable, this lets a newer probe
            // supersede a stalled one before it schedules the remainder.
            if let spec = iterator.next() { add(spec) }
            while let result = await group.next() {
                inFlight -= 1
                results[result.0] = result.1.value
                // A timeout cancels the parent probe while a non-cooperative
                // transport may still be completing its current request. Do
                // not start the remainder of the serial capability sweep
                // after that cancellation; it would starve the next refresh
                // and could later overwrite its cache boundary.
                guard generation == probeGeneration,
                    !timedOutGenerations.contains(generation),
                    !resultBox.hasTimedOut,
                    !Task.isCancelled
                else {
                    group.cancelAll()
                    break
                }
                // Once the first request has completed, maintain the bounded
                // pipeline for the remaining low-cost capability probes.
                while inFlight < limit {
                    if let spec = iterator.next() { add(spec) } else { break }
                }
            }
            return results
        }
    }

    /// Verify the canonical plugin keys and statuses through the installed RPC contract.
    /// A missing or malformed inventory must never enable onboarding mutations.
    func probeOnboardingPlugins(client: HermesRPCClientProtocol) async throws -> [WorkflowPlugin] {
        try await HermesWorkflowRPC(client: client, profileID: nil).plugins()
    }

    /// An on-demand, profile-scoped read probe. Never probe writes or load credential metadata globally.
    func probeVault(service: HermesVaultService) async throws -> (
        items: [HermesVaultItem], sources: [HermesVaultSource]
    ) {
        try await service.inventory()
    }

    func probeSubagentRouting(service: HermesSubagentService) async throws -> HermesSubagentRouting {
        try await service.routing()
    }

    func probeProfileDeletion(client: HermesRPCClientProtocol) async -> Bool {
        let result = try? await HermesCLIAdapter(rpc: HermesControlRPC(client: client)).profileDeleteHelp()
        return cliCapability(
            id: "profiles.delete", title: "Delete Bot",
            commandResult: result.map { ["stdout": $0.stdout, "code": $0.succeeded ? 0 : 1] },
            recovery: "Bot deletion requires Hermes profile delete support.",
            access: .confirmedMutation, requiredHelpTerms: ["profile_name", "--yes", "delete"]
        ).isAvailable
    }

    /// Tasks verifies its write flags without waiting for unrelated probes.
    func probeKanbanCreation(rpc: HermesControlRPC) async throws -> [CapabilityState] {
        let root = try await rpc.runCommand(HermesCLICommand(["hermes", "kanban", "--help"]))
        try Task.checkCancellation()
        let create = try await rpc.runCommand(HermesCLICommand(["hermes", "kanban", "create", "--help"]))
        var states = kanbanCreationCapabilities([
            "root": Self.tokenizedHelp(root), "create": Self.tokenizedHelp(create),
        ])
        let assignmentChecks: [(String, HermesFeatureIDs.ID, String, [String])] = [
            ("assign", .kanbanAssign, "Assign Kanban task", ["task_id", "profile"]),
            (
                "reassign", .kanbanReassignReclaim, "Reassign and reclaim Kanban task",
                ["task_id", "profile", "--reclaim"]
            ),
        ]
        for (command, id, title, terms) in assignmentChecks {
            try Task.checkCancellation()
            // A failed transport read does not discard the verified creation flags or prior assignment evidence.
            guard let help = try? await rpc.runCommand(HermesCLICommand(["hermes", "kanban", command, "--help"]))
            else { continue }
            states.append(
                cliCapability(
                    id: id.rawValue, title: title, commandResult: Self.tokenizedHelp(help),
                    recovery: "This Hermes version does not expose the options needed to \(command) tasks.",
                    access: .confirmedMutation, requiredHelpTerms: terms))
        }
        try Task.checkCancellation()
        if let unblock = try? await rpc.runCommand(HermesCLICommand(["hermes", "kanban", "unblock", "--help"])) {
            states.append(kanbanUnblockCapability(Self.tokenizedHelp(unblock)))
        }
        try Task.checkCancellation()
        return states.map(Self.productionMetadata)
    }

    private func kanbanUnblockCapability(_ help: [String: Any]?) -> CapabilityState {
        let tokens = help?["helpTokens"] as? Set<String>
        let taskArgument = tokens?.contains("task_ids") == true ? "task_ids" : "task_id"
        return cliCapability(
            id: HermesFeatureIDs.ID.kanbanUnblock.rawValue, title: "Unblock Kanban task",
            commandResult: help, recovery: "This Hermes version does not expose Kanban unblocking.",
            access: .confirmedMutation, requiredHelpTerms: [taskArgument, "--reason"])
    }

    private static func tokenizedHelp(_ response: [String: Any]) -> [String: Any] {
        var result = response
        let stdout = response["stdout"] as? String ?? ""
        let words = stdout.prefix(64 * 1_024).lowercased().split {
            !($0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_"))
        }
        result["helpTokens"] = Set(words.map(String.init))
        return result
    }

    static func replacingCapabilities(_ current: [CapabilityState], with updates: [CapabilityState])
        -> [CapabilityState]
    {
        let ids = Set(updates.map(\.id))
        return current.filter { !ids.contains($0.id) } + updates
    }

    private func kanbanCreationCapabilities(_ help: [String: [String: Any]]) -> [CapabilityState] {
        let kanbanCreate = help["create"]
        return [
            cliCapability(
                id: HermesFeatureIDs.ID.kanbanCreate.rawValue, title: "Create Kanban task", commandResult: kanbanCreate,
                recovery: "This Hermes version does not expose Kanban task creation.", access: .confirmedMutation,
                requiredHelpTerms: ["title", "--json"]),
            cliCapability(
                id: HermesFeatureIDs.ID.kanbanBoardArgument.rawValue, title: "Choose Kanban board",
                commandResult: help["root"], recovery: "This Hermes version cannot pin the Kanban board.",
                access: .confirmedMutation, requiredHelpTerms: ["--board"]),
            kanbanCreateCapability(.kanbanCreateBody, "Task description", kanbanCreate, ["--body"]),
            kanbanCreateCapability(.kanbanCreateProject, "Task project", kanbanCreate, ["--project"]),
            kanbanCreateCapability(.kanbanCreateParent, "Parent task", kanbanCreate, ["--parent"]),
            kanbanCreateCapability(.kanbanCreateAssignee, "Task assignee", kanbanCreate, ["--assignee"]),
            kanbanCreateCapability(.kanbanCreateIdempotency, "Task retry key", kanbanCreate, ["--idempotency-key"]),
            kanbanCreateCapability(
                .kanbanCreatePark, "Park new task", kanbanCreate, ["--initial-status", "blocked", "--created-by"]),
        ]
    }

    private func kanbanCreateCapability(
        _ id: HermesFeatureIDs.ID, _ title: String, _ result: [String: Any]?, _ terms: [String]
    ) -> CapabilityState {
        cliCapability(
            id: id.rawValue, title: title, commandResult: result,
            recovery: "This Hermes version does not support this task creation option.",
            access: .confirmedMutation, requiredHelpTerms: ["title", "--json"] + terms)
    }

    private func cliCapability(
        id: String,
        title: String,
        commandResult: [String: Any]?,
        recovery: String,
        access: CapabilityAccess,
        requiredHelpTerms: [String] = []
    ) -> CapabilityState {
        let help = (commandResult?["stdout"] as? String)?.lowercased() ?? ""
        let tokens = commandResult?["helpTokens"] as? Set<String>
        let available =
            Self.shellResultSucceeded(commandResult)
            && requiredHelpTerms.allSatisfy { term in
                tokens?.contains(term.lowercased()) ?? help.contains(term.lowercased())
            }
        return CapabilityState(
            id: id,
            title: title,
            detail: available ? "Supported by the installed Hermes CLI" : recovery,
            isAvailable: available,
            recovery: available ? nil : recovery,
            source: .cli,
            access: access,
            availability: available ? .available : .unsupported
        )
    }

    @MainActor
    private func requestResponse(_ client: HermesRPCClientProtocol, spec: ProbeSpec) async -> ProbeResponse {
        guard let rawValue = try? await client.request(spec.method.rawValue, params: spec.params) else {
            return ProbeResponse(value: nil)
        }
        let value =
            spec.method == .shellExec
            ? HermesControlRPC.normalizedShellResult(rawValue)
            : rawValue
        guard
            !Task.isCancelled,
            !value.isEmpty,
            value["error"] == nil
        else { return ProbeResponse(value: nil) }
        return ProbeResponse(value: value)
    }

    private func request(_ client: HermesRPCClientProtocol, method: String, params: [String: Any] = [:]) async
        -> [String: Any]?
    {
        guard !Task.isCancelled else { return nil }
        guard let result = try? await client.request(method, params: params),
            !Task.isCancelled,
            !result.isEmpty,
            result["error"] == nil
        else { return nil }
        return result
    }

    private static func productionMetadata(_ state: CapabilityState) -> CapabilityState {
        CapabilityState(
            id: state.id,
            title: state.title,
            detail: state.detail,
            isAvailable: state.isAvailable,
            recovery: state.recovery,
            recoveryCommand: state.recoveryCommand,
            source: state.source,
            access: state.access,
            availability: state.availability,
            category: state.category,
            probeState: state.isAvailable ? .verified : state.probeState,
            isStale: state.isStale
        )
    }

    private static let kanbanHelpCommands: [(key: String, args: String, terms: String)] = [
        ("root", "", "--board"), ("show", "show", "task_id --json"), ("runs", "runs", "task_id --json"),
        ("stats", "stats", "--json"), ("assignees", "assignees", "--json"),
        ("boards_list", "boards list", "list --json"), ("boards_create", "boards create", "slug --name"),
        (
            "create", "create",
            "title --json --body --project --parent --assignee --idempotency-key --initial-status blocked --created-by"
        ),
        ("complete", "complete", "task_id --summary"), ("block", "block", "task_id reason"),
        ("unblock", "unblock", "task_id task_ids --reason"), ("archive", "archive", "task_id"),
        ("comment", "comment", "task_id text"), ("schedule", "schedule", "task_id reason"),
        ("assign", "assign", "task_id profile"), ("reassign", "reassign", "task_id profile --reclaim"),
        ("promote", "promote", "task_id reason"), ("reclaim", "reclaim", "task_id --reason"),
    ]

    static let kanbanHelpScript: String = {
        let starts = kanbanHelpCommands.map { "r \($0.key) '\($0.terms)' \($0.args);" }.joined(separator: " ")
        let keys = kanbanHelpCommands.map(\.key).joined(separator: " ")
        return #"""
            d=$(mktemp -d) || exit 1
            trap 'rm -rf "$d"' EXIT
            r() { k=$1; t=$2; shift; (
                h=$(hermes kanban "$@" --help 2>&1); rc=$?
                printf '@@KANBAN %s %s' "$k" "$rc" >"$d/$k"
                printf '%s\n' "$h" | awk -v terms="$t" '
                    { n=split(tolower($0), a, /[^a-z0-9_-]+/); for(i=1;i<=n;i++) seen[a[i]]=1 }
                    END { n=split(terms, a, " "); for(i=1;i<=n;i++) if(seen[a[i]]) printf " %s", a[i] }
                ' >>"$d/$k" || exit 1
                printf ' @@END\n' >>"$d/$k"
            ) & }
            \#(starts) wait; for k in \#(keys); do cat "$d/$k" || exit 1; done
            """#
    }()

    /// Splits the parallel help probe into one shell-style result per command. A command that never
    /// reported, or a probe that failed, yields no entry, so its capability stays unavailable.
    static func parseKanbanHelp(_ result: [String: Any]?) -> [String: [String: Any]] {
        guard shellResultSucceeded(result), let output = result?["stdout"] as? String else { return [:] }
        guard output.utf8.count < 4096 else { return [:] }
        let expected = Dictionary(
            uniqueKeysWithValues: kanbanHelpCommands.map {
                ($0.key, Set($0.terms.split(separator: " ").map(String.init)))
            })
        var sections: [String: [String: Any]] = [:]
        var seen: Set<String> = []
        for line in output.split(separator: "\n") {
            let fields = line.split(separator: " ").map(String.init)
            guard fields.count >= 2, fields[0] == "@@KANBAN", let allowed = expected[fields[1]] else { continue }
            let key = fields[1]
            guard seen.insert(key).inserted else {
                sections.removeValue(forKey: key)
                continue
            }
            guard fields.count >= 4, fields[2] == "0", fields.last == "@@END" else { continue }
            let terms = fields.dropFirst(3).dropLast()
            let tokens = Set(terms)
            guard tokens.count == terms.count, tokens.isSubset(of: allowed) else { continue }
            sections[key] = ["code": 0, "helpTokens": tokens]
        }
        return sections
    }

    static func shellResultSucceeded(_ result: [String: Any]?) -> Bool {
        guard let result else { return false }
        return AppleRemindersAdapter.shellResultSucceeded(result)
    }
}
