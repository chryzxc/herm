import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct SessionNavConversationSessionRow: View, Equatable {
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
                    .dockFont(.navigation)
                    .foregroundStyle(style.primaryText)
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
            if let preview = session.displayPreview {
                Text(preview)
                    .dockFont(.body)
                    .foregroundStyle(style.secondaryText)
                    .lineLimit(1)
            }
            if let timestamp = session.lastUpdatedAt {
                Text(timestamp, style: .relative)
                    .dockFont(.metadata)
                    .foregroundStyle(style.metadataText)
                    .lineLimit(1)
            }
        }
        .dockPadding(.leading, 12)
        .dockPadding(.vertical, 7)
    }
}

/// Project navigation is isolated from DockModel so high-frequency activity
/// updates do not rebuild the project hierarchy.
struct ProjectDisclosureState: Equatable {
    /// Projects the user flipped away from their default (expanded, or collapsed when empty).
    private var toggledProjectIDs: Set<String> = []
    private var expandedSessionProjectIDs: Set<String> = []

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

    mutating func toggleAllSessions(projectID: String) {
        if expandedSessionProjectIDs.contains(projectID) {
            expandedSessionProjectIDs.remove(projectID)
        } else {
            expandedSessionProjectIDs.insert(projectID)
        }
    }

    func showsAllSessions(projectID: String) -> Bool {
        expandedSessionProjectIDs.contains(projectID)
    }

    func visibleSessions(_ sessions: [HermesSession], projectID: String, limit: Int = 10) -> [HermesSession] {
        visibleSortedSessions(
            SidebarAgentGrouping.sortedNewestFirst(sessions, tieBreakByID: true), projectID: projectID, limit: limit)
    }

    func visibleSortedSessions(_ newestFirst: [HermesSession], projectID: String, limit: Int) -> [HermesSession] {
        return showsAllSessions(projectID: projectID)
            ? newestFirst
            : Array(newestFirst.prefix(max(0, limit)))
    }
}

struct SessionNavProjectList: View {
    let groups: [SessionNavConversationGroup]
    let selectedSessionID: String?
    var shownSessionIDs: Set<String> = []
    let activeSessionID: String?
    let attentionDots: [String: SessionAttentionDot]
    let sessionStatuses: [String: SidebarSessionStatus]
    let isLoadingProjects: Bool
    let isRefreshing: Bool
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
    let onRefresh: () -> Void
    let navigationState: SessionNavigationState
    let onAddProject: () -> Void
    let onArchiveProject: (String) -> Void
    let onAddSourceFolder: (String, String) -> Void
    let onNewChatInProject: (String) -> Void
    var pinningSessionID: String?
    var projectTargets: (String) -> [SidebarProjectTarget] = { _ in [] }
    var isMovingSession = false
    var onAddToProject: (HermesSession, SidebarProjectTarget) -> Void = { _, _ in }
    var loadSessions: (String) -> Void = { _ in }
    var failedProjectSessionIDs: Set<String> = []
    var gatewayName: String?
    var isLocalGateway = false
    var additionalProjects: AnyView?
    var allowsAddingProject = true
    @State private var disclosureState = ProjectDisclosureState()
    @State private var isExpanded = true
    @State private var hoveredNewChatProjectID: String?
    @State private var hoveredProjectRowID: String?
    @FocusState private var focusedProjectControl: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let sessionLimit = 10

    /// Native section headers pin without wrapping the lazy project rows in a stack.
    @ViewBuilder
    var body: some View {
        Section {
            Group {
                if isExpanded {
                    if groups.isEmpty, additionalProjects == nil {
                        projectStatusRow(isLoadingProjects ? "Loading projects…" : "No projects")
                    } else {
                        ForEach(groups) { group in projectGroup(group) }
                    }
                    additionalProjects
                }
            }
            // Each lazy row reveals clipped, so it doesn't slide over the rows below.
            .transition(.dockPanelReveal)
            .sessionSidebarRowsUnderStickyHeader()
        } header: {
            DockSectionHeader(
                title: "Projects", count: additionalProjects == nil ? groups.count : nil,
                isExpanded: $isExpanded, style: style
            ) {
                HStack(spacing: DockSpacing.tight) {
                    if allowsAddingProject {
                        DockIconButton(
                            icon: .plus, label: "New project or add folder", size: 24, style: style,
                            action: onAddProject)
                    }
                    DockIconButton(
                        icon: .arrowsClockwise,
                        label: isRefreshing ? "Refreshing projects…" : "Refresh projects",
                        isBusy: isRefreshing,
                        size: 24,
                        style: style,
                        action: onRefresh
                    )
                }
            }
            .sessionRailReorder(.projects, state: navigationState)
            .frame(maxWidth: .infinity)
            .dockPadding(.top, style.sectionSpacing)
            .dockPadding(.bottom, isExpanded ? 2 : 0)
            .sessionSidebarStickyBackground()
            .accessibilityAddTraits(.isHeader)
        }
    }

    @ViewBuilder
    private func projectGroup(_ group: SessionNavConversationGroup) -> some View {
        let sessionCount = max(group.declaredSessionCount, group.sessions.count)
        let isCollapsed = disclosureState.isCollapsed(
            projectID: group.id, isEmpty: sessionCount == 0 && group.sessions.isEmpty)
        let sessions = disclosureState.visibleSortedSessions(group.sessions, projectID: group.id, limit: sessionLimit)
        let isCreatingHere = creatingProjectPath != nil && creatingProjectPath == group.projectPath
        HStack(spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .dockEase(duration: 0.18)) {
                    disclosureState.toggle(projectID: group.id)
                }
            } label: {
                HStack(spacing: 7) {
                    DockIcon(isCollapsed ? .caretRight : .caretDown, size: 11, color: style.metadataText)
                        .frame(width: 12)
                    DockIcon(
                        .folder, size: 15,
                        color: DockAccentColor.identity(for: group.title).color
                    )
                    .frame(width: 16)
                    Text(group.title)
                        .dockFont(.navigation)
                        .foregroundStyle(style.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(1)
                    Spacer(minLength: 0)
                }
                .dockPadding(.leading, 8)
                .dockPadding(.trailing, 8)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.dockHover)
            .accessibilityLabel(isCollapsed ? "Expand project \(group.title)" : "Collapse project \(group.title)")
            .focused($focusedProjectControl, equals: "disclosure:\(group.id)")
            .layoutPriority(1)

            // Count at rest; actions replace it while the row is hovered.
            let showsActions =
                hoveredProjectRowID == group.id || isCreatingHere
                || focusedProjectControl == "disclosure:\(group.id)"
                || focusedProjectControl == "chat:\(group.id)"
                || focusedProjectControl == "menu:\(group.id)"
            ZStack(alignment: .trailing) {
                if sessionCount > 0 {
                    Text(compactCount(sessionCount))
                        .dockFont(.metadata).monospacedDigit()
                        .foregroundStyle(style.metadataText)
                        .dockPadding(.trailing, 14)
                        .opacity(showsActions ? 0 : 1)
                }
                if let projectPath = group.projectPath, !projectPath.isEmpty {
                    HStack(spacing: 0) {
                        Button {
                            onNewChatInProject(projectPath)
                        } label: {
                            Group {
                                if isCreatingHere {
                                    DockLoadingIndicator().controlSize(.small)
                                } else {
                                    DockIcon(
                                        .chatTeardropText, size: 15,
                                        color: hoveredNewChatProjectID == group.id ? style.accent : style.secondaryText
                                    )
                                    .offset(x: 4)
                                }
                            }
                            .frame(width: 32, height: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.dockHover)
                        .disabled(isCreatingChat || creatingProjectPath != nil)
                        .help("New chat in \(group.title)")
                        .accessibilityLabel("New chat in \(group.title)")
                        .focused($focusedProjectControl, equals: "chat:\(group.id)")
                        .onHover { isHovered in
                            hoveredNewChatProjectID =
                                isHovered
                                ? group.id
                                : (hoveredNewChatProjectID == group.id ? nil : hoveredNewChatProjectID)
                        }

                        DockMenu {
                            projectActions(group, projectPath: projectPath)
                        } label: {
                            Ph.dotsThree.image(size: 15, color: NSColor(style.secondaryText))
                                .offset(x: -4)
                                .frame(width: 32, height: 44)
                                .contentShape(Rectangle())
                        }
                        .fixedSize()
                        .help("More options for \(group.title)")
                        .accessibilityLabel("More options for \(group.title)")
                        .focused($focusedProjectControl, equals: "menu:\(group.id)")
                    }
                    .opacity(showsActions ? 1 : 0)
                }
            }
            .frame(width: 64)
        }
        .onHover { isHovered in
            hoveredProjectRowID =
                isHovered
                ? group.id
                : (hoveredProjectRowID == group.id ? nil : hoveredProjectRowID)
        }
        .background(Color.clear)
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
                projectStatusRow(projectSessionStatus(group, sessionCount: sessionCount), leading: 0)
                    .dockPadding(.leading, 12)
            } else {
                ForEach(sessions, id: \.[sidebarSection: group.id]) { session in
                    sessionRow(session).dockPadding(.leading, DockSpacing.tight)
                }
                if group.sessions.count > sessionLimit {
                    Button {
                        withAnimation(reduceMotion ? nil : .dockEase(duration: 0.18)) {
                            disclosureState.toggleAllSessions(projectID: group.id)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(
                                disclosureState.showsAllSessions(projectID: group.id)
                                    ? "Show recent"
                                    : "Show \(group.sessions.count - sessionLimit) more")
                            DockIcon(
                                disclosureState.showsAllSessions(projectID: group.id) ? .caretUp : .caretDown, size: 10,
                                color: style.metadataText)
                        }
                        .dockFont(.control)
                        .foregroundStyle(style.secondaryText)
                        .frame(minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.dockLink)
                    .accessibilityLabel(
                        disclosureState.showsAllSessions(projectID: group.id)
                            ? "Show recent sessions for \(group.title)"
                            : "Show \(group.sessions.count - sessionLimit) more sessions for \(group.title)"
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

    private func projectStatusRow(_ text: String, leading: CGFloat = 34) -> some View {
        Text(text)
            .dockFont(.body)
            .foregroundStyle(style.metadataText)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .dockPadding(.leading, leading)
    }

    private func sessionRow(_ session: HermesSession) -> some View {
        SessionNavSidebarSessionRow(
            session: session,
            selectedSessionID: selectedSessionID,
            sessionStatus: sessionStatuses[session.id] ?? .none,
            style: style,
            repositoryName: nil,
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

    private func compactCount(_ count: Int) -> String { count > 99 ? "99+" : "\(count)" }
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

/// A conversation that belongs to a Bot: avatar on the left and a tinted card
/// so it reads differently from the selected Bot's own conversations.
struct SessionNavBotSessionRow: View, Equatable {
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
            ZStack(alignment: .trailing) {
                Color.clear
                if sessionStatus != .working {
                    SidebarSessionStatusIndicator(session: session, status: sessionStatus)
                }
            }
            .frame(width: SessionFailureWarning.statusSlotWidth, height: 18)
            BotAvatarView(bot: bot, imageData: imageData, size: 30, mood: mood, orbits: session.isWorking)
            VStack(alignment: .leading, spacing: DockSidebarListMetrics.titleToPreview) {
                HStack(spacing: 6) {
                    Text(bot.name)
                        .underline(rowFocused)
                        .dockFont(.navigation)
                        .foregroundStyle(style.primaryText)
                        .lineLimit(1)
                    Text("BOT")
                        .dockPill(tint: style.accent, compact: true)
                        .fixedSize()
                    Spacer(minLength: 4)
                    SessionActivityGlyph(
                        isWorking: sessionStatus == .working,
                        hasUnreadUpdate: false, session: session)
                    if let date = session.lastUpdatedAt {
                        Text(SidebarSessionTime.short(date))
                            .dockFont(.metadata).monospacedDigit()
                            .foregroundStyle(style.metadataText)
                            .fixedSize()
                    }
                }
                let preview = session.displayPreview
                if gatewayName != nil || preview != nil {
                    HStack(spacing: 6) {
                        if let gatewayName { GatewaySessionPill(name: gatewayName, isLocal: isLocalGateway) }
                        if let preview {
                            Text(preview).dockFont(.body).foregroundStyle(style.metadataText).lineLimit(1)
                        }
                    }
                }
            }
        }
        .dockPadding(.horizontal, 6)
        .dockPadding(.vertical, 5)
        .dockSelectionBackground(
            DockThemeShape(theme: style.theme), active: isSelected, fill: style.selectedFill,
            allowsInvert: false, theme: style.theme
        )
        .background {
            if !isSelected { DockThemeShape(theme: style.theme).fill(style.selectedFill.opacity(0.35)) }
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
        .accessibilityElement(children: .combine)
        .accessibilityLabel(gatewayName.map { "\(bot.name) bot chat, Gateway: \($0)" } ?? "\(bot.name) bot chat")
        .dockTapAction(perform: onOpen)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct SessionNavSidebarSessionRow: View, Equatable {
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
    /// The owning bot, shown beside the title only while the rail lists every profile.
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

    private static let rowHeight = DockSidebarListMetrics.sessionRowHeight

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
        let repository = self.repository
        let preview = isEditingTitle ? nil : self.preview
        let source = session.sourceBadgeTitle
        let time = session.lastUpdatedAt.map { SidebarSessionTime.short($0) }
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            statusIndicator
            VStack(alignment: .leading, spacing: DockSidebarListMetrics.titleToPreview) {
                titleLine(time: time)
                if !isEditingTitle,
                    gatewayName != nil || ownerBot != nil || source != nil || repository != nil
                        || preview != nil
                {
                    HStack(spacing: 6) {
                        if let gatewayName { GatewaySessionPill(name: gatewayName, isLocal: isLocalGateway) }
                        if let ownerBot {
                            SessionProfilePill(bot: ownerBot, imageData: ownerAvatar)
                        }
                        if let source {
                            SessionSourcePill(title: source)
                        }
                        if let repository { repositoryPill(repository) }
                        if let preview {
                            Text(preview)
                                .dockFont(.body)
                                .foregroundStyle(style.metadataText)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .dockPadding(.leading, DockSidebarListMetrics.rowLeading)
        .dockPadding(.trailing, DockSidebarListMetrics.rowTrailing)
        .dockPadding(.vertical, DockSidebarListMetrics.rowVertical)
        .frame(minHeight: Self.rowHeight)
        .dockSelectionBackground(
            DockThemeShape(theme: style.theme), active: isSelected, fill: style.selectedFill,
            allowsInvert: false, theme: style.theme
        )
        .background {
            if isHovered && !isSelected {
                DockThemeShape(theme: style.theme).fill(style.selectedFill.opacity(0.4))
            }
        }
        .contentShape(Rectangle())
        // The rail stacks rows flush; the gap keeps adjacent highlighted rows apart,
        // the same spacing the Bots list uses (`DockSidebarListMetrics`).
        .dockPadding(.vertical, DockSidebarListMetrics.rowGap)
        // The row background already tracks hover; a second hover tracker doubled the work per row while scrolling.
        .dockTapAction { if !isEditingTitle { openMarkedSession() } }
        .sessionPaneDraggable(
            SessionPaneDrag(session: session, gatewayID: gatewayID),
            isEnabled: !isEditingTitle, pinnedDrag: pinnedDrag
        )
        .focusable(!isEditingTitle)
        .focusEffectDisabled()
        .focused($rowFocused)
        .onKeyPress(.return) {
            guard !isEditingTitle else { return .ignored }
            openMarkedSession()
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityLabel(accessibilityLabel(source: source, time: time))
        // Use the row's existing hover region. Scrolling past a row never
        // needs to build its preview or a second hover tracker.
        .background { if isHovered { hoverAnchor } }
        .disabled(isDeleting)
        .opacity(isDeleting ? 0.5 : 1)
        .onHover { isHovered = $0 }
        .dockContextMenu { contextActions }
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
    private func titleLine(time: String?) -> some View {
        HStack(spacing: 6) {
            if isEditingTitle {
                DockTextField("Session title", text: $titleDraft)
                    .textFieldStyle(.plain)
                    .dockFont(.navigation, weight: .medium)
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
                Text(session.displayTitle)
                    .dockFont(.navigation, weight: .medium)
                    .foregroundStyle(style.primaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .modifier(WorkingTitleShimmer(isActive: sessionStatus == .working, color: style.accent))
                    .frame(maxWidth: .infinity, alignment: .leading)
                if showsActions {
                    actionSurface
                } else if let time {
                    Text(time)
                        .dockFont(.metadata)
                        .monospacedDigit()
                        .foregroundStyle(style.metadataText)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
        }
        .frame(minHeight: DockButtonSize.inline.height)
    }

    private var repository: String? { Self.nonEmpty(repositoryName) }
    /// The title is usually derived from the first message, so a preview that repeats it adds no information.
    private var preview: String? {
        guard let text = Self.nonEmpty(session.displayPreview) else { return nil }
        let title = session.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(
            of: "…", with: "")
        if text.range(of: title, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            || title.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        {
            return nil
        }
        return text
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    /// Wired repo shown as a pill ahead of the last-message preview.
    private func repositoryPill(_ name: String) -> some View {
        let tint = DockAccentColor.identity(for: name).color
        return HStack(spacing: 4) {
            DockIcon(.folder, size: 11)
            Text(name)
                .dockFont(.metadata, weight: .medium)
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .dockPill(tint: tint)
        .fixedSize()
        .accessibilityLabel("Project: \(name)")
        .help(repositoryPath ?? name)
    }

    private var hoverAnchor: some View {
        let tooltip = [
            session.displayTitle, gatewayName, ownerBot?.name, session.sourceBadgeTitle, repositoryName,
            session.displayPreview,
        ]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
        let preview = DockHoverTipPreview(
            contentID: AnyHashable([
                AnyHashable(tooltip), AnyHashable(sessionStatus.label), AnyHashable(session.lastUpdatedAt),
                AnyHashable(session.messageCount), AnyHashable(ownerAvatar), AnyHashable(isLocalGateway),
            ]),
            content: AnyView(
                SessionRowHoverCard(
                    session: session, ownerBot: ownerBot, ownerAvatar: ownerAvatar, gatewayName: gatewayName,
                    isLocalGateway: isLocalGateway, repositoryName: repositoryName, status: sessionStatus)))
        return DockHoverTipAnchor(text: tooltip, edge: .trailing, gap: 8, hovering: true, preview: preview)
    }

    private func accessibilityLabel(source: String?, time: String?) -> String {
        var parts = [session.displayTitle]
        if let gatewayName { parts.append("Gateway: \(gatewayName)") }
        if let ownerBot { parts.append("Bot: \(ownerBot.name)") }
        if let source { parts.append("Source: \(source)") }
        if sessionStatus != .none { parts.append(sessionStatus.label) }
        if let repositoryName, !repositoryName.isEmpty { parts.append(repositoryName) }
        if let time { parts.append(time) }
        return parts.joined(separator: ", ")
    }

    /// Leading status slot. Fixed width keeps titles aligned whether or not a
    /// row has status. Only working rows spin, so scrolling stays cheap.
    private var statusIndicator: some View {
        ZStack {
            Color.clear
            SidebarSessionStatusIndicator(
                session: session,
                status: marker?.unread == true && sessionStatus == .none ? .unreadComplete : sessionStatus)
        }
        .frame(width: SessionFailureWarning.statusSlotWidth, height: 18, alignment: .trailing)
        // Shapes and spinners have no text baseline; center on the title's x-height so every state lines up.
        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4.5 }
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
                    scope.store.snooze(key, until: Date().addingTimeInterval(3600))
                }
                Button("Snooze for one day", icon: .calendar) {
                    scope.store.snooze(key, until: Calendar.current.date(byAdding: .day, value: 1, to: Date()))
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
                    _ = await onToggleHidden(session, !session.isHidden)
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
                renameError = "Could not rename. Try again."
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
