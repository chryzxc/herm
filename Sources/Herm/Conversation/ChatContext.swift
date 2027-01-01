import SwiftUI

/// A block of context (a Kanban card, a pull request, an issue) attached to
/// the composer. It renders as a chip and is prepended to the next prompt.
struct ChatContext: Identifiable, Equatable, Codable, Sendable {
    enum Kind: String, Codable, Sendable { case general, terminal, diff, conversation, file, capture, forwarded }
    var kind = Kind.general
    var inlineToken: String? = nil
    /// Stable source identity, so attaching the same item twice is a no-op.
    let id: String
    let title: String
    let body: String
    /// Project a new chat should be scoped to, when the source has one.
    var attachmentURL: URL? = nil
    var projectPath: String? = nil
    var sharedBrowserTab: SharedBrowserTab? = nil
    /// Pin number to attachment identity. Image order can change until the send snapshot is taken.
    var browserReviewImages: [Int: UUID]? = nil

    struct SharedBrowserTab: Equatable, Codable, Sendable {
        let owner: SessionBrowserKey
        let generation: UUID
        let targetID: String
    }

    static func prompt(_ text: String, contexts: [ChatContext], imageIDs: [UUID] = []) -> String {
        var rendered = text
        for context in contexts {
            if let token = context.inlineToken {
                rendered = rendered.replacingOccurrences(of: token, with: context.promptBody(imageIDs: imageIDs))
            }
        }
        let blocks = contexts.filter { $0.inlineToken == nil }
        // A note introduces the message it forwards; other context leads the prompt.
        return
            (blocks.filter { $0.kind != .forwarded }.map { $0.promptBody(imageIDs: imageIDs) } + [rendered]
            + blocks.filter { $0.kind == .forwarded }.map(\.body))
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private func promptBody(imageIDs: [UUID]) -> String {
        guard let browserReviewImages, !imageIDs.isEmpty else { return body }
        let references = browserReviewImages.sorted { $0.key < $1.key }.compactMap { pin, id -> String? in
            guard let index = imageIDs.firstIndex(of: id), imageIDs.lastIndex(of: id) == index else { return nil }
            return "Pin \(pin) screenshot: Image \(index + 1)"
        }
        return ([body] + references).joined(separator: "\n")
    }

    /// Restoring or saving a draft creates new attachment identities in the same order.
    func rebindingBrowserImages(from old: [UUID], to new: [UUID]) -> Self {
        guard let browserReviewImages else { return self }
        var copy = self
        copy.browserReviewImages = browserReviewImages.compactMapValues { id in
            guard old.count == new.count, let index = old.firstIndex(of: id), old.lastIndex(of: id) == index else {
                return nil
            }
            return new[index]
        }
        return copy
    }

    init(forwarding message: ChatMessage) {
        let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let excerpt = text.split(separator: "\n").first.map { String($0.prefix(80)) } ?? "Message"
        self.init(
            id: "forward:" + message.id.uuidString, title: "Forwarded: " + excerpt,
            body: "Forwarded message:\n" + text)
        kind = .forwarded
    }

    init(id: String, title: String, body: String, projectPath: String? = nil) {
        self.id = id
        self.title = title
        self.body = body
        self.projectPath = projectPath
    }

    init(kanbanTask task: KanbanTaskSummary) {
        var lines = ["Kanban task \(task.id): \"\(task.title)\"", "Status: \(task.status)"]
        if let priority = task.priority, !priority.isEmpty { lines.append("Priority: \(priority)") }
        if let assignee = task.assignee, !assignee.isEmpty { lines.append("Assignee: \(assignee)") }
        if let board = task.boardSlug, !board.isEmpty { lines.append("Board: \(board)") }
        if let detail = task.detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
            lines += ["", detail]
        }
        let key = task.boardSlug.map { "kanban:\($0):\(task.id)" } ?? "kanban:\(task.id)"
        self.init(id: key, title: task.title, body: lines.joined(separator: "\n"))
    }

    init(kanbanReference task: KanbanTaskSummary, originalID: String?, gatewayName: String?) {
        let taskID = originalID ?? task.id
        var lines = ["Hermes Kanban task reference", "Task ID: \(taskID)"]
        if let board = task.boardSlug, !board.isEmpty { lines.append("Board: \(board)") }
        if let gatewayName { lines.append("Gateway: \(gatewayName)") }
        lines.append("Title: \(task.title)")
        lines += ["", "Look up this task in Hermes Kanban by task ID and board to load the full current record."]
        let key = task.boardSlug.map { "kanban:\($0):\(task.id)" } ?? "kanban:\(task.id)"
        self.init(id: key, title: task.title, body: lines.joined(separator: "\n"))
    }

    init(pullRequest pr: PullRequestRecord) {
        self.init(
            id: pr.id,
            title: "PR #\(pr.displayNumber) \(pr.title)",
            body: """
                Pull request #\(pr.displayNumber), "\(pr.title)", in \(pr.repository.id).
                PR: \(pr.webURL?.absoluteString ?? "Unavailable")
                Branch: \(pr.headBranch) → \(pr.baseBranch)
                Head: \(pr.headRevision ?? "unknown")
                Readiness: \(pr.readinessLabel)
                Description:
                \(String(pr.body.prefix(12_000)))
                """,
            projectPath: pr.localPath.isEmpty ? nil : pr.localPath
        )
    }

    init(issue: GitHubIssueRecord) {
        self.init(
            id: "github:\(issue.repository.id)#\(issue.number)",
            title: "Issue #\(issue.number) \(issue.title)",
            body: """
                Issue #\(issue.number), "\(issue.title)", in \(issue.repository.id).
                Issue: \(issue.webURL?.absoluteString ?? "Unavailable")
                Description:
                \(String(issue.body.prefix(12_000)))
                """,
            projectPath: issue.localPath.isEmpty ? nil : issue.localPath
        )
    }

    init(repository: GitHubRepositorySummary) {
        var lines = [
            "GitHub repository \(repository.id).", "Repository: \(repository.reference.webURL.absoluteString)",
        ]
        if let branch = repository.defaultBranch { lines.append("Default branch: \(branch)") }
        if let language = repository.language { lines.append("Language: \(language)") }
        if !repository.description.isEmpty { lines += ["Description:", repository.description] }
        self.init(id: "github:\(repository.id)", title: repository.id, body: lines.joined(separator: "\n"))
    }
}

/// Stable, app-wide handle for "attach to chat". A class (not a closure) in
/// the environment so equatable views like the Kanban board don't re-render
/// every time the host view re-evaluates.
@MainActor
final class ChatContextRouter {
    weak var model: DockModel?
    weak var workspaceModel: DockModel?
    weak var bots: BotModeModel?
    weak var control: ControlCenterModel?
    var selectConversation: ((HermesSession?) -> DockModel?)?
    /// Called once the target session is active, so the host can navigate to it.
    var onOpened: (String?) -> Void = { _ in }
    var onGatewayOpened: (SecondaryGatewayWorkspace, DockModel) -> Void = { _, _ in }
    /// Starts a primary-gateway chat like the sidebar does, then hands over the new chat's model.
    var startPrimaryChat: ((String?, @escaping (DockModel) -> Void) -> Void)?
    private let gateways: GatewayWorkspaces
    private weak var parent: ChatContextRouter?
    private weak var originGateway: SecondaryGatewayWorkspace?
    private var originGatewayID: String?
    private var scoped: [ObjectIdentifier: ChatContextRouter] = [:]

    init(gateways: GatewayWorkspaces = .shared) { self.gateways = gateways }

    func scope(to gateway: SecondaryGatewayWorkspace, model: DockModel) -> ChatContextRouter {
        let root = parent ?? self
        let key = ObjectIdentifier(model)
        if let router = root.scoped[key], router.originGateway === gateway { return router }
        root.scoped = root.scoped.filter { $0.value.model != nil }
        let router = ChatContextRouter(gateways: gateways)
        router.parent = root
        router.originGateway = gateway
        router.originGatewayID = gateway.id
        router.model = model
        router.workspaceModel = gateway.model
        router.bots = gateway.bots
        root.scoped[key] = router
        return router
    }

    func scopeToPrimary(model: DockModel) -> ChatContextRouter {
        let root = parent ?? self
        if root.model === model { return root }
        let key = ObjectIdentifier(model)
        if let router = root.scoped[key], router.model === model { return router }
        root.scoped = root.scoped.filter { $0.value.model != nil }
        let router = ChatContextRouter(gateways: gateways)
        router.parent = root
        router.model = model
        router.workspaceModel = root.workspaceModel
        router.bots = root.bots
        router.selectConversation = { [weak root] in root?.selectConversation?($0) }
        root.scoped[key] = router
        return router
    }

    var primaryBots: BotModeModel? { (parent ?? self).bots }

    func router(forGatewayID id: String?) -> ChatContextRouter? {
        guard let id else { return self }
        let root = parent ?? self
        if id == (root.workspaceModel ?? root.model)?.gatewaySettings.id { return root }
        guard let gateway = gateways.workspace(id) else { return nil }
        return root.scope(to: gateway, model: gateway.activeConversation)
    }

    var currentGatewayBotChoices: [BotChatChoice] { botChoices.filter { $0.gatewayID == originGatewayID } }

    func attachToCurrentChat(_ context: ChatContext) {
        guard let model else { return }
        model.attachedContexts.removeAll { $0.id == context.id }
        model.attachedContexts.append(context)
        model.requestComposerFocus()
    }

    /// `nil` session starts a new chat.
    func attach(_ context: ChatContext, to session: HermesSession?, onAttached: @escaping () -> Void = {}) {
        let gateway = originGateway
        let target =
            originGatewayID == nil
            ? selectConversation?(session) ?? model
            : gateway.flatMap { select(on: $0, session: session) }
        guard let target else {
            reportUnavailable()
            return
        }
        stage(context, to: session, on: target, gateway: gateway, onAttached: onAttached)
    }

    var botChoices: [BotChatChoice] {
        let root = parent ?? self
        guard let primary = root.workspaceModel ?? root.model else { return [] }
        let peers = gateways.peerBotSources(excluding: primary.gatewaySettings.id)
        let main = GatewayBotListSource(
            gatewayID: nil, name: primary.gatewaySettings.name, isLocal: primary.sharesMacWorkspace,
            bots: root.bots ?? primary.botMode)
        let sources = (primary.isHermesConnected ? [main] : []) + peers
        let showGateways = !gateways.workspaces.isEmpty
        return sources.flatMap { source in
            source.bots.bots.filter { !$0.isHidden }.map { bot in
                BotChatChoice(
                    bot: bot, avatar: source.bots.avatarImages[bot.id], gatewayID: source.gatewayID,
                    gatewayName: showGateways ? source.name : nil, isLocal: source.isLocal)
            }
        }
    }

    /// The connected runtime and live roster behind a choice; nil once its gateway or bot is gone.
    private func owner(of choice: BotChatChoice) -> (model: DockModel, bots: [BotSummary], bot: BotSummary)? {
        let root = parent ?? self
        let gateway = choice.gatewayID.flatMap(gateways.workspace)
        let model = gateway?.model ?? (choice.gatewayID == nil ? root.workspaceModel ?? root.model : nil)
        guard let model, model.isHermesConnected else { return nil }
        let bots = (gateway?.bots ?? root.bots ?? model.botMode).bots
        guard let bot = bots.first(where: { $0.id == choice.bot.id && !$0.isHidden }) else { return nil }
        return (model, bots, bot)
    }

    /// One page of the bot's own conversations, read from its gateway. Main chats, automations and
    /// worker runs are skipped, so this keeps reading until a page has a row to show or history ends.
    func existingSessions(of choice: BotChatChoice, offset: Int = 0) async throws
        -> (rows: [HermesSession], next: Int?)
    {
        guard let owner = owner(of: choice) else { throw HermesGateway.GatewayError.disconnected }
        let mainChats = SessionSidebarBotChats(owner.bots)
        var offset: Int? = offset
        while let current = offset {
            let page = try await owner.model.interruptRPC.sidebarSessionHistory(
                profileID: owner.bot.id, offset: current)
            try Task.checkCancellation()
            let rows = SessionRecentsType.conversations.matching(page.rows).filter {
                !$0.isHidden && mainChats.includes($0, fallbackProfileID: owner.bot.id)
            }
            if !rows.isEmpty { return (rows, page.next) }
            offset = page.next
        }
        return ([], nil)
    }

    /// Opens the destination as a tab beside `workspace`'s chat with `context` staged, so the
    /// reader keeps their place. A chat already on screen elsewhere is used where it is.
    func openBeside(_ context: ChatContext, destination: ChatDestination, in workspace: String) {
        let choice = destination.bot
        guard let (runtime, _, bot) = owner(of: choice) else {
            reportUnavailable()
            return
        }
        let gateway = choice.gatewayID.flatMap(gateways.workspace)
        var botChat: HermesSession?
        var target = QuickDestination(
            profileID: bot.id, title: bot.name + " · New session", gatewayID: choice.gatewayID)
        switch destination.chat {
        case .main:
            let main = runtime.botChatSession(bot)
            botChat = main.session
            target.profileID = main.profileID
            target.sessionID = main.session.id
            target.title = bot.name
        case .newSession: break
        case .session(let session):
            target.profileID = session.profileID ?? bot.id
            target.sessionID = session.id
            target.title = session.displayTitle
        }
        if SessionMessageTabs.shared.stage(context, for: target, in: workspace) { return }
        if isOpenElsewhere(target, runtime: runtime, gateway: gateway) {
            attach(context, toBot: choice, chat: destination.chat)
            return
        }
        let chat = InspectorChat(
            destination: target, botChat: botChat, runtime: runtime, bots: gateway?.bots ?? primaryBots,
            control: gateway?.control ?? (parent ?? self).control)
        chat.stage(context)
        SessionMessageTabs.shared.open(.chat(chat), in: workspace)
    }

    private func isOpenElsewhere(
        _ target: QuickDestination, runtime: DockModel, gateway: SecondaryGatewayWorkspace?
    ) -> Bool {
        guard let id = target.sessionID else { return false }
        if ConversationWindowStore.shared.window(for: target) != nil { return true }
        // Bots without a main chat yet share one placeholder ID, so the profile must match too.
        func isTarget(_ sessionID: String?, _ profileID: String?) -> Bool {
            sessionID == id && (profileID ?? "default") == (target.profileID ?? "default")
        }
        if isTarget(runtime.navigationSessionID, runtime.sessionProfileID ?? runtime.profileScopeID) { return true }
        return (gateway?.panes ?? .shared).panels.contains { panel in
            panel.tabs.contains { $0.gatewayID == target.gatewayID && isTarget($0.sessionID, $0.profileID) }
        }
    }

    @discardableResult
    func attach(
        _ context: ChatContext, toBot choice: BotChatChoice, chat: ChatDestination.Chat = .main,
        onAttached: @escaping () -> Void = {}
    ) -> Task<Void, Never>? {
        let root = parent ?? self
        let gateway = choice.gatewayID.flatMap(gateways.workspace)
        guard let (owner, _, bot) = owner(of: choice) else {
            reportUnavailable()
            return nil
        }
        var context = context
        let session: HermesSession?
        let profileID: String
        switch chat {
        case .main:
            let main = owner.botChatSession(bot)
            session = main.session
            profileID = main.profileID
        case .newSession:
            session = nil
            profileID = bot.id
            // A folder on this gateway means nothing on another one.
            if choice.gatewayID != originGatewayID { context.projectPath = nil }
        case .session(let existing):
            session = existing
            profileID = existing.profileID ?? bot.id
        }
        let isMainChat = if case .main = chat { true } else { false }
        if let session {
            let destination = QuickDestination(
                profileID: profileID, sessionID: session.id, title: isMainChat ? bot.name : session.displayTitle,
                gatewayID: gateway?.id)
            if let window = ConversationWindowStore.shared.window(for: destination) {
                guard let model = window.attachmentModel, model.sessionActionsReady,
                    model.sessionProfileID == profileID
                else {
                    reportUnavailable()
                    return nil
                }
                return stage(
                    context, to: session, on: model, gateway: gateway, profileID: profileID, isMainChat: isMainChat,
                    reveal: window.focus, onAttached: onAttached)
            }
        }
        let model =
            choice.gatewayID == nil
            ? root.selectConversation?(session) ?? owner
            : gateway.flatMap { select(on: $0, session: session) }
        guard let model else {
            reportUnavailable()
            return nil
        }
        return stage(
            context, to: session, on: model, gateway: gateway, profileID: profileID, isMainChat: isMainChat,
            onAttached: onAttached)
    }

    /// Gateways that can take the current draft. The current one stays listed while it reconnects.
    var draftGateways: [GatewayPagePicker.Option] {
        guard let primary = (parent ?? self).workspaceModel else { return [] }
        return ([primary] + gateways.workspaces.map(\.model))
            .filter { $0.isHermesConnected || $0.gatewaySettings.id == model?.gatewaySettings.id }
            .map { .init(id: $0.gatewaySettings.id, name: $0.gatewaySettings.name, isLocal: $0.sharesMacWorkspace) }
    }

    var hasSeveralGateways: Bool { !gateways.workspaces.isEmpty }

    /// Only a chat with nothing sent yet can change its bot or gateway, and only from its own composer.
    func canMoveDraft(from source: DockModel) -> Bool {
        source === model && source.messages.isEmpty && !source.isSending && !source.isCreatingSession
            && source.activeBotProfileID == nil && !source.isRestoringSession
            && source.sessionTranscriptLoadState == .ready
    }

    /// Moves the whole unsent draft into a new chat with another bot or on another gateway.
    /// The draft leaves its composer only once the new chat exists.
    func moveDraft(toGatewayID id: String, profileID: String? = nil) {
        guard let source = model, canMoveDraft(from: source) else { return }
        let root = parent ?? self
        let gateway = gateways.workspace(id)
        guard let owner = gateway?.model ?? root.workspaceModel, owner.gatewaySettings.id == id,
            owner.isHermesConnected
        else {
            DockActionErrorCenter.shared.report(
                "Couldn’t change gateway", message: "The selected gateway is unavailable. Your draft is still here.")
            return
        }
        let move = ComposerDraftMove(from: source)
        if let gateway {
            guard let target = select(on: gateway, session: nil) else { return }
            target.newChat(profileID: profileID)
            move.finish(in: target)
            root.onGatewayOpened(gateway, target)
            target.requestComposerFocus()
        } else if let start = root.startPrimaryChat {
            start(profileID) { move.finish(in: $0) }
        } else {
            owner.newChat(profileID: profileID)
            move.finish(in: owner)
            root.onOpened(nil)
        }
    }

    private func select(on gateway: SecondaryGatewayWorkspace, session: HermesSession?) -> DockModel? {
        guard gateways.workspace(gateway.id) === gateway else { return nil }
        if let session, gateway.panes.focusOpenSession(session.id, profileID: session.profileID) {
            return gateway.activeConversation
        }
        gateway.panes.focusWorkspaceConversation()
        return gateway.model
    }

    private func reportUnavailable() {
        DockActionErrorCenter.shared.report("Couldn’t attach to chat", message: "The selected chat is unavailable.")
    }

    @discardableResult
    private func stage(
        _ context: ChatContext, to session: HermesSession?, on model: DockModel, gateway: SecondaryGatewayWorkspace?,
        profileID: String? = nil, isMainChat: Bool = false, reveal: (() -> Void)? = nil,
        onAttached: @escaping () -> Void
    ) -> Task<Void, Never> {
        let root = parent ?? self
        return Task {
            guard
                await model.attachContext(
                    context, to: session, profileID: profileID, isMainChat: isMainChat,
                    isCurrentTarget: {
                        guard let gateway else { return true }
                        return self.gateways.workspace(gateway.id) === gateway && gateway.model.isHermesConnected
                    })
            else {
                reportUnavailable()
                return
            }
            if let reveal {
                reveal()
            } else if let gateway {
                root.onGatewayOpened(gateway, model)
            } else {
                root.onOpened(model.sessionID)
            }
            onAttached()
        }
    }
}

private struct ChatContextRouterKey: EnvironmentKey {
    static let defaultValue: ChatContextRouter? = nil
}

extension EnvironmentValues {
    var chatContextRouter: ChatContextRouter? {
        get { self[ChatContextRouterKey.self] }
        set { self[ChatContextRouterKey.self] = newValue }
    }
}

/// Where context goes: one bot, then its main chat, a new session, or one of its sessions.
struct ChatDestination {
    enum Chat {
        case main, newSession
        case session(HermesSession)
    }

    let bot: BotChatChoice
    let chat: Chat
}

/// "Attach to chat" submenu: pick a bot, then which of its chats.
/// Hidden when no router is installed (previews, detached windows).
struct AttachToChatMenu: View {
    /// Icon-only in toolbars, labeled in context menus.
    var icon = false
    let context: () -> ChatContext
    @Environment(\.chatContextRouter) private var router

    var body: some View {
        if let router {
            if icon {
                DockMenu {
                    items(router)
                } label: {
                    DockIconButtonLabel(icon: .chatCircleText)
                }
                .buttonStyle(.dockHover)
                .fixedSize()
                .help("Attach to chat")
                .accessibilityLabel("Attach to chat")
            } else {
                DockMenu("Attach to chat", icon: .chatCircleText) { items(router) }
            }
        }
    }

    private func items(_ router: ChatContextRouter) -> some View {
        ChatDestinationRows(router: router) { router.attach(context(), toBot: $0.bot, chat: $0.chat) }
    }
}

/// "Send to chat" for a Kanban task: stages a reference in a bot's chat on the task's own gateway.
/// Hidden when that gateway has no chat to send to.
struct KanbanSendToChatMenu: View {
    let task: KanbanTaskSummary
    /// The Hermes ID when `task.id` is scoped for a combined list.
    var originalID: String?
    var gateway: GatewayPagePicker.Option?
    @Environment(\.chatContextRouter) private var chatRouter

    var body: some View {
        if let router = chatRouter?.router(forGatewayID: gateway?.id) {
            DockMenu("Send to chat", icon: .chatCircleText) {
                ChatDestinationRows(router: router, currentGatewayOnly: true) { destination in
                    let context = ChatContext(
                        kanbanReference: task, originalID: originalID,
                        gatewayName: gateway?.name ?? router.workspaceModel?.gatewaySettings.name)
                    router.attach(context, toBot: destination.bot, chat: destination.chat)
                }
            }
        }
    }
}

/// The one destination flow behind every Send to chat and Attach to chat menu:
/// searchable bots, each opening its main chat, a new session, or its existing sessions.
struct ChatDestinationRows: View {
    let router: ChatContextRouter
    var currentGatewayOnly = false
    let onPick: (ChatDestination) -> Void

    var body: some View {
        let choices = currentGatewayOnly ? router.currentGatewayBotChoices : router.botChoices
        if choices.isEmpty {
            DockEmptyState(title: "No agents available", detail: "Connect a gateway to choose an agent.")
                .dockPadding(12)
                .frame(width: 240)
        } else {
            BotChatPickerRows(rows: choices) { choice in
                DockMenu {
                    BotDestinationRows(router: router, choice: choice) {
                        onPick(ChatDestination(bot: choice, chat: $0))
                    }
                } label: {
                    // Takes the row's slack, so the gateway pill sits beside the caret.
                    BotChatChoiceLabel(choice: choice).frame(maxWidth: .infinity, alignment: .leading)
                        .layoutPriority(1)
                }
            }
            .frame(width: choices.contains { $0.gatewayName != nil } ? 272 : 214)
        }
    }
}

struct BotDestinationRows: View {
    let router: ChatContextRouter
    let choice: BotChatChoice
    let onPick: (ChatDestination.Chat) -> Void

    var body: some View {
        Button("Main chat", icon: .chatCircle) { onPick(.main) }
        Button("New session", icon: .notePencil) { onPick(.newSession) }
        DockMenu("Existing sessions", icon: .clockCounterClockwise) {
            ExistingSessionRows(router: router, choice: choice, onNew: { onPick(.newSession) }) { onPick(.session($0)) }
        }
    }
}

/// One bot's sessions, read when the submenu opens and paged as the list or a search needs more.
struct ExistingSessionRows: View {
    let router: ChatContextRouter
    let choice: BotChatChoice
    let onNew: () -> Void
    let onPick: (HermesSession) -> Void
    @State private var retry = 0
    @State private var sessions: [HermesSession] = []
    @State private var next: Int? = 0
    @State private var isLoading = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !sessions.isEmpty {
                SessionPickerRows(sessions: sessions, loadMore: loadOlder, onPick: onPick)
            }
            if failed {
                DockEmptyState(
                    title: sessions.isEmpty ? "Sessions unavailable" : "Couldn’t load older sessions",
                    icon: .warning
                ) {
                    Button("Try again") {
                        failed = false
                        retry += 1
                    }.dockMenuKeepOpen()
                }.dockPadding(12)
            } else if isLoading || (sessions.isEmpty && next != nil) {
                HStack(spacing: 6) {
                    DockLoadingIndicator(size: 12).accessibilityHidden(true)
                    Text("Loading sessions…")
                }
                .dockFont(.body)
                .foregroundStyle(Color.dockMetadataText)
                .dockPadding(.horizontal, 8)
                .dockPadding(.vertical, 6)
            } else if sessions.isEmpty {
                DockEmptyState(title: "No sessions yet", icon: .chatCircle) {
                    Button("New session", icon: .notePencil) { onNew() }
                }.dockPadding(12)
            }
        }
        .frame(width: 320, alignment: .leading)
        .task(id: retry) { await load() }
    }

    private var loadOlder: (@MainActor () async -> Void)? {
        guard next != nil, !failed else { return nil }
        return { await load() }
    }

    private func load() async {
        guard !isLoading, !failed, let offset = next else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await router.existingSessions(of: choice, offset: offset)
            sessions = DockModel.mergingSidebarHistory(sessions, with: page.rows)
            next = page.next
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

struct SendToChatButton<Label: View>: View {
    var primary = true
    var outlined = false
    /// `nil` only without a router, where the current chat is the one destination.
    let onChoose: (ChatDestination?) -> Void
    @ViewBuilder let label: () -> Label
    @Environment(\.chatContextRouter) private var router

    var body: some View {
        if let router {
            DockMenu(outlined: outlined, primary: primary) {
                ChatDestinationRows(router: router) { onChoose($0) }
            } label: {
                HStack(spacing: 6) {
                    label()
                    if primary || outlined { DockIcon(.caretDown, size: 10).accessibilityHidden(true) }
                }
            }
        } else {
            Button {
                onChoose(nil)
            } label: {
                label()
            }.buttonStyle(.dockPrimary)
        }
    }
}
