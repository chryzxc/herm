import SwiftUI

struct SessionDashboardCard: View, Equatable {
    @AppStorage("herm.chats.projectAccents") private var projectAccents = true
    let row: SessionDashboardRow
    let isCurrent: Bool
    let isLoadingSession: Bool
    let request: AttentionItem?
    let activity: LatestActivityItem?
    let profileID: String?
    let client: HermesRPCClientProtocol?
    /// Runtime IDs Hermes may key this saved session's live requests by.
    var runtimeIDs: [String] = []
    /// Only a gateway-owned turn can be interrupted from Herm.
    var isGatewayLive = false
    var onStopped: (() -> Void)?
    /// Not observed: tiles take only attention, answer and activity changes.
    var model: DockModel?
    /// Set only when several bots share the board.
    var bot: SessionDashboardBot?
    var onMarkRead: (() -> Void)?
    let onRespond: () -> Void
    @StateObject private var content = SessionDashboardCardContent()
    @StateObject private var live = SessionDashboardCardLiveState()
    @State private var draft = ""
    @State private var sending = false
    @State private var stopping = false
    @State private var actionError: String?
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dockHostVisible) private var hostVisible
    @FocusState private var replyFocused: Bool

    /// Closures and the unobserved model are left out: a tile re-renders only when its own data changes.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row && lhs.isCurrent == rhs.isCurrent && lhs.isLoadingSession == rhs.isLoadingSession
            && lhs.request == rhs.request && lhs.activity == rhs.activity && lhs.profileID == rhs.profileID
            && lhs.runtimeIDs == rhs.runtimeIDs && lhs.isGatewayLive == rhs.isGatewayLive && lhs.bot == rhs.bot
            && lhs.model === rhs.model
        // `client` is omitted: it only appears on connect, which also flips `isCurrent`.
    }

    private var attention: DockModel.SessionAttention? {
        if let owner = live.attention?.ownerProfileID,
            owner != (row.session.profileID ?? profileID ?? "default")
        {
            return nil
        }
        return live.attention
    }
    private var answer: AttentionAnswerState? { live.answer }
    private var liveActivity: String? { live.activity }
    private var ids: [String] { [row.id] + runtimeIDs }
    private var engaged: Bool { hovered || replyFocused || !draft.isEmpty }
    private var canSend: Bool {
        replyUnavailableReason == nil && !sending && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var isWorking: Bool { isCurrent && row.status == .working }
    private var replyUnavailableReason: String? {
        if !isCurrent { return "Activity is not current. Refresh to retry." }
        if row.status.requiresInput { return "Open the chat to respond." }
        if isWorking { return "Reply when this turn finishes." }
        return model?.quickMessageUnavailableReason(for: row.session)
    }

    private var needsPreview: Bool {
        isCurrent && hostVisible && request == nil && attention == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The tile opens its chat from anywhere but the reply row. The tap sits on
            // the content itself: behind the card it lost every click to the card fill.
            // Buttons inside (title, request choices) still take their own clicks first.
            VStack(alignment: .leading, spacing: 8) {
                header
                // A fixed four-line slot keeps tiles even without nested scroll bars;
                // a pending request grows it so its answers are never clipped.
                update.frame(
                    maxWidth: .infinity, minHeight: 64, maxHeight: attention == nil ? 64 : nil,
                    alignment: .topLeading
                )
                .clipped()
            }
            .dockPadding(EdgeInsets(top: 12, leading: 16, bottom: 10, trailing: 16))
            .contentShape(Rectangle())
            .dockTapAction(perform: open)
            footer
                .dockPadding(EdgeInsets(top: 0, leading: 16, bottom: 12, trailing: 16))
                // The field's own surface covers it, so only the margins around it open the chat.
                .background { Color.clear.contentShape(Rectangle()).dockTapAction(perform: open) }
        }
        .foregroundStyle(Color.dockPrimaryText)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .dockCard(padding: 0, isActive: hovered || replyFocused)
        .onHover { hovered = $0 }
        .animation(DockMotion.animation(reduceMotion: reduceMotion, duration: 0.16), value: hovered)
        .animation(nil, value: row.status)
        .task(
            id: "\(row.session.lastUpdatedAt?.timeIntervalSince1970 ?? 0)-\(row.session.messageCount)-\(needsPreview)"
        ) {
            guard let client, needsPreview else { return }
            await content.load(
                session: row.session, profileID: profileID, client: client, runtimeID: model?.notificationInstanceID)
        }
        // Subscribed while on screen only; a lazy grid keeps offscreen tiles around.
        .onAppear { if hostVisible { live.observe(model, ids: ids) } }
        .onDisappear { live.stop() }
        .onChange(of: hostVisible) { _, visible in
            if visible { live.observe(model, ids: ids) } else { live.stop() }
        }
        .onChange(of: runtimeIDs) { _, _ in
            if hostVisible { live.observe(model, ids: ids) }
        }
    }

    private func open() {
        if !isLoadingSession { onRespond() }
    }

    @ViewBuilder
    private var update: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let attention, let target = attention.responseTarget, isCurrent {
                attentionBody(attention, target: target)
            } else if let attention, isCurrent {
                Text(attention.summary).dockFont(.body).lineLimit(3)
            } else if let request {
                Text(request.title).dockFont(.body, weight: .semibold).lineLimit(1)
                Text(request.detail).dockFont(.body).lineLimit(3)
            } else if let preview = content.text ?? SessionDashboardCardContent.cachedPreview(row.session.preview) {
                Text(Self.renderedPreview(preview)).dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                    .lineLimit(4).help(preview)
            } else {
                Text(content.error == nil ? "No saved update yet." : "Latest reply unavailable.")
                    .dockFont(.body).foregroundStyle(Color.dockMetadataText)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let bot {
                    HStack(spacing: 6) {
                        BotAvatarView(bot: bot.summary, imageData: bot.image, size: 16, animated: false)
                            .accessibilityHidden(true)
                        Text(bot.summary.name).fontWeight(.medium).lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                }
                if let project = row.project {
                    let tint = projectAccents ? DockAccentColor.identity(for: project).color : style.secondaryText
                    DockIconLabel(project, icon: .folder, iconColor: tint).lineLimit(1)
                }
                if row.status == .unreadComplete {
                    SessionUnreadReplyBadge(
                        session: row.session,
                        seenStore: model?.sidebarSessionSeenStore ?? .shared)
                } else if isCurrent, let state = row.status.activityState {
                    DockActivityIndicator(state: state, unreadDot: true)
                }
                if !isCurrent || (row.status != .none && row.status != .unreadComplete) {
                    Text(statusText).lineLimit(1).layoutPriority(1)
                }
                if isWorking, let label = liveActivity ?? activity?.activityName {
                    Text(label).lineLimit(1)
                }
                Spacer(minLength: 0)
                if let date = row.session.lastUpdatedAt {
                    Text(date, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                        .dockFont(.metadata).foregroundStyle(Color.dockMetadataText).lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                if row.status == .unreadComplete, let onMarkRead {
                    DockIconButton(icon: .check, label: "Mark as read", size: 24, style: style, action: onMarkRead)
                        .disabled(!isCurrent || sending || !draft.isEmpty)
                        .help("Mark as read")
                }
            }
            .dockFont(.body).foregroundStyle(Color.dockMetadataText)
            .frame(height: 24)
            Button(action: onRespond) {
                Text(row.session.displayTitle)
                    .dockFont(.navigation, weight: .semibold)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.dockHover)
            .disabled(isLoadingSession)
            .help("Open \(row.session.displayTitle)")
        }
    }

    private var statusText: String {
        guard isCurrent else { return "Status not current" }
        switch row.status {
        case .none: return ""
        case .unreadComplete: return "Ready to review"
        default: return row.status.label
        }
    }

    @ViewBuilder
    private func attentionBody(_ attention: DockModel.SessionAttention, target: AttentionRequest) -> some View {
        Text(attention.summary).dockFont(.body, weight: .semibold).lineLimit(3).help(attention.summary)
        if attention.choices.isEmpty {
            Text("Open the chat to answer this request.").dockFont(.metadata)
                .foregroundStyle(Color.dockSecondaryText)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { choiceButtons(attention, target: target) }
                VStack(alignment: .leading, spacing: 6) { choiceButtons(attention, target: target) }
            }
            .dockButtonSize(.compact)
        }
        if let answer {
            HStack(spacing: 6) {
                if case .sending = answer { DockLoadingIndicator().controlSize(.mini) }
                Text(answer.message).lineLimit(3)
                if case .uncertain = answer {
                    Button("Check request") { model?.recheckAttention(target) }.buttonStyle(.dockSecondary)
                }
            }
            .dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
        }
    }

    @ViewBuilder
    private func choiceButtons(_ attention: DockModel.SessionAttention, target: AttentionRequest) -> some View {
        ForEach(attention.choices, id: \.self) { choice in
            let button = Button(role: choice == ApprovalChoice.deny ? .destructive : nil) {
                model?.answerAttention(target, choice: choice)
            } label: {
                Text(EdgeNotchTask.choiceLabel(choice)).lineLimit(1)
            }
            .disabled(answer?.blocksSubmission == true)
            .accessibilityLabel("Answer \(EdgeNotchTask.choiceLabel(choice)) for \(row.session.displayTitle)")
            if choice == attention.choices.first {
                button.buttonStyle(.dockPrimary)
            } else {
                button.buttonStyle(.dockSecondary)
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                TextField("", text: $draft)
                    .textFieldStyle(.plain)
                    .dockFont(.body)
                    .overlay(alignment: .leading) {
                        if draft.isEmpty {
                            Text(replyUnavailableReason ?? "Reply…")
                                .dockFont(.body).foregroundStyle(Color.dockMetadataText).lineLimit(1)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .help(replyUnavailableReason ?? "Press Return to send")
                    .focused($replyFocused)
                    .onSubmit(send)
                    .disabled(replyUnavailableReason != nil || sending)
                    .accessibilityLabel("Reply to \(row.session.displayTitle)")
                if isWorking, isGatewayLive {
                    DockIconButton(
                        icon: .stop, label: "Stop \(row.session.displayTitle)", isBusy: stopping, size: 24,
                        style: style, action: stop
                    )
                    .disabled(stopping)
                } else {
                    DockIconButton(
                        icon: .arrowUp, label: "Send reply to \(row.session.displayTitle)", isProminent: canSend,
                        isBusy: sending, size: 24, style: style, action: send
                    )
                    .disabled(!canSend)
                    // Same slot, so the field never resizes. Accent fill only when sendable;
                    // otherwise a quiet but legible neutral button.
                    .opacity(canSend || sending ? 1 : engaged ? 0.9 : 0.75)
                }
            }
            .dockPadding(.leading, 10)
            .dockPadding(.trailing, 4)
            .frame(height: 36)
            // At rest the reply is a quiet field; it takes its surface and border once the tile is engaged.
            .background(
                DockThemeShape(cornerRadius: DockLayout.controlRadius)
                    .fill(Color.dockControlSurface.opacity(engaged ? 1 : 0.75))
            )
            .overlay {
                DockThemeShape(cornerRadius: DockLayout.controlRadius)
                    .stroke(
                        replyFocused
                            ? Color.dockBorderStrong : Color.dockBorderLight.opacity(engaged ? 1 : 0.6),
                        lineWidth: DockLayout.hairline)
            }
            if let actionError {
                Text(actionError).dockFont(.metadata).foregroundStyle(Color.dockSecondaryText).lineLimit(2)
            }
        }
    }

    private var style: DockThemePalette { DockThemePalette(theme: DockThemeRuntime.current) }

    private static let renderedPreviews = SessionDashboardPreviewCache<AttributedString>(limit: 500)

    /// Markdown parsing is the costliest part of a tile; lazy grids re-create tiles on every scroll.
    static func renderedPreview(_ text: String) -> AttributedString {
        // Four visible lines need only an excerpt. The tooltip keeps the complete reply.
        let excerpt = String(text.prefix(1024))
        if let cached = renderedPreviews[excerpt] { return cached }
        let rendered = inlineMarkdown(excerpt)
        renderedPreviews[excerpt] = rendered
        return rendered
    }

    /// Keeps links and emphasis from the reply while flattening block structure into tile text.
    static func inlineMarkdown(_ text: String) -> AttributedString {
        (try? AttributedString(
            markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    private func send() {
        guard let model, replyUnavailableReason == nil, !sending else { return }
        sending = true
        actionError = nil
        model.sendQuickMessage(draft, to: row.session, profileID: profileID) { error in
            sending = false
            if let error {
                actionError = HermesDiagnosticsService.safeSummary(error)
            } else {
                draft = ""
            }
        }
    }

    private func stop() {
        guard let model, !stopping else { return }
        stopping = true
        actionError = nil
        let session = row.session
        let service = HermesWorkflowRPC(
            client: model.quickWorkflowClient, profileID: session.profileID ?? profileID)
        Task {
            do {
                try await service.stopSession(session)
                if let onStopped { onStopped() } else { model.loadSessions() }
            } catch {
                actionError = HermesDiagnosticsService.safeSummary(error.localizedDescription)
            }
            stopping = false
        }
    }
}
