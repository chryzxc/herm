import Foundation
import Testing

@testable import Herm

@MainActor
struct AgentInspectorTabsTests {
    private typealias Section = SessionInspector.Section
    private let suite = "AgentInspectorTabsTests.\(UUID().uuidString)"

    private func withModel(_ body: (DockModel, UserDefaults) throws -> Void) throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DockModel(defaults: defaults, initialSessionID: "chat", loadArchives: false)
        model.profileScopeID = "first"
        model.sessionProfileID = "first"
        try body(model, defaults)
    }

    private func send(
        _ model: DockModel, _ type: String, _ payload: [String: Any], session: String, profile: String = "first",
        replayed: Bool = false
    ) {
        var payload = payload
        payload["tool_id"] = UUID().uuidString
        model.receiveGatewayEvent(
            type,
            params: [
                "session_id": session, "profile": profile, "herm_trace_replayed": replayed, "payload": payload,
            ])
    }

    private func openTabs(_ defaults: UserDefaults, _ session: String, scope: String = "first", owner: String = "first")
        -> [Section]
    {
        let saved = WorkspacePresentationStore(defaults: defaults)
            .load(WorkspaceIdentity.session(profileID: scope, sessionID: session))
        let browser = SessionBrowserKey(profileID: owner, sessionID: session)
        return Section.open(
            visible: Section.allCases, closed: Section.restoredClosedTabs(saved, gateway: false),
            browserOpen: browser.isOpen(in: defaults.string(forKey: SessionBrowserKey.openSessionsKey) ?? ""),
            simulators: saved?.simulatorSections ?? [])
    }

    @Test(arguments: ["chat", "background"])
    func browsingListsTheBrowserTabInItsOwnChat(session: String) throws {
        try withModel { model, defaults in
            send(model, "tool.start", ["name": "read_file"], session: session)
            send(model, "tool.start", ["name": "browser_navigate"], session: session, replayed: true)
            #expect(openTabs(defaults, session).isEmpty)
            send(model, "tool.start", ["name": "browser_navigate"], session: session)
            #expect(openTabs(defaults, session) == [.browser])
            #expect(openTabs(defaults, session == "chat" ? "background" : "chat").isEmpty)
        }
    }

    @Test func anotherProfilesEventsStayOutOfTheOpenChat() throws {
        try withModel { model, defaults in
            send(model, "tool.start", ["name": "browser_navigate"], session: "chat", profile: "second")
            #expect(openTabs(defaults, "chat").isEmpty)
            #expect(openTabs(defaults, "chat", owner: "second") == [.browser])
            // The chat can be opened from its own profile or from the current one.
            send(model, "pane.reveal", ["pane": "files"], session: "background", profile: "second")
            for scope in ["first", "second"] {
                #expect(openTabs(defaults, "background", scope: scope, owner: "second") == [.files])
            }
        }
    }

    /// "chat" is open but no window hosts it here; "background" isn't the open chat.
    @Test(arguments: ["chat", "background"])
    func aPageOpenedWithoutAWindowWaitsInItsChat(session: String) throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).html")
        try Data("<title>Draft</title>".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let key = SessionBrowserKey(profileID: "first", sessionID: session)
        defer { SessionBrowserStore.shared.remove(key) }
        try withModel { model, defaults in
            send(model, "preview.open", ["url": file.path], session: session, replayed: true)
            #expect(SessionBrowserStore.shared.workspace(for: key).extras.isEmpty)
            let saved = "https://example.invalid/saved"
            WorkspacePresentationStore(defaults: defaults)
                .saveBrowser(InspectorPresentation(browserTabs: [saved]), for: key)
            for _ in 0..<2 { send(model, "preview.open", ["url": file.path], session: session) }
            let tabs = SessionBrowserStore.shared.workspace(for: key).extras
            #expect(tabs.map(\.address) == [saved, file.resolvingSymlinksInPath().absoluteString])
            let layout = WorkspacePresentationStore(defaults: defaults)
                .load(WorkspaceIdentity.session(profileID: "first", sessionID: session))
            #expect(layout?.selectedExtra == tabs.last?.id)
            #expect(!model.messages.contains { $0.systemEvent?.label == "Browser" })
        }
    }

    @Test func aClosedTabStaysClosedUntilTheNextTurn() throws {
        try withModel { model, defaults in
            send(model, "tool.start", ["name": "browser_navigate"], session: "chat")
            defaults.removeObject(forKey: SessionBrowserKey.openSessionsKey)
            send(model, "tool.start", ["name": "browser_click"], session: "chat")
            #expect(openTabs(defaults, "chat").isEmpty)
            send(model, "message.start", [:], session: "chat")
            send(model, "tool.start", ["name": "browser_navigate"], session: "chat")
            #expect(openTabs(defaults, "chat") == [.browser])
        }
    }

    @Test func backgroundReceiptsListTheirTabs() throws {
        try withModel { model, defaults in
            let canvas = DesignFile(profile: "first", session: "background").key
            let other = DesignFile(profile: "first", session: "elsewhere").key
            send(
                model, "tool.complete", ["name": "terminal", "result": "herm-design-saved \(other) 1"],
                session: "background")
            send(
                model, "tool.complete",
                [
                    "name": "herm_inspector", "result": ["schema": "herm.inspector.v1", "tab": "files"],
                    "is_error": true,
                ],
                session: "background")
            #expect(openTabs(defaults, "background").isEmpty)

            send(
                model, "tool.complete",
                ["name": "terminal", "result": ["output": "herm-design-saved \(canvas) 1", "exit_code": 0]],
                session: "background")
            send(
                model, "tool.complete",
                ["name": "herm_inspector", "result": ["schema": "herm.inspector.v1", "tab": "files"]],
                session: "background")
            send(model, "pane.reveal", ["pane": "terminal"], session: "background")
            #expect(Set(openTabs(defaults, "background")) == [.design, .files, .terminal])
            #expect(openTabs(defaults, "chat").isEmpty)
        }
    }

    @Test func backgroundSimulatorLaunchListsItsTabAndDevice() throws {
        guard HermesSimulatorPreference.isEnabled() else { return }
        try withModel { model, defaults in
            let session = "simulator-" + UUID().uuidString
            send(
                model, "tool.complete",
                [
                    "name": "herm_simulator",
                    "result": [
                        "schema": "herm.simulator.v1", "status": "ready", "platform": "android",
                        "device_id": "device", "device_name": "Phone", "host": ProcessInfo.processInfo.hostName,
                    ],
                ], session: session)
            #expect(openTabs(defaults, session) == [.androidEmulator])
            let identity = WorkspaceIdentity.session(profileID: "first", sessionID: session)
            #expect(
                SessionSimulatorLaunchStore.shared.request(for: identity, platform: .android)?.receipt.deviceID
                    == "device")
            #expect(SessionSimulatorLaunchStore.shared.latest?.session != identity)
        }
    }
}
