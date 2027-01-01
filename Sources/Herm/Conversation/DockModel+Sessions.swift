import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

extension DockModel {
    enum ProjectLinkError: Error, Equatable { case recordingActive }

    func toggleSessions() {
        isShowingSessions.toggle()
        if isShowingSessions { loadSessions() }
    }

    /// Re-home the foreground session surface and profile-owned conversation
    /// index. The outgoing list is retained under its own profile and replaced
    /// by the target's retained (or preloaded) list, else cleared; the target
    /// is then re-read, quietly when something is already shown. Late
    /// responses are rejected by the generation guard in `loadSessions`.
    /// Returns the chat that was open when the target profile was last left.
    @discardableResult
    func setProfileScope(_ profileID: String?) -> HermesSession? {
        let normalized = profileID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = normalized?.isEmpty == false ? normalized : nil
        let nextUnavailable = next == nil
        guard profileScopeID != next || profileScopeUnavailable != nextUnavailable else {
            if sessionProfileID == nil { sessionProfileID = next }
            return nil
        }
        retainCurrentProfileSessions()
        profileScopeID = next
        profileScopeUnavailable = nextUnavailable
        awaitingScopedPinsAfterSwitch = next != nil
        if let next {
            defaults.set(next, forKey: profileScopeKey)
        } else {
            defaults.removeObject(forKey: profileScopeKey)
        }
        let shown = next.flatMap(profileSessionsToShow(for:))
        sessionHistoryLoadedAt = shown?.historyLoadedAt.map { (next, $0) }
        sessionHistoryLastTotal = shown?.historyLastTotal
        sessionHistoryOffset = shown?.historyOffset ?? 0
        pendingSessionIndexRefresh = false
        sessionIndexRefreshTask?.cancel()
        sessionIndexRefreshTask = nil
        sessionLoadGeneration &+= 1
        sessionIndexWorkingEvents = nil
        sessionLoadTask?.cancel()
        sessionLoadTask = nil
        isLoadingSessions = false
        isPollingSessions = false
        sessions = shown?.sessions ?? []
        pinnedSessions = shown?.pinnedSessions ?? []
        if let shown {
            sessionProjectionState = shown.sessions.isEmpty ? .empty : .ready(shown.sessions)
        } else {
            sessionProjectionState = .loading
        }
        // Keep the outgoing session profile until its draft has been saved.
        newChat()
        loadSessions(quiet: shown != nil)
        return shown?.openSession
    }

    func artifactSessions(onPage: @MainActor ([HermesSession]) async -> Void) async throws -> Bool {
        var seen = Set<ProfileScopedID>()
        return try await interruptRPC.artifactSessions { rows in
            let raw = UncheckedTranscriptValue(value: rows)
            let parsed = await Task.detached(priority: .utility) {
                raw.value.compactMap { Self.parseSession($0, profileID: $0["profile"] as? String) }
            }.value
            guard !Task.isCancelled else { return }
            let sessions = parsed.filter { seen.insert($0.scopedID).inserted }
            if !sessions.isEmpty { await onPage(sessions) }
        }
    }

    func artifactMessages(for session: HermesSession, offset: Int) async throws -> [String: Any] {
        // Show recent output early, then page back through the pre-compaction history.
        do {
            return try await interruptRPC.sessionMessages(
                sessionID: session.id, profileID: session.profileID, latest: true,
                limit: 100, offset: offset, includeCompacted: true, inlineImages: false)
        } catch HermesGateway.GatewayError.httpError(404) {
            return ["data": []]  // pruned since the session list was read
        }
    }

    func resultPeek(for session: HermesSession) async throws -> EdgeResultContent? {
        let started = Date()
        defer { DebugLog.write("workflow: result.read_ms=\(Int(Date().timeIntervalSince(started) * 1000))") }
        // Result Peek needs file references only. Never request inline attachment bytes for the chart.
        let result = try await interruptRPC.sessionMessages(
            sessionID: session.id, profileID: session.profileID, latest: true, inlineImages: false)
        let snapshot = UncheckedTranscriptValue(value: result)
        return try await EdgeResultContent.prepare(snapshot, session: session)
    }

    func markQuickResultReviewed(_ snapshot: HermesSession) {
        guard let live = sessions.first(where: { $0.id == snapshot.id && $0.profileID == snapshot.profileID }),
            !live.isWorking, live.lastUpdatedAt == snapshot.lastUpdatedAt
        else { return }
        updateSessionActivity(sessionID: live.id, unread: false, profileID: live.profileID ?? profileScopeID)
        if currentSessionIDs.contains(live.id), status == .idle { hasUnreadResponse = false }
    }

    func updateCurrentSessionTitle(_ title: String) {
        guard sessionID != nil else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.lowercased()
        guard !trimmed.isEmpty,
            normalized != "untitled",
            normalized != "untitled chat",
            normalized != "untitled session",
            normalized != "hermes session", currentSessionTitle != trimmed
        else { return }
        currentSessionTitle = trimmed
    }

    func loadInitialWorkspaceSessions() {
        guard workspaceStartup.phase == .resolvingProfile else { return }
        if !sessions.isEmpty || !pinnedSessions.isEmpty {
            workspaceStartup.phase = .finished
            return
        }
        workspaceStartup.phase = .loadingSessions
        if sessionLoadTask == nil, loadSessions() == nil {
            workspaceStartup.phase = .finished
        }
    }

    @discardableResult
    func loadSessions(
        profileID: String? = nil, quiet: Bool = false, reconcileHistory: Bool = false, olderPage: Bool = false
    )
        -> Task<Void, Never>?
    {
        guard !hasShutDown else { return nil }
        let scope = profileID ?? profileScopeID
        if profileScopeUnavailable, scope == nil {
            sessions = []
            sessionProjectionState = .empty
            if workspaceStartup.phase == .loadingSessions { workspaceStartup.phase = .finished }
            return nil
        }
        guard !isLoadingSessions, !(quiet && isPollingSessions) else { return sessionLoadTask }
        if olderPage, !hasOlderSessions { return nil }
        sessionLoadTask?.cancel()
        sessionIndexWorkingEvents = nil
        if quiet { isPollingSessions = true } else { isLoadingSessions = true }
        sessionLoadGeneration &+= 1
        let generation = sessionLoadGeneration
        let previousProjectionState = sessionProjectionState
        if !quiet { sessionProjectionState = Self.refreshingProjectionState(sessionProjectionState) }
        let task = Task(priority: quiet ? .utility : .userInitiated) { @MainActor [weak self] in
            guard let self else { return }
            let startedAt = ProcessInfo.processInfo.systemUptime
            defer {
                if self.sessionLoadGeneration == generation {
                    lastSessionIndexReadAt = Date()
                    if isLoadingSessions { isLoadingSessions = false }
                    isPollingSessions = false
                    sessionLoadTask = nil
                    sessionIndexWorkingEvents = nil
                    if workspaceStartup.phase == .loadingSessions { workspaceStartup.phase = .finished }
                    if pendingSessionIndexRefresh && !hasShutDown {
                        pendingSessionIndexRefresh = false
                        refreshSessionIndexAfterActivity()
                    }
                }
            }
            do {
                if olderPage {
                    let offset = sessionHistoryOffset
                    let page = try await sessionRPCClient.fetchHTTP(
                        Self.sessionIndexPath(profileID: scope, offset: offset))
                    guard let rows = page["sessions"] as? [[String: Any]], let total = page["total"] as? Int,
                        total >= 0,
                        !rows.isEmpty || offset >= total
                    else { throw HermesGateway.GatewayError.malformedResponse }
                    let raw = UncheckedTranscriptValue(value: rows)
                    let stored = await Task.detached {
                        SessionIndexPage(rows: raw.value, profileID: scope).conversations
                    }.value
                    guard
                        await publishSessionIndex(
                            live: sessions, stored: stored, recent: nil, working: nil, loadGeneration: generation,
                            scope: scope, quiet: false, retainingHistory: true)
                    else { return }
                    sessionHistoryLastTotal = total
                    sessionHistoryOffset = offset + min(100, rows.count)
                    sessionProjectionState = sessions.isEmpty ? .empty : .ready(sessions)
                    return
                }
                if quiet {
                    guard await sessionTranscriptCache.waitForBackgroundReadWindow() else { return }
                }
                try await sessionRPCClient.connect()
                guard !Task.isCancelled, !hasShutDown, sessionLoadGeneration == generation, profileScopeID == scope
                else { return }
                // On first open, the live list and the stored page use independent
                // transports. Preserve the pin migration and quiet-refresh ordering.
                let path = Self.sessionIndexPath(profileID: scope)
                let migratePins =
                    secondaryGatewaySettings == nil && sharesMacWorkspace
                    && defaults.data(forKey: Self.legacyPinsKey) != nil
                let earlyPage: Task<UncheckedTranscriptValue<[String: Any]?>, Never>?
                if !quiet, sessions.isEmpty, !migratePins {
                    sessionIndexWorkingEvents = [:]
                    earlyPage = Task { @MainActor [sessionRPCClient] in
                        guard !Task.isCancelled else { return .init(value: nil) }
                        return .init(value: try? await sessionRPCClient.fetchHTTP(path))
                    }
                } else {
                    earlyPage = nil
                }
                defer { earlyPage?.cancel() }
                var params: [String: Any] = ["limit": 50]
                if let scope, !scope.isEmpty { params["profile"] = scope }
                let result = try await sessionRPCClient.request(
                    HermesFeatureIDs.ID.sessionList.rawValue, params: params)
                guard !self.hasShutDown, self.sessionLoadGeneration == generation, self.profileScopeID == scope else {
                    return
                }
                guard let rawSessions = result["sessions"] as? [[String: Any]] else {
                    throw HermesGateway.GatewayError.malformedResponse
                }
                if migratePins { await migrateLegacyLocalPins() }
                if quiet {
                    guard await sessionTranscriptCache.waitForBackgroundReadWindow() else { return }
                }
                guard !Task.isCancelled, !hasShutDown, sessionLoadGeneration == generation, profileScopeID == scope
                else { return }
                let firstPage: [String: Any]?
                if let earlyPage {
                    firstPage = await withTaskCancellationHandler {
                        await earlyPage.value.value
                    } onCancel: {
                        earlyPage.cancel()
                    }
                } else {
                    sessionIndexWorkingEvents = [:]
                    firstPage = try? await sessionRPCClient.fetchHTTP(path)
                }
                guard !self.hasShutDown, self.sessionLoadGeneration == generation, self.profileScopeID == scope else {
                    return
                }
                let recentRows = firstPage?["sessions"] as? [[String: Any]]
                if recentRows == nil, sessionHistoryLoadedAt != nil {
                    throw HermesGateway.GatewayError.malformedResponse
                }
                let indexRows = UncheckedTranscriptValue(value: (recentRows, rawSessions))
                let (recent, live) = await Task.detached(priority: quiet ? .utility : .userInitiated) {
                    let recent = indexRows.value.0.map { SessionIndexPage(rows: $0, profileID: scope) }
                    let live = indexRows.value.1.compactMap { Self.parseSession($0, profileID: scope) }
                    return (recent, live)
                }.value
                guard !Task.isCancelled, !hasShutDown, sessionLoadGeneration == generation, profileScopeID == scope
                else { return }
                let total = (firstPage?["total"] as? Int).flatMap { $0 >= 0 ? $0 : nil }
                let reuseStoredHistory = Self.canReuseSessionHistory(
                    loadedAt: sessionHistoryLoadedAt, scope: scope, now: Date(), reconcile: reconcileHistory,
                    previousTotal: sessionHistoryLastTotal, total: total)
                let storedRecent = reuseStoredHistory || total != nil ? recent?.conversations ?? [] : []
                var publishedRecent = false
                if sessions.isEmpty, let recent, !live.isEmpty || !storedRecent.isEmpty || !recent.pinned.isEmpty {
                    // The first REST page includes every pin and authoritative recency.
                    // Publish the first rows while the active-session read is in flight.
                    if sessionProjectionState != .loading { sessionProjectionState = .loading }
                    guard
                        await publishSessionIndex(
                            live: live, stored: storedRecent, recent: recent, working: nil,
                            loadGeneration: generation, scope: scope,
                            quiet: quiet)
                    else { return }
                    DebugLog.writePerformance(
                        "session_index stage=recent rows=\(sessions.count) ms=\(Self.elapsedMilliseconds(since: startedAt))"
                    )
                    publishedRecent = true
                    scheduleTranscriptPreload()
                }
                if quiet {
                    guard await sessionTranscriptCache.waitForBackgroundReadWindow() else { return }
                }
                let activeRead = recent.map { _ in
                    Task { @MainActor [sessionRPCClient] in
                        let response = try? await sessionRPCClient.request(
                            HermesFeatureIDs.ID.sessionActiveList.rawValue, params: [:])
                        return (response?["sessions"] as? [[String: Any]]).map(Self.liveWorkingSessions)
                    }
                }
                defer { activeRead?.cancel() }
                let firstOffset = min(100, recentRows?.count ?? 0)
                var loadedOffset = firstOffset
                var older: [HermesSession] = []
                if !reuseStoredHistory, let recentRows, let total {
                    (older, loadedOffset) = try await Self.fetchOlderSessions(
                        client: sessionRPCClient, profileID: scope, offset: min(100, recentRows.count),
                        total: min(total, sessionHistoryLoadedAt?.profileID == scope ? sessionHistoryOffset : 0),
                        backgroundCache: quiet ? sessionTranscriptCache : nil)
                }
                let active = await activeRead?.value
                if quiet {
                    guard await DockScrollActivity.waitForInputIdle() else { return }
                }
                guard !self.hasShutDown, self.sessionLoadGeneration == generation, self.profileScopeID == scope else {
                    return
                }
                let stored = storedRecent + older
                guard
                    await publishSessionIndex(
                        live: live, stored: stored, recent: recent, working: recent?.working(with: active),
                        loadGeneration: generation, scope: scope, quiet: quiet,
                        retainingHistory: reuseStoredHistory, recordPins: !publishedRecent)
                else { return }
                if let total, recentRows != nil {
                    if !reuseStoredHistory { sessionHistoryLoadedAt = (scope, Date()) }
                    sessionHistoryLastTotal = total
                    sessionHistoryOffset = reuseStoredHistory ? max(sessionHistoryOffset, firstOffset) : loadedOffset
                }
                // Hermes names a session after its first turn; the header follows the list.
                if let current = sessions.first(where: { currentSessionIDs.contains($0.id) }) {
                    updateCurrentSessionTitle(current.title)
                }
                let projection: HermesProjectionState<[HermesSession]> = sessions.isEmpty ? .empty : .ready(sessions)
                if projection != sessionProjectionState { sessionProjectionState = projection }
                DebugLog.writePerformance(
                    "session_index stage=complete rows=\(sessions.count) ms=\(Self.elapsedMilliseconds(since: startedAt))"
                )
                if !publishedRecent { scheduleTranscriptPreload() }
                loadAllBotSessions()
            } catch {
                guard !self.hasShutDown, self.sessionLoadGeneration == generation, self.profileScopeID == scope else {
                    return
                }
                sessionProjectionState = Self.failedOrStale(
                    sessions.isEmpty ? previousProjectionState : .ready(sessions),
                    safeMessage: "Hermes session data is unavailable. Try refreshing.")
                DebugLog.write("model: session list failed: \(Self.safeUserDiagnostic(error.localizedDescription))")
            }
        }
        sessionLoadTask = task
        return task
    }

    var hasOlderSessions: Bool {
        sessionHistoryOffset > 0 && sessionHistoryOffset < (sessionHistoryLastTotal ?? 0)
    }

    private static func elapsedMilliseconds(since start: TimeInterval) -> Int {
        Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
    }

    @discardableResult
    func deleteSession(_ session: HermesSession) async -> Bool {
        guard session.id != sessionID, session.id != sessionStorageID else {
            sessionDeletionError = "The active session cannot be deleted."
            return false
        }
        guard deletingSessionID == nil else { return false }
        // The selected profile can change while any of the deletion RPCs is in flight.
        let profile = Self.normalizedProfileID(session.profileID ?? profileScopeID)
        let owner = SessionComposerDraft.Key(profileID: profile, sessionID: session.id)
        sessionDeletionError = nil
        deletingSessionID = session.id
        defer { deletingSessionID = nil }
        do {
            try await sessionRPCClient.connect()
            // Hermes refuses to delete a session still loaded in the gateway, even one
            // we aren't viewing. Close idle live copies first; busy ones still fail loudly.
            let live = try? await interruptRPC.activeSessions(profileID: profile)
            for row in (live?["sessions"] as? [[String: Any]]) ?? []
            where row["session_key"] as? String == session.id && (row["status"] as? String ?? "idle") == "idle" {
                if let liveID = row["session_id"] as? String {
                    _ = try? await sessionRPCClient.request(
                        HermesFeatureIDs.ID.sessionClose.rawValue, params: ["session_id": liveID])
                }
            }
            var params: [String: Any] = ["session_id": session.id]
            if let profile { params["profile"] = profile }
            _ = try await sessionRPCClient.request(HermesFeatureIDs.ID.sessionDelete.rawValue, params: params)
            invalidateArchivedSidebar()
            let previewWorkspace = workspaceIdentity(profileID: profile, sessionID: session.id)
            sessionTranscriptCache.remove(previewWorkspace)
            SessionMessageTabs.shared.forget(previewWorkspace)
            TerminalWorkspaceStore.shared.closeWorkspaces(ownedBy: previewWorkspace)
            discardComposerDraft(for: owner)
            let recoveryKey = ProfileScopedID(profileID: owner.profileID, resourceID: session.id)
            backgroundTurnOwners[recoveryKey] = nil
            inFlightTurnActivityBySessionID[recoveryKey] = nil
            unconfirmedUserMessagesBySessionID[recoveryKey] = nil
            for pending in pendingSessionSends where pending.owner == owner {
                cleanupImageAttachments(pending.snapshot.images)
            }
            pendingSessionSends.removeAll { $0.owner == owner }
            if let directory = sendRecovery?.directory(gatewayID: sendRecoveryGatewayID, owner: owner) {
                do { try SessionSendRecovery.remove(directory) } catch {
                    actionErrors.report("Could not clear pending message recovery", error: error)
                }
            }
            sessionStopAttempts[owner] = nil
            if secondaryGatewaySettings == nil, sharesMacWorkspace {
                SessionBrowserStore.shared.delete(SessionBrowserKey(profileID: profile, sessionID: session.id))
            }
            sessions.removeAll { row in
                row.id == session.id && Self.normalizedProfileID(row.profileID ?? profileScopeID) == profile
            }
            forgetRetainedSession(session.id, profileID: profile)
            DebugLog.write("model: deleted saved session \(session.id)")
            return true
        } catch {
            sessionDeletionError =
                "Could not delete the session: \(Self.safeUserDiagnostic(error.localizedDescription))"
            actionErrors.report("Could not delete session", error: error)
            DebugLog.write("model: session delete failed: \(Self.safeUserDiagnostic(error.localizedDescription))")
            return false
        }
    }

    @discardableResult
    func setSessionHidden(_ session: HermesSession, hidden: Bool) async -> Bool {
        guard updatingSessionVisibilityID == nil else { return false }
        let owner = session.profileID ?? profileScopeID
        sessionVisibilityError = nil
        updatingSessionVisibilityID = session.id
        defer { updatingSessionVisibilityID = nil }
        do {
            try await sessionRPCClient.connect()
            var params: [String: Any] = ["session_id": session.id, "hidden": hidden]
            if let owner { params["profile"] = owner }
            _ = try await sessionRPCClient.request(HermesFeatureIDs.ID.sessionSetHidden.rawValue, params: params)
            // A hidden chat must not come back through the retained pin fallback.
            if hidden { forgetRetainedSession(session.id, profileID: owner) }
            invalidateRetainedHistory(profileID: owner)
            loadSessions()
            return true
        } catch {
            sessionVisibilityError = Self.safeUserDiagnostic(error.localizedDescription)
            actionErrors.report("Could not update session visibility", error: error)
            return false
        }
    }

    func isSessionPinned(_ sessionID: String) -> Bool {
        pinnedSessions.contains { $0.id == sessionID }
    }

    /// Toggles Hermes' pin flag through the same `PATCH /api/sessions/{id}`
    /// Hermes Desktop uses, so a pin made here shows up there and in the CLI.
    /// `isPinned` is the caller's merged view for a chat outside the selected
    /// profile, whose pin lives in the all-profile scan instead of `pinnedSessions`.
    @discardableResult
    func toggleSessionPinned(_ session: HermesSession, isPinned currentlyPinned: Bool? = nil) async -> Bool {
        guard pinningSessionID == nil else { return false }
        let pinned = !(currentlyPinned ?? isSessionPinned(session.id))
        let profileID = session.profileID ?? profileScopeID
        pinningSessionID = session.id
        defer { pinningSessionID = nil }
        do {
            try await sessionPinService.setPinned(
                pinned, sessionID: session.id, profileID: profileID, client: sessionRPCClient)
            applyRetainedPin(pinned, to: session, profileID: profileID)
            applyAllProfilePin(pinned, to: session, profileID: profileID)
            // The owner may have become the selected profile while the write was in flight.
            guard Self.normalizedProfileID(profileID) == Self.normalizedProfileID(profileScopeID) else { return true }
            // Reject list snapshots that predate the acknowledged mutation.
            sessionLoadGeneration &+= 1
            sessionLoadTask?.cancel()
            sessionLoadTask = nil
            isLoadingSessions = false
            isPollingSessions = false
            pinnedSessions.removeAll { $0.id == session.id }
            if pinned { pinnedSessions.append(session) }
            await loadSessions(quiet: true)?.value
            return true
        } catch {
            actionErrors.report(pinned ? "Could not pin session" : "Could not unpin session", error: error)
            DebugLog.write("model: session pin failed: \(Self.safeUserDiagnostic(error.localizedDescription))")
            return false
        }
    }

    /// Reflects an acknowledged pin in the all-profile scan at once, then
    /// re-reads it; the scan is otherwise throttled.
    func applyAllProfilePin(_ pinned: Bool, to session: HermesSession, profileID: String?) {
        isPatchingAllProfilePins = true
        defer { isPatchingAllProfilePins = false }
        let key = ProfileScopedID(profileID: profileID, resourceID: session.id)
        func patched(_ rows: [HermesSession]) -> [HermesSession] {
            var rows = rows.filter { $0.scopedID != key }
            rows.append(session.withPinned(pinned, profileID: key.profileID))
            return rows.sorted(by: SidebarAgentGrouping.newestFirst)
        }
        switch allBotSessionsState {
        case .ready(let rows): allBotSessionsState = .ready(patched(rows))
        case .stale(let rows, let message): allBotSessionsState = .stale(patched(rows), safeMessage: message)
        case .empty where pinned: allBotSessionsState = .ready(patched([]))
        case .empty, .loading, .unavailable, .failed: break
        }
        loadAllBotSessions(force: true)
    }

    /// `/api/sessions` back-fills every pinned row past `limit`, so the recent
    /// page plus the pins is the full pinned set. Its rows also carry
    /// `last_active`, which session.list omits.
    /// Rows that hold messages yet never called a model: plugin feeds and
    /// delivery logs, not conversations. They show inside the chat they
    /// report on, so the session list leaves them out.
    nonisolated static func isModellessFeed(_ row: [String: Any]) -> Bool {
        let messages = (row["message_count"] as? NSNumber)?.intValue ?? 0
        guard messages > 0, let calls = (row["api_call_count"] as? NSNumber)?.intValue, calls == 0 else { return false }
        return ((row["model"] as? String) ?? "").isEmpty
    }

    private static func sessionIndexPath(profileID: String?, offset: Int = 0) -> String {
        var path = "/api/sessions?limit=100&order=recent"
        if offset > 0 { path += "&offset=\(offset)" }
        if let profileID, !profileID.isEmpty,
            let encoded = profileID.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
        {
            path += "&profile=\(encoded)"
        }
        return path
    }

    private static func fetchOlderSessions(
        client: HermesRPCClientProtocol, profileID: String?, offset: Int, total: Int,
        backgroundCache: SessionTranscriptCache?
    ) async throws -> ([HermesSession], Int) {
        var rows: [HermesSession] = []
        var offset = offset
        var total = total
        while offset < total {
            try Task.checkCancellation()
            if let backgroundCache, !(await backgroundCache.waitForBackgroundReadWindow()) {
                throw CancellationError()
            }
            guard offset > 0 else { throw HermesGateway.GatewayError.malformedResponse }
            let page = try await client.fetchHTTP(sessionIndexPath(profileID: profileID, offset: offset))
            guard let sessions = page["sessions"] as? [[String: Any]], !sessions.isEmpty,
                let pageTotal = page["total"] as? Int, pageTotal >= 0
            else { throw HermesGateway.GatewayError.malformedResponse }
            let raw = UncheckedTranscriptValue(value: sessions)
            let parsed = await Task.detached(priority: Task.currentPriority) {
                Array(
                    raw.value.lazy.filter { !isModellessFeed($0) }.compactMap { parseSession($0, profileID: profileID) }
                )
            }.value
            try Task.checkCancellation()
            rows.append(contentsOf: parsed)
            offset += min(100, sessions.count)  // Pinned rows can be appended beyond the page.
            total = min(total, pageTotal)
        }
        return (rows, offset)
    }

    /// Reconcile the loaded pages periodically and when the gateway reports removals.
    static let sessionHistoryReuseWindow: TimeInterval = 900

    static func canReuseSessionHistory(
        loadedAt: (profileID: String?, date: Date)?, scope: String?, now: Date, reconcile: Bool,
        previousTotal: Int? = nil, total: Int? = nil
    ) -> Bool {
        guard !reconcile, let loadedAt, loadedAt.profileID == scope else { return false }
        if let previousTotal, let total, total < previousTotal { return false }
        return now.timeIntervalSince(loadedAt.date) < sessionHistoryReuseWindow
    }

    /// True when an index read finished within `interval`, so a timer poll adds nothing.
    func sessionIndexReadRecently(within interval: TimeInterval, now: Date = Date()) -> Bool {
        lastSessionIndexReadAt.map { now.timeIntervalSince($0) < interval } ?? false
    }

    private struct SessionIndexPage: Sendable {
        let conversations: [HermesSession]
        let pinned: [HermesSession]
        let lastActive: [String: Date]
        let feedIDs: Set<String>
        let recentlyWrittenIDs: Set<String>

        init(rows: [[String: Any]], profileID: String?) {
            let parsed = rows.compactMap { DockModel.parseSession($0, profileID: profileID) }
            let feeds = Set(rows.filter(DockModel.isModellessFeed).compactMap { $0["id"] as? String })
            feedIDs = feeds
            conversations = parsed.filter { !feeds.contains($0.id) }
            pinned = parsed.filter(\.isPinned)
            lastActive = Dictionary(
                parsed.compactMap { session in session.updatedAt.map { (session.id, $0) } },
                uniquingKeysWith: max)
            recentlyWrittenIDs = Set(
                rows.compactMap { row in
                    row["is_active"] as? Bool == true ? row["id"] as? String : nil
                })
        }

        func working(with live: (known: Set<String>, working: Set<String>)?) -> Set<String>? {
            // Other Hermes processes do not report into the workspace gateway.
            live.map { $0.working.union(recentlyWrittenIDs.subtracting($0.known)) }
        }
    }

    private static func liveWorkingSessions(_ rows: [[String: Any]]) -> (known: Set<String>, working: Set<String>) {
        let known = Set(rows.compactMap { $0["session_key"] as? String })
        let working = Set(
            rows.compactMap { row -> String? in
                guard let status = row["status"] as? String,
                    ["starting", "working", "streaming", "waiting"].contains(status)
                else { return nil }
                return row["session_key"] as? String
            })
        return (known, working)
    }

    private func publishSessionIndex(
        live: [HermesSession], stored: [HermesSession], recent: SessionIndexPage?, working: Set<String>?,
        loadGeneration: UInt64, scope: String?, quiet: Bool, retainingHistory: Bool = false,
        recordPins: Bool = true
    ) async -> Bool {
        while !Task.isCancelled, !hasShutDown, sessionLoadGeneration == loadGeneration, profileScopeID == scope {
            if quiet {
                guard await DockScrollActivity.waitForInputIdle() else { return false }
            }
            let revision = sessionIndexRevision
            let activity = working == nil ? nil : sessionIndexWorkingEvents
            let openSession = navigationSessionID
            let previous = sessions
            let previousPins = pinnedSessions
            let unread = Set(defaults.stringArray(forKey: unreadSessionIDsKey) ?? [])
            let projection = Task.detached(priority: quiet ? .utility : .userInitiated) {
                var currentWorking = working
                // Newer events override only their own row, not the whole gateway snapshot.
                for (id, isWorking) in activity ?? [:] {
                    if isWorking { currentWorking?.insert(id) } else { currentWorking?.remove(id) }
                }
                return Self.mergedSessionIndex(
                    live: live, stored: stored, recent: recent, working: currentWorking,
                    retainingHistory: retainingHistory,
                    previous: previous, previousPins: previousPins, openSession: openSession, unread: unread)
            }
            let (updated, pins) = await withTaskCancellationHandler {
                await projection.value
            } onCancel: {
                projection.cancel()
            }
            if quiet {
                guard await DockScrollActivity.waitForInputIdle() else { return false }
            }
            guard !Task.isCancelled, !hasShutDown, sessionLoadGeneration == loadGeneration, profileScopeID == scope
            else { return false }
            guard revision == sessionIndexRevision, openSession == navigationSessionID,
                working == nil || activity == sessionIndexWorkingEvents,
                unread == Set(defaults.stringArray(forKey: unreadSessionIDsKey) ?? [])
            else { continue }
            // This page's `pinned` rows are authoritative for the scope, empty included.
            if let pins { pinnedSessions = pins }
            if recent != nil, recordPins {
                recordScopedPins(pinnedSessions, scope: scope)
                awaitingScopedPinsAfterSwitch = false
            }
            if let updated { sessions = updated }
            if workspaceStartup.phase == .loadingSessions, !sessions.isEmpty || !pinnedSessions.isEmpty {
                workspaceStartup.phase = .finished
            }
            return true
        }
        return false
    }

    private nonisolated static func mergedSessionIndex(
        live: [HermesSession], stored: [HermesSession], recent: SessionIndexPage?, working: Set<String>?,
        retainingHistory: Bool, previous: [HermesSession], previousPins: [HermesSession], openSession: String?,
        unread: Set<String>
    ) -> ([HermesSession]?, [HermesSession]?) {
        let retained = retainingHistory ? previous : []
        let storedModels = Dictionary(
            (stored + retained).compactMap { row in row.modelName.map { (row.id, $0) } },
            uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let loaded = (live + stored + retained)
            .filter { seen.insert($0.id).inserted }
            .filter { recent?.feedIDs.contains($0.id) != true || $0.id == openSession }
            .map { row in
                let session = row.modelName == nil ? row.withModelName(storedModels[row.id]) : row
                return Self.withRecency(session, from: recent?.lastActive ?? [:])
            }
        let pinned = recent.map { mergingSessionIndex($0.pinned, with: previous + previousPins, working: working) }
        let merged = applyingUnreadIDs(
            unread, to: mergingSessionIndex(loaded, with: previous, keeping: openSession, working: working))
        return (merged == previous ? nil : merged, pinned == previousPins ? nil : pinned)
    }

    nonisolated static func withRecency(_ session: HermesSession, from lastActive: [String: Date]) -> HermesSession {
        guard let date = lastActive[session.id], date > (session.lastUpdatedAt ?? .distantPast) else { return session }
        return HermesSession(
            id: session.id,
            profileID: session.profileID,
            title: session.title,
            preview: session.preview,
            startedAt: session.startedAt,
            updatedAt: date,
            messageCount: session.messageCount,
            source: session.source,
            isHidden: session.isHidden,
            isWorking: session.isWorking,
            hasUnreadUpdate: session.hasUnreadUpdate, isPinned: session.isPinned, modelName: session.modelName
        )
    }

    private static let legacyPinsKey = "hermes.dock.pinned-sessions.v1"

    /// One-time move of pins older Herm builds kept in UserDefaults into Hermes.
    /// Pins that fail to write (other than a deleted session) stay for the next load.
    func migrateLegacyLocalPins() async {
        let key = Self.legacyPinsKey
        guard let data = defaults.data(forKey: key),
            let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let references = saved["references"] as? [[String: String]]
        else { return }
        var remaining: [[String: String]] = []
        for reference in references {
            guard let sessionID = reference["sessionID"] else { continue }
            do {
                try await sessionPinService.setPinned(
                    true, sessionID: sessionID, profileID: reference["profileID"], client: sessionRPCClient)
            } catch HermesSessionPinService.Failure.sessionNotFound {
                continue
            } catch {
                remaining.append(reference)
            }
        }
        if remaining.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONSerialization.data(withJSONObject: ["references": remaining]) {
            defaults.set(data, forKey: key)
        }
    }

    @discardableResult
    func renameSession(_ session: HermesSession, title: String) async -> Bool {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty, renamingSessionID == nil else { return false }
        let owner = session.profileID ?? profileScopeID
        renamingSessionID = session.id
        defer { renamingSessionID = nil }
        do {
            try await sessionRPCClient.connect()
            if session.id == navigationSessionID, owner == (sessionProfileID ?? profileScopeID), let sessionID {
                observedAutomaticTitle = nil
                var params: [String: Any] = ["session_id": sessionID, "title": cleanTitle]
                if sessionRPCClient.nativeVerified { params["profile"] = owner }
                _ = try await sessionRPCClient.request(HermesFeatureIDs.ID.sessionTitle.rawValue, params: params)
                currentSessionTitle = cleanTitle
            } else {
                try await HermesCLIAdapter(rpc: HermesControlRPC(client: sessionRPCClient)).renameSavedSession(
                    sessionID: session.id, title: cleanTitle, profileID: owner)
            }
            renameKnownPin(session, title: cleanTitle, profileID: owner)
            invalidateArchivedSidebar()
            invalidateRetainedHistory(profileID: owner)
            loadSessions()
            return true
        } catch {
            actionErrors.report("Could not rename session", error: error)
            DebugLog.write("model: session rename failed: \(Self.safeUserDiagnostic(error.localizedDescription))")
            return false
        }
    }

    func clearSessionVisibilityError() {
        sessionVisibilityError = nil
    }

    func clearSessionDeletionError() {
        sessionDeletionError = nil
    }

    @discardableResult
    func restoreLatestSessionIfNeeded() -> Task<Void, Never>? {
        guard !didRestoreLatestSession else { return nil }
        didRestoreLatestSession = true
        // A prompt sent while the gateway was still starting owns the workspace.
        guard sessionID == nil, sessionResumeTask == nil, messages.isEmpty else { return nil }
        guard !profileScopeUnavailable else {
            isRestoringSession = false
            sessionProjectionState = .empty
            return nil
        }
        restoreGeneration &+= 1
        let generation = restoreGeneration
        isRestoringSession = true
        let scope = profileScopeID
        return Task {
            defer { if isRestoringSession { isRestoringSession = false } }
            do {
                try await sessionRPCClient.connect()
                guard generation == restoreGeneration else { return }
                let scopedLastSessionKey = lastSessionIDKey(for: scope)
                if let savedSessionID = defaults.string(forKey: scopedLastSessionKey),
                    !savedSessionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                    let resumed = await resumeSession(
                        HermesSession(
                            id: savedSessionID, title: "", preview: "", startedAt: nil, messageCount: 0, source: ""),
                        reportFailure: false)
                    guard generation == restoreGeneration else { return }
                    if resumed || (navigationSessionID == savedSessionID && isShowingReadOnlyStoredTranscript) {
                        return
                    }
                }
                guard generation == restoreGeneration else { return }
                // Restoration selects from the shared index; a one-row lookup
                // must never replace the sidebar's complete snapshot.
                let indexLoad = isPollingSessions ? sessionLoadTask : loadSessions()
                await indexLoad?.value
                guard generation == restoreGeneration else { return }
                if case .empty = sessionProjectionState {
                    defaults.removeObject(forKey: scopedLastSessionKey)
                    DebugLog.write("model: no saved session to restore")
                    return
                }
                guard case .ready(let loaded) = sessionProjectionState, let latest = loaded.first else { return }
                _ = await resumeSession(latest, reportFailure: true)
            } catch {
                guard generation == restoreGeneration else { return }
                sessionProjectionState = Self.failedOrStale(
                    sessionProjectionState, safeMessage: "Hermes session data is unavailable. Try refreshing.")
                DebugLog.write(
                    "model: latest session restore failed: \(Self.safeUserDiagnostic(error.localizedDescription))")
            }
        }
    }

    func resumeSession(_ session: HermesSession, profileID: String? = nil, isBotChatOpen: Bool = false) {
        if focusDetachedSession?(session.id, profileID ?? session.profileID ?? profileScopeID) == true { return }
        if focusProjectedSession?(session, profileID ?? session.profileID ?? profileScopeID) == true { return }
        if isBotChatOpen, canKeepSelectedBotChat(session.id, profileID: profileID) { return }
        restoreGeneration &+= 1
        if isRestoringSession { isRestoringSession = false }
        startSessionResume(session, reportFailure: true, profileID: profileID, isBotChatOpen: isBotChatOpen)
    }

    private func canKeepSelectedBotChat(_ requestedID: String, profileID: String?) -> Bool {
        guard isHermesConnected, sessionActionsReady, status != .offline, !hasShutDown, !isRestoringSession,
            !isShowingReadOnlyStoredTranscript, sessionResumeTask == nil,
            let confirmed = confirmedBotSelection, confirmed.generation == sessionResumeGeneration,
            confirmed.connectionEpoch == botSelectionConnectionEpoch,
            confirmed.runtimeID == sessionID, confirmed.pointer == requestedID, sessionStorageID == requestedID,
            let owner = Self.normalizedProfileID(profileID), owner == confirmed.profileID,
            owner == Self.normalizedProfileID(sessionProfileID),
            owner == Self.normalizedProfileID(activeBotProfileID)
        else { return false }
        return true
    }

    /// Reloads the selected transcript from Hermes rather than patching the
    /// local array. Hermes remains authoritative for completed responses.
    func refreshCurrentSession(automatically: Bool = false) async {
        guard let sessionID, !sessionID.isEmpty else { return }
        _ = await resumeSession(
            HermesSession(
                id: automatically ? (sessionStorageID ?? sessionID) : sessionID,
                profileID: sessionProfileID ?? profileScopeID,
                title: currentSessionTitle ?? "",
                preview: "",
                startedAt: nil,
                messageCount: messages.count,
                source: HermesFeatureIDs.sessionSource
            ),
            reportFailure: !automatically, profileID: automatically ? activeBotProfileID : nil, reviewUnread: false
        )
    }

    /// Refresh the selected remote chat after a connection transition or a proven replay gap.
    func scheduleConversationAutoRefresh() {
        guard !sharesMacWorkspace, isHermesConnected, !hasShutDown,
            let sessionID, !sessionID.isEmpty, conversationAutoRefreshTask == nil,
            interruptState != .requesting, !isResolvingLostTurn
        else { return }
        let generation = sessionResumeGeneration
        let connectionEpoch = botSelectionConnectionEpoch
        conversationAutoRefreshTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            defer { if !Task.isCancelled { self.conversationAutoRefreshTask = nil } }
            let resume = self.sessionResumeTask
            if let resume { _ = await resume.value }
            guard !Task.isCancelled, !self.hasShutDown, self.isHermesConnected,
                self.botSelectionConnectionEpoch == connectionEpoch, self.sessionResumeGeneration == generation
            else { return }
            guard !self.isRestoringSession || resume != nil,
                self.interruptState != .requesting, !self.isResolvingLostTurn
            else {
                self.replayTrackedGatewayEvents()
                return
            }
            await self.refreshCurrentSession(automatically: true)
        }
    }

    /// Creates a bounded Hermes branch from one completed message. The
    /// source message ID is sent to Hermes so the source conversation remains
    /// unchanged and the returned branch is the only conversation selected.
    func branchConversation(from message: ChatMessage, inSplit: Bool = false) async {
        guard sessionActionsReady, let sessionID, !sessionID.isEmpty,
            message.role == .hermes,
            message.hasBodyText
        else { return }
        let parentID = sessionStorageID ?? sessionID
        let profile = sessionProfileID ?? profileScopeID
        let gateway = gatewaySettings.id
        let generation = sessionResumeGeneration
        let parent = QuickDestination(
            profileID: sessionProfileID ?? profileScopeID,
            sessionID: navigationSessionID ?? sessionID, title: currentSessionTitle ?? "Original chat",
            gatewayID: secondaryGatewaySettings?.id)
        // Hermes has no message anchor: it keeps the first `count` visible
        // rows. Count them locally, with older paged history loaded first.
        await loadTranscriptHistory(through: nil)
        // Count only what Hermes counts: persisted user/assistant rows. Local
        // error cards, feed lines and system-role rows are never copied, and
        // one kanban wake row expands into several local notices.
        var rowCount = 0
        var position: Int?
        var previousWasKanban = false
        for candidate in messages
        where (candidate.role == .user || candidate.role == .hermes)
            && (candidate.hasBodyText || !candidate.images.isEmpty) && !candidate.isError
        {
            if let event = candidate.systemEvent, event.isFeed || event.label == "System" { continue }
            let continuesKanbanRow = candidate.kanbanNotice != nil && previousWasKanban
            previousWasKanban = candidate.kanbanNotice != nil
            if !continuesKanbanRow { rowCount += 1 }
            if candidate.id == message.id {
                position = rowCount - 1
                break
            }
        }
        guard let position else { return }
        let count = await storedBranchCount(through: message) ?? position + 1
        guard self.sessionID == sessionID, navigationSessionID == parentID, gatewaySettings.id == gateway,
            (sessionProfileID ?? profileScopeID) == profile
        else { return }
        let anchor = storedMessageReferences[message.id]?.rowID
        guard generation == sessionResumeGeneration, sessionID == self.sessionID else { return }
        do {
            var params: [String: Any] = [
                "session_id": sessionID,
                "count": count,
            ]
            if sessionRPCClient.nativeVerified {
                params["through_message_id"] = storedMessageReferences[message.id]?.rowID
            }
            if let profileID = sessionProfileID ?? profileScopeID, !profileID.isEmpty {
                params["profile"] = profileID
            }
            let result = try await sessionRPCClient.request(
                HermesFeatureIDs.ID.sessionBranch.rawValue,
                params: params
            )
            // `session_id` is a live runtime handle; resume needs the stored key.
            let branchID =
                Self.stableSessionID(from: result)
                ?? (result["session_id"] as? String)
                ?? (result["branch_session_id"] as? String)
                ?? (result["id"] as? String)
            guard let branchID, !branchID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            guard self.sessionID == sessionID, navigationSessionID == parentID, gatewaySettings.id == gateway,
                (sessionProfileID ?? profileScopeID) == profile
            else { return }
            AtlasBranch.record(
                gateway: gateway, profile: profile, parent: parentID, child: branchID,
                row: anchor, count: count)
            guard generation == sessionResumeGeneration, sessionID == self.sessionID else { return }
            let child = QuickDestination(
                profileID: parent.profileID, sessionID: branchID,
                title: "Branch · " + parent.title, gatewayID: parent.gatewayID)
            if let panes = ConversationBranchLink.panes(for: self) {
                panes.branchLinks[child.sessionKey] = ConversationBranchLink(
                    parent: parent, messageID: message.id,
                    excerpt: String(GenerativeUIIntegration.readableText(message).prefix(80)),
                    reference: storedMessageReferences[message.id])
                if inSplit, panes.runtime != nil, panes.owner(of: child) != nil {
                    let index = panes.panels.firstIndex { $0.selectedID == parent.paneID } ?? panes.activeIndex
                    sidebarMessageJump.send(message.id)
                    panes.open(
                        child,
                        target: panes.panels.count >= SessionPaneStore.maxColumns
                            ? .tab(index) : .newPanel(index + 1))
                    return
                }
            }
            _ = await resumeSession(
                HermesSession(
                    id: branchID,
                    profileID: sessionProfileID ?? profileScopeID,
                    title: "",
                    preview: "",
                    startedAt: nil,
                    messageCount: 0,
                    source: HermesFeatureIDs.sessionSource
                ), reportFailure: true)
        } catch {
            actionErrors.report("Could not branch conversation", error: error)
            DebugLog.write("model: message branch failed: \(Self.safeUserDiagnostic(error.localizedDescription))")
        }
    }

    /// Hermes' `session.branch` keeps the first `count` stored user/assistant
    /// rows with text, including rows the transcript hides (scaffolding,
    /// compaction summaries), so the displayed position undercounts. Count the
    /// stored rows instead; nil falls back to the displayed position.
    func storedBranchCount(through message: ChatMessage) async -> Int? {
        guard let target = storedMessageReferences[message.id]?.rowID, let storageID = sessionStorageID else {
            return nil
        }
        var cursor = TranscriptHistoryCursor(storageSessionID: storageID, profileID: sessionProfileID ?? profileScopeID)
        var rows: [[String: Any]] = []
        do {
            while cursor.hasMore {
                guard
                    let path = TranscriptHistoryPaging.pagePath(
                        sessionID: storageID, profileID: cursor.profileID,
                        limit: TranscriptHistoryPaging.maximumPageRowLimit, offset: cursor.nextOffset
                    ), let page = TranscriptHistoryPaging.page(from: try await sessionRPCClient.fetchHTTP(path))
                else { return nil }
                rows =
                    TranscriptHistoryPaging.advance(
                        &cursor, with: page, limit: TranscriptHistoryPaging.maximumPageRowLimit) + rows
            }
        } catch { return nil }
        var count = 0
        for row in rows {
            guard let role = row["role"] as? String, role == "user" || role == "assistant" else { continue }
            let content = row["content"]
            let text =
                (content as? String)
                ?? ((content as? [[String: Any]])?.compactMap { ($0["text"] as? String) ?? ($0["content"] as? String) }
                    .joined() ?? "")
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            count += 1
            if TranscriptHistoryPaging.rowID(row) == target { return count }
        }
        return nil
    }

    @discardableResult
    func resumeSession(
        _ session: HermesSession, reportFailure: Bool, profileID: String? = nil, reviewUnread: Bool = true
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        let task = startSessionResume(
            session, reportFailure: reportFailure, profileID: profileID, reviewUnread: reviewUnread)
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Select the identity and its cached transcript together before scheduling Hermes I/O.
    @discardableResult
    func startSessionResume(
        _ session: HermesSession, reportFailure: Bool, profileID: String? = nil, reviewUnread: Bool = true,
        isBotChatOpen: Bool = false, onComplete: ((Bool) -> Void)? = nil
    ) -> Task<Bool, Never> {
        let selectedAt = DispatchTime.now().uptimeNanoseconds
        sessionResumeTask?.cancel()
        cancelOpeningUnreadReview()
        let owningProfileID = Self.normalizedProfileID(profileID ?? session.profileID ?? profileScopeID)
        // The session queue uses Hermes' durable storage identity, whereas a
        // resume can expose a different runtime identity. Both identify the
        // same active conversation and must retain its unsent composer text.
        let isRefreshingActiveSession =
            (session.id == sessionID || session.id == sessionStorageID)
            && owningProfileID == Self.normalizedProfileID(sessionProfileID)
        let keepsStoredTranscript = isRefreshingActiveSession && isShowingReadOnlyStoredTranscript
        let seenStore = sidebarSessionSeenStore
        let seenAt = seenStore.seenAt(profileID: owningProfileID, sessionID: session.id)
        let reviewCutoff = Date()
        let needsUnreadReview =
            reviewUnread
            && (seenAt != nil || seenStore.isBaselined(profileID: owningProfileID))
        if !isRefreshingActiveSession || needsUnreadReview { unreadDividerMessageID = nil }
        if !isRefreshingActiveSession {
            sessionWorkspace = nil
            pendingWorktreeDirectory = nil
        }
        prepareLeavingTranscript()
        currentTurnRuntimeID = nil
        currentTurnAdmissionID = nil
        currentTurnExecutionID = nil
        currentTurnAuthorityEpoch = nil
        currentTurnExecutionGeneration = nil
        cacheLeavingTranscript()
        if let sessionStorageID {
            cacheAgentState(for: sessionStorageID)
        }
        // Reopening the selected session refreshes its transcript, but is not
        // a session change. Its composer belongs to that active conversation
        // and must survive navigation through a Control page or a repeated
        // click in the session queue.
        // Opening a Bot Chat mid-call hands the call to that Bot instead of hanging up.
        let handsVoiceOff = !isRefreshingActiveSession && profileID != nil && canHandOffVoice
        if !isRefreshingActiveSession {
            if !handsVoiceOff, !voiceAssistant.isResolvingSession { stopVoiceConversation() }
            saveComposerDraft()
            restoreComposerDraft(for: SessionComposerDraft.Key(profileID: owningProfileID, sessionID: session.id))

            detachInFlightBotActivities(as: .canceled, keepingSubmitted: true)
        }
        invalidateRuntimeModelOptionsRefresh(keepingCatalog: isRefreshingActiveSession)
        // A refresh re-reads at least as much history as the reader already
        // paged in, so refreshing never collapses the transcript they scrolled.
        let refreshedTranscriptRowCount = isRefreshingActiveSession ? (transcriptHistoryCursor?.nextOffset ?? 0) : 0
        cancelLiveTranscriptRetention()
        sessionResumeGeneration &+= 1
        conversationQueue = nil
        externalTurnWatchTask?.cancel()
        clearStoredSearch()
        storedTranscriptAttach = isRefreshingActiveSession && storedTranscriptAttach != nil ? .awaitingOwnership : nil
        pendingAttachedEvents.removeAll()
        transcriptTimelineTask?.cancel()
        transcriptTimelineTask = nil
        resetEffortTransition(keepingSessionReasoning: isRefreshingActiveSession)
        interruptGeneration &+= 1
        let resumeGeneration = sessionResumeGeneration
        sessionSwitchStartedAt = selectedAt
        sessionSwitchToken = UUID().uuidString
        sessionSwitchCachedLayoutRecorded = false
        sessionSwitchFreshLayoutRecorded = false
        let requestedStorageID = isRefreshingActiveSession ? (sessionStorageID ?? session.id) : session.id
        let previewKey = workspaceIdentity(profileID: owningProfileID, sessionID: requestedStorageID)
        let isUnprovenAlias =
            session.id == BotService.canonicalBotChatTitle
            || storageIDsByRuntimeID[requestedStorageID].map { $0 != requestedStorageID } == true
        if !isRefreshingActiveSession {
            sessionTranscriptPreview =
                isUnprovenAlias ? nil : openingPreview(for: previewKey, session: session, seenAt: seenAt)
        }
        positionsAtUnreadOnResume =
            needsUnreadReview && (!isRefreshingActiveSession || messages.isEmpty)
            && sessionTranscriptPreview?.isPreloaded != false
        let hasVisibleTranscript =
            sessionTranscriptPreview != nil || keepsStoredTranscript || (isRefreshingActiveSession && !messages.isEmpty)
        sessionTranscriptLoadState = hasVisibleTranscript ? .refreshing : .loading
        recordSessionSwitch(
            "selection", startedAt: selectedAt,
            extra: "cache_hit=\(sessionTranscriptPreview == nil ? 0 : 1)")
        let openingRowIDs =
            sessionTranscriptPreview?.rowIDs ?? (isRefreshingActiveSession ? transcriptMessageIDsByRowID : [:])
        let openingEntryID = sessionTranscriptPreview == nil ? nil : sessionTranscriptCache.entryID(for: previewKey)
        if !keepsStoredTranscript {
            transcriptHistoryCursor = nil
            transcriptTimeline = []
            replaceTranscriptRowIDs([:])
            clearMessagePins()
        }
        isLoadingEarlierTranscript = false
        isLoadingTranscriptHistory = false
        earlierTranscriptRetryAfter = nil
        if handsVoiceOff { rebindVoice(sessionID: session.id, profileID: owningProfileID) }
        sessionID = session.id
        sessionProfileID = owningProfileID
        kanbanAttributionSessionID = session.id
        activeBotProfileID = profileID
        activeBotDisplayName = profileID == nil ? nil : session.displayTitle
        if handsVoiceOff { greetVoiceHandoff() }
        // The old transcript belongs exclusively to the session that was just
        // left. Clear the visible projection before awaiting the new session's
        // resume response; otherwise the old conversation is rendered under
        // the new session ID during that request's loading window.
        if !isRefreshingActiveSession {
            messages = []
            todoPlan = nil
        }
        streamingText.clearPresentation()
        newSessionCreationAuthorized = false
        showClarification(nil)
        presentedClarificationRequestIDs = []
        turnClarificationRows.removeAll()
        desktopInteractions.card = nil
        desktopInteractions.connection = nil
        valuePrompt = nil
        valuePromptError = nil
        isRespondingToValuePrompt = false
        clarificationResponseError = nil
        approvalTitle = nil
        approvalText = nil
        approvalDetails = nil
        isRespondingToApproval = false
        isRespondingToClarification = false
        if !isRefreshingActiveSession {
            sessionModelOptionID = nil
            sessionModelValue = session.modelName
        } else if sessionModelValue == nil {
            sessionModelValue = session.modelName
        }
        sessionStorageID = requestedStorageID
        let workspaceKey = workspaceIdentity(profileID: owningProfileID, sessionID: session.id)
        pendingWorktreeDirectory = pendingWorktreeDirectories[workspaceKey]
        if !isRefreshingActiveSession { restorePendingSendIfPossible(for: composerDraftKey) }
        _ = restoreAgentState(for: session.id)
        isShowingSessions = false
        isSending = false
        status = .working
        interruptState = .idle
        isDiscardingStoppedTurn = false
        sendQueuedPromptAfterInterrupt = false
        reasoningState = nil
        reasoningFlushTask?.cancel()
        reasoningFlushTask = nil
        streamingReasoningBuffer = ""
        streamingMessageID = nil
        streamingMessageSessionID = nil
        streamingMessageIsVisionNotice = false
        // nil, not the "Untitled chat" placeholder, so later titles and auto-naming still apply.
        let resumedTitle = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        currentSessionTitle = resumedTitle.isEmpty ? nil : resumedTitle
        restorePendingApproval(for: [session.id])
        let context = SessionResumeContext(
            generation: resumeGeneration, startedAt: selectedAt, token: sessionSwitchToken,
            owningProfileID: owningProfileID, storageID: requestedStorageID, previewKey: previewKey,
            isBotChatOpen: isBotChatOpen,
            openingRowIDs: openingRowIDs, isRefresh: isRefreshingActiveSession, rowCount: refreshedTranscriptRowCount,
            canReadStoredHistory: !isUnprovenAlias && !requestedStorageID.isEmpty,
            reviewCutoff: needsUnreadReview ? reviewCutoff : nil, seenAt: seenAt)
        let task = Task { [weak self] in
            guard let self, context.generation == sessionResumeGeneration else { return false }
            async let botPreview: Void = finishOpeningBotPreview(
                for: previewKey, entryID: openingEntryID, session: session, seenAt: seenAt, generation: resumeGeneration
            )
            let loaded = await finishSessionResume(
                session, reportFailure: reportFailure, profileID: profileID, context: context)
            await botPreview
            if context.generation == sessionResumeGeneration {
                sessionResumeTask = nil
                if !Task.isCancelled { onComplete?(loaded) }
            }
            return loaded
        }
        sessionResumeTask = task
        return task
    }

    private struct SessionResumeContext {
        let generation: Int
        let startedAt: UInt64
        let token: String
        let owningProfileID: String?
        let storageID: String
        let previewKey: String
        let isBotChatOpen: Bool
        let openingRowIDs: [Int: UUID]
        let isRefresh: Bool
        let rowCount: Int
        let canReadStoredHistory: Bool
        let reviewCutoff: Date?
        let seenAt: Date?
    }

    private func finishSessionResume(
        _ session: HermesSession, reportFailure: Bool, profileID: String?, context: SessionResumeContext
    ) async -> Bool {
        let resumeGeneration = context.generation
        let switchToken = context.token
        let owningProfileID = context.owningProfileID
        let isRefreshingActiveSession = context.isRefresh
        sessionTranscriptCache.beginForegroundRead()
        defer {
            sessionTranscriptCache.endForegroundRead()
            if resumeGeneration == sessionResumeGeneration, storedTranscriptAttach == .publishing {
                storedTranscriptAttach = .awaitingOwnership
                pendingAttachedEvents.removeAll()
            }
        }
        do {
            try Task.checkCancellation()
            let connectionStartedAt = DispatchTime.now().uptimeNanoseconds
            try await sessionRPCClient.connect()
            recordSessionSwitch(
                "connect", startedAt: connectionStartedAt, generation: resumeGeneration, token: switchToken)
            try Task.checkCancellation()
            guard resumeGeneration == sessionResumeGeneration else { return false }
            var resumeParams: [String: Any] = [
                "session_id": session.id,
                "source": HermesFeatureIDs.sessionSource,
                // Page the transcript over REST instead of shipping it whole in
                // this response: long sessions produced multi-megabyte frames
                // and parsed thousands of rows nobody had scrolled to. Hermes
                // hydrates the model history in the background either way.
                "defer_history": true,
                "omit_messages": true,
            ]
            if let owningProfileID, !owningProfileID.isEmpty { resumeParams["profile"] = owningProfileID }
            let resumeStartedAt = DispatchTime.now().uptimeNanoseconds
            let workspaceRevision = sessionWorkspaceRevision
            let reasoningRevision = sessionReasoningRevision
            let resumeConnectionEpoch = isHermesConnected ? botSelectionConnectionEpoch : nil
            var requestedID = session.id
            let result: [String: Any]
            do {
                result = try await sessionRPCClient.request(
                    HermesFeatureIDs.ID.sessionResume.rawValue, params: resumeParams)
            } catch let error as NSError
                where context.isBotChatOpen && session.id == BotService.canonicalBotChatTitle
                && error.domain == "Hermes"
                && ((error.userInfo["HermesRPCCode"] as? Int) == 4007
                    || (error.userInfo["HermesReason"] as? String) == "not_found")
            {
                try Task.checkCancellation()
                guard resumeGeneration == sessionResumeGeneration, let owningProfileID else { return false }
                requestedID = try await HermesControlRPC(client: sessionRPCClient)
                    .createMissingBotChat(profileID: owningProfileID)
                try Task.checkCancellation()
                guard resumeGeneration == sessionResumeGeneration else { return false }
                resumeParams["session_id"] = requestedID
                result = try await sessionRPCClient.request(
                    HermesFeatureIDs.ID.sessionResume.rawValue, params: resumeParams)
            } catch let timeout as NSError where timeout.domain == "Hermes" && timeout.code == 408 {
                try Task.checkCancellation()
                guard resumeGeneration == sessionResumeGeneration, sessionID == session.id else { return false }
                storedTranscriptAttach = .awaitingOwnership
                if context.canReadStoredHistory {
                    do {
                        try await recoverStoredTranscript(for: session, context: context)
                    } catch HermesGateway.GatewayError.httpError(404) {
                        try Task.checkCancellation()
                        throw HermesGateway.GatewayError.httpError(404)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        DebugLog.write("model: stored transcript recovery failed")
                    }
                }
                try Task.checkCancellation()
                throw timeout
            }
            recordSessionSwitch("resume", startedAt: resumeStartedAt, generation: resumeGeneration, token: switchToken)
            try Task.checkCancellation()
            guard resumeGeneration == sessionResumeGeneration, sessionID == session.id else { return false }
            let reportedSessionID = (result["session_id"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedSessionID = (reportedSessionID?.isEmpty == false) ? reportedSessionID! : requestedID
            let info = result["info"] as? [String: Any] ?? result
            let reportedProfileID = Self.normalizedProfileID(
                result["profile"] as? String ?? info["profile_name"] as? String ?? info["profile"] as? String)
            let profileMatches =
                profileID == nil || reportedProfileID == nil || owningProfileID == reportedProfileID
            if context.isBotChatOpen, profileMatches, requestedID == BotService.canonicalBotChatTitle,
                let owningProfileID,
                !Self.resumeResponseProvesSessionOwnership(
                    requestedSessionID: requestedID, resolvedSessionID: resolvedSessionID, result: result)
            {
                // A stale roster may still only know the title after another client created the chat.
                // The registry must independently identify a title-based response's stored conversation.
                let registered = try? await HermesControlRPC(client: sessionRPCClient)
                    .existingBotChat(profileID: owningProfileID)
                try Task.checkCancellation()
                guard resumeGeneration == sessionResumeGeneration else { return false }
                if let registered,
                    Self.resumeResponseProvesSessionOwnership(
                        requestedSessionID: registered.id, resolvedSessionID: resolvedSessionID, result: result)
                {
                    requestedID = registered.id
                    resumeParams["session_id"] = registered.id
                }
            }
            // The response must prove it belongs to the conversation the user
            // opened. While another session is responding, the gateway can
            // resolve `session.resume` to that active session; adopting its
            // identity and transcript here would project one session's
            // conversation into another, so fail closed instead.
            guard
                profileMatches,
                Self.resumeResponseProvesSessionOwnership(
                    requestedSessionID: requestedID,
                    resolvedSessionID: resolvedSessionID,
                    result: result
                )
            else {
                guard resumeGeneration == sessionResumeGeneration, sessionID == session.id else { return false }
                let safeMessage =
                    profileMatches
                    ? "Hermes returned a different session than the one requested. Try opening it again."
                    : "Hermes returned a different bot profile than the one requested."
                sessionTranscriptLoadState = .failed(safeMessage)
                if reportFailure || isRefreshingActiveSession { status = .offline }
                if reportFailure, !isRefreshingActiveSession, !hasReadableStoredTranscript {
                    messages = [
                        ChatMessage(
                            role: .hermes, text: "I couldn't load that conversation: \(safeMessage)",
                            modelName: currentModelName)
                    ]
                    scrollToLatestMessageRequest &+= 1
                }
                DebugLog.write("model: session resume mismatch: requested \(session.id), resolved \(resolvedSessionID)")
                return false
            }
            if storedTranscriptAttach != nil { storedTranscriptAttach = .publishing }
            // The same conversation under its runtime identity keeps its call.
            if voiceSessionID == sessionID { voiceSessionID = resolvedSessionID }
            sessionID = resolvedSessionID
            kanbanAttributionSessionID = Self.kanbanAttributionAfterResume(
                requestedSessionID: requestedID,
                resolvedSessionID: resolvedSessionID
            )
            sessionStorageID =
                Self.stableSessionID(from: result) ?? (requestedID == session.id ? context.storageID : requestedID)
            storageIDsByRuntimeID[resolvedSessionID] = sessionStorageID
            if workspaceRevision == sessionWorkspaceRevision {
                applySessionWorkspace(result, owner: resolvedSessionID)
            }
            restorePendingApproval(for: [session.id, resolvedSessionID, sessionStorageID])
            persistActiveSessionID(sessionID)
            let model = [result["model"] as? String, result["model_name"] as? String]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
            if let model {
                currentModelName = model
                if let id = sessionModelOptionID {
                    let routedModel =
                        runtimeModelOptions.first(where: { $0.id == id })?.model
                        ?? id.firstIndex(of: "|").map { String(id[id.index(after: $0)...]) }
                    if routedModel != model {
                        sessionModelOptionID = nil
                    }
                }
                sessionModelValue = model
            }
            guard result["messages"] is [[String: Any]] else {
                throw HermesGateway.GatewayError.malformedResponse
            }
            // Apply the prompt snapshot before awaiting history. A live cancellation
            // during that read must win over the earlier resume response.
            restoreOpenConversationPrompts(from: result, for: resolvedSessionID)
            if reasoningRevision == sessionReasoningRevision, !applyReportedSessionReasoning(info) {
                refreshSessionReasoningVariant(afterConfirmedResume: true)
            }
            refreshRuntimeModelOptions(sessionID: resolvedSessionID, afterConfirmedResume: true)
            var transcriptRows = result["messages"]
            var attachedCursor: TranscriptHistoryCursor?
            var usedInlineFallback = false
            if TranscriptHistoryPaging.resumeResponseDefersTranscript(result),
                let storageID = sessionStorageID
            {
                let tail = try await loadTranscriptTail(
                    storageSessionID: storageID,
                    profileID: owningProfileID,
                    minimumRowCount: context.rowCount,
                    fallbackResumeParams: resumeParams
                )
                guard resumeGeneration == sessionResumeGeneration else { return false }
                transcriptRows = tail.rows
                attachedCursor = tail.cursor
                // Stored tail reads always return a cursor; inline resume does not.
                usedInlineFallback = tail.cursor == nil
            }
            let parseStartedAt = DispatchTime.now().uptimeNanoseconds
            let (parsed, references) = await Self.parseMessagesOffMain(
                transcriptRows,
                defaultBotProfileID: profileID,
                defaultBotDisplayName: profileID == nil ? nil : session.displayTitle
            )
            recordSessionSwitch("parse", startedAt: parseStartedAt, generation: resumeGeneration, token: switchToken)
            try Task.checkCancellation()
            guard resumeGeneration == sessionResumeGeneration else { return false }
            if isShowingReadOnlyStoredTranscript {
                transcriptTimelineTask?.cancel()
                transcriptTimelineTask = nil
                transcriptTimeline = []
                isLoadingEarlierTranscript = false
                isLoadingTranscriptHistory = false
            }
            transcriptHistoryCursor = attachedCursor
            let stable = Self.keepingMessageIDs(
                parsed, previous: context.openingRowIDs,
                previousMessages: sessionTranscriptPreview?.messages ?? (isRefreshingActiveSession ? messages : []))
            let renamed = Dictionary(
                parsed.rowIDs.compactMap { row, id in stable.rowIDs[row].map { (id, $0) } },
                uniquingKeysWith: { first, _ in first })
            let restored = RestoredTranscript(
                messages: stable.messages,
                rowIDs: stable.rowIDs, queuedRowIDs: parsed.queuedRowIDs,
                timestampedMessageIndices: parsed.timestampedMessageIndices,
                trailingActivity: parsed.trailingActivity)
            replaceTranscriptRowIDs(restored.rowIDs)
            storedMessageReferences = Dictionary(
                references.map { (renamed[$0.key] ?? $0.key, $0.value) }, uniquingKeysWith: { first, _ in first })
            let resolvedKey = workspaceIdentity(profileID: owningProfileID, sessionID: sessionStorageID)
            if sessionStorageID != BotService.canonicalBotChatTitle {
                sessionTranscriptCache.store(restored, references: storedMessageReferences, for: resolvedKey)
                if let id = sessionStorageID { prepareBotPreview(for: resolvedKey, sessionID: id) }
            }
            // A turn that went live while the transcript loaded keeps its row.
            let liveRow = streamingMessageID.flatMap { id in messages.first { $0.id == id } }
            // Mid-turn messages Hermes has not stored yet stay until it does.
            let pendingUserMessages =
                sessionStorageID
                .flatMap {
                    unconfirmedUserMessagesBySessionID.removeValue(
                        forKey: ProfileScopedID(profileID: owningProfileID, resourceID: $0))
                }
                .map { Self.missingUserMessages($0, from: restored.messages) } ?? []
            restoreSendRecovery(for: composerDraftKey)
            let pendingSends = reconcilePendingSends(
                for: composerDraftKey, transcript: restored, replacingTranscript: true)
            messages = pendingSends.mergingUnmatchedSends(into: restored) + [liveRow].compactMap { $0 }
            if let stop = sessionStopAttempts[composerDraftKey] {
                if stop.outcome == .accepted, stop.tailPending {
                    isDiscardingStoppedTurn = true
                }
                if stop.outcome == .failed {
                    interruptState = .failed("Hermes could not be interrupted. Try again.")
                } else if stop.outcome == .accepted, result["running"] as? Bool == true {
                    interruptState = .failed("Hermes still reports work in progress after Stop. Try Stop again.")
                }
            }
            let stashedTurnActivity = sessionStorageID.flatMap {
                inFlightTurnActivityBySessionID.removeValue(
                    forKey: ProfileScopedID(profileID: owningProfileID, resourceID: $0))
            }
            if let sessionStorageID {
                backgroundTurnOwners[ProfileScopedID(profileID: owningProfileID, resourceID: sessionStorageID)] = nil
            }
            let queue = HermesConversationQueue(snapshot: result)
            if liveRow == nil, (result["running"] as? Bool) == true, queue?.lostTurn == nil {
                currentTurnRuntimeID = resolvedSessionID
                currentTurnExecutionGeneration = result["execution_generation"] as? Int
                adoptRunningTurn(
                    inflight: result["inflight"] as? [String: Any],
                    activity: stashedTurnActivity ?? restored.trailingActivity)
            } else if liveRow == nil, !restored.trailingActivity.isEmpty {
                showExternalTurn(
                    restored.trailingActivity, generation: resumeGeneration, knownStopped: queue?.lostTurn != nil)
            }
            conversationQueue = queue
            // A pending redirect may outlive its original streaming turn.
            let redirectCorrectionID = sessionStorageID.flatMap { id -> UUID? in
                guard let redirect = redirectingPrompts[id], redirect.runtimeSessionID == sessionID,
                    redirect.profileID == owningProfileID
                else { return nil }
                return redirect.correctionID
            }
            let recoverableMessages: [ChatMessage]
            if streamingMessageID != nil {
                recoverableMessages = pendingUserMessages
            } else {
                recoverableMessages = pendingUserMessages.filter { $0.id == redirectCorrectionID }
            }
            if !recoverableMessages.isEmpty {
                let index = messages.firstIndex { $0.id == streamingMessageID } ?? messages.endIndex
                messages.insert(contentsOf: Self.missingUserMessages(recoverableMessages, from: messages), at: index)
            }
            let queuedMessages = pendingSends.queuedMessages
            if !queuedMessages.isEmpty { messages.append(contentsOf: queuedMessages) }
            guard resumeGeneration == sessionResumeGeneration, !Task.isCancelled else { return false }
            restorePendingClarification(for: [session.id, resolvedSessionID, sessionStorageID])
            restorePendingApproval(for: [session.id, resolvedSessionID, sessionStorageID])
            await preparePersistedBotActivities(
                for: [session.id, sessionStorageID, kanbanAttributionSessionID], generation: resumeGeneration)
            try Task.checkCancellation()
            guard resumeGeneration == sessionResumeGeneration, !hasShutDown else { return false }
            restoreBotDispatches(
                calls: restored.messages.flatMap(\.activity) + restored.trailingActivity,
                rows: transcriptRows as? [[String: Any]] ?? [])
            // Hermes' authoritative plan; todo events missed while detached never replay.
            if let state = result["todo_state"] as? [String: Any], let todos = state["todos"] as? [[String: Any]] {
                // Dated by its last write in the loaded tail; one older than the tail predates every prompt in it.
                let written = (restored.messages.flatMap(\.activity) + restored.trailingActivity)
                    .filter { ["todo_list", "todo"].contains($0.name) }.map(\.startedAt).max()
                applyTodos(
                    todos, sessionID: resolvedSessionID, revision: state["revision"] as? Int ?? 0,
                    updatedAt: written ?? .distantPast)
            }
            sessionTranscriptPreview = nil
            publishPendingAttachedEvents()
            // Only an explicit Bot open on the same uninterrupted connection can certify reuse.
            // An inline fallback is a second attach; the first reply cannot certify its runtime.
            if context.isBotChatOpen, !usedInlineFallback, let resumeConnectionEpoch,
                isHermesConnected, resumeConnectionEpoch == botSelectionConnectionEpoch,
                let owningProfileID, reportedSessionID == resolvedSessionID,
                !requestedID.isEmpty, requestedID != BotService.canonicalBotChatTitle
            {
                let storagePointers = [result["session_key"], result["stored_session_id"]].compactMap { $0 }
                if !storagePointers.isEmpty, storagePointers.allSatisfy({ ($0 as? String) == requestedID }) {
                    confirmedBotSelection = (
                        resumeGeneration, resumeConnectionEpoch, owningProfileID, resolvedSessionID, requestedID
                    )
                }
            }
            reviewOpeningUnread(for: session, context: context, transcript: parsed, cursor: attachedCursor)
            sessionTranscriptLoadState = .ready
            recordSessionSwitch(
                "fresh_publication", startedAt: context.startedAt, generation: resumeGeneration, token: switchToken)
            refreshSessionFast()
            cacheCurrentAgentState()
            refreshDelegationStatus()
            startDelegationMonitoring()
            if approvalText == nil, clarificationQuestion == nil, streamingMessageID == nil {
                status = .idle
            }
            drainQueuedPromptIfIdle()
            DebugLog.write(
                "model: resumed session \(session.id) (\(messages.count) messages, \(activeSubagents.count) rehydrated agents)"
            )
            Task { await refreshMessagePins() }
            return true
        } catch is CancellationError {
            recordSessionSwitch(
                "cancelled", startedAt: context.startedAt, generation: resumeGeneration, token: switchToken)
            if resumeGeneration == sessionResumeGeneration {
                sessionTranscriptLoadState = .failed("Conversation loading was canceled. Try again.")
                status = .offline
            }
            return false
        } catch {
            guard resumeGeneration == sessionResumeGeneration else { return false }
            let rpcError = error as NSError
            let notFound =
                (rpcError.domain == "Hermes" && (rpcError.userInfo["HermesRPCCode"] as? Int) == 4007)
                || (error as? HermesGateway.GatewayError).map {
                    if case .httpError(404) = $0 { return true }
                    return false
                } == true
            if notFound {
                sessionTranscriptCache.remove(context.previewKey)
                sessionTranscriptPreview = nil
                clearStoredTranscriptProjection()
            }
            sessionTranscriptLoadState = .failed("Hermes session data is unavailable. Try refreshing.")
            if effortCatalog == nil, !isLoadingRuntimeModelOptions {
                runtimeModelOptionsError = "Hermes could not load its model catalog."
            }
            if reportFailure, !isRefreshingActiveSession || notFound, !hasReadableStoredTranscript {
                status = .offline
                messages = [
                    ChatMessage(
                        role: .hermes,
                        text:
                            "I couldn't load that conversation: \(Self.safeUserDiagnostic(error.localizedDescription))",
                        modelName: currentModelName)
                ]
                scrollToLatestMessageRequest &+= 1
            } else if reportFailure || isRefreshingActiveSession || isShowingReadOnlyStoredTranscript {
                status = .offline
            }
            DebugLog.write("model: session resume failed: \(Self.safeUserDiagnostic(error.localizedDescription))")
            return false
        }
    }

    func cancelOpeningUnreadReview() {
        openingUnreadReviewTask?.cancel()
        openingUnreadReviewTask = nil
    }

    private func reviewOpeningUnread(
        for session: HermesSession, context: SessionResumeContext, transcript: RestoredTranscript,
        cursor: TranscriptHistoryCursor?
    ) {
        guard let cutoff = context.reviewCutoff else { return }
        let started = DispatchTime.now().uptimeNanoseconds
        let boundary = context.seenAt ?? .distantPast
        let profile = context.owningProfileID
        let loaded = SessionUnreadReplies.projectLoadedTail(
            transcript, cursor: cursor, sessionID: session.id, after: boundary, through: cutoff)
        if let loaded {
            let target = loaded.firstRowID.flatMap(loadedMessageID(forRowID:))
            if loaded.count == 0 || target != nil {
                finishOpeningUnreadReview(session, context: context, cutoff: cutoff, target: target)
                recordSessionSwitch(
                    "unread_review", startedAt: started, extra: "source=tail", generation: context.generation,
                    token: context.token)
                return
            }
        }
        // An unproven unread boundary must not keep a confirmed transcript loading.
        openingUnreadReviewTask = Task(priority: .utility) { [weak self] in
            guard let self, !Task.isCancelled, context.generation == sessionResumeGeneration else { return }
            defer {
                if context.generation == sessionResumeGeneration, !Task.isCancelled { openingUnreadReviewTask = nil }
            }
            do {
                let unread: SessionUnreadReplies.Projection
                if let loaded {
                    unread = loaded
                } else {
                    unread = try await sessionUnreadReplies.project(
                        session: session, profileID: profile, after: boundary, through: cutoff)
                }
                guard !Task.isCancelled, context.generation == sessionResumeGeneration else { return }
                var target: UUID?
                if let rowID = unread.firstRowID {
                    target = await loadTranscriptHistory(through: rowID)
                    guard target != nil else { throw HermesGateway.GatewayError.malformedResponse }
                } else if unread.count > 0 {
                    throw HermesGateway.GatewayError.malformedResponse
                }
                guard !Task.isCancelled, context.generation == sessionResumeGeneration else { return }
                finishOpeningUnreadReview(session, context: context, cutoff: cutoff, target: target)
                recordSessionSwitch(
                    "unread_review", startedAt: started, extra: "source=history", generation: context.generation,
                    token: context.token)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, context.generation == sessionResumeGeneration else { return }
                DebugLog.write(
                    "model: unread history unavailable: \(Self.safeUserDiagnostic(error.localizedDescription))")
            }
        }
    }

    private func finishOpeningUnreadReview(
        _ session: HermesSession, context: SessionResumeContext, cutoff: Date, target: UUID?
    ) {
        let seenStore = sidebarSessionSeenStore
        let profile = context.owningProfileID
        if unreadDividerMessageID != target { unreadDividerMessageID = target }
        guard seenStore.seenAt(profileID: profile, sessionID: session.id) == context.seenAt else { return }
        seenStore.markSeen(profileID: profile, sessionID: session.id, at: cutoff)
        if sessions.first(where: { $0.id == session.id && ($0.profileID ?? profileScopeID) == profile })?
            .lastUpdatedAt.map({ $0 <= cutoff }) ?? true
        {
            updateSessionActivity(sessionID: session.id, unread: false, profileID: profile)
        }
    }

    private func recoverStoredTranscript(for session: HermesSession, context: SessionResumeContext) async throws {
        func stillSelected() -> Bool {
            context.generation == sessionResumeGeneration && sessionID == session.id
                && sessionStorageID == context.storageID && sessionProfileID == context.owningProfileID
        }
        try Task.checkCancellation()
        guard stillSelected() else { throw CancellationError() }
        let tail = try await readStoredTranscriptTail(
            storageSessionID: context.storageID, profileID: context.owningProfileID ?? "default",
            minimumRowCount: context.rowCount, readOnly: true)
        try Task.checkCancellation()
        guard stillSelected() else { throw CancellationError() }
        // Keep the verified window on retry, including pages and row identity.
        // Still probe storage above so a 404 can evict it as before.
        guard !isShowingReadOnlyStoredTranscript else { return }
        let (parsed, references) = await Self.parseMessagesOffMain(
            tail.rows, defaultBotProfileID: activeBotProfileID, defaultBotDisplayName: activeBotDisplayName)
        try Task.checkCancellation()
        guard stillSelected() else { throw CancellationError() }
        guard !parsed.messages.isEmpty else { return }
        let stable = Self.keepingMessageIDs(
            parsed, previous: context.openingRowIDs,
            previousMessages: sessionTranscriptPreview?.messages ?? (context.isRefresh ? messages : []))
        let renamed = Dictionary(
            parsed.rowIDs.compactMap { row, id in stable.rowIDs[row].map { (id, $0) } },
            uniquingKeysWith: { first, _ in first })
        replaceTranscriptRowIDs(stable.rowIDs)
        transcriptHistoryCursor = tail.cursor
        storedMessageReferences = Dictionary(
            references.map { (renamed[$0.key] ?? $0.key, $0.value) }, uniquingKeysWith: { first, _ in first })
        messages = stable.messages
        sessionTranscriptPreview = nil
    }

    /// Sets the project the not-yet-created chat will start in (the new-chat project picker).
    func chooseNewChatProject(_ path: String) {
        guard sessionID == nil, newSessionCreationAuthorized, !isCreatingSession else { return }
        // A worktree chat expects its own folder back from Hermes; a picked project replaces it.
        pendingWorktreeDirectory = nil
        let previous = DesignOwner(self)
        newSessionProjectPath = path
        designDrafts.move(from: previous, to: DesignOwner(self))
        newSessionProjectWasPicked = true
        objectWillChange.send()
    }

    private func prepareLeavingTranscript() {
        if !hasShutDown, let sessionStorageID, let sessionID {
            let key = ProfileScopedID(profileID: sessionProfileID ?? profileScopeID, resourceID: sessionStorageID)
            let redirect = redirectingPrompts[sessionStorageID]
            let pendingCorrection =
                redirect?.runtimeSessionID == sessionID && redirect?.profileID == key.profileID
                ? redirect?.correctionID : nil
            if streamingMessageID != nil || pendingCorrection != nil {
                backgroundTurnOwners[key] = BackgroundTurnOwner(
                    runtimeID: sessionID, profileID: key.profileID,
                    epoch: gatewayReplayEpoch, sequence: gatewayReplayHistory.highest(for: sessionID),
                    admissionID: currentTurnRuntimeID == sessionID ? currentTurnAdmissionID : nil,
                    executionID: currentTurnRuntimeID == sessionID ? currentTurnExecutionID : nil,
                    authorityEpoch: currentTurnRuntimeID == sessionID ? currentTurnAuthorityEpoch : nil,
                    executionGeneration: currentTurnRuntimeID == sessionID ? currentTurnExecutionGeneration : nil)
                if streamingMessageID != nil {
                    inFlightTurnActivityBySessionID[key] = streamingTurnActivity
                    unconfirmedUserMessagesBySessionID[key] = Self.unconfirmedUserMessages(
                        messages, isStored: hasStoredTranscriptRow(for:))
                } else {
                    unconfirmedUserMessagesBySessionID[key] = messages.filter {
                        $0.id == pendingCorrection && !hasStoredTranscriptRow(for: $0.id)
                    }
                }
            }
        }
        commitStreamingMessage()
    }

    /// Keeps the transcript as the reader left it so returning shows it before the fresh resume lands.
    func cacheLeavingTranscript() {
        guard sessionTranscriptLoadState == .ready, sessionTranscriptPreview == nil,
            let id = sessionStorageID, id != BotService.canonicalBotChatTitle
        else { return }
        // These rows can still be withdrawn when the send returns to the composer.
        let owner = composerDraftKey
        let recoverableIDs = Set(
            pendingSessionSends.lazy.filter {
                $0.owner == owner && ($0.phase == .preparing || $0.phase == .submitting)
            }.map(\.message.id))
        let tail = messages.suffix(SessionTranscriptCache.messageLimit).filter { !recoverableIDs.contains($0.id) }
        let key = workspaceIdentity(profileID: sessionProfileID, sessionID: id)
        sessionTranscriptCache.refresh(
            RestoredTranscript(messages: tail, rowIDs: transcriptRowIDs(for: tail)),
            references: storedMessageReferences,
            for: key)
        prepareBotPreview(for: key, sessionID: id)
    }

    func newChat(projectPath: String? = nil, profileID: String? = nil) {
        externalTurnWatchTask?.cancel()
        cancelLiveTranscriptRetention()
        commitStreamingMessage()
        cacheLeavingTranscript()
        sessionWorkspace = nil
        pendingWorktreeDirectory = nil
        sessionResumeTask?.cancel()
        sessionResumeTask = nil
        cancelOpeningUnreadReview()
        transcriptTimelineTask?.cancel()
        transcriptTimelineTask = nil
        sessionTranscriptPreview = nil
        sessionTranscriptLoadState = .ready
        detachInFlightBotActivities(as: .canceled, keepingSubmitted: true)
        commitStreamingMessage()
        streamingMessageFlushTask?.cancel()
        streamingMessageFlushTask = nil
        streamingMessageGeneration &+= 1
        if let sessionStorageID {
            cacheAgentState(for: sessionStorageID)
        }
        if !voiceAssistant.isResolvingSession { stopVoiceConversation() }
        saveComposerDraft()
        sessionResumeGeneration &+= 1
        conversationQueue = nil
        clearStoredSearch()
        storedTranscriptAttach = nil
        pendingAttachedEvents.removeAll()
        resetEffortTransition()
        workspaceStartup.newChatStarted()
        restoreGeneration &+= 1
        interruptGeneration &+= 1
        delegationMonitoringTask?.cancel()
        delegationMonitoringTask = nil
        sessionID = nil
        unreadDividerMessageID = nil
        activeBotProfileID = nil
        activeBotDisplayName = nil
        sessionProfileID = profileID ?? profileScopeID
        sessionStorageID = nil
        kanbanAttributionSessionID = nil
        replaceTranscriptRowIDs([:])
        clearMessagePins()
        newSessionCreationAuthorized = true
        // A new chat has no session catalog; reload the global one or effort stays unavailable.
        refreshRuntimeModelOptions()
        newSessionProjectPath = projectPath
        newSessionProjectWasPicked = false
        restoreComposerDraft(for: composerDraftKey)
        showClarification(nil)
        presentedClarificationRequestIDs = []
        turnClarificationRows.removeAll()
        desktopInteractions.card = nil
        desktopInteractions.connection = nil
        valuePrompt = nil
        valuePromptError = nil
        isRespondingToValuePrompt = false
        clarificationResponseError = nil
        approvalTitle = nil
        approvalText = nil
        approvalDetails = nil
        isRespondingToApproval = false
        isRespondingToClarification = false
        defaults.removeObject(forKey: lastSessionIDKey(for: sessionProfileID ?? profileScopeID))
        currentSessionTitle = nil
        currentModelName = nil
        let selection = lastComposerSelection(for: draftProfileID)
        sessionModelOptionID = selection.model?.id
        sessionModelValue = selection.model?.displayName
        draftReasoningVariant = selection.reasoning
        messages = []
        activeToolCalls = []
        reasoningState = nil
        reasoningFlushTask?.cancel()
        reasoningFlushTask = nil
        streamingReasoningBuffer = ""
        recentEvents = []
        streamingMessageID = nil
        streamingMessageSessionID = nil
        streamingResponseStartedAt = nil
        streamingMessageBuffer = ""
        streamingMessagePendingPresentationDelta = ""
        streamingMessagePublishedSuffix = ""
        conversationActivityPhase = .idle
        streamingMessageIsVisionNotice = false
        isSending = false
        status = .idle
        interruptState = .idle
        isDiscardingStoppedTurn = false
        sendQueuedPromptAfterInterrupt = false
        isShowingSessions = false
        activeSubagents = []
        sessionAgents = []
        agentActivities = []
        synthesizedSubagentIDs = []
    }

    /// Creates the project-scoped session immediately after a directory is
    /// selected, so the Projects action has an observable result before the
    /// first prompt is typed.
    func startNewChat(in projectPath: String, profileID: String? = nil) async {
        newChat(projectPath: projectPath, profileID: profileID)
        sessionProjectionState = .loading
        do {
            try await sessionRPCClient.connect()
            _ = try await createAuthorizedSession(source: HermesFeatureIDs.sessionSource)
        } catch {
            sessionProjectionState = .failed(safeMessage: "Hermes could not start a new session. Try again.")
            DebugLog.write(
                "model: project chat creation failed: \(Self.safeUserDiagnostic(error.localizedDescription))")
        }
    }

    func startNewChat(
        in projectPath: String, prefill: String, isCurrent: @escaping () -> Bool
    ) async throws -> (id: String, generation: Int) {
        guard isCurrent() else { throw CancellationError() }
        guard voiceRecorderSessionID == nil, !voiceState.isNativeConversationActive else {
            throw ProjectLinkError.recordingActive
        }
        newChat(projectPath: projectPath)
        let generation = sessionResumeGeneration
        let key = composerDraftKey
        let valid = { isCurrent() && self.sessionResumeGeneration == generation }
        sessionProjectionState = .loading
        do {
            guard valid(), sessionID == nil else { throw CancellationError() }
            try await sessionRPCClient.connect()
            guard valid(), sessionID == nil else { throw CancellationError() }
            let id = try await createAuthorizedSession(
                source: HermesFeatureIDs.sessionSource, linkPrefill: (prefill, valid))
            guard valid(), sessionID == id, navigationSessionID != nil else { throw CancellationError() }
            return (id, generation)
        } catch {
            if sessionResumeGeneration == generation, composerDraftKey == key {
                sessionProjectionState =
                    valid() ? .failed(safeMessage: "Hermes could not start a new session. Try again.") : .empty
            }
            guard valid() else { throw CancellationError() }
            throw error
        }
    }

    static func failedOrStale<Value: Equatable & Sendable>(_ state: HermesProjectionState<Value>, safeMessage: String)
        -> HermesProjectionState<Value>
    {
        switch state {
        case .ready(let value), .stale(let value, _): return .stale(value, safeMessage: safeMessage)
        default: return .failed(safeMessage: safeMessage)
        }
    }

    /// Background session refreshes keep the last authoritative list visible.
    /// Only a projection without a successful value may enter the loading state.
    static func refreshingProjectionState<Value: Equatable & Sendable>(_ state: HermesProjectionState<Value>)
        -> HermesProjectionState<Value>
    {
        switch state {
        case .ready(let value), .stale(let value, _):
            return .stale(value, safeMessage: "Refreshing conversations…")
        default:
            return .loading
        }
    }

    func cacheAgentState(for sessionID: String) {
        guard !sessionID.isEmpty else { return }
        agentStateBySessionID[sessionID] = SessionAgentState(
            activeToolCalls: activeToolCalls,
            recentEvents: recentEvents,
            sessionAgents: sessionAgents,
            activeSubagents: activeSubagents,
            agentActivities: agentActivities,
            synthesizedSubagentIDs: synthesizedSubagentIDs
        )
        if agentStateBySessionID.count > SessionAgentStateRetention.maximumSessionCount {
            agentStateBySessionID = SessionAgentStateRetention.pruned(agentStateBySessionID)
        }
        scheduleAgentStateCommit(agentStateBySessionID, immediate: true)
    }

    /// Makes one session snapshot the sole owner of the visible agent board.
    /// Missing snapshots deliberately produce an empty board so another
    /// session's agents can never leak into a newly opened conversation.
    @discardableResult
    func restoreAgentState(for sessionID: String) -> Bool {
        guard let state = agentStateBySessionID[sessionID] else {
            activeToolCalls = []
            recentEvents = []
            sessionAgents = []
            activeSubagents = []
            agentActivities = []
            synthesizedSubagentIDs = []
            return false
        }
        activeToolCalls = state.activeToolCalls
        recentEvents = state.recentEvents
        sessionAgents = state.sessionAgents
        // Persisted spawn rows are history, not proof that a worker is still
        // live. Only a current delegation.status result or fresh subagent.*
        // event may populate the live map.
        activeSubagents = []
        agentActivities = state.agentActivities
        synthesizedSubagentIDs = state.synthesizedSubagentIDs
        reconcileRestoredWorkers()
        return true
    }

    func markResponseRead() { hasUnreadResponse = false }

    func markPopoverVisible() {
        isPopoverVisible = true
        if hasUnreadResponse { hasUnreadResponse = false }
    }

    /// Debug-only fixture activation. It uses the same session ownership
    /// boundary as gateway events so the streaming fixture can exercise the
    /// production `message.start`/delta/complete path without touching the
    /// transcript array per delta.
    func prepareScrollPerformanceFixtureSession(_ session: HermesSession) {
        sessionID = session.id
        sessionStorageID = session.id
        sessionProfileID = session.profileID
        kanbanAttributionSessionID = session.id
        status = .idle
    }

    func markUnreadUpdate() {
        guard !isPopoverVisible else { return }
        hasUnreadResponse = true
    }

    /// User messages after the last row Hermes returned: sent live, not yet
    /// confirmed by a reload.
    static func unconfirmedUserMessages(_ messages: [ChatMessage], isStored: (UUID) -> Bool) -> [ChatMessage] {
        let start = (messages.lastIndex { isStored($0.id) }).map { $0 + 1 } ?? 0
        return messages[start...].filter { $0.role == .user }
    }

    /// `pending` minus what Hermes now stores; a stored row may carry extra
    /// context after the typed text, or several steers joined into one.
    static func missingUserMessages(_ pending: [ChatMessage], from restored: [ChatMessage]) -> [ChatMessage] {
        let stored = restored.filter { $0.role == .user }.map(\.text)
        return pending.filter { message in
            let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return false }
            let pendingContent = UserMessageAttachments.split(text)
            return !stored.contains { storedText in
                if storedText.contains(text) { return true }
                guard !pendingContent.names.isEmpty else { return false }
                let storedContent = UserMessageAttachments.split(storedText)
                return pendingContent.names.allSatisfy { storedContent.names.contains($0) }
                    && (pendingContent.text.isEmpty || storedContent.text.contains(pendingContent.text))
            }
        }
    }
}
