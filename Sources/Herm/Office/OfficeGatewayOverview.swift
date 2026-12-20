import Combine
import SwiftUI

/// Only scene identities are scoped. The original bot still owns its face and profile.
struct OfficeGatewayGroup: Identifiable, Equatable {
    let id: String
    let name: String
    let icon: Ph
    let notice: String?
    var agents: [OfficePreviewAgentPresentation] = []
    var bots: [String: BotSummary] = [:]
    var images: [String: Data] = [:]
    var refreshing = false

    func filtered(query: String, activeOnly: Bool) -> Self? {
        var result = self
        result.agents = agents.filter { agent in
            let status = OfficeAgentStatus(agent: agent, isDataCurrent: true)
            return (!activeOnly || (status != .idle && status != .stale)) && agent.matchesOfficeQuery(query)
        }
        let showEmpty =
            (!activeOnly || notice != nil) && (query.isEmpty || name.localizedCaseInsensitiveContains(query))
        return showEmpty || !result.agents.isEmpty ? result : nil
    }

    init(
        id: String, name: String, notice: String?, icon: Ph = .globe, roster: [BotSummary] = [],
        presentations: [OfficePreviewAgentPresentation] = [], avatars: [String: Data] = [:]
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.notice = notice
        let profiles = Dictionary(roster.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for original in presentations {
            let key = "gateway:\(id.utf8.count):\(id)\(original.id)"
            var agent = OfficePreviewAgentPresentation(
                id: key, name: original.name, tasks: original.tasks,
                liveWork: original.liveWork, reportedWork: original.reportedWork, gatewayID: id, gatewayName: name,
                kanbanCurrent: original.kanbanCurrent, avatarID: original.id)
            if notice != nil {
                agent = OfficePreviewAgentPresentation(
                    id: key, name: original.name, tasks: [], gatewayID: id, gatewayName: name,
                    kanbanCurrent: false, avatarID: original.id)
            }
            agent.gatewayIcon = icon
            agents.append(agent)
            bots[key] = profiles[original.id]
            images[key] = avatars[original.id]
        }
        agents.sort {
            OfficeAgentStatus(agent: $0, isDataCurrent: true).rawValue
                < OfficeAgentStatus(agent: $1, isDataCurrent: true).rawValue
        }
    }
}

struct OfficeGatewayOverview: View {
    let sources: [BotRosterSource]
    let reports: [GatewayReportSource]
    let picker: GatewayPagePicker
    @State private var snapshots: [ObjectIdentifier: OfficeGatewayGroup] = [:]
    @State private var refreshToken = 0

    var body: some View {
        let groups = sources.map { source in
            snapshots[ObjectIdentifier(source.runtime)]
                ?? OfficeGatewayGroup(
                    id: source.id, name: source.option.name, notice: "Loading roster…", icon: source.option.icon)
        }
        let count = groups.reduce(0) { $0 + $1.agents.count }
        return OfficePreviewView(
            avatarImages: groups.reduce(into: [:]) { $0.merge($1.images) { first, _ in first } },
            subtitle: "\(count) bots across \(groups.count) gateways",
            onRefresh: { refreshToken += 1 }, isRefreshing: groups.contains(where: \.refreshing),
            gatewayPicker: picker, gatewayGroups: groups
        )
        .background {
            ForEach(sources) { source in
                if let report = reports.first(where: { $0.id == source.id }) {
                    OfficeGatewayObserver(
                        source: source, bots: source.bots, control: report.control,
                        refreshToken: refreshToken
                    ) { group in
                        let key = ObjectIdentifier(source.runtime)
                        if snapshots[key] != group { snapshots[key] = group }
                    }
                    .id(ObjectIdentifier(source.runtime))
                }
            }
        }
    }
}

private struct OfficeGatewayObserver: View {
    let source: BotRosterSource
    @ObservedObject var bots: BotModeModel
    let control: ControlCenterModel
    let refreshToken: Int
    let publish: (OfficeGatewayGroup) -> Void
    @Environment(\.dockHostVisible) private var visible

    @State private var offline: Bool?

    var body: some View {
        let model = source.runtime
        let disconnected = offline ?? (model.status == .offline)
        return Color.clear
            .onReceive(model.$status.removeDuplicates().dropFirst().receive(on: DispatchQueue.main)) {
                offline = $0 == .offline
                publish(snapshot)
            }
            .onReceive(changes) { publish(snapshot) }
            .onChange(of: snapshot, initial: true) { _, value in publish(value) }
            .task(id: visible && !disconnected ? refreshToken : nil) {
                guard visible, !disconnected else { return }
                var first = true
                while !Task.isCancelled {
                    control.refreshGlobalKanban(trigger: first ? .user : .background)
                    control.refreshLatestActivityProjection()
                    await control.refreshEventSessions()
                    await bots.refreshNow(force: first, minimumInterval: 12)
                    first = false
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                }
            }
    }

    // Read the complete projection after @Published has assigned the new values.
    private var changes: AnyPublisher<Void, Never> {
        Publishers.MergeMany([
            source.runtime.liveBotWorkUpdates,
            DockModel.change(source.runtime.$sessionID),
            DockModel.change(source.runtime.$sessionStorageID),
            DockModel.change(source.runtime.$sessionProfileID),
            DockModel.change(source.runtime.$activeBotProfileID),
            DockModel.change(source.runtime.$profileScopeID),
            DockModel.change(source.runtime.$botActivityRevision),
            DockModel.change(control.$activeSessions),
            DockModel.change(control.$latestActivities),
            DockModel.change(control.$globalKanbanTasks),
            DockModel.change(control.$globalKanbanIsCurrent),
            DockModel.change(control.$pendingActionIDs),
            control.$projectionStates.map { $0["sessions"] }.removeDuplicates().dropFirst().map { _ in () }
                .eraseToAnyPublisher(),
        ])
        .receive(on: DispatchQueue.main)
        .eraseToAnyPublisher()
    }

    private var snapshot: OfficeGatewayGroup {
        let model = source.runtime
        let notice =
            model.status == .offline ? "Offline" : bots.inventory.availability != .ready ? "Roster unavailable" : nil
        let activity = OfficeSessionActivity(control.latestActivities, sessions: control.activeSessions)
        let work = OfficeSessionActivity.liveWork(model: model, control: control, botMode: bots, activity: activity)
        let aliases = Dictionary(
            control.activeSessions.compactMap { row in row.storedSessionID.map { (row.id, $0) } },
            uniquingKeysWith: { first, _ in first })
        let sessions =
            bots.bots.contains(where: \.isDefault)
            ? OfficeSessionActivity.mainSessions(
                model: model, control: control, botMode: bots, liveWork: work, activity: activity,
                canonicalID: { aliases[$0] ?? model.rowSessionID($0) }) : []
        let agents = OfficePreviewSimulation.presentations(
            bots: bots.bots, tasks: control.globalKanbanIsCurrent ? control.globalKanbanTasks : [],
            sessions: sessions, liveWork: work,
            botActivity: bots.activity, kanbanCurrent: control.globalKanbanIsCurrent)
        var group = OfficeGatewayGroup(
            id: source.id, name: source.option.name, notice: notice, icon: source.option.icon,
            roster: bots.bots, presentations: agents, avatars: bots.avatarImages)
        group.refreshing = control.isKanbanRefreshPending
        return group
    }
}
