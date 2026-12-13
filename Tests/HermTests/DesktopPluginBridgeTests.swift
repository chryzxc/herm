import Foundation
import Testing

@testable import Herm

struct DesktopPluginBridgeTests {
    @Test func pluginBridgeDoesNotAcceptAnImmediateSend() {
        #expect(throws: DesktopPluginBridgeError.unsupported("submitNewChat")) {
            try DesktopPluginMessage.parse(#"{"id":1,"op":"submitNewChat","args":{"text":"Brief me"}}"#)
        }
    }

    @Test func parsesRequestsAndRejectsUnknownOps() throws {
        let message = try DesktopPluginMessage.parse(
            #"{"id":3,"op":"request","args":{"method":"session.history","params":{"session_id":"s1"},"profile":"work"}}"#
        )
        #expect(message.id == 3)
        guard case .request(let method, let params, let profile) = message.op else {
            Issue.record("expected request")
            return
        }
        #expect(method == "session.history")
        #expect(params["session_id"] as? String == "s1")
        #expect(profile == "work")

        #expect(throws: DesktopPluginBridgeError.unsupported("socket")) {
            try DesktopPluginMessage.parse(#"{"id":1,"op":"socket","args":{}}"#)
        }
        #expect(throws: DesktopPluginBridgeError.malformed) { try DesktopPluginMessage.parse("not json") }
        #expect(throws: DesktopPluginBridgeError.malformed) {
            try DesktopPluginMessage.parse(#"{"id":1,"op":"rest","args":{"path":"/x","method":"TRACE"}}"#)
        }
    }

    @Test func restStaysInsideThePluginNamespace() throws {
        #expect(try DesktopPluginMessage.restSuffix("inbox") == "/inbox")
        #expect(try DesktopPluginMessage.restSuffix("/boards/b1?x=..") == "/boards/b1?x=..")
        #expect(throws: DesktopPluginBridgeError.illegalPath("/../config")) {
            try DesktopPluginMessage.restSuffix("/../config")
        }
        #expect(throws: DesktopPluginBridgeError.illegalPath("/%2E%2E/config")) {
            try DesktopPluginMessage.restSuffix("/%2E%2E/config")
        }
        #expect(
            DesktopPluginMessage.restPath(pluginID: "whiteboard", suffix: "/inbox") == "/api/plugins/whiteboard/inbox")
        #expect(DesktopPluginMessage.restPath(pluginID: "a/b", suffix: "/x") == "/api/plugins/a%2Fb/x")
    }

    @Test func paneRESTUsesTheChatProfileWithoutReplacingAnExplicitProfile() {
        #expect(
            DesktopPluginMessage.restPath(pluginID: "memory", suffix: "/state?session=s1", profile: "work")
                == "/api/plugins/memory/state?session=s1&profile=work")
        #expect(
            DesktopPluginMessage.restPath(pluginID: "memory", suffix: "/state?profile=other", profile: "work")
                == "/api/plugins/memory/state?profile=other")
    }

    @Test func statusAndSavePathMessagesDecode() throws {
        guard case .ready = try DesktopPluginMessage.parse(#"{"id":0,"op":"status","args":{"state":"ready"}}"#).op
        else {
            Issue.record("expected ready")
            return
        }
        let save = try DesktopPluginMessage.parse(
            #"{"id":2,"op":"pickSavePath","args":{"defaultPath":"board.md","filters":[{"extensions":["md"]}]}}"#)
        guard case .pickSavePath(let path, _, let extensions) = save.op else {
            Issue.record("expected save")
            return
        }
        #expect(path == "board.md")
        #expect(extensions == ["md"])
    }

    @Test func draftHandoffRejectsAnInvalidAddressOrUnsupportedMode() {
        for args in [
            #"{"id":42,"text":"A draft"}"#,
            #"{"id":"","text":"A draft"}"#,
            #"{"id":"linked","text":"A draft","mode":"prefix"}"#,
            #"{"id":"linked","text":"   "}"#,
        ] {
            #expect(throws: DesktopPluginBridgeError.malformed) {
                try DesktopPluginMessage.parse(#"{"id":1,"op":"insertComposerText","args":\#(args)}"#)
            }
        }
    }

    @MainActor
    @Test func storedChatFallbackRequiresExactIdentityAndProfile() async throws {
        let client = DesktopPluginSessionRPC()
        let rpc = HermesControlRPC(client: client)
        #expect(try await rpc.storedSessionDetail(id: "linked-chat", profileID: "work")?.id == "linked-chat")
        #expect(client.path == "/api/sessions/linked-chat?profile=work")
        #expect(try await rpc.storedSessionDetail(id: "linked", profileID: "work") == nil)
        #expect(try await rpc.storedSessionDetail(id: "linked-chat", profileID: "default") == nil)
    }

    @MainActor
    @Test func strictStoredChatRejectsMalformedIdentity() async throws {
        let client = DesktopPluginSessionRPC()
        let rpc = HermesControlRPC(client: client)
        client.response = ["id": "linked-chat"]
        do {
            _ = try await rpc.storedSessionDetail(id: "linked-chat", profileID: "work", strict: true)
            Issue.record("missing profile must be unavailable, not absent")
        } catch HermesGateway.GatewayError.malformedResponse {
        }
        client.response = ["id": "linked-chat-more", "profile": "work"]
        #expect(try await rpc.storedSessionDetail(id: "linked-chat", profileID: "work", strict: true) == nil)
        client.response = ["id": "linked-chat", "profile": "work"]
        let match = try await rpc.storedSessionDetail(id: "linked-chat", profileID: "work", strict: true)
        #expect(match?.id == "linked-chat")
    }

    @MainActor
    @Test func freshChatDraftUsesTheHostAndRejectsEmptyText() async {
        var drafts: [String] = []
        var results: [Bool] = []
        let host = DesktopPluginBridge.Host(
            client: DesktopPluginSessionRPC(), events: HermesEventRouter(),
            openSession: { _, _ in false },
            stageNewChatDraft: {
                drafts.append($0)
                return true
            })
        let bridge = DesktopPluginBridge(pluginID: "fixture", host: host)
        bridge.reply = { _, ok, _ in results.append(ok) }
        await bridge.receive(#"{"id":1,"op":"stageNewChatDraft","args":{"text":"Brief me"}}"#)
        await bridge.receive(#"{"id":2,"op":"stageNewChatDraft","args":{"text":"  "}}"#)
        #expect(drafts == ["Brief me"])
        #expect(results == [true, false])
    }

    @Test func schemeServesOnlyHostAndPluginFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let hostRoot = root.appendingPathComponent("host")
        let pluginRoot = root.appendingPathComponent("plugin")
        try FileManager.default.createDirectory(at: hostRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pluginRoot, withIntermediateDirectories: true)
        for file in [hostRoot.appendingPathComponent("host.html"), pluginRoot.appendingPathComponent("plugin.js")]
            + [hostRoot.appendingPathComponent("vendor/react.js")]
        {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        try FileManager.default.createSymbolicLink(
            at: pluginRoot.appendingPathComponent("escape"), withDestinationURL: root)
        func resolve(_ path: String) -> String? {
            DesktopPluginFiles.resolve(
                URL(string: "herm-plugin://board\(path)")!, hostRoot: hostRoot, pluginRoot: pluginRoot
            )?.lastPathComponent
        }
        #expect(resolve("/") == "host.html")
        #expect(resolve("/vendor/react.js") == "react.js")
        #expect(resolve("/plugin/plugin.js") == "plugin.js")
        #expect(resolve("/plugin/../host/host.html") == nil)
        #expect(resolve("/../plugin/plugin.js") == nil)
        #expect(resolve("/plugin/escape/host/host.html") == nil)
        #expect(resolve("/plugin/") == nil)
        #expect(DesktopPluginFiles.mimeType(URL(fileURLWithPath: "/a/plugin.js")) == "text/javascript")
    }

    @Test func eachPluginIDGetsItsOwnOrigin() {
        #expect(DesktopPluginFiles.origin(for: "hermes-whiteboard") == "hermes-whiteboard")
        let spelled = ["my_plugin", "myplugin", "MyPlugin", "my.plugin", "___"].map(DesktopPluginFiles.origin(for:))
        #expect(Set(spelled).count == spelled.count)
        #expect(DesktopPluginFiles.origin(for: "my_plugin") == "x.6d795f706c7567696e")
        #expect(spelled.allSatisfy { URL(string: "herm-plugin://\($0)/host.html")?.host == $0 })
    }
}

@MainActor
private final class DesktopPluginSessionRPC: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var path: String?
    var response: [String: Any] = ["id": "linked-chat", "profile": "work"]
    func connect() async throws {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] { [:] }
    func fetchHTTP(_ path: String) async throws -> [String: Any] {
        self.path = path
        return response
    }
    func close() {}
}
