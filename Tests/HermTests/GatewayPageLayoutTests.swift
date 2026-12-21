import AppKit
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct GatewayPageLayoutTests {
    @Test func taskSourceMenuOnlyOffersTheLocalGateway() {
        let (sources, runtimes) = Self.sources()
        withExtendedLifetime(runtimes) {
            let sidebar = GatewayTaskSidebar(
                groups: sources.map { .init(source: $0, tasks: [], projects: []) }, scope: .constant(.all),
                scopeTitle: "All tasks", attentionCount: 0, openCount: 0, onNavigate: { _, _ in })
            #expect(sidebar.suggestionGroups.map(\.source.name) == ["Macbook"])
        }
    }

    @Test func allScopeCannotBeConfusedWithAGatewayCalledAll() {
        let namedAll = GatewayPagePicker.Option(id: nil, name: "All", isLocal: true)
        #expect(namedAll.title == "All")
        #expect(namedAll.icon == .desktop)
        #expect(GatewayPagePicker.Option.all.title == "All gateways")
        #expect(GatewayPagePicker.Option.all.icon == .stack)
    }

    @Test func sidebarGatewayHeaderKeepsItsSizeAcrossSelections() {
        let options: [GatewayPagePicker.Option] = [
            .all, .init(id: "mac", name: "Macbook", isLocal: true),
            .init(id: "linux", name: "A much longer gateway name for Linux"),
        ]
        let style = DockThemePalette(theme: .slate)
        let sizes = options.map { option in
            NSHostingView(
                rootView: GatewaySidebarScopeBar(
                    picker: GatewayPagePicker(options: options, selection: .constant(option.id)), style: style
                )
            ).fittingSize
        }
        #expect(sizes[0].height >= 28)
        #expect(sizes[1] == sizes[0])
        #expect(sizes[2] == sizes[0])
    }

    @Test func gatewayRailTriggerFitsTheSameIconSlotForLongNames() {
        let options: [GatewayPagePicker.Option] = [
            .all, .init(id: "linux", name: "A much longer gateway name for Linux"),
        ]
        let style = DockThemePalette(theme: .brutalist)
        for option in options {
            let picker = GatewayPagePicker(options: options, selection: .constant(option.id))
            let size = NSHostingView(rootView: picker.railTrigger(style: style, isSelected: true)).fittingSize
            #expect(size == CGSize(width: DockBotRailMetrics.rowSize, height: DockBotRailMetrics.rowSize))
        }
    }

    @Test func newChatChoicesKeepVisibleBotsInGatewayOrderWithoutRequiringAnExistingChat() {
        func bot(_ id: String, hidden: Bool = false) -> BotSummary {
            BotSummary(
                id: id, name: id, title: nil, description: nil, model: nil,
                isActive: false, chat: nil, avatarURL: nil, preview: nil, lastActive: nil,
                isHidden: hidden, hasAvatar: false, isDefault: false)
        }
        let bots = [bot("second"), bot("private", hidden: true), bot("first")]
        let local = BotChatChoice.newChatChoices(bots: bots, avatars: [:], gatewayID: nil)
        let peer = BotChatChoice.newChatChoices(bots: bots, avatars: ["second": Data([1])], gatewayID: "peer")
        #expect(local.map(\.bot.id) == ["second", "first"])
        #expect(peer.map(\.bot.id) == ["second", "first"])
        #expect(peer.allSatisfy { $0.gatewayID == "peer" })
        #expect(peer.first?.avatar == Data([1]))
        #expect(Set((local + peer).map(\.id)).count == 4)
    }

    @Test func renderTheSharedBotPickerForContextDestinations() async throws {
        guard let directory = ProcessInfo.processInfo.environment["GATEWAY_PAGE_SNAPSHOT_DIR"] else { return }
        let bot = BotSummary(
            id: "default", name: "Pilot", title: nil, description: nil, model: nil,
            isActive: true, chat: nil, avatarURL: nil, preview: nil, lastActive: nil,
            isHidden: false, hasAvatar: false, isDefault: true)
        let choices = [
            BotChatChoice(bot: bot, avatar: nil, gatewayName: "Macbook", isLocal: true),
            BotChatChoice(bot: bot, avatar: nil, gatewayID: "linux", gatewayName: "Home Linux"),
        ]
        let view = VStack {
            DockMenuPanel(content: BotChatPickerRows(choices: choices) { _ in }.frame(width: 248))
            Spacer()
        }.dockPadding(12)
        try await Self.capture(view, width: 290, file: "context-bot-picker", directory: directory)
    }

    @Test func identicalTaskAndProviderIDsOnDifferentGatewaysRemainDistinct() {
        let (sources, runtimes) = Self.sources()
        defer { for runtime in runtimes { runtime.shutdown() } }
        let first = sources[0]
        let second = sources[1]
        let task = first.control.globalKanbanTasks[0]
        #expect(
            GatewayKanbanBoard.scopedID(source: first, task: task)
                != GatewayKanbanBoard.scopedID(source: second, task: task))
        let snapshot = first.control.providerQuotas[0]
        let mac = QuotaGatewayReading(gatewayID: first.id, gatewayName: first.name, snapshot: snapshot)
        let linux = QuotaGatewayReading(gatewayID: second.id, gatewayName: second.name, snapshot: snapshot)
        #expect(mac.id != linux.id)
        #expect(mac.summarySnapshot.displayName == "Codex · Macbook")
        #expect(linux.summarySnapshot.displayName == "Codex · Home Linux")
    }

    @Test func statusCardSelectsItsOwnKanbanGatewayIncludingMain() throws {
        let (sources, runtimes) = Self.sources()
        defer { for runtime in runtimes { runtime.shutdown() } }
        let main = sources[0]
        let peer = sources[1]
        let card = try #require(main.control.globalKanbanTasks.first)
        var task = EdgeNotchTask(
            id: card.id, title: card.title, phase: .working, statusLabel: "Running", detail: nil,
            updatedAt: nil, isCurrent: false, isStatusCurrent: true, session: nil, kanbanTask: card)
        let owner = try #require(task.kanbanOwner(in: [peer, main], primaryID: main.id))
        #expect(owner.id == main.id)
        #expect(owner.control === main.control)
        task.gatewayID = peer.id
        #expect(task.kanbanOwner(in: sources, primaryID: main.id)?.control === peer.control)
        #expect(task.kanbanOwner(in: [main], primaryID: main.id) == nil)
    }

    @Test func quotaLayoutKeepsReadingsTogetherUntilThereIsRoomForInsights() {
        #expect(QuotaWorkspaceLayout(width: 699).stacksOverview)
        #expect(!QuotaWorkspaceLayout(width: 700).stacksOverview)
        #expect(QuotaWorkspaceLayout(width: 719).stacksAccount)
        #expect(!QuotaWorkspaceLayout(width: 720).stacksAccount)
        #expect(!QuotaWorkspaceLayout(width: 999).separatesInsights)
        #expect(QuotaWorkspaceLayout(width: 1000).separatesInsights)
        #expect(QuotaWorkspaceLayout(width: 1076).windowColumns(count: 1) == 1)
        #expect(QuotaWorkspaceLayout(width: 1076).windowColumns(count: 3) == 3)
        #expect(QuotaWorkspaceLayout(width: 460).windowColumns(count: 3) == 1)
    }

    @Test func botProfileActionsKeepDuplicateIDsOnTheirOwnGateway() async throws {
        let suite = "BotProfileActions." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let local = BotModeModel(defaults: defaults, publishesGlobalMentions: false)
        let localRPC = SettingsLayoutGatewayRPC(botNames: ["Pilot"])
        let remoteRPC = SettingsLayoutGatewayRPC(botNames: ["Pilot"])
        let remoteRuntime = DockModel(defaults: defaults, loadArchives: false, rpcClient: remoteRPC)
        defer { remoteRuntime.shutdown() }
        remoteRuntime.isHermesConnected = true
        let remote = remoteRuntime.botMode
        local.bind(to: localRPC, capabilityAvailable: true)
        remote.bind(to: remoteRPC, capabilityAvailable: true)
        await local.refreshNow(force: true)
        await remote.refreshNow(force: true)

        let mac = GatewayBotListSource(gatewayID: nil, name: "Macbook", isLocal: true, bots: local)
        let linux = GatewayBotListSource(
            gatewayID: "linux", name: "Home Linux", isLocal: false, bots: remote, runtime: remoteRuntime)
        let localBot = try #require(local.visibleBots.first)
        let remoteBot = try #require(remote.visibleBots.first)
        let localTarget = BotChatProfileTarget(source: mac, bot: localBot, client: localRPC)
        let remoteTarget = BotChatProfileTarget(source: linux, bot: remoteBot, client: remoteRPC)

        #expect(localBot.id == remoteBot.id)
        #expect(localTarget.id != remoteTarget.id)
        #expect(remoteTarget.isOwned(by: linux))
        #expect(!remoteTarget.isOwned(by: mac))

        remoteRuntime.isHermesConnected = false
        #expect(!remoteTarget.isOwned(by: linux))

        remoteRuntime.isHermesConnected = true
        remote.bind(to: SettingsLayoutGatewayRPC(botNames: ["Pilot"]), capabilityAvailable: true)
        #expect(!remoteTarget.isOwned(by: linux))
    }

    @Test func renderCombinedGatewayPagesAtDesktopWidths() async throws {
        guard let directory = ProcessInfo.processInfo.environment["GATEWAY_PAGE_SNAPSHOT_DIR"] else { return }
        let (sources, runtimes) = Self.sources()
        defer { for runtime in runtimes { runtime.shutdown() } }
        let picker = GatewayPagePicker(
            options: [.all] + sources.map(\.option),
            selection: .constant(nil))
        for width in [860, 1440] {
            let kanban = VStack(spacing: 0) {
                DockPageHeader(title: "Kanban", subtitle: "Tasks across active gateways", trailing: { picker })
                GatewayKanbanBoard(sources: sources, onOpen: { _, _ in })
                    .dockPadding(.horizontal, 16)
                    .dockPadding(.bottom, 12)
            }
            try await Self.capture(kanban, width: width, file: "kanban-\(width)", directory: directory)
        }
        sources[0].control.providerQuotas.append(
            ProviderQuotaSnapshot(
                provider: "unmetered", displayName: "Unmetered account", model: nil, updatedAt: .now,
                windows: [], safeDetail: nil))
        for width in [460, 860, 1440] {
            let quota = VStack(spacing: 0) {
                DockPageHeader(title: "Quota", subtitle: "Provider capacity", trailing: { picker })
                ScrollView {
                    QuotaWorkspaceView(control: sources[0].control, combinedSources: sources)
                        .dockPadding(.horizontal, 16)
                }
            }
            try await Self.capture(
                quota, width: width, file: "quota-\(width)", directory: directory,
                settleFor: .milliseconds(650))
            if width == 1440 {
                try await Self.capture(
                    quota, width: width, file: "quota-light-\(width)", directory: directory,
                    light: true, settleFor: .milliseconds(650))
            }
        }
    }

    @Test func renderBotGatewaySectionsWithEitherGatewayActive() async throws {
        guard let directory = ProcessInfo.processInfo.environment["GATEWAY_PAGE_SNAPSHOT_DIR"] else { return }
        let suite = "GatewayPageLayoutTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let local = BotModeModel(defaults: defaults, publishesGlobalMentions: false)
        let remote = BotModeModel(defaults: defaults, publishesGlobalMentions: false)
        local.bind(to: SettingsLayoutGatewayRPC(botNames: ["Pilot", "Rook"]), capabilityAvailable: true)
        remote.bind(to: SettingsLayoutGatewayRPC(botNames: ["Kite"]), capabilityAvailable: true)
        await local.refreshNow(force: true)
        await remote.refreshNow(force: true)
        try #require(local.visibleBots.count == 2 && remote.visibleBots.count == 1)
        let mac = GatewayBotListSource(gatewayID: nil, name: "Macbook", isLocal: true, bots: local)
        let linux = GatewayBotListSource(gatewayID: "linux", name: "Home Linux", isLocal: false, bots: remote)
        let picker = GatewayPagePicker(
            options: [
                .all, .init(id: "mac", name: mac.name, isLocal: true), .init(id: linux.id, name: linux.name),
            ], selection: .constant(nil))
        for (active, peer, width) in [(linux, mac, 320), (mac, linux, 365)] {
            let list = BotChatsPage(
                bots: active.bots, groups: active.bots.groupChats, activeBotID: active.bots.visibleBots.first?.id,
                style: DockThemePalette(theme: .slate), usesWindowChrome: false, openRoomID: .constant(""),
                isCreatingBot: .constant(false), isCollapsed: .constant(false), onOpen: { _ in },
                sessionPanes: SessionPaneStore(), folders: active.bots.folders, gatewayPicker: picker,
                activeGateway: active, peerGateways: [peer]
            ).environment(\.dockHostVisible, false)
            try await Self.capture(list, width: width, file: "bot-gateways-\(width)", directory: directory)
        }
    }

    @Test func renderSharedMentionPickerWithDuplicateHandles() async throws {
        guard let directory = ProcessInfo.processInfo.environment["GATEWAY_PAGE_SNAPSHOT_DIR"] else { return }
        let bot = BotSummary(
            id: "default", name: "Pilot", title: "Developer", description: "Works on repository tasks",
            model: nil, isActive: true, chat: nil, avatarURL: nil, preview: nil, lastActive: nil,
            isHidden: false, hasAvatar: false, isDefault: true)
        let items =
            ComposerCompletionController.botRows(
                [bot], query: "default", gatewayLabel: "Macbook", isLocalGateway: true)
            + ComposerCompletionController.botRows(
                [bot], query: "default", gatewayLabel: "Home Linux",
                peerGateway: .init(id: "linux", name: "Home Linux"))
        for width in [340, 580] {
            let view = VStack {
                ComposerCompletionPopover(
                    trigger: .mention("@default"), items: items, selectedIndex: 1,
                    notice: "Only this request is sent to Home Linux. Replies appear in the Bot’s chat.",
                    onSelect: { _ in })
                Spacer()
            }
            .dockPadding(12)
            try await Self.capture(view, width: width, file: "mentions-\(width)", directory: directory)
        }
    }

    @Test func gatewaySettingsResolveTheEditedConnectionWhenThePageShowsAPeer() async throws {
        let suite = "GatewaySettingsOwner." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = GatewayConnectionStore(defaults: defaults, environment: [:])
        let launch = store.launchSettings
        let main = DockModel(
            defaults: defaults, loadArchives: false, rpcClient: SettingsLayoutGatewayRPC(),
            secondaryGatewaySettings: GatewayConnectionSettings())
        defer { main.shutdown() }
        // First launch has no stored Local ID.
        #expect(main.gatewaySettings.id != launch.id)
        var remote = GatewayConnectionSettings()
        remote.mode = .ssh
        remote.name = "Peer"
        remote.sshHost = "peer.example"
        let saved = try await store.saveAlongside(remote, token: "")
        let workspaces = GatewayWorkspaces {
            SecondaryGatewayWorkspace(settings: $0, client: SettingsLayoutGatewayRPC())
        }
        workspaces.start(store: store, primaryModel: main)
        defer { workspaces.stop() }
        let peer = try #require(workspaces.workspace(saved.id)?.model)
        #expect(workspaces.settingsRuntime(for: launch, launch: launch, pageRuntime: peer) === main)
        #expect(workspaces.settingsRuntime(for: saved, launch: launch, pageRuntime: main) === peer)
        #expect(GatewayWorkspaces().settingsRuntime(for: launch, launch: launch, pageRuntime: peer) == nil)
        var unsaved = saved
        unsaved.sshHost = "replacement.example"
        #expect(workspaces.settingsRuntime(for: unsaved, launch: launch, pageRuntime: peer) == nil)
        _ = try store.setEnabled(saved, enabled: false)
        #expect(workspaces.settingsRuntime(for: saved, launch: launch, pageRuntime: peer) == nil)
    }

    @Test func renderGatewaySettingsWithActiveAndInactiveConnections() async throws {
        guard let directory = ProcessInfo.processInfo.environment["GATEWAY_PAGE_SNAPSHOT_DIR"] else { return }
        let suite = "GatewayPageLayoutTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let savedStore = GatewayConnectionStore(defaults: defaults, environment: [:])
        var settings = savedStore.launchSettings
        settings.name = "Macbook"
        try await savedStore.save(settings, token: "")
        let store = GatewayConnectionStore(defaults: defaults, environment: [:])
        let main = store.launchSettings
        for (name, host) in [("Home Linux", "home.example"), ("Staging gateway", "staging.example")] {
            var ssh = GatewayConnectionSettings()
            ssh.mode = .ssh
            ssh.name = name
            ssh.sshHost = host
            let saved = try await store.saveAlongside(ssh, token: "")
            if name == "Staging gateway" { _ = try store.setEnabled(saved, enabled: false) }
        }
        let rpc = SettingsLayoutGatewayRPC()
        let runtime = DockModel(loadArchives: false, rpcClient: rpc, secondaryGatewaySettings: main)
        runtime.isHermesConnected = true
        let workspaces = GatewayWorkspaces { settings in
            let workspace = SecondaryGatewayWorkspace(settings: settings, client: rpc)
            workspace.model.isHermesConnected = true
            return workspace
        }
        workspaces.start(store: store, primaryModel: runtime)
        defer {
            workspaces.stop()
            runtime.shutdown()
        }
        for width in [560, 860] {
            let view = ScrollView {
                GatewayConnectionSettingsView(store: store, workspaces: workspaces, primaryRuntime: runtime) {}
                    .dockPadding(16)
            }
            try await Self.capture(view, width: width, file: "settings-\(width)", directory: directory)
            if width == 560 {
                try await Self.capture(
                    view, width: width, file: "settings-light-\(width)", directory: directory, light: true)
            }
        }
    }

    @Test func renderMixedGatewayChatWithTheSharedInspector() async throws {
        guard let directory = ProcessInfo.processInfo.environment["GATEWAY_PAGE_SNAPSHOT_DIR"] else { return }
        let suite = "GatewayPageLayoutTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = GatewayConnectionStore(defaults: defaults, environment: [:])
        var remote = GatewayConnectionSettings()
        remote.mode = .ssh
        remote.name = "Home Linux"
        remote.sshHost = "home.example"
        remote = try await settings.saveAlongside(remote, token: "")
        let primary = DockModel(
            defaults: defaults, initialSessionID: "fixture", loadArchives: false,
            rpcClient: SettingsLayoutGatewayRPC())
        primary.currentSessionTitle = "Mac project notes"
        primary.isHermesConnected = true
        let workspaces = GatewayWorkspaces { settings in
            let workspace = SecondaryGatewayWorkspace(settings: settings, client: SettingsLayoutGatewayRPC())
            workspace.model.isHermesConnected = true
            return workspace
        }
        workspaces.start(store: settings, primaryModel: primary)
        let workspace = try #require(workspaces.workspace(remote.id))
        let panes = SessionPaneStore.shared
        let previousRuntime = panes.runtime
        let previousResolver = panes.gatewayRuntime
        panes.runtime = primary
        panes.gatewayRuntime = { [weak workspaces] in workspaces?.paneRuntime($0) }
        defer {
            panes.closeAll()
            panes.runtime = previousRuntime
            panes.gatewayRuntime = previousResolver
            workspaces.stop()
            primary.shutdown()
        }

        let destination = QuickDestination(
            profileID: "default", sessionID: "fixture", title: "Linux project notes", gatewayID: workspace.id)
        panes.open(destination, target: .tab(0))
        let tab = try #require(panes.activePanel)
        await tab.chat.conversation?.sessionResumeTask?.value
        let popover = DockPopover(
            workspaceModel: primary, panelPresentation: DockPanelPresentation(),
            controlCenter: ControlCenterModel(), botMode: primary.botMode,
            isWorkspaceManuallyExpanded: true, gatewayWorkspaces: workspaces)
        for width in [860, 1220] {
            try await Self.capture(
                popover.desktopTrailingWorkspace, width: width,
                file: "mixed-chat-inspector-\(width)", directory: directory)
        }
        panes.closeAll()
        panes.open(destination, target: .newPanel(1))
        let split = try #require(panes.panels.last)
        await split.chat.conversation?.sessionResumeTask?.value
        panes.activate(try #require(destination.paneID), in: split.id)
        try await Self.capture(
            popover.desktopTrailingWorkspace, width: 1220, file: "mixed-chat-columns", directory: directory)

        workspace.open(try #require(destination.session))
        await workspace.model.sessionResumeTask?.value
        let remotePopover = DockPopover(
            workspaceModel: primary, panelPresentation: DockPanelPresentation(),
            controlCenter: ControlCenterModel(), botMode: primary.botMode,
            gatewayWorkspaces: workspaces, fullscreenSurface: .gatewayChat(workspace.id))
        try await Self.capture(
            remotePopover.desktopTrailingWorkspace, width: 860, file: "remote-chat-toolbar",
            directory: directory, light: true)

        workspace.model.isHermesConnected = false
        #expect(workspace.reachability == .unavailable)
        try await Self.capture(
            popover.desktopTrailingWorkspace, width: 1220, file: "mixed-chat-disconnected", directory: directory)
    }

    @Test func renderSessionsWithAllGatewaysAndOneGateway() async throws {
        let navigation = SessionNavigationState()
        navigation.selectSession("fixture")
        guard let directory = ProcessInfo.processInfo.environment["GATEWAY_PAGE_SNAPSHOT_DIR"] else {
            navigation.sidebarGatewayID = "linux"
            #expect(navigation.selectedSessionID == "fixture")
            return
        }
        let suite = "GatewaySidebarLayout." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = GatewayConnectionStore(defaults: defaults, environment: [:])
        var remote = GatewayConnectionSettings()
        remote.mode = .ssh
        remote.name = "Home Linux"
        remote.sshHost = "home.example"
        remote = try await settings.saveAlongside(remote, token: "")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: root) }
        let primary = DockModel(
            defaults: defaults, loadArchives: false, rpcClient: SettingsLayoutGatewayRPC(),
            messagePinStore: MessagePinStore(fileURL: root.appendingPathComponent("pins.json")))
        primary.messagePinStore.save([.init(rowID: 12, uid: nil, role: "user")], profile: nil, sessionID: "fixture")
        let remoteClient = SettingsLayoutGatewayRPC(
            hasSavedChat: true, botNames: ["Kite", "Rook"], projectPath: "/srv/Agent setup", savedChatProfile: "kite"
        )
        let workspaces = GatewayWorkspaces { config in
            let gateway = SecondaryGatewayWorkspace(
                settings: config, client: remoteClient)
            gateway.model.isHermesConnected = true
            return gateway
        }
        workspaces.start(store: settings, primaryModel: primary)
        defer {
            workspaces.stop()
            primary.shutdown()
        }
        let workspace = try #require(workspaces.workspace(remote.id))
        workspace.bots.bind(to: remoteClient, capabilityAvailable: true)
        await workspace.bots.refreshNow(force: true)
        let kite = try #require(workspace.bots.visibleBots.first { $0.name == "Kite" })
        let deadline = ContinuousClock.now + .seconds(3)
        while workspace.isRefreshing && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(workspace.sessions.count == 1)
        #expect(workspace.projects.map(\.name) == ["/srv/Agent setup"])
        let themes = DockThemeStore(defaults: defaults)
        themes.selectedThemeID = .warmLight
        let store = WorkspaceStore(
            fileURL: root.appendingPathComponent("workspace.json"), profilePickerDefaults: defaults)
        let control = ControlCenterModel(presentationDefaults: defaults)
        let sections = BotChatsPage(
            bots: workspace.bots, groups: workspace.bots.groupChats, activeBotID: nil,
            style: DockThemePalette(theme: .warmLight), usesWindowChrome: false, openRoomID: .constant(""),
            isCreatingBot: .constant(false), isCollapsed: .constant(false), onOpen: { _ in },
            sessionPanes: workspace.panes, folders: workspace.bots.folders,
            activeGateway: GatewayBotListSource(
                gatewayID: remote.id, name: remote.name, isLocal: false, bots: workspace.bots),
            order: workspace.workspaceStore.profilePickerOrder)
        let sidebar = SessionNavQueue(
            chatSections: sections,
            model: primary, botMode: primary.botMode, workspaceStore: store, controlCenter: control,
            agentUpdateService: HermesUpdateService.shared, navigationState: navigation, dockThemeStore: themes,
            sessionPendingDeletion: .constant(nil), activeSessionID: "fixture", activeGlobalTab: nil,
            isArtifactsActive: false, isPullRequestsActive: false, isIssuesActive: false,
            onNewConversation: { _ in }, onSelectSession: { _ in }, gatewayWorkspaces: workspaces,
            onSelectTask: { _ in }, onOpenGlobal: { _ in }, onOpenArtifacts: {},
            onOpenBotChat: { _, _ in }, onOpenPullRequests: {}, onOpenIssues: {},
            onCreateBot: { _ in }, showsFullscreenToggle: false, isFullscreen: false,
            onFullscreenToggle: {}, onSelectProfile: { _ in }, isDockedWindow: true
        )
        .defaultAppStorage(defaults)
        .environment(\.dockHostVisible, false)
        try await Self.capture(sidebar, width: 360, file: "sessions-all-gateways", directory: directory, light: true)
        themes.selectedThemeID = .slate
        try await Self.capture(sidebar, width: 300, file: "sessions-horizontal", directory: directory)
        navigation.selectSidebarBotGateway(remote.id)
        navigation.sidebarGatewayProfiles[remote.id] = kite.id
        try await Self.capture(sidebar, width: 300, file: "sessions-horizontal-selected", directory: directory)
        #expect(navigation.sidebarGatewayID == nil)
        #expect(navigation.sidebarProfile(on: remote.id) == kite.id)
        defaults.set("picker", forKey: "herm.chats.inlineAgentLayout")
        try await Self.capture(sidebar, width: 300, file: "sessions-picker-selected", directory: directory)
        defaults.set("By project", forKey: "herm.chatLayout")
        try await Self.capture(sidebar, width: 300, file: "projects-picker-selected", directory: directory)
        #expect(navigation.sidebarProfile(on: remote.id) == kite.id)
        defaults.removeObject(forKey: "herm.chatLayout")
        defaults.set(true, forKey: "herm.chats.usesBotRail")
        try await Self.capture(sidebar, width: 360, file: "sessions-rail-selected", directory: directory)
        defaults.removeObject(forKey: "herm.chats.usesBotRail")
        navigation.sidebarGatewayProfiles[remote.id] = nil
        navigation.sidebarGatewayID = nil
        defaults.set("picker", forKey: "herm.chats.inlineAgentLayout")
        try await Self.capture(sidebar, width: 300, file: "sessions-picker", directory: directory)
        defaults.set(true, forKey: "herm.chats.usesBotRail")
        try await Self.capture(sidebar, width: 300, file: "sessions-rail", directory: directory)
        defaults.removeObject(forKey: "herm.chats.usesBotRail")
        defaults.removeObject(forKey: "herm.chats.inlineAgentLayout")
        themes.selectedThemeID = .warmLight
        for (layout, suffix) in [
            ("Agents only", "agents"), ("Sessions only", "timeline"), ("By project", "projects"), ("Groups", "groups"),
            ("Runs", "runs"), ("Overview", "all"),
        ] {
            defaults.set(layout, forKey: "herm.chatLayout")
            try await Self.capture(sidebar, width: 360, file: "sessions-\(suffix)", directory: directory, light: true)
        }
        defaults.removeObject(forKey: "herm.chatLayout")
        navigation.sidebarGatewayID = remote.id
        #expect(navigation.selectedSessionID == "fixture")
        try await Self.capture(sidebar, width: 340, file: "sessions-home-linux", directory: directory, light: true)
        themes.selectedThemeID = .slate
        navigation.sidebarGatewayProfiles[remote.id] = kite.id
        try await Self.capture(sidebar, width: 300, file: "sessions-home-linux-kite", directory: directory)
        navigation.sidebarGatewayID = nil
        workspace.model.isHermesConnected = false
        #expect(workspace.issue != nil)
        try await Self.capture(sidebar, width: 360, file: "sessions-gateway-offline", directory: directory)
    }

    @Test func renderGatewayAPIServerSetup() async throws {
        guard let directory = ProcessInfo.processInfo.environment["GATEWAY_PAGE_SNAPSHOT_DIR"] else { return }
        let target = GatewayAPIServerTarget(
            name: "Macbook", client: SettingsLayoutGatewayRPC(advertisesAPIServer: true), isCurrent: { true })
        for light in [false, true] {
            try await Self.capture(
                GatewayAPIServerSetupSheet(target: target), width: 460,
                file: "gateway-api-server-\(light ? "light" : "dark")", directory: directory, light: light)
        }
    }

    @Test func renderGatewayRecoveryInTheRailPopoverAndChatsSidebar() async throws {
        guard let directory = ProcessInfo.processInfo.environment["GATEWAY_PAGE_SNAPSHOT_DIR"] else { return }
        var settings = GatewayConnectionSettings()
        settings.mode = .ssh
        settings.sshHost = "gateway.example"
        settings.name = "Home Linux"
        let down = SecondaryGatewayWorkspace(settings: settings, client: SettingsLayoutGatewayRPC(hasSavedChat: true))
        down.model.isHermesConnected = true
        settings.id = UUID().uuidString
        settings.name = "Build machine"
        let up = SecondaryGatewayWorkspace(settings: settings, client: SettingsLayoutGatewayRPC())
        defer {
            down.stop()
            up.stop()
        }
        down.start()
        up.start()
        let deadline = ContinuousClock.now + .seconds(3)
        while (down.isRefreshing || up.isRefreshing) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(down.reachability == .connected)
        #expect(down.sessions.count == 1)
        down.model.isHermesConnected = false
        #expect(down.reachability == .unavailable)
        #expect(down.sessions.count == 1)
        #expect(up.reachability == .connected)
        var local = GatewayConnectionSettings()
        local.name = "Studio Mac"
        let primary = DockModel(
            loadArchives: false, rpcClient: SettingsLayoutGatewayRPC(), secondaryGatewaySettings: local)
        defer { primary.shutdown() }
        let service = HermesGatewayLifecycleModel(run: { _ in
            .init(
                succeeded: true,
                output: """
                    Launchd plist: /Users/test/Library/LaunchAgents/ai.hermes.gateway.plist
                    ✓ Gateway is supervised by launchd (PID 9623)
                    """)
        })
        await service.refresh()
        let popup = VStack(spacing: 0) {
            GatewayConnectionPopover(
                primaryModel: primary, installedVersion: "v1.0.3 (2026.9.24)", isConnected: true,
                status: "Connected", issue: nil, workspaces: [up, down], service: service,
                reconnect: { EmptyView() }, onOpenSettings: {}
            )
            Spacer(minLength: 0)
        }
        for width in [300, 368] {
            for light in [false, true] {
                try await Self.capture(
                    popup, width: width, file: "connection-popover-\(width)-\(light ? "light" : "dark")",
                    directory: directory, light: light)
            }
        }
        for (width, light) in [(300, false), (580, true)] {
            try await Self.capture(
                GatewayChatUnavailable(workspace: down), width: width, file: "chat-recovery-\(width)",
                directory: directory, light: light)
        }
        for (width, light) in [(300, false), (365, false), (300, true)] {
            let sidebar = ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    GatewaySidebarRows(
                        gateway: down, bots: down.bots, contents: .gateway, selection: nil,
                        style: DockThemePalette(theme: light ? .warmLight : .slate), onOpen: { _, _ in },
                        onNew: { _, _ in })
                }
            }
            try await Self.capture(
                sidebar, width: width, file: "connection-banner-\(width)\(light ? "-light" : "")",
                directory: directory, light: light)
        }
    }

    private static func capture<Content: View>(
        _ view: Content, width: Int, file: String, directory: String, light: Bool = false,
        settleFor: Duration = .zero
    ) async throws {
        let previousTheme = DockThemeRuntime.current
        DockThemeRuntime.current = light ? .warmLight : .slate
        defer { DockThemeRuntime.current = previousTheme }
        let bounds = NSRect(x: 0, y: 0, width: width, height: 680)
        let content = view.frame(width: CGFloat(width), height: 680)
            .background(Color.dockCanvas)
            .dockThemedRoot()
            .environment(\.colorScheme, light ? .light : .dark)
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        host.frame = bounds
        let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(30))
        }
        if settleFor > .zero {
            try await Task.sleep(for: settleFor)
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: bounds))
        host.cacheDisplay(in: bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: directory).appendingPathComponent(file + ".png"))
    }

    private static func sources() -> ([GatewayReportSource], [DockModel]) {
        let fixtures = ["Macbook", "Home Linux"].enumerated().map { index, name in
            var settings = GatewayConnectionSettings()
            settings.name = name
            settings.mode = index == 0 ? .local : .ssh
            let runtime = DockModel(
                loadArchives: false, rpcClient: SettingsLayoutGatewayRPC(), secondaryGatewaySettings: settings)
            let control = ControlCenterModel()
            control.dockModel = runtime
            control.globalKanbanTasks = [
                .init(
                    id: "task-1", title: index == 0 ? "Review gateway settings" : "Check the project inventory",
                    status: "triage", detail: "Verify the current workspace.", priority: "1", assignee: nil),
                .init(
                    id: "task-2", title: index == 0 ? "Verify the desktop layout" : "Refresh quota readings",
                    status: index == 0 ? "ready" : "blocked", detail: nil, priority: nil, assignee: nil),
            ]
            let windows = [
                ProviderQuotaWindow(
                    id: "week", label: "Weekly", remainingPercent: index == 0 ? 72 : 18,
                    remainingDisplay: nil, limitDisplay: nil,
                    resetsAt: .now.addingTimeInterval(index == 0 ? 7200 : 4 * 86400),
                    resetsDisplay: nil)
            ]
            let sessionWindow = ProviderQuotaWindow(
                id: "session", label: "Session", remainingPercent: 78, remainingDisplay: nil, limitDisplay: nil,
                resetsAt: .now.addingTimeInterval(3600), resetsDisplay: nil)
            control.providerQuotas = [
                ProviderQuotaSnapshot(
                    provider: "codex", displayName: "Codex", model: nil, updatedAt: .now,
                    windows: windows, safeDetail: nil),
                ProviderQuotaSnapshot(
                    provider: index == 0 ? "opencode" : "glm",
                    displayName: index == 0 ? "OpenCode Go" : "GLM Coding Plan", model: nil, updatedAt: .now,
                    windows: [sessionWindow] + windows, safeDetail: nil),
            ]
            return (GatewayReportSource(id: String(index), name: name, control: control), runtime)
        }
        return (fixtures.map(\.0), fixtures.map(\.1))
    }
}

@MainActor
private final class SettingsLayoutGatewayRPC: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    private let hasSavedChat: Bool
    private let botNames: [String]
    private let advertisesAPIServer: Bool
    private let projectPath: String?
    private let savedChatProfile: String

    init(
        hasSavedChat: Bool = false, botNames: [String] = [], advertisesAPIServer: Bool = false,
        projectPath: String? = nil, savedChatProfile: String = "default"
    ) {
        self.hasSavedChat = hasSavedChat
        self.botNames = botNames
        self.advertisesAPIServer = advertisesAPIServer
        self.projectPath = projectPath
        self.savedChatProfile = savedChatProfile
    }
    func connect() async throws {}
    func close() {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        switch method {
        case "session.resume":
            let id = params["session_id"] as? String ?? "fixture"
            return ["session_id": id, "session_key": id, "profile": "default", "messages": []]
        case "session.list": return ["sessions": [[String: Any]]()]
        case "projects.tree":
            let projects =
                projectPath.map { [["id": "fixture-project", "name": $0, "profile": savedChatProfile]] } ?? []
            return ["projects": projects]
        case "profiles.list":
            return [
                "profiles": botNames.enumerated().map { index, name in
                    ["id": name.lowercased(), "display_name": name, "is_default": index == 0] as [String: Any]
                }
            ]
        default: return [:]
        }
    }

    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        if path == "/api/messaging/platforms", advertisesAPIServer {
            return [
                "platforms": [
                    [
                        "id": "api_server", "enabled": false, "configured": false, "state": "disabled",
                        "env_vars": [["key": "API_SERVER_KEY", "is_password": true, "is_set": false]],
                    ]
                ]
            ]
        }
        if path.hasPrefix("/api/profiles/sessions/sidebar") {
            let sessions: [[String: Any]] =
                hasSavedChat
                ? [
                    [
                        "id": "sample-session", "profile": savedChatProfile,
                        "title": "Set up SSH and share project notes",
                        "preview": "Continue the Linux setup.", "message_count": 1, "source": "desktop",
                    ]
                ] : []
            return ["recents": ["sessions": sessions]]
        }
        return [:]
    }
}
