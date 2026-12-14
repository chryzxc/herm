import AppKit
import Combine
import SwiftUI
import Testing

@testable import Herm

@MainActor
private final class DesignFixtureClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var calls: [(String, [String: Any])] = []
    var revision = 1
    var fail = false
    var nodes: [[String: Any]] = [
        [
            "id": "cover", "kind": "board", "width": 800, "height": 500, "x": -30, "y": 10, "text": "Cover",
            "fill": "#faf4e6",
        ],
        [
            "id": "sun", "kind": "ellipse", "board": "cover", "width": 250, "height": 250, "x": 460, "y": 130,
            "fill": "#ed733c",
        ],
        [
            "id": "title", "kind": "text", "board": "cover", "text": "The long day", "size": 60, "font": "serif",
            "x": 60, "y": 60, "fill": "#26241d",
        ],
    ]
    func connect() async throws {}
    func close() {}
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        calls.append((method, params))
        if fail { throw CocoaError(.fileReadUnknown) }
        if method == "plugin.herm.design.apply" {
            guard params["revision"] as? Int == revision else { return ["error": "conflict", "revision": revision] }
            revision += 1
            return ["schema": "herm.design.v1", "revision": revision]
        }
        if params["since"] as? Int == revision { return ["revision": revision] }
        return ["revision": revision, "nodes": nodes]
    }
}

@MainActor
struct DesignWorkspaceTests {
    @Test func projectsOnlyValidatedArtboardsAndPreservesLastGoodRevision() async throws {
        let client = DesignFixtureClient()
        let model = DockModel(initialSessionID: "design-chat", loadArchives: false, rpcClient: client)
        let owner = try #require(DesignOwner(model))
        let state = DesignWorkspace(model: model, owner: owner)
        await state.refresh()
        let scene = try #require(state.scene)
        #expect(client.calls.first?.0 == "plugin.herm.design.read")
        #expect(client.calls.first?.1["session_id"] as? String == owner.session)
        #expect(client.calls.first?.1["profile"] as? String == owner.profile)
        #expect(scene.bounds == CGRect(x: -30, y: 10, width: 800, height: 500))
        #expect(DesignArtwork.hit(CGPoint(x: 45, y: 80), in: scene)?.id == "title")
        #expect(DesignArtwork.hit(CGPoint(x: 431, y: 141), in: scene)?.id == "cover")
        #expect(DesignArtwork.hit(CGPoint(x: 550, y: 255), in: scene)?.id == "sun")
        client.revision += 1
        client.nodes[1]["board"] = "missing"
        await state.refresh()
        #expect(state.stale != nil && !state.editable)
        #expect(state.scene == scene)
        client.nodes[1]["board"] = "cover"
        await state.refresh()
        #expect(state.scene?.revision == 2 && state.editable)
        client.fail = true
        await state.refresh()
        #expect(state.stale != nil && state.scene?.revision == 2)
    }

    @Test func nativeHandoffIncludesBoardAndNeverFollowsAReusedModel() async throws {
        let client = DesignFixtureClient()
        let model = DockModel(initialSessionID: "design-chat", loadArchives: false, rpcClient: client)
        let workspace = DesignWorkspace(model: model, owner: try #require(DesignOwner(model)))
        await workspace.refresh()
        model.draft = "Existing draft"
        workspace.selection = "title"
        var closed = 0
        workspace.handoff(withImage: true) { closed += 1 }
        defer { model.cleanupImageAttachments(model.pendingImages) }
        #expect(closed == 1)
        workspace.handoff(withImage: true) {}
        #expect(model.draft == "Existing draft")
        #expect(model.attachedContexts.count == 1)
        let context = try #require(model.attachedContexts.first)
        #expect(context.body.contains("[title]") && context.body.contains("[cover]"))
        #expect(model.pendingImages.count == 1)
        model.sessionID = "different-chat"
        model.draft = "Unrelated"
        workspace.handoff(withImage: false) { closed += 1 }
        #expect(closed == 1 && model.draft == "Unrelated")
        await workspace.refresh()
        #expect(client.calls.count == 1)
    }

    @Test func layerPreviewAndHistoryRespectRevisions() async throws {
        let client = DesignFixtureClient()
        let rpc = HermesDesignRPC(client: client, session: "one", profile: "default")
        let result = try await rpc.read(since: nil)
        let scene = try #require(result)
        let board = try #require(scene.boards.first)
        var draft = DesignDraft.new(.rect, on: board, revision: scene.revision)
        draft.node.radius = 20
        #expect(draft.preview(in: scene)?.board == board.id)
        #expect(scene.nodes.count == 3)
        #expect(try await rpc.apply(.layer(draft.node), revision: 1))
        let patch = try #require((client.calls.last?.1["changes"] as? [[String: Any]])?.first)
        #expect(patch["fill"] as? String == draft.node.fill.hex)
        #expect(patch["radius"] as? Int == 20 && patch["kind"] as? String == "rect")
        let newer = try await rpc.read(since: 1)
        #expect(draft.preview(in: newer) == nil)
        draft.node.width = -1
        #expect(draft.preview(in: scene) == nil)
        #expect(try await rpc.apply(.history(.undo), revision: 2))
        #expect(client.calls.last?.1["history"] as? String == "undo")
        #expect(client.calls.last?.1["changes"] == nil)
    }

    @Test func writesUseExactRevisionAndSession() async throws {
        let client = DesignFixtureClient()
        let rpc = HermesDesignRPC(client: client, session: "one", profile: "default")
        #expect(try await rpc.apply(.move("sun", CGPoint(x: 24, y: 7)), revision: 1))
        let call = try #require(client.calls.first)
        #expect(call.0 == "plugin.herm.design.apply")
        #expect(call.1["session_id"] as? String == "one")
        #expect(call.1["revision"] as? Int == 1)
        let patch = try #require((call.1["changes"] as? [[String: Any]])?.first)
        #expect(patch["id"] as? String == "sun" && patch["x"] as? CGFloat == 24)
        #expect(try await !rpc.apply(.text("title", "Stale"), revision: 1))
    }

    @Test func onlyFirstLiveCommitOpensTheOwningInspector() {
        let model = DockModel(initialSessionID: "design-chat", loadArchives: false, rpcClient: DesignFixtureClient())
        var reveals = 0
        let observer = NotificationCenter.default.publisher(for: .hermRevealInspector).sink { note in
            if note.object as? SessionInspector.Section == .design,
                note.userInfo?["conversation"] as? ObjectIdentifier == ObjectIdentifier(model)
            {
                reveals += 1
            }
        }
        defer { observer.cancel() }
        func send(_ id: String, session: String = "design-chat", replay: Bool = false, valid: Bool = true) {
            let result = valid ? #"{"schema":"herm.design.v1","revision":1}"# : #"{"revision":1}"#
            model.handleEvent(
                "tool.start", params: ["session_id": session, "payload": ["id": id, "name": "herm_design_apply"]])
            model.handleEvent(
                "tool.complete",
                params: [
                    "session_id": session, "herm_trace_replayed": replay,
                    "payload": ["id": id, "result": result],
                ])
        }
        send("other", session: "different")
        send("invalid", valid: false)
        #expect(reveals == 0)
        send("first")
        send("second")
        #expect(reveals == 1)
        model.handleEvent("message.start", params: ["session_id": "design-chat", "payload": [String: String]()])
        send("old", replay: true)
        #expect(reveals == 1)
    }

    @Test func zoomKeepsTheSameArtworkUnderThePointer() {
        let camera = DesignCamera.fit(
            CGRect(x: -800, y: 240, width: 3200, height: 900), in: CGSize(width: 400, height: 600))
        let pointer = CGPoint(x: 70, y: 80)
        let before = camera.world(pointer)
        let after = camera.zoom(2, around: pointer).world(pointer)
        #expect(abs(after.x - before.x) < 0.001 && abs(after.y - before.y) < 0.001)
    }

    @Test func rendersNativeInspectorAtTwoWidths() async throws {
        let client = DesignFixtureClient()
        let model = DockModel(initialSessionID: "design-render", loadArchives: false, rpcClient: client)
        let workspace = DesignWorkspace(model: model, owner: try #require(DesignOwner(model)))
        await workspace.refresh()
        workspace.selection = "title"
        let original = DockThemeRuntime.current
        defer { DockThemeRuntime.current = original }
        for (theme, dark, width) in [
            (DockThemeID.glass, false, 300.0), (.clean, true, 300.0),
            (.mono, false, 960.0), (.clean, false, 960.0),
        ] {
            DockThemeRuntime.current = theme
            let host = NSHostingView(
                rootView: DesignSurface(workspace: workspace, expanded: width > 500, visible: false)
                    .frame(width: width, height: 580).background(Color.dockCanvas).dockThemedRoot()
                    .environment(\.colorScheme, dark ? .dark : .light))
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.frame = CGRect(x: 0, y: 0, width: width, height: 580)
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            if let dir = ProcessInfo.processInfo.environment["HERM_DESIGN_UI_DIR"] {
                try data.write(
                    to: URL(fileURLWithPath: dir).appendingPathComponent("design-\(theme.rawValue)-\(Int(width)).png"))
            }
        }
    }
}
