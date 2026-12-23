import SwiftUI

/// A block of context (a Kanban card, a pull request, an issue) attached to
/// the composer. It renders as a chip and is prepended to the next prompt.
struct ChatContext: Identifiable, Equatable, Codable, Sendable {
    enum Kind: String, Codable, Sendable { case general, terminal, diff, conversation, file, capture }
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

    struct SharedBrowserTab: Equatable, Codable, Sendable {
        let owner: SessionBrowserKey
        let generation: UUID
        let targetID: String
    }

    static func prompt(_ text: String, contexts: [ChatContext]) -> String {
        var rendered = text
        for context in contexts {
            if let token = context.inlineToken {
                rendered = rendered.replacingOccurrences(of: token, with: context.body)
            }
        }
        return (contexts.filter { $0.inlineToken == nil }.map(\.body) + [rendered]).filter { !$0.isEmpty }.joined(
            separator: "\n\n")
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
    var selectConversation: ((HermesSession?) -> DockModel?)?
    /// Called once the target session is active, so the host can navigate to it.
    var onOpened: (String?) -> Void = { _ in }
    var onGatewayOpened: (SecondaryGatewayWorkspace, DockModel) -> Void = { _, _ in }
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

    var recentSessions: [HermesSession] {
        ((workspaceModel ?? model)?.sessions ?? [])
            .filter { !$0.isHidden }
            .sorted { ($0.lastUpdatedAt ?? .distantPast) > ($1.lastUpdatedAt ?? .distantPast) }
            .prefix(10)
            .map { $0 }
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

    @discardableResult
    func attach(_ context: ChatContext, toBot choice: BotChatChoice, onAttached: @escaping () -> Void = {})
        -> Task<Void, Never>?
    {
        let root = parent ?? self
        let gateway = choice.gatewayID.flatMap(gateways.workspace)
        let owner = gateway?.model ?? (choice.gatewayID == nil ? root.workspaceModel ?? root.model : nil)
        guard let owner, owner.isHermesConnected,
            let bot = (gateway?.bots ?? root.bots ?? owner.botMode).bots.first(where: {
                $0.id == choice.bot.id && !$0.isHidden
            })
        else {
            reportUnavailable()
            return nil
        }
        let chat = owner.botChatSession(bot)
        let destination = QuickDestination(
            profileID: chat.profileID, sessionID: chat.session.id, title: bot.name, gatewayID: gateway?.id)
        if let window = ConversationWindowStore.shared.window(for: destination) {
            guard let model = window.attachmentModel, model.sessionActionsReady,
                model.sessionProfileID == chat.profileID
            else {
                reportUnavailable()
                return nil
            }
            return stage(
                context, to: chat.session, on: model, gateway: gateway, botProfileID: chat.profileID,
                reveal: window.focus, onAttached: onAttached)
        }
        let model =
            choice.gatewayID == nil
            ? root.selectConversation?(chat.session) ?? owner
            : gateway.flatMap { select(on: $0, session: chat.session) }
        guard let model else {
            reportUnavailable()
            return nil
        }
        return stage(
            context, to: chat.session, on: model, gateway: gateway, botProfileID: chat.profileID,
            onAttached: onAttached)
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
        botProfileID: String? = nil, reveal: (() -> Void)? = nil, onAttached: @escaping () -> Void
    ) -> Task<Void, Never> {
        let root = parent ?? self
        return Task {
            guard
                await model.attachContext(
                    context, to: session, botProfileID: botProfileID,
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

/// "Attach to chat" submenu: a new chat or one of the recent sessions.
/// Hidden when no router is installed (previews, detached windows).
struct AttachToChatMenu: View {
    /// Header pill matching `GitHubLinkButton`; off for context menus.
    var pill = false
    /// Icon-only button for rows of `DockIconButton` actions; wins over `pill`.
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
            } else if pill {
                DockMenu(outlined: true) {
                    items(router)
                } label: {
                    HStack(spacing: 5) {
                        DockIcon(.chatCircleText, size: 12, color: Color.dockSecondaryText)
                        Text("Attach to chat")
                        DockIcon(.caretDown, size: 10, color: Color.dockMetadataText)
                    }
                }
                .fixedSize()
            } else {
                DockMenu("Attach to chat", icon: .chatCircleText) { items(router) }
            }
        }
    }

    @ViewBuilder
    private func items(_ router: ChatContextRouter) -> some View {
        Button("New chat") { router.attach(context(), to: nil) }
        BotChatDestinationMenu(router: router) { router.attach(context(), toBot: $0) }
        let sessions = router.recentSessions
        if !sessions.isEmpty {
            Divider()
            ForEach(sessions) { session in
                Button(session.title.isEmpty ? "Untitled chat" : session.title) {
                    router.attach(context(), to: session)
                }
            }
        }
    }
}

/// "Send to chat" for a Kanban task: stages a reference in a new or Bot chat on the task's own gateway.
/// Hidden when that gateway has no chat to send to.
struct KanbanSendToChatMenu: View {
    let task: KanbanTaskSummary
    /// The Hermes ID when `task.id` is scoped for a combined list.
    var originalID: String?
    var gateway: GatewayPagePicker.Option?
    @Environment(\.chatContextRouter) private var chatRouter

    var body: some View {
        if let router = chatRouter?.router(forGatewayID: gateway?.id) {
            SendToChatButton(defaultTitle: "New chat", primary: false, currentGatewayOnly: true) { destination in
                let context = ChatContext(
                    kanbanReference: task, originalID: originalID,
                    gatewayName: gateway?.name ?? router.workspaceModel?.gatewaySettings.name)
                if let destination {
                    router.attach(context, toBot: destination)
                } else {
                    router.attach(context, to: nil)
                }
            } label: {
                DockIconLabel("Send to chat", icon: .chatCircleText)
            }
            .environment(\.chatContextRouter, router)
        }
    }
}

struct BotChatDestinationMenu: View {
    let router: ChatContextRouter
    var currentGatewayOnly = false
    let onPick: (BotChatChoice) -> Void

    var body: some View {
        let choices = currentGatewayOnly ? router.currentGatewayBotChoices : router.botChoices
        DockMenu("Agent chat", icon: .robot) {
            BotChatPickerRows(choices: choices, onPick: onPick)
                .frame(width: choices.contains { $0.gatewayName != nil } ? 248 : 190)
        }
        .disabled(choices.isEmpty)
        .help(choices.isEmpty ? "No agents are available on connected gateways." : "Choose an agent and gateway")
    }
}

struct SendToChatButton<Label: View>: View {
    var defaultTitle = "Current chat"
    var primary = true
    var outlined = false
    var currentGatewayOnly = false
    let onChoose: (BotChatChoice?) -> Void
    @ViewBuilder let label: () -> Label
    @Environment(\.chatContextRouter) private var router

    var body: some View {
        if let router {
            DockMenu(outlined: outlined, primary: primary) {
                Button(defaultTitle, icon: .chatCircle) { onChoose(nil) }
                BotChatDestinationMenu(router: router, currentGatewayOnly: currentGatewayOnly) { onChoose($0) }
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
