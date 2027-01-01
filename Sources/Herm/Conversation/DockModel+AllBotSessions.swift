import Foundation

extension DockModel {
    static let allBotSessionsLimit = 100
    static let transcriptPreloadLimit = 8

    var hasOlderAllBotSessions: Bool { firstAllBotPageIsFull && allBotHistoryOffset != nil }

    func loadOlderAllBotSessions() async {
        guard !hasShutDown, hasOlderAllBotSessions, let offset = allBotHistoryOffset, !allBotHistoryLoading else {
            return
        }
        allBotHistoryLoading = true
        defer { allBotHistoryLoading = false }
        let connection = gateway?.connectionIdentity
        let revision = allBotHistoryRevision
        do {
            let page = try await interruptRPC.sidebarSessionHistory(profileID: nil, offset: offset)
            guard !Task.isCancelled, !hasShutDown, connection == gateway?.connectionIdentity,
                revision == allBotHistoryRevision
            else { return }
            allBotHistoryOffset = page.next
            allBotHistoryRows = Self.mergingSidebarHistory(page.rows, with: allBotHistoryRows)
            switch allBotSessionsState {
            case .ready(let rows):
                allBotSessionsState = .ready(Self.mergingSidebarHistory(rows, with: allBotHistoryRows))
            case .stale(let rows, let message):
                allBotSessionsState = .stale(
                    Self.mergingSidebarHistory(rows, with: allBotHistoryRows), safeMessage: message)
            default: break
            }
        } catch {
            guard !Task.isCancelled, !hasShutDown, connection == gateway?.connectionIdentity,
                revision == allBotHistoryRevision
            else { return }
            actionErrors.report("Could not load more conversations", error: error)
        }
    }

    func resetAllBotHistory() {
        allBotHistoryRevision &+= 1
        allBotHistoryRows = []
        allBotHistoryOffset = Self.allBotSessionsLimit
    }

    nonisolated static func mergingSidebarHistory(_ recent: [HermesSession], with older: [HermesSession])
        -> [HermesSession]
    {
        var seen = Set<ProfileScopedID>()
        return SidebarAgentGrouping.sortedNewestFirst(
            (recent + older).filter { seen.insert($0.scopedID).inserted }, tieBreakByID: true)
    }
    private static let earlyTranscriptPreloadLimit = 2
    /// Loads every bot's recent sessions in one request. One read runs at a
    /// time, and reads closer together than the refresh interval are skipped
    /// unless forced.
    func loadAllBotSessions(force: Bool = false) {
        guard allBotSessionsTask == nil else { return }
        if force { resetAllBotHistory() }
        if !force, let loadedAt = allBotSessionsLoadedAt,
            Date().timeIntervalSince(loadedAt)
                < syncPolicy.allProfilesInterval(native: sessionRPCClient.nativeVerified)
        {
            return
        }
        allBotSessionsTask = Task(priority: force ? .userInitiated : .utility) { @MainActor [weak self] in
            guard let self else { return }
            defer { allBotSessionsTask = nil }
            let startedAt = Date()
            if !force {
                guard await sessionTranscriptCache.waitForBackgroundReadWindow() else { return }
            }
            do {
                let previous: [HermesSession]
                switch allBotSessionsState {
                case .ready(let rows), .stale(let rows, _): previous = rows
                case .loading, .empty, .unavailable, .failed: previous = []
                }
                let scanScope = profileScopeID
                func identity(_ row: HermesSession) -> ProfileScopedID {
                    ProfileScopedID(profileID: row.profileID ?? scanScope ?? "default", resourceID: row.id)
                }
                let previousActivity: [ProfileScopedID: (working: Bool?, unread: Bool?)] = Dictionary(
                    previous.filter { $0.isWorking || $0.hasUnreadUpdate }.map {
                        (identity($0), (working: $0.isWorking ? true : nil, unread: $0.hasUnreadUpdate ? true : nil))
                    }, uniquingKeysWith: { first, _ in first })
                allBotScanActivity = previousActivity.merging(allBotPendingActivity) { _, pending in pending }
                defer { allBotScanActivity = nil }
                let body = try await interruptRPC.allProfileSidebarSessions(limit: Self.allBotSessionsLimit)
                let response = UncheckedTranscriptValue(value: body)
                let scanned = try await Task.detached(priority: .utility) {
                    try Self.parseAllBotSessions(response.value)
                }.value
                // A changed list redraws the sidebar, so a background scan waits out a scroll.
                if !force { guard await DockScrollActivity.waitForInputIdle() else { return } }
                guard !Task.isCancelled, !hasShutDown else { return }
                let incomplete =
                    !(body["errors"] as? [[String: Any]] ?? []).isEmpty
                    || !(body["storage"] as? [String: String] ?? [:]).isEmpty
                let scannedIDs = Set(scanned.map(identity))
                let retained =
                    incomplete
                    ? previous.filter {
                        let delta = allBotScanActivity?[identity($0)]
                        return !scannedIDs.contains(identity($0))
                            && ((delta?.working ?? $0.isWorking) || (delta?.unread ?? $0.hasUnreadUpdate))
                    } : []
                firstAllBotPageIsFull = Self.sidebarResponseHasFullPage(body)
                let loaded = Self.mergingSidebarHistory(scanned + retained, with: allBotHistoryRows).map { row in
                    guard let delta = allBotScanActivity?[identity(row)] else { return row }
                    return HermesSession(
                        id: row.id, profileID: row.profileID, title: row.title, preview: row.preview,
                        startedAt: row.startedAt, updatedAt: row.updatedAt, messageCount: row.messageCount,
                        source: row.source, isHidden: row.isHidden, isWorking: delta.working ?? row.isWorking,
                        hasUnreadUpdate: delta.unread ?? row.hasUnreadUpdate, isPinned: row.isPinned,
                        modelName: row.modelName, hasBotChatRoot: row.hasBotChatRoot)
                }
                allBotPendingActivity =
                    incomplete
                    ? (allBotScanActivity ?? [:]).filter { !scannedIDs.contains($0.key) }
                    : [:]
                allBotSessionsLoadedAt = Date()
                let projection: HermesProjectionState<[HermesSession]> =
                    incomplete
                    ? .stale(loaded, safeMessage: "Some profile histories are unavailable.")
                    : loaded.isEmpty ? .empty : .ready(loaded)
                if projection != allBotSessionsState { allBotSessionsState = projection }
                DebugLog.writePerformance(
                    "sidebar all_bot_sessions rows=\(loaded.count) ms=\(Int(Date().timeIntervalSince(startedAt) * 1000))"
                )
                scheduleTranscriptPreload(scanned: loaded)
            } catch is CancellationError {
                return
            } catch {
                allBotSessionsState = Self.failedOrStale(
                    allBotSessionsState, safeMessage: "Hermes session data is unavailable. Try refreshing.")
                DebugLog.write(
                    "model: all-bot sessions failed: \(Self.safeUserDiagnostic(error.localizedDescription))")
                scheduleTranscriptPreload(scanned: [])
            }
        }
    }

    func scheduleTranscriptPreload(scanned: [HermesSession]? = nil, priority: (HermesSession, String)? = nil) {
        guard !hasShutDown else { return }
        if let (row, owner) = priority {
            // Coalesce turn boundaries that arrive during a read, including start followed by completion.
            pendingTranscriptRefreshes.removeAll { $0.0.id == row.id && $0.1 == owner }
            if pendingTranscriptRefreshes.count >= Self.transcriptPreloadLimit {
                pendingTranscriptRefreshes.removeFirst()
            }
            pendingTranscriptRefreshes.append((row, owner))
        }
        guard sessionTranscriptPreloadTask == nil else { return }
        let scope = profileScopeID
        sessionTranscriptPreloadTask = Task(priority: .utility) { @MainActor [weak self] in
            guard let self else { return }
            defer {
                sessionTranscriptPreloadTask = nil
                pendingTranscriptRefreshes.removeAll()
                // The cross-profile scan may finish while the first recents are warming.
                if scanned == nil, priority == nil, !Task.isCancelled, profileScopeID == scope,
                    case .ready(let rows) = allBotSessionsState
                {
                    scheduleTranscriptPreload(scanned: rows)
                }
            }
            guard await sessionTranscriptCache.waitForBackgroundReadWindow(),
                !hasShutDown, profileScopeID == scope
            else { return }
            if priority == nil {
                await preloadSessionTranscripts(
                    preloadCandidates(scanned: scanned, scope: scope), scope: scope,
                    limit: scanned == nil ? Self.earlyTranscriptPreloadLimit : Self.transcriptPreloadLimit)
            }
            while !pendingTranscriptRefreshes.isEmpty, !Task.isCancelled, !hasShutDown, profileScopeID == scope {
                let (row, owner) = pendingTranscriptRefreshes.removeFirst()
                guard sessionTranscriptCache.contains(workspaceIdentity(profileID: owner, sessionID: row.id)) else {
                    continue
                }
                await preloadSessionTranscripts([(row, owner)], scope: scope, limit: 1)
            }
        }
    }

    private func preloadCandidates(scanned: [HermesSession]?, scope: String?) -> [(HermesSession, String?)] {
        let pins = pinnedSessions.map { $0.withPinned(true, profileID: $0.profileID) }
        let current = (pins + sessions.prefix(Self.transcriptPreloadLimit * 2)).map {
            ($0, $0.profileID ?? scope)
        }
        let localIDs = Set(
            current.compactMap { row, owner in
                owner.map { ProfileScopedID(profileID: $0, resourceID: row.id) }
            })
        let remote = (scanned ?? []).compactMap { session -> (HermesSession, String?)? in
            guard let profile = Self.normalizedProfileID(session.profileID), !localIDs.contains(session.scopedID) else {
                return nil
            }
            return (session, profile)
        }
        let main =
            isBotModeLoaded
            ? botMode.bots.filter { !$0.isHidden && $0.chat != nil }.map(botChatSession) : []
        let pool = current + remote + main
        return
            pool.filter { $0.0.isWorking } + pool.filter { $0.0.isPinned }
            + main + current + remote
    }

    private func preloadSessionTranscripts(_ candidates: [(HermesSession, String?)], scope: String?, limit: Int) async {
        var seen = Set<String>()
        var attempted = 0
        for (session, profile) in candidates {
            guard !Task.isCancelled, !hasShutDown, profileScopeID == scope
            else { return }
            guard let profile = Self.normalizedProfileID(profile) else { continue }
            let key = workspaceIdentity(profileID: profile, sessionID: session.id)
            guard seen.insert(key).inserted, session.id != BotService.canonicalBotChatTitle,
                key != transcriptPresentationID, sessionTranscriptCache.needsPreload(session, for: key)
            else { continue }
            guard attempted < limit else { return }
            while isRestoringSession {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
            guard await sessionTranscriptCache.waitForBackgroundReadWindow(),
                !Task.isCancelled, !hasShutDown, profileScopeID == scope
            else { return }
            guard key != transcriptPresentationID, sessionTranscriptCache.needsPreload(session, for: key) else {
                continue
            }
            let previousID = sessionTranscriptCache.entryID(for: key)
            // Cold opens can join the full first page. Refreshes only need the recent text.
            let refreshing = previousID != nil
            let pageSize =
                refreshing ? TranscriptHistoryPaging.pageRowLimit : TranscriptHistoryPaging.conversationBufferRowLimit
            guard
                let path = TranscriptHistoryPaging.pagePath(
                    sessionID: session.id, profileID: profile, limit: pageSize,
                    offset: 0, inlineImages: !refreshing)
            else { continue }
            attempted += 1
            HermPerformanceRecorder.mark("preload.attempted")
            do {
                let token = sessionTranscriptCache.beginPreload(for: key)
                defer { sessionTranscriptCache.endPreload(token, for: key) }
                let response = try await sessionTranscriptCache.warmFirstPage(path: path, client: sessionRPCClient)
                guard let page = TranscriptHistoryPaging.page(from: response) else {
                    throw HermesGateway.GatewayError.malformedResponse
                }
                if let resolved = response["session_id"] as? String, resolved != session.id {
                    // Prefix resolution and compaction redirects require foreground ownership proof.
                    continue
                }
                if let owner = response["profile"] as? String, owner != profile {
                    throw HermesGateway.GatewayError.malformedResponse
                }
                guard await DockScrollActivity.waitForInputIdle(), profileScopeID == scope else { return }
                let previewRows = Array(page.rows.suffix(TranscriptHistoryPaging.pageRowLimit))
                let started = DispatchTime.now().uptimeNanoseconds
                let rows = await Self.projectStoredRowsOffMain(previewRows, priority: .utility)
                let (restored, references) = await Self.parseMessagesOffMain(
                    rows, defaultBotProfileID: nil, defaultBotDisplayName: nil, priority: .utility)
                HermPerformanceRecorder.recordWork(
                    "preload.parse", milliseconds: Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000)
                guard await sessionTranscriptCache.waitForBackgroundReadWindow(),
                    !Task.isCancelled, !hasShutDown, profileScopeID == scope, key != transcriptPresentationID,
                    sessionTranscriptCache.isCurrentPreload(token, for: key)
                else { continue }
                sessionTranscriptCache.preload(
                    restored, references: references, for: key,
                    readCoverage: Self.preloadReadCoverage(
                        page, response: response, session: session, profile: profile, pageSize: pageSize),
                    session: session, replacing: previousID)
                prepareBotPreview(for: key, sessionID: session.id)
                guard !session.isWorking, let entry = sessionTranscriptCache.entryID(for: key), entry != previousID,
                    let preview = sessionTranscriptCache.value(for: key)
                else { continue }
                await ConversationMarkdownPrefetch.prepareOpening(preview.messages) {
                    !self.hasShutDown && self.profileScopeID == scope
                        && self.sessionTranscriptCache.foregroundReads == 0
                        && self.sessionTranscriptCache.entryID(for: key) == entry
                        && self.transcriptPresentationID != key && DockScrollActivity.remainingInputSettle() == 0
                }
            } catch is CancellationError {
                return
            } catch {
                DebugLog.write(
                    "model: transcript preload failed: \(Self.safeUserDiagnostic(error.localizedDescription))")
            }
        }
    }

    /// Only a complete, dated page for the exact owner can establish a read tail.
    private static func preloadReadCoverage(
        _ page: TranscriptHistoryPaging.Page, response: [String: Any], session: HermesSession, profile: String,
        pageSize: Int
    ) -> SessionTranscriptPreview.ReadCoverage? {
        guard response["session_id"] as? String == session.id, response["profile"] as? String == profile,
            page.returned == page.rows.count,
            page.returned <= pageSize,
            !page.isPaginated || page.returned < pageSize,
            page.rows.allSatisfy({ TranscriptHistoryPaging.rowID($0) != nil && $0["role"] is String }),
            let updatedAt = session.lastUpdatedAt
        else { return nil }
        let timestamps = page.rows.compactMap { ($0["timestamp"] as? NSNumber)?.doubleValue }
        guard timestamps.count == page.rows.count, timestamps.allSatisfy(\.isFinite), let latest = timestamps.max()
        else { return nil }
        return .init(updatedAt: updatedAt, latestRowAt: Date(timeIntervalSince1970: latest))
    }

    /// Parses `/api/profiles/sessions/sidebar`. A failed scan omits
    /// `recents.sessions`, so that shape throws instead of reading as empty.
    nonisolated static func parseAllBotSessions(_ body: [String: Any], fallbackProfileID: String? = nil) throws
        -> [HermesSession]
    {
        guard let recents = body["recents"] as? [String: Any],
            let rows = recents["sessions"] as? [[String: Any]]
        else {
            throw HermesGateway.GatewayError.malformedResponse
        }
        var seen = Set<ProfileScopedID>()
        return rows.compactMap { row in
            guard !isModellessFeed(row),
                let session = parseSession(
                    row, profileID: normalizedProfileID(row["profile"] as? String) ?? fallbackProfileID),
                seen.insert(session.scopedID).inserted
            else { return nil }
            return session
        }
    }

    static func sidebarResponseHasFullPage(_ body: [String: Any]) -> Bool {
        let recents = body["recents"] as? [String: Any]
        return ((recents?["sessions"] as? [[String: Any]])?.count ?? 0) >= allBotSessionsLimit
    }
}
