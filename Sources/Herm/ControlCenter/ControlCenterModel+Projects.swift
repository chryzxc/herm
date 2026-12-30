import Combine
import Foundation

extension ControlCenterModel {
    func projectDirectoryForDeepLink(id: String) async throws -> String? {
        guard usesMacSources, !projectProfileScopeUnavailable, let rpc else {
            throw HermesGateway.GatewayError.disconnected
        }
        let response = try await rpc.projectsTree(profileID: projectProfileID)
        guard let rows = response["projects"] as? [[String: Any]],
            rows.allSatisfy({ ($0["id"] as? String).map { !$0.isEmpty } == true })
        else { throw HermesGateway.GatewayError.malformedResponse }
        let matches = rows.filter { ($0["id"] as? String) == id }
        guard matches.count <= 1 else { throw HermesGateway.GatewayError.malformedResponse }
        guard let row = matches.first else { return nil }
        let repos = (row["repos"] as? [[String: Any]]) ?? (row["repositories"] as? [[String: Any]]) ?? []
        guard let path = Self.projectPath(row, repos: repos), path.hasPrefix("/") else {
            throw HermesGateway.GatewayError.malformedResponse
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw HermesGateway.GatewayError.malformedResponse
        }
        return path
    }

    func applyProjectMembership(projectID: String, sessionIDs: Set<String>) {
        updateProjectMemberships([projectID: sessionIDs])
        resolveProjectMembership(for: currentFocus?.sessionID, excluding: [projectID])
    }

    /// Only successful reads can disprove prior ownership. Publish the final map, not each row.
    func updateProjectMemberships(_ updates: [String: Set<String>]) {
        func updated(_ current: [String: String]) -> [String: String] {
            var result = current
            for (id, owner) in current where updates[owner]?.contains(id) == false {
                result[id] = nil
            }
            for (owner, ids) in updates {
                for id in ids where result[id] != owner { result[id] = owner }
            }
            return result
        }
        resolvedProjectIDBySessionID = updated(resolvedProjectIDBySessionID)
        let memberships = updated(projectIDBySessionID)
        if projectIDBySessionID != memberships { projectIDBySessionID = memberships }
    }

    @discardableResult
    func applyProjectTree(_ refreshedProjects: [ProjectSummary]) -> Set<String> {
        let oldProjects = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var changedHydratedIDs = Set<String>()
        for project in refreshedProjects where projectSessionsByProjectID[project.id] != nil {
            if let old = oldProjects[project.id],
                old.sessionIDs != project.sessionIDs || old.sessionCount != project.sessionCount
            {
                changedHydratedIDs.insert(project.id)
            }
        }
        if projects != refreshedProjects { projects = refreshedProjects }
        let validProjectIDs = Set(refreshedProjects.map(\.id))
        let retainedSessions = projectSessionsByProjectID.filter {
            validProjectIDs.contains($0.key) && !changedHydratedIDs.contains($0.key)
        }
        if projectSessionsByProjectID != retainedSessions { projectSessionsByProjectID = retainedSessions }
        invalidatedProjectSessionIDs.formUnion(changedHydratedIDs)
        invalidatedProjectSessionIDs.formIntersection(validProjectIDs)
        var memberships = resolvedProjectIDBySessionID.filter { validProjectIDs.contains($0.value) }
        for project in refreshedProjects {
            for sessionID in project.sessionIDs { memberships[sessionID] = project.id }
        }
        if resolvedProjectIDBySessionID != memberships { resolvedProjectIDBySessionID = memberships }
        if projectIDBySessionID != memberships { projectIDBySessionID = memberships }
        if let selectedProjectID,
            let selection = refreshedProjects.first(where: { $0.id == selectedProjectID }), selectedProject != selection
        {
            selectedProject = selection
        }
        return invalidatedProjectSessionIDs
    }

    func readProjectSessions(_ projectID: String, profileID: String?) async throws -> [SessionSummary] {
        try Task.checkCancellation()
        guard let rpc else { throw HermesGateway.GatewayError.disconnected }
        let key = ProfileScopedID(profileID: profileID, resourceID: projectID)
        if let (_, pending) = projectSessionReads[key] {
            let rows = try await pending.value
            try Task.checkCancellation()
            return rows
        }
        let readID = UUID()
        let task = Task {
            let response = try await rpc.projectSessions(projectID: projectID, profileID: profileID)
            guard !(response["project"] is NSNull) else { throw HermesGateway.GatewayError.malformedResponse }
            let rows = await Self.parseProjectSessionsOffMain(response)
            try Task.checkCancellation()
            return rows
        }
        projectSessionReads[key] = (readID, task)
        defer { if projectSessionReads[key]?.0 == readID { projectSessionReads[key] = nil } }
        let rows = try await task.value
        try Task.checkCancellation()
        return rows
    }

    func invalidateProjectSessionReads() {
        for (_, task) in projectSessionReads.values { task.cancel() }
        projectSessionReads.removeAll()
        projectMembershipGeneration = UUID()
        projectSessionsGeneration = UUID()
    }

    func openProject(_ project: ProjectSummary) {
        let projectionKey = projectSessionsProjectionKey(for: project.id)
        guard rpc != nil else {
            recordProjectionUnavailable(projectionKey)
            return
        }
        let generation = UUID()
        let bindingGeneration = clientBindingGeneration
        let clientIdentity = dockModel.map { ObjectIdentifier($0.controlRPCClient) }
        projectSessionsGeneration = generation
        currentFocus = ControlReference(source: .hermesProject, sourceID: project.id, projectID: project.id)
        selectedProjectID = project.id
        selectedProject = project
        projectSessions = projectSessionsByProjectID[project.id] ?? project.previewSessions ?? []
        beginProjectionRefresh(projectionKey)
        let profileID = projectProfileID
        Task {
            do {
                let rows = try await readProjectSessions(project.id, profileID: profileID)
                guard generation == projectSessionsGeneration,
                    selectedProjectID == project.id,
                    isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration)
                else { return }
                projectSessions = rows
                projectSessionsByProjectID[project.id] = projectSessions
                invalidatedProjectSessionIDs.remove(project.id)
                recordProjectionSuccess(projectionKey, count: projectSessions.count)
                applyProjectMembership(projectID: project.id, sessionIDs: Set(projectSessions.map(\.id)))
            } catch {
                guard generation == projectSessionsGeneration,
                    selectedProjectID == project.id,
                    isCurrentClient(clientIdentity, bindingGeneration: bindingGeneration)
                else { return }
                recordProjectionFailure(projectionKey, error: error.localizedDescription)
                lastError = HermesDiagnosticsService.safeSummary(Self.safeUserDiagnostic(error.localizedDescription))
            }
        }
    }

    /// Selects the project that owns a newly-created project chat without
    /// depending on a later tree refresh to restore the user's navigation.
    /// The path is the same authoritative directory sent to Hermes when the
    /// session was created; matching by path avoids changing other projects.
    func selectProject(forPath path: String) {
        guard let project = Self.projectMatchingPath(path, projects: projects) else { return }
        selectedProjectID = project.id
        selectedProject = project
        projectSessions = projectSessionsByProjectID[project.id] ?? []
        refreshProjectNavigation(refreshProjects: false)
    }

    /// Records a confirmed move so the project label and lists follow the
    /// conversation at once, then re-reads every project from Hermes.
    /// `sessionIDs` holds the stored id plus any runtime alias of an open chat.
    func didMoveSession(_ sessionIDs: [String], toProjectPath path: String) {
        guard let target = Self.projectMatchingPath(path, projects: projects) else {
            refreshProjectNavigation()
            return
        }
        for sessionID in sessionIDs {
            projects = Self.projects(projects, moving: sessionID, toProjectID: target.id)
            projectIDBySessionID[sessionID] = target.id
            resolvedProjectIDBySessionID[sessionID] = target.id
            for key in projectSessionsByProjectID.keys where key != target.id {
                projectSessionsByProjectID[key]?.removeAll { $0.id == sessionID }
            }
            projectSessions.removeAll { $0.id == sessionID && selectedProjectID != target.id }
        }
        // A refresh already in flight carries pre-move membership: drop it
        // and start a fresh one so it cannot put the session back.
        invalidateProjectSessionReads()
        projectNavigationRefreshGeneration = nil
        projectNavigationReads.removeAll()
        isRefreshingProjectNavigation = false
        pendingProjectNavigationSessions = [:]
        completedProjectNavigationIDs = []
        projectNavigationRefreshIDs = []
        // The shared refresh also carries pre-move membership; cancel it as a reset does.
        if isRefreshing {
            refreshGeneration &+= 1
            refreshTask?.cancel()
            refreshTask = nil
            latestActivityRefreshTask?.cancel()
            latestActivityRefreshTask = nil
            isRefreshing = false
        }
        refreshProjectNavigation()
    }

    /// Moves `sessionID` into the target summary and out of every other one.
    static func projects(
        _ projects: [ProjectSummary], moving sessionID: String, toProjectID targetID: String
    ) -> [ProjectSummary] {
        projects.map { project in
            let isTarget = project.id == targetID
            let listed = project.sessionIDs.contains(sessionID)
            guard isTarget != listed else { return project }
            var ids = project.sessionIDs
            if isTarget { ids.insert(sessionID) } else { ids.remove(sessionID) }
            return ProjectSummary(
                id: project.id, name: project.name, repoCount: project.repoCount,
                sessionCount: max(0, project.sessionCount + (isTarget ? 1 : -1)),
                sessionIDs: ids, preview: project.preview, isActive: project.isActive,
                previewSessions: project.previewSessions?.filter { $0.id != sessionID })
        }
    }

    static func projectMatchingPath(_ path: String, projects: [ProjectSummary]) -> ProjectSummary? {
        let normalizedPath = URL(fileURLWithPath: path).standardizedFileURL.path
        guard !normalizedPath.isEmpty else { return nil }
        return projects.first {
            $0.isRenderableProject
                && URL(fileURLWithPath: $0.name).standardizedFileURL.path == normalizedPath
        }
    }

    static func projectSessionsAfterNavigationRefresh(
        projectID: String,
        selectedProjectID: String?,
        refreshedSessions: [SessionSummary]
    ) -> [SessionSummary]? {
        guard selectedProjectID == projectID else { return nil }
        return refreshedSessions
    }

    /// Explicit user action for the navigation rail. Automatic message and
    /// activity events must not replace the visible project projection.
    func refreshProjectNavigation() {
        refreshProjectNavigation(refreshProjects: true)
    }

    func refreshProjectNavigation(refreshProjects: Bool) {
        guard !projectProfileScopeUnavailable else {
            projectSessionsByProjectID = [:]
            isRefreshingProjectNavigation = false
            return
        }
        guard !isRefreshingProjectNavigation else { return }
        let navigationProjects = projects.filter { $0.name != "__no_project__" }
        guard !navigationProjects.isEmpty else { return }
        let profileID = projectProfileID
        isRefreshingProjectNavigation = true
        projectNavigationReads.removeAll()
        let generation = UUID()
        projectNavigationRefreshIDs = Set(navigationProjects.map(\.id))
        projectNavigationRefreshGeneration = generation
        pendingProjectNavigationSessions = [:]
        completedProjectNavigationIDs = []
        if refreshProjects { refresh() }
        Task { [weak self] in
            let projectIDs = navigationProjects.map(\.id)
            await withTaskGroup(of: (String, [SessionSummary]?).self) { group in
                var pending = projectIDs.makeIterator()
                func enqueue(_ id: String) {
                    group.addTask { [weak self] in
                        let rows = try? await self?.readProjectSessions(id, profileID: profileID)
                        return (id, rows)
                    }
                }
                for _ in 0..<min(4, projectIDs.count) {
                    if let id = pending.next() { enqueue(id) }
                }
                for await (id, rows) in group {
                    guard let self, self.projectNavigationRefreshGeneration == generation else {
                        group.cancelAll()
                        return
                    }
                    if let rows { self.pendingProjectNavigationSessions[id] = rows }
                    self.completeProjectNavigationRefresh(id, generation: generation)
                    if let next = pending.next() { enqueue(next) }
                }
            }
        }
    }

    /// Hydrates the expanded project that asked for rows, independently of its siblings.
    @discardableResult
    func loadProjectNavigationSessions(_ projectID: String) -> Task<Void, Never>? {
        if invalidatedProjectSessionIDs.contains(projectID),
            projects.first(where: { $0.id == projectID })?.sessionCount == 0
        {
            projectSessionsByProjectID[projectID] = []
            applyProjectMembership(projectID: projectID, sessionIDs: [])
            if selectedProjectID == projectID { projectSessions = [] }
            invalidatedProjectSessionIDs.remove(projectID)
            return nil
        }
        guard rpc != nil, !projectProfileScopeUnavailable, !isRefreshingProjectNavigation,
            projectNavigationReads[projectID] == nil, projectSessionsByProjectID[projectID] == nil,
            projects.contains(where: { $0.id == projectID && $0.sessionCount > 0 })
        else { return nil }
        let request = UUID()
        let key = projectSessionsProjectionKey(for: projectID)
        let profile = projectProfileID
        projectNavigationReads[projectID] = request
        beginProjectionRefresh(key)
        return Task { [weak self] in
            guard let self else { return }
            defer {
                if projectNavigationReads[projectID] == request { projectNavigationReads[projectID] = nil }
            }
            do {
                let rows = try await readProjectSessions(projectID, profileID: profile)
                guard projectNavigationReads[projectID] == request, projects.contains(where: { $0.id == projectID })
                else { return }
                projectSessionsByProjectID[projectID] = rows
                invalidatedProjectSessionIDs.remove(projectID)
                if selectedProjectID == projectID { projectSessions = rows }
                applyProjectMembership(projectID: projectID, sessionIDs: Set(rows.map(\.id)))
                recordProjectionSuccess(key, count: rows.count)
            } catch {
                guard projectNavigationReads[projectID] == request else { return }
                recordProjectionFailure(key, error: HermesDiagnosticsService.safeSummary(error.localizedDescription))
            }
        }
    }

    func completeProjectNavigationRefresh(_ projectID: String, generation: UUID) {
        guard projectNavigationRefreshGeneration == generation else { return }
        completedProjectNavigationIDs.insert(projectID)
        guard completedProjectNavigationIDs == projectNavigationRefreshIDs else { return }

        // Publish one complete snapshot after every request has finished. This
        // prevents the visible list from being rebuilt once per project.
        if !pendingProjectNavigationSessions.isEmpty {
            let sessions = projectSessionsByProjectID.merging(pendingProjectNavigationSessions) { _, new in new }
            if projectSessionsByProjectID != sessions { projectSessionsByProjectID = sessions }
            updateProjectMemberships(pendingProjectNavigationSessions.mapValues { Set($0.map(\.id)) })
            resolveProjectMembership(
                for: currentFocus?.sessionID, excluding: Set(pendingProjectNavigationSessions.keys))
        }
        if let selectedProjectID,
            let refreshedSessions = projectSessionsByProjectID[selectedProjectID], projectSessions != refreshedSessions
        {
            projectSessions = refreshedSessions
        }
        pendingProjectNavigationSessions = [:]
        completedProjectNavigationIDs = []
        projectNavigationRefreshIDs = []
        projectNavigationRefreshGeneration = nil
        isRefreshingProjectNavigation = false
        for projectID in invalidatedProjectSessionIDs {
            projectSessionsByProjectID.removeValue(forKey: projectID)
            if projects.first(where: { $0.id == projectID })?.sessionCount == 0 {
                projectSessionsByProjectID[projectID] = []
                applyProjectMembership(projectID: projectID, sessionIDs: [])
                if selectedProjectID == projectID { projectSessions = [] }
                invalidatedProjectSessionIDs.remove(projectID)
            } else {
                loadProjectNavigationSessions(projectID)
            }
        }
    }

    func closeProject() {
        projectSessionsGeneration = UUID()
        selectedProjectID = nil
        selectedProject = nil
        projectSessions = []
    }

    func setActiveProject(_ project: ProjectSummary?) async -> Bool {
        guard projectMutationsAvailable, let rpc else { return false }
        do {
            _ = try await rpc.setActiveProject(id: project?.id, profileID: projectProfileID)
            refresh()
            return true
        } catch {
            reportActionError(
                "Could not select project",
                message: HermesDiagnosticsService.safeSummary(Self.safeUserDiagnostic(error.localizedDescription)))
            return false
        }
    }

    func createProject(name: String, folder: String?) async -> Bool {
        guard let rpc else {
            reportActionError("Could not create project", message: "Hermes is not connected.")
            return false
        }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        let folders = folder.map { $0.isEmpty ? [] : [$0] } ?? []
        do {
            _ = try await rpc.createProject(name: name, folders: folders, profileID: projectProfileID)
            // `refresh()` is a no-op while one is in flight, which would leave the
            // new project out of the list until the next manual refresh.
            for _ in 0..<40 where isRefreshing { try? await Task.sleep(for: .milliseconds(250)) }
            refresh()
            return true
        } catch {
            reportActionError(
                "Could not create project",
                message: HermesDiagnosticsService.safeSummary(Self.safeUserDiagnostic(error.localizedDescription)))
            return false
        }
    }

    func addProjectFolder(_ project: ProjectSummary, folder: String) async -> Bool {
        guard let rpc else {
            reportActionError("Could not add project folder", message: "Hermes is not connected.")
            return false
        }
        guard !folder.isEmpty else { return false }
        do {
            _ = try await rpc.addProjectFolder(id: project.id, path: folder, profileID: projectProfileID)
            refresh()
            return true
        } catch {
            reportActionError(
                "Could not add project folder",
                message: HermesDiagnosticsService.safeSummary(Self.safeUserDiagnostic(error.localizedDescription)))
            return false
        }
    }

    func archiveProject(_ project: ProjectSummary, restore: Bool = false) async -> Bool {
        guard projectMutationsAvailable, let rpc else { return false }
        do {
            _ = try await rpc.archiveProject(id: project.id, restore: restore, profileID: projectProfileID)
            closeProject()
            refresh()
            return true
        } catch {
            reportActionError(
                "Could not archive or restore project",
                message: HermesDiagnosticsService.safeSummary(Self.safeUserDiagnostic(error.localizedDescription)))
            return false
        }
    }

    func deleteProject(_ project: ProjectSummary) async -> Bool {
        guard projectMutationsAvailable, let rpc else { return false }
        do {
            _ = try await rpc.deleteProject(id: project.id, profileID: projectProfileID)
            closeProject()
            refresh()
            return true
        } catch {
            reportActionError(
                "Could not delete project",
                message: HermesDiagnosticsService.safeSummary(Self.safeUserDiagnostic(error.localizedDescription)))
            return false
        }
    }

    /// A disappearing report may have been superseded by the same gateway in another view.
    func cancelSearch(ifCurrent generation: UUID?) {
        guard generation == searchGeneration else { return }
        search("")
    }

    func search(_ query: String) {
        searchGeneration = UUID()
        let generation = searchGeneration
        searchTask?.cancel()
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            searchTask = nil
            if isSearching { isSearching = false }
            if !searchResults.isEmpty { searchResults = [] }
            return
        }

        if !isSearching { isSearching = true }
        searchTask = Task { [weak self] in
            var remoteSessions: [SessionSummary]?
            if let rpc = self?.rpc {
                // One remote listing per settled query on each visible gateway.
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, self?.searchGeneration == generation else { return }
                if let result = try? await rpc.sessions(limit: 100) {
                    guard !Task.isCancelled else { return }
                    remoteSessions = Self.parseSessions(result)
                }
            }
            guard let self, !Task.isCancelled, self.searchGeneration == generation else { return }
            let results = Self.makeSearchResults(
                query: normalized,
                sessions: remoteSessions ?? self.activeSessions,
                attention: self.attention,
                reminders: self.reminders,
                projects: self.projects
            )
            if self.searchResults != results { self.searchResults = results }
            self.isSearching = false
        }
    }

    func openSearchResult(_ result: ControlSearchResult) {
        switch result.reference.source {
        case .hermesSession, .hermesApproval, .hermesClarification, .hermesAgentRun:
            guard let rpc else { return }
            Task {
                do {
                    _ = try await rpc.activate(sessionID: result.reference.sessionID ?? result.reference.sourceID)
                    currentFocus = result.reference
                    dockModel?.requestComposerFocus()
                } catch {
                    lastError = HermesDiagnosticsService.safeSummary(
                        Self.safeUserDiagnostic(error.localizedDescription))
                }
            }
        case .hermesProject:
            if let project = projects.first(where: { $0.id == result.reference.sourceID }) {
                openProject(project)
            }
        case .hermesCronJob, .appleReminder:
            break
        }
    }

    func openProjectSession(_ session: SessionSummary) {
        guard let dockModel else { return }
        let conversation = session.projectConversation(profileID: projectProfileID ?? dockModel.profileScopeID)
        dockModel.resumeSession(conversation)
        focus(sessionID: conversation.id)
        dockModel.requestComposerFocus()
    }

    /// Active-session projections are live Hermes sessions, not necessarily
    /// persisted sessions accepted by `session.resume`. Activate them through
    /// the same RPC path used by the other live-work controls.
    func openLatestActivitySession(_ session: SessionSummary) {
        guard let dockModel else { return }
        Task {
            do {
                _ = try await dockModel.requestControl(
                    HermesFeatureIDs.ID.sessionActivate, params: ["session_id": session.id])
                focus(sessionID: session.id)
                dockModel.updateCurrentSessionTitle(session.title)
                dockModel.requestComposerFocus()
            } catch {
                lastError = HermesDiagnosticsService.safeSummary(Self.safeUserDiagnostic(error.localizedDescription))
            }
        }
    }

    func openLatestActivitySession(_ activity: LatestActivityItem) {
        openLatestActivitySession(
            SessionSummary(
                id: activity.sessionID,
                title: activity.sessionTitle,
                state: activity.state,
                preview: nil
            ))
    }
}
