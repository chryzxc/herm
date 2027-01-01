import Combine
import CryptoKit
import WebKit

struct SessionBrowserKey: Hashable, Codable, Sendable {
    let profileID: String?
    let sessionID: String

    var profileDirectory: String { Self.hash([profileID, sessionID]) }

    /// The agent Chrome's profile, shared by the Hermes profile's sessions.
    static func browserDirectory(profileID: String?) -> String { hash([profileID]) }

    /// Sessions whose Browser tab is open, as `profileDirectory` values joined by "|".
    static let openSessionsKey = "sessionInspector.browserSessions"

    func isOpen(in raw: String) -> Bool {
        // Hash once: the inspector asks several times per redraw, over up to 50 entries.
        let id = profileDirectory
        return raw.split(separator: "|").contains { $0 == id }
    }

    func settingOpen(_ open: Bool, in raw: String) -> String {
        let id = profileDirectory
        var ids = raw.split(separator: "|").map(String.init).filter { $0 != id }
        if open { ids.append(id) }
        return ids.suffix(50).joined(separator: "|")  // ponytail: drops the oldest past 50 sessions
    }

    private static func hash(_ identity: [String?]) -> String {
        SHA256.hash(data: try! JSONEncoder().encode(identity)).map { String(format: "%02x", $0) }.joined()
    }
}

extension DockModel {
    var browserProfileID: String? { sessionProfileID ?? profileScopeID }

    var browserSessionKey: SessionBrowserKey? {
        navigationSessionID.map { SessionBrowserKey(profileID: browserProfileID, sessionID: $0) }
    }
}

/// Owns live pages independently of the inspector's SwiftUI lifetime.
@MainActor
final class SessionBrowserWorkspace: ObservableObject {
    let key: SessionBrowserKey
    let agent: AgentBrowser
    let primary: BrowserController
    @Published private(set) var extras: [BrowserController] = []
    @Published private var pageTitles: [UUID: String] = [:]
    private var titleSubscriptions: [UUID: AnyCancellable] = [:]
    /// WebKit tabs' persistent store, shared by the sessions of one Hermes profile like its agent
    /// Chrome, so signing in on one profile never reaches another's browser.
    let dataStore: WKWebsiteDataStore
    private static var dataStores: [String?: WKWebsiteDataStore] = [:]
    nonisolated private static let defaultDataStoreID = UUID(uuidString: "DA9890F2-CB88-46F5-9F29-97475D8B7B7B")!

    /// Every profile's ID starts like the default one's, so Sign Out of All Sites finds them all
    /// (and never the gateway sign-in store).
    nonisolated static func dataStoreID(for profileID: String?) -> UUID {
        guard let profileID else { return defaultDataStoreID }
        var bytes = [UInt8](SHA256.hash(data: Data(profileID.utf8)).prefix(16))
        bytes.replaceSubrange(0..<4, with: [0xDA, 0x98, 0x90, 0xF2])
        return NSUUID(uuidBytes: bytes) as UUID
    }

    nonisolated static func isDataStoreID(_ id: UUID) -> Bool {
        id.uuidString.hasPrefix(defaultDataStoreID.uuidString.prefix(8))
    }

    static func dataStore(for profileID: String?) -> WKWebsiteDataStore {
        if let existing = dataStores[profileID] { return existing }
        let store = WKWebsiteDataStore(forIdentifier: dataStoreID(for: profileID))
        dataStores[profileID] = store
        return store
    }

    static func clearSignIns() async {
        let identifiers = await WKWebsiteDataStore.allDataStoreIdentifiers
        for id in identifiers where isDataStoreID(id) {
            await WKWebsiteDataStore(forIdentifier: id).removeData(
                ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        }
        for store in dataStores.values {
            await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        }
    }

    init(key: SessionBrowserKey, agent: AgentBrowser? = nil) {
        self.key = key
        self.agent = agent ?? AgentBrowser(profileID: key.profileID)
        dataStore = Self.dataStore(for: key.profileID)
        primary = BrowserController(key: key, dataStore: dataStore)
        titleSubscriptions[primary.id] = primary.$pageTitle
            .combineLatest(self.agent.$state, self.agent.$pages, self.agent.$activeTargetID)
            .map { title, state, pages, target in
                let usesAgent = state == .starting || state == .running
                return usesAgent ? pages.first(where: { $0.id == target })?.title ?? "" : title
            }
            .removeDuplicates()
            .sink { [weak self] title in
                guard let self else { return }
                pageTitles[primary.id] = title
            }
    }

    func addTab() -> BrowserController {
        let tab = makeExtraTab()
        extras.append(tab)
        return tab
    }

    private func makeExtraTab(localPreview: Bool = false) -> BrowserController {
        let tab = BrowserController(key: key, dataStore: localPreview ? .nonPersistent() : dataStore)
        if !localPreview {
            let cookies = dataStore.httpCookieStore
            tab.prepareLoad = { [weak agent] url in await agent?.copySignIns(for: url, into: cookies) }
            tab.didLoad = { [weak agent] url in await agent?.receiveSignIns(for: url, from: cookies) }
        }
        let id = tab.id
        titleSubscriptions[id] = tab.$pageTitle
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] title in self?.pageTitles[id] = title }
        return tab
    }

    func restoreExtraTabs(_ addresses: [String]) {
        guard extras.isEmpty else { return }
        let restored = addresses.prefix(16).compactMap { address -> BrowserController? in
            guard let safe = WorkspacePresentationStore.restorableBrowserURL(address) else { return nil }
            let tab = makeExtraTab()
            tab.address = safe
            return tab
        }
        if !restored.isEmpty { extras = restored }
    }

    func closeTab(_ id: UUID) {
        titleSubscriptions.removeValue(forKey: id)?.cancel()
        pageTitles.removeValue(forKey: id)
        extras.first { $0.id == id }?.stopLoading()
        extras.removeAll { $0.id == id }
    }

    func tabTitle(for id: UUID? = nil, fallback: String = "Browser") -> String {
        let tabID = id ?? primary.id
        let rawTitle = tabID == primary.id ? primaryTabLabel.title : pageTitles[tabID] ?? ""
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty || title == "about:blank" || ["http", "https"].contains(URL(string: title)?.scheme)
            ? fallback : title
    }

    var primaryTabIcon: Ph { primaryTabLabel.icon }

    private var primaryTabLabel: (title: String, icon: Ph) {
        let title = pageTitles[primary.id] ?? ""
        return agent.isActive ? Self.agentTabLabel(title) : (title, .globe)
    }

    static func agentTabLabel(_ rawTitle: String) -> (title: String, icon: Ph) {
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let marker = title.unicodeScalars.first, ["🐴", "🐎", "🎠"].contains(marker)
        else { return (title, .globe) }
        return (title.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines), .cursorClick)
    }

    /// The closed Browser tab unloads its page. The agent Chrome is the profile's and keeps running.
    /// Loading `about:blank` into a view that never loaded a page launches a
    /// WebKit content process (and its font registration) only to show nothing.
    func suspend() {
        primary.stopLoading()
        guard Self.hasLoadedPage(primary.loadedURL) else { return }
        primary.web.load(URLRequest(url: URL(string: "about:blank")!))
    }

    /// A tab, loaded page or pending link the user could lose. Without one, quitting loses nothing.
    var isInUse: Bool {
        !extras.isEmpty || Self.hasLoadedPage(primary.loadedURL)
    }

    nonisolated static func hasLoadedPage(_ url: URL?) -> Bool {
        guard let url = url?.absoluteString else { return false }
        return !url.isEmpty && !url.hasPrefix("about:")
    }

    func open(_ url: URL) {
        primary.address = url.absoluteString
        if agent.isActive { agent.navigate(url) } else { primary.open(url) }
    }

    /// Keep the current page when a chat link points somewhere else.
    /// Nil identifies the built-in Browser tab.
    func openLink(_ url: URL) -> UUID? {
        let primaryAddress =
            agent.isActive
            ? agent.pendingURL?.absoluteString
                ?? agent.pages.first(where: { $0.id == agent.activeTargetID })?.url ?? primary.address
            : primary.address
        if primaryAddress == url.absoluteString { return nil }
        if let tab = extras.first(where: { $0.address == url.absoluteString }) { return tab.id }
        if primaryAddress.isEmpty || primaryAddress == "about:blank" {
            open(url)
            return nil
        }
        let tab = addTab()
        tab.open(url)
        return tab.id
    }

    func openAgentPreview(_ url: URL) -> AgentPreviewReveal.Selection? {
        let address = url.absoluteString
        if url.isFileURL {
            // A local path is never a navigation target for the shared agent browser.
            let tab: BrowserController
            if let existing = extras.first(where: { $0.address == address }) {
                tab = existing
            } else {
                tab = makeExtraTab(localPreview: true)
                extras.append(tab)
            }
            tab.openHTMLPreview(url)
            return .extra(tab.id)
        }
        let primaryAddress = agent.isActive ? agent.shownPage(session: key.sessionID)?.url : primary.address
        if primaryAddress == address { return .primary }
        if let tab = extras.first(where: { $0.address == address }) { return .extra(tab.id) }
        // Nil: the shared agent browser isn't on this chat's page, so leave it alone and use a new tab.
        if let primaryAddress, primaryAddress.isEmpty || primaryAddress == "about:blank" {
            if agent.isActive {
                agent.navigate(url, inShownSession: key.sessionID)
            } else {
                primary.open(url)
            }
            return .primary
        }
        let tab = addTab()
        tab.open(url)
        return .extra(tab.id)
    }
}

@MainActor
final class SessionBrowserStore: ObservableObject {
    static let shared = SessionBrowserStore()
    @Published var presentation: SessionBrowserKey?
    private var workspaces: [SessionBrowserKey: SessionBrowserWorkspace] = [:]
    private var agents: [String?: AgentBrowser] = [:]
    private var retainedSessions: Set<SessionBrowserKey> = []
    private var activeKey: SessionBrowserKey?

    func signOutAll() async {
        do {
            try await BrowserSignOutState.shared.reset {
                for workspace in self.workspaces.values {
                    for tab in workspace.extras { tab.recording.remove() }
                }
                var failure: (any Error)?
                for agent in Array(self.agents.values) {
                    do { try await agent.clearSignIns() } catch { failure = failure ?? error }
                }
                await SessionBrowserWorkspace.clearSignIns()
                if let failure { throw failure }
            }
        } catch {
            DockActionErrorCenter.shared.report(
                "Browser sign-out incomplete",
                message: "Some sign-ins could not be cleared. Retry Sign Out of All Sites. "
                    + HermesDiagnosticsService.safeSummary(error.localizedDescription))
        }
    }

    func workspace(for key: SessionBrowserKey) -> SessionBrowserWorkspace {
        retainedSessions.insert(key)
        if let existing = workspaces[key] { return existing }
        let workspace = SessionBrowserWorkspace(key: key, agent: agent(for: key.profileID))
        workspaces[key] = workspace
        return workspace
    }

    func presentationChanges(for key: SessionBrowserKey?) -> AnyPublisher<Void, Never> {
        guard let key else { return Empty().eraseToAnyPublisher() }
        return workspace(for: key).objectWillChange.eraseToAnyPublisher()
    }

    /// Hermes deleted the session: its pages go; the profile's agent Chrome stays.
    func delete(_ key: SessionBrowserKey) {
        agents[key.profileID]?.forget(session: key.sessionID)
        remove(key)
    }

    /// Only dispose after Hermes confirms deletion; retained live pages otherwise belong to the user.
    func remove(_ key: SessionBrowserKey) {
        remove(key, preserveAgent: false)
    }

    private func remove(_ key: SessionBrowserKey, preserveAgent: Bool) {
        let knownSession = retainedSessions.contains(key)
        if let workspace = workspaces.removeValue(forKey: key) {
            workspace.suspend()
            for tab in workspace.extras { workspace.closeTab(tab.id) }
        }
        if !preserveAgent { retainedSessions.remove(key) }
        if presentation == key { presentation = nil }
        if activeKey == key { activeKey = nil }
        // The profile's last session went: quit its Chrome and disconnect Hermes.
        if knownSession, !preserveAgent, !retainedSessions.contains(where: { $0.profileID == key.profileID }) {
            agents.removeValue(forKey: key.profileID)?.stop()
        }
    }

    private func agent(for profileID: String?) -> AgentBrowser {
        if let existing = agents[profileID] { return existing }
        let agent = AgentBrowser(profileID: profileID)
        agents[profileID] = agent
        return agent
    }

    func activate(model: DockModel, reconnect: Bool = false) {
        guard let key = model.browserSessionKey else {
            if let activeKey { releaseIfUnused(activeKey) }
            if let agent = agents[model.profileScopeID] {
                agent.model = model
                if reconnect { agent.reconnectHermes() }
            }
            activeKey = nil
            return
        }
        let agent = workspace(for: key).agent
        if let activeKey, activeKey != key { releaseIfUnused(activeKey) }
        agent.model = model
        agent.show(session: key.sessionID)
        if reconnect { agent.reconnectHermes() }
        activeKey = key
    }

    func prepareForTurn(
        profileID: String?, client: HermesGateway, connection: UUID, requiresAttachedTab: Bool
    ) async -> (AgentBrowser, UUID)? {
        guard client.isLocal, !Task.isCancelled else { return nil }
        let agent = agent(for: profileID)
        guard
            let generation = await agent.prepareForTurn(
                client: client, connection: connection, requiresAttachedTab: requiresAttachedTab
            )
        else { return nil }
        return (agent, generation)
    }

    /// Drop unused session views, but don't disconnect a browser a running turn can still need.
    func releaseIfUnused(_ key: SessionBrowserKey) {
        guard presentation != key, let workspace = workspaces[key], !workspace.isInUse else { return }
        remove(key, preserveAgent: workspace.agent.isActive)
    }

    @discardableResult
    func present(_ url: URL?, model: DockModel) -> UUID? {
        guard let key = model.browserSessionKey else {
            if let url { ExternalOpen.open(url) }
            return nil
        }
        activate(model: model)
        let workspace = workspace(for: key)
        if url != nil { workspace.agent.start() }
        let tabID = url.flatMap { workspace.openLink($0) }
        presentation = key
        return tabID
    }

    func presentAgentPreview(_ url: URL, owner key: SessionBrowserKey) -> AgentPreviewReveal.Selection? {
        guard let selection = workspace(for: key).openAgentPreview(url) else { return nil }
        presentation = key
        return selection
    }

    /// Opens the page in a chat no window is showing and selects it in the layout its inspector
    /// restores. `presentation` stays unset: it would select the blank primary tab instead.
    func listAgentPreview(
        _ url: URL, owner key: SessionBrowserKey, layouts: Set<String>, defaults: UserDefaults
    ) -> AgentPreviewReveal.Selection? {
        let store = WorkspacePresentationStore(defaults: defaults)
        let workspace = workspace(for: key)
        // The inspector restores saved tabs only into an empty list, then saves what is there.
        workspace.restoreExtraTabs(store.loadBrowser(key)?.browserTabs ?? [])
        guard let selection = workspace.openAgentPreview(url) else { return nil }
        if var browser = store.loadBrowser(key) {
            browser.selectedBrowser = nil
            store.saveBrowser(browser, for: key)
        }
        for identity in layouts {
            var layout = store.load(identity) ?? InspectorPresentation(closed: SessionInspector.Section.allClosed)
            layout.selectedExtra = selection.extraID
            if selection == .primary { layout.selected = SessionInspector.Section.browser.rawValue }
            store.save(layout, identity: identity)
        }
        if selection == .primary {
            let raw = defaults.string(forKey: SessionBrowserKey.openSessionsKey) ?? ""
            defaults.set(key.settingOpen(true, in: raw), forKey: SessionBrowserKey.openSessionsKey)
        }
        return selection
    }
}
