import AppKit
import Combine
import Foundation
import SwiftUI
import Testing
import WebKit

@testable import Herm

@MainActor
struct SessionBrowserTests {
    @Test func remountingBrowserReusesTheNativePageAndDetachesOnlyItsOwnContainer() {
        let key = SessionBrowserKey(profileID: nil, sessionID: "retained-page")
        let browser = BrowserController(key: key, dataStore: .nonPersistent())
        let web = browser.web
        let first = BrowserPageContainer(web: web, viewport: .fit)
        BrowserWebView.dismantleNSView(first, coordinator: ())
        #expect(web.superview == nil)
        #expect(browser.webView === web)
        let second = BrowserPageContainer(web: browser.web, viewport: .fit)
        BrowserWebView.dismantleNSView(first, coordinator: ())
        #expect(web.superview === second)
    }

    @Test func selectingChatsDoesNotStartChromium() {
        let store = SessionBrowserStore()
        let model = DockModel(initialSessionID: "chat-a", loadArchives: false, rpcClient: BrowserHandoffRPCClient())
        let first = SessionBrowserKey(profileID: model.profileScopeID, sessionID: "chat-a")
        store.activate(model: model)
        #expect(store.workspace(for: first).agent.state == .off)
        model.sessionStorageID = "chat-b"
        store.activate(model: model, reconnect: true)
        let second = SessionBrowserKey(profileID: model.profileScopeID, sessionID: "chat-b")
        #expect(store.workspace(for: second).agent.state == .off)
        #expect(!store.workspace(for: second).primary.hasWebView)
    }

    @Test func onlyTurnMethodsPrepareTheBrowser() {
        #expect(HermesGateway.shouldPrepareBrowser(for: HermesFeatureIDs.ID.promptSubmit.rawValue))
        #expect(HermesGateway.shouldPrepareBrowser(for: HermesFeatureIDs.ID.promptBackground.rawValue))
        #expect(HermesGateway.shouldPrepareBrowser(for: HermesFeatureIDs.ID.promptBtw.rawValue))
        #expect(!HermesGateway.shouldPrepareBrowser(for: HermesFeatureIDs.ID.sessionResume.rawValue))
        #expect(!HermesGateway.shouldPrepareBrowser(for: HermesFeatureIDs.ID.browserManage.rawValue))
    }

    @Test func concurrentTurnsShareAProfileHandoffAndReconnectOnANewGateway() async {
        let client = BrowserHandoffRPCClient()
        let browser = AgentBrowser(profileID: "cold-profile")
        _ = browser.browserDidStart(endpoint: client.endpoint)
        client.holdStatus = true
        let connection = UUID()
        let first = Task { await browser.prepareForTurn(client: client, connection: connection) }
        await client.waitForStatus()
        // The main actor releases status only after the second call suspends.
        let release = Task { @MainActor in client.releaseStatus() }
        let second = await browser.prepareForTurn(client: client, connection: connection)
        await release.value
        #expect(await first.value == browser.lifecycleGeneration)
        #expect(second == browser.lifecycleGeneration)
        #expect(client.requests.compactMap { $0["action"] as? String } == ["status", "connect"])
        #expect(client.requests.allSatisfy { $0["profile"] as? String == "cold-profile" })
        await browser.prepareForTurn(client: client, connection: UUID())
        #expect(client.requests.compactMap { $0["action"] as? String } == ["status", "connect", "status"])
    }

    @Test func warmUnattachedTurnSkipsHandoffButAttachedTurnRevalidates() async {
        let client = BrowserHandoffRPCClient()
        let browser = AgentBrowser(profileID: "warm-profile")
        _ = browser.browserDidStart(endpoint: client.endpoint)
        let connection = UUID()
        let first = await browser.prepareForTurn(client: client, connection: connection, requiresAttachedTab: false)
        #expect(first == browser.lifecycleGeneration)
        #expect(client.requests.count == 2)
        let warm = await browser.prepareForTurn(client: client, connection: connection, requiresAttachedTab: false)
        #expect(warm == first)
        #expect(client.requests.count == 2)
        let attached = await browser.prepareForTurn(client: client, connection: connection, requiresAttachedTab: true)
        #expect(attached == first)
        #expect(client.requests.count == 3)
    }

    @Test func exactSharedTargetMustSurviveTheCurrentProfileHandoff() async throws {
        let client = BrowserHandoffRPCClient()
        let browser = AgentBrowser(profileID: "bot")
        _ = browser.browserDidStart(endpoint: client.endpoint)
        let owner = SessionBrowserKey(profileID: "bot", sessionID: "owned-chat")
        let connection = UUID()
        for id in ["exact", "lookalike"] {
            browser.handle(
                "Target.targetInfoChanged",
                [
                    "targetInfo": [
                        "type": "page", "targetId": id, "url": "https://example.com/same-page",
                    ]
                ], nil)
        }
        let first = try #require(await browser.prepareForTurn(client: client, connection: connection))
        let old = ChatContext.SharedBrowserTab(owner: owner, generation: first, targetID: "exact")
        var sent = 0
        func admit(_ tab: ChatContext.SharedBrowserTab, generation: UUID?, current: Bool = true) throws {
            try HermesGateway.checkPromptAdmission(
                [tab], profile: owner.profileID, handoff: generation.map { (browser, $0) }, connectionIsCurrent: current
            )
            sent += 1
        }
        try admit(old, generation: first)
        #expect(throws: PromptAdmissionError.self) { try admit(old, generation: first, current: false) }

        client.holdStatus = true
        let stale = Task { await browser.prepareForTurn(client: client, connection: connection) }
        await client.waitForStatus()
        client.endpoint = "http://127.0.0.1:19334"
        let rebound = browser.browserDidStart(endpoint: client.endpoint)
        client.releaseStatus()
        #expect(await stale.value == nil)
        #expect(await rebound?.value == true)
        let second = try #require(await browser.prepareForTurn(client: client, connection: connection))
        #expect(second != first)
        #expect(
            client.requests.compactMap { $0["action"] as? String }
                == ["status", "connect", "status", "status", "connect", "status"])
        #expect(throws: PromptAdmissionError.self) { try admit(old, generation: second) }
        let fresh = ChatContext.SharedBrowserTab(owner: owner, generation: second, targetID: "exact")
        try admit(fresh, generation: second)
        browser.handle("Target.targetDestroyed", ["targetId": "exact"], nil)
        #expect(throws: PromptAdmissionError.self) { try admit(fresh, generation: second) }
        #expect(sent == 2)
        #expect(client.requests.allSatisfy { $0["profile"] as? String == "bot" })
    }

    @Test(arguments: [false, true])
    func refusedOrMismatchedHandoffCannotAdmitSharedTab(mismatched: Bool) async throws {
        let client = BrowserHandoffRPCClient()
        client.connectResult = ["connected": mismatched, "url": "http://127.0.0.1:19999"]
        let browser = AgentBrowser(profileID: nil)
        _ = browser.browserDidStart(endpoint: client.endpoint)
        let handoff = await browser.prepareForTurn(client: client, connection: UUID())
        #expect(handoff == nil)
        #expect(browser.handoffFailed)
        let tab = ChatContext.SharedBrowserTab(
            owner: .init(profileID: nil, sessionID: "chat"), generation: browser.lifecycleGeneration, targetID: "t")
        #expect(throws: PromptAdmissionError.self) {
            try HermesGateway.checkPromptAdmission(
                [tab], profile: nil, handoff: handoff.map { (browser, $0) }, connectionIsCurrent: true)
        }
        try HermesGateway.checkPromptAdmission([], profile: nil, handoff: nil, connectionIsCurrent: true)
    }

    @Test func rejectedSharedTabRestoresTheComposerDraft() async {
        let client = BrowserHandoffRPCClient()
        let model = DockModel(initialSessionID: "draft-chat", loadArchives: false, rpcClient: client)
        let tab = ChatContext.SharedBrowserTab(
            owner: .init(profileID: nil, sessionID: "draft-chat"), generation: UUID(), targetID: "old-tab")
        var attachment = BrowserPageContext.make(
            url: "https://example.com/", title: "Page", targetID: "old-tab", selection: "")
        attachment.sharedBrowserTab = tab
        model.draft = "Keep this draft"
        model.attachedContexts = [attachment]
        let failure = await withCheckedContinuation { continuation in
            model.send(onSubmission: { continuation.resume(returning: $0) })
        }
        #expect(failure == PromptAdmissionError.sharedBrowserUnavailable.errorDescription)
        #expect(model.draft == "Keep this draft")
        #expect(model.attachedContexts.first?.sharedBrowserTab == tab)
        #expect(model.pendingSessionSends.isEmpty)
        #expect(client.requests.isEmpty)
    }

    @Test func restoredTabsStayDormantUntilMaterialized() throws {
        let workspace = SessionBrowserWorkspace(key: .init(profileID: "restore-\(UUID())", sessionID: "restore-tabs"))
        var publications = 0
        let subscription = workspace.$extras.dropFirst().sink { _ in publications += 1 }
        defer { subscription.cancel() }
        workspace.restoreExtraTabs(["https://example.com/a", "file:///tmp/local", "https://example.com/b"])
        #expect(workspace.extras.map(\.address) == ["https://example.com/a", "https://example.com/b"])
        #expect(!workspace.primary.hasWebView)
        #expect(workspace.extras.allSatisfy { !$0.hasWebView })
        #expect(workspace.isInUse)
        workspace.restoreExtraTabs(["https://example.com/duplicate"])
        #expect(workspace.extras.count == 2)
        #expect(publications == 1)
        let selected = try #require(workspace.extras.first)
        let untouched = try #require(workspace.extras.last)
        _ = selected.web
        #expect(selected.hasWebView)
        #expect(!untouched.hasWebView)
        workspace.closeTab(untouched.id)
        #expect(!untouched.hasWebView)
        #expect(workspace.extras.map(\.id) == [selected.id])
    }

    @Test func agentDisplayUsesAPointerForTheHorsePrefix() {
        for title in ["🐴 Compliance", "🐎 Compliance", "🎠\u{FE0F} Compliance"] {
            let label = SessionBrowserWorkspace.agentTabLabel(title)
            #expect(label.title == "Compliance")
            #expect(label.icon == .cursorClick)
        }
        let ordinary = SessionBrowserWorkspace.agentTabLabel("Riding 🐴 Center")
        #expect(ordinary.title == "Riding 🐴 Center")
        #expect(ordinary.icon == .globe)
    }

    @Test func onlyRealPagesCountAsLoaded() {
        // Suspending an unloaded tab must not load about:blank: that launches a web process.
        #expect(!SessionBrowserWorkspace.hasLoadedPage(nil))
        #expect(!SessionBrowserWorkspace.hasLoadedPage(URL(string: "about:blank")))
        #expect(SessionBrowserWorkspace.hasLoadedPage(URL(string: "https://example.com")))
    }

    @Test func copiedSignInsOnlyReachTheirOwnSite() throws {
        let cookie = { (domain: String) in
            BrowserCookie(cdp: ["name": "sid", "value": "v", "domain": domain, "path": "/", "secure": true])!
        }
        #expect(cookie(".onlinejobs.ph").matches(host: "www.onlinejobs.ph"))
        #expect(cookie(".onlinejobs.ph").matches(host: "onlinejobs.ph"))
        #expect(!cookie(".onlinejobs.ph").matches(host: "evilonlinejobs.ph"))
        #expect(cookie("www.onlinejobs.ph").matches(host: "www.onlinejobs.ph"))
        #expect(!cookie("www.onlinejobs.ph").matches(host: "app.www.onlinejobs.ph"))
        let http = try #require(cookie(".onlinejobs.ph").httpCookie)
        #expect(http.isSecure && http.domain == ".onlinejobs.ph")
        #expect(BrowserCookie(http: http) == cookie(".onlinejobs.ph"))
    }

    @Test func webKitSignInsStayWithinTheirProfile() {
        let main = SessionBrowserWorkspace.dataStoreID(for: nil)
        let bot = SessionBrowserWorkspace.dataStoreID(for: "bot")
        #expect(main == UUID(uuidString: "DA9890F2-CB88-46F5-9F29-97475D8B7B7B"))
        #expect(bot != main && bot != SessionBrowserWorkspace.dataStoreID(for: "work"))
        #expect(bot == SessionBrowserWorkspace.dataStoreID(for: "bot"))
        #expect(SessionBrowserWorkspace.isDataStoreID(main) && SessionBrowserWorkspace.isDataStoreID(bot))
        #expect(!SessionBrowserWorkspace.isDataStoreID(UUID(uuidString: "3F8FB5D9-46ED-4CB8-95AE-3B0E38EB30F5")!))
    }

    @Test func chromeOwnTabsAreUnsolicited() {
        let page = { (url: String) in AgentBrowser.Page(info: ["type": "page", "targetId": "t", "url": url])! }
        #expect(page("chrome://settings/help").isUnsolicited)
        #expect(page("chrome://whats-new/").isUnsolicited)
        #expect(!page("https://www.onlinejobs.ph/apply").isUnsolicited)
        #expect(!page("about:blank").isUnsolicited)
        #expect(!page("about:blank").hasDestination)
        #expect(!page("").hasDestination)
        #expect(page("https://www.onlinejobs.ph/apply").hasDestination)
    }

    @Test func startupNeverAttachesToUnrelatedFixedPort() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("DevToolsActivePort")
        let version = Data(#"{"webSocketDebuggerUrl":"ws://127.0.0.1:9333/devtools/browser/test-id"}"#.utf8)
        let endpoint = await AgentBrowser.startupEndpoint(file) { _ in version }
        #expect(endpoint == nil)
        try "9333\n/devtools/browser/owned-id\n".write(to: file, atomically: true, encoding: .utf8)
        let rejected = await AgentBrowser.startupEndpoint(file) { _ in version }
        #expect(rejected == nil)
        let owned = Data(#"{"webSocketDebuggerUrl":"ws://127.0.0.1:9333/devtools/browser/owned-id"}"#.utf8)
        let reused = await AgentBrowser.startupEndpoint(file) { _ in owned }
        #expect(reused?.ws.absoluteString == "ws://127.0.0.1:9333/devtools/browser/owned-id")
        var response = version
        let startup = HermAgentBrowserStartup(load: { request in
            (response, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        #expect(try await startup.endpoint(file, deadline: startup.preflightDeadline()) == nil)
        response = owned
        #expect(try await startup.endpoint(file, deadline: startup.preflightDeadline())?.ws == reused?.ws)
    }
    @Test func sessionSwitchesRetainBrowsersAndShareSignIns() {
        let store = SessionBrowserStore()
        let a = SessionBrowserKey(profileID: nil, sessionID: "a")
        let b = SessionBrowserKey(profileID: nil, sessionID: "b")
        let first = store.workspace(for: a)
        let extra = first.addTab()
        let second = store.workspace(for: b)
        let returned = store.workspace(for: a)

        #expect(returned === first)
        #expect(returned.primary.web === first.primary.web)
        #expect(returned.agent === first.agent)
        #expect(returned.extras.first === extra)
        // Hermes connects one browser per profile; its sessions share that Chrome.
        #expect(first.agent === second.agent)
        #expect(
            first.primary.web.configuration.websiteDataStore
                === second.primary.web.configuration.websiteDataStore)
        #expect(first.primary.web.configuration.websiteDataStore.isPersistent)
        #expect(
            first.primary.web.configuration.websiteDataStore === extra.web.configuration.websiteDataStore)
        first.closeTab(extra.id)
        #expect(first.extras.isEmpty)
        #expect(store.workspace(for: b) === second)
    }

    @Test func leavingReleasesOnlyUnusedBrowsers() {
        let store = SessionBrowserStore()
        let unused = SessionBrowserKey(profileID: nil, sessionID: "unused")
        let tabbed = SessionBrowserKey(profileID: nil, sessionID: "tabbed")
        let presented = SessionBrowserKey(profileID: nil, sessionID: "presented")
        let released = store.workspace(for: unused)
        let withTab = store.workspace(for: tabbed)
        _ = withTab.addTab()
        let shown = store.workspace(for: presented)
        store.presentation = presented

        for key in [unused, tabbed, presented] { store.releaseIfUnused(key) }

        #expect(!released.isInUse)
        #expect(store.workspace(for: unused) !== released)
        #expect(store.workspace(for: tabbed) === withTab)
        #expect(store.workspace(for: presented) === shown)
    }

    @Test func profileBrowserOutlivesItsSessionsUntilTheLastGoes() {
        let store = SessionBrowserStore()
        let a = SessionBrowserKey(profileID: nil, sessionID: "a")
        let agent = store.workspace(for: a).agent
        _ = store.workspace(for: SessionBrowserKey(profileID: nil, sessionID: "b"))
        store.delete(a)
        #expect(store.workspace(for: SessionBrowserKey(profileID: nil, sessionID: "b")).agent === agent)
        store.delete(SessionBrowserKey(profileID: nil, sessionID: "b"))
        #expect(store.workspace(for: a).agent !== agent)
    }

    @Test func deletingReleasedSessionStopsOnlyItsLastProfileBrowser() async throws {
        let client = BrowserHandoffRPCClient()
        let model = DockModel(
            defaults: UserDefaults(suiteName: UUID().uuidString)!, initialSessionID: "a", loadArchives: false,
            rpcClient: client)
        model.profileScopeID = "first"
        defer { model.delegationMonitoringTask?.cancel() }
        let store = SessionBrowserStore()
        let first = try #require(model.browserSessionKey)
        store.activate(model: model)
        let agent = store.workspace(for: first).agent
        await agent.browserDidStart(endpoint: client.endpoint)?.value
        model.sessionStorageID = "b"
        store.activate(model: model)
        let second = try #require(model.browserSessionKey)
        store.delete(first)
        #expect(agent.state == .running)
        model.profileScopeID = "other"
        store.activate(model: model)
        store.delete(second)
        #expect(agent.state == .off)
        let foreground = store.workspace(for: try #require(model.browserSessionKey)).agent
        await foreground.browserDidStart(endpoint: client.endpoint)?.value
        #expect(
            client.requests.contains {
                $0["action"] as? String == "disconnect" && $0["profile"] as? String == "first"
            })
        foreground.stop()
    }

    @Test func reapsOnlyOrphanedAgentBrowserChromes() {
        let root = "/Users/me/Library/Application Support/Herm/AgentBrowser"
        let chrome = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome --headless=new"
        let ps = """
              3099     1 \(chrome) --user-data-dir=\(root)/abc --no-first-run
              3148  3099 Google Chrome Helper --user-data-dir=\(root)/abc
             10580 75208 \(chrome) --user-data-dir=\(root)/def
               500     1 \(chrome) --user-data-dir=/tmp/other
               600     1 /usr/sbin/cfprefsd agent
            """
        #expect(AgentBrowser.orphanPIDs(psOutput: ps, profileRoot: root) == [3099])
    }

    @Test func botProfilesHaveSeparateBrowserIdentities() {
        let a = SessionBrowserKey(profileID: "one", sessionID: "chat")
        let b = SessionBrowserKey(profileID: "two", sessionID: "chat")
        let store = SessionBrowserStore()
        #expect(store.workspace(for: a) !== store.workspace(for: b))
        #expect(store.workspace(for: a).agent !== store.workspace(for: b).agent)
        #expect(
            SessionBrowserKey.browserDirectory(profileID: "one") != SessionBrowserKey.browserDirectory(profileID: "two")
        )
        #expect(SessionBrowserKey.browserDirectory(profileID: "one") != a.profileDirectory)
        #expect(a.profileDirectory != b.profileDirectory)
        #expect(
            a.profileDirectory == SessionBrowserKey(profileID: "one", sessionID: "chat").profileDirectory)
        #expect(!a.profileDirectory.contains("chat"))
    }

    @Test func switchingBotChatsKeepsEachProfilesPageAndNavigation() async throws {
        let model = DockModel(
            initialSessionID: "shared-chat", loadArchives: false, rpcClient: BrowserHandoffRPCClient())
        model.profileScopeID = "workspace-profile"
        let store = SessionBrowserStore()
        let firstURL = try #require(URL(string: "https://example.com/first"))
        let secondURL = try #require(URL(string: "https://example.com/second"))
        let nextURL = try #require(URL(string: "https://example.com/next"))

        model.sessionProfileID = "bot-one"
        let firstKey = try #require(model.browserSessionKey)
        store.activate(model: model)
        let first = store.workspace(for: firstKey)
        _ = first.addTab()
        first.primary.web.loadHTMLString("<title>First profile page</title>", baseURL: firstURL)
        first.agent.navigate(firstURL)

        model.sessionProfileID = "bot-two"
        let secondKey = try #require(model.browserSessionKey)
        store.activate(model: model)
        let second = store.workspace(for: secondKey)
        _ = second.addTab()
        #expect(second.agent !== first.agent)
        #expect(second.agent.pendingURL == nil)
        second.primary.web.loadHTMLString("<title>Second profile page</title>", baseURL: secondURL)
        second.agent.navigate(secondURL)
        for _ in 0..<100 {
            if first.tabTitle() == "First profile page", second.tabTitle() == "Second profile page" { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(first.tabTitle() == "First profile page")
        #expect(second.tabTitle() == "Second profile page")

        model.sessionProfileID = "bot-one"
        store.activate(model: model)
        #expect(model.browserSessionKey == firstKey)
        #expect(store.workspace(for: firstKey).agent.pendingURL == firstURL)
        #expect(store.workspace(for: firstKey).tabTitle() == "First profile page")
        _ = try await first.primary.web.evaluateJavaScript("document.title = 'First navigated'")
        for _ in 0..<100 {
            if first.tabTitle() == "First navigated" { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        first.agent.navigate(nextURL)
        model.sessionProfileID = "bot-two"
        store.activate(model: model)
        #expect(model.browserSessionKey == secondKey)
        #expect(store.workspace(for: secondKey).agent.pendingURL == secondURL)
        #expect(store.workspace(for: secondKey).tabTitle() == "Second profile page")
        #expect(first.tabTitle() == "First navigated")
        #expect(first.agent.pendingURL == nextURL)
    }

    @Test func runtimeAliasesKeepTheStoredSessionsBrowser() {
        let model = DockModel(initialSessionID: "stored-session")
        let key = model.browserSessionKey
        model.sessionID = "runtime-alias"
        #expect(model.browserSessionKey == key)
    }

    @Test(arguments: ["browser-bot-a", "browser-bot-b"])
    func browserHandoffAndDisconnectStayInTheSelectedProfile(profile: String) async throws {
        let client = BrowserHandoffRPCClient()
        let suite = "BrowserHandoffTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DockModel(defaults: defaults, initialSessionID: "browser-chat", rpcClient: client)
        model.profileScopeID = "workspace-profile"
        model.sessionProfileID = profile
        defer { model.delegationMonitoringTask?.cancel() }

        try await model.setHermesBrowser(cdpURL: client.endpoint)
        try await model.setHermesBrowser(cdpURL: nil)

        #expect(!client.requests.isEmpty)
        for request in client.requests {
            #expect(request["profile"] as? String == profile)
        }
    }

    @Test func browserHandoffLifecyclePreservesRunningBrowserAndIgnoresStaleCompletion() async throws {
        let client = BrowserHandoffRPCClient()
        let suite = "BrowserHandoffTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DockModel(defaults: defaults, initialSessionID: "browser-chat", rpcClient: client)
        model.profileScopeID = "lifecycle-test"
        defer { model.delegationMonitoringTask?.cancel() }
        let browser = AgentBrowser(profileID: "lifecycle-test")
        browser.model = model
        client.statusFails = true
        let failed = browser.browserDidStart(endpoint: client.endpoint)
        await failed?.value
        #expect(browser.state == .running)
        #expect(browser.handoffFailed)
        client.statusFails = false
        let retry = browser.reconnectHermes()
        await retry?.value
        #expect(browser.state == .running)
        #expect(!browser.handoffFailed)
        client.holdStatus = true
        client.statusFails = true
        let switched = browser.reconnectHermes()
        await client.waitForStatus()
        model.profileScopeID = "other-profile"
        client.releaseStatus()
        await switched?.value
        #expect(browser.handoffFailed)
        model.profileScopeID = "lifecycle-test"
        client.holdStatus = true
        client.statusFails = true
        let stale = browser.reconnectHermes()
        await client.waitForStatus()
        browser.stop()
        let restarted = browser.browserDidStart(endpoint: client.endpoint)
        client.statusFails = false
        client.releaseStatus(keepHolding: true)
        await stale?.value
        await client.waitForStatus()
        #expect(browser.state == .running)
        #expect(!browser.handoffFailed)
        client.releaseStatus()
        await restarted?.value
        #expect(!browser.handoffFailed)
        browser.stop()
    }

    @Test func backgroundBrowserHandoffAndDeletionKeepTheirOwner() async throws {
        let client = BrowserHandoffRPCClient()
        let model = DockModel(initialSessionID: "chat", loadArchives: false, rpcClient: client)
        model.profileScopeID = "workspace"
        model.sessionProfileID = "first"
        defer { model.delegationMonitoringTask?.cancel() }
        let browser = AgentBrowser(profileID: "first")
        browser.model = model
        model.sessionProfileID = "second"
        let handoff = browser.browserDidStart(endpoint: client.endpoint)
        await handoff?.value
        browser.stop()
        let foreground = AgentBrowser(profileID: "second")
        foreground.model = model
        await foreground.browserDidStart(endpoint: client.endpoint)?.value
        let actions = client.requests.compactMap { $0["action"] as? String }
        let profiles = client.requests.compactMap { $0["profile"] as? String }
        #expect(actions == ["status", "connect", "disconnect", "status", "connect"])
        #expect(profiles == ["first", "first", "first", "second", "second"])
        foreground.stop()
    }

    @Test func browserHandoffDoesNotReconnectAnAlreadySharedBrowser() async throws {
        let client = BrowserHandoffRPCClient()
        client.connected = true
        let suite = "BrowserHandoffTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DockModel(defaults: defaults, initialSessionID: "browser-chat", rpcClient: client)
        model.profileScopeID = "browser-bot"
        defer { model.delegationMonitoringTask?.cancel() }

        // Gateway reconnect and repeated presentation must not reissue a destructive connect.
        try await model.setHermesBrowser(cdpURL: client.endpoint)
        try await model.setHermesBrowser(cdpURL: client.endpoint)

        let actions = client.requests.compactMap { $0["action"] as? String }
        #expect(actions == ["status", "status"])
        #expect(!actions.contains("connect"))
        #expect(!actions.contains("disconnect"))
    }

    @Test(arguments: ["disconnected", "missing-connected", "missing-url", "other", "matching"])
    func browserHandoffStatusControlsConnect(caseName: String) async throws {
        let client = BrowserHandoffRPCClient()
        switch caseName {
        case "disconnected": client.status = ["connected": false, "url": client.endpoint]
        case "missing-connected": client.status = ["url": client.endpoint]
        case "missing-url": client.status = ["connected": true]
        case "other": client.status = ["connected": true, "url": "http://127.0.0.1:19334"]
        default: client.status = ["connected": true, "url": client.endpoint]
        }
        let model = DockModel(initialSessionID: "browser-chat", rpcClient: client)
        defer { model.delegationMonitoringTask?.cancel() }
        try await model.setHermesBrowser(cdpURL: client.endpoint)
        let actions = client.requests.compactMap { $0["action"] as? String }
        #expect(actions == (caseName == "matching" ? ["status"] : ["status", "connect"]))
        if caseName != "matching" { #expect(client.requests.last?["url"] as? String == client.endpoint) }
    }

    @Test func browserHandoffStatusFailureDoesNotConnect() async throws {
        let client = BrowserHandoffRPCClient()
        client.statusFails = true
        let model = DockModel(initialSessionID: "browser-chat", rpcClient: client)
        defer { model.delegationMonitoringTask?.cancel() }
        await #expect(throws: HermesGateway.GatewayError.self) {
            try await model.setHermesBrowser(cdpURL: client.endpoint)
        }
        #expect(client.requests.compactMap { $0["action"] as? String } == ["status"])
    }

    @Test func browserHandoffCapturesProfileDuringStatus() async throws {
        let client = BrowserHandoffRPCClient()
        let model = DockModel(initialSessionID: "browser-chat", rpcClient: client)
        model.profileScopeID = "workspace-profile"
        model.sessionProfileID = "original-profile"
        client.holdStatus = true
        defer { model.delegationMonitoringTask?.cancel() }
        let browser = AgentBrowser(profileID: "original-profile")
        browser.model = model
        let handoff = browser.browserDidStart(endpoint: client.endpoint)
        await client.waitForStatus()
        model.profileScopeID = "new-profile"
        model.sessionProfileID = "new-profile"
        client.releaseStatus()
        await handoff?.value
        #expect(client.requests.compactMap { $0["profile"] as? String } == ["original-profile", "original-profile"])
        browser.stop()
    }

    @Test(arguments: [nil, ""] as [String?])
    func browserHandoffDefaultScopeAndDisconnect(profile: String?) async throws {
        let client = BrowserHandoffRPCClient()
        let model = DockModel(
            defaults: UserDefaults(suiteName: UUID().uuidString)!, initialSessionID: "browser-chat", rpcClient: client)
        model.profileScopeID = profile
        defer { model.delegationMonitoringTask?.cancel() }
        try await model.setHermesBrowser(cdpURL: client.endpoint)
        try await model.setHermesBrowser(cdpURL: nil)
        #expect(client.requests.compactMap { $0["action"] as? String } == ["status", "connect", "disconnect"])
        #expect(client.requests.allSatisfy { $0["profile"] == nil })
    }

    @Test(arguments: [true, false])
    func browserHandoffRejectedConnectReportsError(withMessage: Bool) async throws {
        let client = BrowserHandoffRPCClient()
        client.connectResult = withMessage ? ["connected": false, "messages": ["rejected"]] : ["connected": false]
        let model = DockModel(initialSessionID: "browser-chat", rpcClient: client)
        defer { model.delegationMonitoringTask?.cancel() }
        do {
            try await model.setHermesBrowser(cdpURL: client.endpoint)
            Issue.record("Expected rejected connection")
        } catch {
            let expected = withMessage ? "rejected" : "Hermes could not connect to the browser."
            #expect(error.localizedDescription == expected)
        }
    }

    @Test func liveDocumentAndFormSurviveSessionSwitchAndViewRecreation() async throws {
        let store = SessionBrowserStore()
        let a = SessionBrowserKey(profileID: nil, sessionID: "a")
        let first = store.workspace(for: a)
        let tab = first.addTab()
        let web = tab.web
        web.loadHTMLString(
            "<input id='draft'><script>window.pageToken = 'original';</script>", baseURL: nil)
        for _ in 0..<200 {
            if (try? await web.evaluateJavaScript("window.pageToken")) as? String == "original" { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        _ = try await web.evaluateJavaScript(
            "document.getElementById('draft').value = 'unfinished form'; window.pageToken = 'retained'")
        let model = DockModel(initialSessionID: "a")
        var view: SessionBrowserView? = SessionBrowserView(model: model, workspace: first, browser: tab)
        view = nil
        _ = store.workspace(for: SessionBrowserKey(profileID: nil, sessionID: "b"))
        let returned = store.workspace(for: a)
        view = SessionBrowserView(model: model, workspace: returned, browser: returned.extras[0])
        #expect(view != nil)
        #expect(try await web.evaluateJavaScript("window.pageToken") as? String == "retained")
        #expect(
            try await web.evaluateJavaScript("document.getElementById('draft').value") as? String
                == "unfinished form")
    }

    @Test func chatLinkWhileStartingKeepsItsExactDestination() throws {
        let store = SessionBrowserStore()
        let workspace = store.workspace(for: SessionBrowserKey(profileID: nil, sessionID: "chat"))
        let destination = try #require(
            URL(string: "http://localhost:5173/preview_(draft)?next=%2Ffoo%3Fa%3D1&token=a%2Bb#section-2")
        )
        // No model: the asynchronous startup exits before launching Chromium.
        workspace.agent.start()
        #expect(workspace.openLink(destination) == nil)
        _ = store.workspace(for: SessionBrowserKey(profileID: nil, sessionID: "other"))
        _ = SessionBrowserView(model: DockModel(initialSessionID: "chat"), workspace: workspace)
        #expect(workspace.agent.pendingURL == destination)
        #expect(workspace.primary.address == destination.absoluteString)
        #expect(workspace.primary.web.url == nil)
    }

    @Test func differentChatLinksKeepExistingPagesAndReuseExactDestinations() throws {
        let workspace = SessionBrowserWorkspace(key: SessionBrowserKey(profileID: nil, sessionID: "links"))
        let original = "https://example.invalid/original"
        workspace.primary.address = original
        let destination = try #require(URL(string: "https://example.invalid/preview?q=a%2Bb#section"))
        let id = try #require(workspace.openLink(destination))
        defer { for tab in workspace.extras { workspace.closeTab(tab.id) } }
        #expect(workspace.primary.address == original)
        #expect(workspace.extras.count == 1)
        #expect(workspace.extras.first?.address == destination.absoluteString)
        #expect(workspace.openLink(destination) == id)
        #expect(workspace.extras.count == 1)
        #expect(workspace.openLink(try #require(URL(string: original))) == nil)
        #expect(workspace.extras.count == 1)
        let other = try #require(URL(string: "https://example.invalid/preview?q=a%2Bb#other"))
        #expect(workspace.openLink(other) != id)
        #expect(workspace.extras.count == 2)
        #expect(workspace.extras.first?.address == destination.absoluteString)
    }

    @Test func differentChatLinkPreservesPendingAgentNavigation() throws {
        let workspace = SessionBrowserWorkspace(key: SessionBrowserKey(profileID: nil, sessionID: "pending-links"))
        defer {
            workspace.agent.stop()
            for tab in workspace.extras { workspace.closeTab(tab.id) }
        }
        let first = try #require(URL(string: "https://example.invalid/first"))
        let second = try #require(URL(string: "https://example.invalid/second"))
        workspace.agent.start()
        #expect(workspace.openLink(first) == nil)
        #expect(workspace.openLink(first) == nil)
        #expect(workspace.openLink(second) != nil)
        #expect(workspace.agent.pendingURL == first)
        #expect(workspace.primary.address == first.absoluteString)
    }

    @Test func browserTabTitlesFollowPageNamesAndKeepUntitledTabsGeneric() async throws {
        let workspace = SessionBrowserWorkspace(key: SessionBrowserKey(profileID: nil, sessionID: "titles"))
        let extra = workspace.addTab()
        defer { workspace.closeTab(extra.id) }
        #expect(workspace.tabTitle() == "Browser")
        #expect(workspace.tabTitle(for: extra.id, fallback: "Browser 2") == "Browser 2")
        workspace.primary.web.loadHTMLString("<title>Main page</title><p>Main</p>", baseURL: nil)
        extra.web.loadHTMLString("<title>Other page</title><p>Other</p>", baseURL: nil)
        for _ in 0..<100 {
            if workspace.tabTitle() == "Main page", workspace.tabTitle(for: extra.id) == "Other page" { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(workspace.tabTitle() == "Main page")
        #expect(workspace.tabTitle(for: extra.id) == "Other page")
        _ = try await extra.web.evaluateJavaScript("document.title = 'Renamed page'")
        for _ in 0..<100 {
            if workspace.tabTitle(for: extra.id) == "Renamed page" { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(workspace.tabTitle(for: extra.id) == "Renamed page")
        #expect(workspace.tabTitle() == "Main page")
        _ = try await extra.web.evaluateJavaScript("document.title = 'https://example.invalid/'")
        for _ in 0..<100 {
            if workspace.tabTitle(for: extra.id, fallback: "Browser 2") == "Browser 2" { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(workspace.tabTitle(for: extra.id, fallback: "Browser 2") == "Browser 2")
    }

    @Test func retryAfterFailedStartupKeepsPendingDestination() async throws {
        let store = SessionBrowserStore()
        let agent = store.workspace(for: SessionBrowserKey(profileID: nil, sessionID: "retry")).agent
        defer { agent.stop() }
        let destination = try #require(URL(string: "https://main.herm-landing.localhost:8743/"))
        agent.start()
        agent.navigate(destination)
        for _ in 0..<100 {
            if case .failed = agent.state { break }
            await Task.yield()
        }
        guard case .failed = agent.state else {
            Issue.record("Expected startup to fail without a model")
            return
        }
        agent.start()
        #expect(agent.state == .starting)
        #expect(agent.pendingURL == destination)
        agent.start()
        #expect(agent.state == .starting)
        #expect(agent.pendingURL == destination)
    }

    @Test func markdownClicksRouteTheExactDestinationToTheirHost() throws {
        let destination = try #require(
            URL(string: "https://example.com/a_(b)?next=%2Fx%3Fy%3D1&token=a%2Bb#part-2"))
        let rendered = NativeMarkdownMessageView.Coordinator.attributedString(
            for: "[Open preview](\(destination.absoluteString))")
        let range = (rendered.string as NSString).range(of: "Open preview")
        let link = try #require(rendered.attribute(.link, at: range.location, effectiveRange: nil))
        let expected = (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
        #expect(expected == destination)
        var received: [URL] = []
        let action = OpenURLAction {
            received.append($0)
            return .handled
        }
        let inline = NativeMarkdownTextView()
        inline.markdownOpenURL = action
        inline.clicked(onLink: link, at: range.location)
        let document = NativeMarkdownDocumentContainerView()
        document.markdownOpenURL = action
        let section = NativeMarkdownTextSectionView()
        document.addSubview(section)
        section.clicked(onLink: link, at: range.location)
        #expect(received == [destination, destination])
    }
}

@MainActor
private final class BrowserHandoffRPCClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var endpoint = "http://127.0.0.1:19333"
    private var boundEndpoint: String?
    var connected = false
    var status: [String: Any]?
    var statusFails = false
    var connectResult: [String: Any]?
    var holdStatus = false
    private var statusStarted: CheckedContinuation<Void, Never>?
    private var statusRelease: CheckedContinuation<Void, Never>?
    private(set) var requests: [[String: Any]] = []

    func connect() async throws {}
    func close() {}

    func waitForStatus() async {
        if statusRelease != nil { return }
        await withCheckedContinuation { statusStarted = $0 }
    }

    func releaseStatus(keepHolding: Bool = false) {
        holdStatus = keepHolding
        statusRelease?.resume()
        statusRelease = nil
    }

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        guard method == "browser.manage" else { throw HermesGateway.GatewayError.malformedResponse }
        requests.append(params)
        switch params["action"] as? String {
        case "connect":
            if let connectResult { return connectResult }
            connected = true
            boundEndpoint = params["url"] as? String
        case "disconnect": connected = false
        case "status":
            let fails = statusFails
            if holdStatus {
                await withCheckedContinuation { continuation in
                    statusRelease = continuation
                    statusStarted?.resume()
                    statusStarted = nil
                }
            }
            if fails { throw HermesGateway.GatewayError.malformedResponse }
            if let status { return status }
        default: throw HermesGateway.GatewayError.malformedResponse
        }
        return ["connected": connected, "url": boundEndpoint ?? endpoint]
    }
}
