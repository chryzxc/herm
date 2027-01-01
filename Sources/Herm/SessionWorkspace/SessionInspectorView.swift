import AppKit
import Foundation
import SwiftTerm
import SwiftUI
import UniformTypeIdentifiers

struct SessionInspector: View {
    /// Not observed: activity ticks would redraw every tab at up to 10 Hz while
    /// scrolling the chat. The inspector redraws for `inspectorPresentationChanges`.
    let model: DockModel
    @State private var modelRevision = 0
    @ObservedObject var botMode: BotModeModel
    /// Not observed: only `projectFacts` is read here, and every other control
    /// publication (activity, attention, quotas) would redraw every tab.
    let control: ControlCenterModel
    @ObservedObject var workflow: DeveloperWorkflowModel
    @ObservedObject var gitHub: GitHubInspectorStore
    var onOpenPullRequestChat: (PullRequestRecord) -> Void
    var onOpenIssueChat: (GitHubIssueRecord) -> Void
    let sessionRepositoryPath: String?
    let sessionProjectIsBound: Bool
    var sessionTerminalPath: String? = nil
    var terminalMenuActions = TerminalMenuActions()
    var showsHeader = true
    /// Collapses the inspector; shown at the right of the tab strip when set.
    var onToggle: (() -> Void)?
    /// The inspector fills the workspace; the restore control returns to the chat beside it.
    var isMaximized = false
    var onMaximize: (() -> Void)?
    /// Set when the inspector is the leftmost title row: the build badge slot, sidebar toggle and history.
    var titleRowLeading: AnyView?
    /// Matches the chat header beside it so both rows share one baseline and separator.
    var headerHeight: CGFloat = 44
    var usesWindowChrome = false
    @Binding var tabRequest: TabRequest?
    var conversationPanes: SessionPaneStore?
    let onOpenConversation: (SessionPaneDrag) -> Void
    var desktopPluginHost: DesktopPluginBridge.Host?
    /// Talk, PRs and Issues offered in the new-tab grid, rendered by the host.
    var workspaceSections: [Section] = []
    var workspaceContent: (Section) -> AnyView = { _ in AnyView(EmptyView()) }
    /// The workspace tab now showing, or nil when none is.
    var openWorkflowBoard: (KanbanTaskSummary?) -> Void = { _ in }
    var onWorkspaceSection: (Section?) -> Void = { _ in }
    /// Voice is live; Talk is never persisted, so a remount (leaving full
    /// voice mode) must keep it open instead of ending the conversation.
    var keepsTalkOpen = false

    struct TabRequest: Equatable {
        let session: String
        let section: Section
        var browserTabID: UUID? = nil
        var terminalTabID: UUID? = nil

        func applies(to workspace: String, available: [Section]) -> Bool {
            session == workspace && available.contains(section)
        }
    }
    private struct FolderScope: Equatable {
        let client: ObjectIdentifier
        let session: String
        let profile: String?
        let path: String
    }

    @State private var gatewayConnected = false
    @State private var checkedFolder: (scope: FolderScope, directory: HermesGatewayDirectory)?
    @State private var checkedTerminal: ObjectIdentifier?
    @State private var gatewaySelectedSection = Section.files
    @State private var gatewayClosedSections = Section.allClosed
    private var usesGatewayTools: Bool { !model.sharesMacWorkspace || model.secondaryGatewaySettings != nil }
    private var browserKey: SessionBrowserKey? { usesGatewayTools ? nil : model.browserSessionKey }
    private var terminalPath: String? { usesGatewayTools ? model.sessionWorkspace?.cwd : sessionTerminalPath }
    private var gateway: HermesGateway? { model.gateway ?? (model.controlRPCClient as? HermesGateway) }
    private var gatewayProfile: String? { model.sessionProfileID ?? model.profileScopeID }
    private var folderScope: FolderScope? {
        guard usesGatewayTools, gatewayConnected, let session = model.navigationSessionID,
            let path = model.sessionWorkspace?.cwd, !path.isEmpty
        else { return nil }
        return FolderScope(
            client: ObjectIdentifier(model.controlRPCClient), session: session, profile: gatewayProfile, path: path)
    }
    private var gatewayDirectory: HermesGatewayDirectory? {
        guard let checkedFolder, checkedFolder.scope == folderScope else { return nil }
        return checkedFolder.directory
    }
    private var terminalScope: ObjectIdentifier? {
        guard usesGatewayTools, gatewayConnected, !isSSHTerminal, !model.sharesMacWorkspace, let gateway else {
            return nil
        }
        return ObjectIdentifier(gateway)
    }

    // Persisted so collapsing and reopening the panel keeps the open tab.
    @AppStorage("sessionInspector.selectedSection") private var localSelectedSection = Section.timeline
    @AppStorage("sessionInspector.closedSections") private var localClosedSections = "Browser"
    private var selectedSection: Section {
        get { usesGatewayTools ? gatewaySelectedSection : localSelectedSection }
        nonmutating set {
            if usesGatewayTools { gatewaySelectedSection = newValue } else { localSelectedSection = newValue }
        }
    }
    private var closedRaw: String {
        get { usesGatewayTools ? gatewayClosedSections : localClosedSections }
        nonmutating set {
            if usesGatewayTools { gatewayClosedSections = newValue } else { localClosedSections = newValue }
        }
    }
    private var displayedSection: Section {
        // A tab that stopped being available (Source Control after unlinking the project) falls back too.
        if usesGatewayTools { return selectedSection.gatewayFallback(in: openSections) ?? selectedSection }
        return selectedSection.localFallback(in: openSections) ?? selectedSection
    }
    /// Sessions whose Browser tab is open. The browser belongs to the session it was
    /// opened in (by Hermes or a chat link) and stays out of every other session.
    @AppStorage(SessionBrowserKey.openSessionsKey) private var browserSessionsRaw = ""
    @State private var isShowingNewTab = false
    @State private var toolQuery = ""
    @FocusState private var searchingTools: Bool
    @State private var toolOrigin = WorkspaceFocusReturn()
    @State private var managingTools = false
    @AppStorage("inspector.toolOrder.v1") private var toolData = Data()
    @State private var simulatorSections: [String] = []
    @State private var reopenMonitor: Any?
    @State private var closingExtra: ExtraTab?
    @State private var closingTerminal = false
    @State private var closingReview: ClosingReview?
    @State private var recentClosed: [String] = []
    @State private var restoringPresentation = false
    @State private var pinnedSections = Set<String>()
    @State private var restoredWorkspace: String?
    @State private var restoredBrowserKey: SessionBrowserKey?
    @State private var terminalExtrasByWorkspace: [String: [ExtraTab]] = [:]
    private var terminalExtras: [ExtraTab] {
        get { terminalExtrasByWorkspace[WorkspaceIdentity.session(model)] ?? [] }
        nonmutating set { terminalExtrasByWorkspace[WorkspaceIdentity.session(model)] = newValue }
    }
    private let messageTabs = SessionMessageTabs.shared
    private let browsers = SessionBrowserStore.shared
    @ObservedObject private var filePreview = FilePreviewCenter.shared
    @State private var attachmentDiffID = UUID()
    @State private var selectedExtraID: UUID?
    @State private var timelineFocus: SessionTraceFocus?
    @ObservedObject private var tabOrder = SessionInspectorTabOrder.shared
    @State private var isSwitchingBranch = false
    @StateObject private var preferences = CommandCenterPreferencesStore()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dockHostVisible) private var hostVisible
    @Environment(\.expandedReviewRouter) private var reviewRouter

    @ObservedObject private var desktopPlugins = DesktopPluginStore.shared
    @State private var openPluginIDs: [String: [String]] = [:]
    @State private var selectedPluginIDs: [String: String] = [:]
    private var availablePlugins: [HermesDesktopPlugin] {
        desktopPluginHost == nil || usesGatewayTools ? [] : desktopPlugins.panes
    }
    private var pluginWorkspace: String {
        model.workspaceIdentity(profileID: gatewayProfile, sessionID: model.navigationSessionID)
    }
    private var openPlugins: [HermesDesktopPlugin] {
        let ids = openPluginIDs[pluginWorkspace] ?? []
        return ids.compactMap { id in availablePlugins.first { $0.id == id } }
    }
    private var closedPluginEntries: [SessionInspectorNewTab] {
        let open = Set(openPlugins.map(\.id))
        return availablePlugins.filter { !open.contains($0.id) }.map {
            .plugin(id: $0.id, name: $0.name, codicon: $0.codicon)
        }
    }
    private var selectedPlugin: HermesDesktopPlugin? {
        guard selectedExtraID == nil, selectedPreview == nil else { return nil }
        return openPlugins.first { $0.id == selectedPluginIDs[pluginWorkspace] }
    }
    private var showsBaseContent: Bool {
        selectedExtraID == nil && selectedPreview == nil && selectedPlugin == nil
    }

    private struct ExtraTab: Identifiable {
        let id: UUID
        let kind: Section
        let number: Int
    }

    private struct ClosingReview {
        let tab: ExtraTab?
        let key: SessionBrowserKey
        let host: any BrowserReviewHost
        let page: UUID
        let recording: BrowserRecording?
    }

    private var matchingTerminalRecipes: [VerificationRecipe] {
        guard let sessionRepositoryPath, workflow.repository.path == sessionRepositoryPath else { return [] }
        return VerificationRecipeBuilder.make(facts: control.projectFacts, repository: workflow.repository)
    }

    private var previewMenuActions: TerminalMenuActions {
        var actions = terminalMenuActions
        if matchingRepositoryID != nil, sessionProjectIsBound, model.sharesMacWorkspace {
            actions.openRepository = { reopen(.changes) }
        }
        return actions
    }

    private var matchingRepositoryID: String? {
        guard workflow.repository.path == sessionRepositoryPath, workflow.repository.isGitRepository else { return nil }
        return workflow.repository.repositoryID
    }

    private var sessionFolderUnavailable: Bool {
        !usesGatewayTools && model.sessionWorkspace != nil && sessionRepositoryPath == nil
    }

    private var isSSHTerminal: Bool { model.gatewaySettings.mode == .ssh }

    private var unavailableSessionFolder: some View {
        VStack(alignment: .leading, spacing: 8) {
            DockIconLabel("Session folder unavailable", icon: .warningCircle)
                .dockFont(.body)
                .foregroundStyle(Color.dockSecondaryText)
            if GatewayConnectionStore.isLocalBackend,
                model.sessionWorkspace?.terminalBackend == nil || model.sessionWorkspace?.terminalBackend == "local"
            {
                Button("Retry") { model.retrySessionWorkspace() }
                    .buttonStyle(.dockSecondary)
            }
        }
        .dockButtonSize(.compact)
        .dockPadding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var browserWorkspace: SessionBrowserWorkspace? {
        browserKey.map { browsers.workspace(for: $0) }
    }

    private var extras: [ExtraTab] {
        (visibleSections.contains(.terminal) ? terminalExtras : [])
            + (browserWorkspace?.extras.enumerated().map {
                ExtraTab(id: $0.element.id, kind: .browser, number: $0.offset + 2)
            } ?? [])
    }

    var body: some View {
        let _ = HermPerformanceRecorder.countBody("SessionInspector")
        let _ = modelRevision
        let content = VStack(spacing: 0) {
            if showsHeader {
                inspectorHeader
            }
            sessionModePicker

            if !usesGatewayTools, selectedSection != .timeline, selectedSection != .github,
                selectedSection != .artifacts,
                !selectedSection.isOnDemand,
                selectedPlugin == nil, let workflowError = workflow.error,
                filePreview.attachmentDiff == nil
            {
                HStack(spacing: 8) {
                    DockIcon(.warning)
                        .foregroundStyle(Color.dockWarning)
                    Text(workflowError)
                        .dockFont(.metadata)
                        .foregroundStyle(Color.dockWarning)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .dockPadding(.horizontal, 16)
                .dockPadding(.vertical, 8)
                .background(Color.dockWarning.opacity(0.08))
                .overlay(alignment: .bottom) {
                    Color.dockWarning.opacity(0.25).frame(height: 0.5)
                }
            }

            ZStack {
                Group {
                    if openSections.contains(displayedSection) {
                        baseContent
                    } else if usesGatewayTools, visibleSections.isEmpty {
                        Text("Open a chat on \(model.gatewaySettings.name) to use its inspector.")
                            .dockFont(.body)
                            .foregroundStyle(Color.dockSecondaryText)
                            .dockPadding(DockSpacing.inspectorInset)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    } else {
                        SessionInspectorEmptyView(
                            entries: SessionInspectorNewTab.grid(
                                visible: visibleSections, open: openSections,
                                allowsConversation: conversationPanes != nil)
                                + closedPluginEntries,
                            onOpen: reopen, onOpenPlugin: openPlugin
                        ) { entry in conversationMenu(isCard: true) { SessionInspectorTabCard(entry: entry) } }
                    }
                }
                .opacity(showsBaseContent ? 1 : 0)
                .environment(\.dockHostVisible, hostVisible && showsBaseContent)
                .allowsHitTesting(showsBaseContent)
                if let selectedPreview {
                    Group {
                        if case .subagents(let request) = selectedPreview.content {
                            SessionSubagentJournal(model: model, request: request, botMode: botMode) {
                                workerID, rowID in
                                timelineFocus = SessionTraceFocus(workerID: workerID, rowID: rowID)
                                reopen(.timeline)
                            }
                        } else {
                            SessionDataPreviewView(
                                content: selectedPreview.content, model: model, botMode: botMode, control: control,
                                onOpenPullRequestChat: onOpenPullRequestChat)
                        }
                    }
                    .id(selectedPreview.id)
                }
                if let plugin = selectedPlugin, let desktopPluginHost, hostVisible {
                    DesktopPluginPane(
                        plugin: plugin, host: desktopPluginHost,
                        paneContext: DesktopPluginPaneContext(
                            storedSessionID: model.sessionStorageID, runtimeSessionID: model.sessionID,
                            profile: gatewayProfile ?? "default", cwd: model.sessionWorkspace?.cwd ?? "",
                            connected: gatewayConnected, awaitingResponse: model.isSending || model.status == .working)
                    )
                    .id(pluginWorkspace + ":plugin:" + plugin.id)
                }
                if hostVisible, selectedPreview == nil, let extra = extras.first(where: { $0.id == selectedExtraID }) {
                    extraContent(extra)
                        .id(extra.id)
                        .dockPadding(.horizontal, extra.kind == .browser ? 0 : DockSpacing.inspectorInset)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.dockCanvas)
        .onAppear {
            guard reopenMonitor == nil else { return }
            let reviewRouter = reviewRouter
            reopenMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard reviewRouter?.layers.isEmpty != false else { return event }
                guard event.keyCode == 17,
                    event.modifierFlags.intersection([.command, .shift, .control, .option]) == [.command, .shift],
                    !(event.window?.firstResponder is NSTextView), !(event.window?.firstResponder is TerminalView),
                    !recentClosed.isEmpty
                else { return event }
                reopenLastClosed()
                return nil
            }
        }
        .onDisappear {
            if let reopenMonitor {
                NSEvent.removeMonitor(reopenMonitor)
                self.reopenMonitor = nil
            }
        }
        .dockConfirmation(
            "Close this terminal group?",
            isPresented: Binding(get: { closingExtra != nil }, set: { if !$0 { closingExtra = nil } })
        ) {
            Button("Close terminals", role: .destructive) {
                if let extra = closingExtra { finishClosingExtra(extra) }
                closingExtra = nil
            }
            Button("Cancel", role: .cancel) { closingExtra = nil }
        } message: {
            Text("The foreground commands will stop. Other terminal groups stay open.")
        }
        .dockConfirmation("Close the terminal?", isPresented: $closingTerminal) {
            Button("Close terminals", role: .destructive) { finishClose(.terminal) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The foreground commands will stop. Other terminal groups stay open.")
        }
        .dockConfirmation(
            "Close this browser tab?",
            isPresented: Binding(get: { closingReview != nil }, set: { if !$0 { closingReview = nil } }),
            presenting: closingReview
        ) { review in
            if review.recording == nil {
                Button("Add to draft") { finishReviewClose(review, stage: true) }
                    .disabled(!review.host.reviewPins.pins.allSatisfy(\.included) || review.host.reviewPins.capturing)
            }
            Button("Discard", role: .destructive) { finishReviewClose(review, stage: false) }
            Button("Stay", role: .cancel) {}
        } message: { review in
            Text(
                review.recording == nil
                    ? "This tab has unsent pins. Stay to edit the selection."
                    : "Stay to review the local recording. Discard removes the recording and any unsent pins.")
        }
        return observeInspector(content)
    }

    private func observeInspector(_ content: some View) -> some View {
        content.onReceive(model.inspectorPresentationChanges) { _ in
            modelRevision &+= 1
        }
        .onReceive(model.$isHermesConnected.removeDuplicates()) { connected in
            gatewayConnected = connected
            if usesGatewayTools, !connected {
                checkedFolder = nil
                checkedTerminal = nil
            }
        }
        .task(id: desktopPluginHost != nil && !usesGatewayTools) {
            if desktopPluginHost != nil, !usesGatewayTools { await desktopPlugins.refresh() }
        }
        .modifier(InspectorTabSwitcher(tabs: orderedTabs, workspace: WorkspaceIdentity.session(model)))
        .task(id: hostVisible ? folderScope : nil) {
            guard let scope = folderScope, hostVisible else { return }
            let directory = try? await HermesControlRPC(client: model.controlRPCClient)
                .gatewayDirectory(path: scope.path, profileID: scope.profile)
            guard !Task.isCancelled, scope == folderScope else { return }
            checkedFolder = directory.map { (scope, $0) }
        }
        .task(id: hostVisible ? terminalScope : nil) {
            guard let scope = terminalScope, hostVisible else { return }
            let ticket = try? await HermesControlRPC(client: model.controlRPCClient).gatewayHostTerminalTicket()
            guard !Task.isCancelled, scope == terminalScope else { return }
            checkedTerminal = ticket == nil ? nil : scope
        }
        .onChange(of: visibleSections) { _, _ in
            if let selectedExtraID, !extras.contains(where: { $0.id == selectedExtraID }) { self.selectedExtraID = nil }
            if !restoringPresentation { consumeTabRequest() }
        }
        .onChange(of: selectedPreview?.id) { _, id in
            if id != nil { deselectPlugin() }
        }
        .onChange(of: availablePlugins.map(\.id)) { _, available in
            if let selected = selectedPluginIDs[pluginWorkspace], !available.contains(selected) { deselectPlugin() }
        }
        .onReceive(control.$projectFacts.dropFirst()) { _ in modelRevision &+= 1 }
        .onReceive(browsers.presentationChanges(for: hostVisible ? browserKey : nil)) { _ in
            modelRevision &+= 1
        }
        .task(id: "\(WorkspaceIdentity.session(model)):\(browserKey?.profileDirectory ?? "new")") {
            let workspace = WorkspaceIdentity.session(model)
            restoringPresentation = true
            restoredBrowserKey = nil
            closingExtra = nil
            closingTerminal = false
            closingReview = nil
            selectedExtraID = nil
            timelineFocus = nil
            let messageSelection = messageTabs.workspace(workspace).selection
            let pluginSelection = selectedPluginIDs[pluginWorkspace]
            if !usesGatewayTools, let legacy = UserDefaults.standard.string(forKey: "sessionInspector.selectedSection"),
                legacy == "Activity"
            {
                selectedSection = .timeline
            }
            let transition = model.designDrafts.transition
            let keepDesign =
                !usesGatewayTools && selectedSection == .design && showsBaseContent
                && simulatorSections.contains(Section.design.rawValue)
                && transition?.from == restoredWorkspace && transition?.to == workspace
            simulatorSections = []
            if usesGatewayTools {
                selectedSection = .files
                recentClosed = []
            }
            // Every unsaved chat shares one "new" identity, so never restore tabs into it.
            let saved = model.navigationSessionID == nil ? nil : WorkspacePresentationStore.shared.load(workspace)
            pinnedSections = Set(saved?.pinnedSections ?? [])
            closedRaw = Section.restoredClosedTabs(saved, gateway: usesGatewayTools)
            if let saved {
                if !usesGatewayTools { simulatorSections = saved.simulatorSections ?? [] }
                recentClosed = saved.recentClosed
                for id in (saved.terminalTabs ?? []).prefix(16) where !terminalExtras.contains(where: { $0.id == id }) {
                    terminalExtras.append(
                        ExtraTab(
                            id: id, kind: .terminal, number: terminalExtras.count + 2))
                }
                selectedExtraID = saved.selectedExtra.flatMap { id in
                    extras.contains(where: { $0.id == id }) ? id : nil
                }
                if let section = Section(rawValue: saved.selected) { selectedSection = section }
            }
            if let key = browserKey, let saved = WorkspacePresentationStore.shared.loadBrowser(key) {
                browserWorkspace?.restoreExtraTabs(saved.browserTabs ?? [])
                if let index = saved.selectedBrowser, let workspace = browserWorkspace,
                    workspace.extras.indices.contains(index)
                {
                    selectedExtraID = workspace.extras[index].id
                }
            }
            if !usesGatewayTools, gitHub.item(for: WorkspaceIdentity.session(model))?.reference != nil {
                reopen(.github)
            } else if selectedSection == .github {
                selectedSection = .timeline
            }
            if !usesGatewayTools, filePreview.attachmentDiff != nil {
                reopen(.diff)
            } else if selectedSection == .diff {
                selectedSection = .changes
            }
            if keepDesign { reopen(.design) }
            if keepsTalkOpen {
                if !simulatorSections.contains(Section.talk.rawValue) {
                    simulatorSections.append(Section.talk.rawValue)
                }
                selectedSection = .talk
                selectedExtraID = nil
            }
            if selectedSection.isOnDemand, !simulatorSections.contains(selectedSection.rawValue) {
                selectedSection = .timeline
            }
            if model.navigationSessionID != nil, !sessionFolderUnavailable, visibleSections.contains(.terminal) {
                migrateNestedShells()
            }
            messageTabs.select(messageSelection, in: workspace)
            if messageSelection == nil, !keepsTalkOpen, pluginSelection != nil {
                selectedPluginIDs[pluginWorkspace] = pluginSelection
                selectedExtraID = nil
            }
            // Keep the tab a fallback shows, so listing the missing one later doesn't switch to it.
            if !usesGatewayTools { selectedSection = displayedSection }
            restoredWorkspace = workspace
            restoredBrowserKey = browserKey
            restoringPresentation = false
            savePresentation()
            consumeTabRequest()
        }
        .onChange(of: shownWorkspaceSection, initial: true) { _, section in onWorkspaceSection(section) }
        // Ending voice (End voice, Hermes stop phrase) closes the Talk tab it ran in.
        .onChange(of: keepsTalkOpen) { wasOpen, keepsOpen in
            guard wasOpen, !keepsOpen, !restoringPresentation, restoredWorkspace == WorkspaceIdentity.session(model),
                openSections.contains(.talk)
            else { return }
            close(.talk)
        }
        .onChange(of: sessionRepositoryPath) { _, _ in
            if !restoringPresentation, restoredWorkspace == WorkspaceIdentity.session(model),
                model.navigationSessionID != nil, !sessionFolderUnavailable
            {
                migrateNestedShells()
                savePresentation()
            }
        }
        .onChange(of: tabRequest) { _, _ in
            if !restoringPresentation { consumeTabRequest() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .hermOpenRichTrace)) { event in
            guard !usesGatewayTools, let scope = event.object as? ProfileScopedID,
                scope
                    == ProfileScopedID(
                        profileID: model.sessionProfileID ?? model.profileScopeID,
                        resourceID: model.navigationSessionID ?? "")
            else { return }
            reopen(.timeline)
        }
        .onChange(of: selectedExtraID) { _, _ in savePresentation() }
        .onChange(of: gitHub.revision) { _, _ in
            if gitHub.item(for: WorkspaceIdentity.session(model))?.reference != nil { reopen(.github) }
        }
        .onChange(of: selectedSection) { _, _ in savePresentation() }
        .onChange(of: closedRaw) { _, _ in savePresentation() }
        .onReceive(filePreview.$attachmentDiff) { changes in
            guard !usesGatewayTools else { return }
            if changes != nil {
                attachmentDiffID = UUID()
                reopen(.diff)
            } else if selectedSection == .diff {
                reopen(.changes)
            }
        }
        .onReceive(browsers.$presentation, perform: handleBrowserPresentation)
        .onChange(of: browserKey, initial: true) { _, _ in
            if let id = selectedExtraID, !extras.contains(where: { $0.id == id }) { selectedExtraID = nil }
            if !usesGatewayTools, !openSections.contains(selectedSection), let first = openSections.first {
                selectedSection = first
            }
        }
    }

    private func handleBrowserPresentation(_ key: SessionBrowserKey?) {
        guard hostVisible, let key, key == browserKey else { return }
        reopen(.browser)
        // Published emits before assignment; consume after the request is stored.
        Task { @MainActor in
            if browsers.presentation == key { browsers.presentation = nil }
        }
    }

    @ViewBuilder
    private var baseContent: some View {
        if displayedSection == .github || displayedSection == .timeline || displayedSection == .terminal
            || displayedSection == .files || displayedSection == .browser || displayedSection == .diff
            || displayedSection == .artifacts || displayedSection == .pullRequests || displayedSection == .issues
            || displayedSection.isOnDemand
        {
            inspectorContent
                .dockPadding(
                    .horizontal,
                    displayedSection == .github || displayedSection == .browser || displayedSection == .timeline
                        || displayedSection == .pullRequests || displayedSection == .issues
                        || displayedSection == .iosSimulator || displayedSection == .androidEmulator
                        || displayedSection == .design || displayedSection == .agentScreen
                        ? 0 : DockSpacing.inspectorInset
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                inspectorContent
                    .dockPadding(.horizontal, DockSpacing.inspectorInset)
                    .dockPadding(.bottom, 12)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    @ViewBuilder
    private func extraContent(_ extra: ExtraTab) -> some View {
        if extra.kind == .browser {
            if let workspace = browserWorkspace, let browser = workspace.extras.first(where: { $0.id == extra.id }) {
                SessionBrowserView(model: model, workspace: workspace, browser: browser)
                    .id(browser.id)
            }
        } else if !model.sharesMacWorkspace && !isSSHTerminal {
            if let path = terminalPath, let gateway {
                gatewayTerminal(gateway, path: path, key: extraTerminalKey(extra))
            } else {
                unavailableSessionFolder
            }
        } else if sessionFolderUnavailable && !isSSHTerminal {
            unavailableSessionFolder
        } else {
            SessionTerminalView(
                projectPath: terminalPath ?? sessionRepositoryPath,
                recipes: matchingTerminalRecipes,
                repositoryID: matchingRepositoryID,
                repositoryFingerprint: matchingRepositoryID == nil ? nil : workflow.repositoryFingerprint,
                workspaceKey: WorkspaceIdentity.terminalSession(model) + ":extra:" + extra.id.uuidString,
                workspaceOwner: WorkspaceIdentity.terminalSession(model),
                backend: model.gatewaySettings, conversation: model,
                menuActions: previewMenuActions
            )
        }
    }

    /// Opens another Terminal/Browser; the first one reuses the built-in tab.
    private func openNew(_ kind: Section) {
        deselectPlugin()
        messageTabs.select(nil, in: WorkspaceIdentity.session(model))
        if !openSections.contains(kind) { return reopen(kind) }
        if kind == .browser {
            selectedExtraID = browserWorkspace?.addTab().id
        } else {
            let extra = ExtraTab(
                id: UUID(), kind: kind, number: terminalExtras.count + 2)
            terminalExtras.append(extra)
            selectedExtraID = extra.id
        }
        savePresentation()
    }

    private func gatewayTerminal(_ gateway: HermesGateway, path: String, key: String) -> some View {
        GatewayTerminalView(
            terminal: TerminalWorkspaceStore.shared.gatewayTerminal(
                key: key, owner: WorkspaceIdentity.terminalSession(model), gateway: gateway, cwd: path,
                profileID: model.sessionProfileID ?? model.profileScopeID),
            conversation: model
        )
        .id(key)
    }

    private func extraTerminalKey(_ extra: ExtraTab) -> String {
        WorkspaceIdentity.terminalSession(model) + ":extra:" + extra.id.uuidString + ":"
            + (terminalPath ?? sessionRepositoryPath ?? "home")
    }
    private var baseTerminalKey: String {
        WorkspaceIdentity.terminalSession(model) + ":" + (terminalPath ?? sessionRepositoryPath ?? "home")
    }
    private func migrateNestedShells() {
        let identity = WorkspaceIdentity.terminalSession(model)
        let path = terminalPath ?? sessionRepositoryPath ?? "home"
        let keys = [baseTerminalKey] + terminalExtras.map(extraTerminalKey)
        for key in keys {
            let ids = TerminalWorkspaceStore.shared.separateShells(
                key: key, owner: identity, backend: model.gatewaySettings
            ) {
                identity + ":extra:" + $0.uuidString + ":" + path
            }
            for id in ids {
                terminalExtras.append(
                    ExtraTab(
                        id: id, kind: .terminal, number: terminalExtras.count + 2))
            }
        }
    }
    private func hasRunningCommand(_ key: String) -> Bool {
        TerminalWorkspaceStore.shared.existingWorkspace(key: key)?.sessions.contains {
            $0.hasForegroundJob
        } == true
    }
    private func protectReview(_ extra: ExtraTab?) -> Bool {
        guard let workspace = browserWorkspace else { return false }
        let host: any BrowserReviewHost
        var recording: BrowserRecording?
        if let extra {
            guard let browser = workspace.extras.first(where: { $0.id == extra.id }) else { return false }
            host = browser
            browser.recording.stop()
            if browser.recording.hasContent { recording = browser.recording }
        } else if workspace.agent.isActive {
            host = workspace.agent
        } else {
            host = workspace.primary
        }
        let pins = host.reviewPins
        guard recording != nil || (pins.owner?.key == workspace.key && (pins.capturing || !pins.pins.isEmpty))
        else { return false }
        closingReview = ClosingReview(
            tab: extra, key: workspace.key, host: host, page: pins.pageID, recording: recording)
        return true
    }

    private func finishReviewClose(_ review: ClosingReview, stage: Bool) {
        guard browserKey == review.key, review.host.reviewPins.pageID == review.page else { return }
        if stage {
            guard review.host.stageReview(in: model) else { return }
        } else {
            review.recording?.remove()
            review.host.reviewPins.reset()
            review.host.annotating = false
            review.host.applyAnnotating()
        }
        if let tab = review.tab { finishClosingExtra(tab) } else { finishClose(.browser) }
    }

    private func closeExtra(_ extra: ExtraTab) {
        if extra.kind == .browser, protectReview(extra) { return }
        if extra.kind == .terminal, hasRunningCommand(extraTerminalKey(extra)) {
            closingExtra = extra
            return
        }
        finishClosingExtra(extra)
    }
    private func finishClosingExtra(_ extra: ExtraTab) {
        let browser = browserWorkspace?.extras.first(where: { $0.id == extra.id })
        let reference = ClosedInspectorReference(
            kind: extra.kind.rawValue, id: extra.kind == .terminal ? extra.id : nil,
            url: browser.flatMap { WorkspacePresentationStore.restorableBrowserURL($0.currentURL ?? $0.address) })
        if let data = try? JSONEncoder().encode(reference), let text = String(data: data, encoding: .utf8) {
            recentClosed.append(text)
        }
        if extra.kind == .browser {
            browserWorkspace?.closeTab(extra.id)
        } else {
            TerminalWorkspaceStore.shared.closeWorkspace(key: extraTerminalKey(extra))
            terminalExtras.removeAll { $0.id == extra.id }
        }
        if selectedExtraID == extra.id {
            selectedExtraID = nil
            selectRemainingTab()
        }
        savePresentation()
    }
    private func reopenLastClosed() {
        guard let raw = recentClosed.popLast() else { return }
        deselectPlugin()
        if let section = Section(rawValue: raw) {
            reopen(section)
        } else if let data = raw.data(using: .utf8),
            let reference = try? JSONDecoder().decode(ClosedInspectorReference.self, from: data),
            let kind = Section(rawValue: reference.kind)
        {
            if kind == .terminal, visibleSections.contains(.terminal), let id = reference.id {
                terminalExtras.append(
                    ExtraTab(
                        id: id, kind: .terminal, number: terminalExtras.count + 2))
                selectedExtraID = id
            } else if kind == .browser, let workspace = browserWorkspace {
                let tab = workspace.addTab()
                if let address = reference.url, let safe = WorkspacePresentationStore.restorableBrowserURL(address),
                    let url = URL(string: safe)
                {
                    tab.open(url)
                }
                selectedExtraID = tab.id
            }
        }
        savePresentation()
    }

    // Keep Source Control reachable while its repository snapshot loads or refreshes.
    private var visibleSections: [Section] {
        if usesGatewayTools {
            return Section.gatewaySections(
                hasSession: model.navigationSessionID != nil, files: gatewayDirectory != nil,
                terminal: isSSHTerminal || model.sharesMacWorkspace
                    || (folderScope != nil && terminalScope.map { $0 == checkedTerminal } == true),
                screen: model.gateway?.desktopBase != nil && model.workflowSession != nil)
                + (model.secondaryGatewaySettings == nil ? [.workflows] : [])
        }
        // Source Control needs the session's linked project, like Pull Requests and Issues.
        return Section.allCases.filter {
            ($0 != .agentScreen || simulatorSections.contains(Section.agentScreen.rawValue))
                && !$0.isWorkspace && $0 != .diff && $0 != .github && ($0 != .changes || sessionProjectIsBound)
        }
            + workspaceSections
            + (filePreview.attachmentDiff == nil ? [] : [.diff])
            + (gitHub.item(for: WorkspaceIdentity.session(model))?.reference == nil ? [] : [.github])
    }

    private var shownWorkspaceSection: Section? {
        let shown =
            hostVisible && displayedSection.isWorkspace && openSections.contains(displayedSection)
            && showsBaseContent
        return shown ? displayedSection : nil
    }

    private var isBrowserOpenHere: Bool { browserKey?.isOpen(in: browserSessionsRaw) ?? false }

    private func setBrowserOpenHere(_ open: Bool) {
        guard let browserKey else { return }
        browserSessionsRaw = browserKey.settingOpen(open, in: browserSessionsRaw)
    }

    /// Tabs the user hasn't closed; closed ones come back through the + menu.
    /// Browser follows this session's own open state instead of the shared list.
    private var openSections: [Section] {
        // Switching sessions must not mount the previous gateway chat's tools.
        if usesGatewayTools, restoredWorkspace != WorkspaceIdentity.session(model) { return [] }
        return Section.open(
            visible: visibleSections, closed: closedRaw, browserOpen: isBrowserOpenHere,
            simulators: simulatorSections)
    }

    private func savePresentation() {
        guard !restoringPresentation, restoredWorkspace == WorkspaceIdentity.session(model),
            model.navigationSessionID != nil,
            usesGatewayTools || WorkspacePresentationStore.browserRestored(restoredBrowserKey, current: browserKey)
        else { return }
        let browserTabs = browserWorkspace?.extras.compactMap { tab in
            WorkspacePresentationStore.restorableBrowserURL(tab.currentURL ?? tab.address).map { (tab.id, $0) }
        }
        if let key = browserKey, let browserTabs {
            var browser = WorkspacePresentationStore.shared.loadBrowser(key) ?? InspectorPresentation()
            browser.browserTabs = browserTabs.map { $0.1 }
            browser.selectedBrowser = browserTabs.firstIndex(where: { $0.0 == selectedExtraID })
            WorkspacePresentationStore.shared.saveBrowser(browser, for: key)
        }
        let previous = WorkspacePresentationStore.shared.load(WorkspaceIdentity.session(model))
        WorkspacePresentationStore.shared.save(
            InspectorPresentation(
                selected: selectedSection.rawValue, closed: closedRaw,
                recentClosed: Array(recentClosed.suffix(20)),
                browserURL: previous?.browserURL,
                terminalTabs: terminalExtras.map(\.id),
                browserTabs: previous?.browserTabs,
                selectedExtra: selectedExtraID,
                selectedBrowser: previous?.selectedBrowser,
                simulatorSections: simulatorSections.filter {
                    $0 != Section.talk.rawValue && $0 != Section.agentScreen.rawValue
                },
                browserOwner: previous?.browserOwner, pinnedSections: pinnedSections.sorted()),
            identity: WorkspaceIdentity.session(model))
    }

    private func close(_ section: Section) {
        guard !pinnedSections.contains("section:" + section.rawValue) else { return }
        if section == .browser, protectReview(nil) { return }
        if section == .terminal, hasRunningCommand(baseTerminalKey) {
            closingTerminal = true
            return
        }
        finishClose(section)
    }

    /// Closed tabs stop their work: shells exit and the browser pages unload.
    private func finishClose(_ section: Section) {
        simulatorSections.removeAll { $0 == section.rawValue }
        if section != .diff { recentClosed.append(section.rawValue) }
        if section == .diff { filePreview.attachmentDiff = nil }
        if section == .terminal { TerminalWorkspaceStore.shared.closeWorkspace(key: baseTerminalKey) }
        if section == .iosSimulator || section == .androidEmulator {
            SessionSimulatorView.close(
                section == .iosSimulator ? .ios : .android, sessionKey: WorkspaceIdentity.session(model))
        }
        if section == .browser {
            browserWorkspace?.suspend()
            setBrowserOpenHere(false)
        } else {
            closedRaw += "|" + section.rawValue
        }
        if selectedSection == section, showsBaseContent { selectRemainingTab() }
    }

    private func selectRemainingTab() {
        if let next = openSections.first {
            selectedSection = next
        } else if let extra = extras.first {
            selectedExtraID = extra.id
        } else if let plugin = openPlugins.first {
            openPlugin(plugin.id)
        } else if selectedPreview == nil {
            let workspace = WorkspaceIdentity.session(model)
            messageTabs.select(messageTabs.workspace(workspace).tabs.first?.id, in: workspace)
        }
    }

    private func reopen(_ section: Section) {
        guard !usesGatewayTools || visibleSections.contains(section) else { return }
        deselectPlugin()
        messageTabs.select(nil, in: WorkspaceIdentity.session(model))
        if section.isOnDemand, !simulatorSections.contains(section.rawValue) {
            simulatorSections.append(section.rawValue)
        }
        if section == .browser { setBrowserOpenHere(true) }
        closedRaw = closedRaw.split(separator: "|").filter { $0 != section.rawValue }.joined(separator: "|")
        selectedSection = section
        selectedExtraID = nil
    }

    private func consumeTabRequest() {
        guard let request = tabRequest, request.session == restoredWorkspace,
            request.applies(
                to: WorkspaceIdentity.session(model), available: usesGatewayTools ? visibleSections : Section.allCases)
        else { return }
        tabRequest = nil
        if request.section == .browser,
            let id = request.browserTabID, browserWorkspace?.extras.contains(where: { $0.id == id }) == true
        {
            // Selecting an independent preview must not also open a blank primary browser.
            deselectPlugin()
            messageTabs.select(nil, in: request.session)
            selectedExtraID = id
            savePresentation()
            return
        }
        reopen(request.section)
        if request.section == .terminal, let id = request.terminalTabID {
            if !terminalExtras.contains(where: { $0.id == id }) {
                terminalExtras.append(
                    ExtraTab(
                        id: id, kind: .terminal, number: terminalExtras.count + 2))
            }
            selectedExtraID = id
            savePresentation()
        }
    }

    private func openAddress(_ address: URL) {
        guard let browserWorkspace else { return }
        isShowingNewTab = false
        reopen(.browser)
        selectedExtraID = browserWorkspace.openLink(address)
    }

    private func toolPicker(_ entries: [SessionInspectorNewTab]) -> some View {
        let prefs = (try? JSONDecoder().decode(ToolOrder.self, from: toolData)) ?? ToolOrder()
        let ids = entries.map(\.toolKey)
        let ordered = prefs.sorted(ids, reveal: managingTools || !toolQuery.isEmpty)
        let address = visibleSections.contains(.browser) && !managingTools ? InspectorAddress.parse(toolQuery) : nil
        let tabs = orderedTabs.filter { toolQuery.isEmpty || $0.title.localizedCaseInsensitiveContains(toolQuery) }
            .sorted {
                $0.title.localizedCaseInsensitiveCompare(toolQuery) == .orderedSame
                    && $1.title.localizedCaseInsensitiveCompare(toolQuery) != .orderedSame
            }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                DockSearchField(
                    placeholder: "Search tabs and tools", text: $toolQuery, focus: $searchingTools,
                    onEscape: { isShowingNewTab = false }
                )
                .onAppear { searchingTools = true }
                .onSubmit {
                    guard !managingTools else { return }
                    if let address {
                        openAddress(address)
                    } else if let tab = tabs.first {
                        isShowingNewTab = false
                        tab.select()
                    } else if !toolQuery.isEmpty,
                        let entry = ordered.compactMap({ key in
                            entries.first { $0.toolKey == key && $0.title.localizedCaseInsensitiveContains(toolQuery) }
                        }).first
                    {
                        switch entry {
                        case .section(let section):
                            if entry.opensAdditionalInstance { openNew(section) } else { reopen(section) }
                        case .plugin(let id, _, _): openPlugin(id)
                        case .reopenClosed: reopenLastClosed()
                        case .conversation: return
                        }
                        isShowingNewTab = false
                    }
                }
                Button(managingTools ? "Done" : "Edit") { managingTools.toggle() }.buttonStyle(.dockSecondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if let address {
                        newTabRow(
                            toolQuery.trimmingCharacters(in: .whitespaces).hasPrefix("?")
                                ? "Search Google" : "Open in browser", icon: Section.browser.icon
                        ) { openAddress(address) }
                    }
                    if !managingTools && !tabs.isEmpty {
                        Text("Switch to tab").dockFont(.metadata).foregroundStyle(Color.dockSecondaryText)
                        ForEach(tabs) { tab in newTabRow(tab.title, icon: tab.icon, action: tab.select) }
                    }
                    ForEach(ordered, id: \.self) { key in
                        if let entry = entries.first(where: { $0.toolKey == key }),
                            toolQuery.isEmpty || entry.title.localizedCaseInsensitiveContains(toolQuery)
                        {
                            HStack(spacing: 4) {
                                if prefs.favorites.contains(key) { DockIcon(.pushPin, size: 12, color: .dockAccent) }
                                toolEntry(entry)
                                if managingTools { toolOptions(key, prefs, ordered) }
                            }
                        }
                    }
                }
            }.frame(maxHeight: 380)
        }
    }

    private func toolOptions(_ key: String, _ prefs: ToolOrder, _ keys: [String]) -> some View {
        func update(_ change: (inout ToolOrder) -> Void) {
            var copy = prefs
            change(&copy)
            if let data = try? JSONEncoder().encode(copy) { toolData = data }
        }
        let pinned = prefs.favorites.contains(key)
        let hidden = prefs.hidden.contains(key)
        return DockMenu {
            Button(pinned ? "Unfavorite" : "Favorite", icon: .star) {
                update { if pinned { $0.favorites.removeAll { $0 == key } } else { $0.favorites.append(key) } }
            }
            Button(hidden ? "Show" : "Hide", icon: hidden ? .eye : .eyeSlash) {
                update { if hidden { $0.hidden.removeAll { $0 == key } } else { $0.hidden.append(key) } }
            }
            if let index = keys.firstIndex(of: key) {
                ForEach([-1, 1], id: \.self) { delta in
                    if keys.indices.contains(index + delta), prefs.favorites.contains(keys[index + delta]) == pinned {
                        Button(delta < 0 ? "Move up" : "Move down", icon: delta < 0 ? .arrowUp : .arrowDown) {
                            update { copy in
                                copy.order = keys + prefs.order.filter { !keys.contains($0) }
                                copy.order.swapAt(index, index + delta)
                            }
                        }
                    }
                }
            }
        } label: {
            Text(hidden ? "Hidden" : "•••").dockFont(.metadata)
        }.accessibilityLabel("Customize tool")
    }

    @ViewBuilder private func toolEntry(_ entry: SessionInspectorNewTab) -> some View {
        switch entry {
        case .reopenClosed:
            newTabRow(entry.title, icon: entry.icon) { reopenLastClosed() }
        case .conversation:
            conversationMenu { newTabLabel(entry.title, icon: entry.icon, hasSubmenu: true) }
        case .plugin(let id, let name, let codicon):
            newTabRow(name, icon: entry.icon, codicon: codicon) { openPlugin(id) }
        case .section(let section):
            let title = entry.opensAdditionalInstance ? "New \(entry.title)" : sectionTitle(section)
            newTabRow(title, icon: entry.icon) {
                if entry.opensAdditionalInstance { openNew(section) } else { reopen(section) }
            }
        }
    }

    private var newTabMenu: some View {
        let entries =
            SessionInspectorNewTab.menu(
                visible: visibleSections, open: openSections, canReopen: !usesGatewayTools && !recentClosed.isEmpty,
                allowsConversation: conversationPanes != nil)
            + closedPluginEntries
        return Button {
            toolOrigin.capture()
            isShowingNewTab.toggle()
        } label: {
            DockIcon(.plus, size: 14, color: Color.dockPrimaryText)
                .frame(width: 28, height: 28)
                .background(isShowingNewTab ? Color.dockSurface2 : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: DockLayout.controlRadius - 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("New tab")
        .accessibilityLabel("New tab")
        .dockPopover(isPresented: $isShowingNewTab, arrowEdge: .bottom) {
            toolPicker(entries)
                .dockPadding(6)
                .frame(width: 300)
                .onDisappear {
                    managingTools = false
                    toolQuery = ""
                    toolOrigin.restore()
                }
        }
    }

    @ViewBuilder
    private func conversationMenu<Label: View>(isCard: Bool = false, @ViewBuilder label: @escaping () -> Label)
        -> some View
    {
        if let conversationPanes {
            RecentSessionBots(
                model: conversationPanes.owner(
                    of: QuickDestination(
                        gatewayID: model.secondaryGatewaySettings?.id)) ?? model, roster: botMode.bots
            ) { sessionBots, sessionsByBot in
                SessionInspectorConversationMenu(
                    isCard: isCard,
                    bots: botMode.bots.filter {
                        !$0.isHidden && $0.chat != nil && $0.chat?.sessionID != model.navigationSessionID
                    },
                    botAvatars: botMode.avatarImages,
                    sessions: model.sessions.filter { !$0.isHidden && $0.id != model.navigationSessionID },
                    sessionBots: sessionBots, sessionsByBot: sessionsByBot,
                    gatewayID: model.secondaryGatewaySettings?.id,
                    onOpen: { drag in
                        onOpenConversation(drag)
                        isShowingNewTab = false
                        onToggle?()
                    },
                    label: label)
            }
        }
    }

    private func newTabRow(_ title: String, icon: Ph, codicon: String? = nil, action: @escaping () -> Void) -> some View
    {
        Button {
            isShowingNewTab = false
            action()
        } label: {
            newTabLabel(title, icon: icon, codicon: codicon)
        }
        .buttonStyle(.dockHover)
    }

    private func newTabLabel(_ title: String, icon: Ph, hasSubmenu: Bool = false, codicon: String? = nil) -> some View {
        HStack(spacing: 8) {
            DesktopPluginTabIcon(codicon: codicon, fallback: icon, size: 14, color: .dockSecondaryText)
            Text(title).dockFont(.body, weight: .medium)
            Spacer(minLength: 0)
            if hasSubmenu {
                DockIcon(.caretRight, size: 10, color: .dockSecondaryText).accessibilityHidden(true)
            }
        }
        .dockPadding(.horizontal, 8)
        .frame(height: 28)
        .contentShape(Rectangle())
    }

    private var sessionModePicker: some View {
        HStack(spacing: 0) {
            if let titleRowLeading { titleRowLeading }
            SessionInspectorTabStrip(
                tabs: orderedTabs, workspace: WorkspaceIdentity.session(model),
                reorder: { moveTab($0, to: $1) })
            if !visibleSections.isEmpty || conversationPanes != nil || !availablePlugins.isEmpty { newTabMenu }
            if let onMaximize {
                DockIconButton(
                    icon: isMaximized ? .arrowsIn : .arrowsOut,
                    label: isMaximized ? "Restore chat" : "Maximize workspace",
                    help: isMaximized
                        ? "Return to the chat beside the workspace" : "Cover the chat with the workspace",
                    hasBackground: false, size: 28, action: onMaximize
                )
                .dockPadding(.leading, 4)
            }
            if let onToggle, !isMaximized {
                DockSidebarToggle(isCollapsed: false, edge: .trailing, action: onToggle)
                    .dockPadding(.horizontal, 8)
            } else if isMaximized {
                Spacer().frame(width: 8)
            }
        }
        .dockPadding(
            .leading, titleRowLeading == nil ? 0 : usesWindowChrome ? DockWindowChrome.sidebarToggleLeading : 12
        )
        .frame(height: headerHeight)
        // In the unified window title row, match the conversation header's toolbar color.
        .dockShellChrome(usesWindowChrome)
        .overlay(alignment: .bottom) { Color.dockBorder.frame(height: DockLayout.paneDivider) }
    }

    private func sectionTitle(_ section: Section) -> String {
        if section == .browser { return browserWorkspace?.tabTitle() ?? section.navigationTitle }
        guard section == .github else { return section.navigationTitle }
        return gitHub.item(for: WorkspaceIdentity.session(model))?.reference?.kind == .issue ? "Issue" : "Pull Request"
    }

    private var orderedTabs: [SessionInspectorTabItem] {
        let workspace = WorkspaceIdentity.session(model)
        let tabs =
            openSections.map(sectionTab) + extras.map(extraTab)
            + visiblePreviews.map(messageTab) + openPlugins.map(pluginTab)
        let ids = tabOrder.ordered(tabs.map(\.id), in: workspace)
        let eligible = bulkClosableIDs
        return ids.compactMap { id -> SessionInspectorTabItem? in
            guard var tab = tabs.first(where: { $0.id == id }) else { return nil }
            if id.hasPrefix("section:"), id != "section:" + Section.diff.rawValue {
                tab.pinned = pinnedSections.contains(id)
                tab.togglePin = {
                    guard WorkspaceIdentity.session(model) == workspace else { return }
                    if !pinnedSections.insert(id).inserted { pinnedSections.remove(id) }
                    savePresentation()
                }
                if tab.pinned { tab.close = nil }
            }
            for range in TabCloseRange.allCases {
                let targets = range.targets(ids, anchor: id, eligible: eligible)
                guard !targets.isEmpty else { continue }
                tab.bulkActions[range] = {
                    guard WorkspaceIdentity.session(model) == workspace else { return }
                    let current = orderedTabs
                    guard let anchor = current.first(where: { $0.id == id }) else { return }
                    let safe = bulkClosableIDs.intersection(targets)
                    let previous = current.first(where: \.isSelected)
                    for item in current where safe.contains(item.id) { item.close?() }
                    if let previous, safe.contains(previous.id) { anchor.select() }
                }
            }
            return tab
        }
    }

    // Only pure read-only sections. Never stop a shell, dismiss a chat or unload a browser.
    private var bulkClosableIDs: Set<String> {
        let safe: [Section] = [.timeline, .artifacts]
        var ids = Set(openSections.filter { safe.contains($0) }.map { "section:" + $0.rawValue })
        for preview in visiblePreviews {
            switch preview.content {
            case .message, .dispatch: ids.insert("preview:" + preview.id.uuidString)
            default: break
            }
        }
        return ids.subtracting(pinnedSections)
    }

    private func moveTab(_ drag: SessionInspectorTabDrag, to target: String) -> Bool {
        withAnimation(reduceMotion ? nil : .dockEase(duration: 0.16)) {
            tabOrder.move(
                drag, to: target, available: orderedTabs.map(\.id), in: WorkspaceIdentity.session(model))
        }
    }

    private func openPlugin(_ id: String) {
        guard availablePlugins.contains(where: { $0.id == id }) else { return }
        let workspace = pluginWorkspace
        if openPluginIDs[workspace]?.contains(id) != true { openPluginIDs[workspace, default: []].append(id) }
        messageTabs.select(nil, in: WorkspaceIdentity.session(model))
        selectedExtraID = nil
        selectedPluginIDs[workspace] = id
    }

    private func deselectPlugin() {
        selectedPluginIDs[pluginWorkspace] = nil
    }

    private func pluginTab(_ plugin: HermesDesktopPlugin) -> SessionInspectorTabItem {
        SessionInspectorTabItem(
            id: "plugin:" + plugin.id, title: plugin.name, icon: .puzzlePiece,
            isSelected: selectedPlugin?.id == plugin.id, select: { openPlugin(plugin.id) },
            close: {
                let workspace = pluginWorkspace
                openPluginIDs[workspace]?.removeAll { $0 == plugin.id }
                if selectedPluginIDs[workspace] == plugin.id {
                    deselectPlugin()
                    if !openSections.contains(selectedSection) { selectRemainingTab() }
                }
            }, pluginCodicon: plugin.codicon)
    }

    private func miniature(_ section: Section) -> InspectorMiniature {
        guard hostVisible else { return .concealed }
        switch section {
        case .timeline: return .timeline([])
        case .changes:
            guard matchingRepositoryID != nil, let changes = workflow.changes else { return .concealed }
            return .changes(staged: changes.stagedCount, total: changes.files.count)
        case .github:
            guard let item = gitHub.item(for: WorkspaceIdentity.session(model))?.reference else { return .concealed }
            return .reference(item.title)
        default: return .concealed
        }
    }

    private func sectionTab(_ section: Section) -> SessionInspectorTabItem {
        SessionInspectorTabItem(
            id: "section:" + section.rawValue, title: sectionTitle(section),
            icon: section == .browser ? browserWorkspace?.primaryTabIcon ?? section.icon : section.icon,
            isSelected: displayedSection == section && showsBaseContent,
            select: {
                withAnimation(reduceMotion ? nil : .dockEase(duration: 0.16)) {
                    messageTabs.select(nil, in: WorkspaceIdentity.session(model))
                    deselectPlugin()
                    selectedSection = section
                    selectedExtraID = nil
                }
            }, close: { close(section) }, miniature: miniature(section), safeTitle: section.navigationTitle,
            timelineModel: hostVisible && section == .timeline ? model : nil)
    }

    private func extraTab(_ extra: ExtraTab) -> SessionInspectorTabItem {
        let fallback = "\(extra.kind.navigationTitle) \(extra.number)"
        let title =
            extra.kind == .browser
            ? browserWorkspace?.tabTitle(for: extra.id, fallback: fallback) ?? fallback : fallback
        return SessionInspectorTabItem(
            id: "extra:" + extra.id.uuidString, title: title,
            icon: extra.kind.icon, isSelected: selectedExtraID == extra.id && selectedPreview == nil,
            select: {
                withAnimation(reduceMotion ? nil : .dockEase(duration: 0.16)) {
                    messageTabs.select(nil, in: WorkspaceIdentity.session(model))
                    deselectPlugin()
                    selectedExtraID = extra.id
                }
            }, close: { closeExtra(extra) }, miniature: .concealed, safeTitle: fallback)
    }

    private var visiblePreviews: [SessionPreviewTab] {
        let tabs = messageTabs.workspace(WorkspaceIdentity.session(model)).tabs
        guard usesGatewayTools else { return tabs }
        return tabs.filter { preview in
            switch preview.content {
            case .file: gatewayDirectory != nil
            case .pullRequest: model.sharesMacWorkspace
            default: true
            }
        }
    }

    private var selectedPreview: SessionPreviewTab? {
        let workspace = messageTabs.workspace(WorkspaceIdentity.session(model))
        return visiblePreviews.first { $0.id == workspace.selection }
    }

    private func messageTab(_ message: SessionPreviewTab) -> SessionInspectorTabItem {
        let workspace = WorkspaceIdentity.session(model)
        let chat: InspectorChat? = if case .chat(let chat) = message.content { chat } else { nil }
        return SessionInspectorTabItem(
            id: "preview:" + message.id.uuidString, title: message.content.title, icon: message.content.icon,
            isSelected: messageTabs.workspace(workspace).selection == message.id,
            select: {
                deselectPlugin()
                messageTabs.select(message.id, in: workspace)
            },
            close: { messageTabs.close(message.id, in: workspace) },
            profileID: chat?.destination.profileID, gatewayID: chat?.destination.gatewayID,
            fileName: message.content.fileName, bots: chat?.bots, miniature: .concealed)
    }

    private var inspectorHeader: some View {
        HStack(alignment: .center, spacing: 9) {
            DockIcon(.chats)
                .dockFont(.navigation, weight: .semibold)
                .foregroundStyle(Color.dockAccent)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.currentSessionTitle ?? "Untitled session")
                    .dockFont(.navigation, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                    .lineLimit(1)
                if let sessionProjectName {
                    DockIconLabel(sessionProjectName, icon: .folder)
                        .dockFont(.compactStatus, weight: .medium)
                        .foregroundStyle(Color.dockMetadataText)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Text(model.status.title.uppercased())
                .dockFont(.compactStatus, weight: .semibold)
                .foregroundStyle(model.status == .working ? DockStatusTone.working.color : Color.dockSecondaryText)
        }
        .dockPadding(.horizontal, 16)
        .frame(height: sessionProjectName == nil ? 50 : 58)
        .overlay(alignment: .bottom) { Color.dockBorder.frame(height: DockLayout.paneDivider) }
    }

    private var sessionProjectName: String? {
        guard sessionProjectIsBound,
            let sessionRepositoryPath,
            !sessionRepositoryPath.isEmpty
        else { return nil }
        let name = URL(fileURLWithPath: sessionRepositoryPath).lastPathComponent
        return name.isEmpty ? nil : name
    }

    @ViewBuilder
    private var inspectorContent: some View {
        switch displayedSection {
        case .talk, .pullRequests, .issues:
            workspaceContent(displayedSection)
        case .agentScreen:
            if hostVisible, showsBaseContent, openSections.contains(.agentScreen), let gateway = model.gateway,
                let session = model.workflowSession
            {
                let profile = session.profileID ?? model.profileScopeID ?? "default"
                AgentScreenPanel(gateway: gateway, profile: profile, identity: gateway.connectionIdentity)
                    .id([WorkspaceIdentity.session(model), profile, gateway.connectionIdentity.uuidString])
            }
        case .iosSimulator, .androidEmulator:
            SessionSimulatorView(
                platform: displayedSection == .iosSimulator ? .ios : .android,
                sessionKey: WorkspaceIdentity.session(model),
                isActive: hostVisible && showsBaseContent
            )
            .id(WorkspaceIdentity.session(model) + displayedSection.rawValue)
        case .github:
            if let item = gitHub.item(for: WorkspaceIdentity.session(model)), let reference = item.reference {
                if reference.kind == .pullRequest {
                    PullRequestDetailView(
                        center: item.pullRequests, onOpenChat: onOpenPullRequestChat, isInspector: true)
                } else {
                    IssueDetailView(center: item.issues, onOpenChat: onOpenIssueChat, isInspector: true)
                }
            }
        case .design:
            if let owner = DesignOwner(model) {
                DesignInspector(model: model, owner: owner, visible: hostVisible && showsBaseContent)
                    .id(owner)
            } else {
                Text("Design is available in local chats.").dockFont(.body).foregroundStyle(Color.dockSecondaryText)
            }
        case .workflows:
            ChatWorkflowInspector(model: model, control: control, botMode: botMode, openBoard: openWorkflowBoard)
                .id(WorkspaceIdentity.session(model))
        case .artifacts:
            ArtifactsInspectorView(
                model: model, presentation: .page,
                sessionScope: ProfileScopedID(
                    profileID: model.sessionProfileID ?? model.profileScopeID,
                    resourceID: model.navigationSessionID ?? ""),
                contentHorizontalPadding: 0
            )
            .id(WorkspaceIdentity.session(model))
        case .timeline:
            SessionTraceView(model: model, isVisible: showsBaseContent, focus: $timelineFocus)
                .equatable()
                .id(WorkspaceIdentity.session(model))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .files:
            if usesGatewayTools, let scope = folderScope, let directory = gatewayDirectory {
                SessionFilesView(
                    projectPath: scope.path, onRefresh: {},
                    gateway: .init(
                        client: model.controlRPCClient, profile: scope.profile,
                        workspace: WorkspaceIdentity.session(model), directory: directory)
                )
                .id(scope.path + WorkspaceIdentity.session(model))
            } else if sessionFolderUnavailable {
                unavailableSessionFolder
            } else {
                SessionFilesView(
                    projectPath: sessionRepositoryPath,
                    onRefresh: { await workflow.refresh(preferences: preferences, control: control) },
                    previewWorkspace: WorkspaceIdentity.session(model)
                )
                .id((sessionRepositoryPath ?? "") + WorkspaceIdentity.session(model))
            }
        case .diff:
            if let changes = filePreview.attachmentDiff {
                SessionAttachmentDiffTab(changes: changes)
                    .id(attachmentDiffID)
            }
        case .changes:
            if sessionFolderUnavailable {
                unavailableSessionFolder
            } else {
                RepositoryChangesBrowser(
                    model: model,
                    sessionIdentity: WorkspaceIdentity.session(model),
                    workflow: workflow,
                    projectPath: sessionRepositoryPath,
                    onRefresh: { await workflow.refresh(preferences: preferences, control: control) },
                    isInspector: true,
                    showsBranch: false
                )
            }
        case .terminal:
            let active = hostVisible && showsBaseContent
            if !model.sharesMacWorkspace && !isSSHTerminal {
                if active, let gateway, let path = terminalPath {
                    gatewayTerminal(gateway, path: path, key: baseTerminalKey)
                } else if active {
                    unavailableSessionFolder
                }
            } else if active, sessionFolderUnavailable && !isSSHTerminal {
                unavailableSessionFolder
            } else if active {
                SessionTerminalView(
                    projectPath: terminalPath ?? sessionRepositoryPath,
                    recipes: matchingTerminalRecipes,
                    repositoryID: matchingRepositoryID,
                    repositoryFingerprint: matchingRepositoryID == nil ? nil : workflow.repositoryFingerprint,
                    workspaceKey: WorkspaceIdentity.terminalSession(model),
                    workspaceOwner: WorkspaceIdentity.terminalSession(model),
                    backend: model.gatewaySettings, conversation: model,
                    menuActions: previewMenuActions
                )
            }
        case .browser:
            if hostVisible, showsBaseContent, let workspace = browserWorkspace {
                SessionBrowserView(model: model, workspace: workspace)
                    .id(workspace.primary.id)
            }
        }
    }

    private func inspectorLabel(_ text: String) -> some View {
        Text(text)
            .dockFont(.metadata, weight: .semibold)
            .tracking(0.8)
            .foregroundStyle(Color.dockSecondaryText)
    }

    /// Renders repository telemetry without duplicating the model selector from the composer.
    private func sessionTelemetryStrip(focus: SessionNavFocus) -> some View {
        struct TelemetryItem: Identifiable {
            let id: String
            let icon: Ph
            let label: String
            let value: String
        }

        let items: [TelemetryItem] = [
            focus.branch.map { TelemetryItem(id: "branch", icon: .gitBranch, label: "BRANCH", value: $0) },
            focus.contextPercent.map {
                TelemetryItem(id: "context", icon: .chartBar, label: "CONTEXT", value: "\(Int($0.rounded()))%")
            },
            focus.changedFiles.map {
                TelemetryItem(id: "files", icon: .fileText, label: "CHANGED", value: "\($0) files")
            },
        ].compactMap { $0 }

        return Group {
            if !items.isEmpty {
                HStack(spacing: 0) {
                    if let branch = items.first(where: { $0.id == "branch" }), workflow.repository.isGitRepository {
                        DockMenu {
                            ForEach(workflow.branches, id: \.self) { branchName in
                                Button {
                                    isSwitchingBranch = true
                                    Task {
                                        _ = await workflow.switchBranch(
                                            branchName, preferences: preferences, control: control)
                                        isSwitchingBranch = false
                                    }
                                } label: {
                                    if branchName == workflow.repository.branch {
                                        DockIconLabel(branchName, icon: .check)
                                    } else {
                                        Text(branchName)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                DockIcon(isSwitchingBranch ? .arrowsClockwise : branch.icon)
                                    .dockFont(.metadata)
                                    .foregroundStyle(Color.dockAccent)
                                Text(branch.value)
                                    .dockFont(.body, weight: .semibold, design: .monospaced)
                                    .foregroundStyle(Color.dockPrimaryText)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                DockIcon(.caretDown)
                                    .dockFont(size: 8, weight: .bold)
                                    .foregroundStyle(Color.dockSecondaryText)
                            }
                            .dockHoverInset()
                        }
                        .buttonStyle(.dockHover)
                        .dockEdgeAligned()
                        .disabled(isSwitchingBranch || workflow.branches.isEmpty)
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if items.contains(where: { $0.id != "branch" }) {
                            Divider()
                                .frame(height: 24)
                                .dockPadding(.horizontal, 10)
                        }
                    }

                    ForEach(items.filter { $0.id != "branch" }) { item in
                        HStack(spacing: 6) {
                            DockIcon(item.icon)
                                .dockFont(.metadata)
                                .foregroundStyle(Color.dockAccent)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.label)
                                    .dockFont(.metadata, weight: .semibold, design: .monospaced)
                                    .foregroundStyle(Color.dockSecondaryText)
                                Text(item.value)
                                    .dockFont(.metadata, weight: .medium)
                                    .foregroundStyle(Color.dockPrimaryText)
                                    .lineLimit(1)
                            }
                            if item.id != items.filter({ $0.id != "branch" }).last?.id {
                                Divider()
                                    .frame(height: 24)
                                    .dockPadding(.horizontal, 10)
                            }
                        }
                    }
                }
                .dockPadding(10)
                .dockGlassPane()
            }
        }
    }

    /// Renders pre-flight readiness checks for repository cleanliness and model configuration.
    private func sessionReadinessCard(readiness: ReadinessSummary) -> some View {
        let color: SwiftUI.Color =
            switch readiness.state {
            case .ready: .dockSuccess
            case .needsReview: .dockWarning
            case .blocked: .dockDestructive
            case .notApplicable: .dockSecondaryText
            }

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                DockIcon(.shieldCheck)
                    .dockFont(.metadata, weight: .semibold)
                    .foregroundStyle(color)
                Text("PRE-FLIGHT READINESS")
                    .dockFont(.compactStatus, weight: .semibold)
                    .tracking(0.75)
                    .foregroundStyle(color)
                Spacer(minLength: 0)
                Text(readiness.state.rawValue.uppercased())
                    .dockFont(.compactStatus, weight: .semibold)
                    .foregroundStyle(color)
            }

            Text(readiness.detail)
                .dockFont(.body, weight: .medium)
                .foregroundStyle(Color.dockPrimaryText)

            if let scope = readiness.verificationScope {
                Text("Scope: \(scope)")
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockMetadataText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dockPadding(12)
        .dockGlassPane()
    }

    /// Renders an individual attention item requiring user action or response.
    private func attentionRow(_ attention: AttentionItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                DockIcon(.warning)
                    .dockFont(.metadata)
                    .foregroundStyle(Color.dockWarning)
                Text(attention.title)
                    .dockFont(.body, weight: .semibold)
                    .foregroundStyle(Color.dockPrimaryText)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(attention.kind.rawValue.uppercased())
                    .dockFont(.compactStatus, weight: .semibold)
                    .foregroundStyle(Color.dockWarning)
            }
            if !attention.detail.isEmpty {
                Text(attention.detail)
                    .dockFont(.body)
                    .foregroundStyle(Color.dockMetadataText)
                    .lineLimit(2)
            }
        }
        .dockPadding(12)
        .dockGlassPane()
    }
}

/// Every Bot's recent sessions for the inspector's Conversation picker: the all-profile
/// scan merged with this profile's fresher rows, minus hidden ones and the open conversation.
/// Observes the scan here so its refreshes redraw only the picker.
private struct RecentSessionBots<Content: View>: View {
    let model: DockModel
    let roster: [BotSummary]
    @ViewBuilder let content: (_ bots: [BotSummary], _ sessionsByBot: [String: [HermesSession]]) -> Content
    @Environment(\.dockHostVisible) private var hostVisible
    @State private var revision = 0
    @State private var projection = RecentSessionBotProjection()
    @State private var requestedSessions = false

    var body: some View {
        let _ = revision
        content(projection.bots, projection.sessionsByBot)
            .onReceive(
                model.$allBotSessionsState.combineLatest(
                    model.$sessions, model.$profileScopeID, model.$sessionID.combineLatest(model.$sessionStorageID)
                )
                .dropFirst()
                .map { _ in () }
                .debounce(for: .milliseconds(1), scheduler: DispatchQueue.main)
            ) { _ in
                updateProjection()
            }
            .onChange(of: roster, initial: true) { _, _ in updateProjection() }
            .onChange(of: hostVisible) { _, _ in updateProjection() }
            .task(id: hostVisible) {
                guard hostVisible, !requestedSessions else { return }
                requestedSessions = true
                model.loadAllBotSessions()
            }
    }

    private func updateProjection() {
        guard hostVisible else { return }
        let scanned: [HermesSession] =
            switch model.allBotSessionsState {
            case .ready(let rows), .stale(let rows, _): rows
            case .loading, .empty, .unavailable, .failed: []
            }
        if projection.update(
            .init(
                scanned: scanned, scoped: model.sessions, scopeProfileID: model.profileScopeID,
                openSessionID: model.navigationSessionID, roster: roster))
        {
            revision &+= 1
        }
    }
}
