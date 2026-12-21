import SwiftUI

/// Capture the existing gateway index without loading another copy of its history.
struct SessionDashboardRemoteInput: Sendable {
    let sessions: SecondaryGatewayWorkspace.RailSessions
    let projects: [GatewayProject]
    let prompts: [ProfileScopedID: SidebarSessionStatus]
    let active: ProfileScopedID?
    let status: HermesStatus

    @MainActor init(_ gateway: SecondaryGatewayWorkspace) {
        sessions = gateway.railSessionInput
        projects = gateway.projects
        prompts = gateway.sidebarPrompts
        let model = gateway.model
        active = model.navigationSessionID.map { ProfileScopedID(profileID: model.sessionProfileID, resourceID: $0) }
        status = model.isSending && model.status == .idle ? .working : model.status
    }

    func rows() -> [SessionDashboardRow] {
        var membership: [ProfileScopedID: String] = [:]
        for project in projects.reversed() {
            let name = SessionNavSidebarSnapshot.projectDisplayName(project.name)
            for id in project.summary.sessionIDs {
                membership[ProfileScopedID(profileID: project.profileID, resourceID: id)] = name
            }
        }
        var seen = Set<ProfileScopedID>()
        var rows: [SessionDashboardRow] = []
        for session in sessions.rows() {
            if Task.isCancelled { return [] }
            guard session.appearsInSessionList, !session.isHidden, seen.insert(session.scopedID).inserted else {
                continue
            }
            let key = ProfileScopedID(profileID: session.profileID ?? "default", resourceID: session.id)
            let resolved =
                prompts[key]
                ?? SidebarSessionStatusResolver.resolve(
                    session: session, summary: nil, activeSessionID: active == session.scopedID ? session.id : nil,
                    activeStatus: status, attention: nil, seenAt: nil, isProfileBaselined: false)
            if resolved != .none {
                rows.append(SessionDashboardRow(session: session, status: resolved, project: membership[key]))
            }
        }
        return rows.sorted { $0.sortDate == $1.sortDate ? $0.id < $1.id : $0.sortDate > $1.sortDate }
    }
}

struct SessionDashboardGateway: View {
    let gateway: SecondaryGatewayWorkspace
    @ObservedObject var bots: BotModeModel
    let picker: GatewayPagePicker?
    let attentionVisit: UUID?
    let onShowList: () -> Void
    let destinations: SessionNewChatDestinations
    let onNew: (String) -> Void
    let onSelect: (HermesSession) -> Void
    private let selection = SessionDashboardSelection()

    var body: some View {
        let model = gateway.model
        let current = gateway.canStartChat
        DockExpandedPage(
            title: "Chats", subtitle: current ? "All agents and projects" : gateway.connectionStatusTitle,
            onShowList: onShowList, showsClose: false, close: {},
            trailing: {
                SessionDashboardToolbar(
                    picker: picker, isLoading: false, isRefreshing: gateway.isRefreshing,
                    onRefresh: gateway.refresh
                ) { destinations.menu(onPrimary: onNew) }
            },
            content: {
                SessionDashboardList(
                    source: .remote(gateway), selection: selection, isCurrent: current, onSelect: onSelect,
                    client: model.controlRPCClient, model: model, tileBots: SessionDashboardBot.labels(bots),
                    attentionVisit: attentionVisit
                )
                .id(attentionVisit)
                .environment(
                    \.sessionUnreadReplies,
                    SessionUnreadReplyContext(replies: model.sessionUnreadReplies, profileID: nil))
            })
    }
}
