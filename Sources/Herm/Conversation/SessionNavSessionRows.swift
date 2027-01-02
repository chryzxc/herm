import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension DockThemePalette {
    func sessionTitleColor(selected: Bool, unread: Bool, status: SidebarSessionStatus = .none) -> Color {
        if selected || unread || status == .unreadComplete || status.requiresInput || status == .failed {
            return primaryText
        }
        return secondaryText
    }
}

struct SessionNavConversationSessionRow: View, Equatable {
    @Environment(\.hidesChatPreviews) private var hidesChatPreviews
    let session: HermesSession
    let isSelected: Bool
    let isProjectLinked: Bool
    let projectName: String?
    let attentionDot: SessionAttentionDot?
    let isPinned: Bool
    var style = DockThemePalette(theme: .glass)
    let onSelect: () -> Void
    let onTogglePin: () -> Void

    nonisolated static func controls(
        togglePin: @escaping () -> Void,
        onSelect: @escaping () -> Void
    ) -> PinnedSessionRowControls {
        PinnedSessionRowControls(select: onSelect, togglePin: togglePin)
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session == rhs.session
            && lhs.isSelected == rhs.isSelected
            && lhs.isProjectLinked == rhs.isProjectLinked
            && lhs.projectName == rhs.projectName
            && lhs.attentionDot == rhs.attentionDot
            && lhs.isPinned == rhs.isPinned
            && lhs.style.theme == rhs.style.theme
    }

    var body: some View {
        let shape = DockThemeShape(theme: style.theme)
        HStack(spacing: 0) {
            Button(action: onSelect) {
                sessionDetails
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.dockHover)

            Button(action: onTogglePin) {
                DockIcon(
                    .pushPin, size: 13, weight: isPinned ? .fill : .regular,
                    color: isPinned ? style.primaryText : style.metadataText
                )
                .frame(width: 44, height: 44)
                .accessibilityAddTraits(isPinned ? .isSelected : [])
                .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .accessibilityLabel(isPinned ? "Unpin \(session.displayTitle)" : "Pin \(session.displayTitle)")
            .help(isPinned ? "Unpin conversation" : "Pin conversation")
        }
        .background(shape.dockSelectionFill(isSelected, fallback: isSelected ? style.selectedFill : Color.clear))
    }

    private var sessionDetails: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(session.displayTitle)
                    .dockFont(.rowTitle, weight: .medium)
                    .foregroundStyle(
                        style.sessionTitleColor(
                            selected: isSelected, unread: session.hasUnreadUpdate || attentionDot != nil)
                    )
                    .lineLimit(1)
                Spacer(minLength: 4)
                SessionRowActivityIndicators(session: session, attention: attentionDot)
            }
            if let badge = ConversationRepositoryBadgePresentation.make(
                projectName: projectName,
                isProjectLinked: isProjectLinked
            ) {
                DockIconLabel(badge.label, icon: .gitBranch)
                    .dockFont(.metadata, weight: .medium)
                    .foregroundStyle(style.accent)
                    .dockPadding(.horizontal, 7)
                    .dockPadding(.vertical, 3)
                    .background(Capsule(style: .continuous).fill(style.selectedFill))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(1)
                    .help(badge.accessibilityLabel)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(badge.accessibilityLabel)
            }
            if !hidesChatPreviews, let preview = session.displayPreview {
                Text(preview)
                    .dockFont(.metadata)
                    .foregroundStyle(style.metadataText)
                    .lineLimit(1)
            }
            if let timestamp = session.lastUpdatedAt {
                SidebarSessionAge(date: timestamp)
                    .foregroundStyle(style.metadataText)
            }
        }
        .dockPadding(.leading, 12)
        .dockPadding(.vertical, 7)
    }
}

enum SidebarPage {
    static let size = 10

    static func additional(visible: Int, total: Int) -> Int {
        min(size, max(0, total - visible))
    }

    static func next(visible: Int, total: Int) -> Int? {
        let count = additional(visible: visible, total: total)
        return count == 0 ? nil : visible + count
    }
}

/// Project navigation is isolated from DockModel so high-frequency activity
/// updates do not rebuild the project hierarchy.
struct ProjectDisclosureState: Equatable {
    /// Projects the user flipped away from their default (expanded, or collapsed when empty).
    private var toggledProjectIDs: Set<String> = []
    private var sessionLimits: [String: Int] = [:]

    mutating func toggle(projectID: String) {
        if toggledProjectIDs.contains(projectID) {
            toggledProjectIDs.remove(projectID)
        } else {
            toggledProjectIDs.insert(projectID)
        }
    }

    func isCollapsed(projectID: String, isEmpty: Bool = false) -> Bool {
        isEmpty != toggledProjectIDs.contains(projectID)
    }

    mutating func advance(projectID: String, visible: Int, total: Int) {
        sessionLimits[projectID] = SidebarPage.next(visible: visible, total: total)
    }

    func visibleSessions(_ sessions: [HermesSession], projectID: String, limit: Int = 10) -> [HermesSession] {
        visibleSortedSessions(
            SidebarAgentGrouping.sortedNewestFirst(sessions, tieBreakByID: true), projectID: projectID, limit: limit)
    }

    func visibleSortedSessions(_ newestFirst: [HermesSession], projectID: String, limit: Int) -> [HermesSession] {
        Array(newestFirst.prefix(sessionLimits[projectID] ?? max(0, limit)))
    }
}

struct SessionNavProjectList: View {
    let groups: [SessionNavConversationGroup]
    let order: ChatProjectOrder
    @Binding var sort: ChatListSort
    let gatewayID: String
    let profileID: String?

    private func key(_ group: SessionNavConversationGroup) -> ProfileScopedID {
        ProfileScopedID(profileID: profileID ?? "default", resourceID: group.projectID ?? group.id)
    }

    let selectedSessionID: String?
    var shownSessionIDs: Set<String> = []
    let activeSessionID: String?
    let attentionDots: [String: SessionAttentionDot]
    let sessionStatuses: [String: SidebarSessionStatus]
    let isLoadingProjects: Bool
    let isCreatingChat: Bool
    let style: DockThemePalette
    let isPinned: (HermesSession) -> Bool
    let onTogglePin: (HermesSession) -> Void
    let onRename: (HermesSession, String) async -> Bool
    let onToggleHidden: (HermesSession, Bool) async -> Bool
    let onRequestDelete: (HermesSession) -> Void
    let deletingSessionID: String?
    let updatingSessionVisibilityID: String?
    let renamingSessionID: String?
    let creatingProjectPath: String?
    let onSelectSession: (HermesSession) -> Void
    let onArchiveProject: (String) -> Void
    let onAddSourceFolder: (String, String) -> Void
    let onNewChatInProject: (String) -> Void
    var pinningSessionID: String?
    var projectTargets: (String) -> [SidebarProjectTarget] = { _ in [] }
    var isMovingSession = false
    var onAddToProject: (HermesSession, SidebarProjectTarget) -> Void = { _, _ in }
    var loadSessions: (String) -> Void = { _ in }
    var failedProjectSessionIDs: Set<String> = []
    let sessionOwner: (HermesSession) -> BotSummary?
    let avatar: (BotSummary) -> Data?
    var gatewayName: String?
    var isLocalGateway = false
    var additionalProjects: AnyView?
    @State private var disclosureState = ProjectDisclosureState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let sessionLimit = SidebarPage.size

    var body: some View {
        Group {
            if groups.isEmpty, additionalProjects == nil {
                projectStatusRow(isLoadingProjects ? "Loading projects…" : "No projects", loading: isLoadingProjects)
            } else {
                let ordered = order.ordered(groups, sort: sort, id: key) { $0.sessions.first?.lastUpdatedAt }
                let visible = ordered.map(key)
                ForEach(ordered) { group in projectGroup(group, visible: visible) }
            }
            additionalProjects
        }
        .transition(.dockPanelReveal)
        .dockPauseHitTestingWhileScrolling()
    }

    @ViewBuilder
    private func projectGroup(_ group: SessionNavConversationGroup, visible: [ProfileScopedID]) -> some View {
        let sessionCount = max(group.declaredSessionCount, group.sessions.count)
        let isCollapsed = disclosureState.isCollapsed(
            projectID: group.id, isEmpty: sessionCount == 0 && group.sessions.isEmpty)
        let isCreatingHere = creatingProjectPath != nil && creatingProjectPath == group.projectPath
        let lead = SessionAttentionPolicy.projectLead(group.sessions) { sessionStatuses[$0.id] ?? .none }
        let reason = isCollapsed ? lead?.reason : nil
        let toggle: () -> Void = {
            withAnimation(reduceMotion ? nil : .dockEase(duration: 0.18)) {
                disclosureState.toggle(projectID: group.id)
            }
        }
        SessionNavProjectHeader(
            group: group, sessionCount: sessionCount, isCollapsed: isCollapsed, reason: reason,
            isCreatingHere: isCreatingHere, disablesNewChat: isCreatingChat || creatingProjectPath != nil,
            style: style, toggle: toggle, onNewChat: onNewChatInProject
        ) { projectPath in
            projectActions(group, projectPath: projectPath)
        }
        .modifier(
            ChatProjectReorder(
                order: order, sort: $sort, gateway: gatewayID, id: key(group),
                title: group.title, visible: visible, trailingActions: 64,
                toggle: toggle)
        )
        .task(id: isCollapsed ? nil : group.projectID) {
            if !isCollapsed, let projectID = group.projectID { loadSessions(projectID) }
        }
        .dockContextMenu {
            if let projectPath = group.projectPath, !projectPath.isEmpty {
                projectActions(group, projectPath: projectPath)
            }
        }
        if !isCollapsed {
            if group.sessions.isEmpty {
                projectStatusRow(
                    projectSessionStatus(group, sessionCount: sessionCount), leading: 0,
                    loading: sessionCount > 0 && !failedProjectSessionIDs.contains(group.projectID ?? "")
                )
                .dockPadding(.leading, 12)
            } else {
                let sessions = disclosureState.visibleSortedSessions(
                    SessionAttentionPolicy.revealing(lead?.index, in: group.sessions), projectID: group.id,
                    limit: sessionLimit)
                ForEach(sessions, id: \.[sidebarSection: group.id]) { session in
                    sessionRow(session, group: group).dockPadding(.leading, DockSpacing.tight)
                }
                if group.sessions.count > sessionLimit {
                    let more = SidebarPage.additional(visible: sessions.count, total: group.sessions.count)
                    Button {
                        withAnimation(reduceMotion ? nil : .dockEase(duration: 0.18)) {
                            disclosureState.advance(
                                projectID: group.id, visible: sessions.count, total: group.sessions.count)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(
                                more == 0
                                    ? "Show recent"
                                    : "Show \(more) more")
                            DockIcon(more == 0 ? .caretUp : .caretDown, size: 10)
                        }
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.dockPaginationLink)
                    .accessibilityLabel(
                        more == 0
                            ? "Show recent sessions for \(group.title)"
                            : "Show \(more) more sessions for \(group.title)"
                    )
                    .dockPadding(.leading, 12)
                }
            }
        }
    }

    private func projectSessionStatus(_ group: SessionNavConversationGroup, sessionCount: Int) -> String {
        if let id = group.projectID, failedProjectSessionIDs.contains(id) { return "Linked sessions are unavailable" }
        return sessionCount == 0 ? "No conversations yet" : "Loading linked sessions…"
    }

    private func projectStatusRow(_ text: String, leading: CGFloat = 34, loading: Bool = false) -> some View {
        ChatSidebarNotice(text: text, loading: loading)
            .foregroundStyle(style.metadataText)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .dockPadding(.leading, leading)
    }

    private func sessionRow(_ session: HermesSession, group: SessionNavConversationGroup) -> some View {
        let owner = sessionOwner(session)
        return SessionNavSidebarSessionRow(
            session: session,
            selectedSessionID: selectedSessionID,
            sessionStatus: sessionStatuses[session.id] ?? .none,
            style: style,
            repositoryName: group.title, repositoryPath: group.projectPath,
            isPinned: isPinned(session),
            isActive: session.id == activeSessionID,
            isDeleting: deletingSessionID == session.id,
            isUpdatingVisibility: updatingSessionVisibilityID == session.id,
            isRenaming: renamingSessionID == session.id,
            onSelect: onSelectSession,
            onTogglePin: onTogglePin,
            onRename: onRename,
            onToggleHidden: onToggleHidden,
            onRequestDelete: onRequestDelete,
            isPinning: pinningSessionID == session.id,
            projectTargets: projectTargets(session.id),
            isInProject: true,
            isMovingSession: isMovingSession,
            onAddToProject: onAddToProject,
            ownerBot: owner, ownerAvatar: owner.flatMap(avatar),
            isShownInPane: shownSessionIDs.contains(session.id),
            gatewayName: gatewayName,
            isLocalGateway: isLocalGateway
        )
        .equatable()
    }

    @ViewBuilder
    private func projectActions(_ group: SessionNavConversationGroup, projectPath: String) -> some View {
        Button("Reveal in Finder", icon: .folderOpen) {
            ExternalOpen.reveal([URL(fileURLWithPath: projectPath)])
        }
        if let projectID = group.projectID {
            Button("Add Source Folder…", icon: .folderPlus) { chooseSourceFolder(projectID: projectID) }
            Divider()
            Button("Archive Project", icon: .archive) { onArchiveProject(projectID) }
        }
    }

    private func chooseSourceFolder(projectID: String) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Add"
        guard panel.runAboveHerm() == .OK, let url = panel.url else { return }
        onAddSourceFolder(projectID, url.path)
    }
}

/// Owns its hover and focus, so pointing at one project never updates the others.
private struct SessionNavProjectHeader<Actions: View>: View {
    private enum Control { case disclosure, newChat, menu }

    @AppStorage("herm.chats.projectAccents") private var projectAccents = true
    let group: SessionNavConversationGroup
    let sessionCount: Int
    let isCollapsed: Bool
    let reason: String?
    let isCreatingHere: Bool
    let disablesNewChat: Bool
    let style: DockThemePalette
    let toggle: () -> Void
    let onNewChat: (String) -> Void
    @ViewBuilder let actions: (String) -> Actions
    @State private var isHovered = false
    @State private var isHoveringNewChat = false
    @FocusState private var focusedControl: Control?

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 7) {
                DockIcon(isCollapsed ? .caretRight : .caretDown, size: 11, color: style.metadataText)
                    .frame(width: 12)
                DockIcon(
                    .folder, size: 15,
                    color: projectAccents ? DockAccentColor.identity(for: group.title).color : style.secondaryText
                )
                .frame(width: 16)
                Text(group.title)
                    .dockFont(.rowTitle)
                    .foregroundStyle(style.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                if let reason {
                    Text(reason).dockFont(.metadata).foregroundStyle(Color.dockWarning).lineLimit(1)
                }
            }
            .dockPadding(.leading, 8)
            .dockPadding(.trailing, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .chatProjectDisclosure(
                title: reason.map { "\(group.title), \($0), \(sessionCount)" } ?? group.title,
                expanded: !isCollapsed, toggle: toggle
            )
            .focused($focusedControl, equals: .disclosure)
            .layoutPriority(1)

            // Count at rest; actions replace it while the row is hovered.
            let showsActions = isHovered || isCreatingHere || focusedControl != nil
            ZStack(alignment: .trailing) {
                if sessionCount > 0 {
                    Text(sessionCount > 99 ? "99+" : "\(sessionCount)")
                        .dockFont(.metadata).monospacedDigit()
                        .foregroundStyle(style.metadataText)
                        .dockPadding(.trailing, 14)
                        .opacity(showsActions ? 0 : 1)
                }
                if let projectPath = group.projectPath, !projectPath.isEmpty {
                    HStack(spacing: 0) {
                        Button {
                            onNewChat(projectPath)
                        } label: {
                            Group {
                                if isCreatingHere {
                                    DockLoadingIndicator().controlSize(.small)
                                } else {
                                    DockIcon(
                                        .chatTeardropText, size: 15,
                                        color: isHoveringNewChat ? style.accent : style.secondaryText
                                    )
                                    .offset(x: 4)
                                }
                            }
                            .frame(width: 32, height: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.dockHover)
                        .disabled(disablesNewChat)
                        .help("New chat in \(group.title)")
                        .accessibilityLabel("New chat in \(group.title)")
                        .focused($focusedControl, equals: .newChat)
                        .onHover { isHoveringNewChat = $0 }

                        DockMenu {
                            actions(projectPath)
                        } label: {
                            Ph.dotsThree.image(size: 15, color: NSColor(style.secondaryText))
                                .offset(x: -4)
                                .frame(width: 32, height: 44)
                                .contentShape(Rectangle())
                        }
                        .fixedSize()
                        .help("More options for \(group.title)")
                        .accessibilityLabel("More options for \(group.title)")
                        .focused($focusedControl, equals: .menu)
                    }
                    .opacity(showsActions ? 1 : 0)
                }
            }
            .frame(width: 64)
        }
        .onHover { isHovered = $0 }
    }
}

enum ProjectSessionPendingAction: Equatable {
    case rename, visibility, deletion
}

struct ProjectSessionActionPresentation: Equatable {
    let isPinned: Bool
    let isActive: Bool
    let isHidden: Bool
    let pendingAction: ProjectSessionPendingAction?

    var canDelete: Bool { !isActive && pendingAction != .deletion }
    var visibilityTitle: String { isHidden ? "Show" : "Hide" }
}

enum SidebarSessionTime {
    /// Readable age for session rows, with no formatter allocation.
    static func ago(_ date: Date, now: Date = .now) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        guard seconds < Double(Int.max) else { return "Unknown" }
        switch seconds {
        case ..<60:
            return "just now"
        case ..<3_600:
            let minutes = Int(seconds / 60)
            return "\(minutes) \(minutes == 1 ? "min" : "mins") ago"
        case ..<86_400:
            let hours = Int(seconds / 3_600)
            return "\(hours) \(hours == 1 ? "hr" : "hrs") ago"
        default:
            let days = Int(seconds / 86_400)
            return "\(days) \(days == 1 ? "day" : "days") ago"
        }
    }

    /// Compact rail timestamp: "now", "9m", "3h", "5d", then "Sep 2".
    static func short(_ date: Date, now: Date = .now) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<60: return "now"
        case ..<3_600: return "\(Int(seconds / 60))m"
        case ..<86_400: return "\(Int(seconds / 3_600))h"
        case ..<604_800: return "\(Int(seconds / 86_400))d"
        default: return date.formatted(.dateTime.month(.abbreviated).day())
        }
    }
}

/// One shared, tolerance-aware clock for mounted timestamp labels.
@MainActor
private enum SidebarSessionAgeClock {
    static let ticks = Timer.publish(every: 60, tolerance: 10, on: .main, in: .common).autoconnect()
}

struct SidebarSessionAge: View {
    let date: Date
    @State private var label: String

    init(date: Date) {
        self.date = date
        _label = State(initialValue: SidebarSessionTime.ago(date))
    }

    var body: some View {
        Text(verbatim: label)
            .dockFont(.metadata)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .accessibilityLabel("Last updated \(label)")
            .onAppear { refresh(now: .now) }
            .onChange(of: date) { _, _ in refresh(now: .now) }
            .onReceive(SidebarSessionAgeClock.ticks) { refresh(now: $0) }
    }

    private func refresh(now: Date) {
        let next = SidebarSessionTime.ago(date, now: now)
        if label != next { label = next }
    }
}

/// The rail is one flat LazyVStack, and a session can appear in Pinned,
/// Conversations and a project at once. Lazy stacks conflate rows that share
/// an id across sibling ForEach blocks and leave one blank until re-render.
extension HermesSession {
    struct SidebarRowID: Hashable {
        let section: String
        let session: ProfileScopedID
    }

    subscript(sidebarSection section: String) -> SidebarRowID { SidebarRowID(section: section, session: scopedID) }
}

struct SidebarProjectTarget: Identifiable, Equatable, Sendable {
    let title: String
    let path: String
    var id: String { path }
}

/// Session rows repeat the same small, still face. Keep their drawing cost
/// independent of history length without changing animated directory avatars.
private struct SessionOwnerBadge: View {
    let bot: BotSummary
    let imageData: Data?
    @Environment(\.dockWorkspaceScale) private var workspaceScale

    var body: some View {
        if !bot.isHidden, BotAvatarView.showsHermFace(imageData, id: bot.id) {
            BotStillFace(bot: bot, size: DockWorkspaceScale.points(14, scale: workspaceScale))
        } else {
            BotAvatarView(bot: bot, imageData: imageData, size: 14, animated: false, orbits: false)
        }
    }
}

private struct SessionGatewayIcon: View {
    let name: String
    let isLocal: Bool

    var body: some View {
        DockIcon(isLocal ? .desktop : .globe, size: 11, color: .dockSecondaryText)
            .dockIconBadge(size: 14)
            .fixedSize()
            .accessibilityLabel("Gateway: \(name)")
            .help(name)
    }
}

/// The session's model as its provider's mark, sized like the gateway badge beside it.
private struct SessionModelIcon: View {
    let name: String
    let image: NSImage

    var body: some View {
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .foregroundStyle(Color.dockPrimaryText)
            .frame(width: 10, height: 10)
            .dockIconBadge(size: 14)
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Model: \(name)")
            .help(name)
    }
}

/// A conversation that belongs to a Bot: avatar on the left and a tinted card
/// so it reads differently from the selected Bot's own conversations.
struct SessionNavBotSessionRow: View, Equatable {
    @Environment(\.hidesChatPreviews) private var hidesChatPreviews
    @Environment(\.sidebarPreview) private var sidebarPreview
    @State private var hoveringPreview = false
    @Environment(\.sidebarPickerProfileID) private var pickerProfileID
    @FocusState private var rowFocused: Bool
    let session: HermesSession
    let bot: BotSummary
    let imageData: Data?
    let isSelected: Bool
    let sessionStatus: SidebarSessionStatus
    /// Approval or clarify from the sidebar status; nil keeps the busy face.
    var mood: BotMood? = nil
    let style: DockThemePalette
    var gatewayName: String?
    var isLocalGateway = false
    let onOpen: () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session == rhs.session && lhs.bot == rhs.bot && lhs.imageData == rhs.imageData
            && lhs.mood == rhs.mood && lhs.isSelected == rhs.isSelected && lhs.sessionStatus == rhs.sessionStatus
            && lhs.style.theme == rhs.style.theme && lhs.gatewayName == rhs.gatewayName
            && lhs.isLocalGateway == rhs.isLocalGateway
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            if pickerProfileID != bot.id {
                BotAvatarView(bot: bot, imageData: imageData, size: 30, mood: mood, orbits: session.isWorking)
            }
            VStack(alignment: .leading, spacing: DockSidebarListMetrics.titleToPreview) {
                HStack(spacing: 6) {
                    Text(bot.name)
                        .dockFont(.rowTitle, weight: .medium)
                        .foregroundStyle(
                            style.sessionTitleColor(
                                selected: isSelected || rowFocused, unread: session.hasUnreadUpdate,
                                status: sessionStatus)
                        )
                        .lineLimit(1)
                    Text("BOT")
                        .dockPill(tint: style.accent, compact: true)
                        .fixedSize()
                    Spacer(minLength: 4)
                    if let date = session.lastUpdatedAt {
                        SidebarSessionAge(date: date)
                            .foregroundStyle(style.metadataText)
                    }
                }
                let preview = SessionRowDetail.text(
                    title: bot.name, preview: hidesChatPreviews ? nil : session.displayPreview,
                    status: sessionStatus, messageCount: session.messageCount)
                HStack(spacing: 6) {
                    if let gatewayName { SessionGatewayIcon(name: gatewayName, isLocal: isLocalGateway) }
                    SidebarConversationDetail(text: preview, status: sessionStatus, style: style) { EmptyView() }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    SidebarSessionStatusIndicator(session: session, status: sessionStatus).fixedSize()
                }.frame(minHeight: 18)
            }
        }
        .dockPadding(.horizontal, 6)
        .dockPadding(.vertical, 5)
        .dockSelectionBackground(
            DockThemeShape(theme: style.theme), active: isSelected, fill: style.selectedFill,
            allowsInvert: false, theme: style.theme
        )
        .background {
            if rowFocused && !isSelected { DockThemeShape(theme: style.theme).fill(style.selectedFill.opacity(0.7)) }
        }
        .contentShape(DockThemeShape(theme: style.theme))
        .dockHoverable()
        .focusable()
        .focusEffectDisabled()
        .focused($rowFocused)
        .onKeyPress(.return) {
            onOpen()
            return .handled
        }
        .onKeyPress(.space) {
            onOpen()
            return .handled
        }
        .sessionPaneDraggable(SessionPaneDrag(session: session))
        .onHover { hoveringPreview = $0 }
        .background {
            if hoveringPreview, !hidesChatPreviews, let summary = sidebarPreview?(nil, session, sessionStatus) {
                DockHoverTipAnchor(
                    text: summary.lines.joined(separator: "\n"), edge: .trailing, gap: 8, hovering: true,
                    preview: DockHoverTipPreview(
                        contentID: AnyHashable(summary),
                        content: AnyView(
                            SessionRowHoverCard(
                                session: session, ownerBot: bot, ownerAvatar: imageData,
                                gatewayName: gatewayName, isLocalGateway: isLocalGateway, status: sessionStatus,
                                summary: summary))))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(gatewayName.map { "\(bot.name) agent chat, Gateway: \($0)" } ?? "\(bot.name) agent chat")
        .accessibilityValue(sessionStatus == .none ? "" : sessionStatus.label)
        .dockTapAction(perform: onOpen)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct SessionNavSidebarSessionRow: View, Equatable {
    @AppStorage("herm.chats.projectAccents") private var projectAccents = true
    @Environment(\.hidesChatPreviews) private var hidesChatPreviews
    @Environment(\.sidebarPreview) private var sidebarPreview
    @State private var visibilityError: String?
    @Environment(\.sidebarPickerProfileID) private var pickerProfileID
    let session: HermesSession
    let selectedSessionID: String?
    let sessionStatus: SidebarSessionStatus
    let style: DockThemePalette
    let repositoryName: String?
    var repositoryPath: String? = nil
    let isPinned: Bool
    let isActive: Bool
    let isDeleting: Bool
    let isUpdatingVisibility: Bool
    let isRenaming: Bool
    let onSelect: (HermesSession) -> Void
    let onTogglePin: (HermesSession) -> Void
    let onRename: (HermesSession, String) async -> Bool
    var onToggleHidden: ((HermesSession, Bool) async -> Bool)?
    var onRequestDelete: ((HermesSession) -> Void)?
    var isPinning = false
    var projectTargets: [SidebarProjectTarget] = []
    /// The conversation already belongs to a project, so the menu moves it.
    var isInProject = false
    var isMovingSession = false
    var onAddToProject: (HermesSession, SidebarProjectTarget) -> Void = { _, _ in }
    /// The owning agent, when available in the gateway roster.
    var ownerBot: BotSummary? = nil
    var ownerAvatar: Data? = nil
    /// Shown in a split pane. Passed in rather than observed per row: one
    /// pane-store publication used to invalidate every mounted sidebar row.
    var isShownInPane = false
    var pinnedDrag: PinnedSessionDrag? = nil
    var gatewayName: String?
    var isLocalGateway = false
    var gatewayID: String?
    var onOpenSplit: ((SessionPaneDrag) -> Void)?
    @State private var isHovered = false
    @State private var isEditingTitle = false
    @State private var titleDraft = ""
    @State private var renameError: String?
    @State private var titleFieldDidFocus = false
    @FocusState private var titleFieldFocused: Bool
    @FocusState private var rowFocused: Bool

    /// Split view shows several sessions at once; each one on screen reads as selected.
    nonisolated private var isSelected: Bool {
        session.id == selectedSessionID || isShownInPane
    }

    private var pendingAction: ProjectSessionPendingAction? {
        if isDeleting { return .deletion }
        if isUpdatingVisibility { return .visibility }
        if isRenaming { return .rename }
        return nil
    }

    private var presentation: ProjectSessionActionPresentation {
        ProjectSessionActionPresentation(
            isPinned: isPinned,
            isActive: isActive,
            isHidden: session.isHidden,
            pendingAction: pendingAction
        )
    }

    private var showsActions: Bool {
        isHovered || rowFocused || pendingAction != nil || isPinning
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.session == rhs.session
            && lhs.isSelected == rhs.isSelected
            && lhs.sessionStatus == rhs.sessionStatus
            && lhs.style.theme == rhs.style.theme
            && lhs.repositoryName == rhs.repositoryName
            && lhs.repositoryPath == rhs.repositoryPath
            && lhs.isPinned == rhs.isPinned
            && lhs.isActive == rhs.isActive
            && lhs.isDeleting == rhs.isDeleting
            && lhs.isUpdatingVisibility == rhs.isUpdatingVisibility
            && lhs.isRenaming == rhs.isRenaming
            && lhs.isPinning == rhs.isPinning
            && lhs.projectTargets == rhs.projectTargets
            && lhs.isInProject == rhs.isInProject
            && lhs.isMovingSession == rhs.isMovingSession
            && lhs.ownerBot == rhs.ownerBot
            && lhs.ownerAvatar == rhs.ownerAvatar
            && lhs.pinnedDrag == rhs.pinnedDrag
            && lhs.gatewayName == rhs.gatewayName
            && lhs.isLocalGateway == rhs.isLocalGateway
            && lhs.gatewayID == rhs.gatewayID
    }

    var body: some View {
        if marker?.until == nil || sessionStatus.requiresInput || session.isHidden { visibleSessionRow }
    }
    @Environment(\.reminderScope) private var reminderScope
    @State private var choosingWake = false
    @State private var wakeDate = Date()
    private var marker: SidebarReminders.Marker? {
        guard gatewayID == nil, let scope = reminderScope else { return nil }
        return scope.store.markers[scope.key(session)]
    }
    private func openMarkedSession() {
        if marker != nil, let scope = reminderScope { scope.store.setUnread(false, for: [scope.key(session)]) }
        onSelect(session)
    }
    @ViewBuilder private var visibleSessionRow: some View {
        let _ = HermPerformanceRecorder.countBody("SessionNavSidebarSessionRow")
        let source = session.sourceBadgeTitle
        let detail = SessionRowDetail.text(
            title: session.displayTitle, preview: hidesChatPreviews ? nil : session.displayPreview,
            status: sessionStatus,
            messageCount: session.messageCount)
        SidebarConversationLines(selected: isSelected, hovered: isHovered, focused: rowFocused, style: style) {
            titleLine
        } detail: {
            HStack(spacing: 0) {
                HStack(spacing: 5) {
                    if let renameError, isEditingTitle {
                        Text(renameError).dockFont(.metadata).foregroundStyle(Color.dockWarning)
                        Button("Cancel") { cancelRename() }.buttonStyle(.dockLink)
                    } else if let visibilityError, !isEditingTitle {
                        Text(visibilityError).dockFont(.metadata).foregroundStyle(Color.dockWarning)
                        Button("Dismiss") { self.visibilityError = nil }.buttonStyle(.dockLink)
                    } else if sessionStatus == .failed, !isEditingTitle {
                        Text("Failed").dockFont(.metadata).foregroundStyle(Color.dockWarning)
                        Button("Review chat") { openMarkedSession() }.buttonStyle(.dockLink)
                    } else if !isEditingTitle {
                        let showsOwner = ownerBot.map { $0.id != pickerProfileID } ?? false
                        if showsOwner || gatewayName != nil {
                            HStack(spacing: 2) {
                                if let ownerBot, showsOwner {
                                    SessionOwnerBadge(bot: ownerBot, imageData: ownerAvatar)
                                        .dockIconBadge(size: 14)
                                        .accessibilityLabel("Agent: \(ownerBot.name)")
                                        .help(ownerBot.name)
                                }
                                if let gatewayName {
                                    SessionGatewayIcon(name: gatewayName, isLocal: isLocalGateway)
                                }
                            }
                        }
                        SidebarConversationDetail(text: detail, status: sessionStatus, style: style) {
                            if let repository { repositoryLabel(repository) }
                            if let source { SessionSourcePill(title: source) }
                            if let model = session.modelName, let mark = ProviderMark.listImage(modelName: model) {
                                SessionModelIcon(name: model, image: mark)
                            }
                        }
                    }
                    if isEditingTitle || sessionStatus == .failed || visibilityError != nil { Spacer(minLength: 0) }
                }
                SidebarStatusSlot {
                    SidebarSessionStatusIndicator(
                        session: session,
                        status: marker?.unread == true && sessionStatus == .none ? .unreadComplete : sessionStatus
                    )
                    .fixedSize()
                }
            }
        }
        // The row background already tracks hover; a second hover tracker doubled the work per row while scrolling.
        .dockTapAction { if !isEditingTitle { openMarkedSession() } }
        .sessionPaneDraggable(
            SessionPaneDrag(session: session, gatewayID: gatewayID),
            isEnabled: !isEditingTitle, pinnedDrag: pinnedDrag
        )
        .focusable(!isEditingTitle)
        .focusEffectDisabled()
        .focused($rowFocused)
        .onKeyPress(keys: [.space, .return]) { _ in
            guard !isEditingTitle else { return .ignored }
            openMarkedSession()
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityLabel(accessibilityLabel(source: source))
        .accessibilityAction { if !isEditingTitle { openMarkedSession() } }
        // Use the row's existing hover region. Scrolling past a row never
        // needs to build its preview or a second hover tracker.
        .background { if isHovered { hoverAnchor } }
        .disabled(isDeleting)
        .opacity(isDeleting ? 0.5 : 1)
        .onHover { isHovered = $0 }
        .overlay { DockRowContextMenu(hovering: isHovered) { contextActions } }
        .dockPopover(isPresented: $choosingWake, arrowEdge: .trailing) {
            if let scope = reminderScope {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Wake at").dockFont(.body, weight: .semibold)
                    DockDateEditor(date: $wakeDate, showsTime: true)
                    Button("Snooze until \(SidebarReminderSchedule.label(wakeDate))") {
                        guard wakeDate > Date() else { return }
                        choosingWake = false
                        scope.schedule(scope.key(session), until: wakeDate)
                    }.buttonStyle(.dockPrimary).disabled(wakeDate <= Date())
                }.dockPadding(12).dockMenuSurface()
            }
        }
        .onChange(of: isEditingTitle) { _, editing in
            if editing {
                titleDraft = session.displayTitle
                renameError = nil
                titleFieldDidFocus = false
                // The context menu is still dismissing and reclaims focus; wait for it.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { titleFieldFocused = true }
            }
        }
        .onChange(of: titleFieldFocused) { _, focused in
            if focused {
                titleFieldDidFocus = true
            }
            // Only treat blur as cancel once the field actually had focus.
            else if titleFieldDidFocus, isEditingTitle, pendingAction == nil {
                cancelRename()
            }
        }
    }

    @ViewBuilder
    private var titleLine: some View {
        HStack(spacing: 6) {
            if isEditingTitle {
                DockTextField("Session title", text: $titleDraft)
                    .textFieldStyle(.plain)
                    .dockFont(.rowTitle, weight: .medium)
                    .foregroundStyle(style.primaryText)
                    .focused($titleFieldFocused)
                    .onSubmit { submitRename() }
                    .onExitCommand { cancelRename() }
                    .help(renameError ?? "Press Return to save, Esc to cancel")
                if renameError != nil {
                    DockIcon(.warningCircle, size: 11, color: .dockWarning)
                        .help(renameError ?? "")
                }
            } else {
                let unread = session.hasUnreadUpdate || marker?.unread == true || sessionStatus == .unreadComplete
                Text(session.displayTitle)
                    .dockFont(.rowTitle, weight: unread ? .semibold : .medium)
                    .foregroundStyle(
                        style.sessionTitleColor(
                            selected: isSelected || isHovered || rowFocused,
                            unread: unread, status: sessionStatus)
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .modifier(WorkingTitleShimmer(isActive: sessionStatus == .working, color: style.accent))
                    .frame(maxWidth: .infinity, alignment: .leading)
                if showsActions {
                    actionSurface
                } else if let date = session.lastUpdatedAt {
                    SidebarSessionAge(date: date)
                        .foregroundStyle(style.metadataText)
                }
            }
        }
    }

    private var repository: String? {
        guard let name = repositoryName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return nil
        }
        return name
    }

    private func repositoryLabel(_ name: String) -> some View {
        let tint = projectAccents ? DockAccentColor.identity(for: name).color : style.secondaryText
        return HStack(spacing: 4) {
            DockIcon(.folder, size: 11)
            Text(name).lineLimit(1)
        }
        .foregroundStyle(tint)
        .dockPill(tint: tint, compact: true)
        .accessibilityLabel("Project: \(name)")
        .help(repositoryPath ?? name)
    }

    private var hoverAnchor: some View {
        let summary =
            hidesChatPreviews
            ? SidebarResultPreview()
            : sidebarPreview?(gatewayID, session, sessionStatus)
                ?? SidebarResultPreview(result: session.displayPreview)
        let tooltip = [
            session.displayTitle, gatewayName, ownerBot?.name, session.sourceBadgeTitle, session.modelName,
            repositoryName, summary.lines.joined(separator: "\n"),
        ]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
        let preview = DockHoverTipPreview(
            contentID: AnyHashable([
                AnyHashable(tooltip), AnyHashable(sessionStatus.label), AnyHashable(session.lastUpdatedAt),
                AnyHashable(session.messageCount), AnyHashable(ownerAvatar), AnyHashable(isLocalGateway),
                AnyHashable(session.startedAt),
            ]),
            content: AnyView(
                SessionRowHoverCard(
                    session: session, ownerBot: ownerBot, ownerAvatar: ownerAvatar, gatewayName: gatewayName,
                    isLocalGateway: isLocalGateway, repositoryName: repositoryName, status: sessionStatus,
                    summary: summary)))
        return DockHoverTipAnchor(text: tooltip, edge: .trailing, gap: 8, hovering: true, preview: preview)
    }

    private func accessibilityLabel(source: String?) -> String {
        var parts = [session.displayTitle]
        if let gatewayName { parts.append("Gateway: \(gatewayName)") }
        if let ownerBot { parts.append("Agent: \(ownerBot.name)") }
        if let source { parts.append("Source: \(source)") }
        if sessionStatus != .none { parts.append(sessionStatus.label) }
        if marker?.unread == true && sessionStatus == .none { parts.append("Unread") }
        if let repositoryName, !repositoryName.isEmpty { parts.append(repositoryName) }
        return parts.joined(separator: ", ")
    }

    private var actionSurface: some View {
        HStack(spacing: 0) {
            Button {
                onTogglePin(session)
            } label: {
                DockIcon(
                    .pushPin, size: 12, weight: isPinned ? .fill : .regular,
                    color: isPinned ? style.primaryText : style.metadataText
                )
                .opacity(isPinning ? 0 : 1)
                .overlay { if isPinning { DockLoadingIndicator().controlSize(.mini) } }
                .frame(width: 24, height: 24)
                .accessibilityAddTraits(isPinned ? .isSelected : [])
                .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .disabled(isPinning)
            .help(isPinned ? "Unpin session" : "Pin session")
            .accessibilityLabel(isPinned ? "Unpin \(session.displayTitle)" : "Pin \(session.displayTitle)")

            if pendingAction != nil {
                DockLoadingIndicator().controlSize(.mini).frame(width: 24, height: 24)
            } else {
                // Menu labels on macOS only reliably render Text/Image.
                DockMenu {
                    contextActions
                } label: {
                    Ph.dotsThree.image(size: 13, color: NSColor(Color.dockSecondaryText))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .fixedSize()
                .help("More session actions")
                .accessibilityLabel("More actions for \(session.displayTitle)")
            }
        }
    }

    @ViewBuilder
    private var contextActions: some View {
        if gatewayID == nil, let scope = reminderScope, !session.isHidden {
            let key = scope.key(session)
            Button(
                marker?.unread == true ? "Clear unread flag" : "Mark unread",
                icon: marker?.unread == true ? .envelopeOpen : .envelope
            ) {
                scope.store.setUnread(marker?.unread != true, for: [key])
            }
            if !sessionStatus.requiresInput {
                Button("Snooze for one hour", icon: .alarm) {
                    scope.schedule(key, until: Date().addingTimeInterval(3600))
                }
                Button("Snooze for one day", icon: .calendar) {
                    scope.schedule(key, until: Calendar.current.date(byAdding: .day, value: 1, to: Date()))
                }
                if let morning = SidebarReminderSchedule.tomorrowMorning(after: Date()) {
                    Button("Tomorrow morning · \(SidebarReminderSchedule.label(morning))", icon: .alarm) {
                        scope.schedule(key, until: morning)
                    }
                }
                Button("Choose date and time…", icon: .calendar) {
                    wakeDate = Date().addingTimeInterval(3600)
                    choosingWake = true
                }
            }
        }
        Button(isPinned ? "Unpin" : "Pin", icon: isPinned ? .pushPinSlash : .pushPin) {
            onTogglePin(session)
        }
        .disabled(isPinning)
        // Same as dragging the row into the chat area.
        Button("Open in Split View", icon: .columnsPlusRight) {
            let drag = SessionPaneDrag(session: session, gatewayID: gatewayID)
            if let onOpenSplit { onOpenSplit(drag) } else { SessionPaneStore.shared.open(drag) }
        }
        .disabled(isSelected)
        Button("Pop Out Conversation", icon: .arrowSquareOut) {
            ConversationWindowStore.shared.open(SessionPaneDrag(session: session, gatewayID: gatewayID).destination)
        }
        Button("Rename…", icon: .pencilSimple) {
            isEditingTitle = true
        }
        if let onToggleHidden {
            Button(presentation.visibilityTitle, icon: session.isHidden ? .eye : .eyeSlash) {
                Task { @MainActor in
                    visibilityError = nil
                    if !(await onToggleHidden(session, !session.isHidden)) {
                        visibilityError = session.isHidden ? "Restore failed" : "Archive failed"
                    }
                }
            }
            .disabled(isUpdatingVisibility || isDeleting)
        }
        if !projectTargets.isEmpty {
            DockMenu(isInProject ? "Move to project" : "Add to project", icon: .folderPlus) {
                ForEach(projectTargets) { target in
                    Button(target.title, icon: .folder) { onAddToProject(session, target) }
                }
            }
            .disabled(isMovingSession || SessionProjectMove.isBlocked(status: sessionStatus))
            .help(
                SessionProjectMove.isBlocked(status: sessionStatus)
                    ? DockModel.sessionWorkspaceBusyMessage : "Move this conversation to another project")
        }
        if let onRequestDelete {
            Divider()
            Button("Delete", icon: .trash, role: .destructive) {
                onRequestDelete(session)
            }
            .disabled(!presentation.canDelete || isDeleting)
            .help(isActive ? "The active session cannot be deleted" : "Permanently delete this session")
        }
    }

    private func submitRename() {
        let clean = titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            renameError = "Title can’t be empty."
            return
        }
        guard clean != session.title else {
            isEditingTitle = false
            return
        }
        renameError = nil
        Task { @MainActor in
            let succeeded = await onRename(session, clean)
            if succeeded {
                isEditingTitle = false
            } else {
                renameError = "Rename failed. Edit the title."
                titleFieldFocused = true
            }
        }
    }

    private func cancelRename() {
        isEditingTitle = false
        renameError = nil
        titleDraft = session.displayTitle
    }
}

/// Keep progress and the settled message in the same compact sidebar slot.
struct ChatSidebarNotice: View {
    let text: String
    let loading: Bool

    var body: some View {
        HStack(spacing: 7) {
            if loading {
                DockLoadingIndicator(size: 12).accessibilityHidden(true)
            }
            Text(text).dockFont(.body).lineLimit(2)
        }
        .accessibilityElement(children: .combine)
    }
}
