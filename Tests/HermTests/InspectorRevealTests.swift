import Combine
import Foundation
import Testing
import WebKit

@testable import Herm

struct InspectorRevealTests {
    @MainActor
    @Test func screenFollowsTheActiveGatewayChat() {
        var backend = GatewayConnectionSettings()
        backend.mode = .ssh
        let primary = DockModel(initialSessionID: "chat", loadArchives: false)
        let remote = DockModel(initialSessionID: "chat", loadArchives: false, secondaryGatewaySettings: backend)
        var active: DockModel? = remote
        var targets: [ObjectIdentifier] = []
        let observer = NotificationCenter.default.publisher(for: .hermRevealInspector).sink { note in
            guard let section = note.object as? SessionInspector.Section,
                let target = section.revealTarget(for: note, primary: primary, gatewayChat: active)
            else { return }
            targets.append(ObjectIdentifier(target))
        }
        defer { observer.cancel() }
        remote.revealInspector(.agentScreen)
        primary.revealInspector(.agentScreen)
        #expect(targets == [ObjectIdentifier(remote)])
        active = nil
        remote.revealInspector(.agentScreen)
        primary.revealInspector(.agentScreen)
        #expect(targets == [ObjectIdentifier(remote), ObjectIdentifier(primary)])
    }

    @MainActor
    @Test func localHTMLStaysInTheInspectorWithEitherWebPreference() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("Page draft.HTML")
        try Data("<title>Draft</title>".utf8).write(to: file)
        let owner = DockModel(initialSessionID: "preview-chat", loadArchives: false)
        for address in [file.path, file.absoluteString] {
            for enabled in [true, false] {
                var shown: URL?
                owner.presentAgentPreview(address, inHerm: enabled) { _ in
                    Issue.record("Local preview opened externally")
                } reveal: { request in
                    request.present(in: owner, canPresent: true) { _ in
                        shown = request.url
                        return .extra(UUID())
                    }
                }
                #expect(shown == file.resolvingSymlinksInPath())
            }
            #expect(AgentPreviewAddress.resolve(address, allowLocalHTML: false) == nil)
        }
        let workspace = SessionBrowserWorkspace(key: try #require(owner.browserSessionKey))
        let original = "https://example.invalid/original"
        workspace.primary.address = original
        let preview = file.resolvingSymlinksInPath()
        let first = workspace.openAgentPreview(preview)
        let tab = try #require(workspace.extras.first)
        defer { workspace.closeTab(tab.id) }
        #expect(first == .extra(tab.id))
        #expect(workspace.openAgentPreview(preview) == first)
        #expect(workspace.extras.count == 1)
        #expect(workspace.primary.address == original)
        #expect(!tab.web.configuration.websiteDataStore.isPersistent)

        let other = dir.appendingPathComponent("private.txt")
        try Data().write(to: other)
        let link = dir.appendingPathComponent("link.html")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: other)
        for invalid in [other.path, link.path, "file://remote/tmp/page.html", "draft.html", "javascript:alert(1)"] {
            #expect(AgentPreviewAddress.resolve(invalid, allowLocalHTML: true) == nil)
        }
    }

    @MainActor
    @Test func previewOpensItsOwnTabWhileTheAgentBrowserShowsAnotherChat() throws {
        let agent = AgentBrowser(profileID: "first")
        agent.show(session: "chat")
        agent.browserDidStart(endpoint: "http://127.0.0.1:9")
        defer { agent.stop() }
        let workspace = SessionBrowserWorkspace(key: .init(profileID: "first", sessionID: "background"), agent: agent)
        let url = try #require(URL(string: "https://example.invalid/preview"))
        let selection = workspace.openAgentPreview(url)
        let tab = try #require(workspace.extras.first)
        defer { workspace.closeTab(tab.id) }
        #expect(selection == .extra(tab.id))
        #expect(agent.pendingURL == nil)
        #expect(workspace.openAgentPreview(url) == selection)
        #expect(workspace.extras.count == 1)
    }

    @MainActor
    @Test func secondarySSHTerminalReceiptReportsUnavailableWithoutReveal() {
        var backend = GatewayConnectionSettings()
        backend.mode = .ssh
        backend.sshHost = "gateway.example"
        let model = DockModel(initialSessionID: "ssh-chat", loadArchives: false, secondaryGatewaySettings: backend)
        var otherBackend = GatewayConnectionSettings()
        otherBackend.mode = .ssh
        otherBackend.sshHost = "other.example"
        let other = DockModel(initialSessionID: "ssh-chat", loadArchives: false, secondaryGatewaySettings: otherBackend)
        let otherMessages = other.messages.count
        var requests = 0
        let observer = NotificationCenter.default.publisher(for: .hermRevealInspector).sink { _ in requests += 1 }
        defer { observer.cancel() }

        model.handleEvent(
            "tool.start", params: ["session_id": "ssh-chat", "payload": ["id": "request", "name": "herm_inspector"]])
        model.handleEvent(
            "tool.complete",
            params: [
                "session_id": "ssh-chat",
                "payload": ["id": "request", "result": #"{"schema":"herm.inspector.v1","tab":"terminal"}"#],
            ])
        #expect(model.activeToolCalls.contains { $0.name == "herm_inspector" && $0.isComplete })
        #expect(requests == 0)
        #expect(
            model.messages.contains {
                $0.systemEvent != nil
                    && $0.text == "Herm can’t attach to the agent’s terminal. Don’t enter passwords in chat."
            })
        #expect(other.messages.count == otherMessages)
    }

    @MainActor
    @Test func sshTerminalReceiptsRejectInvalidErrorReplayAndDuplicates() {
        var backend = GatewayConnectionSettings()
        backend.mode = .ssh
        let owner = DockModel(initialSessionID: "ssh-chat", loadArchives: false, secondaryGatewaySettings: backend)
        var requests = 0
        let observer = NotificationCenter.default.publisher(for: .hermRevealInspector).sink { _ in requests += 1 }
        defer { observer.cancel() }
        let receipt = #"{"schema":"herm.inspector.v1","tab":"terminal"}"#
        for (id, result, error, replay) in [
            ("invalid", "{}", false, false), ("error", receipt, true, false), ("replay", receipt, false, true),
        ] {
            owner.handleEvent(
                "tool.start", params: ["session_id": "ssh-chat", "payload": ["id": id, "name": "herm_inspector"]])
            owner.handleEvent(
                "tool.complete",
                params: [
                    "session_id": "ssh-chat", "herm_trace_replayed": replay,
                    "payload": ["id": id, "result": result, "is_error": error],
                ])
        }
        #expect(owner.messages.allSatisfy { $0.systemEvent == nil })
        #expect(requests == 0)
        owner.handleEvent(
            "tool.start", params: ["session_id": "ssh-chat", "payload": ["id": "valid", "name": "herm_inspector"]])
        let completion: [String: Any] = [
            "session_id": "ssh-chat", "payload": ["id": "valid", "result": receipt],
        ]
        owner.handleEvent("tool.complete", params: completion)
        let notices = owner.messages.filter { $0.systemEvent != nil }.map(\.id)
        #expect(notices.count == 1)
        owner.handleEvent("tool.complete", params: completion)
        #expect(owner.messages.filter { $0.systemEvent != nil }.map(\.id) == notices)
        #expect(requests == 0)
    }

    @MainActor
    @Test func sshTerminalPaneRevealRejectsReplay() {
        var backend = GatewayConnectionSettings()
        backend.mode = .ssh
        let owner = DockModel(initialSessionID: "ssh-chat", loadArchives: false, secondaryGatewaySettings: backend)
        var requests = 0
        let observer = NotificationCenter.default.publisher(for: .hermRevealInspector).sink { _ in requests += 1 }
        defer { observer.cancel() }
        owner.handleEvent("pane.reveal", params: ["session_id": "ssh-chat", "payload": ["pane": "terminal"]])
        owner.handleEvent(
            "pane.reveal",
            params: [
                "session_id": "ssh-chat", "herm_trace_replayed": true, "payload": ["pane": "terminal"],
            ])
        #expect(requests == 0)
        #expect(
            owner.messages.filter {
                $0.text == "Herm can’t attach to the agent’s terminal. Don’t enter passwords in chat."
            }.count == 1)
    }

    @MainActor
    @Test func sshReceiptKeepsSupportedToolsScopedToTheOwningChat() {
        var backend = GatewayConnectionSettings()
        backend.mode = .ssh
        let owner = DockModel(initialSessionID: "ssh-chat", loadArchives: false, secondaryGatewaySettings: backend)
        owner.sessionProfileID = "owner"
        var revealed: [SessionInspector.Section] = []
        let observer = NotificationCenter.default.publisher(for: .hermRevealInspector).sink { notification in
            if notification.userInfo?["conversation"] as? ObjectIdentifier == ObjectIdentifier(owner),
                let section = notification.object as? SessionInspector.Section
            {
                revealed.append(section)
            }
        }
        defer { observer.cancel() }
        owner.handleEvent(
            "pane.reveal", params: ["session_id": "ssh-chat", "profile": "other", "payload": ["pane": "files"]])
        owner.handleEvent(
            "tool.start", params: ["session_id": "ssh-chat", "payload": ["id": "files", "name": "herm_inspector"]])
        owner.handleEvent(
            "tool.complete",
            params: [
                "session_id": "ssh-chat", "profile": "owner",
                "payload": ["id": "files", "result": #"{"schema":"herm.inspector.v1","tab":"files"}"#],
            ])
        #expect(revealed == [.files])
    }

    @MainActor
    @Test(arguments: [false, true])
    func onlyThePresentableOwnerCanSelectTheExactBrowserTab(extra: Bool) throws {
        let owner = DockModel(initialSessionID: "same-chat", loadArchives: false)
        let other = DockModel(initialSessionID: "same-chat", loadArchives: false)
        owner.profileScopeID = "owner"
        other.profileScopeID = "other"
        let key = try #require(owner.browserSessionKey)
        let expected: AgentPreviewReveal.Selection = extra ? .extra(UUID()) : .primary
        let messagesBefore = owner.messages.count
        owner.presentAgentPreview("https://example.com/preview", inHerm: true) { _ in
            Issue.record("Unexpected external open")
        } reveal: { request in
            request.present(in: other, canPresent: true) { _ in
                Issue.record("A competing chat claimed the request")
                return .primary
            }
            request.present(in: owner, canPresent: false) { _ in
                Issue.record("A hidden host claimed the request")
                return .primary
            }
            request.present(in: owner, canPresent: true) { selectedOwner in
                #expect(selectedOwner == key)
                return expected
            }
            #expect(request.selection == expected)
        }
        #expect(owner.messages.count == messagesBefore)
    }

    @MainActor
    @Test func invalidURLReportsFailureWithoutExternalFallback() {
        let owner = DockModel(initialSessionID: "preview-chat", loadArchives: false)
        let address = "https://example.com/preview"
        let rejectExternal: (URL) -> Void = { _ in Issue.record("Unexpected external open") }
        owner.presentAgentPreview("file:///example", inHerm: true, external: rejectExternal) { _ in
            Issue.record("Invalid URL offered to an inspector")
        }
        #expect(owner.messages.last?.text == "Herm couldn’t show this page in this chat’s Browser tab.")
        let messageCount = owner.messages.count
        var openedURL: URL?
        owner.presentAgentPreview(address, inHerm: false) {
            openedURL = $0
        } reveal: { _ in
            Issue.record("Explicit external preference offered to an inspector")
        }
        #expect(openedURL?.absoluteString == address)
        #expect(owner.messages.count == messageCount)
    }

    @MainActor
    @Test(arguments: ["preview.read", "preview.act"])
    func previewCallbacksStillHaveNoRenderer(method: String) {
        #expect(HermesGateway.event(forServerRequest: ["id": "preview-request", "method": method]) == nil)
    }

    @Test func agentTabsMapOnlyToRealInspectorTabs() {
        #expect(SessionInspector.Section(agentTab: "review") == .changes)
        #expect(SessionInspector.Section(agentTab: "files") == .files)
        #expect(SessionInspector.Section(agentTab: "chat") == nil)
        #expect(SessionInspector.Section(agentTab: "Browser") == nil)
        #expect(SessionInspector.Section.receipt(#"{"schema":"herm.inspector.v1","tab":"terminal"}"#) == .terminal)
        #expect(SessionInspector.Section.receipt(#"{"schema":"herm.simulator.v1","tab":"terminal"}"#) == nil)
        #expect(SessionInspector.Section.receipt(#"{"error":"Tab must be one of: files."}"#) == nil)
    }
}
