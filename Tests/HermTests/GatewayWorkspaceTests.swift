import AppKit
import Foundation
import SwiftUI
import Testing
import os

@testable import Herm

@MainActor
struct GatewayWorkspaceTests {
    @Test func workspaceChatIdentityMatchesTheSelectedBotsMainChat() {
        let model = DockModel(loadArchives: false, rpcClient: GatewayWorkspaceClient(label: "Remote"))
        let bot = BotSummary(
            id: "research", name: "Research Bot", title: nil, description: nil, model: nil,
            isActive: false, chat: BotChatReference(sessionID: "stored-main-chat", profileID: "research"),
            avatarURL: nil, preview: nil, lastActive: nil, isHidden: false, hasAvatar: false, isDefault: false)
        let roster = [bot.id: bot]
        model.sessionProfileID = bot.id
        model.sessionID = "runtime-main-chat"
        model.sessionStorageID = "stored-main-chat"
        #expect(model.workspaceChatBot(in: roster)?.name == "Research Bot")

        model.sessionProfileID = "another-profile"
        #expect(model.workspaceChatBot(in: roster) == nil)

        model.sessionProfileID = bot.id
        model.sessionID = "ordinary-chat"
        model.sessionStorageID = "ordinary-chat"
        model.activeBotProfileID = bot.id
        #expect(model.workspaceChatBot(in: roster) == nil)

        model.sessionID = BotService.canonicalBotChatTitle
        #expect(model.workspaceChatBot(in: roster) == bot)
        #expect(model.workspaceChatBot(in: [:]) == nil)
    }

    @Test func inspectorTabsRequireCapabilitiesFromTheirOwnGateway() async throws {
        let full = GatewayWorkspaceClient(label: "Full")
        let limited = GatewayWorkspaceClient(label: "Limited")
        full.canBrowseFiles = true
        full.canMintTerminalTicket = true
        func tabs(_ client: GatewayWorkspaceClient) async -> [SessionInspector.Section] {
            let rpc = HermesControlRPC(client: client)
            let directory = try? await rpc.gatewayDirectory(path: "/srv/project", profileID: "research")
            let terminal = (try? await rpc.gatewayHostTerminalTicket()) != nil
            return SessionInspector.Section.gatewaySections(
                hasSession: true, files: directory != nil, terminal: terminal)
        }
        #expect(await tabs(full) == [.files, .terminal, .timeline, .artifacts])
        #expect(await tabs(limited) == [.timeline, .artifacts])
        #expect(full.inspectorReads == ["/api/files?path=/srv/project&profile=research"])
        #expect(full.inspectorWrites == ["POST /api/webapp/socket-ticket?socket=host-terminal"])
        #expect(limited.inspectorWrites == full.inspectorWrites)
        let sshTabs = SessionInspector.Section.gatewaySections(hasSession: true, files: false, terminal: true)
        #expect(sshTabs == [.terminal, .timeline, .artifacts])
        #expect(SessionInspector.Section.files.gatewayFallback(in: sshTabs) == .timeline)
        #expect(SessionInspector.Section.terminal.gatewayFallback(in: sshTabs) == .terminal)
        #expect(SessionInspector.Section.files.gatewayFallback(in: [.terminal]) == nil)
    }

    @Test func sshOnlyLaunchKeepsLocalArchivesAndPathsOutOfTheWorkspace() async throws {
        let suite = "GatewayWorkspaceTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ssh = sshSettings()
        defaults.set(try JSONEncoder().encode(ssh), forKey: "gateway.connection")
        let store = GatewayConnectionStore(defaults: defaults, environment: [:])
        let backend = store.launchSettings
        #expect(backend.mode == .ssh)
        #expect(GatewayWorkspaces.additionalConnections(store.connections, primary: backend).isEmpty)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try Data("Only present on the Mac".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(GatewayConnectionSettings().scopedFile(file) == file)
        #expect(backend.scopedFile(file) != file)
        #expect(!FileManager.default.fileExists(atPath: backend.scopedFile(file).path))
        let client = GatewayWorkspaceClient(label: "SSH")
        let model = DockModel(loadArchives: false, rpcClient: client, secondaryGatewaySettings: backend)
        let control = ControlCenterModel()
        control.dockModel = model
        let source = GatewayReportSource(id: backend.id, name: backend.name, control: control)
        let fallback = ControlCenterModel()
        #expect(GatewayReportSource.macControl(in: [source], fallback: fallback) == nil)
        #expect(source.option.icon == .globe)
        let content = await ArtifactTextPreview.Content.load(
            file, gatewayPath: file.path, profileID: "bot", model: model)
        #expect(content == .missing)
        #expect(client.inspectorReads.contains { $0.contains("profile=bot") && $0.contains(file.lastPathComponent) })
        client.previewText = "SSH contents"
        let remote = await ArtifactTextPreview.Content.load(
            file, gatewayPath: file.path, profileID: "bot", model: model)
        #expect(remote == .text("SSH contents", truncated: false))
        var invalid = backend
        invalid.sshHost = ""
        defaults.set(try JSONEncoder().encode(invalid), forKey: "gateway.connection")
        let failed = GatewayConnectionStore.loadLaunchSettings(defaults: defaults, environment: [:])
        #expect(failed.error != nil)
        #expect(failed.settings.mode == .ssh)
    }

    @Test func reportFiltersDefaultToAllAndKeepEachAccountOnItsOwner() {
        let local = GatewayReportSource(id: "mac", name: "Gateway", control: ControlCenterModel())
        let remote = GatewayReportSource(id: "ssh", name: "Gateway", control: ControlCenterModel())
        let both = [local, remote]
        #expect(GatewayReportSource.visible(both, selection: nil).map(\.id) == ["mac", "ssh"])
        #expect(GatewayReportSource.visible(both, selection: "ssh").first?.control === remote.control)
        #expect(GatewayReportSource.visible([remote], selection: "mac").map(\.id) == ["ssh"])
        #expect(GatewayReportSource.visible([], selection: nil).isEmpty)
    }

    @Test func gatewayReportsRestartOnlyWhenTheirGatewayOrOwnerChanges() {
        let first = GatewayReportSource(id: "remote", name: "Gateway", control: ControlCenterModel())
        let renamed = GatewayReportSource(id: first.id, name: "Renamed", control: first.control)
        let replaced = GatewayReportSource(id: first.id, name: first.name, control: ControlCenterModel())
        let other = GatewayReportSource(id: "other", name: first.name, control: first.control)
        #expect(renamed.reportID == first.reportID)
        #expect(replaced.reportID != first.reportID)
        #expect(other.reportID != first.reportID)
        #expect(GatewayReportSource.visible([replaced], selection: first.id).first?.control === replaced.control)
    }

    @Test func inspectorTabRequestsStayWithTheirGateway() {
        let first = WorkspaceIdentity.session(profileID: "default", sessionID: "chat", gatewayID: "first")
        let second = WorkspaceIdentity.session(profileID: "default", sessionID: "chat", gatewayID: "second")
        let request = SessionInspector.TabRequest(session: first, section: .terminal, terminalTabID: UUID())
        let available = SessionInspector.Section.gatewaySections(hasSession: true, files: true, terminal: true)
        #expect(request.applies(to: first, available: available))
        #expect(!request.applies(to: second, available: available))
        #expect(
            !SessionInspector.TabRequest(session: first, section: .changes).applies(to: first, available: available))
        let menu = SessionInspectorNewTab.menu(
            visible: available, open: [], canReopen: false, allowsConversation: false)
        #expect(Set(menu) == Set(available.map(SessionInspectorNewTab.section)))
    }

    @Test func gatewayFilesUseTheExplorerTreeWithoutAcceptingPathsOutsideTheFolder() throws {
        let directory = try HermesGatewayDirectory([
            "path": "/remote/project/docs",
            "entries": [
                ["path": "/remote/project/docs/read me.md", "name": "read me.md", "is_directory": false],
                ["path": "/remote/project", "name": "..", "is_directory": true],
                ["path": "/outside", "name": "elsewhere/file", "is_directory": false],
            ],
        ])
        #expect(
            SessionFilesView.gatewayEntries(directory, parent: "docs") == [
                ProjectFileEntry(path: "docs/read me.md", depth: 1, isDirectory: false)
            ])
    }

    @Test func mergedRecentsAppliesOneLimitAcrossNewerChatsOnDifferentGateways() {
        func chat(_ id: String, minute: Double) -> HermesSession {
            HermesSession(
                id: id, profileID: "default", title: id, preview: "",
                startedAt: Date(timeIntervalSince1970: minute * 60), messageCount: 1, source: "desktop")
        }
        let primary = [chat("same-id", minute: 20), chat("local-only", minute: 10)]
        let remote = [chat("same-id", minute: 30), chat("remote-only", minute: 12)]
        let shown = GatewaySidebarSession.merge(primary: primary, additional: [("linux", remote)], limit: 3)
        #expect(shown.map(\.gatewayID) == ["linux", nil, "linux"])
        #expect(shown.map(\.session.id) == ["same-id", "same-id", "remote-only"])
        #expect(Set(shown.map(\.id)).count == 3)
        let all = GatewaySidebarSession.merge(primary: primary, additional: [("linux", remote)])
        #expect(all.last?.session.id == "local-only")
    }

    @Test func sidebarKeepsBotFiltersOnTheirOwningGatewayWithoutSelectingAChat() {
        let navigation = SessionNavigationState()
        navigation.selectSession("open-chat")
        navigation.sidebarGatewayProfiles = ["linux": "kite", "build": "default"]

        navigation.sidebarGatewayID = "linux"
        let linux = GatewaySidebarProfileScope(profileID: navigation.sidebarProfile(on: "linux"))
        #expect(linux.includes("kite"))
        #expect(!linux.includes("default"))
        #expect(navigation.sidebarProfile(on: "build") == nil)

        navigation.sidebarGatewayID = "build"
        let build = GatewaySidebarProfileScope(profileID: navigation.sidebarProfile(on: "build"))
        #expect(build.includes(nil))
        #expect(!build.includes("kite"))

        navigation.sidebarGatewayID = nil
        #expect(navigation.sidebarProfile(on: "linux") == nil)
        #expect(navigation.sidebarProfile(on: "build") == nil)
        navigation.sidebarGatewayID = "linux"
        #expect(navigation.sidebarProfile(on: "linux") == "kite")
        #expect(navigation.selectedSessionID == "open-chat")
    }

    @Test func remoteBotChatIsRoutableButDoesNotAppearInSessions() async throws {
        let client = GatewayWorkspaceClient(label: "Kite continued")
        client.savedChatRootTitle = "Bot Chat"
        let gateway = SecondaryGatewayWorkspace(settings: sshSettings(), client: client)
        defer { gateway.stop() }
        gateway.model.isHermesConnected = true
        gateway.start()
        try await waitUntil { gateway.canStartChat }

        #expect(gateway.sessions.map(\.id) == ["identical"])
        #expect(gateway.sidebarSessions.isEmpty)
        #expect(gateway.matchingSessions("Kite").isEmpty)
    }

    /// Worker cards and bot handoffs come from these records, so without them a finished
    /// turn on another gateway lost its cards at the next launch.
    @Test func aSecondaryGatewayRestoresItsWorkerAndBotRecords() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let previous = SecondaryGatewayWorkspace(
            settings: sshSettings(), client: GatewayWorkspaceClient(label: "Remote"), archiveDirectory: directory)
        defer { previous.stop() }
        previous.model.agentStateStore.save([
            "chat": SessionAgentState(
                activeToolCalls: [], recentEvents: [],
                sessionAgents: [HermesSubagent(id: "worker", goal: "Check the build", status: "complete")],
                activeSubagents: [], agentActivities: [], synthesizedSubagentIDs: [])
        ])
        let record = BotActivityRecord(
            originSessionID: "chat", botID: "reviewer", botName: "Reviewer", summary: "Check the build")
        try #require(previous.model.botActivityStore.encoded(["chat": [record]]))
            .write(to: previous.model.botActivityStore.fileURL)

        let gateway = SecondaryGatewayWorkspace(
            settings: sshSettings(), client: GatewayWorkspaceClient(label: "Remote"), archiveDirectory: directory)
        defer { gateway.stop() }
        gateway.start()
        try await waitUntil { !gateway.model.agentStateBySessionID.isEmpty }
        #expect(gateway.model.restoreAgentState(for: "chat"))
        #expect(gateway.model.sessionAgents.map(\.id) == ["worker"])
        #expect(gateway.model.botActivityBySessionID["chat"]?.map(\.id) == [record.id])
    }

    @Test func sshShortPreviewDoesNotTruncateHistoryOrSkipCappedPages() async throws {
        let client = GatewayWorkspaceClient(label: "Remote")
        client.previewLimit = 2
        client.historyLimit = 12
        client.savedHistory = (0..<27).map {
            ["id": "row-\($0)", "profile": "default", "title": "Chat", "last_active": 500 - $0]
        }
        let gateway = SecondaryGatewayWorkspace(settings: sshSettings(), client: client)
        defer { gateway.stop() }
        gateway.model.isHermesConnected = true
        gateway.start()
        try await waitUntil { gateway.canStartChat && !gateway.isRefreshing }
        #expect(gateway.sidebarSessions.count == 2)
        await gateway.prepareSidebarHistory(profileID: nil, type: .conversations)
        await gateway.prepareSidebarHistory(profileID: nil, type: .conversations)
        #expect(client.historyOffsets == [0])
        #expect(gateway.sidebarSessions.count == 12)
        await gateway.loadOlderSidebarSessions(profileID: nil)
        await gateway.loadOlderSidebarSessions(profileID: nil)
        #expect(client.historyOffsets == [0, 12, 24])
        #expect(gateway.sidebarSessions.map(\.id) == (0..<27).map { "row-\($0)" })
        #expect(!gateway.hasOlderSidebarSessions(profileID: nil))
    }

    @Test func sshSelectedAgentCanLoadHistoryAbsentFromSharedPreview() async throws {
        let client = GatewayWorkspaceClient(label: "Remote")
        client.savedHistory = (0..<115).map {
            ["id": "row-\($0)", "profile": $0 < 100 ? "default" : "second", "title": "Chat", "last_active": 500 - $0]
        }
        let gateway = SecondaryGatewayWorkspace(settings: sshSettings(), client: client)
        defer { gateway.stop() }
        gateway.model.isHermesConnected = true
        gateway.start()
        try await waitUntil { gateway.canStartChat && !gateway.isRefreshing }
        await gateway.prepareSidebarHistory(profileID: nil, type: .conversations)
        #expect(client.historyOffsets.isEmpty)
        #expect(gateway.sidebarRecents(.conversations, profileID: "second").isEmpty)
        await gateway.prepareSidebarHistory(profileID: "second", type: .conversations)
        #expect(client.historyOffsets == [0])
        #expect(gateway.sidebarRecents(.conversations, profileID: "second").count == 15)
        #expect(!gateway.hasOlderSidebarSessions(profileID: "second"))
        #expect(gateway.hasOlderSidebarSessions(profileID: nil))
    }

    @Test func nativeHistoryAdvancesByTheReturnedWindow() async throws {
        let history = try HermesNativeSessionHistory("/api/profiles/sessions?profile=all&limit=5")
        let request = try #require(history)
        var offsets: [Int] = []
        let page = try await request.read { path in
            if path == "/api/profiles" { return ["profiles": [["name": "default"]]] }
            let query = URLComponents(string: path)?.queryItems
            let offset = Int(query?.first { $0.name == "offset" }?.value ?? "") ?? 0
            offsets.append(offset)
            let rows: [[String: Any]] = (offset..<min(5, offset + 2)).map {
                ["id": "row-\($0)", "profile": "default", "started_at": 50 - $0]
            }
            return ["total": 5, "sessions": rows]
        }
        #expect(offsets == [0, 2, 4])
        #expect((page["sessions"] as? [[String: Any]])?.count == 5)
    }

    @Test func sshRecentsOnlyReadTheNextPageOnRequest() async throws {
        let client = GatewayWorkspaceClient(label: "Remote")
        client.savedHistory = (0..<245).map {
            ["id": "row-\($0)", "profile": "default", "title": "Session \($0)", "last_active": 500 - $0]
        }
        let gateway = SecondaryGatewayWorkspace(settings: sshSettings(), client: client)
        defer { gateway.stop() }
        gateway.model.isHermesConnected = true
        gateway.start()
        try await waitUntil { gateway.canStartChat }
        #expect(gateway.sidebarSessions.count == 100)
        #expect(client.historyOffsets.isEmpty)

        await gateway.loadOlderSidebarSessions(profileID: nil)
        #expect(gateway.sidebarSessions.count == 200)
        #expect(client.historyOffsets == [100])
        #expect(gateway.hasOlderSidebarSessions(profileID: nil))

        await gateway.loadOlderSidebarSessions(profileID: nil)
        #expect(gateway.sidebarSessions.count == 245)
        #expect(client.historyOffsets == [100, 200])
        #expect(!gateway.hasOlderSidebarSessions(profileID: nil))
    }

    @Test func splitPanesResumeOnlyThroughTheirOwningGateway() async throws {
        let local = GatewayWorkspaceClient(label: "local")
        let remote = GatewayWorkspaceClient(label: "remote")
        let primary = DockModel(loadArchives: false, rpcClient: local)
        let gateway = SecondaryGatewayWorkspace(settings: settings("Remote", host: "remote.example"), client: remote)
        defer { gateway.stop() }
        let primaryPanes = SessionPaneStore()
        primaryPanes.runtime = primary
        let destination = QuickDestination(
            profileID: "default", sessionID: "identical", title: "Remote chat", gatewayID: gateway.id)
        primaryPanes.open(destination, target: .newPanel(1))
        #expect(primaryPanes.panels.isEmpty)
        #expect(local.requests.isEmpty)
        gateway.panes.open(destination, target: .newPanel(1))
        try await waitUntil { gateway.panes.panels.last?.chat.conversation?.sessionActionsReady == true }
        let conversation = try #require(gateway.panes.panels.last?.chat.conversation)
        #expect(conversation.secondaryGatewaySettings?.id == gateway.id)
        #expect(!conversation.sharesMacWorkspace)
        #expect(remote.requests.contains { $0.method == "session.resume" })
        #expect(local.requests.isEmpty)
        gateway.panes.closeAll()
        #expect(gateway.panes.panels.isEmpty)
    }

    @Test func droppedSessionBecomesATabWithoutSwitchingTheHostGateway() async throws {
        let launchRPC = GatewayWorkspaceClient(label: "Launch")
        let sshRPC = GatewayWorkspaceClient(label: "SSH")
        let launch = DockModel(initialSessionID: "identical", loadArchives: false, rpcClient: launchRPC)
        launch.draft = "Draft on the launch gateway"
        let ssh = SecondaryGatewayWorkspace(settings: sshSettings(), client: sshRPC)
        let panes = SessionPaneStore()
        panes.runtime = launch
        panes.gatewayRuntime = { [weak ssh] id in id == ssh?.id ? ssh?.model : nil }
        defer {
            panes.closeAll()
            ssh.stop()
            launch.shutdown()
        }

        let drag = SessionPaneDrag(sessionID: "identical", profileID: "default", title: "SSH chat", gatewayID: ssh.id)
        let provider = try dragProvider(drag)
        let ordinaryText = NSItemProvider(object: "Text for the composer" as NSString)
        #expect(SessionPaneDropDelegate.sessionProvider(in: [ordinaryText]) == nil)
        let sessionProvider = try #require(SessionPaneDropDelegate.sessionProvider(in: [ordinaryText, provider]))
        #expect(sessionProvider === provider)
        let dropped = drag.destination
        SessionPaneDropDelegate.openSession(from: sessionProvider, in: panes, target: .tab(0))
        try await waitUntil { panes.focusedProjection?.sessionActionsReady == true }
        let panel = try #require(panes.activePanel)
        let foreign = try #require(panes.focusedProjection)
        #expect(panel.id == SessionPaneStore.baseColumnID)
        #expect(panel.tabs.map(\.gatewayID) == [nil, ssh.id])
        #expect(panes.workspaceConversation(for: panel) == nil)
        #expect(foreign.controlRPCClient === sshRPC)
        #expect(!foreign.sharesMacWorkspace)
        #expect(sshRPC.requests.filter { $0.method == "session.resume" }.count == 1)
        #expect(launchRPC.requests.isEmpty)

        panes.syncPrimary("identical")
        #expect(panes.activePanel?.selectedID == dropped.paneID)
        #expect(panes.focusOpenSession("identical", profileID: launch.sessionProfileID))
        #expect(panes.focusedProjection == nil)
        #expect(launch.draft == "Draft on the launch gateway")

        panes.open(dropped, target: .tab(0))
        try await waitUntil { panes.focusedProjection?.sessionActionsReady == true }
        #expect(panes.activePanel?.tabs.count == 2)
        panes.gatewayRuntime = { _ in nil }
        panes.retry(panel.id)
        #expect(panel.chat.gatewayUnavailable)
        #expect(panes.focusedProjection == nil)
        #expect(panes.owner(of: dropped) == nil)
        #expect(launchRPC.requests.isEmpty)
    }

    @Test func droppedLaunchChatOpensInASecondaryGatewayTab() async throws {
        let launchRPC = GatewayWorkspaceClient(label: "Launch")
        let sshRPC = GatewayWorkspaceClient(label: "SSH")
        let launch = DockModel(loadArchives: false, rpcClient: launchRPC)
        let ssh = SecondaryGatewayWorkspace(settings: sshSettings(), client: sshRPC)
        ssh.model.sessionID = "identical"
        ssh.model.sessionProfileID = "default"
        let workspaces = GatewayWorkspaces()
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        workspaces.start(store: GatewayConnectionStore(defaults: defaults, environment: [:]), primaryModel: launch)
        ssh.panes.gatewayRuntime = { [weak workspaces] in workspaces?.paneRuntime($0) }
        defer {
            workspaces.stop()
            ssh.stop()
            launch.shutdown()
        }

        let drop = SessionPaneDrag(
            sessionID: "identical", profileID: "default", title: "Launch chat", gatewayID: launch.gatewaySettings.id)
        let provider = try dragProvider(drop)
        SessionPaneDropDelegate.openSession(from: provider, in: ssh.panes, target: .tab(0))
        try await waitUntil { ssh.panes.focusedProjection?.sessionActionsReady == true }
        #expect(ssh.panes.activePanel?.tabs.map(\.gatewayID) == [ssh.id, nil])
        #expect(ssh.panes.activePanel?.selected?.paneID == "identical")
        #expect(ssh.panes.commandConversation?.controlRPCClient === launchRPC)
        #expect(ssh.model.sessionID == "identical")
        #expect(sshRPC.requests.isEmpty)
    }

    private func dragProvider(_ drag: SessionPaneDrag) throws -> NSItemProvider {
        let data = try JSONEncoder().encode(drag)
        let provider = NSItemProvider(object: drag.title as NSString)
        provider.registerDataRepresentation(forTypeIdentifier: SessionPaneDrag.contentType.identifier, visibility: .all)
        {
            completion in
            completion(data, nil)
            return nil
        }
        return provider
    }

    @Test func droppingLaunchChatIntoSSHColumnsReadsFromLaunchOnly() async throws {
        let launchRPC = GatewayWorkspaceClient(label: "Launch")
        let sshRPC = GatewayWorkspaceClient(label: "SSH")
        let launch = DockModel(loadArchives: false, rpcClient: launchRPC)
        let ssh = SecondaryGatewayWorkspace(settings: sshSettings(), client: sshRPC)
        defer {
            ssh.stop()
            launch.shutdown()
        }
        ssh.panes.gatewayRuntime = { [weak launch] id in id == nil ? launch : nil }
        let destination = SessionPaneDrag(sessionID: "identical", profileID: "default", title: "Launch chat")
            .destination
        ssh.panes.open(destination, target: .newPanel(1))
        let column = try #require(ssh.panes.panels.last)
        try await waitUntil { column.chat.conversation?.sessionActionsReady == true }
        ssh.panes.activate(try #require(destination.paneID), in: column.id)
        #expect(ssh.panes.focusedProjection?.controlRPCClient === launchRPC)
        #expect(ssh.panes.focusedProjection?.secondaryGatewaySettings == nil)
        #expect(launchRPC.requests.filter { $0.method == "session.resume" }.count == 1)
        #expect(sshRPC.requests.isEmpty)
        #expect(!ssh.panes.focusOpenSession("identical", profileID: "default"))
    }

    @Test func hiddenChatStaysEditableOnItsOwnGatewayButLeavesTheSidebar() async throws {
        let rpc = GatewayWorkspaceClient(label: "Private chat")
        rpc.savedChatIsHidden = true
        let gateway = SecondaryGatewayWorkspace(settings: sshSettings(), client: rpc)
        defer { gateway.stop() }
        gateway.refresh()
        try await waitUntil { !gateway.isRefreshing }
        let session = try #require(
            QuickDestination(profileID: "default", sessionID: "identical", title: "Private chat").session)
        #expect(gateway.sessions.isEmpty)
        #expect(gateway.matchingSessions("Private").isEmpty)
        #expect(gateway.indexedChatSession(session)?.isHidden == true)
        let other = try #require(
            QuickDestination(profileID: "another", sessionID: "identical", title: "Other chat").session)
        #expect(gateway.indexedChatSession(other) == nil)
    }

    @Test func splitProjectionUsesItsGatewayMessagePinsRatherThanTheOtherGateways() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let launchPins = MessagePinStore(fileURL: dir.appendingPathComponent("launch.json"))
        let sshPins = MessagePinStore(fileURL: dir.appendingPathComponent("ssh.json"))
        let id = "identical"
        let launch = DockModel(
            loadArchives: false, rpcClient: GatewayWorkspaceClient(label: "Launch"),
            messagePinStore: launchPins)
        let ssh = DockModel(
            loadArchives: false, rpcClient: GatewayWorkspaceClient(label: "SSH"),
            secondaryGatewaySettings: sshSettings(), messagePinStore: sshPins)
        let chat = EdgeQuickConversationModel()
        defer {
            chat.shutdown()
            ssh.shutdown()
            launch.shutdown()
        }
        launchPins.save([MessagePinRecord(rowID: 1, uid: nil, role: "user")], profile: "default", sessionID: id)
        sshPins.save([MessagePinRecord(rowID: 2, uid: nil, role: "user")], profile: "default", sessionID: id)
        await chat.load(
            QuickDestination(profileID: "default", sessionID: id, gatewayID: ssh.secondaryGatewaySettings?.id),
            runtime: ssh)
        let conversation = try #require(chat.conversation)
        #expect(conversation.messagePinStore.fileURL == sshPins.fileURL)
        #expect(conversation.messagePinStore.pins(profile: "default", sessionID: id).map(\.rowID) == [2])
        #expect(launch.messagePinStore.pins(profile: "default", sessionID: id).map(\.rowID) == [1])
    }

    @Test func remoteInlineWidgetReadsItsGatewayFileInTheReplyProfile() async throws {
        let client = GatewayWorkspaceClient(label: "Remote")
        let html = "<p>Job listings</p>"
        let file = "/home/hermes/.hermes/profiles/jobs/cache/job listings + notes.html"
        client.previewText = html
        let rpc = HermesControlRPC(client: client)
        #expect(await HermesInlinePreview.loadRemote(file, rpc: rpc, profileID: "jobs") == html)
        let request = try #require(client.inspectorReads.first.flatMap { URLComponents(string: $0) })
        #expect(request.path == "/api/files/read")
        #expect(
            request.queryItems == [
                URLQueryItem(name: "path", value: file), URLQueryItem(name: "profile", value: "jobs"),
            ])
        client.previewText = nil
        #expect(await HermesInlinePreview.loadRemote(file, rpc: rpc, profileID: "jobs") == nil)
    }

    @Test func gatewayMediaReadsPastTheTextLimit() async throws {
        let client = GatewayWorkspaceClient(label: "Remote")
        let text = String(repeating: "A", count: HermesGatewayFileRoutes.previewLimit + 1)
        client.previewText = text
        let rpc = HermesControlRPC(client: client)
        for name in ["art.png", "report.pdf", "widget.html"] {
            #expect(try await rpc.gatewayFileData(path: "/srv/\(name)", profileID: "jobs").count == text.utf8.count)
        }
        await #expect(throws: (any Error).self) {
            try await rpc.gatewayFileData(path: "/srv/server.log", profileID: "jobs")
        }
    }

    @Test func widgetImagesAreReadFromTheWidgetsHost() async throws {
        let html = """
            <img alt="a" src="art%20one.png"><img src='/srv/b.png'><IMG SRC="https://x.test/c.png">
            <img src="data:image/png;base64,AA=="><img src="notes.txt"><img src="missing.png"><img src="art%20one.png">
            """
        let reads = OSAllocatedUnfairLock(initialState: [String]())
        let result = await HermesInlinePreview.embedImages(html, file: "/home/bot/w/page.html") { path in
            reads.withLock { $0.append(path) }
            guard !path.hasSuffix("missing.png") else { throw CocoaError(.fileNoSuchFile) }
            return Data("x".utf8)
        }
        #expect(reads.withLock { $0 } == ["/home/bot/w/art one.png", "/srv/b.png", "/home/bot/w/missing.png"])
        #expect(result.components(separatedBy: "\"data:image/png;base64,eA==\"").count == 4)
        for kept in ["https://x.test/c.png", "base64,AA==", "notes.txt", "missing.png"] {
            #expect(result.contains(kept))
        }
        let large = await HermesInlinePreview.embedImages(html, file: "/w/page.html") { _ in
            Data(count: HermesInlinePreview.maxImageBytes + 1)
        }
        #expect(large == html)
        let repeated = String(repeating: #"<img src="a.png">"#, count: 5)
        let bounded = await HermesInlinePreview.embedImages(repeated, file: "/w/page.html") { _ in
            Data(count: HermesInlinePreview.maxImageBytes / 2)
        }
        #expect(bounded.components(separatedBy: "data:image/png").count == 3)
        #expect(bounded.components(separatedBy: #"src="a.png""#).count == 4)
    }

    @Test func gatewayFileCopyKeepsItsNameAndBytes() async throws {
        let client = GatewayWorkspaceClient(label: "Remote")
        client.previewText = "clip"
        let rpc = HermesControlRPC(client: client)
        let copy = try await rpc.gatewayFileCopy(path: "/srv/my clip + one.mp4", profileID: "jobs")
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        #expect(copy.lastPathComponent == "my clip + one.mp4")
        #expect(try Data(contentsOf: copy) == Data("clip".utf8))
        #expect(try copy.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties != nil)
        let request = try #require(client.inspectorReads.last.flatMap { URLComponents(string: $0) })
        #expect(request.path == "/api/files/download")
        #expect(
            request.queryItems == [
                URLQueryItem(name: "path", value: "/srv/my clip + one.mp4"),
                URLQueryItem(name: "profile", value: "jobs"),
            ])
        await #expect(throws: (any Error).self) { try await rpc.gatewayFileCopy(path: "/srv/..", profileID: nil) }
        client.previewText = nil
        await #expect(throws: GatewayConnectionError.self) {
            try await rpc.gatewayFileCopy(path: "/srv/huge.mp4", profileID: nil)
        }
    }

    @Test func gatewayPathsStayOnTheirHost() {
        #expect(GatewayFile.path("~/out/a.png") == "~/out/a.png")
        #expect(GatewayFile.path("file:///srv/a%20b.png") == "/srv/a b.png")
        #expect(GatewayFile.path("https://x.test/a.png") == nil)
        #expect(GatewayFile.path("a.png") == nil)
    }

    @Test func gatewaySVGDecodes() async throws {
        let svg =
            #"<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20"><rect width="40" height="20"/></svg>"#
        let image = try #require(
            await GatewayFilePreviewView.Content.image(Data(svg.utf8), maximumPixelSize: 840))
        #expect(image.width >= 40 && image.width == image.height * 2)
        #expect(await GatewayFilePreviewView.Content.image(Data("no".utf8), maximumPixelSize: 840) == nil)
    }

    @Test func remoteFileAndTerminalRoutesPreserveTheirPathAndProfile() throws {
        let path = try HermesGatewayFileRoutes.filePath("/api/files", path: "/srv/work + notes", profileID: "bot-a")
        let query = try #require(URLComponents(string: path)?.queryItems)
        #expect(
            query == [
                URLQueryItem(name: "path", value: "/srv/work + notes"), URLQueryItem(name: "profile", value: "bot-a"),
            ])
        #expect(path.contains("%2B"))
        let directory = try HermesGatewayDirectory([
            "path": "/srv",
            "entries": [
                ["path": "/srv/work", "name": "work", "is_directory": true],
                ["path": "/srv/file", "name": "file", "is_directory": false, "size": 4],
            ],
        ])
        #expect(directory.entries.map(\.isDirectory) == [true, false])
        #expect(
            try HermesGatewayFileRoutes.textPreview(["size": 4, "data_url": "data:text/plain;base64,dGVzdA=="])
                == "test")
        #expect(throws: (any Error).self) {
            try HermesGatewayFileRoutes.textPreview(["size": 1, "data_url": "data:text/plain;base64,AA=="])
        }

        let base = try GatewayConnectionSettings.normalizedURL("https://remote.example/hermes")
        let request = try HermesHostTerminal.request(
            baseURL: base, ticket: "ticket+one", cwd: "/srv/project", profileID: "bot-a", closing: "existing-terminal")
        let url = try #require(request.url)
        #expect(url.scheme == "wss")
        #expect(url.path == "/hermes/api/host-terminal")
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.contains(URLQueryItem(name: "ticket", value: "ticket+one")))
        #expect(items.contains(URLQueryItem(name: "profile", value: "bot-a")))
        #expect(items.contains(URLQueryItem(name: "action", value: "close")))
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        let start = try HermesHostTerminal.start(
            from: HermesHostTerminal.metadataPrefix + #"{"terminalId":"one","cwd":"/srv/project"}"#)
        #expect(start?.cwd == "/srv/project")
    }

    @Test func aRemovedGatewayCannotBeRedialedByOldRequests() async {
        var settings = settings("Removed", host: "removed.example")
        settings.remoteURL = "file:///unavailable"
        let gateway = HermesGateway(connectionSettings: settings)
        gateway.shutdown()
        do {
            try await gateway.connect()
            Issue.record("A removed gateway accepted a connection.")
        } catch HermesGateway.GatewayError.disconnected {
        } catch {
            Issue.record("A removed gateway attempted to prepare its endpoint.")
        }
    }

    @Test func registeringRemoteAlongsidePreservesMainAndSurvivesRelaunch() async throws {
        let suite = "GatewayWorkspaceTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = GatewayConnectionStore(defaults: defaults, environment: [:])
        var main = GatewayConnectionSettings()
        main.name = "This Mac"
        try await store.save(main, token: "")

        var remote = settings("Homelab", host: "home.example")
        try await store.saveAlongside(remote, token: "")
        #expect(store.selected == main)
        #expect(store.connections.last?.connectsAlongside == true)

        let restored = GatewayConnectionStore(defaults: defaults, environment: [:])
        #expect(restored.launchSettings == main)
        #expect(GatewayWorkspaces.additionalConnections(restored.connections, primary: main).map(\.id) == [remote.id])
        let duplicate = settings("Duplicate", host: "HOME.example/")
        await #expect(throws: (any Error).self) { try await store.saveAlongside(duplicate, token: "") }

        remote.name = "New name"
        try await store.saveAlongside(remote, token: "")
        #expect(store.connections.last?.id == remote.id)
        remote.remoteURL = "https://different.example"
        try await store.saveAlongside(remote, token: "")
        let replacement = try #require(store.connections.last)
        #expect(replacement.id != remote.id)
        #expect(store.connections.count == 2)
        try store.remove(replacement)
        #expect(store.connections == [main])
        #expect(store.selected == main)
    }

    @Test func existingSSHMainCanKeepItsConfigurationWhenRestoringLocal() async throws {
        let suite = "GatewayWorkspaceTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = GatewayConnectionStore(defaults: defaults, environment: [:])
        let local = GatewayConnectionSettings()
        let ssh = sshSettings()
        try await store.save(local, token: "")
        try await store.save(ssh, token: "")

        let sshLaunch = GatewayConnectionStore(defaults: defaults, environment: [:])
        #expect(sshLaunch.launchSettings == ssh)
        let model = GatewayConnectionModel(store: sshLaunch)
        #expect(await model.save(target: .localAndAlongside))
        #expect(sshLaunch.launchSettings == ssh)
        #expect(sshLaunch.selected == local)
        #expect(GatewayWorkspaces.additionalConnections(sshLaunch.connections, primary: ssh).isEmpty)

        let relaunched = GatewayConnectionStore(defaults: defaults, environment: [:])
        #expect(relaunched.launchSettings == local)
        var kept = ssh
        kept.connectsAlongside = true
        #expect(GatewayWorkspaces.additionalConnections(relaunched.connections, primary: local) == [kept])
    }

    @Test func alongsideSSHAndURLReconnectOnLaunchAndRefreshIndependently() async throws {
        let suite = "GatewayWorkspaceTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = GatewayConnectionStore(defaults: defaults, environment: [:])
        let local = GatewayConnectionSettings()
        try await store.save(local, token: "")
        let ssh = sshSettings()
        var hosted = settings("Hosted", host: "cloud.example")
        hosted.mode = .cloud
        let form = GatewayConnectionModel(store: store)
        form.draft = ssh
        #expect(await form.save(target: .alongside))
        var duplicate = ssh
        duplicate.id = UUID().uuidString
        duplicate.name = "Same SSH host"
        await #expect(throws: (any Error).self) { try await store.saveAlongside(duplicate, token: "") }
        try await store.saveAlongside(hosted, token: "")
        #expect(store.selected == local)

        let relaunched = GatewayConnectionStore(defaults: defaults, environment: [:])
        let sshClient = GatewayWorkspaceClient(label: "SSH chat")
        let hostedClient = GatewayWorkspaceClient(label: "Hosted chat")
        let workspaces = GatewayWorkspaces { settings in
            let workspace = SecondaryGatewayWorkspace(
                settings: settings, client: settings.mode == .ssh ? sshClient : hostedClient)
            workspace.model.isHermesConnected = true
            return workspace
        }
        workspaces.start(store: relaunched)
        defer { workspaces.stop() }
        let sshWorkspace = try #require(workspaces.workspace(ssh.id))
        let hostedWorkspace = try #require(workspaces.workspace(hosted.id))
        try await waitUntil { !sshWorkspace.isRefreshing && !hostedWorkspace.isRefreshing }
        #expect(sshWorkspace.sessions.first?.title == "SSH chat")
        #expect(hostedWorkspace.sessions.first?.title == "Hosted chat")
        #expect(sshWorkspace.model.controlRPCClient === sshClient)
        #expect(hostedWorkspace.model.controlRPCClient === hostedClient)
        #expect(relaunched.launchSettings == local)

        var rotated = sshWorkspace.settings
        rotated.sshKeyPath = "/path/to/replacement-key"
        let updated = try await relaunched.saveAlongside(rotated, token: "")
        #expect(updated.id != ssh.id)
        #expect(workspaces.workspace(ssh.id) == nil)
        #expect(workspaces.workspace(hosted.id) === hostedWorkspace)
        #expect(workspaces.workspace(updated.id)?.settings.sshKeyPath == rotated.sshKeyPath)
    }

    @Test func gatewayPagesKeepIdenticalProfileIDsAndFolderIDsOnTheirOwnBackend() async throws {
        let firstClient = GatewayWorkspaceClient(label: "First", usage: 12)
        let secondClient = GatewayWorkspaceClient(label: "Second", usage: 35)
        let first = SecondaryGatewayWorkspace(settings: sshSettings(), client: firstClient)
        let second = SecondaryGatewayWorkspace(
            settings: settings("Second", host: "second.example"), client: secondClient)
        defer {
            first.stop()
            second.stop()
        }

        #expect(!first.control.usesMacSources)
        #expect(!second.control.usesMacSources)
        let now = Date()
        first.control.workCalendarRepoPaths = ["/Mac/only"]
        #expect(first.control.workCalendarRepoPaths(monthStart: now, monthEnd: now).isEmpty)
        await first.control.refreshTokenUsage(days: 7)?.value
        await second.control.refreshTokenUsage(days: 7)?.value
        #expect(first.control.tokenUsage?.inputTokens == 12)
        #expect(second.control.tokenUsage?.inputTokens == 35)
        try await first.control.loadHermesProviderRows()
        #expect(
            firstClient.requests.contains {
                $0.method == "model.options" && $0.params["profile"] as? String == "default"
            })
        #expect(!secondClient.requests.contains { $0.method == "model.options" })

        await first.bots.refreshNow(force: true, probeCapability: true)
        await second.bots.refreshNow(force: true, probeCapability: true)
        #expect(first.bots.bots.first?.id == second.bots.bots.first?.id)
        #expect(first.bots.bots.first?.name == "First")
        #expect(second.bots.bots.first?.name == "Second")
        first.bots.folders.sync(first.bots.bots, model: first.bots)
        second.bots.folders.sync(second.bots.bots, model: second.bots)
        #expect(first.bots.folders.folders.first?.name == "First folder")
        #expect(second.bots.folders.folders.first?.name == "Second folder")
        let sources = [
            GatewayBotListSource(gatewayID: nil, name: "Main", isLocal: true, bots: first.bots),
            GatewayBotListSource(gatewayID: second.id, name: "Second", isLocal: false, bots: second.bots),
        ]
        #expect(GatewayBotListSource.peers(sources, excluding: nil).first?.bots === second.bots)
        #expect(GatewayBotListSource.peers(sources, excluding: second.id).first?.bots === first.bots)
    }

    @Test func pickerSendsIdenticalBotHandlesOnlyToTheSelectedGateway() async throws {
        let fixture = try await makePeerBotFixture()
        defer { fixture.close() }
        let (main, ssh) = (fixture.main, fixture.ssh.model)
        fixture.ssh.bots.searchText = "This filter belongs to the Bots page"
        let controller = ComposerCompletionController()
        defer { controller.close() }
        controller.configure(
            model: main, botMode: main.botMode, text: { main.draft }, apply: { text, _ in main.draft = text },
            peerBotSources: { fixture.workspaces.peerBotSources(excluding: main.gatewaySettings.id) },
            onBotSelected: { main.composer.selectBot($0.bot, range: $0.range, peerGateway: $0.peerGateway) }
        )
        main.draft = "@def"
        controller.update(for: main.draft, caret: main.draft.utf16.count)
        let rows = controller.result.items
        #expect(rows.map(\.text) == ["@default", "@default"])
        #expect(Set(rows.map(\.id)).count == 2)
        let merged = ComposerCompletion.mentionResult(from: ["items": [["text": "@default"]]], bots: rows)
        #expect(merged.items == rows)
        let remote = try #require(rows.first(where: { $0.peerGateway?.id == fixture.ssh.id }))
        controller.accept(remote)
        main.draft += "Check the index"
        let owner = main.composerDraftKey
        main.saveComposerDraft()
        main.composer.reset()
        main.restoreComposerDraft(for: owner)
        #expect(main.composer.peerBotMention?.peerGateway?.id == fixture.ssh.id)
        main.messages = [ChatMessage(role: .user, text: "Only on the current gateway")]

        let send = try #require(main.submitPeerBotMessage(workspaces: fixture.workspaces))
        #expect(main.submitPeerBotMessage(workspaces: fixture.workspaces) == nil)
        await send.value
        #expect(main.draft.isEmpty)
        #expect(main.messages.count == 2)
        #expect(main.messages.first?.text == "Only on the current gateway")
        let handoff = try #require(main.messages.last)
        #expect(handoff.role == .user)
        #expect(handoff.text.hasSuffix("Check the index"))
        #expect(handoff.peerBotReceipt?.gatewayID == fixture.ssh.id)
        #expect(handoff.peerBotReceipt?.destination == main.composer.peerBotDelivery?.destination)
        let originID = try #require(owner.sessionID)
        let sentRows = main.messages
        main.messages = Array(sentRows.prefix(1))
        main.mergePersistedBotActivities(for: ["another-session"])
        #expect(main.messages == Array(sentRows.prefix(1)))
        main.mergePersistedBotActivities(for: [originID])
        #expect(main.messages == sentRows)
        main.mergePersistedBotActivities(for: [originID])
        #expect(main.messages == sentRows)
        main.botActivityWriter.flush()
        let saved = try #require(main.botActivityStore.load()[originID]?.last)
        #expect(saved.peerBotReceipt == handoff.peerBotReceipt)
        #expect(main.composer.peerBotDelivery?.destination?.gatewayID == fixture.ssh.id)
        #expect(!fixture.mainRPC.requests.contains { $0.method == "prompt.submit" })
        let submitted = fixture.sshRPC.requests.filter { $0.method == "prompt.submit" }
        #expect(submitted.count == 1)
        #expect(submitted.first?.params["profile"] as? String == "default")
        #expect(submitted.first?.params["text"] as? String == "Check the index")

        let back = try #require(fixture.workspaces.peerBotSources(excluding: fixture.ssh.id).first)
        let bot = try #require(back.bots.visibleBots.first)
        ssh.draft = "@default Reply on the main gateway"
        ssh.composer.selectBot(bot, peerGateway: .init(id: back.id, name: back.name))
        await ssh.submitPeerBotMessage(workspaces: fixture.workspaces)?.value
        #expect(ssh.draft.isEmpty)
        #expect(ssh.composer.peerBotDelivery?.destination?.gatewayID == nil)
        #expect(
            fixture.mainRPC.requests.contains {
                $0.method == "prompt.submit" && $0.params["text"] as? String == "Reply on the main gateway"
            })
    }

    @Test func peerBotReceiptBelongsToTheOriginEvenWhenSendFinishesAfterNavigation() async throws {
        let fixture = try await makePeerBotFixture()
        defer { fixture.close() }
        let main = fixture.main
        let bot = try #require(fixture.ssh.bots.visibleBots.first)
        let origin = try #require(main.composerDraftKey.sessionID)
        main.draft = "@default Check Kanban"
        main.composer.selectBot(
            bot, peerGateway: .init(id: fixture.ssh.id, name: fixture.ssh.settings.name))
        fixture.sshRPC.onPromptSubmit = { [weak main] in
            main?.sessionID = "another-session"
            main?.sessionStorageID = "another-session"
            main?.messages = [ChatMessage(role: .user, text: "A different conversation")]
        }

        let send = try #require(main.submitPeerBotMessage(workspaces: fixture.workspaces))
        await send.value

        #expect(main.messages.map(\.text) == ["A different conversation"])
        main.messages = []
        main.mergePersistedBotActivities(for: [origin])
        let rows = main.messages
        #expect(rows.count == 1)
        #expect(rows.first?.text == "@default Check Kanban")
        #expect(rows.first?.peerBotReceipt?.gatewayID == fixture.ssh.id)
    }

    @Test func contextPickerStagesInTheSelectedBotChatWithoutSubmittingAnywhere() async throws {
        let fixture = try await makePeerBotFixture()
        defer { fixture.close() }
        let router = ChatContextRouter(gateways: fixture.workspaces)
        router.workspaceModel = fixture.main
        router.model = fixture.main
        router.bots = fixture.main.botMode
        var openedGateway: String?
        router.onGatewayOpened = { gateway, _ in openedGateway = gateway.id }
        fixture.main.draft = "Existing local draft"
        let localChoice = try #require(router.botChoices.first { $0.gatewayID == nil })
        let remoteChoice = try #require(router.botChoices.first { $0.gatewayID == fixture.ssh.id })
        #expect(localChoice.bot.id == remoteChoice.bot.id)
        #expect(localChoice.id != remoteChoice.id)
        #expect(remoteChoice.matches(fixture.ssh.settings.name))
        let cardRouter = try #require(router.router(forGatewayID: fixture.ssh.id))
        #expect(cardRouter.currentGatewayBotChoices.map(\.id) == [remoteChoice.id])
        #expect(router.currentGatewayBotChoices.map(\.id) == [localChoice.id])
        #expect(router.router(forGatewayID: fixture.main.gatewaySettings.id) === router)
        #expect(router.router(forGatewayID: "missing-gateway") == nil)
        var context = ChatContext(id: "card", title: "A task", body: "Read this context")
        context.inlineToken = "@card"

        await router.attach(context, toBot: remoteChoice)?.value
        let remote = fixture.ssh.model
        #expect(openedGateway == fixture.ssh.id)
        #expect(remote.attachedContexts.map(\.id) == ["card"])
        #expect(remote.attachedContexts.first?.inlineToken == nil)
        #expect(
            fixture.sshRPC.requests.contains {
                $0.method == "session.resume" && $0.params["profile"] as? String == "default"
            })
        #expect(fixture.main.attachedContexts.isEmpty)
        #expect(fixture.main.draft == "Existing local draft")
        #expect(!fixture.mainRPC.requests.contains { $0.method == "session.resume" })

        remote.draft = "Keep my Bot Chat draft"
        await router.attach(context, toBot: remoteChoice)?.value
        #expect(remote.attachedContexts.count == 1)
        #expect(remote.draft == "Keep my Bot Chat draft")
        let scoped = router.scope(to: fixture.ssh, model: remote)
        await scoped.attach(context, toBot: localChoice)?.value
        #expect(fixture.main.attachedContexts.map(\.id) == ["card"])
        #expect(!fixture.mainRPC.requests.contains { $0.method == "prompt.submit" })
        #expect(!fixture.sshRPC.requests.contains { $0.method == "prompt.submit" })
    }

    @Test func composerMovesAnUnsentDraftToTheChosenGateway() async throws {
        let fixture = try await makePeerBotFixture()
        defer { fixture.close() }
        let router = ChatContextRouter(gateways: fixture.workspaces)
        router.workspaceModel = fixture.main
        router.model = fixture.main
        router.bots = fixture.main.botMode
        var openedGateway: String?
        router.onGatewayOpened = { gateway, _ in openedGateway = gateway.id }
        let main = fixture.main
        let remote = fixture.ssh.model
        main.newChat()
        main.draft = "Fix the conflicts"
        main.attachedContexts = [ChatContext(id: "pr", title: "PR", body: "Body", projectPath: "/Users/me/project")]
        remote.newChat()
        remote.draft = "Already waiting"
        #expect(router.draftGateways.contains { $0.id == fixture.ssh.id })

        router.moveDraft(toGatewayID: "missing-gateway")
        #expect(main.draft == "Fix the conflicts")

        router.moveDraft(toGatewayID: fixture.ssh.id)
        #expect(openedGateway == fixture.ssh.id)
        #expect(main.draft.isEmpty && main.attachedContexts.isEmpty)
        #expect(remote.draft == "Already waiting\n\nFix the conflicts")
        #expect(remote.attachedContexts.map(\.id) == ["pr"])
        #expect(remote.attachedContexts.first?.projectPath == nil)

        let scoped = router.scope(to: fixture.ssh, model: remote)
        scoped.moveDraft(toGatewayID: main.gatewaySettings.id)
        #expect(main.draft == "Already waiting\n\nFix the conflicts")
        #expect(remote.draft.isEmpty)

        // Another bot on the same gateway keeps the draft and the chosen project.
        main.chooseNewChatProject("/Users/me/project")
        main.rememberComposerSelection(modelID: "provider|research-model", profileID: "research")
        router.moveDraft(toGatewayID: main.gatewaySettings.id, profileID: "research")
        #expect(main.sessionProfileID == "research")
        #expect(main.sessionModelOptionID == "provider|research-model")
        #expect(main.draft == "Already waiting\n\nFix the conflicts")
        #expect(main.attachedContexts.map(\.id) == ["pr"])
        #expect(main.newSessionProjectPath == "/Users/me/project" && main.newSessionProjectWasPicked)

        main.messages = [ChatMessage(role: .user, text: "Sent")]
        #expect(!router.canMoveDraft(from: main))
        #expect(!fixture.mainRPC.requests.contains { $0.method == "prompt.submit" })
        #expect(!fixture.sshRPC.requests.contains { $0.method == "prompt.submit" })
    }

    @Test func contextPickerOpensANewOrExistingSessionOfTheSelectedBot() async throws {
        let fixture = try await makePeerBotFixture()
        defer { fixture.close() }
        let router = ChatContextRouter(gateways: fixture.workspaces)
        router.workspaceModel = fixture.main
        router.model = fixture.main
        router.bots = fixture.main.botMode
        let remote = try #require(router.botChoices.first { $0.gatewayID == fixture.ssh.id })
        let local = try #require(router.botChoices.first { $0.gatewayID == nil })
        func row(_ id: String, profile: String = "default", source: String = "desktop") -> [String: Any] {
            ["id": id, "profile": profile, "title": id, "message_count": 1, "source": source]
        }
        // The first page holds nothing to pick, so the read continues to the next one.
        fixture.sshRPC.historyLimit = 2
        fixture.sshRPC.savedHistory = [
            row("nightly", source: "cron"), row(BotService.canonicalBotChatTitle), row("identical"),
            row("another-bot", profile: "kite"),
        ]

        let page = try await router.existingSessions(of: remote)
        #expect(page.rows.map(\.id) == ["identical"])
        #expect(page.next == nil)
        #expect(fixture.sshRPC.historyOffsets == [0, 2])

        let model = fixture.ssh.model
        let context = ChatContext(id: "card", title: "Card", body: "Context", projectPath: "/Users/me/project")
        await router.attach(context, toBot: remote, chat: .session(page.rows[0]))?.value
        #expect(model.sessionStorageID == "identical")
        #expect(model.attachedContexts.map(\.id) == ["card"])

        await router.attach(context, toBot: remote, chat: .newSession)?.value
        #expect(model.sessionStorageID == nil)
        #expect(model.sessionProfileID == remote.bot.id)
        #expect(model.newSessionProjectPath == nil)
        #expect(model.attachedContexts.map(\.id) == ["card"])

        await router.attach(context, toBot: local, chat: .newSession)?.value
        let created = fixture.mainRPC.requests.first { $0.method == "session.create" }
        #expect(created?.params["profile"] as? String == local.bot.id)
        #expect(created?.params["cwd"] as? String == "/Users/me/project")
        #expect(!fixture.mainRPC.requests.contains { $0.method == "prompt.submit" })
        #expect(!fixture.sshRPC.requests.contains { $0.method == "prompt.submit" })
    }

    @Test func renderTheContextDestinationMenus() async throws {
        guard let directory = ProcessInfo.processInfo.environment["GATEWAY_PAGE_SNAPSHOT_DIR"] else { return }
        let fixture = try await makePeerBotFixture()
        defer { fixture.close() }
        let router = ChatContextRouter(gateways: fixture.workspaces)
        router.workspaceModel = fixture.main
        router.model = fixture.main
        router.bots = fixture.main.botMode
        fixture.sshRPC.savedHistory = ["Review the release notes", "Plan the import", "Fix the export menu"]
            .enumerated().map {
                [
                    "id": "session-\($0.offset)", "profile": "default", "title": $0.element, "message_count": 3,
                    "source": "desktop", "last_active": Date.now.timeIntervalSince1970 - Double($0.offset) * 7_200,
                ]
            }
        let remote = try #require(router.botChoices.first { $0.gatewayID == fixture.ssh.id })
        let view = VStack(alignment: .leading, spacing: 16) {
            DockMenuPanel(content: ChatDestinationRows(router: router) { _ in })
            DockMenuPanel(content: BotDestinationRows(router: router, choice: remote) { _ in })
            DockMenuPanel(content: ExistingSessionRows(router: router, choice: remote, onNew: {}) { _ in })
            Spacer()
        }
        .dockPadding(12)
        .environment(\.dockMenuDepth, 1)
        try await GatewayPageLayoutTests.capture(
            view, width: 380, file: "context-destinations", directory: directory, settleFor: .milliseconds(600))
    }

    @Test func forwardOpensTheChosenChatInATabBesideTheCurrentOne() async throws {
        let fixture = try await makePeerBotFixture()
        defer { fixture.close() }
        let router = ChatContextRouter(gateways: fixture.workspaces)
        router.workspaceModel = fixture.main
        router.model = fixture.main
        router.bots = fixture.main.botMode
        var navigated = false
        router.onGatewayOpened = { _, _ in navigated = true }
        let remote = try #require(router.botChoices.first { $0.gatewayID == fixture.ssh.id })
        let tabs = SessionMessageTabs.shared
        let workspace = "forward-" + UUID().uuidString
        defer { tabs.forget(workspace) }
        let first = ChatContext(forwarding: ChatMessage(role: .hermes, text: "First reply"))
        let second = ChatContext(forwarding: ChatMessage(role: .hermes, text: "Second reply"))
        func chats() -> [InspectorChat] {
            tabs.workspace(workspace).tabs.compactMap { if case .chat(let chat) = $0.content { chat } else { nil } }
        }

        router.openBeside(first, destination: .init(bot: remote, chat: .main), in: workspace)
        let main = try #require(chats().first)
        let mainModel = try #require(main.chat.conversation)
        try await waitUntil {
            mainModel.sessionStorageID == BotService.canonicalBotChatTitle && !mainModel.isRestoringSession
        }
        #expect(mainModel.attachedContexts.map(\.id) == [first.id])
        #expect(!navigated)
        #expect(fixture.main.attachedContexts.isEmpty && fixture.ssh.model.attachedContexts.isEmpty)

        // A second message for the same chat joins it, and keeps the note already typed.
        mainModel.draft = "Compare these"
        router.openBeside(second, destination: .init(bot: remote, chat: .main), in: workspace)
        #expect(chats().count == 1)
        #expect(mainModel.attachedContexts.map(\.id) == [first.id, second.id])
        #expect(mainModel.draft == "Compare these")

        router.openBeside(first, destination: .init(bot: remote, chat: .newSession), in: workspace)
        #expect(chats().count == 2)
        let fresh = try #require(chats().last?.chat.conversation)
        #expect(fresh !== mainModel)
        #expect(fresh.sessionStorageID == nil)
        #expect(!fixture.sshRPC.requests.contains { $0.method == "session.create" || $0.method == "prompt.submit" })

        fresh.draft = "Review this"
        fresh.send()
        try await waitUntil { fixture.sshRPC.requests.contains { $0.method == "prompt.submit" } }
        let submission = try #require(fixture.sshRPC.requests.last { $0.method == "prompt.submit" })
        #expect(submission.params["text"] as? String == "Review this\n\nForwarded message:\nFirst reply")
        #expect(!fixture.mainRPC.requests.contains { $0.method == "prompt.submit" })

        let tab = try #require(tabs.workspace(workspace).tabs.first)
        tabs.close(tab.id, in: workspace)
        #expect(main.chat.conversation == nil)
        #expect(chats().count == 1)
    }

    @Test func forwardUsesAChatAlreadyOnScreenInsteadOfOpeningItTwice() async throws {
        let fixture = try await makePeerBotFixture()
        defer { fixture.close() }
        let router = ChatContextRouter(gateways: fixture.workspaces)
        router.workspaceModel = fixture.main
        router.model = fixture.main
        router.bots = fixture.main.botMode
        let remote = try #require(router.botChoices.first { $0.gatewayID == fixture.ssh.id })
        let context = ChatContext(forwarding: ChatMessage(role: .hermes, text: "Reply"))
        await router.attach(ChatContext(id: "card", title: "Card", body: "Body"), toBot: remote)?.value
        let workspace = "forward-" + UUID().uuidString
        defer { SessionMessageTabs.shared.forget(workspace) }

        router.openBeside(context, destination: .init(bot: remote, chat: .main), in: workspace)
        try await waitUntil { fixture.ssh.model.attachedContexts.contains { $0.id == context.id } }
        #expect(SessionMessageTabs.shared.workspace(workspace).tabs.isEmpty)

        // Bots without a main chat share a placeholder ID; another bot's chat is not this one.
        fixture.ssh.model.sessionProfileID = "another-bot"
        router.openBeside(context, destination: .init(bot: remote, chat: .main), in: workspace)
        #expect(SessionMessageTabs.shared.workspace(workspace).tabs.count == 1)
    }

    @Test func aSlashCommandTakesTheForwardedMessageAsItsArgument() async throws {
        let client = GatewayWorkspaceClient(label: "Fixture")
        let model = DockModel(
            defaults: UserDefaults(suiteName: UUID().uuidString)!, loadArchives: false, rpcClient: client)
        defer { model.shutdown() }
        model.newChat(profileID: "research")
        model.attachedContexts = [ChatContext(forwarding: ChatMessage(role: .hermes, text: "Reply body"))]
        model.draft = "/fixture:run Check"
        model.send()
        try await waitUntil { client.requests.contains { $0.method == "slash.exec" } }
        #expect(
            client.requests.first { $0.method == "slash.exec" }?.params["command"] as? String
                == "fixture:run Check\n\nForwarded message:\nReply body")
        #expect(model.attachedContexts.isEmpty && model.draft.isEmpty)
    }

    @Test func aChatTabShowsItsBotsAvatarAtTheGlyphTabsWidth() async throws {
        let fixture = try await makePeerBotFixture()
        defer { fixture.close() }
        let bot = try #require(fixture.ssh.bots.bots.first { !$0.isHidden })
        func tab(profileID: String?, bots: BotModeModel?) -> SessionInspectorTabItem {
            SessionInspectorTabItem(
                id: "chat", title: bot.name + " · New session", icon: .chatCircle, isSelected: true, select: {},
                close: {}, profileID: profileID, bots: bots)
        }
        func render(_ tab: SessionInspectorTabItem) throws -> (width: CGFloat, png: Data) {
            let host = NSHostingView(
                rootView: SessionInspectorTab(
                    tab: tab, compact: false, drag: SessionInspectorTabDrag(workspace: "workspace", id: tab.id),
                    reorder: { _ in false }, moveLeft: nil, moveRight: nil
                ).dockThemedRoot())
            host.frame = CGRect(origin: .zero, size: host.fittingSize)
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            defer { window.close() }
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return (host.fittingSize.width, try #require(bitmap.representation(using: .png, properties: [:])))
        }
        let glyph = try render(tab(profileID: bot.id, bots: nil))
        let avatar = try render(tab(profileID: bot.id, bots: fixture.ssh.bots))
        let missing = try render(tab(profileID: "not-on-this-gateway", bots: fixture.ssh.bots))
        #expect(avatar.png != glyph.png)
        #expect(avatar.width == glyph.width)
        #expect(missing.png == glyph.png)
        if let directory = ProcessInfo.processInfo.environment["GATEWAY_PAGE_SNAPSHOT_DIR"] {
            try avatar.png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("chat-tab-avatar.png"))
        }
    }

    @Test func renderTheForwardedChatTab() async throws {
        guard let directory = ProcessInfo.processInfo.environment["GATEWAY_PAGE_SNAPSHOT_DIR"] else { return }
        let fixture = try await makePeerBotFixture()
        defer { fixture.close() }
        let router = ChatContextRouter(gateways: fixture.workspaces)
        router.workspaceModel = fixture.main
        router.model = fixture.main
        router.bots = fixture.main.botMode
        let remote = try #require(router.botChoices.first { $0.gatewayID == fixture.ssh.id })
        let workspace = "forward-" + UUID().uuidString
        defer { SessionMessageTabs.shared.forget(workspace) }
        router.openBeside(
            ChatContext(forwarding: ChatMessage(role: .hermes, text: "The export menu now keeps its selection.")),
            destination: .init(bot: remote, chat: .main), in: workspace)
        let tab = try #require(SessionMessageTabs.shared.workspace(workspace).tabs.first)
        guard case .chat(let chat) = tab.content else { return }
        let conversation = try #require(chat.chat.conversation)
        try await waitUntil { !conversation.isRestoringSession }
        conversation.draft = "Can you check this against the release notes?"
        try await GatewayPageLayoutTests.capture(
            SessionDataPreviewView(
                content: tab.content, model: fixture.main, botMode: fixture.main.botMode,
                control: fixture.ssh.control, workspace: workspace, onOpenPullRequestChat: { _ in }),
            width: 420, file: "forwarded-chat-tab", directory: directory, settleFor: .milliseconds(600))
    }

    @Test func contextPickerRejectsMismatchedOrDeactivatedTargetsWithoutFallingBack() async throws {
        let fixture = try await makePeerBotFixture()
        defer { fixture.close() }
        let router = ChatContextRouter(gateways: fixture.workspaces)
        router.model = fixture.main
        let choice = try #require(router.botChoices.first { $0.gatewayID == fixture.ssh.id })
        let context = ChatContext(id: "card", title: "Card", body: "Context")
        fixture.sshRPC.botResumeProfile = "wrong-profile"
        var staged = false
        await router.attach(context, toBot: choice) { staged = true }?.value
        #expect(!staged)
        #expect(fixture.ssh.model.attachedContexts.isEmpty)

        _ = try fixture.store.setEnabled(fixture.ssh.settings, enabled: false)
        #expect(router.attach(context, toBot: choice) == nil)
        #expect(fixture.main.attachedContexts.isEmpty)
        #expect(!fixture.mainRPC.requests.contains { $0.method == "session.resume" })
    }

    @Test func peerBotKeepsDraftWithContextOrADeactivatedGateway() async throws {
        let fixture = try await makePeerBotFixture()
        defer { fixture.close() }
        let main = fixture.main
        let bot = try #require(fixture.ssh.bots.visibleBots.first)
        let target = ComposerBotGateway(id: fixture.ssh.id, name: fixture.ssh.settings.name)
        let request = "@default Keep this until I can send"
        main.draft = request
        main.composer.selectBot(bot, peerGateway: target)
        main.attachedContexts = [.init(id: "context", title: "Context", body: "Unshared body")]
        #expect(main.submitPeerBotMessage(workspaces: fixture.workspaces) == nil)
        #expect(main.draft == request)
        #expect(main.pendingAttachmentError?.contains("Remove attachments") == true)
        main.attachedContexts = []
        fixture.sshRPC.onBotResume = { _ = try? fixture.store.setEnabled(fixture.ssh.settings, enabled: false) }
        await main.submitPeerBotMessage(workspaces: fixture.workspaces)?.value
        #expect(main.draft == request)
        #expect(main.composer.peerBotMention?.peerGateway == target)
        #expect(main.composer.peerBotDelivery == nil)
        #expect(main.pendingAttachmentError?.contains("isn’t available") == true)
        #expect(!fixture.mainRPC.requests.contains { $0.method == "prompt.submit" })
        #expect(!fixture.sshRPC.requests.contains { $0.method == "prompt.submit" })
        #expect(fixture.workspaces.peerBotSources(excluding: main.gatewaySettings.id).isEmpty)
    }

    @Test func disablingAndPromotingConnectionsPreservesTheirConfiguration() async throws {
        let suite = "GatewayWorkspaceTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = GatewayConnectionStore(defaults: defaults, environment: [:])
        let local = store.launchSettings
        try await store.save(local, token: "")
        let ssh = try await store.saveAlongside(sshSettings(), token: "")
        let hosted = try await store.saveAlongside(settings("HTTPS", host: "https.example"), token: "")
        let disabled = try store.setEnabled(ssh, enabled: false)
        #expect(disabled.id == ssh.id)
        #expect(disabled.sshHost == ssh.sshHost)
        #expect(disabled.connectsAlongside == false)
        #expect(GatewayWorkspaces.additionalConnections(store.connections, primary: local) == [hosted])
        let restored = GatewayConnectionStore(defaults: defaults, environment: [:])
        #expect(restored.connections.contains(disabled))
        #expect(try restored.setEnabled(disabled, enabled: true) == ssh)
        #expect(throws: (any Error).self) { try restored.setEnabled(local, enabled: false) }

        try restored.makeMain(ssh)
        #expect(restored.launchSettings == local)
        let relaunched = GatewayConnectionStore(defaults: defaults, environment: [:])
        #expect(relaunched.launchSettings.id == ssh.id)
        #expect(relaunched.launchSettings.sshUser == ssh.sshUser)
        let additional = GatewayWorkspaces.additionalConnections(
            relaunched.connections, primary: relaunched.launchSettings)
        #expect(Set(additional.map(\.id)) == Set([local.id, hosted.id]))
        let addedLocal = try #require(additional.first(where: { $0.mode == .local }))
        #expect(try relaunched.setEnabled(addedLocal, enabled: false).mode == .local)
        #expect(
            GatewayWorkspaces.additionalConnections(relaunched.connections, primary: relaunched.launchSettings) == [
                hosted
            ])
    }

    @Test func savingAnInactiveGatewayDoesNotReconnectIt() async throws {
        let suite = "GatewayWorkspaceTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = GatewayConnectionStore(defaults: defaults, environment: [:])
        let added = try await store.saveAlongside(sshSettings(), token: "")
        var draft = try store.setEnabled(added, enabled: false)
        draft.name = "Home Linux"
        let saved = try await store.saveAlongside(draft, token: "")
        #expect(saved.name == "Home Linux")
        #expect(saved.connectsAlongside == false)
        #expect(GatewayWorkspaces.additionalConnections(store.connections, primary: store.launchSettings).isEmpty)
        #expect(try store.setEnabled(saved, enabled: true).connectsAlongside == true)
    }

    @Test func manualReconnectReplacesStalledRemoteTransportOnceAndPreservesLiveChats() async throws {
        let client = GatewayWorkspaceClient(label: "Remote")
        let workspace = SecondaryGatewayWorkspace(settings: sshSettings(), client: client)
        defer { workspace.stop() }
        workspace.model.isHermesConnected = true
        workspace.start()
        try await waitUntil { workspace.reachability == .connected && !workspace.isRefreshing }
        workspace.model.draft = "Keep this draft"

        // A failed inventory read alone must not interrupt a live chat.
        client.sessionReadsFail = true
        workspace.refresh()
        try await waitUntil { workspace.issue != nil && !workspace.isRefreshing }
        client.sessionReadsFail = false
        workspace.reconnect()
        try await waitUntil { workspace.reachability == .connected && !workspace.isRefreshing }
        #expect(client.closeCount == 0)

        workspace.model.isHermesConnected = false
        client.stalledTransport = true
        workspace.reconnect()
        workspace.reconnect()
        try await waitUntil { !workspace.isRefreshing }
        #expect(client.closeCount == 1)
        #expect(workspace.reachability == .connected)
        #expect(workspace.model.draft == "Keep this draft")
    }

    @Test func manualGatewayReconnectChecksTheAffectedGatewayAndKeepsStaleChats() async throws {
        let offlineClient = GatewayWorkspaceClient(label: "Linux")
        let otherClient = GatewayWorkspaceClient(label: "Other")
        let linux = SecondaryGatewayWorkspace(settings: sshSettings(), client: offlineClient)
        let other = SecondaryGatewayWorkspace(settings: settings("Other", host: "other.example"), client: otherClient)
        defer {
            linux.stop()
            other.stop()
        }
        linux.model.isHermesConnected = true
        other.model.isHermesConnected = true
        linux.start()
        other.start()
        try await waitUntil { linux.reachability == .connected && other.reachability == .connected }
        try await waitUntil { !linux.isRefreshing && !other.isRefreshing }
        let saved = linux.sessions
        let otherReads = otherClient.requests.filter { $0.method == "session.list" }.count
        linux.model.isHermesConnected = false
        offlineClient.sessionReadsFail = true
        #expect(linux.reachability == .unavailable)
        do {
            linux.model.sessionTranscriptCache.beginForegroundRead()
            defer { linux.model.sessionTranscriptCache.endForegroundRead() }
            linux.reconnect()
            linux.reconnect()
            #expect(linux.reachability == .reconnecting)
            #expect(linux.sessions == saved)
            try await waitUntil { linux.reachability == .unavailable }
        }
        offlineClient.sessionReadsFail = false
        linux.reconnect()
        try await waitUntil { linux.reachability == .connected }
        #expect(linux.sessions == saved)
        #expect(otherClient.closeCount == 0)
        #expect(otherClient.requests.filter { $0.method == "session.list" }.count == otherReads)
        #expect(other.reachability == .connected)
    }

    @Test(arguments: [false, true], [false, true])
    func firstSlashCommandUsesTheSameProfileForDiscoveryAndSubmission(remote: Bool, skillFallback: Bool) async throws {
        let client = GatewayWorkspaceClient(label: "Fixture")
        if skillFallback {
            client.slashExecError = NSError(
                domain: "Hermes", code: 1,
                userInfo: [
                    NSLocalizedDescriptionKey: "skill command: use command.dispatch for /fixture:run",
                    "HermesRPCCode": 4018,
                ])
        }
        let backend = remote ? settings("Remote", host: "remote.example") : nil
        let model = DockModel(
            defaults: UserDefaults(suiteName: UUID().uuidString)!, loadArchives: false,
            rpcClient: client, secondaryGatewaySettings: backend)
        defer { model.shutdown() }
        model.isHermesConnected = true
        model.newChat(projectPath: "/workspace/project", profileID: "research")

        let completion = await model.composerCompletions(for: .slash("/fixture"), bots: [])
        #expect(completion.items.map(\.display) == ["/fixture:run"])
        let discovery = client.requests.filter { ["complete.slash", "commands.catalog"].contains($0.method) }
        #expect(discovery.count == 3)
        #expect(
            discovery.allSatisfy { $0.params["profile"] as? String == "research" && $0.params["session_id"] == nil })
        #expect(
            discovery.filter { $0.method == "complete.slash" }.first?.params["cwd"] as? String == "/workspace/project")
        #expect(discovery.filter { $0.method == "complete.slash" }.last?.params["cwd"] == nil)

        model.draft = "/fixture:run Check the layout"
        model.send()
        try await waitUntil {
            if skillFallback { return client.requests.contains { $0.method == "prompt.submit" } }
            return model.messages.last?.text == "Command output"
        }
        let methods = ["session.create", "process.list", "slash.exec", "command.dispatch", "prompt.submit"]
        let submission = client.requests.filter { methods.contains($0.method) }
        #expect(submission.map(\.method) == (skillFallback ? methods : Array(methods.prefix(3))))
        #expect(submission.allSatisfy { $0.params["profile"] as? String == "research" })
        #expect(submission.dropFirst().allSatisfy { $0.params["session_id"] as? String == "created" })
        if skillFallback {
            #expect(submission.first { $0.method == "command.dispatch" }?.params["name"] as? String == "fixture:run")
            #expect(submission.last?.params["text"] as? String == "Expanded skill input")
        }
        #expect(model.messages.first?.text == "/fixture:run Check the layout")
    }

    @Test func slashWorkerFailureDoesNotDispatchTheCommandAgain() async throws {
        let client = GatewayWorkspaceClient(label: "Fixture")
        client.slashExecError = NSError(
            domain: "Hermes", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Slash worker timed out", "HermesRPCCode": 5030])
        let model = DockModel(
            defaults: UserDefaults(suiteName: UUID().uuidString)!, loadArchives: false, rpcClient: client)
        defer { model.shutdown() }
        model.newChat(profileID: "research")
        model.draft = "/fixture:run Check the layout"
        model.send()
        try await waitUntil { model.messages.last?.isError == true }
        #expect(model.messages.last?.text.contains("Slash worker timed out") == true)
        #expect(!client.requests.contains { $0.method == "command.dispatch" || $0.method == "prompt.submit" })
    }

    @Test func slashCompletionDropsResultsFromThePreviousChat() async {
        let client = GatewayWorkspaceClient(label: "Fixture")
        let model = DockModel(
            defaults: UserDefaults(suiteName: UUID().uuidString)!, loadArchives: false, rpcClient: client)
        defer { model.shutdown() }
        model.newChat(profileID: "research")
        client.onCompleteSlash = { model.newChat(profileID: "review") }

        let result = await model.composerCompletions(for: .slash("/fixture"), bots: [])
        #expect(result.items.isEmpty)
        #expect(client.requests.first { $0.method == "complete.slash" }?.params["profile"] as? String == "research")
    }

    enum ImageReceipt: CaseIterable { case legacy, explicit, incomplete }

    @Test(arguments: ImageReceipt.allCases)
    func twoGatewaysWithTheSameSessionUseSeparateDraftsEventsAndClients(receipt: ImageReceipt) async throws {
        let firstClient = GatewayWorkspaceClient(label: "first")
        let secondClient = GatewayWorkspaceClient(label: "second")
        if receipt != .legacy {
            secondClient.imageUploadReceipt = ["attached": true, "mime": "image/png"]
            if receipt == .explicit { secondClient.imageUploadReceipt["path"] = "/gateway-cache/upload.png" }
        }
        let first = SecondaryGatewayWorkspace(settings: settings("First", host: "first.example"), client: firstClient)
        let second = SecondaryGatewayWorkspace(
            settings: settings("Second", host: "second.example"), client: secondClient)
        defer {
            first.stop()
            second.stop()
        }
        first.model.isHermesConnected = true
        second.model.isHermesConnected = true
        first.start()
        second.start()
        try await waitUntil { !first.isRefreshing && !second.isRefreshing }

        let firstSession = try #require(first.sessions.first)
        let secondSession = try #require(second.sessions.first)
        #expect(firstSession.scopedID == secondSession.scopedID)
        #expect(first.reference(for: firstSession) != second.reference(for: secondSession))
        first.open(firstSession)
        second.open(secondSession)
        try await waitUntil {
            first.model.sessionID == "identical" && second.model.sessionID == "identical"
                && first.model.sessionActionsReady && second.model.sessionActionsReady
                && first.model.status == .idle && second.model.status == .idle
        }
        #expect(WorkspaceIdentity.session(first.model) != WorkspaceIdentity.session(second.model))
        #expect(!first.model.sharesMacWorkspace)
        #expect(!second.model.sharesMacWorkspace)

        first.model.draft = "Keep this on the first gateway"
        second.model.draft = "Send this on the second gateway"
        let imageURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try Data([1, 2, 3]).write(to: imageURL)
        defer { try? FileManager.default.removeItem(at: imageURL) }
        second.model.pendingImages = [
            ImageAttachment(image: NSImage(size: NSSize(width: 2, height: 2)), fileURL: imageURL)
        ]
        var submissionError: String?
        second.model.send { submissionError = $0 }
        if receipt == .incomplete {
            try await waitUntil { submissionError != nil }
            #expect(!secondClient.requests.contains { $0.method == "prompt.submit" })
            #expect(second.model.pendingImages.map(\.fileURL) == [imageURL])
            #expect(second.model.draft == "Send this on the second gateway")
            return
        }
        try await waitUntil { secondClient.requests.contains { $0.method == "prompt.submit" } }
        #expect(!firstClient.requests.contains { $0.method == "prompt.submit" })
        let upload = try #require(secondClient.requests.first { $0.method == "image.attach_bytes" })
        let sent = try #require(secondClient.requests.first { $0.method == "prompt.submit" })
        #expect(upload.params["session_id"] as? String == sent.params["session_id"] as? String)
        #expect(upload.params["profile"] as? String == sent.params["profile"] as? String)
        if receipt == .explicit {
            #expect(
                sent.params["attachments"] as? [[String: String]] == [
                    ["path": "/gateway-cache/upload.png", "mime": "image/png"]
                ])
            #expect((sent.params["submission_id"] as? String).flatMap(UUID.init(uuidString:)) != nil)
        } else {
            #expect(sent.params["attachments"] == nil)
            #expect(sent.params["submission_id"] == nil)
        }
        #expect(!firstClient.requests.contains { $0.method == "image.attach_bytes" })
        #expect(first.model.draft == "Keep this on the first gateway")

        second.model.receiveGatewayEvent(
            "message.complete", params: ["session_id": "identical", "payload": ["text": "Only on second"]])
        #expect(!first.model.messages.contains { $0.text == "Only on second" })
        second.model.receiveGatewayEvent(
            "approval.request",
            params: ["session_id": "identical", "payload": ["title": "Approve second", "command": "pwd"]])
        #expect(first.model.approvalTitle == nil)
        second.model.respondToApproval(ApprovalChoice.once)
        try await waitUntil { secondClient.requests.contains { $0.method == "approval.respond" } }
        #expect(!firstClient.requests.contains { $0.method == "approval.respond" })
        second.togglePin(secondSession)
        try await waitUntil { secondClient.pinned }
        #expect(!firstClient.pinned)
        first.model.isHermesConnected = false
        #expect(first.issue != nil)
        #expect(first.sessions == [firstSession])
        #expect(second.issue == nil)
        #expect(second.model.isHermesConnected)

        firstClient.label = "first reconnected"
        first.model.isHermesConnected = true
        try await waitUntil { !first.isRefreshing && first.sessions.first?.title == "first reconnected" }
        #expect(first.issue == nil)
        #expect(second.sessions.first?.title == "second")
        #expect(first.model.draft == "Keep this on the first gateway")
    }

    @Test func chatCommandsTargetTheSelectedRemoteTabInsteadOfThePrimaryChat() async throws {
        let primaryClient = GatewayWorkspaceClient(label: "Primary")
        let remoteClient = GatewayWorkspaceClient(label: "Remote")
        let primary = DockModel(initialSessionID: "identical", loadArchives: false, rpcClient: primaryClient)
        let remote = SecondaryGatewayWorkspace(settings: sshSettings(), client: remoteClient)
        let panes = SessionPaneStore()
        panes.runtime = primary
        panes.gatewayRuntime = { $0 == remote.id ? remote.model : nil }
        defer {
            panes.closeAll()
            primary.shutdown()
            remote.stop()
        }

        primary.status = .working
        #expect(panes.commandConversation === primary)
        let destination = QuickDestination(profileID: "default", sessionID: "identical", gatewayID: remote.id)
        panes.open(destination, target: .tab(0))
        let selected = try #require(panes.commandConversation)
        await selected.sessionResumeTask?.value
        #expect(selected !== primary)
        #expect(panes.commandGatewayID == remote.id)
        #expect(selected.status != .working)

        selected.status = .working
        let stop = try #require(panes.commandConversation?.stop())
        await stop.value
        let request = try #require(remoteClient.requests.filter { $0.method == "session.interrupt" }.first)
        #expect(request.params["session_id"] as? String == "identical")
        #expect(request.params["profile"] as? String == "default")
        #expect(!primaryClient.requests.contains { $0.method == "session.interrupt" })
        #expect(primary.status == .working)

        panes.gatewayWasRemoved(remote.id)
        #expect(panes.commandGatewayID == remote.id)
        #expect(panes.commandConversation == nil)
        panes.focusWorkspaceConversation()
        #expect(panes.commandConversation === primary)
        #expect(panes.commandGatewayID == nil)
    }

    @Test func projectRowsUseStoredIdentityAndDoNotFallBackToAnotherProfile() async throws {
        let client = GatewayWorkspaceClient(label: "Default profile")
        let gateway = SecondaryGatewayWorkspace(settings: sshSettings(), client: client)
        gateway.model.isHermesConnected = true
        gateway.start()
        defer { gateway.stop() }
        try await waitUntil { !gateway.isRefreshing }

        let rows = ControlCenterModel.parseProjectSessions([
            "sessions": [
                [
                    "id": "runtime", "session_key": "identical", "profile": "default", "state": "idle",
                    "title": "Default",
                ],
                [
                    "id": "runtime", "session_key": "identical", "profile": "research", "state": "idle",
                    "title": "Research",
                ],
            ]
        ])
        #expect(rows.count == 2)
        #expect(Set(rows.map(\.projectConversationID)).count == 2)
        let research = try #require(rows.first { $0.profileID == "research" })
        let exact = gateway.projectConversation(research, profileID: "default")
        #expect(exact.id == "identical")
        #expect(exact.profileID == "research")
        #expect(exact.title == "Research")
        let fallback = SessionSummary(id: "identical", title: "Older server", state: "idle", preview: nil)
        #expect(gateway.projectConversation(fallback, profileID: "research").title == "Older server")
    }

    @Test func failedProjectSessionReadCanRetryWithoutChangingMembership() async throws {
        let client = GatewayWorkspaceClient(label: "Retry project")
        client.projects = [["id": "project", "name": "/srv/project", "profile": "research"]]
        let gateway = SecondaryGatewayWorkspace(settings: sshSettings(), client: client)
        gateway.model.isHermesConnected = true
        gateway.start()
        defer { gateway.stop() }
        try await waitUntil { !gateway.isRefreshing }
        let project = try #require(gateway.projects.first)

        client.projectSessionReadsFail = true
        await gateway.loadSessions(in: project)
        #expect(gateway.projectSessions[project.id] == .failed(safeMessage: "Could not load project chats."))
        client.projectSessionReadsFail = false
        await gateway.loadSessions(in: project)
        let rows = gateway.sessions(in: project)
        #expect(rows.first?.title == "Recovered conversation")
        #expect(rows.first?.profileID == "research")
        let requests = client.requests.filter { $0.method == "projects.project_sessions" }
        #expect(requests.count == 2)
        #expect(requests.allSatisfy { $0.params["profile"] as? String == "research" })
    }

    @Test func newProjectChatUsesTheRemoteDirectoryAndProjectProfile() async throws {
        let client = GatewayWorkspaceClient(label: "project")
        client.projects = [["id": "project", "name": "/srv/project", "profile": "research"]]
        let workspace = SecondaryGatewayWorkspace(
            settings: settings("Project", host: "project.example"), client: client)
        defer { workspace.stop() }
        workspace.model.isHermesConnected = true
        workspace.start()
        try await waitUntil { !workspace.isRefreshing }
        let project = try #require(workspace.projects.first)
        workspace.newChat(in: project)
        workspace.model.draft = "Use the project's working directory"
        workspace.model.send()
        try await waitUntil { client.requests.contains { $0.method == "prompt.submit" } }
        let create = try #require(client.requests.first { $0.method == "session.create" })
        #expect(create.params["cwd"] as? String == "/srv/project")
        #expect(create.params["profile"] as? String == "research")
        #expect(create.params["cwd_explicit"] as? Bool == true)
        #expect(workspace.model.sessionProfileID == "research")
        #expect(workspace.model.sessionWorkspace?.repositoryPath == nil)
    }

    @Test func newSidebarChatUsesTheFilteredRemoteProfile() async throws {
        let client = GatewayWorkspaceClient(label: "remote")
        let workspace = SecondaryGatewayWorkspace(settings: sshSettings(), client: client)
        defer { workspace.stop() }
        workspace.model.isHermesConnected = true
        workspace.start()
        try await waitUntil { workspace.canStartChat }
        workspace.model.sessionProfileID = "default"

        workspace.newChat(profileID: "kite")
        workspace.model.draft = "Check the brief"
        workspace.model.send()
        try await waitUntil { client.requests.contains { $0.method == "session.create" } }
        let request = try #require(client.requests.first { $0.method == "session.create" })
        #expect(request.params["profile"] as? String == "kite")
    }

    private func settings(_ name: String, host: String) -> GatewayConnectionSettings {
        var value = GatewayConnectionSettings()
        value.name = name
        value.mode = .remote
        value.remoteURL = "https://" + host
        value.authentication = .signIn
        return value
    }

    private func sshSettings() -> GatewayConnectionSettings {
        var value = GatewayConnectionSettings()
        value.name = "Tailscale"
        value.mode = .ssh
        value.sshHost = "remote.example"
        value.sshUser = "developer"
        value.remoteProfile = "research"
        return value
    }

    private func makePeerBotFixture() async throws -> PeerBotFixture {
        let suite = "GatewayWorkspaceTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let store = GatewayConnectionStore(defaults: defaults, environment: [:])
        var local = store.launchSettings
        local.name = "Macbook"
        try await store.save(local, token: "")
        let settings = try await store.saveAlongside(sshSettings(), token: "")
        let mainRPC = GatewayWorkspaceClient(label: "Pilot")
        let sshRPC = GatewayWorkspaceClient(label: "Pilot")
        let activity = FileManager.default.temporaryDirectory.appendingPathComponent(suite + ".bot-activity.json")
        let main = DockModel(
            defaults: defaults, initialSessionID: "identical", botActivityFileURL: activity,
            loadArchives: false, rpcClient: mainRPC,
            secondaryGatewaySettings: local)
        main.isHermesConnected = true
        let workspaces = GatewayWorkspaces { settings in
            let workspace = SecondaryGatewayWorkspace(settings: settings, client: sshRPC)
            workspace.model.isHermesConnected = true
            return workspace
        }
        workspaces.start(store: store, primaryModel: main)
        let ssh = try #require(workspaces.workspace(settings.id))
        await main.botMode.refreshNow(force: true)
        try await waitUntil { ssh.bots.inventory.availability == .ready }
        return PeerBotFixture(
            suite: suite, defaults: defaults, store: store, workspaces: workspaces, main: main, ssh: ssh,
            mainRPC: mainRPC, sshRPC: sshRPC)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition())
    }
}

@MainActor
private struct PeerBotFixture {
    let suite: String
    let defaults: UserDefaults
    let store: GatewayConnectionStore
    let workspaces: GatewayWorkspaces
    let main: DockModel
    let ssh: SecondaryGatewayWorkspace
    let mainRPC: GatewayWorkspaceClient
    let sshRPC: GatewayWorkspaceClient

    func close() {
        sshRPC.onBotResume = nil
        workspaces.stop()
        main.shutdown()
        try? FileManager.default.removeItem(at: main.botActivityStore.fileURL)
        defaults.removePersistentDomain(forName: suite)
    }
}

@MainActor
private final class GatewayWorkspaceClient: HermesRPCClientProtocol {
    var savedHistory: [[String: Any]] = []
    var historyOffsets: [Int] = []
    var previewLimit = 100
    var historyLimit = 100
    var onEvent: ((String, [String: Any]) -> Void)?
    var label: String
    var projects: [[String: Any]] = []
    var previewText: String?
    var canBrowseFiles = false
    var canMintTerminalTicket = false
    var sessionReadsFail = false
    var projectSessionReadsFail = false
    var savedChatIsHidden = false
    var savedChatRootTitle = ""
    var onBotResume: (() -> Void)?
    var onPromptSubmit: (() -> Void)?
    var slashExecError: NSError?
    var onCompleteSlash: (() -> Void)?
    var imageUploadReceipt: [String: Any] = ["attached": true, "path": "/legacy-cache/image.png"]
    var botResumeProfile = "default"
    private(set) var inspectorReads = [String]()
    private(set) var inspectorWrites = [String]()
    private let usage: Int
    private(set) var pinned = false
    private(set) var requests: [(method: String, params: [String: Any])] = []

    init(label: String, usage: Int = 0) {
        self.label = label
        self.usage = usage
    }
    func connect() async throws {}
    var stalledTransport = false
    private(set) var closeCount = 0
    func close() {
        closeCount += 1
        stalledTransport = false
    }

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        requests.append((method, params))
        switch method {
        case "session.list":
            if stalledTransport || sessionReadsFail { throw HermesGateway.GatewayError.disconnected }
            return ["sessions": [[String: Any]]()]
        case "projects.tree":
            return ["projects": projects]
        case "projects.project_sessions":
            if projectSessionReadsFail { throw HermesGateway.GatewayError.disconnected }
            return [
                "project": ["id": params["project_id"] as? String ?? ""],
                "sessions": [["id": "recovered", "title": "Recovered conversation", "state": "idle"]],
            ]
        case "model.options":
            return ["providers": [[String: Any]]()]
        case "profiles.list":
            return [
                "profiles": [
                    [
                        "id": "default", "display_name": label, "is_default": true,
                        "ui_meta": ["hermes-bots": ["sectionId": "same", "sectionName": "\(label) folder"]],
                    ]
                ]
            ]
        case "session.resume":
            if params["session_id"] as? String == BotService.canonicalBotChatTitle {
                onBotResume?()
                return [
                    "session_id": "bot-runtime", "session_key": BotService.canonicalBotChatTitle,
                    "profile": botResumeProfile, "messages": [],
                ]
            }
            return ["session_id": "identical", "session_key": "identical", "profile": "default", "messages": []]
        case "session.create":
            return ["session_id": "created", "profile": params["profile"] ?? "default", "cwd": params["cwd"] ?? "/"]
        case "complete.slash":
            if params["cwd"] != nil {
                throw NSError(domain: "Hermes", code: 1, userInfo: ["HermesReason": "invalid_params"])
            }
            onCompleteSlash?()
            return ["items": [["text": "fixture:run", "kind": "skill"]]]
        case "slash.exec":
            if let slashExecError { throw slashExecError }
            return ["output": "Command output"]
        case "command.dispatch":
            return ["type": "skill", "message": "Expanded skill input"]
        case "prompt.submit":
            onPromptSubmit?()
            return ["status": "streaming"]
        case "session.interrupt":
            return ["status": "interrupted"]
        case "image.attach_bytes":
            return imageUploadReceipt
        case "approval.respond":
            return ["resolved": 1]
        default:
            return [:]
        }
    }

    func fetchHTTPData(_ path: String, timeout: TimeInterval) async throws -> Data {
        guard path.hasPrefix("/api/files/download?") else {
            return try JSONSerialization.data(withJSONObject: await fetchHTTP(path))
        }
        inspectorReads.append(path)
        guard let previewText else { throw HermesGateway.GatewayError.httpError(413) }
        return Data(previewText.utf8)
    }

    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        if path.hasPrefix("/api/files/read?") {
            inspectorReads.append(path)
            if let previewText {
                let data = Data(previewText.utf8)
                return ["size": data.count, "data_url": "data:text/plain;base64," + data.base64EncodedString()]
            }
            throw HermesGateway.GatewayError.httpError(404)
        }
        if path.hasPrefix("/api/files?") {
            inspectorReads.append(path)
            guard canBrowseFiles else { throw HermesGateway.GatewayError.httpError(403) }
            return ["path": "/srv/project", "entries": [[String: Any]]()]
        }
        if path.hasPrefix("/api/analytics/usage?") {
            return ["totals": ["total_input": usage], "daily": [[String: Any]]()]
        }
        if path.hasPrefix("/api/analytics/models?") { return ["models": [[String: Any]]()] }
        if path.hasPrefix("/api/sessions/identical/mutation-snapshot") {
            return ["session_id": "identical", "exists": true, "runtime_revision": 1, "runtime_generation": 1]
        }
        if path.hasPrefix("/api/profiles/sessions/sidebar?") {
            if !savedHistory.isEmpty { return ["recents": ["sessions": Array(savedHistory.prefix(previewLimit))]] }
            return [
                "recents": [
                    "sessions": [
                        [
                            "id": "identical", "profile": "default", "title": label, "message_count": 1,
                            "source": "desktop", "hidden": savedChatIsHidden, "root_title": savedChatRootTitle,
                        ]
                    ]
                ]
            ]
        }
        if path.hasPrefix("/api/profiles/sessions?"), !savedHistory.isEmpty {
            let items = URLComponents(string: path)?.queryItems
            let offset = Int(items?.first { $0.name == "offset" }?.value ?? "") ?? 0
            historyOffsets.append(offset)
            let profile = items?.first { $0.name == "profile" }?.value
            let rows = savedHistory.filter { profile == "all" || $0["profile"] as? String == profile }
            return ["sessions": Array(rows.dropFirst(offset).prefix(historyLimit)), "total": rows.count]
        }
        return ["messages": [[String: Any]](), "total": 0]
    }

    func sendHTTP(_ method: String, path: String, body: [String: Any]) async throws -> [String: Any] {
        if path.hasPrefix("/api/webapp/socket-ticket") {
            inspectorWrites.append(method + " " + path)
            guard canMintTerminalTicket else { throw HermesGateway.GatewayError.httpRefused(404, "Unavailable") }
            return ["ticket": "fixture"]
        }
        if method == "PATCH", path == "/api/sessions/identical", body["profile"] as? String == "default" {
            pinned = body["pinned"] as? Bool ?? false
            return ["ok": true]
        }
        return [:]
    }
}
