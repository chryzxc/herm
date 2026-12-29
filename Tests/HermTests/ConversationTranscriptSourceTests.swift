import AppKit
import Testing

@testable import Herm

@MainActor
struct ConversationTranscriptSourceTests {
    @Test func toolHeavyTranscriptPreparesOnlyNearbyChangeSummaries() async throws {
        let model = DockModel(initialSessionID: "change-summaries", loadArchives: false)
        model.messages = (0..<1_100).flatMap { turn in
            let calls = (0..<6).map { file in
                ActiveToolCall(
                    id: "\(turn)-\(file)", name: "patch", input: "", context: "", startedAt: .now,
                    isComplete: true, diffPreview: "a/file-\(file) → b/file-\(file)\n-old\n+turn \(turn)")
            }
            return [
                ChatMessage(role: .user, text: "Edit \(turn)"),
                ChatMessage(role: .hermes, text: "Completed \(turn)", activity: calls),
            ]
        }
        let source = ConversationTranscriptSource(
            model: model, bots: BotModeModel(), actions: ConversationMessageActionState(),
            voice: VoiceOutput(), coordinator: ConversationTranscriptCoordinator(), needsNavigator: false)
        defer { source.suspend() }
        #expect(source.snapshot.rows.allSatisfy { $0.changes.isEmpty })
        // Reopening before the worker completes must restart the cancelled work.
        source.suspend()
        source.resume()
        for _ in 0..<100 where source.snapshot.rows.last?.changes.isEmpty != false {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(source.snapshot.rows.last?.changes.count == 6)
        #expect(source.snapshot.nearbyMessage(at: 0) == nil)
        let saved = source.snapshot.rows.last
        source.refresh()
        #expect(source.snapshot.rows.last == saved)
    }

    @Test func nearbyTurnInputsSlideWithTheWindowAndInvalidateOnEdits() {
        let model = DockModel(initialSessionID: "turn-window", loadArchives: false)
        model.messages = (0..<500).map { ChatMessage(role: .hermes, text: "Message \($0)") }
        let coordinator = ConversationTranscriptCoordinator()
        let source = ConversationTranscriptSource(
            model: model, bots: BotModeModel(), actions: ConversationMessageActionState(),
            voice: VoiceOutput(), coordinator: coordinator, needsNavigator: false)
        defer { source.suspend() }
        coordinator.jump(to: 250)
        source.refresh()
        let initial = source.turnInputCount
        coordinator.jump(to: 248)
        source.refresh()
        #expect(source.turnInputCount == initial + 2)
        coordinator.jump(to: 250)
        source.refresh()
        #expect(source.turnInputCount == initial + 4)

        model.messages[250] = ChatMessage(role: .user, text: "A new turn boundary")
        source.refresh()
        #expect(source.turnInputCount == initial + 4 + source.snapshot.nearbyMessages.count)
        #expect(source.snapshot.nearbyMessage(at: 250)?.role == .user)
    }

    @Test func publishedTranscriptDoesNotKeepTheEntireLoadedHistory() {
        let model = DockModel(initialSessionID: "bounded-snapshot", loadArchives: false)
        model.messages = (0..<5_000).map { ChatMessage(role: .hermes, text: "Reply \($0)") }
        let source = ConversationTranscriptSource(
            model: model, bots: BotModeModel(), actions: ConversationMessageActionState(),
            voice: VoiceOutput(), coordinator: ConversationTranscriptCoordinator(), needsNavigator: false)
        defer { source.suspend() }

        let snapshot = source.snapshot
        #expect(snapshot.messageCount == 5_000)
        #expect(
            snapshot.nearbyMessages.count <= ConversationMessageWindow.maxMountedRowCount + 2
                * ConversationMessageWindow.pageSize)
        #expect(snapshot.nearbyMessage(at: 0) == nil)
        #expect(snapshot.nearbyMessage(at: 4_999)?.id == model.messages.last?.id)
    }

    @Test func historyAtTheTopContinuesPreparingAfterWidthChanges() async throws {
        let model = DockModel(initialSessionID: "resize-paging")
        model.messages = (0..<40).map { ChatMessage(role: .hermes, text: "**Saved reply** \($0)") }
        let controller = ConversationScrollController()
        controller.allowsOccludedPreparationForTesting = true
        let coordinator = ConversationTranscriptCoordinator(controller: controller)
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 500),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let scroll = NSScrollView(frame: window.contentView!.bounds)
        scroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 3_600))
        window.contentView = scroll
        window.orderFrontRegardless()
        controller.clipView = scroll.contentView
        controller.shiftVisibleTop(by: -3_600)
        func measurement(width: CGFloat) -> NativeMarkdownDocumentContainerView.MeasurementContext {
            .init(
                width: width, bodySize: 14, bodyWeight: .regular,
                themeRevision: DockThemeRuntime.revision, mentionRevision: BotMentions.revision,
                themeID: DockThemeRuntime.current)
        }
        controller.markdownMeasurementContext = measurement(width: 520)
        let source = ConversationTranscriptSource(
            model: model, bots: BotModeModel(), actions: ConversationMessageActionState(),
            voice: VoiceOutput(), coordinator: coordinator)
        defer { source.suspend() }
        let before = coordinator.mountedRange
        coordinator.receiveLayout(
            .init(
                sessionID: coordinator.sessionID, generation: coordinator.generation, range: before,
                rows: before.enumerated().map { position, index in
                    .init(
                        target: .init(sessionID: "resize-paging", messageID: model.messages[index].id),
                        index: index, minY: CGFloat(position * 300), maxY: CGFloat((position + 1) * 300))
                }))
        controller.shiftVisibleTop(by: -3_600)
        coordinator.userMoved(try #require(controller.geometry), delta: -20)
        try #require(coordinator.hasHistoryRequest)
        controller.markdownMeasurementContext = measurement(width: 460)
        coordinator.contentResized()
        #expect(coordinator.hasHistoryRequest)
        for _ in 0..<120 where coordinator.mountedRange == before {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(coordinator.mountedRange.lowerBound < before.lowerBound)
    }

    @Test func hiddenNavigatorDefersPreviewProjectionUntilRequested() {
        let model = DockModel(initialSessionID: "hidden-navigator")
        model.messages = (0..<30).map { ChatMessage(role: .hermes, text: "Message \($0)") }
        let source = ConversationTranscriptSource(
            model: model, bots: BotModeModel(), actions: ConversationMessageActionState(),
            voice: VoiceOutput(), coordinator: ConversationTranscriptCoordinator(), needsNavigator: false)
        #expect(source.snapshot.navigatorCount == 30)
        #expect(source.snapshot.navigatorItems.isEmpty)
        #expect(model.cachedMessageNavigatorItems == nil)

        source.setNavigatorDemand(true)
        #expect(source.snapshot.navigatorItems.count == 30)
        source.setNavigatorDemand(false)
        model.messages.append(ChatMessage(role: .user, text: "Latest prompt"))
        source.refresh()
        #expect(source.snapshot.navigatorItems.isEmpty)
        #expect(model.cachedMessageNavigatorItems?.snapshot.items.count == 30)
        source.setNavigatorDemand(true)
        #expect(source.snapshot.navigatorItems.last?.searchText == "Latest prompt")
    }

    @Test func backgroundDeliveryChecksDoNotRebuildTheSelectedTranscript() async throws {
        let model = DockModel(initialSessionID: "open", loadArchives: false)
        let source = ConversationTranscriptSource(
            model: model, bots: BotModeModel(), actions: ConversationMessageActionState(),
            voice: VoiceOutput(), coordinator: ConversationTranscriptCoordinator(), needsNavigator: false)
        defer { source.suspend() }
        let start = source.evaluationCount
        for index in 0..<20 {
            let key = SessionComposerDraft.Key(profileID: nil, sessionID: "background-\(index)")
            model.deliveryChecksInFlight.insert(key)
            model.deliveryCheckNotes[key] = "Pending"
        }
        try await Task.sleep(for: .milliseconds(30))
        #expect(source.evaluationCount == start)
        model.deliveryChecksInFlight.insert(model.composerDraftKey)
        model.deliveryCheckNotes[model.composerDraftKey] = "Checking"
        try await Task.sleep(for: .milliseconds(30))
        #expect(source.snapshot.context.deliveryChecking)
        #expect(source.snapshot.context.deliveryCheckNote == "Checking")
    }

    @Test func deliveryStatusProjectionUpdatesAndIsScopedToOwner() {
        let model = DockModel(initialSessionID: "owner")
        defer { model.delegationMonitoringTask?.cancel() }
        let message = ChatMessage(role: .user, text: "hello")
        model.messages = [message]
        let snapshot = SessionComposerDraft(
            text: "hello", images: [], pdfURLs: [], contexts: [], replyQuote: nil,
            attachmentError: nil, pdfError: nil)
        model.pendingSessionSends.append(
            SessionPendingSend(
                id: UUID(), owner: model.composerDraftKey, snapshot: snapshot, message: message,
                baselineRowID: 0, phase: .submitting))
        let source = ConversationTranscriptSource(
            model: model, bots: BotModeModel(), actions: ConversationMessageActionState(),
            voice: VoiceOutput(), coordinator: ConversationTranscriptCoordinator())
        #expect(source.snapshot.context.deliveryStates[message.id] == .sending)
        model.pendingSessionSends[0].phase = .uncertain
        source.refresh()
        #expect(source.snapshot.context.deliveryStates[message.id] == .unconfirmed)
        model.sessionID = "other"
        model.sessionStorageID = "other"
        source.refresh()
        #expect(source.snapshot.context.deliveryStates.isEmpty)
    }

    @Test func navigatorReusesLongHistoryAndUpdatesOffscreenSearchContent() async throws {
        let model = DockModel(initialSessionID: "navigator-owner")
        model.messages = (0..<5_000).map { ChatMessage(role: .hermes, text: "Message \($0)") }
        let source = ConversationTranscriptSource(
            model: model, bots: BotModeModel(),
            actions: ConversationMessageActionState(), voice: VoiceOutput(),
            coordinator: ConversationTranscriptCoordinator())
        defer { source.suspend() }
        func waitForProjection() async throws {
            let deadline = ContinuousClock.now + .seconds(10)
            while model.previousMessageNavigator?.key != model.messageNavigatorKey
                || source.snapshot.navigator !== model.previousMessageNavigator?.snapshot
            {
                try #require(ContinuousClock.now < deadline)
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        #expect(source.snapshot.navigatorItems.isEmpty)
        try await waitForProjection()
        let original = source.snapshot.navigator
        let originalCount = source.publicationCount
        for _ in 0..<100 {
            source.refresh()
            #expect(source.snapshot.navigator === original)
        }
        #expect(source.publicationCount == originalCount)
        #expect(source.snapshot.rows.count == 12)
        let metadata = model.messages[1]
        model.messages[1] = ChatMessage(
            id: metadata.id, role: metadata.role, text: metadata.text,
            timestamp: metadata.timestamp, tokenCount: 50)
        source.refresh()
        try await waitForProjection()
        #expect(source.snapshot.navigator === original)
        #expect(source.publicationCount == originalCount)
        model.streamingText.appendPresentation("Only the live leaf observes this")
        model.approvalText = "Current approval"
        source.refresh()
        #expect(source.snapshot.navigator === original)
        #expect(source.snapshot.context.approvalText == "Current approval")

        let old = model.messages[0]
        model.messages[0] = ChatMessage(
            id: old.id, role: old.role, text: "Edited offscreen search needle", timestamp: old.timestamp)
        source.refresh()
        try await waitForProjection()
        #expect(source.snapshot.navigator !== original)
        #expect(original.items[0].searchText == "Message 0")
        #expect(
            MessageNavigator.search(items: source.snapshot.navigatorItems, query: "needle").map(\.messageID) == [old.id]
        )
        #expect(!source.snapshot.rows.contains { $0.message.id == old.id })
        let edited = source.snapshot.navigator
        model.sessionID = "another-owner"
        source.refresh()
        #expect(source.snapshot.navigatorItems.isEmpty)
        try await waitForProjection()
        #expect(source.snapshot.navigator !== edited)
        #expect(source.snapshot.navigatorItems.allSatisfy { $0.sessionID == "another-owner" })
    }

    @Test func workerTimerSkipsRecentAndInFlightReadsWithoutDroppingLifecycleRequests() {
        let model = DockModel(initialSessionID: "worker-poll")
        defer { model.shutdown() }
        let now = Date()
        model.lastDelegationRefreshAt = now
        model.pollDelegationIfNeeded(now: now.addingTimeInterval(1))
        #expect(!model.delegationRefreshRequested)
        model.isRefreshingDelegationStatus = true
        model.pollDelegationIfNeeded(now: now.addingTimeInterval(10))
        #expect(!model.delegationRefreshRequested)
        model.refreshDelegationStatus()
        #expect(model.delegationRefreshRequested)
    }

    @Test func delegatedWorkerPollingKeepsFastCadenceOnlyWithWorkers() {
        #expect(DockModel.delegationPollInterval(hasLiveWorkers: true, working: true, visible: true) == .seconds(3))
        #expect(DockModel.delegationPollInterval(hasLiveWorkers: true, working: true, visible: false) == .seconds(30))
        #expect(
            DockModel.delegationPollInterval(hasLiveWorkers: true, working: true, visible: true, reduced: true)
                == .seconds(10))
        #expect(DockModel.delegationPollInterval(hasLiveWorkers: false, working: true, visible: true) == .seconds(15))
        #expect(DockModel.delegationPollInterval(hasLiveWorkers: false, working: true, visible: false) == .seconds(60))
        #expect(
            DockModel.delegationPollInterval(hasLiveWorkers: false, working: false, visible: false) == .seconds(300))
    }

    @Test func navigatorInvalidatesForStoredPromptsAndHistoryPrepend() {
        let model = DockModel(initialSessionID: "navigator-history")
        model.sessionStorageID = "stored-history"
        model.transcriptHistoryCursor = TranscriptHistoryCursor(storageSessionID: "stored-history", profileID: nil)
        model.messages = [ChatMessage(role: .hermes, text: "Loaded reply")]
        let source = ConversationTranscriptSource(
            model: model, bots: BotModeModel(),
            actions: ConversationMessageActionState(), voice: VoiceOutput(),
            coordinator: ConversationTranscriptCoordinator())
        let original = source.snapshot.navigator
        model.transcriptTimeline = [
            .init(rowID: 6, preview: "Still unloaded", timestamp: nil),
            .init(rowID: 7, preview: "Older prompt", timestamp: nil),
        ]
        source.refresh()
        #expect(source.snapshot.navigator !== original)
        #expect(source.snapshot.navigatorItems.map(\.storedRowID) == [6, 7, nil])
        let stored = source.snapshot.navigator
        let cursor = TranscriptHistoryCursor(storageSessionID: "stored-history", profileID: nil, seenRowIDs: [7])
        model.prependEarlierTranscript([["role": "user", "text": "Older prompt", "row_id": 7]], cursor: cursor)
        source.refresh()
        #expect(source.snapshot.navigator !== stored)
        #expect(source.snapshot.navigatorItems.map(\.storedRowID) == [6, nil, nil])
        #expect(source.snapshot.navigatorItems[1].messageID == model.messages.first?.id)
        #expect(source.snapshot.navigatorItems.map(\.ordinal) == [1, 2, 3])
        #expect(source.snapshot.navigatorItems.last?.searchText == "Loaded reply")

        let retainedID = model.messages[1].id
        model.messages[1] = ChatMessage(id: retainedID, role: .hermes, text: "Updated reply")
        source.refresh()
        #expect(source.snapshot.navigatorItems.last?.messageID == retainedID)
        #expect(source.snapshot.navigatorItems.last?.searchText == "Updated reply")
    }

    @Test func backgroundBotStepsDoNotEvaluateTheSelectedTranscript() async throws {
        let model = DockModel(initialSessionID: "runtime-open")
        model.sessionStorageID = "stored-open"
        let record = BotActivityRecord(
            id: "bot-dispatch:open-tool", originSessionID: "stored-open",
            botID: "bot", botName: "Bot", summary: "Selected-session work", state: .working)
        model.messages = [
            ChatMessage(
                role: .hermes, text: "Work started",
                activity: [
                    ActiveToolCall(
                        id: "open-tool", name: "message_agent", input: "", context: "", startedAt: .now,
                        isComplete: true)
                ])
        ]
        model.restoreBotActivityArchive(["stored-open": [record]])
        model.botLiveSteps = [record.id: "Selected step", "background-record": "Other step"]
        let source = ConversationTranscriptSource(
            model: model, bots: BotModeModel(),
            actions: ConversationMessageActionState(), voice: VoiceOutput(),
            coordinator: ConversationTranscriptCoordinator())
        #expect(source.snapshot.context.botSteps == [record.id: "Selected step"])
        let evaluations = source.evaluationCount
        for batch in 0..<5 {
            for index in 0..<8 {
                let id = "background-\(index)"
                let recordID = "bot-dispatch:\(id)"
                model.appendBotActivityRecord(
                    BotActivityRecord(
                        id: recordID, originSessionID: id,
                        botID: "bot", botName: "Bot", summary: "Background batch \(batch)", state: .working))
                model.botLiveSteps[recordID] = "Background step \(batch)"
            }
            model.botActivityRevision &+= 1
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(source.publicationCount == 0)
        #expect(source.evaluationCount == evaluations)
        model.botLiveSteps[record.id] = "Updated selected step"
        try await Task.sleep(for: .milliseconds(20))
        #expect(source.publicationCount == 1)
        #expect(source.snapshot.context.botSteps[record.id] == "Updated selected step")
        var completed = record
        completed.state = .completed
        model.replaceBotActivityRecord(completed, at: try #require(model.botActivityIndex.location(for: record.id)))
        try await Task.sleep(for: .milliseconds(20))
        #expect(source.snapshot.context.workingBots.isEmpty)
        #expect(source.snapshot.context.dispatches["open-tool"]?.state == .completed)
        model.sessionStorageID = "background-0"
        model.sessionID = "runtime-background"
        try await Task.sleep(for: .milliseconds(20))
        #expect(source.snapshot.context.botSteps == ["bot-dispatch:background-0": "Background step 4"])
        #expect(source.snapshot.context.workingBots.first?.originSessionID == "background-0")
    }

    @Test func unmountedStreamingActivityDoesNotRepublishHistoryAndIsCurrentOnReturn() async throws {
        let model = DockModel(initialSessionID: "open")
        model.messages = (0..<500).map { ChatMessage(role: .hermes, text: "Message \($0)") }
        model.streamingMessageID = model.messages.last?.id
        let coordinator = ConversationTranscriptCoordinator()
        coordinator.reset(sessionID: model.transcriptPresentationID, totalCount: 500, bubbleCount: 500)
        coordinator.jump(to: 250)
        let source = ConversationTranscriptSource(
            model: model, bots: BotModeModel(),
            actions: ConversationMessageActionState(), voice: VoiceOutput(), coordinator: coordinator,
            needsNavigator: false)
        let evaluations = source.evaluationCount
        for batch in 0..<5 {
            model.streamingTurnActivity.append(
                ActiveToolCall(
                    id: "tool-\(batch)", name: "terminal",
                    input: "Synthetic tool", context: "", startedAt: .distantPast, isComplete: false))
            model.activityPresentationRevision &+= 1
            model.streamingText.appendPresentation("Incoming chunk \(batch).\n")
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(source.publicationCount == 0)
        #expect(source.evaluationCount == evaluations)
        #expect(source.snapshot.context.streamingActivity.isEmpty)
        coordinator.jumpToLatest()
        try await Task.sleep(for: .milliseconds(20))
        #expect(source.snapshot.rows.contains { $0.message.id == model.streamingMessageID })
        #expect(source.snapshot.context.streamingActivity == model.streamingTurnActivity)
        let before = source.publicationCount
        model.streamingTurnActivity[0].isComplete = true
        model.activityPresentationRevision &+= 1
        try await Task.sleep(for: .milliseconds(20))
        #expect(source.publicationCount == before + 1)
        #expect(source.snapshot.context.streamingActivity[0].isComplete)
    }

    @Test func liveToolBurstsReuseCompletedRowsAndRefreshWhenTheTurnEnds() async throws {
        let model = DockModel(initialSessionID: "tool-burst", loadArchives: false)
        defer { model.shutdown() }
        let stored = ActiveToolCall(
            id: "stored-edit", name: "patch", input: "", context: "", startedAt: .distantPast,
            isComplete: true, diffPreview: "a/stored → b/stored\n-old\n+new")
        let current = ActiveToolCall(
            id: "live-edit", name: "patch", input: "", context: "", startedAt: .distantPast,
            isComplete: true, diffPreview: "a/live → b/live\n-old\n+new")
        model.messages = (0..<1_200).map { ChatMessage(role: .hermes, text: "Earlier reply \($0)") }
        model.messages += [
            ChatMessage(role: .user, text: "Previous request"),
            ChatMessage(role: .hermes, text: "Previous reply", activity: [stored]),
            ChatMessage(role: .user, text: "Current request"),
            ChatMessage(role: .hermes, text: "Current reply", activity: [current]),
        ]
        model.streamingMessageID = model.messages.last?.id
        let source = ConversationTranscriptSource(
            model: model, bots: BotModeModel(), actions: ConversationMessageActionState(),
            voice: VoiceOutput(), coordinator: ConversationTranscriptCoordinator(), needsNavigator: false)
        func waitForChanges(_ paths: [String]) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while source.snapshot.rows.flatMap(\.changes).map(\.path) != paths {
                try #require(ContinuousClock.now < deadline)
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        try await waitForChanges(["stored"])
        #expect(source.snapshot.rows.flatMap(\.changes).map(\.path) == ["stored"])
        let builds = source.rowProjectionCount
        for index in 0..<10 {
            var step = current
            step.result = "Tool progress \(index)"
            model.streamingTurnActivity = [step]
            model.activityPresentationRevision &+= 1
            let deadline = ContinuousClock.now + .seconds(3)
            while source.snapshot.context.streamingActivity != [step], ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(source.snapshot.context.streamingActivity == [step])
        }
        #expect(source.rowProjectionCount == builds)
        model.streamingMessageID = nil
        source.refresh()
        try await waitForChanges(["stored", "live"])
        #expect(source.snapshot.rows.flatMap(\.changes).map(\.path) == ["stored", "live"])
        #expect(source.rowProjectionCount == builds + 2)
    }

    @Test func onlyRelevantChangesPublishAndOnlyMountedRowsGetDescriptors() async throws {
        let model = DockModel(initialSessionID: "source-test")
        model.messages = (0..<500).map { ChatMessage(role: .hermes, text: "Message \($0)") }
        let coordinator = ConversationTranscriptCoordinator()
        coordinator.reset(sessionID: model.transcriptPresentationID, totalCount: 500, bubbleCount: 500)
        let source = ConversationTranscriptSource(
            model: model, bots: BotModeModel(),
            actions: ConversationMessageActionState(), voice: VoiceOutput(), coordinator: coordinator,
            needsNavigator: false)
        #expect(source.snapshot.rows.count == 12)
        model.sessions = []
        model.isLoadingSessions = true
        model.runtimeConfigurationError = "Unrelated configuration refresh"
        try await Task.sleep(for: .milliseconds(20))
        #expect(source.publicationCount == 0)
        model.status = model.status
        try await Task.sleep(for: .milliseconds(20))
        #expect(source.publicationCount == 0)
        model.approvalText = "Review a synthetic action"
        model.isRespondingToApproval = true
        try await Task.sleep(for: .milliseconds(20))
        #expect(source.publicationCount == 1)
        #expect(source.snapshot.context.approvalText == model.approvalText)
        #expect(source.snapshot.context.respondingToApproval)
        model.streamingText.appendPresentation("A chunk stays in the streaming leaf")
        try await Task.sleep(for: .milliseconds(20))
        #expect(source.publicationCount == 1)
        coordinator.jump(to: 250)
        try await Task.sleep(for: .milliseconds(20))
        #expect(source.snapshot.range == 238..<263)
        #expect(source.snapshot.rows.count == 25)
        #expect(source.snapshot.rows.first?.message.id == model.messages[238].id)
    }

    @Test func reopeningRetainsOnlyAnUnchangedWindowAndRechecksHiddenEdits() {
        let model = DockModel(initialSessionID: "retained", loadArchives: false)
        model.messages = (0..<240).map { ChatMessage(role: .hermes, text: "Saved answer \($0)") }
        let source = ConversationTranscriptSource(
            model: model, bots: BotModeModel(), actions: ConversationMessageActionState(),
            voice: VoiceOutput(), coordinator: ConversationTranscriptCoordinator(), needsNavigator: false)
        defer { source.suspend() }
        let builds = source.rowProjectionCount
        let inputs = source.turnInputCount
        source.suspend()
        source.resume()
        #expect(source.rowProjectionCount == builds)
        #expect(source.turnInputCount == inputs)
        #expect(source.publicationCount == 0)

        source.suspend()
        model.messages[239] = ChatMessage(role: .hermes, text: "Updated while hidden")
        source.resume()
        #expect(source.rowProjectionCount == builds + 1)
        #expect(source.snapshot.rows.last?.message.text == "Updated while hidden")
    }

    @Test func unmountedSourceCancelsWorkAndRefreshesCanonicalStateOnReturn() async throws {
        let model = DockModel(initialSessionID: "one")
        let source = ConversationTranscriptSource(
            model: model, bots: BotModeModel(),
            actions: ConversationMessageActionState(), voice: VoiceOutput(),
            coordinator: ConversationTranscriptCoordinator())
        source.suspend()
        model.approvalText = "Changed while unmounted"
        try await Task.sleep(for: .milliseconds(20))
        #expect(source.publicationCount == 0)
        source.resume()
        #expect(source.snapshot.context.approvalText == model.approvalText)
        #expect(source.publicationCount == 1)
    }

    @Test func rowDescriptorsNoticeMetadataChangesWithoutBodyRevisions() {
        let id = UUID()
        let first = ChatMessage(id: id, role: .hermes, text: "Stable body", timestamp: Date(timeIntervalSince1970: 0))
        let updated = ChatMessage(id: id, role: .hermes, text: first.text, timestamp: first.timestamp, tokenCount: 100)
        #expect(first.contentRevision == updated.contentRevision)
        #expect(ConversationTranscriptSnapshot.Row(index: 0, message: first) != .init(index: 0, message: updated))
    }

    @Test func sameTextAfterResumeCannotReuseAnApproval() {
        let model = DockModel(initialSessionID: "one")
        model.approvalText = "Review command"
        let original = ConversationPromptState(model: model)
        model.sessionResumeGeneration += 1
        #expect(!original.matchesApproval(in: model))
    }

    @Test func retainedPromptsRejectSessionAndRequestReplacement() {
        let model = DockModel(initialSessionID: "one")
        model.approvalText = "Original approval"
        model.clarificationQuestion = "Original question"
        model.clarificationRequestID = "request-one"
        let original = ConversationPromptState(model: model)
        #expect(original.matchesApproval(in: model))
        #expect(original.matchesClarification(in: model))
        model.approvalText = "Replacement approval"
        model.clarificationRequestID = "request-two"
        #expect(!original.matchesApproval(in: model))
        #expect(!original.matchesClarification(in: model))
        model.sessionID = "two"
        #expect(!original.matchesPrompt(in: model))
    }

    @Test func retainedActionsResolveTheCurrentMessageAndRejectAnotherSession() {
        let model = DockModel(initialSessionID: "one")
        let id = UUID()
        model.messages = [ChatMessage(id: id, role: .hermes, text: "Old")]
        let source = ConversationTranscriptSource(
            model: model, bots: BotModeModel(),
            actions: ConversationMessageActionState(), voice: VoiceOutput(),
            coordinator: ConversationTranscriptCoordinator())
        let target = MessageNavigatorTarget(sessionID: "one", messageID: id)
        model.messages = [ChatMessage(id: id, role: .hermes, text: "Current")]
        source.perform(.reply, target: target)
        #expect(model.replyQuote?.snippet == "Current")
        model.replyQuote = nil
        model.sessionID = "two"
        source.perform(.reply, target: target)
        #expect(model.replyQuote == nil)
    }
}
