import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
func openSidebarConversation(
    focusDetached: () -> Bool,
    leave: (@escaping () -> Void) -> Void,
    focusSplit: @escaping () -> Bool,
    switchProfile: @escaping () -> HermesSession?,
    openTarget: @escaping (Bool) -> Void
) {
    guard !focusDetached() else { return }
    leave {
        let focused = focusSplit()
        if !focused { _ = switchProfile() }
        openTarget(focused)
    }
}

@MainActor
func switchProfileOnly(_ switchScope: () -> HermesSession?, open: (HermesSession) -> Void) {
    if let returningSession = switchScope() { open(returningSession) }
}

/// Native panel placement is owned by AppKit, while this state lets the
/// SwiftUI surface match its silhouette without resetting conversation state.
final class DockPanelPresentation: ObservableObject {
    struct DeepLinkRequest: Equatable {
        let result: HermDeepLink.ParseResult
        let visit: UUID
    }

    struct GatewayPageRequest: Equatable {
        let gatewayID: String
        let tab: ControlTab
        private let token = UUID()
    }

    @Published var gatewayPageRequest: GatewayPageRequest?
    @Published var quotaRequest = 0
    @Published var kanbanRequest = 0
    @Published var needsYouVisit: UUID?
    @Published var deepLinkRequest: DeepLinkRequest?
    @Published var deepLinkAttentionVisit: UUID?
    @Published var settingsRequest = 0
    @Published var isEdgeAttached = false
    /// Drives the notch-style grow/shrink of the edge-attached panel: false is the collapsed notch shape.
    @Published var isRevealed = true
    var collapsedSize = CGSize(width: 66, height: 96)
    /// Vertical offset (SwiftUI, down is positive) from the panel's center to the notch's,
    /// nonzero when the panel is clamped to the screen but the notch sits nearer an edge.
    var collapsedOffsetY: CGFloat = 0
    @Published var edgeSide: EdgeDockSide = .right
    /// Clearance inside the edge silhouette; the top drop-down clears the menu bar and its shoulders.
    @Published var edgeInsets = EdgeDockLayout.insets(for: .right)
    @Published var compactHeight: CGFloat = 720
    @Published var compactWidth: CGFloat = .greatestFiniteMagnitude
    @Published var availableWidth: CGFloat = .greatestFiniteMagnitude
    /// Owned by the panel controller; the view mirrors it so the layout always
    /// matches the window, including when the panel reopens in fullscreen.
    @Published var isFullscreen = false
    /// The notch's state, which the top drop-down shows in its menu-bar band
    /// and the workspace status bar counts in both the panel and the window.
    var islandStatus: EdgeNotchState?
    var openIslandTask: (EdgeNotchTask) -> Void = { _ in }
}

enum SessionNavigationSelection: Equatable {
    case session(String)
    case task(UUID)
    case global(ControlTab)
    case artifacts
    /// A Desktop plugin page, by plugin id.
    case plugin(String)
    case bots
    case pullRequests
    case issues
}

@MainActor
final class SessionNavigationSelectionState: ObservableObject {
    private(set) var revision: UInt64 = 0
    @Published private(set) var selection: SessionNavigationSelection? {
        didSet { revision &+= 1 }
    }

    func clear() { selection = nil }
    func selectSession(_ id: String) {
        if selection == .session(id) {
            // An explicit click can supersede a pending deep link even when the row is unchanged.
            revision &+= 1
            return
        }
        selection = .session(id)
    }
    func selectTask(_ id: UUID) { selection = .task(id) }
    func selectGlobal(_ tab: ControlTab) { selection = .global(tab) }
    func selectArtifacts() { selection = .artifacts }
    func selectPlugin(_ id: String) { selection = .plugin(id) }
    func selectBots() { selection = .bots }
    func selectPullRequests() { selection = .pullRequests }
    func selectIssues() { selection = .issues }

    func isTaskSelected(_ id: UUID, sessionID: String? = nil) -> Bool {
        if case .task(id) = selection { return true }
        return false
    }

    func isSessionSelected(_ id: String) -> Bool {
        if case .session(id) = selection { return true }
        return false
    }

    func isGlobalSelected(_ tab: ControlTab) -> Bool {
        if case .global(tab) = selection { return true }
        return false
    }
}

/// Kept for the navigation lifetime, but observed only by the Chats list.
@MainActor
final class SessionSidebarDisclosureState: ObservableObject {
    /// Automations start collapsed: scheduled runs rarely need attention at launch.
    @Published private(set) var expandedSections: Set<SessionRailSection> = [.recents]
    /// All-view section heights the user dragged to; absent sections split automatically.
    @Published private(set) var sectionHeights: [SessionRailSection: CGFloat] = {
        let stored = UserDefaults.standard.dictionary(forKey: heightsKey) as? [String: Double] ?? [:]
        return Dictionary(
            uniqueKeysWithValues: stored.compactMap { key, value in
                SessionRailSection(rawValue: key).map { ($0, CGFloat(value)) }
            })
    }()
    private static let heightsKey = "sessionSidebarSectionHeights"

    func heightBinding(for section: SessionRailSection) -> Binding<CGFloat?> {
        Binding(
            get: { self.sectionHeights[section] },
            set: { height in
                self.sectionHeights[section] = height
                UserDefaults.standard.set(
                    Dictionary(uniqueKeysWithValues: self.sectionHeights.map { ($0.rawValue, Double($1)) }),
                    forKey: Self.heightsKey)
            })
    }

    func binding(for section: SessionRailSection, rendered isExpanded: Bool) -> Binding<Bool> {
        Binding(
            get: { isExpanded },
            set: { expanded in
                if expanded {
                    self.expandedSections.insert(section)
                } else {
                    self.expandedSections.remove(section)
                }
            })
    }
}

/// Profile names are only unique within their owning gateway.
struct SidebarPickerAgent: Equatable {
    let gatewayID: String
    let profileID: String

    func profile(on gateway: String, sidebarVisible: Bool) -> String? {
        sidebarVisible && gatewayID == gateway ? profileID : nil
    }
}

extension EnvironmentValues {
    @Entry var sidebarPickerProfileID: String? = nil
}

/// Presentation state owned by the left navigation rail, rather than a
/// particular split-view host. Global destinations replace their trailing
/// content host, so keeping this state here lets the rail retain its expanded
/// sections and local selection while the user moves between pages.
@MainActor
final class SessionNavigationState: ObservableObject {
    @Published var pickerAgent: SidebarPickerAgent?
    @Published var integrationGatewayID: String?
    private(set) var integrationsWorkspace: IntegrationsWorkspaceState?
    /// A browsing preference only. Selecting a gateway here never selects a conversation.
    @Published var sidebarGatewayID: String? {
        didSet {
            if sidebarBotGatewayID != nil { sidebarBotGatewayID = nil }
        }
    }
    @Published private(set) var sidebarBotGatewayID: String?

    var sidebarConversationGatewayID: String? { sidebarGatewayID ?? sidebarBotGatewayID }

    func selectSidebarBotGateway(_ gatewayID: String) {
        guard sidebarGatewayID == nil else { return }
        sidebarBotGatewayID = gatewayID
    }
    /// Remote profile IDs are only meaningful within their owning gateway.
    @Published var sidebarGatewayProfiles: [String: String] = [:]

    func selectGatewayScope(_ gatewayID: String?, primaryGatewayID: String) {
        sidebarGatewayID = gatewayID
        if let gatewayID, gatewayID != primaryGatewayID {
            sidebarGatewayProfiles[gatewayID] = nil
        } else {
            showsAllProfiles = true
        }
    }

    func sidebarProfile(on gatewayID: String) -> String? {
        guard sidebarConversationGatewayID == gatewayID else { return nil }
        return sidebarGatewayProfiles[gatewayID]
    }

    func integrations(client: HermesRPCClientProtocol, store: WorkspaceStore) -> IntegrationsWorkspaceState {
        if let integrationsWorkspace { return integrationsWorkspace }
        let state = IntegrationsWorkspaceState(client: client, store: store)
        integrationsWorkspace = state
        return state
    }

    func requestLeavingIntegrations(
        resolveGateway: (String) -> IntegrationsWorkspaceState?, _ action: @escaping () -> Void
    ) {
        if let state = integrationGatewayID.flatMap(resolveGateway) ?? integrationsWorkspace {
            state.requestNavigation(action)
        } else {
            action()
        }
    }

    let selection = SessionNavigationSelectionState()
    let sidebarDisclosure = SessionSidebarDisclosureState()
    @Published var recentSessionLimits: [SessionRecentsType: Int] = [:]
    /// The rail lists every profile's chats instead of the selected one's; a local preference.
    @Published var showsAllProfiles = UserDefaults.standard.bool(forKey: AllProfilesSessions.storageKey) {
        didSet { UserDefaults.standard.set(showsAllProfiles, forKey: AllProfilesSessions.storageKey) }
    }
    @Published var selectedTaskID: UUID?
    @Published var selectedSessionID: String?
    /// User-chosen order of the rail's sections; a local preference.
    @Published private(set) var sectionOrder: [SessionRailSection] = SessionRailSection.stored()
    @Published private(set) var selectedGitHubSection: GitHubWorkspaceSection = .pullRequests
    var hasRequestedSessionIndex = false

    var selectedProjectSessionID: String? {
        guard case .session = selection.selection else { return nil }
        return selectedSessionID
    }

    func moveSection(_ section: SessionRailSection, relativeTo target: SessionRailSection, after: Bool) {
        let order = section.moved(in: sectionOrder, relativeTo: target, after: after)
        guard order != sectionOrder else { return }
        sectionOrder = order
        UserDefaults.standard.set(order.map(\.rawValue), forKey: SessionRailSection.storageKey)
    }

    func selectSession(_ id: String) {
        selection.selectSession(id)
        if selectedTaskID != nil { selectedTaskID = nil }
        if selectedSessionID != id { selectedSessionID = id }
    }

    /// Route every callback that opens an existing or newly resolved session
    /// through the same owner so the prior task/global destination cannot
    /// remain selected alongside the conversation.
    func openSession(_ id: String) {
        selectSession(id)
    }

    func openBotChat(sessionID: String) {
        openSession(sessionID)
    }

    func openProjectSession(sessionID: String) {
        openSession(sessionID)
    }

    func openPullRequestChat(sessionID: String?) {
        if let sessionID {
            openSession(sessionID)
        } else {
            clearSelection()
        }
    }

    func synchronizeActiveSession(_ sessionID: String?) {
        guard let sessionID, !sessionID.isEmpty else { return }
        guard selection.selection != .session(sessionID) || selectedSessionID != sessionID || selectedTaskID != nil
        else { return }
        openSession(sessionID)
    }

    func openIssueChat(sessionID: String?) {
        openPullRequestChat(sessionID: sessionID)
    }

    func beginProjectChat(sessionID: String? = nil) {
        if let sessionID {
            openSession(sessionID)
        } else {
            beginNewConversation()
        }
    }

    func beginNewConversation() {
        clearSelection()
    }

    func clearSelection() {
        selection.clear()
        selectedTaskID = nil
        selectedSessionID = nil
    }

    func selectTask(_ id: UUID) {
        selection.selectTask(id)
        selectedSessionID = nil
        selectedTaskID = id
    }

    func selectGlobal(_ tab: ControlTab) {
        selection.selectGlobal(tab)
        selectedTaskID = nil
        selectedSessionID = nil
    }

    func selectArtifacts() {
        selection.selectArtifacts()
        selectedTaskID = nil
        selectedSessionID = nil
    }

    func selectPlugin(_ id: String) {
        selection.selectPlugin(id)
        selectedTaskID = nil
        selectedSessionID = nil
    }

    func selectBots() {
        selection.selectBots()
        selectedTaskID = nil
        selectedSessionID = nil
    }

    func selectPullRequests() {
        selectedGitHubSection = .pullRequests
        selection.selectPullRequests()
        selectedTaskID = nil
        selectedSessionID = nil
    }

    func selectGitHubRepositories() {
        selectPullRequests()
        selectedGitHubSection = .repositories
    }

    func selectIssues() {
        selectedGitHubSection = .issues
        selection.selectIssues()
        selectedTaskID = nil
        selectedSessionID = nil
    }
}

/// A rail section whose header can be dragged to swap places with another.
enum SessionRailSection: String, CaseIterable, Codable, Transferable {
    case pinned, recents, agents, projects, automations, unread, needsYou, running, archived

    var isOverviewSection: Bool {
        switch self {
        case .pinned, .recents, .agents, .projects, .automations: true
        case .unread, .needsYou, .running, .archived: false
        }
    }

    func moved(in order: [Self], relativeTo target: Self, after: Bool) -> [Self] {
        guard self != target, isOverviewSection == target.isOverviewSection,
            let source = order.firstIndex(of: self)
        else { return order }
        var result = order
        result.remove(at: source)
        guard let index = result.firstIndex(of: target) else { return order }
        result.insert(self, at: index + (after ? 1 : 0))
        return result
    }

    static let storageKey = "herm.sessions.sectionOrder"
    static let pasteboardType = NSPasteboard.PasteboardType("io.github.chryzxc.Herm.session-rail-section")

    static func stored(_ defaults: UserDefaults = .standard) -> [SessionRailSection] {
        let saved = (defaults.stringArray(forKey: storageKey) ?? []).compactMap(SessionRailSection.init)
        return saved + allCases.filter { !saved.contains($0) }
    }

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: pasteboardType.rawValue, conformingTo: .data))
    }
}

/// Makes a section header draggable and a drop target that reorders the rail.
struct SessionRailSectionReorder: ViewModifier {
    let section: SessionRailSection
    @ObservedObject var state: SessionNavigationState
    let order: [SessionRailSection]
    @State private var rows = SidebarDropRows<SessionRailSection>()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let type = SessionRailSection.pasteboardType.rawValue
        content
            .contentShape(Rectangle())
            .draggable(section) { SidebarReorderDragPreview(title: section.title, icon: section.icon) }
            .modifier(
                SidebarMoveCommands(id: section, order: order) { target, after in
                    state.moveSection(section, relativeTo: target, after: after)
                }
            )
            .sidebarDropRow(section, in: rows)
            .sidebarDropList(
                rows, of: [type], enabled: true,
                delegate: SidebarListDropDelegate<SessionRailSection>(
                    isTargeted: Binding(get: { false }, set: { if !$0 { rows.mark(nil) } }),
                    onItem: { dragged, point in
                        guard let hit = rows.hit(point.y) else { return }
                        state.moveSection(dragged, relativeTo: section, after: hit.fraction >= 0.5)
                    },
                    itemType: type,
                    onItemHover: { rows.mark(section, after: (rows.hit($0.y)?.fraction ?? 0) >= 0.5) },
                    animation: DockMotion.isEnabled(reduceMotion: reduceMotion) ? BotFolderMotion.spring : nil))
    }
}

extension View {
    func sessionRailReorder(
        _ section: SessionRailSection, state: SessionNavigationState, order: [SessionRailSection]
    ) -> some View {
        modifier(SessionRailSectionReorder(section: section, state: state, order: order))
    }

    /// Keep the measured drop region fixed, even when several sections share the viewport.
    func sidebarInsertionMarker(active: Bool, after: Bool = false) -> some View {
        dockDropSlot(active: active, after: after)
    }
}
