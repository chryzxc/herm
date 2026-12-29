import Combine
import Foundation
import Testing

@testable import Herm

@MainActor
struct PerformanceAuditRegressionTests {
    @Test func chatObserversReactOnlyToTheirOwnInputs() async throws {
        let model = DockModel(initialSessionID: "current", loadArchives: false)
        defer { model.shutdown() }
        model.status = .working
        var pins = 0
        var replies = 0
        var artifacts = 0
        var effort = 0
        var sidebar = 0
        let subscriptions = [
            model.messagePinFeedbackChanges.sink { pins += 1 },
            model.richReplySessionChanges.sink { replies += 1 },
            model.artifactPresentationChanges.sink { artifacts += 1 },
            model.composerModelLabelChanges.sink { effort += 1 },
            model.sidebarPresentationChanges.sink { sidebar += 1 },
        ]
        model.status = .working
        model.activityPresentationRevision += 1
        #expect(sidebar == 0 && pins == 0 && replies == 0 && artifacts == 0)
        model.messagePinMutationFeedback = .init(error: nil)
        #expect(pins == 1 && replies == 0 && artifacts == 0)
        model.sessionStorageID = "stored"
        model.sessionStorageID = "stored"
        #expect(replies == 1 && artifacts == 1 && sidebar == 1)
        model.isSending = true
        #expect(artifacts == 2 && replies == 1)
        model.pendingSessionFastEnabled = true
        try await Task.sleep(for: .milliseconds(20))
        #expect(effort == 1)
        withExtendedLifetime(subscriptions) {}
    }

    @Test func repeatedFailuresStayQuietAndReportScopesRecoverIndependently() {
        let control = ControlCenterModel()
        let key = control.projectSessionsProjectionKey(for: "example")
        var sidebar = 0
        var usage = 0
        var publications = 0
        let subscriptions = [
            control.sidebarPresentationChanges.sink { sidebar += 1 },
            control.usagePresentationChanges.sink { usage += 1 },
            control.objectWillChange.sink { publications += 1 },
        ]
        control.recordProjectionSuccess(key, count: 3)
        control.recordProjectionFailure(key, error: "Offline")
        let firstFailure = publications
        control.recordProjectionFailure(key, error: "Offline")
        #expect(publications == firstFailure && sidebar == 1 && usage == 0)
        if case .stale(let count, _) = control.projectionStates[key] {
            #expect(count == 3)
        } else {
            Issue.record("The last successful count should survive a failed refresh")
        }
        control.recordProjectionSuccess(key, count: 4)
        #expect(sidebar == 2 && control.projectionStates[key] == .ready(4))
        control.beginProjectionRefresh("usage.year")
        control.recordProjectionSuccess("usage.year", count: 1)
        #expect(usage == 2 && sidebar == 2)
        withExtendedLifetime(subscriptions) {}
    }

    @Test func draftEditsOnlyInvalidateShortcutsWhenSavedMembershipChanges() {
        let store = QuickDraftStore()
        var updates = 0
        let subscription = store.savedPromptIDChanges(for: "one").sink { updates += 1 }
        var draft = QuickDraftRecord(destination: QuickDestination(profileID: "one"), text: "Draft")
        store.save(draft)
        store.save(.init(destination: .init(profileID: "two"), text: "Other", savedName: "Saved"))
        #expect(updates == 0)
        draft.savedName = "Template"
        store.save(draft)
        draft.text = "Edited"
        store.save(draft)
        #expect(updates == 1)
        store.remove(draft)
        #expect(updates == 2)
        withExtendedLifetime(subscription) {}
    }

    @Test func workspaceSearchListsOnceForABurstAndClearingCancelsTheRead() async {
        let client = HeldActivityClient()
        client.listedSessions = [["id": "first", "title": "Alpha"], ["id": "last", "title": "ABC"]]
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.search("a")
        let old = control.searchGeneration
        control.search("ab")
        control.search("abc")
        control.cancelSearch(ifCurrent: old)
        await control.searchTask?.value
        #expect(client.requestCount == 1 && !control.isSearching)
        #expect(control.searchResults.map(\.id) == ["session:last"])
        control.search("another")
        let pending = control.searchTask
        control.search("  ")
        await pending?.value
        #expect(client.requestCount == 1 && control.searchResults.isEmpty && !control.isSearching)
        control.search("hidden")
        let hidden = control.searchTask
        control.cancelSearch(ifCurrent: control.searchGeneration)
        await hidden?.value
        #expect(client.requestCount == 1 && control.searchTask == nil && !control.isSearching)
    }

    @MainActor @Test func demandRemainsVisibleUntilLastHostHides() {
        let demand = DockPresentationDemand()
        let first = UUID()
        let second = UUID()
        demand.update(first, visible: true)
        demand.update(second, visible: true)
        demand.update(first, visible: false)
        #expect(demand.hasVisibleHost)
        demand.update(second, visible: false)
        #expect(!demand.hasVisibleHost)
    }
    @Test func archiveReadsAreLimitedToTwoAndKeepAllSessions() async throws {
        let client = ArchiveConcurrencyClient()
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        try await control.refreshLatestActivities(rpc: HermesControlRPC(client: client))
        #expect(client.maximumConcurrent == 2)
        #expect(client.completed == 8)
        #expect(control.latestActivities.count == 8)
    }

    @Test func unchangedLargeArchiveOnlyReadsTheSessionWithANewRevision() async throws {
        let client = ArchiveConcurrencyClient(count: 700)
        let rpc = HermesControlRPC(client: client)
        let control = ControlCenterModel(rpc: rpc)
        try await control.refreshLatestActivities(rpc: rpc)
        #expect(client.completed == 700)
        #expect(control.latestActivities.count == 10)

        try await control.refreshLatestActivities(rpc: rpc)
        #expect(client.completed == 700)

        client.changedSession = 699
        try await control.refreshLatestActivities(rpc: rpc)
        #expect(client.completed == 701)
        #expect(control.latestActivities.count == 10)
    }

    @Test func workspaceObservationSkipsBackgroundActivityButKeepsNavigation() async throws {
        let model = DockModel(initialSessionID: "workspace-one")
        let control = ControlCenterModel()
        var modelUpdates = 0
        var controlUpdates = 0
        let modelSubscription = model.workspacePresentationChanges.sink { modelUpdates += 1 }
        let controlSubscription = control.workspacePresentationChanges.sink { controlUpdates += 1 }
        model.activityPresentationRevision += 1
        control.pendingActionIDs.insert("unrelated")
        control.cronJobs = [
            CronSummary(id: "routine", name: "Routine", schedule: "0 9 * * *", enabled: true, nextRun: nil)
        ]
        try await Task.sleep(for: .milliseconds(20))
        #expect(modelUpdates == 0)
        #expect(controlUpdates == 0)
        model.sessionID = "workspace-two"
        control.projects = [
            .init(
                id: "project", name: "Project", repoCount: 0, sessionCount: 0, sessionIDs: [],
                preview: nil, isActive: false)
        ]
        try await Task.sleep(for: .milliseconds(20))
        #expect(modelUpdates > 0)
        #expect(controlUpdates > 0)
        withExtendedLifetime((modelSubscription, controlSubscription)) {}
    }

    @Test func repeatedRunningStateAndControlSnapshotsDoNotPublishToTheShell() async throws {
        let model = DockModel(initialSessionID: "current", loadArchives: false)
        let control = ControlCenterModel()
        defer { model.shutdown() }
        model.isSending = true
        model.status = .working
        var sessionUpdates = 0
        var controlUpdates = 0
        let session = model.workspacePresentationChanges.sink { sessionUpdates += 1 }
        let workspace = control.workspacePresentationChanges.sink { controlUpdates += 1 }

        for index in 1...6 {
            model.updateSessionActivity(sessionID: "background-\(index)", isWorking: true)
            model.isSending = true
            model.status = .working
            control.projects = []
            control.capabilities = []
            try await Task.sleep(for: .milliseconds(8))
        }
        #expect(sessionUpdates == 0)
        #expect(controlUpdates == 0)

        model.isSending = false
        model.status = .idle
        try await Task.sleep(for: .milliseconds(20))
        #expect(sessionUpdates == 1)
        withExtendedLifetime((session, workspace)) {}
    }

    @Test func layoutOnlyReceivesSplitThresholdChanges() {
        let store = SessionPaneStore()
        let model = DockModel(initialSessionID: "main", loadArchives: false)
        store.runtime = model
        defer {
            store.closeAll()
            model.shutdown()
        }
        var values: [Bool] = []
        let subscription = store.splitLayoutChanges.sink { values.append($0) }
        let first = QuickDestination.groupRoomTabID("first")
        let second = QuickDestination.groupRoomTabID("second")
        store.open(QuickDestination(sessionID: first), target: .newPanel(1))
        store.open(QuickDestination(sessionID: second), target: .newPanel(2))
        store.retitle(first, to: "Renamed")
        store.closeSession(second)
        store.closeSession(first)
        #expect(values == [false, true, false])
        withExtendedLifetime(subscription) {}
    }

    @Test func backgroundSessionRowsSkipTheShellAndSelectedMetadataStillPublishes() async throws {
        let model = DockModel(initialSessionID: "selected", loadArchives: false)
        defer { model.shutdown() }
        func row(_ id: String, title: String, hidden: Bool = false) -> HermesSession {
            HermesSession(
                id: id, title: title, preview: "", startedAt: nil, messageCount: 0, source: "test", isHidden: hidden)
        }
        model.sessions = [row("selected", title: "Selected"), row("other", title: "Other")]
        var rootUpdates = 0
        var selectionUpdates = 0
        let root = model.workspacePresentationChanges.sink { rootUpdates += 1 }
        let selection = model.selectedSessionPresentationChanges(id: "selected", profileID: nil)
            .sink { selectionUpdates += 1 }
        model.updateSessionActivity(sessionID: "other", isWorking: true)
        model.touchSession(sessionID: "selected", at: .now)
        try await Task.sleep(for: .milliseconds(20))
        #expect(rootUpdates == 0)
        #expect(selectionUpdates == 0)
        model.sessions[0] = row("selected", title: "New title", hidden: true)
        #expect(selectionUpdates == 1)
        withExtendedLifetime((root, selection)) {}
    }

    @Test func controlSessionRowsOnlyNotifyTheShellAboutTheSelectedMetadata() async throws {
        let control = ControlCenterModel()
        func row(_ id: String, title: String) -> SessionSummary {
            .init(id: id, title: title, state: "active", preview: nil)
        }
        control.activeSessions = [row("selected", title: "Selected"), row("other", title: "Other")]
        var rootUpdates = 0
        var titles: [String?] = []
        let root = control.workspacePresentationChanges.sink { rootUpdates += 1 }
        let selected = control.workspaceSessionMetadataChanges(for: "selected").sink { titles.append($0.title) }
        control.activeSessions[1] = row("other", title: "Background title")
        try await Task.sleep(for: .milliseconds(20))
        #expect(rootUpdates == 0)
        #expect(titles.isEmpty)
        control.activeSessions[0] = row("selected", title: "New title")
        try await Task.sleep(for: .milliseconds(20))
        #expect(rootUpdates == 0)
        #expect(titles == ["New title"])
        withExtendedLifetime((root, selected)) {}
    }

    @Test func historyRefillsPublishMessagesWithoutRefreshingChatChrome() async throws {
        let model = DockModel(
            initialSessionID: "chat", rpcClient: ArchiveConcurrencyClient())
        defer { model.shutdown() }
        let control = ControlCenterModel()
        let workflow = DeveloperWorkflowModel()
        let tail = ChatMessage(role: .hermes, text: "Latest answer")
        let prompt = ChatMessage(role: .user, text: "Latest question", timestamp: .now)
        model.messages = [prompt, tail]
        var shells = 0
        var composers = 0
        var rails = 0
        var history = 0
        let updates = [
            model.workspacePresentationChanges.sink { shells += 1 },
            model.composerPresentationChanges.sink { composers += 1 },
            SessionRailSummary.presentationChanges(model: model, workflow: workflow, control: control).sink {
                rails += 1
            },
            model.$messages.dropFirst().sink { _ in history += 1 },
        ]
        defer { for update in updates { update.cancel() } }

        for id in 1...6 {
            model.prependEarlierTranscript(
                [["role": "user", "text": "Older question", "row_id": id, "timestamp": Double(id)]],
                cursor: .init(storageSessionID: "chat", profileID: nil))
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(history == 6)
        #expect(model.messages.count == 8)
        #expect(model.messages.last?.id == tail.id)
        #expect(shells == 0)
        #expect(composers == 0)
        #expect(rails == 0)

        control.isRefreshing.toggle()
        model.isLoadingSessions.toggle()
        try await Task.sleep(for: .milliseconds(20))
        #expect(composers == 0)
        #expect(rails == 0)

        model.pendingAttachmentError = "Could not open attachment"
        control.processes = [.init(id: "job", name: "Job", state: "running", detail: nil)]
        try await Task.sleep(for: .milliseconds(20))
        #expect(composers == 1)
        #expect(rails == 1)

        let previousShells = shells
        model.messages.append(ChatMessage(role: .hermes, text: "A new reply"))
        try await Task.sleep(for: .milliseconds(20))
        #expect(shells == previousShells + 1)
        #expect(history == 7)
    }

    @Test func repeatedLiveConnectionDoesNotRedrawWorkspace() async throws {
        let model = DockModel(initialSessionID: "connection-one")
        // Detach from the live gateway: without a running Hermes (CI) its own
        // failed connect would report offline mid-test.
        let gateway = try #require(model.gateway)
        let announce = gateway.onConnectionChange
        gateway.onConnectionChange = nil
        announce?(true)
        try await Task.sleep(for: .milliseconds(20))
        let originalReplay = model.gatewayReplayTask
        var updates = 0
        let subscription = model.workspacePresentationChanges.sink { updates += 1 }
        announce?(true)
        announce?(true)
        try await Task.sleep(for: .milliseconds(20))
        #expect(updates == 0)
        #expect(model.gatewayReplayTask == originalReplay)
        #expect(model.isHermesConnected)
        withExtendedLifetime(subscription) {}
    }

    @Test func inspectorObservationSkipsActivityButKeepsSessionInputs() async throws {
        let model = DockModel(initialSessionID: "inspector-one")
        var updates = 0
        let subscription = model.inspectorPresentationChanges.sink { updates += 1 }
        model.activityPresentationRevision += 1
        model.messages.append(ChatMessage(role: .hermes, text: "tick"))
        try await Task.sleep(for: .milliseconds(20))
        #expect(updates == 0)
        model.currentSessionTitle = "Renamed"
        try await Task.sleep(for: .milliseconds(20))
        #expect(updates > 0)
        withExtendedLifetime(subscription) {}
    }

    @Test func stalledRoutineDoesNotBlockSessionsOrAgents() async throws {
        let client = HeldActivityClient()
        client.holdRoutine = true
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.refresh()
        defer {
            control.routineInventoryTask?.cancel()
            control.refreshTask?.cancel()
            control.latestActivityRefreshTask?.cancel()
        }
        for _ in 0..<200 {
            if client.routineStarted && client.agentRead && !control.activeSessions.isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(client.routineStarted)
        #expect(client.agentRead)
        #expect(control.activeSessions.map(\.id) == ["active"])
        #expect(control.isRefreshing)
    }

    @Test func rebindingTheSameModelDoesNotRestartKanban() async throws {
        let client = HeldActivityClient()
        let model = DockModel(initialSessionID: "bind-test", rpcClient: client)
        let control = ControlCenterModel()
        control.bind(to: model)
        for _ in 0..<100 where control.hasKanbanReadInFlight || !control.pendingActionIDs.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        let requests = client.requestCount
        let generation = control.clientBindingGeneration
        control.bind(to: model)
        control.bind(to: model)
        try await Task.sleep(for: .milliseconds(30))
        #expect(client.requestCount == requests)
        #expect(control.clientBindingGeneration == generation)
        let replacement = DockModel(initialSessionID: "other", rpcClient: client)
        control.bind(to: replacement)
        #expect(control.clientBindingGeneration == generation + 1)
        #expect(control.dockModel === replacement)
    }

    @Test func revisionSnapshotRetainsOrderingAndHandlesLongReverseChains() throws {
        let descriptor = try #require(RichFeatureRegistry.local.first { $0.id == "metrics" })
        let source = RichFeatureRegistry.exampleSurface(descriptor)
        let original = try JSONDecoder().decode(RichSurface.self, from: Data(source.utf8))
        var records: [ArtifactRecord] = []
        var previous: RichArtifactReference?
        for row in 1...300 {
            var surface = original
            surface.revisionOf = previous
            let reference = RichArtifactReference(
                profileID: "p", sessionID: "session", rowID: row, messageUID: nil,
                surfaceID: "example", sourceDigest: "digest")
            records.append(
                ArtifactRecord(
                    value: "", sessionID: "session", sessionTitle: "Session",
                    timestamp: Date(timeIntervalSince1970: Double(row)), profileID: "p",
                    generated: .init(reference: reference, surface: surface, source: source)))
            previous = reference
        }
        let newest = try #require(records.last)
        let reverse = Array(records.reversed())
        let snapshot = RichArtifactIndex.Snapshot(reverse)
        #expect(snapshot.latest.map(\.id) == [newest.id])
        #expect(snapshot.versions(of: newest).map(\.id) == reverse.map(\.id))
        let truncated = RichArtifactIndex.Snapshot(Array(reverse.prefix(20)))
        #expect(truncated.latest.map(\.id) == [newest.id])
        #expect(truncated.versions(of: newest).count == 20)
    }

    @Test func boundedEventValueTruncatesOnlyStringsLongerThanTheLimit() {
        let long = String(repeating: "a", count: 1_000_000)
        #expect(DockModel.boundedEventValue(long, depth: 0) as? String == String(repeating: "a", count: 240) + "…")
        // 200 emoji exceed 240 UTF-16 units but stay under 240 characters.
        let emoji = String(repeating: "😀", count: 200)
        #expect(DockModel.boundedEventValue(emoji, depth: 0) as? String == emoji)
        #expect(DockModel.boundedEventValue("short", depth: 0) as? String == "short")
    }

    @Test func artifactProjectionReusesUnchangedInputsAndInvalidatesFilters() async throws {
        let record = ArtifactRecord(value: "/tmp/example.png", sessionID: "s", sessionTitle: "Session", timestamp: .now)
        let index = RichArtifactIndex.Snapshot([record])
        let cache = ArtifactBrowserProjectionCache()
        let day = Calendar.current.startOfDay(for: .now)
        func request(_ index: RichArtifactIndex.Snapshot, _ query: String) -> ArtifactBrowserProjectionCache.Request {
            .init(index: index, query: query, kind: nil, savedOnly: false, bookmarks: [], resources: [], day: day)
        }

        for _ in 0..<20 {
            let value = try #require(await cache.project(request(index, "")))
            #expect(value.counts.images == 1)
            #expect(value.visible.count == 1)
        }
        #expect(cache.buildCount == 1)
        let filtered = try #require(await cache.project(request(index, "missing")))
        #expect(filtered.visible.isEmpty)
        #expect(filtered.counts.total == 1)
        #expect(cache.buildCount == 2)
        #expect(cache.metadataBuildCount == 1)

        let changed = try #require(await cache.project(request(RichArtifactIndex.Snapshot([]), "missing")))
        #expect(changed.counts.total == 0)
        #expect(cache.buildCount == 3)
        #expect(cache.metadataBuildCount == 2)
    }

    @Test func cancelledArtifactSearchCannotReplaceCurrentResults() async throws {
        let record = ArtifactRecord(value: "/tmp/example.png", sessionID: "s", sessionTitle: "Session", timestamp: .now)
        let index = RichArtifactIndex.Snapshot([record])
        let cache = ArtifactBrowserProjectionCache()
        let day = Calendar.current.startOfDay(for: .now)
        let obsolete = ArtifactBrowserProjectionCache.Request(
            index: index, query: "missing", kind: nil, savedOnly: false, bookmarks: [], resources: [], day: day)
        let current = ArtifactBrowserProjectionCache.Request(
            index: index, query: "example", kind: nil, savedOnly: false, bookmarks: [], resources: [], day: day)
        let old = Task { await cache.project(obsolete) }
        old.cancel()
        let projection = try #require(await cache.project(current))
        #expect(await old.value == nil)
        #expect(projection.visibleIDs == [record.id])
        #expect(cache.buildCount == 1)
    }

    @Test func activityRevisionRequiresActualRecencyAndMessageCount() {
        #expect(LatestActivityRevision(["started_at": 100, "message_count": 2]) == nil)
        #expect(LatestActivityRevision(["updated_at": 100]) == nil)
        let first = LatestActivityRevision(["updated_at": 100, "message_count": 2, "profile": "one"])
        #expect(first != nil)
        #expect(first != LatestActivityRevision(["updated_at": 100, "message_count": 3, "profile": "one"]))
        #expect(first != LatestActivityRevision(["updated_at": 100, "message_count": 2, "profile": "two"]))
    }

    @Test func automaticArtifactInvalidationReadsOnlyTheChangedSession() async {
        let sessions = ["one", "two"].map {
            HermesSession(
                id: $0, title: $0, preview: "", startedAt: nil,
                updatedAt: Date(timeIntervalSince1970: 100), messageCount: 1, source: "hermes")
        }
        let cache = Dictionary(
            uniqueKeysWithValues: sessions.map {
                ($0.scopedID, ArtifactIndexLoader.CachedSession(session: $0, records: []))
            })
        var reads: [String] = []
        _ = await ArtifactIndexLoader.load(
            sessions: sessions, cache: cache,
            invalidatedSessions: [sessions[0].scopedID]
        ) { session, _ in
            reads.append(session.id)
            return ["data": []]
        }
        #expect(reads == ["one"])
    }

    @Test func diffOffsetsIncludeUnicodeAndEmptyAlignmentRows() {
        let offsets = DiffLineOffsets(lengths: ["🙂".utf16.count, 0, "abc".utf16.count])
        #expect(offsets.starts == [0, 3, 4])
        #expect(offsets.row(containing: 2) == 0)
        #expect(offsets.row(containing: 3) == 1)
        #expect(offsets.row(containing: 4) == 2)
        #expect(offsets.row(containing: 100) == 2)
        let large = DiffLineOffsets(lengths: Array(repeating: 9, count: 10_000))
        #expect(large.row(containing: 99_995) == 9_999)
    }

    @Test func archiveEnrichmentDoesNotBlockCoreRefreshAndCoalesces() async throws {
        let client = HeldActivityClient()
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.refresh()
        for _ in 0..<200 where !client.agentRead {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(client.agentRead)
        #expect(client.archiveReads == 0)
        control.refreshLatestActivityProjection()
        for _ in 0..<200 {
            if client.archiveStarted && client.agentRead { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(client.archiveStarted)
        #expect(client.agentRead)
        control.refreshLatestActivityProjection()
        #expect(client.archiveReads == 1)
        control.latestActivityRefreshTask?.cancel()
        for _ in 0..<200 {
            if control.latestActivityRefreshTask == nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(control.latestActivityRefreshTask == nil)
        #expect(client.archiveReads == 1)
    }

    @Test func unchangedArchiveSessionsReuseStepsAndChangedMetadataRereads() async throws {
        let client = ActivityCacheClient()
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        for expectedReads in [1, 1, 2] {
            if expectedReads == 2 { client.messageCount = 3 }
            try await control.refreshLatestActivities(rpc: HermesControlRPC(client: client))
            #expect(client.messageReads == expectedReads)
        }
        #expect(control.latestActivities.count == 1)
        #expect(control.latestActivities.first?.profileID == "aster")
        #expect(client.messagePaths == Array(repeating: "/api/sessions/s/messages?limit=500&profile=aster", count: 2))
    }

    @Test func deletingBrowserWorkspaceReleasesOnlyItsOwnTabs() {
        let store = SessionBrowserStore()
        let key = SessionBrowserKey(profileID: "p", sessionID: "deleted")
        let otherKey = SessionBrowserKey(profileID: "p", sessionID: "retained")
        let deleted = store.workspace(for: key)
        _ = deleted.addTab()
        let retained = store.workspace(for: otherKey)
        store.presentation = key
        store.remove(key)
        #expect(deleted.extras.isEmpty)
        #expect(store.presentation == nil)
        #expect(store.workspace(for: otherKey) === retained)
        #expect(store.workspace(for: key) !== deleted)
    }

    @Test func browserTabUpdatesReachOnlyTheirOwningInspector() {
        let store = SessionBrowserStore()
        let selected = SessionBrowserKey(profileID: "profile", sessionID: "selected")
        let background = SessionBrowserKey(profileID: "profile", sessionID: "background")
        let selectedWorkspace = store.workspace(for: selected)
        let backgroundWorkspace = store.workspace(for: background)
        var globalUpdates = 0
        var selectedUpdates = 0
        let global = store.objectWillChange.sink { globalUpdates += 1 }
        let scoped = store.presentationChanges(for: selected).sink { selectedUpdates += 1 }

        _ = backgroundWorkspace.addTab()
        #expect(selectedUpdates == 0 && globalUpdates == 0)
        _ = selectedWorkspace.addTab()
        #expect(selectedUpdates > 0 && globalUpdates == 0)
        store.presentation = selected
        #expect(globalUpdates == 1)
        withExtendedLifetime((scoped, global)) {}
    }
}

@MainActor
private final class ArchiveConcurrencyClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var concurrent = 0
    var maximumConcurrent = 0
    var completed = 0
    let count: Int
    var changedSession: Int?

    init(count: Int = 8) { self.count = count }

    func connect() async throws {}
    func close() {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] { [:] }
    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        if path.hasPrefix("/api/sessions?") {
            let offset = Int(path.components(separatedBy: "offset=").last ?? "") ?? 0
            let end = min(offset + 100, count)
            return [
                "data": (offset..<end).map {
                    [
                        "id": "s\($0)", "title": "Session \($0)", "updated_at": $0 == changedSession ? 200 : 100,
                        "message_count": 1,
                    ]
                }, "has_more": end < count,
            ]
        }
        concurrent += 1
        maximumConcurrent = max(maximumConcurrent, concurrent)
        defer { concurrent -= 1 }
        if count == 8 { try await Task.sleep(for: .milliseconds(10)) }
        completed += 1
        return ["data": [["id": "1", "role": "assistant", "timestamp": 100, "tool_name": "terminal"]]]
    }
}

@MainActor
private final class HeldActivityClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var archiveStarted = false
    var archiveReads = 0
    var agentRead = false
    var requestCount = 0
    var listedSessions: [[String: String]] = []
    var holdRoutine = false
    var routineStarted = false
    func connect() async throws {}
    func close() {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        requestCount += 1
        if holdRoutine, method == HermesFeatureIDs.ID.cronManage.rawValue, params["action"] as? String == "list" {
            routineStarted = true
            try await Task.sleep(for: .seconds(60))
        }
        if method == HermesFeatureIDs.ID.delegationStatus.rawValue { agentRead = true }
        if method == HermesFeatureIDs.ID.sessionList.rawValue { return ["sessions": listedSessions] }
        if holdRoutine, method == HermesFeatureIDs.ID.sessionActiveList.rawValue {
            return ["sessions": [["id": "active", "title": "Active"]]]
        }
        return ["sessions": [], "jobs": [], "agents": [], "processes": [], "projects": []]
    }
    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        if path.hasPrefix("/api/sessions?") {
            archiveStarted = true
            archiveReads += 1
            try await Task.sleep(for: .seconds(60))
            return ["data": [], "has_more": false]
        }
        return ["data": [], "has_more": false]
    }
}

@MainActor
private final class ActivityCacheClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var messageReads = 0
    var messageCount = 2
    var messagePaths: [String] = []
    func connect() async throws {}
    func close() {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] { [:] }
    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        if path.hasPrefix("/api/sessions?") {
            return [
                "data": [
                    [
                        "id": "s", "title": "Session", "updated_at": 100, "profile": "aster",
                        "message_count": messageCount,
                    ]
                ], "has_more": false,
            ]
        }
        messageReads += 1
        messagePaths.append(path)
        return ["data": [["id": "1", "role": "assistant", "timestamp": 100]]]
    }
}

struct HermPerformanceRecorderTests {
    @MainActor @Test func idleRegistrationReleasesTheOwnerAndItsPublishedAttachment() {
        final class Owner: ObservableObject {
            @Published var attachment = NSObject()
        }
        let recorder = HermPerformanceRecorder()
        weak var weakOwner: Owner?
        weak var weakAttachment: NSObject?
        var factoryCalls = 0
        autoreleasepool {
            let owner = Owner()
            weakOwner = owner
            weakAttachment = owner.attachment
            recorder.watch("owner", owner)
            recorder.watch("attachment", owner: owner) {
                factoryCalls += 1
                return $0.$attachment
            }
        }
        withExtendedLifetime(recorder) {
            #expect(factoryCalls == 0)
            #expect(weakOwner == nil)
            #expect(weakAttachment == nil)
        }
    }

    @Test func stackCaptureReportsOnlySuccessfulExistingFiles() {
        #expect(
            HermPerformanceRecorder.stackCaptureResult(name: "stack-t1s.txt", status: 0, hasFile: true)
                == "stack-t1s.txt")
        #expect(
            HermPerformanceRecorder.stackCaptureResult(name: "stack-t1s.txt", status: 15, hasFile: false)
                == "Stack sample unavailable")
        #expect(
            HermPerformanceRecorder.stackCaptureResult(name: "stack-t1s.txt", status: 0, hasFile: false)
                == "Stack sample unavailable")
    }

    @Test func droppedFramesIgnoresJitterAndCountsWholeMissedFrames() {
        let frame = 1.0 / 120
        #expect(HermPerformanceRecorder.droppedFrames(delta: frame, expected: frame) == 0)
        #expect(HermPerformanceRecorder.droppedFrames(delta: frame * 1.4, expected: frame) == 0)
        #expect(HermPerformanceRecorder.droppedFrames(delta: frame * 2, expected: frame) == 1)
        #expect(HermPerformanceRecorder.droppedFrames(delta: 0.1, expected: frame) == 11)
        #expect(HermPerformanceRecorder.droppedFrames(delta: 0, expected: frame) == 0)
    }

    @Test func publicationOriginStartsAfterTheLastCombineFrame() {
        // sink closure (Herm) → Combine → map closure (Herm) → Combine setter → DockModel setter → callers
        let stack: [UInt] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]
        let images: [PublicationOrigins.Image] = [
            .herm, .combine, .herm, .combine, .combine, .herm, .other, .herm, .herm, .herm,
        ]
        #expect(PublicationOrigins.originFrames(stack: stack, images: images) == [6, 8, 9, 10])
        #expect(PublicationOrigins.originFrames(stack: [1, 2], images: [.other, .herm]) == [2])
        #expect(PublicationOrigins.originFrames(stack: [1], images: [.combine]).isEmpty)
    }

    @Test func originsRankBySampleCountAndKeepRawAddressesWithoutSymbols() {
        var origins = PublicationOrigins()
        origins.record("DockModel", stack: [])
        let rendered = origins.render(symbols: [:])
        #expect(rendered.contains("DockModel (1 sampled):"))
        #expect(rendered.contains("1× (no Herm frame)"))
        #expect(
            PublicationOrigins.shortSymbol("DockModel.status.setter (in Herm) (DockModel.swift:12)")
                == "DockModel.status.setter DockModel.swift:12")
    }

    @Test func rankedWorkOrdersByCost() {
        #expect(HermPerformanceRecorder.rankedWork(["a": 1, "b": 3.25], limit: 2) == "b=3.2ms a=1.0ms")
        #expect(HermPerformanceRecorder.ranked([:], limit: 2) == "-")
    }
}

struct WorkspaceMessageKeyTests {
    @Test func streamingTextReachesTheRootOnlyInVoice() {
        let user = ChatMessage(role: .user, text: "Hi")
        var reply = ChatMessage(role: .hermes, text: "Hel")
        let id = reply.id
        let before = DockModel.workspaceMessageKey([user, reply], voiceActive: false)
        reply = ChatMessage(role: .hermes, text: "Hello")
        reply.id = id
        #expect(DockModel.workspaceMessageKey([user, reply], voiceActive: false) == before)
        #expect(
            DockModel.workspaceMessageKey([user, reply], voiceActive: true)
                != DockModel.workspaceMessageKey([user, ChatMessage(role: .hermes, text: "Hel")], voiceActive: true))
        #expect(DockModel.workspaceMessageKey([user], voiceActive: false) != before)
    }
}
