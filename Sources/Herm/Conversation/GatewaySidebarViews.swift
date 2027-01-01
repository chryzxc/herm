import Combine
import SwiftUI

struct GatewaySidebarScopeBar: View {
    let picker: GatewayPagePicker
    let style: DockThemePalette

    var body: some View {
        let hasFilter = picker.selection != nil
        HStack(spacing: DockSpacing.micro) {
            picker.sidebarTrigger
            DockIconButton(icon: .x, label: "Clear gateway filter", hasBackground: false, size: 24, style: style) {
                picker.selection = nil
            }
            .opacity(hasFilter ? 1 : 0)
            .disabled(!hasFilter)
            .allowsHitTesting(hasFilter)
            .accessibilityHidden(!hasFilter)
            Spacer(minLength: 4)
        }
        .dockPadding(.horizontal, 12)
        .dockPadding(.vertical, 4)
    }
}

struct GatewaySidebarProfileScope {
    let profileID: String?

    func includes(_ ownerID: String?) -> Bool {
        profileID == nil || profileID == (ownerID ?? "default")
    }
}

struct GatewaySidebarBotRoster<Content: View>: View {
    @ObservedObject var bots: BotModeModel
    @Environment(\.dockHostVisible) private var hostVisible
    @ViewBuilder let content: (BotModeModel) -> Content

    var body: some View {
        content(bots)
            .environment(\.botActivityPresentation, bots.activityPresentation)
            .task(id: hostVisible ? ObjectIdentifier(bots) : nil) {
                guard hostVisible else { return }
                await bots.refreshNow(probeCapability: true, minimumInterval: 10)
            }
    }
}

/// Re-renders when any remote roster changes, for views that combine several gateways' bots.
struct GatewayRostersObserver<Content: View>: View {
    let rosters: [BotModeModel]
    var directoryChanges: [AnyPublisher<Void, Never>] = []
    @ViewBuilder let content: () -> Content
    @State private var revision = 0

    var body: some View {
        // Reading the revision makes this body depend on it, without resetting drag state as `.id` would.
        let _ = revision
        content()
            .onReceive(Publishers.MergeMany(rosters.map(\.objectWillChange))) { _ in revision &+= 1 }
            .onReceive(Publishers.MergeMany(directoryChanges)) { _ in revision &+= 1 }
    }
}

/// One bot on one gateway, keyed so a single cross-gateway order can hold it.
struct GatewayBotKey<Gateway> {
    let key: BotSummary
    let bot: BotSummary
    let roster: BotModeModel
    let gateway: Gateway?

    static func id(gatewayID: String, botID: String) -> String { "\(gatewayID)\u{1F}\(botID)" }

    /// Primary gateway first, then each gateway; `bots` keeps each gateway's own order. The saved
    /// cross-gateway order then ranks these keys; unranked bots keep this default slot.
    @MainActor static func entries(
        primaryID: String, primary: (roster: BotModeModel, bots: [BotSummary]),
        gateways: [(id: String, gateway: Gateway, roster: BotModeModel, bots: [BotSummary])]
    ) -> [Self] {
        let groups =
            [(primaryID, Gateway?.none, primary.roster, primary.bots)]
            + gateways.map { ($0.id, Optional($0.gateway), $0.roster, $0.bots) }
        return groups.flatMap { id, gateway, roster, bots in
            bots.filter { !$0.isHidden }.map { bot in
                Self(
                    key: BotSummary(
                        id: Self.id(gatewayID: id, botID: bot.id), name: bot.name, title: nil, description: nil,
                        model: nil, isActive: false, chat: nil, avatarURL: nil, preview: nil,
                        lastActive: bot.sidebarActivity(),
                        isHidden: false, hasAvatar: false, isDefault: false),
                    bot: bot, roster: roster, gateway: gateway)
            }
        }
    }
}

struct GatewaySessionPill: View {
    let name: String
    var isLocal: Bool? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let isLocal {
                DockIcon(isLocal ? .desktop : .globe, size: 11, color: .dockSecondaryText)
                    .accessibilityHidden(true)
            }
            Text(name).lineLimit(1)
        }
        .foregroundStyle(Color.dockSecondaryText)
        .frame(maxWidth: isLocal == nil ? 74 : 108)
        .fixedSize(horizontal: true, vertical: false)
        .dockPill(compact: true)
        .help(name)
        .accessibilityLabel("Gateway: \(name)")
    }
}

struct GatewaySidebarRows: View {
    enum Contents {
        case gateway, pinned
        case projects(Binding<ChatListSort>)
        case session(HermesSession, SidebarSessionStatus? = nil)
    }

    let gateway: SecondaryGatewayWorkspace
    @ObservedObject var bots: BotModeModel
    let contents: Contents
    let selection: GatewaySessionReference?
    let style: DockThemePalette
    let onOpen: (SecondaryGatewayWorkspace, HermesSession) -> Void
    let onNew: (SecondaryGatewayWorkspace, GatewayProject?) -> Void
    var showsGatewayBadge = true
    var profileScope = GatewaySidebarProfileScope(profileID: nil)
    @State private var isExpanded = true
    @State private var visibleSessionLimit = SidebarPage.size
    @State private var expandedProjects = Set<ProfileScopedID>()
    @Environment(\.accessibilityReduceMotion) private var reduceProjectMotion
    @State private var projectLimits: [ProfileScopedID: Int] = [:]
    @State private var isLoadingOlderSessions = false

    var body: some View {
        switch contents {
        case .gateway:
            Section {
                if gateway.reachability != .connected {
                    GatewaySidebarConnectionStatus(workspace: gateway)
                        .dockPadding(.horizontal, 12)
                } else if isExpanded {
                    sessionRows(gateway.sidebarSessions, showEmpty: true)
                }
            } header: {
                DockSectionHeader(
                    title: gateway.settings.name,
                    count: gateway.reachability == .connected ? gateway.sidebarSessions.count : nil,
                    isExpanded: $isExpanded,
                    style: style, titleRole: .navigation, icon: gateway.settings.mode == .local ? .desktop : .globe
                ) {
                    DockIconButton(
                        icon: .notePencil, label: "New chat on \(gateway.settings.name)", hasBackground: false,
                        size: 24, style: style
                    ) {
                        onNew(gateway, nil)
                    }
                    .disabled(!gateway.canStartChat)
                    DockIconButton(
                        icon: .arrowsClockwise, label: "Refresh \(gateway.settings.name)", isBusy: gateway.isRefreshing,
                        hasBackground: false, size: 24, style: style, action: gateway.refresh
                    )
                    .opacity(gateway.issue == nil ? 1 : 0)
                    .disabled(gateway.issue != nil)
                    .accessibilityHidden(gateway.issue != nil)
                }
                .dockPadding(.top, style.sectionSpacing)
                .dockPadding(.bottom, isExpanded ? 2 : 0)
                .sessionSidebarStickyBackground()
                .accessibilityAddTraits(.isHeader)
            }
        case .pinned:
            sessionRows(gateway.sidebarPins.filter { profileScope.includes($0.profileID) })
        case .projects(let sort):
            if gateway.reachability == .connected { projectRows(sort: sort) }
        case .session(let session, let status):
            if gateway.reachability == .connected { sessionRows([session], statusOverride: status) }
        }
    }

    private var rowSection: String {
        if case .pinned = contents { return "gateway-\(gateway.id)-pinned" }
        return "gateway-\(gateway.id)-sessions"
    }

    private func sessionRows(
        _ sessions: [HermesSession], showEmpty: Bool = false, statusOverride: SidebarSessionStatus? = nil
    ) -> some View {
        Group {
            if showEmpty, sessions.isEmpty, gateway.issue == nil {
                statusText(
                    gateway.isRefreshing ? "Loading sessions…" : "No saved conversations", loading: gateway.isRefreshing
                )
            }
            ForEach(Array(sessions.prefix(visibleSessionLimit)), id: \.[sidebarSection: rowSection]) { session in
                sessionRow(session, statusOverride: statusOverride)
            }
            let canLoad = showEmpty && gateway.hasOlderSidebarSessions(profileID: nil)
            let showsMore = sessions.count > visibleSessionLimit || canLoad
            if showsMore || (visibleSessionLimit > 10 && sessions.count > 10) {
                Button(showsMore ? "Show more on \(gateway.settings.name)" : "Show fewer") {
                    guard showsMore else {
                        visibleSessionLimit = 10
                        return
                    }
                    visibleSessionLimit = min(visibleSessionLimit, sessions.count) + SidebarPage.size
                    guard canLoad, sessions.count < visibleSessionLimit else { return }
                    isLoadingOlderSessions = true
                    Task {
                        defer { isLoadingOlderSessions = false }
                        await gateway.loadOlderSidebarSessions(profileID: nil)
                    }
                }
                .buttonStyle(.dockPaginationLink)
                .disabled(isLoadingOlderSessions)
                .dockPadding(.leading, 12)
            }
        }
    }

    @AppStorage("herm.chats.projectAccents") private var projectAccents = true

    private func projectRows(sort: Binding<ChatListSort>) -> some View {
        let projects = gateway.sidebarProjects.filter { profileScope.includes($0.profileID) }
        return Group {
            if let issue = gateway.projectsIssue {
                statusText("\(gateway.settings.name) · \(issue)")
            } else if projects.isEmpty, !showsGatewayBadge {
                if gateway.isRefreshing {
                    statusText("Loading projects…", loading: true)
                } else {
                    statusText(
                        profileScope.profileID == nil
                            ? "No projects on \(gateway.settings.name)" : "No projects for this agent")
                }
            }
            let order = gateway.workspaceStore.chatProjectOrder
            let ordered = order.ordered(
                projects, sort: sort.wrappedValue, id: { $0.id }, activity: gateway.lastProjectActivity)
            let visible = ordered.map(\.id)
            ForEach(ordered) { project in projectRow(project, order: order, visible: visible, sort: sort) }
        }
        .dockPadding(.leading, 12)
    }

    private func projectRow(
        _ project: GatewayProject, order: ChatProjectOrder, visible: [ProfileScopedID], sort: Binding<ChatListSort>
    ) -> some View {
        let expanded = expandedProjects.contains(project.id)
        let title = SessionNavSidebarSnapshot.projectDisplayName(project.name)
        let prompts = gateway.sidebarPrompts
        let candidates =
            prompts.isEmpty ? [] : gateway.sessions(in: project).filter { gateway.sidebarBotChats.includes($0) }
        let lead = SessionAttentionPolicy.projectLead(candidates) { prompts[$0.scopedID] ?? .none }
        let urgency = expanded ? nil : lead.map { "\($0.reason) · \(candidates.count)" }
        let toggle: () -> Void = {
            withAnimation(DockMotion.disclosure(reduceMotion: reduceProjectMotion)) {
                if expanded { expandedProjects.remove(project.id) } else { expandedProjects.insert(project.id) }
            }
        }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    DockIcon(expanded ? .caretDown : .caretRight, size: 10, color: .dockSecondaryText)
                    DockIcon(
                        .folder, size: 14,
                        color: projectAccents ? DockAccentColor.identity(for: title).color : .dockSecondaryText)
                    Text(title)
                        .dockFont(.navigation, weight: .medium).lineLimit(1)
                    if showsGatewayBadge {
                        GatewaySessionPill(name: gateway.settings.name, isLocal: gateway.settings.mode == .local)
                    }
                    Spacer(minLength: 0)
                    if let urgency {
                        Text(urgency).dockFont(.metadata).foregroundStyle(Color.dockWarning).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .chatProjectDisclosure(
                    title: urgency.map { "\(title), \($0)" } ?? title, expanded: expanded, toggle: toggle)
                if project.name.hasPrefix("/") {
                    DockIconButton(
                        icon: .notePencil, label: "New project chat on \(gateway.settings.name)", hasBackground: false,
                        size: 24, style: style
                    ) {
                        onNew(gateway, project)
                    }
                    .disabled(!gateway.canStartChat || gateway.projectsIssue != nil)
                }
            }
            .modifier(
                ChatProjectReorder(
                    order: order, sort: sort, gateway: gateway.id, id: project.id,
                    title: title, visible: visible, trailingActions: project.name.hasPrefix("/") ? 30 : 0,
                    toggle: toggle))
            DockRetainedDisclosureContent(isExpanded: expanded) {
                Group {
                    let botChats = gateway.sidebarBotChats
                    let sessions =
                        prompts.isEmpty
                        ? gateway.sessions(in: project).filter { botChats.includes($0) }
                        : SessionAttentionPolicy.revealing(lead?.index, in: candidates)
                    let visible = projectLimits[project.id] ?? SidebarPage.size
                    ForEach(sessions.prefix(visible), id: \.scopedID) { sessionRow($0) }
                    if sessions.count > SidebarPage.size {
                        let more = SidebarPage.additional(visible: visible, total: sessions.count)
                        Button(more == 0 ? "Show fewer" : "Show \(more) more") {
                            projectLimits[project.id] = SidebarPage.next(visible: visible, total: sessions.count)
                        }.buttonStyle(.dockPaginationLink)
                    }
                    switch gateway.projectSessions[project.id] {
                    case .stale(_, let message), .failed(let message), .unavailable(let message):
                        HStack(spacing: DockSpacing.control) {
                            statusText(message)
                            Button("Retry") { Task { await gateway.loadSessions(in: project) } }
                                .buttonStyle(.dockSecondary)
                                .disabled(!gateway.canStartChat)
                        }
                        .dockButtonSize(.compact)
                    case .empty: statusText("No conversations")
                    case .loading, nil:
                        if sessions.isEmpty { statusText("Loading conversations…", loading: true) }
                    default: EmptyView()
                    }
                }
                .task(id: gateway.canStartChat ? project.summary.sessionIDs : nil) {
                    await gateway.loadSessions(in: project)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .dockPadding(.leading, 16)
            }
        }
    }

    private func sessionRow(_ session: HermesSession, statusOverride: SidebarSessionStatus? = nil) -> some View {
        let model = gateway.model
        let isActive = model.navigationSessionID == session.id && model.sessionProfileID == session.profileID
        let selected = selection == gateway.reference(for: session)
        let prompt = gateway.sidebarPrompts[
            ProfileScopedID(profileID: session.profileID ?? "default", resourceID: session.id)]
        let status =
            gateway.reachability == .connected
            ? prompt ?? statusOverride
                ?? SidebarSessionStatusResolver.resolve(
                    session: session, summary: nil, activeSessionID: isActive ? session.id : nil,
                    activeStatus: isActive ? gateway.activeStatus : nil, attention: nil,
                    seenAt: model.sidebarSessionSeenStore.seenAt(profileID: session.profileID, sessionID: session.id),
                    isProfileBaselined: false
                ) : .none
        let profile = session.profileID ?? profileScope.profileID
        let owner =
            profile.flatMap { bots.botsByID[$0] }
            ?? ((profile ?? "default").lowercased() == "default" ? bots.bots.first(where: \.isDefault) : nil)
        return SessionNavSidebarSessionRow(
            session: session, selectedSessionID: selected ? session.id : nil, sessionStatus: status,
            style: style, repositoryName: gateway.projectName(for: session), isPinned: session.isPinned,
            isActive: isActive, isDeleting: false, isUpdatingVisibility: false,
            isRenaming: gateway.renamingSessionID == session.id,
            onSelect: {
                gateway.markRead([$0])
                onOpen(gateway, $0)
            }, onTogglePin: gateway.togglePin,
            onRename: gateway.rename, isPinning: gateway.pinningSessionID == session.id,
            ownerBot: owner, ownerAvatar: owner.flatMap { bots.avatarImages[$0.id] },
            isShownInPane: gateway.detachedSessionIDs.contains(
                SessionPaneDrag(session: session, gatewayID: gateway.id).destination.paneID ?? ""),
            gatewayName: gateway.settings.name,
            isLocalGateway: gateway.settings.mode == .local, gatewayID: gateway.id,
            onOpenSplit: { drag in
                gateway.panes.open(drag)
                onOpen(gateway, session)
            }
        )
        .equatable()
    }

    private func statusText(_ text: String, loading: Bool = false) -> some View {
        ChatSidebarNotice(text: text, loading: loading)
            .foregroundStyle(Color.dockSecondaryText)
            .dockPadding(.horizontal, 12).dockPadding(.vertical, 6)
    }
}

struct GatewayChatUnavailable: View {
    let workspace: SecondaryGatewayWorkspace

    var body: some View {
        let state = workspace.reachability
        let pending = state == .connecting || state == .reconnecting
        DockEmptyState(
            title: pending ? workspace.connectionStatusTitle : "Gateway unavailable",
            detail: pending ? workspace.settings.name : "Herm can’t load chats from \(workspace.settings.name).",
            icon: .plugs
        ) {
            Button("Reconnect", action: workspace.reconnect)
                .buttonStyle(.dockPrimary)
                .disabled(pending || workspace.isRefreshing)
                .opacity(pending ? 0 : 1)
                .accessibilityHidden(pending)
                .accessibilityLabel("Reconnect \(workspace.settings.name)")
                .help(workspace.issue ?? "Retry the gateway connection")
                .overlay(alignment: .leading) {
                    if pending {
                        DockLoadingIndicator().controlSize(.small)
                            .accessibilityHidden(true)
                    }
                }
        }
        .dockButtonSize(.compact)
        .frame(maxWidth: 300, alignment: .leading)
        .dockPadding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct GatewaySidebarConnectionStatus: View {
    let workspace: SecondaryGatewayWorkspace
    var showsName = false

    var body: some View {
        let state = workspace.reachability
        if state != .connected {
            HStack(spacing: DockSpacing.control) {
                let pending = state == .connecting || state == .reconnecting
                let status = workspace.connectionStatusTitle
                HStack(spacing: DockSpacing.tight) {
                    Group {
                        if pending {
                            DockLoadingIndicator().controlSize(.mini)
                        } else {
                            DockIcon(.warningCircle, size: 13, color: .dockWarning)
                        }
                    }
                    .frame(width: 14)
                    .accessibilityHidden(true)
                    Text(showsName ? "\(status) · \(workspace.settings.name)" : status)
                        .dockFont(.body)
                        .foregroundStyle(Color.dockSecondaryText)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(workspace.issue ?? workspace.settings.name)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(workspace.settings.name), \(status)")
                .accessibilityHint(workspace.issue ?? "")

                if state == .unavailable {
                    GatewayReconnectButton(
                        name: workspace.settings.name, pending: workspace.isRefreshing, action: workspace.reconnect
                    )
                    .opacity(workspace.isRefreshing ? 0 : 1)
                    .accessibilityHidden(workspace.isRefreshing)
                } else {
                    Color.clear.frame(width: DockLayout.iconControlSize, height: DockLayout.iconControlSize)
                        .accessibilityHidden(true)
                }
            }
            .dockPadding(.top, DockSpacing.control)
        }
    }
}

struct GatewayChatMenu: View {
    let gateway: SecondaryGatewayWorkspace
    let onNew: (SecondaryGatewayWorkspace) -> Void
    let onOpen: (SecondaryGatewayWorkspace, HermesSession) -> Void

    var body: some View {
        DockMenu(gateway.settings.name, icon: .globe) {
            Button("New chat", icon: .plus) { onNew(gateway) }.disabled(!gateway.canStartChat)
            if gateway.reachability == .connected {
                ForEach(gateway.sessions.prefix(10), id: \.scopedID) { session in
                    Button(session.displayTitle, icon: .chatCircle) { onOpen(gateway, session) }
                }
            } else {
                Text(gateway.connectionStatusTitle)
                if let issue = gateway.issue {
                    Button("Retry connection", icon: .arrowClockwise, action: gateway.reconnect)
                        .disabled(gateway.isRefreshing)
                        .help(issue)
                }
            }
        }
    }
}
