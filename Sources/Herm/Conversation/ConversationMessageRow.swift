import AppKit
import Combine
import SwiftUI

extension ConversationTurnReceipt {
    init(_ message: ChatMessage, changes: [ConversationChangeSummary.File]) {
        let tools = message.activity.filter {
            $0.name != ActiveToolCall.thinkingName && $0.name != ActiveToolCall.compactionName
        }
        self.init(
            duration: message.durationLabel, model: message.responseRoute?.model ?? message.modelName,
            tools: tools.map(\.name), files: changes.map { DockModel.safeUserDiagnostic($0.path) },
            tests: TurnOutcomes(tools).tests?.label, tokens: message.tokenCount)
    }
}

enum ConversationMessageActionKind: String, CaseIterable, Identifiable {
    case copy
    case readAloud
    case branch
    case refresh
    case reply
    case pin
    case deleteQueued

    var id: String { rawValue }

    var icon: Ph {
        switch self {
        case .copy: .copy
        case .readAloud: .speakerHigh
        case .branch: .shuffleAngular
        case .refresh: .arrowClockwise
        case .reply: .arrowBendUpLeft
        case .pin: .pushPin
        case .deleteQueued: .trash
        }
    }

    var label: String {
        switch self {
        case .copy: "Copy message"
        case .readAloud: "Read message aloud"
        case .branch: "Branch from this message"
        case .refresh: "Refresh this response"
        case .reply: "Reply to this message"
        case .pin: "Pin message"
        case .deleteQueued: "Delete queued message"
        }
    }
}

/// One transcript bubble, isolating per-message SwiftUI work behind an O(1)
/// equality boundary. DockPopover rebuilds row values on every publication;
/// when nothing about the message or its bot attribution changed, SwiftUI
/// skips this body entirely and never touches the Markdown render cache.
struct ConversationMessageRow: View, Equatable {
    @Environment(\.sidebarPickerProfileID) private var pickerProfileID
    @Environment(\.chatSharesMacFiles) private var sharesMacFiles
    @Environment(\.conversationScrollController) private var scroll
    let message: ChatMessage
    let changes: [ConversationChangeSummary.File]
    let isStreamingMessage: Bool
    /// The live turn's ask (approval, clarify, compressing); nil keeps the busy face.
    let streamingMood: BotMood?
    let streamingText: StreamingText?
    let activeBotProfileID: String?
    let botsByID: [String: BotSummary]
    let avatarImages: [String: Data]
    let botRosterRevision: Int
    let themeRevision: Int
    let onImagePreview: (NSImage) -> Void
    let pendingAction: ConversationMessageActionKind?
    let areSessionActionsAvailable: Bool
    let isSpeaking: Bool
    let metrics: ConversationWorkspaceMetrics
    let actionTarget: MessageNavigatorTarget?
    let delivery: MessageDeliveryStatus?
    let deliveryChecking: Bool
    let deliveryCheckNote: String?
    let deliveryCheckAvailable: Bool
    let onCheckDelivery: () -> Void
    let deliveryResendAvailable: Bool
    let onResend: () -> Void
    let onDeleteQueued: (() -> Void)?
    let showsDeleteQueuedAction: Bool
    let onCopy: () -> Void
    let onBranch: () -> Void
    let onReadAloud: () -> Void
    let onRefresh: () -> Void
    let onReply: () -> Void
    let showsPinAction: Bool
    let isPinAvailable: Bool
    let isPinned: Bool
    /// A jump just landed here; the bubble plays the spotlight effect.
    let isSpotlit: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let onOpenInTab: (() -> Void)?
    let showsOpenInTabAction: Bool
    let onPin: () -> Void
    let forwardMenu: (() -> AnyView)?
    @Environment(\.sessionPreviewWorkspace) private var previewWorkspace
    @State private var confirmsQueuedDeletion = false
    @State private var confirmsResend = false
    /// Flips once, when the in-flight reply gets its first visible text. Until
    /// then the reply block is not drawn, so a working turn does not leave an
    /// empty padded band between the activity row and the composer (#236).
    @State private var streamingHasText = false
    @State private var hoverPresentation: ConversationRowHoverPresentation
    #if DEBUG
        @Environment(\.conversationRowEvaluation) private var evaluation
    #endif

    let loadKanbanDetail: ((KanbanNotice) async -> KanbanTaskDetail?)?
    init(
        message: ChatMessage,
        changes: [ConversationChangeSummary.File] = [],
        isStreamingMessage: Bool,
        streamingMood: BotMood? = nil,
        streamingText: StreamingText?,
        activeBotProfileID: String?,
        botsByID: [String: BotSummary],
        avatarImages: [String: Data],
        botRosterRevision: Int,
        themeRevision: Int = DockThemeRuntime.revision,
        onImagePreview: @escaping (NSImage) -> Void,
        pendingAction: ConversationMessageActionKind? = nil,
        areSessionActionsAvailable: Bool = true,
        isSpeaking: Bool = false,
        metrics: ConversationWorkspaceMetrics = .resolve(isFullscreen: false),
        actionTarget: MessageNavigatorTarget? = nil,
        delivery: MessageDeliveryStatus? = nil,
        deliveryChecking: Bool = false,
        deliveryCheckNote: String? = nil,
        deliveryCheckAvailable: Bool = false,
        onCheckDelivery: @escaping () -> Void = {},
        deliveryResendAvailable: Bool = false,
        onResend: @escaping () -> Void = {},
        onDeleteQueued: (() -> Void)? = nil,
        onCopy: @escaping () -> Void = {},
        onBranch: @escaping () -> Void = {},
        onReadAloud: @escaping () -> Void = {},
        onRefresh: @escaping () -> Void = {},
        onReply: @escaping () -> Void = {},
        showsPinAction: Bool = false,
        isPinAvailable: Bool = false,
        isPinned: Bool = false,
        isSpotlit: Bool = false,
        onPin: @escaping () -> Void = {},
        onOpenInTab: (() -> Void)? = nil,
        forwardMenu: (() -> AnyView)? = nil,
        loadKanbanDetail: ((KanbanNotice) async -> KanbanTaskDetail?)? = nil,
        hoverPresentation: ConversationRowHoverPresentation = ConversationRowHoverPresentation()
    ) {
        self.message = message
        self.changes = changes
        self.isStreamingMessage = isStreamingMessage
        self.streamingMood = streamingMood
        self.streamingText = streamingText
        self.activeBotProfileID = activeBotProfileID
        self.botsByID = botsByID
        self.avatarImages = avatarImages
        self.botRosterRevision = botRosterRevision
        self.themeRevision = themeRevision
        self.onImagePreview = onImagePreview
        self.pendingAction = pendingAction
        self.areSessionActionsAvailable = areSessionActionsAvailable
        self.isSpeaking = isSpeaking
        self.metrics = metrics
        self.actionTarget = actionTarget
        self.delivery = delivery
        self.deliveryChecking = deliveryChecking
        self.deliveryCheckNote = deliveryCheckNote
        self.deliveryCheckAvailable = deliveryCheckAvailable
        self.onCheckDelivery = onCheckDelivery
        self.deliveryResendAvailable = deliveryResendAvailable
        self.onResend = onResend
        self.onDeleteQueued = onDeleteQueued
        self.showsDeleteQueuedAction = onDeleteQueued != nil
        self.onCopy = onCopy
        self.onBranch = onBranch
        self.onReadAloud = onReadAloud
        self.onRefresh = onRefresh
        self.onReply = onReply
        self.showsPinAction = showsPinAction
        self.isPinAvailable = isPinAvailable
        self.isPinned = isPinned
        self.isSpotlit = isSpotlit
        self.onOpenInTab = onOpenInTab
        self.showsOpenInTabAction = onOpenInTab != nil
        self.onPin = onPin
        self.forwardMenu = forwardMenu
        self.loadKanbanDetail = loadKanbanDetail
        self._hoverPresentation = State(initialValue: hoverPresentation)
    }

    nonisolated static func == (lhs: ConversationMessageRow, rhs: ConversationMessageRow) -> Bool {
        lhs.message.id == rhs.message.id
            && lhs.changes == rhs.changes
            && lhs.message.contentRevision == rhs.message.contentRevision
            && lhs.message.attachmentURLs == rhs.message.attachmentURLs
            && lhs.message.restoredImageURLs == rhs.message.restoredImageURLs
            && lhs.message.role == rhs.message.role
            && lhs.message.images.elementsEqual(rhs.message.images, by: { $0 === $1 })
            && lhs.message.timestamp == rhs.message.timestamp
            && lhs.message.modelName == rhs.message.modelName
            && lhs.message.responseRoute == rhs.message.responseRoute
            && lhs.message.activity == rhs.message.activity
            && lhs.message.systemEvent == rhs.message.systemEvent
            && lhs.message.kanbanNotice == rhs.message.kanbanNotice
            && lhs.message.isBotHandoffReply == rhs.message.isBotHandoffReply
            && lhs.message.peerBotReceipt == rhs.message.peerBotReceipt
            && lhs.message.reactions == rhs.message.reactions
            && lhs.message.isSteering == rhs.message.isSteering
            && lhs.message.steeringStatus == rhs.message.steeringStatus
            && lhs.message.isError == rhs.message.isError
            && lhs.message.botProfileID == rhs.message.botProfileID
            && lhs.message.botDisplayName == rhs.message.botDisplayName
            && lhs.message.botMentions == rhs.message.botMentions
            && lhs.message.responseDuration == rhs.message.responseDuration
            && lhs.message.tokenCount == rhs.message.tokenCount
            && lhs.isStreamingMessage == rhs.isStreamingMessage
            && lhs.streamingMood == rhs.streamingMood
            && lhs.activeBotProfileID == rhs.activeBotProfileID
            && lhs.botRosterRevision == rhs.botRosterRevision
            && lhs.themeRevision == rhs.themeRevision
            && lhs.pendingAction == rhs.pendingAction
            && lhs.areSessionActionsAvailable == rhs.areSessionActionsAvailable
            && lhs.isSpeaking == rhs.isSpeaking
            && lhs.showsPinAction == rhs.showsPinAction
            && lhs.isPinAvailable == rhs.isPinAvailable
            && lhs.isPinned == rhs.isPinned && lhs.isSpotlit == rhs.isSpotlit
            && lhs.showsOpenInTabAction == rhs.showsOpenInTabAction
            && lhs.metrics == rhs.metrics
            && lhs.actionTarget == rhs.actionTarget
            && lhs.delivery == rhs.delivery && lhs.deliveryChecking == rhs.deliveryChecking
            && lhs.deliveryCheckNote == rhs.deliveryCheckNote
            && lhs.deliveryCheckAvailable == rhs.deliveryCheckAvailable
            && lhs.deliveryResendAvailable == rhs.deliveryResendAvailable
            && lhs.showsDeleteQueuedAction == rhs.showsDeleteQueuedAction
    }

    var body: some View {
        let _ = HermPerformanceRecorder.countBody("ConversationMessageRow")
        #if DEBUG
            let _ = evaluation?("message", -1)
        #endif
        Group {
            if message.role == .user {
                let fullText = GenerativeUIIntegration.displayUserText(message.text).trimmingCharacters(
                    in: .whitespacesAndNewlines)
                let attachments = UserMessageAttachments.split(fullText)
                let replySplit = ReplyQuote.split(attachments.text)
                let userText = replySplit?.body ?? attachments.text
                VStack(alignment: .trailing, spacing: 4) {
                    // Attachments sit above the text surface instead of inside
                    // the bubble, keeping media visually distinct from copy.
                    if !message.restoredImageURLs.isEmpty {
                        RestoredMessageImages(urls: message.restoredImageURLs, onPreview: onImagePreview)
                            .overlay(alignment: .topLeading) { userMessageReaction }
                    } else if !message.images.isEmpty {
                        UserMessageImages(
                            images: message.images,
                            cacheKey: { index in
                                ConversationThumbnailCache.key(
                                    messageID: message.id, index: index, imageCount: message.images.count,
                                    contentRevision: message.contentRevision)
                            },
                            onPreview: onImagePreview
                        )
                        .overlay(alignment: .topLeading) { userMessageReaction }
                    }
                    if !userText.isEmpty || !attachments.names.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            DockChipFlow(spacing: 6, hugsContent: true) {
                                ForEach(Array(attachments.files.enumerated()), id: \.offset) { index, file in
                                    // attachmentURLs holds one URL per pending label, in label order.
                                    let pendingIndex = attachments.files[..<index].filter(\.isPendingLabel).count
                                    let pendingURL =
                                        file.isPendingLabel && pendingIndex < message.attachmentURLs.count
                                        ? message.attachmentURLs[pendingIndex] : nil
                                    UserMessageAttachmentRow(
                                        name: file.name, url: sharesMacFiles ? file.url ?? pendingURL : pendingURL,
                                        remoteURL: sharesMacFiles ? nil : file.url)
                                }
                            }
                            if let quote = replySplit?.quote { ReplyQuoteChip(quote: quote, showsAuthor: false) }
                            if !userText.isEmpty {
                                InlineBotMentionText(
                                    text: userText,
                                    botMentions: ComposerBotMention.rebasing(
                                        message.botMentions, from: message.text, to: userText),
                                    resolvesRosterMentions: message.peerBotReceipt == nil,
                                    themeRevision: themeRevision)
                            }
                        }
                        .userMessageBubble(
                            isSteering: message.isSteering, isSpotlit: isSpotlit, reduceMotion: reduceMotion
                        )
                        .overlay(alignment: .topLeading) {
                            if !message.hasImages { userMessageReaction }
                        }
                    }

                    if let receipt = message.peerBotReceipt {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("Sent to \(receipt.botName) on \(receipt.gatewayName)")
                            Button("Open Bot Chat") { receipt.open() }
                                .buttonStyle(.dockLink)
                        }
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockSecondaryText)
                    }

                    ConversationMessageFooter(anchor: .trailing) {
                        ConversationRowHoverTimestamp(
                            text: delivery == .unconfirmed
                                ? message.timestamp.formatted(date: .omitted, time: .shortened) : message.timeLabel,
                            hover: hoverPresentation
                        )
                        .fixedSize(horizontal: delivery == .unconfirmed, vertical: false)
                        .help(message.timeLabel)
                        .dockFont(.machineMetadata)
                        .foregroundStyle(Color.dockMetadataText)
                    } status: {
                        userMessageStatus
                    } actions: {
                        ConversationHistoryActions(scroll: actionScrollController) { iconsOnly in
                            actionButton(.copy, action: onCopy, iconsOnly: iconsOnly)
                                .dockPadding(.leading, ConversationMessageFooterMetrics.itemSpacing)
                            if showsPinAction {
                                actionButton(.pin, action: onPin, isAvailable: isPinAvailable, iconsOnly: iconsOnly)
                            }
                        }
                        if let onDeleteQueued {
                            actionButton(
                                .deleteQueued, action: { confirmsQueuedDeletion = true },
                                isAvailable: areSessionActionsAvailable
                            )
                            .confirmationDialog(
                                "Delete queued message?", isPresented: $confirmsQueuedDeletion,
                                titleVisibility: .visible
                            ) {
                                Button("Delete queued message", role: .destructive, action: onDeleteQueued)
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text(
                                    "Hermes will remove this message from its queue. If it starts while being deleted, Hermes may stop that reply."
                                )
                            }
                        }
                    }
                    // Reserve space for the taller unconfirmed status and its action.
                    .frame(minHeight: 30)
                    .dockPadding(.horizontal, 4)
                    .dockPadding(.top, 2)
                }
                .onHover { hoverPresentation.isHovering = $0 }
                .frame(maxWidth: metrics.userMessageWidthFraction * metrics.readingWidth, alignment: .trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 40)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    let attributedBotID =
                        SessionBotParticipants.authorID(message, activeProfileID: activeBotProfileID)
                    // While streaming, the live activity row above already shows this Bot.
                    if let botProfileID = attributedBotID, !isStreamingMessage {
                        let bot = botsByID[botProfileID]
                        HStack(spacing: 9) {
                            if pickerProfileID != botProfileID {
                                if let bot {
                                    BotAvatarView(
                                        bot: bot,
                                        imageData: avatarImages[bot.id],
                                        size: 32,
                                        mood: isStreamingMessage ? streamingMood : nil,
                                        orbits: isStreamingMessage
                                    )
                                } else {
                                    BotFaceMark(id: botProfileID, size: 32, animated: true)
                                }
                            }
                            let requester =
                                message.isBotHandoffReply
                                ? activeBotProfileID.flatMap { $0 == botProfileID ? nil : botsByID[$0] } : nil
                            if let bot, let previewWorkspace {
                                Button(bot.name) {
                                    SessionMessageTabs.shared.open(.bot(bot), in: previewWorkspace)
                                }
                                .buttonStyle(.dockLink)
                                .dockFont(.metadata, weight: .medium)
                                .help("Preview " + bot.name)
                                if let requester {
                                    Text("replied to " + requester.name)
                                        .dockFont(.metadata).foregroundStyle(Color.dockMetadataText)
                                }
                            } else {
                                Text(message.botDisplayName ?? botProfileID)
                                    .dockFont(.metadata, weight: .medium).foregroundStyle(Color.dockSecondaryText)
                            }
                        }
                        .dockPadding(.horizontal, 4)
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("Message from \(bot?.name ?? message.botDisplayName ?? botProfileID)")
                    }

                    if !message.restoredImageURLs.isEmpty {
                        RestoredMessageImages(urls: message.restoredImageURLs, onPreview: onImagePreview)
                    }
                    let segments = replySegments
                    if let event = message.systemEvent, event.isFeed {
                        FeedEventRow(
                            event: event, line: FeedLine(message.text), timeLabel: message.timeLabel,
                            botsByID: botsByID, avatarImages: avatarImages)
                    } else if let event = message.systemEvent {
                        SystemEventCard(event: event, text: message.text, timeLabel: message.timeLabel)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else if let notice = message.kanbanNotice {
                        KanbanNoticeCard(
                            notice: notice, botID: message.botProfileID ?? activeBotProfileID,
                            timeLabel: message.timeLabel, botsByID: botsByID, avatarImages: avatarImages,
                            loadDetail: loadKanbanDetail.map { load in { await load(notice) } })
                    } else if !message.text.isEmpty || (isStreamingMessage && streamingHasText)
                        || segments.contains(where: {
                            if case .media = $0 { return true }
                            return false
                        })
                    {
                        let completion = completionMarkdown(segments: segments)
                        Group {
                            if let streamingText, isStreamingMessage || completion != nil {
                                // The row is an equatable boundary that does
                                // not observe live text. StreamingMessageText
                                // observes it and owns the native switch, so a
                                // long response can never freeze at the
                                // snapshot captured by the last row render.
                                StreamingMessageText(
                                    streaming: streamingText, messageID: message.id, completedMarkdown: completion,
                                    completionChunks: completion.flatMap { _ in
                                        streamingText.retainedCompletion(for: message.id)?.chunks
                                    })
                            } else if message.isError {
                                DockCallout(
                                    tone: .danger,
                                    icon: .warningCircle,
                                    title: "Request could not be completed",
                                    message: message.text
                                )
                            } else if message.isBotHandoffReply {
                                // A teammate's answer, quoted: it informs this
                                // chat but is not the assistant speaking.
                                ConversationReplyBody(segments: segments, changes: changes)
                                    .dockPadding(.leading, 12)
                                    .overlay(alignment: .leading) {
                                        Capsule()
                                            .fill(DockAccentColor.identity(for: message.botProfileID ?? "").fill)
                                            .frame(width: 2.5)
                                    }
                            } else {
                                ConversationReplyBody(segments: segments, changes: changes)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .dockPadding(.horizontal, 4)
                        .dockPadding(.vertical, 6)
                        .messageSpotlight(
                            isSpotlit, shape: AnyShape(RoundedRectangle(cornerRadius: 14, style: .continuous)),
                            lifts: false, reduceMotion: reduceMotion
                        )
                        .foregroundStyle(Color.dockPrimaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if message.kanbanNotice != nil || message.systemEvent != nil {
                        EmptyView()
                    } else if !message.isError, message.hasBodyText {
                        messageActions
                    } else if isStreamingMessage, streamingHasText {
                        StreamingResponseMetadata(
                            timestamp: message.timestamp,
                            timeLabel: message.timeLabel,
                            modelName: message.modelName,
                            responseDuration: message.responseDuration
                        )
                    } else if message.isError {
                        messageMetadata
                    }
                    if !isStreamingMessage, message.systemEvent == nil, message.kanbanNotice == nil,
                        hasMessageMetadata || !changes.isEmpty || !message.activity.isEmpty
                    {
                        let receipt = ConversationTurnReceipt(message, changes: changes)
                        if !receipt.facts.isEmpty {
                            DisclosureGroup("Turn summary") { receipt.dockPadding(.vertical, 6) }
                                .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                                .transaction { if reduceMotion { $0.animation = nil } }
                        }
                    }
                }
                .onHover { hoverPresentation.isHovering = $0 }
                .onReceive(Self.visibleTextChanges(isStreamingMessage ? streamingText : nil, messageID: message.id)) {
                    streamingHasText = $0
                }
            }
        }
        .dockPadding(.horizontal, metrics.contentInset)
        .dockPadding(.vertical, message.systemEvent != nil || message.kanbanNotice != nil ? 1 : 8)
        .dockPadding(.top, message.role == .user ? 12 : 0)
    }

    private var replySegments: [ChatMediaSegment] {
        guard message.systemEvent == nil, message.kanbanNotice == nil else { return [] }
        if isStreamingMessage || message.isError {
            guard message.text.isEmpty, !streamingHasText, !message.activity.isEmpty else { return [] }
        }
        return ChatMediaSegment.prepared(
            messageID: message.id, revision: message.contentRevision, text: message.text, activity: message.activity)
    }

    /// Only ordinary streamed replies can keep their native body during completion.
    private func completionMarkdown(segments: [ChatMediaSegment]) -> String? {
        guard !isStreamingMessage, !message.isError, !message.isBotHandoffReply, changes.isEmpty,
            let live = streamingText?.retainedCompletion(for: message.id),
            StreamingMarkdownRendererPolicy.usesNativeRenderer(for: live.text),
            !RichDocument.mentionsSurface(message.text),
            segments == [.markdown(message.text)]
        else { return nil }
        let text = message.text.trimmingCharacters(in: .newlines)
        guard live.text.trimmingCharacters(in: .newlines) == text, !RichMarkdownPart.isCandidate(text) else {
            return nil
        }
        return text
    }

    /// Emits only when the reply crosses from blank to visible text, so the row
    /// re-renders once per turn rather than on every streamed delta.
    static func visibleTextChanges(_ streaming: StreamingText?, messageID: UUID) -> AnyPublisher<Bool, Never> {
        guard let streaming else { return Just(false).eraseToAnyPublisher() }
        return streaming.$chunks
            .map { ConversationMessageRow.hasVisibleText(streaming.retainedCompletion(for: messageID)?.chunks ?? $0) }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    nonisolated static func hasVisibleText(_ chunks: [StreamingPresentationChunk]) -> Bool {
        chunks.contains { chunk in chunk.text.contains { !$0.isWhitespace } }
    }

    private var steeringLabel: String {
        let status = (message.steeringStatus ?? "queued").lowercased()
        return "Steering · \(status)"
    }

    private var userMessageReaction: some View {
        MessageReactionBadge(reactions: message.reactions, anchor: .bottomTrailing)
            .fixedSize(horizontal: true, vertical: false)
            .offset(x: -8, y: -11)
    }

    private var messageActions: some View {
        ConversationMessageFooter(anchor: .leading) {
            ConversationRowHoverTimestamp(
                text: hasMessageMetadata ? "· \(message.timeLabel)" : message.timeLabel,
                hover: hoverPresentation,
                alwaysVisible: message.isError
            )
            .dockFont(.machineMetadata)
            .foregroundStyle(Color.dockMetadataText)
            .lineLimit(1)
        } status: {
            messageMetadata
        } actions: {
            MessageReactionBadge(reactions: message.reactions)
                .dockPadding(.trailing, message.reactions.isEmpty ? 0 : 6)
            ConversationHistoryActions(scroll: actionScrollController) { iconsOnly in
                actionButton(.copy, action: onCopy, iconsOnly: iconsOnly)
                actionButton(.branch, action: onBranch, isAvailable: areSessionActionsAvailable, iconsOnly: iconsOnly)
                actionButton(.reply, action: onReply, isAvailable: areSessionActionsAvailable, iconsOnly: iconsOnly)
                if showsPinAction {
                    actionButton(.pin, action: onPin, isAvailable: isPinAvailable, iconsOnly: iconsOnly)
                }
                if iconsOnly {
                    moreMessageIcon
                } else {
                    moreMessageActions
                }
            }
            if isSpeaking {
                actionButton(.readAloud, action: onReadAloud, isAvailable: areSessionActionsAvailable)
            }
        }
        .dockButtonSize(.compact)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Message actions")
    }

    private var actionScrollController: ConversationScrollController? {
        guard !isStreamingMessage, !isSpeaking, !isPinned, !showsDeleteQueuedAction, pendingAction == nil else {
            return nil
        }
        return scroll
    }

    private var moreMessageIcon: some View {
        DockIcon(.dotsThree, size: 16, color: .dockSecondaryText)
            .frame(width: ConversationMessageFooterMetrics.actionWidth, height: DockControlMetrics.compactHeight)
    }

    private var moreMessageActions: some View {
        DockMenu {
            Button(action: onReadAloud) {
                Label(isSpeaking ? "Stop reading aloud" : "Read aloud", icon: isSpeaking ? .stop : .speakerHigh)
            }
            .disabled(pendingAction == .readAloud || !areSessionActionsAvailable)
            Button(action: onRefresh) { Label("Refresh this response", icon: .arrowClockwise) }
                .disabled(pendingAction != nil || !areSessionActionsAvailable)
            if let onOpenInTab {
                Button(action: onOpenInTab) { Label("Open message in new tab", icon: .arrowSquareOut) }
                    .disabled(isStreamingMessage || !areSessionActionsAvailable)
            }
            sendToBotMenu
        } label: {
            ZStack {
                moreMessageIcon
                    .opacity(pendingAction != nil && pendingAction != .refresh ? 0 : 1)
                if pendingAction != nil && pendingAction != .refresh {
                    DockLoadingIndicator().controlSize(.small)
                }
            }
        }
        .help("More message actions")
        .accessibilityLabel("More message actions")
    }

    @ViewBuilder
    private var sendToBotMenu: some View {
        if let forwardMenu, message.hasBodyText, message.systemEvent == nil, !message.isError {
            DockMenu("Forward to bot", icon: .paperPlaneTilt) { forwardMenu() }
                .disabled(!areSessionActionsAvailable)
        }
    }

    /// Steering or delivery state under a user message; always shown, so it sits beside the actions.
    @ViewBuilder
    private var userMessageStatus: some View {
        if message.isSteering && delivery == nil {
            Text(steeringLabel)
                .dockFont(.metadata, weight: .medium)
                .foregroundStyle(Color.dockAccent)
        }
        if let delivery {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: ConversationMessageFooterMetrics.itemSpacing) {
                    deliveryLabel(delivery)
                    if delivery == .unconfirmed { deliveryActions }
                }
                .fixedSize()
                if delivery == .unconfirmed {
                    HStack(spacing: ConversationMessageFooterMetrics.itemSpacing) {
                        deliveryLabel(delivery, compact: true)
                        deliveryActions
                    }
                    .fixedSize()
                    VStack(alignment: .trailing, spacing: 4) {
                        deliveryLabel(delivery)
                        deliveryActions
                    }
                }
            }
            .dockFont(.metadata)
            .foregroundStyle(Color.dockSecondaryText)
            .help(delivery == .accepted ? "Storage unconfirmed" : delivery.label)
            .confirmationDialog("Resend this message?", isPresented: $confirmsResend, titleVisibility: .visible) {
                Button("Resend", action: onResend)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(
                    "Herm checks Hermes history first. If delivery is still unconfirmed, resending to this conversation may create a duplicate."
                )
            }
        }
    }

    private func deliveryLabel(_ delivery: MessageDeliveryStatus, compact: Bool = false) -> some View {
        HStack(spacing: 4) {
            if delivery == .sending || deliveryChecking {
                DockLoadingIndicator().controlSize(.small)
            } else if delivery == .unconfirmed {
                DockIcon(.warningCircle, size: 13, color: .dockWarning).frame(width: 16).accessibilityHidden(true)
            }
            Text(compact ? "Unconfirmed" : delivery.label)
                .accessibilityLabel(delivery.label)
                .fixedSize(horizontal: delivery == .unconfirmed, vertical: false)
        }
    }

    private var deliveryActions: some View {
        HStack(spacing: ConversationMessageFooterMetrics.itemSpacing) {
            Button(action: onCheckDelivery) {
                ZStack {
                    Text("Check status").opacity(deliveryChecking ? 0 : 1)
                    Text("Checking…").opacity(deliveryChecking ? 1 : 0)
                }
            }
            .accessibilityLabel(deliveryChecking ? "Checking…" : "Check status")
            .buttonStyle(.dockLink)
            .disabled(deliveryChecking || !deliveryCheckAvailable)
            .help(deliveryCheckNote ?? "Look for this message in Hermes history.")
            Button("Resend…") { confirmsResend = true }
                .buttonStyle(.dockLink)
                .disabled(deliveryChecking || !deliveryResendAvailable)
                .help(
                    deliveryResendAvailable
                        ? "Resend this message to the current conversation."
                        : "Resend is available when the conversation is ready and idle.")
        }
    }

    private var hasMessageMetadata: Bool {
        message.responseRoute != nil || message.modelName != nil || message.durationLabel != nil
            || message.tokenCount != nil
    }

    /// Duration, tokens and route after the assistant's actions.
    @ViewBuilder
    private var messageMetadata: some View {
        if hasMessageMetadata {
            HStack(spacing: ConversationMessageFooterMetrics.itemSpacing) {
                if let durationLabel = message.durationLabel {
                    HStack(spacing: 4) {
                        DockIcon(.timer, size: 12, color: .dockMetadataText)
                        Text(durationLabel)
                    }
                }
                if let tokenCount = message.tokenCount {
                    Text("· \(SessionTokenFormatting.format(tokenCount))")
                        .help("Tokens used by this turn, including tool calls and context")
                }
                if let route = message.responseRoute {
                    if message.durationLabel != nil || message.tokenCount != nil { Text("·") }
                    ProviderLabel(route.provider, title: "\(route.provider) · \(route.model)")
                        .help("\(route.provider) · \(route.model)")
                } else if let modelName = message.modelName {
                    Text("· \(modelName)")
                }
            }
            .dockFont(.machineMetadata)
            .foregroundStyle(Color.dockMetadataText)
            .lineLimit(1)
        }
    }

    @ViewBuilder
    private func actionButton(
        _ kind: ConversationMessageActionKind,
        action: @escaping () -> Void,
        isAvailable: Bool = true,
        iconsOnly: Bool = false
    ) -> some View {
        if iconsOnly {
            DockIcon(kind.icon, size: 12, color: .dockSecondaryText)
                .frame(width: ConversationMessageFooterMetrics.actionWidth, height: DockControlMetrics.compactHeight)
                .opacity(isAvailable ? 1 : ConversationMessageFooterMetrics.disabledOpacity)
        } else if kind == .copy {
            DockCopyButton(
                accessibilityLabel: kind.label,
                presentation: .icon,
                iconSize: 12,
                action: action
            )
            .buttonStyle(MessageActionButtonStyle())
            .contentShape(Rectangle())
        } else {
            let icon =
                kind == .readAloud && isSpeaking ? Ph.stop : kind.icon
            let label =
                kind == .pin && isPinned
                ? "Unpin message" : kind == .readAloud && isSpeaking ? "Stop reading aloud" : kind.label
            let isPending = pendingAction == kind
            let anotherMutationIsPending =
                pendingAction != nil
                && (kind == .branch || kind == .refresh)
                && !isPending
            let isActive = (kind == .readAloud && isSpeaking) || (kind == .pin && isPinned)
            let iconColor =
                isActive
                ? Color.dockPrimaryText
                : Color.dockSecondaryText
            Button(action: action) {
                if isPending {
                    DockLoadingIndicator().controlSize(.small)
                } else {
                    DockIcon(icon, size: 12, weight: isActive ? .fill : .regular, color: iconColor)
                }
            }
            .buttonStyle(MessageActionButtonStyle())
            .accessibilityAddTraits(isActive ? .isSelected : [])
            .dockToggleIndicator(kind == .pin || kind == .readAloud ? isActive : nil)
            .contentShape(Rectangle())
            .help(label)
            .accessibilityLabel(label)
            .accessibilityValue(isAvailable ? "Available" : "Unavailable until a conversation session is selected")
            .disabled(isPending || anotherMutationIsPending || !isAvailable)
        }
    }

}

/// Kanban wake notice as a signage card (DESIGN.md anatomy): status dot,
/// card title and id, then the status label in the tone hue with one detail
/// line. Clicking reveals the card's run chain (which bot handed off to
/// which) and the full handoff, fetched from the card because Hermes only
/// notifies terminal events and clips the notice to its first line.
/// A row Hermes produced itself: label and first line, full text on expand.
struct SystemEventCard: View {
    let event: SystemEvent
    let text: String
    let timeLabel: String
    @State var isExpanded = false
    @State var hoverPresentation = ConversationRowHoverPresentation()
    #if DEBUG
        @Environment(\.conversationRowEvaluation) private var evaluation
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        #if DEBUG
            let _ = evaluation?("system", -1)
        #endif
        if event.isModelSwitch {
            HStack(alignment: .firstTextBaseline, spacing: DockSpacing.tight) {
                DockIcon(.swap, size: 12, color: .dockMetadataText)
                Group {
                    if let switchProvider = SystemEvent.modelSwitchProvider(text) {
                        let summary = Text(switchProvider.summary)
                        let provider = ProviderLabel(switchProvider.provider).lineLimit(1)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 4) {
                                summary
                                provider
                            }
                            .fixedSize(horizontal: true, vertical: false)
                            VStack(spacing: 2) {
                                summary
                                provider
                            }
                        }
                    } else {
                        Text(SystemEvent.modelSwitchSummary(text))
                    }
                }
                .foregroundStyle(Color.dockSecondaryText)
                .textSelection(.enabled)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            }
            .dockFont(.metadata)
            .dockPadding(.horizontal, 6)
            .dockPadding(.vertical, 4)
            .dockPill()
            .frame(maxWidth: .infinity, alignment: .center)
            .dockPadding(.vertical, 6)
            .help("\(SystemEvent.modelSwitchSummary(text))\n\(timeLabel)")
            .accessibilityElement(children: .combine)
            .accessibilityHint(timeLabel)
        } else {
            let firstLine = text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? text
            let canExpand = firstLine != text || text.count > 90
            VStack(alignment: .leading, spacing: DockSpacing.micro) {
                Button {
                    withAnimation(DockMotion.disclosure(reduceMotion: reduceMotion)) { isExpanded.toggle() }
                } label: {
                    HStack(spacing: DockSpacing.tight) {
                        DockIcon(event.tone.activityIcon, size: 12, weight: .fill, color: event.tone.color)
                        Text(event.label)
                            .fontWeight(.medium)
                            .foregroundStyle(Color.dockSecondaryText)
                            .fixedSize()
                        if !isExpanded {
                            Self.inlineMarkdown(firstLine)
                                .foregroundStyle(Color.dockMetadataText)
                                .lineLimit(1)
                                .layoutPriority(-1)
                        }
                        Spacer(minLength: DockSpacing.control)
                        Text(timeLabel).foregroundStyle(Color.dockMetadataText).fixedSize()
                        if canExpand {
                            DockIcon(isExpanded ? .caretDown : .caretRight, size: 10, color: .dockMetadataText)
                        }
                    }
                    .dockFont(.machineMetadata)
                    .dockPadding(.horizontal, 8)
                    .frame(height: 26)
                    .background(
                        ConversationRowHoverBackground(hover: hoverPresentation, isExpanded: isExpanded)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.dockHover)
                .disabled(!canExpand)
                .onHover { hoverPresentation.isHovering = $0 }
                .help(canExpand ? (isExpanded ? "Collapse" : "Show full text") : "")

                if isExpanded {
                    Self.inlineMarkdown(text)
                        .dockFont(.body)
                        .foregroundStyle(Color.dockSecondaryText)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .dockPadding(.leading, 10)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(event.tone.color.opacity(0.5)).frame(width: 2)
                        }
                        .dockPadding(.leading, 14)
                        .dockPadding(.bottom, 4)
                        .transition(.dockPanelReveal)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(event.label): \(text)")
        }
    }

    /// Bold and code spans render; block markdown stays literal text.
    static func inlineMarkdown(_ text: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return Text((try? AttributedString(markdown: text, options: options)) ?? AttributedString(text))
    }
}

/// One plugin feed entry: tone icon, headline, the bots it names as avatar
/// chips, tags, then the card id and time. Click shows the quoted detail.
struct FeedEventRow: View {
    let event: SystemEvent
    let line: FeedLine
    let timeLabel: String
    let botsByID: [String: BotSummary]
    let avatarImages: [String: Data]
    @State var isExpanded = false
    @State var hoverPresentation = ConversationRowHoverPresentation()
    #if DEBUG
        @Environment(\.conversationRowEvaluation) private var evaluation
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Detail lines, or a headline too long for one line, can expand.
    private var canExpand: Bool { line.detail != nil || line.headline.count > 90 }

    var body: some View {
        #if DEBUG
            let _ = evaluation?("feed", -1)
        #endif
        VStack(alignment: .leading, spacing: DockSpacing.micro) {
            Button {
                guard canExpand else { return }
                withAnimation(DockMotion.disclosure(reduceMotion: reduceMotion)) { isExpanded.toggle() }
            } label: {
                HStack(alignment: .center, spacing: DockSpacing.tight) {
                    DockIcon(event.tone.activityIcon, size: 13, weight: .fill, color: event.tone.color)
                    ForEach(Array(line.bots.enumerated()), id: \.offset) { _, id in
                        BotChip(id: id, botsByID: botsByID, avatarImages: avatarImages)
                    }
                    SystemEventCard.inlineMarkdown(line.headline.isEmpty ? event.label : line.headline)
                        .dockFont(.body)
                        .foregroundStyle(Color.dockPrimaryText)
                        .lineLimit(isExpanded ? nil : 1)
                        .fixedSize(horizontal: false, vertical: isExpanded)
                        .layoutPriority(1)
                    ForEach(Array(line.tags.enumerated()), id: \.offset) { _, tag in
                        Text(tag).foregroundStyle(Color.dockSecondaryText).lineLimit(1)
                    }
                    Spacer(minLength: DockSpacing.control)
                    // A narrow column (a popped-out window) keeps only the time, rather than
                    // widening the whole transcript past the window edge.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: DockSpacing.tight) {
                            Text(event.label).help("Posted by the \(event.label) plugin")
                            if let id = line.id { Text(id) }
                            Text(timeLabel)
                        }
                        Text(timeLabel)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    if canExpand {
                        DockIcon(isExpanded ? .caretDown : .caretRight, size: 10, color: .dockMetadataText)
                    }
                }
                .dockFont(.machineMetadata)
                .foregroundStyle(Color.dockMetadataText)
                .dockPadding(.horizontal, 8)
                .frame(height: isExpanded ? nil : 28)
                .clipped()
                .background(
                    ConversationRowHoverBackground(hover: hoverPresentation, isExpanded: isExpanded)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .onHover { hoverPresentation.isHovering = $0 }
            .help(canExpand ? (isExpanded ? "Hide details" : "Show details") : "")

            if isExpanded, let detail = line.detail {
                SystemEventCard.inlineMarkdown(detail)
                    .dockFont(.body)
                    .foregroundStyle(Color.dockSecondaryText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .dockPadding(.leading, 10)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(event.tone.color.opacity(0.5)).frame(width: 2)
                    }
                    .dockPadding(.leading, 14)
                    .dockPadding(.bottom, 4)
                    .transition(.dockPanelReveal)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(event.label): \(line.headline)")
    }

}

extension DockStatusTone {
    /// Leading icon for one-line activity rows (feeds, kanban notices).
    var activityIcon: Ph {
        switch self {
        case .complete: .checkCircle
        case .working: .play
        case .review: .magnifyingGlass
        case .queued: .arrowsClockwise
        case .attention: .warningCircle
        default: .pulse
        }
    }
}

/// A bot named inline: avatar and name, or `@id` for an unknown bot.
struct BotChip: View {
    let id: String
    let botsByID: [String: BotSummary]
    let avatarImages: [String: Data]
    var displayName: String? = nil
    var showsPreview = false

    var body: some View {
        HStack(spacing: 4) {
            if let bot = botsByID[id] {
                BotAvatarView(bot: bot, imageData: avatarImages[bot.id], size: 16, orbits: false)
                Text(bot.name).underline(showsPreview)
            } else {
                BotFaceMark(id: id, size: 16, animated: true)
                Text(displayName ?? id).underline(showsPreview)
            }
        }
        .foregroundStyle(Color.dockSecondaryText)
        .lineLimit(1)
        .dockPill(compact: true)
        .fixedSize()
    }
}

struct KanbanNoticeCard: View {
    let notice: KanbanNotice
    var botID: String?
    var timeLabel: String = ""
    var botsByID: [String: BotSummary] = [:]
    var avatarImages: [String: Data] = [:]
    var loadDetail: (() async -> KanbanTaskDetail?)?
    @State private var isExpanded = false
    @State private var isHovering = false
    @State private var card: KanbanTaskDetail?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: DockSpacing.micro) {
            Button {
                withAnimation(DockMotion.disclosure(reduceMotion: reduceMotion)) { isExpanded.toggle() }
            } label: {
                HStack(alignment: .center, spacing: DockSpacing.tight) {
                    DockIcon(notice.tone.activityIcon, size: 13, weight: .fill, color: notice.tone.color)
                    if let botID {
                        BotChip(id: botID, botsByID: botsByID, avatarImages: avatarImages)
                    }
                    Text(notice.label)
                        .dockFont(.body, weight: .medium)
                        .foregroundStyle(notice.tone.color)
                        .fixedSize()
                    Text(notice.title ?? "Kanban \(notice.taskID)")
                        .dockFont(.body, weight: .semibold)
                        .foregroundStyle(Color.dockPrimaryText)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if !isExpanded, let detail = notice.detail {
                        Text(detail.split(separator: "\n").first.map(String.init) ?? detail)
                            .dockFont(.body)
                            .foregroundStyle(Color.dockSecondaryText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: DockSpacing.control)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: DockSpacing.tight) {
                            Text(notice.taskID)
                            Text(timeLabel)
                        }
                        Text(timeLabel)
                    }
                    DockIcon(isExpanded ? .caretDown : .caretRight, size: 10, color: .dockMetadataText)
                }
                .dockFont(.machineMetadata)
                .lineLimit(1)
                .foregroundStyle(Color.dockMetadataText)
                .dockPadding(.horizontal, 8)
                .frame(height: 28)
                .clipped()
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.dockPrimaryText.opacity(isHovering || isExpanded ? 0.05 : 0))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .help(isExpanded ? "Hide details" : "Show details")

            if isExpanded {
                VStack(alignment: .leading, spacing: DockSpacing.micro) {
                    if let runs = card?.runs, runs.count > 1 {
                        ForEach(runs) { run in
                            HStack(spacing: DockSpacing.tight) {
                                Text(run.profile ?? "worker").fontWeight(.medium).foregroundStyle(Color.dockPrimaryText)
                                Text(Self.outcomeLabel(run)).foregroundStyle(
                                    run.error == nil ? Color.dockSecondaryText : Color.dockWarning)
                                Spacer(minLength: DockSpacing.control)
                                if let at = run.endedAt ?? run.startedAt {
                                    Text(at.formatted(date: .omitted, time: .shortened)).foregroundStyle(
                                        Color.dockMetadataText)
                                }
                            }
                            .dockFont(.machineMetadata)
                            .help(run.error ?? run.summary ?? "")
                        }
                    }
                    if let card {
                        let step = [card.status, card.currentStepKey, card.assignee.map { "@\($0)" }]
                            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                        Text(step)
                            .dockFont(.machineMetadata)
                            .foregroundStyle(Color.dockMetadataText)
                    }
                    // Created/picked-up/unblocked carry no summary; show the task body instead.
                    if let text = card.flatMap(notice.fullSummary(in:)) ?? notice.detail ?? card?.body {
                        MarkdownMessageView(markdown: text.trimmingCharacters(in: .whitespacesAndNewlines))
                            .equatable()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .dockPadding(.leading, 10)
                .overlay(alignment: .leading) {
                    Rectangle().fill(notice.tone.color.opacity(0.5)).frame(width: 2)
                }
                .dockPadding(.leading, 14)
                .dockPadding(.bottom, 4)
                .task {
                    guard card == nil, let loadDetail else { return }
                    card = await loadDetail()
                }
                .transition(.dockPanelReveal)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : .dockEase(duration: 0.16)) { isHovering = hovering }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Kanban \(notice.taskID): \(notice.label)\(notice.title.map { ", \($0)" } ?? "")")
    }

    /// `review_requested` → "Review requested"; falls back to the run status.
    static func outcomeLabel(_ run: KanbanRunSummary) -> String {
        let raw = (run.outcome ?? run.status).replacingOccurrences(of: "_", with: " ")
        return raw.prefix(1).uppercased() + raw.dropFirst()
    }
}
