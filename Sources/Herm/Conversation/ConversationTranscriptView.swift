import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension EnvironmentValues {
    @Entry var fitsTranscriptHeight = false
}

extension Notification.Name {
    static let preserveWorkspaceReader = Notification.Name("Herm.preserveWorkspaceReader")
}

/// The production transcript container is also mounted by native scroll fixtures.
struct ConversationTranscriptView: View, Equatable {
    let model: DockModel
    let controlCenter: ControlCenterModel
    let botMode: BotModeModel
    let messageActionState: ConversationMessageActionState
    let voiceOutput: VoiceOutput
    let conversationMetrics: ConversationWorkspaceMetrics
    let conversationHermFaceID: String?
    let trailingContentInset: CGFloat
    let latestJumpRequest: Int
    let handlesLatestJumpRequest: Bool
    @Binding var isShowingMessageSearch: Bool
    @Binding var pinnedMessageJumpID: UUID?
    @Binding var selectedChatImage: ChatImagePreview?
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.fitsTranscriptHeight) private var fitsTranscriptHeight
    @Environment(\.dockHostVisible) private var hostVisible
    @Environment(\.dockHostResizing) private var hostResizing
    @Environment(\.chatContextRouter) private var chatRouter
    @Environment(\.chatTabHost) private var chatTabHost
    /// Detached windows have no workspace router of their own.
    private var forwardRouter: ChatContextRouter? { chatRouter ?? ConversationWindowStore.shared.chatRouter }
    @StateObject var source: ConversationTranscriptSource
    /// Message a jump just landed on; shown with a brief spotlight so it is easy to find.
    @State private var spotlightMessageID: UUID?
    @State private var historyReview: ConversationHistoryReview?
    @State private var chapters = TranscriptChapters()
    @State private var outline: ChatMessage?
    @State private var comparison: [String] = []
    var coordinator: ConversationTranscriptCoordinator { source.coordinator }
    private let themeRevision: Int
    private let searchPresented: Bool
    private let jumpID: UUID?
    /// False where a welcome layer above the transcript already owns the animated orb.
    private let animatesEmptyState: Bool

    init(
        model: DockModel, controlCenter: ControlCenterModel, botMode: BotModeModel,
        messageActionState: ConversationMessageActionState, voiceOutput: VoiceOutput,
        conversationMetrics: ConversationWorkspaceMetrics, conversationHermFaceID: String?,
        isShowingMessageSearch: Binding<Bool>, pinnedMessageJumpID: Binding<UUID?>,
        selectedChatImage: Binding<ChatImagePreview?>,
        trailingContentInset: CGFloat = 0,
        latestJumpRequest: Int = 0,
        handlesLatestJumpRequest: Bool = true,
        animatesEmptyState: Bool = true,
        coordinator: @autoclosure @escaping () -> ConversationTranscriptCoordinator =
            ConversationTranscriptCoordinator()
    ) {
        self.model = model
        self.controlCenter = controlCenter
        self.botMode = botMode
        self.messageActionState = messageActionState
        self.voiceOutput = voiceOutput
        self.conversationMetrics = conversationMetrics
        self.conversationHermFaceID = conversationHermFaceID
        self.trailingContentInset = trailingContentInset
        self.latestJumpRequest = latestJumpRequest
        self.handlesLatestJumpRequest = handlesLatestJumpRequest
        self.animatesEmptyState = animatesEmptyState
        self._isShowingMessageSearch = isShowingMessageSearch
        self._pinnedMessageJumpID = pinnedMessageJumpID
        self._selectedChatImage = selectedChatImage
        themeRevision = DockThemeRuntime.revision
        searchPresented = isShowingMessageSearch.wrappedValue
        jumpID = pinnedMessageJumpID.wrappedValue
        _source = StateObject(
            wrappedValue: ConversationTranscriptSource(
                model: model, bots: botMode, actions: messageActionState, voice: voiceOutput,
                coordinator: coordinator(), needsNavigator: false))
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.model === rhs.model && lhs.controlCenter === rhs.controlCenter
            && lhs.botMode === rhs.botMode
            && lhs.messageActionState === rhs.messageActionState && lhs.voiceOutput === rhs.voiceOutput
            && lhs.conversationMetrics == rhs.conversationMetrics
            && lhs.conversationHermFaceID == rhs.conversationHermFaceID
            && lhs.trailingContentInset == rhs.trailingContentInset
            && lhs.latestJumpRequest == rhs.latestJumpRequest
            && lhs.handlesLatestJumpRequest == rhs.handlesLatestJumpRequest
            && lhs.animatesEmptyState == rhs.animatesEmptyState
            && lhs.searchPresented == rhs.searchPresented && lhs.jumpID == rhs.jumpID
            && lhs.themeRevision == rhs.themeRevision
    }

    @ViewBuilder
    private func desktopCards(context: ConversationTranscriptSnapshot.Context) -> some View {
        if let request = context.desktopCardRequest {
            ConversationDesktopRequestCard(model: model, request: request)
                .id(request.id)
                .frame(maxWidth: .infinity, alignment: .leading)
                .dockPadding(.horizontal, conversationMetrics.contentInset + 4)
                .dockPadding(.vertical, 8)
        }
        if let operation = context.connectionOperation {
            ConversationConnectionCard(model: model, operation: operation)
                .id(operation.id)
                .frame(maxWidth: .infinity, alignment: .leading)
                .dockPadding(.horizontal, conversationMetrics.contentInset + 4)
                .dockPadding(.vertical, 8)
        }
    }

    var body: some View {
        let snapshot = source.snapshot
        let hasEmptyPreview = snapshot.isPreview && model.sessionTranscriptPreview?.messages.isEmpty == true
        let _ = coordinator.performance.recordTranscriptEvaluation()
        let _ = HermPerformanceRecorder.countBody("ConversationTranscriptView")
        GeometryReader { viewport in
            let mapFits = viewport.size.width - trailingContentInset >= 820
            let showsMap = mapFits && snapshot.navigatorCount >= MessageNavigator.minimumMessagesToShowNavigator
            let needsTimeline = hostVisible && !hostResizing && mapFits && snapshot.hasEarlierHistory
            let needsNavigator = hostVisible && (showsMap || isShowingMessageSearch)
            ScrollViewReader { proxy in
                ZStack(alignment: .bottom) {
                    // Each scroll frame otherwise re-hit-tests every mounted
                    // row's hover, tooltip and action-button region.
                    // Use AppKit's gesture boundaries without observing SwiftUI scroll state.
                    ScrollView {
                        VStack(spacing: 0) {
                            ConversationTranscriptStack {
                                let emptyWithoutCards =
                                    snapshot.messageCount == 0 && snapshot.context.conversationApproval == nil
                                    && snapshot.context.desktopCardRequest == nil
                                    && snapshot.context.connectionOperation == nil
                                if emptyWithoutCards
                                    && (hasEmptyPreview
                                        || (model.sessionTranscriptLoadState != .loading
                                            && model.sessionTranscriptLoadState != .refreshing
                                            && snapshot.context.status != .working))
                                {
                                    StartupAssistantView(
                                        hermFaceID: conversationHermFaceID, isActive: hostVisible && animatesEmptyState
                                    )
                                    .frame(maxWidth: .infinity)
                                    .frame(minHeight: fitsTranscriptHeight ? 0 : max(300, viewport.size.height - 16))
                                } else if emptyWithoutCards {
                                    ConversationLoadingState(
                                        minHeight: fitsTranscriptHeight ? 0 : max(300, viewport.size.height - 16))
                                }
                                let defaultBot = botMode.visibleBots.first(where: \.isDefault)
                                ForEach(snapshot.rows, id: \.message.id) { descriptor in
                                    let message = descriptor.message
                                    // The activity and reply share one measured row, including when hidden.
                                    ConversationTranscriptStack {
                                        if message.id == snapshot.unreadDividerMessageID {
                                            unreadDivider
                                        }
                                        if !chapters.hidden.contains(message.id) {
                                            messageRow(
                                                message, changes: descriptor.changes, snapshot: snapshot,
                                                defaultBot: defaultBot)
                                            if let group = chapters.groups[message.id] {
                                                Button("Expand chapter · \(group.count) messages") {
                                                    chapters.expand(message.id)
                                                    proxy.scrollTo(message.id, anchor: .top)
                                                }.buttonStyle(.dockSecondary)
                                            }
                                        }
                                    }
                                    .opacity(spotlightMessageID == nil || spotlightMessageID == message.id ? 1 : 0.3)
                                    .conversationRowBounds(
                                        target: .init(sessionID: snapshot.sessionID ?? "", messageID: message.id),
                                        index: descriptor.index, contentRevision: message.contentRevision
                                    )
                                    .id(message.id)
                                }
                                if model.sessionActionsReady || snapshot.context.conversationApproval != nil {
                                    ConversationPromptRows(
                                        model: model, conversationMetrics: conversationMetrics,
                                        conversationApproval: snapshot.context.conversationApproval,
                                        approvalAnswer: snapshot.context.approvalAnswer, transcriptMode: true)
                                }
                                if model.sessionActionsReady {
                                    desktopCards(context: snapshot.context)
                                    botHandoffRow(context: snapshot.context)
                                        .animation(
                                            reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.8),
                                            value: workingCrewIDs)
                                }
                            }
                            // Rows and their local state belong to a session. The native scroller and
                            // its observers belong to the pane and are reused on selection changes.
                            .id(snapshot.layoutSessionID)
                            .task(
                                id: [
                                    snapshot.sessionID ?? "", snapshot.context.actionsReady ? "ready" : "loading",
                                    hostVisible ? "visible" : "hidden",
                                ]
                                    + snapshot.context.workingBots.map(\.id)
                            ) {
                                guard hostVisible, snapshot.context.actionsReady, !snapshot.context.workingBots.isEmpty
                                else { return }
                                var tick = 0
                                repeat {
                                    if tick % 3 == 0 {
                                        await model.reconcileBotDispatches()
                                        await model.reconcileKanbanAssignments { cardID in
                                            await controlCenter.sessionKanbanTaskDetail(
                                                KanbanTaskSummary(
                                                    id: cardID, title: cardID, status: "", detail: nil, priority: nil,
                                                    assignee: nil),
                                                sessionIDs: Set(model.botActivitySessionIDs.compactMap { $0 })
                                            ).map { ($0.status, $0.latestSummary ?? $0.result) }
                                        }
                                    }
                                    await model.refreshBotLiveSteps()
                                    tick += 1
                                    try? await Task.sleep(for: .seconds(5))
                                } while !Task.isCancelled && !model.workingBotDispatches.isEmpty
                            }
                            .dockPadding(.vertical, 12)
                            .frame(maxWidth: conversationMetrics.readingWidth)
                            .frame(maxWidth: .infinity)
                            .padding(.trailing, trailingContentInset)
                            Color.clear.frame(height: 1).id("conversation-bottom")
                        }
                        .conversationRowGeometry { rows in
                            Color.clear.preference(
                                key: ConversationTranscriptLayoutPreferenceKey.self,
                                value: rows.isEmpty
                                    ? nil
                                    : ConversationTranscriptLayout(
                                        sessionID: snapshot.layoutSessionID, generation: snapshot.layoutGeneration,
                                        range: snapshot.range, rows: rows))
                        }
                        .background {
                            if fitsTranscriptHeight {
                                GeometryReader { geometry in
                                    Color.clear.preference(
                                        key: EdgePreviewHeight.self, value: .init(content: geometry.size.height))
                                }
                            }
                            ConversationScrollEventObserver(
                                controller: coordinator.controller,
                                onScroll: { coordinator.userMoved($0, delta: $1) },
                                onScrollSettled: { coordinator.settled($0) },
                                onScrollAwayFromBottom: { coordinator.presentation.isAtBottom = false },
                                onContentResize: { coordinator.contentResized() }
                            )
                        }
                        .modifier(ConversationScrollHitTesting(controller: coordinator.controller))
                    }
                    .onPreferenceChange(ConversationTranscriptLayoutPreferenceKey.self) { layout in
                        if let layout { coordinator.receiveLayout(layout) }
                    }
                    .onChange(of: snapshot.context.latestRequest) { _, _ in
                        if coordinator.presentation.isAtBottom { coordinator.jumpToLatest() }
                    }
                    .onChange(of: latestJumpRequest) { _, _ in
                        guard handlesLatestJumpRequest else { return }
                        coordinator.jumpToLatest(animated: true, reduceMotion: reduceMotion)
                    }
                    ConversationLatestMessageControl(
                        presentation: coordinator.presentation,
                        isWorking: !snapshot.isPreview && snapshot.context.status == .working
                    ) {
                        coordinator.jumpToLatest(animated: true, reduceMotion: reduceMotion)
                    }
                    .padding(.trailing, trailingContentInset)
                    if needsNavigator {
                        ConversationScrollNavigator(
                            presentation: coordinator.presentation, snapshot: snapshot.navigator,
                            sessionID: snapshot.sessionID ?? "", isSearchPresented: $isShowingMessageSearch,
                            showsMap: showsMap, isLoadingHistory: snapshot.context.historyLoading,
                            searchHistory: { try await model.searchTranscript($0) },
                            reviewHistory: reviewAction(snapshot),
                            onSelect: { jumpToMessage($0, proxy: proxy) }
                        )
                        .popover(item: $historyReview) { review in
                            historyPanel(review, proxy: proxy)
                        }
                        .onChange(of: snapshot.layoutSessionID) { _, _ in historyReview = nil }
                        .onDisappear { historyReview = nil }
                        .frame(width: 286, height: viewport.size.height)
                        .dockPadding(.leading, 24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    }
                }
                .onAppear {
                    coordinator.onScrollToBottom = { [weak coordinator = coordinator] animated in
                        if animated, coordinator?.controller.clipView?.window?.isVisible == true {
                            withAnimation(DockMotion.scroll(reduceMotion: reduceMotion)) {
                                proxy.scrollTo("conversation-bottom", anchor: .bottom)
                            }
                        } else {
                            coordinator?.controller.scrollToBottom()
                        }
                    }
                }
                .onChange(of: pinnedMessageJumpID) { _, id in
                    if let id, !snapshot.isPreview, jumpToPinnedMessage(id, proxy: proxy) {
                        pinnedMessageJumpID = nil
                    }
                }
                .dockSheet(item: $outline) { message in
                    ResponseOutline(passages: ResponseOutline.passages(GenerativeUIIntegration.readableText(message)))
                }
                .dockSheet(isPresented: Binding(get: { comparison.count > 1 }, set: { if !$0 { comparison = [] } })) {
                    ReplyComparison(versions: comparison)
                }
                .onChange(of: snapshot.layoutSessionID) { _, _ in
                    comparison = []
                    chapters = TranscriptChapters()
                    outline = nil
                }
                .onReceive(model.sidebarMessageJump.compactMap { $0 }.receive(on: DispatchQueue.main)) { id in
                    guard model.sidebarMessageJump.value == id else { return }
                    if jumpToPinnedMessage(id, proxy: proxy) { model.sidebarMessageJump.send(nil) }
                }
                .onChange(of: needsNavigator, initial: true) { _, demanded in source.setNavigatorDemand(demanded) }
                .onChange(of: needsTimeline, initial: true) { _, demanded in source.setTimelineDemand(demanded) }
            }
        }
        .background {
            if hostVisible && !reduceMotion { DockConversationWallpaper() }
        }
        .environment(\.quoteInConversation, ConversationQuoteTarget(source: source, sessionID: model.sessionID))
        .environment(\.chatSharesMacFiles, model.sharesMacWorkspace)
        .environment(\.chatGatewayFiles, GatewayFiles(model: model))
        .environment(\.conversationScrollController, coordinator.controller)
        .onAppear {
            reset()
            if hostVisible { source.resume() } else { source.suspend() }
        }
        .onChange(of: hostVisible) { _, visible in
            if visible { source.resume() } else { source.suspend() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .preserveWorkspaceReader, object: model)) { _ in
            if hostVisible { coordinator.preservePositionForResize() }
        }
        .onChange(of: hostResizing) { _, resizing in
            if resizing {
                coordinator.preservePositionForResize()
            } else {
                Task { coordinator.retryPreparedPage() }
            }
        }
        .onChange(of: themeRevision) { _, _ in source.prefetch() }
        .onChange(of: hostVisible && isShowingMessageSearch, initial: true) { _, searching in
            model.setTranscriptSearchDemand(ObjectIdentifier(source), active: searching)
        }
        .onDisappear {
            model.setTranscriptSearchDemand(ObjectIdentifier(source), active: false)
            coordinator.invalidate()
            coordinator.onScrollToBottom = nil
            source.suspend()
        }
    }

    private func reviewAction(_ snapshot: ConversationTranscriptSnapshot) -> (() -> Void)? {
        guard !snapshot.isPreview, let sessionID = snapshot.sessionID else { return nil }
        return {
            guard model.sessionID == sessionID, model.sessionTranscriptPreview == nil else { return }
            historyReview = ConversationHistoryReview(
                owner: WorkspaceIdentity.session(model), messages: model.messages,
                streamingID: model.streamingMessageIDForPresentation)
        }
    }

    private func historyPanel(_ review: ConversationHistoryReview, proxy: ScrollViewProxy) -> some View {
        ConversationTimeMachine(frames: review.frames, initial: review.frames.count - 1, tileStyle: .dockHover) { id in
            guard review.owner == WorkspaceIdentity.session(model), model.sessionTranscriptPreview == nil,
                jumpToPinnedMessage(id, proxy: proxy)
            else { return false }
            historyReview = nil
            isShowingMessageSearch = false
            return true
        }
        .id(review.id).buttonStyle(.dockSecondary).dockFont(.body).foregroundStyle(Color.dockPrimaryText)
        .dockPadding(16).frame(width: 620, height: 540).dockMenuSurface()
    }

    private func reset() {
        coordinator.synchronize(model: model)
        coordinator.onEarlierHistory = { [weak model] in model?.loadEarlierTranscriptIfAvailable() }
    }

    private func jumpToPinnedMessage(_ id: UUID, proxy: ScrollViewProxy) -> Bool {
        guard let sessionID = model.sessionID,
            let index = model.messages.firstIndex(where: { $0.id == id })
        else { return false }
        let item = MessageNavigator.item(for: model.messages[index], ordinal: index + 1, sessionID: sessionID)
        jumpToMessage(item, proxy: proxy)
        return true
    }

    private func jumpToMessage(_ item: MessageNavigatorItem, proxy: ScrollViewProxy) {
        chapters.reveal(item.messageID)
        let mounted = coordinator.mountedRange
        coordinator.select(item, model: model) { messageID in
            withAnimation(
                DockMotion.scroll(
                    reduceMotion: reduceMotion || hostResizing, mounted: mounted == coordinator.mountedRange)
            ) {
                proxy.scrollTo(messageID, anchor: .center)
            }
            spotlight(messageID)
        }
    }

    private var unreadDivider: some View {
        HStack(spacing: 8) {
            DockAccentColor.unreadBadgeFill.opacity(0.55).frame(height: 1)
            Text("Unread messages")
                .dockFont(.metadata, weight: .semibold)
                .foregroundStyle(DockAccentColor.unreadBadgeText)
                .dockPill(tint: DockAccentColor.unreadBadgeFill, solid: true)
                .fixedSize()
            DockAccentColor.unreadBadgeFill.opacity(0.55).frame(height: 1)
        }
        .dockPadding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Unread messages begin here")
    }

    private func spotlight(_ id: UUID) {
        withAnimation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.3)) { spotlightMessageID = id }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.2))
            guard spotlightMessageID == id else { return }
            withAnimation(reduceMotion ? nil : .dockEase(duration: 0.6)) { spotlightMessageID = nil }
        }
    }

    var workingCrew: [BotSummary] {
        var seen = Set<String>()
        return model.workingBotDispatches.compactMap { record in
            seen.insert(record.botID).inserted ? botMode.botsByID[record.botID] : nil
        }
    }

    @ViewBuilder
    func botHandoffRow(context: ConversationTranscriptSnapshot.Context) -> some View {
        let fromID = model.activeBotProfileID ?? model.sessionProfileID ?? botMode.selectedProfileID
        let from =
            fromID.flatMap { botMode.botsByID[$0] } ?? botMode.visibleBots.first(where: \.isDefault)
        let partners = workingCrew.filter { $0.id != from?.id }
        let mentions = context.mentions
        let replying = mentionedBots
        // The streaming turn includes both mentions and dispatches in its huddle.
        if context.streamingID == nil {
            VStack(alignment: .leading, spacing: 4) {
                if let lead = replying.first {
                    BotCrewRow(
                        from: lead, partners: Array(replying.dropFirst()),
                        since: mentions.map(\.createdAt).min() ?? .now,
                        avatars: botMode.avatarImages, repliesToUser: true,
                        steps: Dictionary(
                            mentions.compactMap { record in
                                context.botSteps[record.id].map { (record.botID, $0) }
                            }, uniquingKeysWith: { first, _ in first }),
                        moods: context.mentionMoods
                    )
                    .transition(
                        .asymmetric(
                            insertion: .scale(scale: 0.9, anchor: .leading).combined(with: .opacity),
                            removal: .opacity.combined(with: .offset(y: -6))))
                }
                if let from, !partners.isEmpty {
                    BotCrewRow(
                        from: from, partners: partners,
                        since: model.workingBotDispatches.map(\.createdAt).min() ?? .now,
                        avatars: botMode.avatarImages,
                        steps: Dictionary(
                            context.workingBots.compactMap { record in
                                context.botSteps[record.id].map { (record.botID, $0) }
                            }, uniquingKeysWith: { first, _ in first }),
                        moods: context.dispatchMoods
                    )
                    .transition(.opacity.combined(with: .offset(y: 6)))
                }
            }
            .dockPadding(.horizontal, conversationMetrics.contentInset + 4)
            .dockPadding(.top, replying.isEmpty && partners.isEmpty ? 0 : 8)
            .id("bot-handoff")
        }
    }

    /// Bots answering an @mention right now, one entry per Bot.
    var mentionedBots: [BotSummary] {
        var seen = Set<String>()
        return model.pendingBotMentions.compactMap { record in
            seen.insert(record.botID).inserted ? botMode.botsByID[record.botID] : nil
        }
    }

    var workingCrewIDs: [String] { mentionedBots.map { "@" + $0.id } + workingCrew.map(\.id) }

    private func turnActivity(
        _ message: ChatMessage, activity: [ActiveToolCall], context: ConversationTranscriptSnapshot.Context,
        isStreaming: Bool, isLatest: Bool,
        isAttached: Bool, streamingMood: BotMood?, workingBot: BotSummary?
    ) -> TurnActivityView {
        let rowDispatches = Dictionary(
            activity.compactMap { call in
                context.dispatches[call.id].map { (call.id, $0) }
            }, uniquingKeysWith: { first, _ in first })
        let rowSteps = Dictionary(
            rowDispatches.values.compactMap { record in
                context.botSteps[record.id].map { (record.id, $0) }
            }, uniquingKeysWith: { first, _ in first })
        return TurnActivityView(
            activity: activity,
            runningSince: isStreaming ? (context.streamingStartedAt ?? message.timestamp) : nil,
            duration: message.responseDuration,
            isAttached: isAttached,
            isLatest: isLatest,
            backgroundProcesses: isLatest ? model.backgroundProcesses : nil,
            expandsByDefault: !message.hasBodyText && !message.hasImages,
            bot: isStreaming ? workingBot : nil,
            botAvatar: workingBot.flatMap { botMode.avatarImages[$0.id] },
            streamingMood: streamingMood,
            streamingPhase: isStreaming ? context.streamingPhase : .idle,
            dispatches: rowDispatches,
            workers: context.workers.isEmpty
                ? [:]
                : SubagentWorkerList.placed(context.workers, in: activity),
            botLiveSteps: rowSteps,
            crew: isStreaming ? context.streamingCrew(botsByID: botMode.botsByID) : [],
            crewSteps: isStreaming
                ? Dictionary(
                    (context.mentions + context.workingBots).compactMap { record in
                        context.botSteps[record.id].map { (record.botID, $0) }
                    }, uniquingKeysWith: { first, _ in first }) : [:],
            crewMoods: isStreaming
                ? context.mentionMoods.merging(context.dispatchMoods) { first, _ in first } : [:],
            botsByID: botMode.botsByID,
            avatars: botMode.avatarImages,
            rosterRevision: botMode.rosterRevision,
            liveReasoning: isStreaming ? model.liveReasoning : nil
        )
    }

    @ViewBuilder
    func messageRow(
        _ message: ChatMessage, changes: [ConversationChangeSummary.File], snapshot: ConversationTranscriptSnapshot,
        defaultBot: BotSummary?
    ) -> some View {
        let target = MessageNavigatorTarget(sessionID: snapshot.sessionID ?? "", messageID: message.id)
        let context = snapshot.context
        let isStreaming = message.id == context.streamingID
        let streamingMood =
            isStreaming
            ? BotMood(
                status: context.status,
                compacting: context.compactingID != nil && context.compactingID == target.sessionID)
            : nil
        let activity = isStreaming ? context.streamingActivity : message.activity
        let workingBotID =
            message.botProfileID ?? model.activeBotProfileID ?? model.sessionProfileID
            ?? botMode.selectedProfileID
        // An unknown or unset profile falls back to the default Bot, as the handoff row does.
        let workingBot = workingBotID.flatMap { botMode.botsByID[$0] } ?? defaultBot
        // A finished reply leads its row, with the work behind it underneath. Live steps
        // stay above, where the reply streams in below them.
        let hidesReply = message.role == .hermes && !message.hasBodyText && !message.hasImages && !isStreaming
        let turn =
            message.role == .hermes && (isStreaming || !activity.isEmpty)
            ? turnActivity(
                message, activity: activity, context: context, isStreaming: isStreaming,
                isLatest: !snapshot.isPreview
                    && snapshot.nearbyMessage(at: snapshot.messageCount - 1)?.id == message.id,
                isAttached: !isStreaming && !hidesReply, streamingMood: streamingMood, workingBot: workingBot) : nil
        if let turn, !turn.isAttached {
            turn
                .equatable()
                .dockPadding(.horizontal, conversationMetrics.contentInset + 4)
                .dockPadding(.top, 8)
        }
        if hidesReply {
            EmptyView()
        } else {
            let owner = model.composerDraftKey
            let generation = model.sessionResumeGeneration
            ConversationMessageRow(
                message: message,
                changes: changes,
                isStreamingMessage: isStreaming,
                streamingMood: streamingMood,
                streamingText: model.streamingText,
                activeBotProfileID: model.activeBotProfileID,
                botsByID: botMode.botsByID,
                avatarImages: botMode.avatarImages,
                botRosterRevision: botMode.rosterRevision,
                onImagePreview: { image in
                    guard source.message(for: target) != nil else { return }
                    selectedChatImage = ChatImagePreview(image: image)
                },
                pendingAction: messageActionState.pendingAction(for: message.id),
                areSessionActionsAvailable:
                    context.actionsReady && !target.sessionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                isSpeaking: voiceOutput.speakingMessageID == message.id,
                metrics: conversationMetrics,
                actionTarget: target,
                delivery: context.deliveryStates[message.id],
                deliveryChecking: context.deliveryChecking,
                deliveryCheckNote: context.deliveryCheckNote,
                deliveryCheckAvailable: context.deliveryCheckAvailable,
                onCheckDelivery: {
                    Task { await model.checkDeliveryStatus(owner: owner, generation: generation) }
                },
                deliveryResendAvailable: context.deliveryResendAvailable,
                onResend: {
                    Task { await model.resendPendingMessage(message.id, owner: owner, generation: generation) }
                },
                onDeleteQueued: context.deletableQueuedMessages.contains(message.id)
                    ? { source.perform(.deleteQueued, target: target) } : nil,
                onCopy: { source.perform(.copy, target: target) },
                onBranch: { source.perform(.branch, target: target) },
                onReadAloud: { source.perform(.readAloud, target: target) },
                onRefresh: { source.perform(.refresh, target: target) },
                onReply: { source.perform(.reply, target: target) },
                showsPinAction: model.messagePinsSupported
                    && context.storedReferences[message.id] != nil
                    && message.systemEvent == nil && message.kanbanNotice == nil && !message.isError,
                isPinAvailable: model.canPinMessage(message),
                isPinned: model.isMessagePinned(message),
                isSpotlit: spotlightMessageID == message.id,
                onPin: { source.perform(.pin, target: target) },
                onOpenInTab: {
                    guard model.sessionActionsReady, let current = source.message(for: target) else { return }
                    SessionMessageTabs.shared.open(
                        current, in: chatTabHost.workspace(for: model) ?? WorkspaceIdentity.session(model))
                },
                forwardMenu: forwardRouter.map { router in
                    {
                        AnyView(
                            ChatDestinationRows(router: router) { destination in
                                guard model.sessionActionsReady, let current = source.message(for: target) else {
                                    return
                                }
                                let context = ChatContext(forwarding: current)
                                if let workspace = chatTabHost.workspace(for: model) {
                                    router.openBeside(context, destination: destination, in: workspace)
                                } else {
                                    router.attach(context, toBot: destination.bot, chat: destination.chat)
                                }
                            })
                    }
                },
                loadKanbanDetail: { notice in
                    await controlCenter.sessionKanbanTaskDetail(
                        notice.taskSummary, sessionIDs: Set(model.botActivitySessionIDs.compactMap { $0 }))
                }
            )
            .equatable()
            .generativeUIMessage(model: model, message: message)
            .modifier(OutgoingMessageMotion(sending: context.deliveryStates[message.id] == .sending))
            .contextMenu {
                if !snapshot.isPreview && message.role == .user && chapters.groups[message.id] == nil
                    && snapshot.context.streamingID == nil && !model.isSending
                {
                    Button("Collapse chapter from here") {
                        chapters.collapse(
                            after: message.id, messages: model.messages, streaming: model.streamingMessageID)
                    }.disabled(model.messages.last?.id == message.id)
                }
                if !isStreaming && !snapshot.isPreview && message.role == .hermes && message.hasBodyText
                    && message.systemEvent == nil && message.kanbanNotice == nil && !message.isError
                {
                    if let uid = context.storedReferences[message.id]?.uid,
                        let versions = source.versions.saved[uid], versions.count > 1, versions.last == message.text
                    {
                        Button("Compare saved versions") { comparison = versions }
                    }
                    if message.text.contains("# ") {
                        Button("Response outline") { outline = source.message(for: target) }
                    }
                    Button("Branch in split") {
                        guard let current = source.message(for: target), generation == model.sessionResumeGeneration
                        else { return }
                        Task { await model.branchConversation(from: current, inSplit: true) }
                    }.disabled(!model.sessionActionsReady)
                }
            }
        }
        // Outside the row, so a Bot's step updates never re-evaluate the reply.
        if let turn, turn.isAttached {
            turn
                .equatable()
                .dockPadding(.horizontal, conversationMetrics.contentInset + 4)
                .dockPadding(.bottom, DockSpacing.control)
        }
    }

}
