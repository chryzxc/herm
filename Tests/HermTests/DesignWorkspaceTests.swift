import AppKit
import Combine
import SQLite3
import SwiftUI
import Testing

@testable import Herm

@MainActor
private final class DesignFixtureClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var calls: [(String, [String: Any])] = []
    let file = DesignFile(
        profile: "default", session: "chat", root: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    deinit { try? FileManager.default.removeItem(at: file.root) }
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
        throw CocoaError(.fileReadUnknown)
    }
    func seed() throws {
        _ = try file.publish(JSONSerialization.data(withJSONObject: ["revision": 0, "changes": nodes]))
    }
}

@MainActor
struct DesignWorkspaceTests {
    @Test func sceneLookupsPreserveOrderAndPreviewChangesStayLocal() throws {
        let client = DesignFixtureClient()
        try client.seed()
        let scene = try client.file.read()
        let encoded = try JSONEncoder().encode(scene)
        let fields = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(Set(fields.keys) == ["revision", "nodes", "canUndo", "canRedo"])
        let restored = try DesignScene.decode(encoded)
        #expect(restored.layers(on: "cover").map(\.id) == ["sun", "title"])
        #expect(restored.bounds == restored.boards.first?.frame)
        #expect(restored.layers(on: "missing").isEmpty)
        var title = try #require(restored.node("title"))
        let cache = DesignArtwork.TextCache()
        cache.prepare(revision: restored.revision)
        let original = cache.label(title)
        #expect(cache.label(title).0 === original.0)
        title.text = "A"
        let preview = restored.previewing(title)
        #expect(preview.layers(on: "cover").last == title)
        #expect(preview.node("title") == title)
        #expect(restored.node("title") != title)
        let updated = cache.label(title)
        #expect(updated.0.string == "A")
        #expect(updated.1.width < original.1.width)
        let previous = try #require(restored.node("title"))
        let prior = cache.label(previous, previous: true)
        #expect(cache.label(title).0 === updated.0)
        #expect(cache.label(previous, previous: true).0 === prior.0)
        cache.prepare(revision: restored.revision + 1)
        #expect(cache.label(title).0 !== updated.0)
        let duplicate = DesignScene(revision: 1, nodes: scene.nodes + [title], canUndo: nil, canRedo: nil)
        #expect(throws: CocoaError.self) { try DesignScene.decode(JSONEncoder().encode(duplicate)) }
    }

    @Test func newChatEditsWithoutConnectingAndBindsOnlyToItsCreatedChat() async throws {
        let client = DesignFixtureClient()
        let model = DockModel(loadArchives: false, rpcClient: client)
        let draft = try #require(DesignOwner(model))
        #expect(draft.draft != nil)
        let workspace = DesignWorkspace(model: model, owner: draft, file: client.file)
        await workspace.refresh()
        #expect(workspace.editable)
        workspace.addBoard()
        let id = try #require(workspace.selected?.id)
        #expect(client.calls.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: client.file.url.path))
        let reopened = DesignWorkspace(model: model, owner: draft, file: client.file)
        await reopened.refresh()
        #expect(reopened.scene?.boards.first?.id == id)
        model.newSessionProjectPath = "/another/project"
        #expect(!workspace.current)
        let otherKey = try #require(DesignOwner(model)?.draft)
        #expect(model.designDrafts.scene(for: otherKey).nodes.isEmpty)
        model.newSessionProjectPath = nil
        model.sessionID = "runtime"
        model.sessionStorageID = "saved"
        model.storageIDsByRuntimeID["runtime"] = "saved"
        let created = try #require(DesignOwner(model))
        #expect(created.session == "saved")
        model.designDrafts.bind(draft, to: created)
        let file = DesignFile(profile: created.profile, session: created.session, root: client.file.root)
        // Use an isolated root with the same document key as the real destination.
        async let first: Void = model.designDrafts.savePending(to: file)
        async let second: Void = model.designDrafts.savePending(to: file)
        _ = try await (first, second)
        #expect(try file.read().boards.first?.id == id)
        #expect(try file.read().canUndo == true)
        #expect(!workspace.current)
        model.sessionID = nil
        #expect(DesignOwner(model)?.file.key == created.file.key)
        model.sessionStorageID = nil
        await reopened.refresh()
        #expect(reopened.scene?.nodes.isEmpty == true)
    }

    @Test func pickingAProjectMovesTheCanvasWithTheNewChat() async throws {
        let client = DesignFixtureClient()
        let model = DockModel(loadArchives: false, rpcClient: client)
        model.newSessionCreationAuthorized = true
        let original = try #require(DesignOwner(model))
        let workspace = DesignWorkspace(model: model, owner: original, file: client.file)
        await workspace.refresh()
        workspace.addBoard()
        model.chooseNewChatProject("/work/project")
        let moved = try #require(DesignOwner(model))
        #expect(!workspace.current)
        let destination = try #require(moved.draft)
        let source = try #require(original.draft)
        #expect(model.designDrafts.scene(for: destination).boards.count == 1)
        #expect(model.designDrafts.scene(for: source).boards.isEmpty)
        #expect(client.calls.isEmpty)
    }

    @Test func importsRuntimeArtworkOnceAndPreservesDurableEdits() throws {
        let client = DesignFixtureClient()
        try client.seed()
        let saved = DesignFile(profile: "default", session: "stored", root: client.file.root)
        try saved.prepare(profile: "default", session: "stored", runtime: "chat")
        let initial = try client.file.read()
        #expect(try saved.read() == initial)
        _ = try saved.apply(.board("second", .zero, "Second"), revision: 1)
        try saved.prepare(profile: "default", session: "stored", runtime: "chat")
        #expect(try saved.read().boards.count == 2)
        #expect(try client.file.read().boards.count == 1)
    }

    @Test func projectsOnlyValidatedArtboardsAndPreservesLastGoodRevision() async throws {
        let client = DesignFixtureClient()
        try client.seed()
        let model = DockModel(initialSessionID: "design-chat", loadArchives: false, rpcClient: client)
        let owner = try #require(DesignOwner(model))
        let state = DesignWorkspace(model: model, owner: owner, file: client.file)
        await state.refresh()
        let scene = try #require(state.scene)
        #expect(client.calls.isEmpty)
        #expect(scene.bounds == CGRect(x: -30, y: 10, width: 800, height: 500))
        #expect(DesignArtwork.hit(CGPoint(x: 45, y: 80), in: scene)?.id == "title")
        #expect(DesignArtwork.hit(CGPoint(x: 431, y: 141), in: scene)?.id == "cover")
        #expect(DesignArtwork.hit(CGPoint(x: 550, y: 255), in: scene)?.id == "sun")
        let good = try Data(contentsOf: client.file.url)
        try Data("invalid".utf8).write(to: client.file.url)
        await state.refresh()
        #expect(state.stale != nil && !state.editable && state.scene == scene)
        try good.write(to: client.file.url)
        await state.refresh()
        #expect(state.editable && state.scene == scene)
    }

    @Test func canvasStartsInPanModeAndRestoresItOnlyOnEntry() async throws {
        let client = DesignFixtureClient()
        try client.seed()
        let model = DockModel(initialSessionID: "design-chat", loadArchives: false, rpcClient: client)
        defer { model.shutdown() }
        let workspace = DesignWorkspace(model: model, owner: try #require(DesignOwner(model)), file: client.file)
        #expect(workspace.handTool)
        workspace.handTool = false
        await workspace.refresh()
        #expect(!workspace.handTool)
        workspace.placingPin = true
        await workspace.activateCanvas()
        #expect(workspace.handTool && !workspace.placingPin)
        let count = try #require(workspace.scene?.boards.count)
        workspace.addBoard(format: .desktop)
        let deadline = ContinuousClock.now + .seconds(2)
        while workspace.saving && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(workspace.scene?.boards.count == count + 1)
        #expect(workspace.handTool)
    }

    @Test func nativeHandoffIncludesBoardAndNeverFollowsAReusedModel() async throws {
        let client = DesignFixtureClient()
        try client.seed()
        let model = DockModel(initialSessionID: "design-chat", loadArchives: false, rpcClient: client)
        let workspace = DesignWorkspace(model: model, owner: try #require(DesignOwner(model)), file: client.file)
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
        #expect(client.calls.isEmpty)
    }

    @Test func layerPreviewAndHistoryRespectRevisions() async throws {
        let client = DesignFixtureClient()
        try client.seed()
        let file = client.file
        let scene = try file.read()
        let board = try #require(scene.boards.first)
        var draft = DesignDraft.new(.rect, on: board, revision: scene.revision)
        draft.node.radius = 20
        #expect(draft.preview(in: scene)?.board == board.id)
        #expect(scene.nodes.count == 3)
        let newer = try file.apply(.layer(draft.node), revision: 1)
        #expect(newer.nodes.last == draft.node)
        #expect(draft.preview(in: newer) == nil)
        draft.node.width = -1
        #expect(draft.preview(in: scene) == nil)
        let undone = try file.apply(.history(.undo), revision: 2)
        #expect(undone.nodes == scene.nodes && undone.canRedo == true)
        let redone = try file.apply(.history(.redo), revision: 3)
        #expect(redone.nodes == newer.nodes && redone.canUndo == true)
        let agent = try file.publish(Data(#"{"revision":4,"changes":[{"id":"title","text":"New"}]}"#.utf8))
        #expect(agent.canUndo == false && agent.canRedo == false)
        #expect(agent.node("title")?.text == "New")
    }

    @Test func writesUseExactRevisionAndSession() throws {
        let client = DesignFixtureClient()
        try client.seed()
        let file = client.file
        let other = DesignFile(profile: "other", session: "chat", root: file.root)
        #expect(try other.read().nodes.isEmpty)
        #expect(DesignFile(key: "../other") == nil)
        #expect(try file.apply(.move("sun", CGPoint(x: 24, y: 7)), revision: 1).node("sun")?.x == 24)
        #expect(throws: DesignFailure.conflict) { try file.apply(.text("title", "Stale"), revision: 1) }
        #expect(throws: DesignFailure.invalid) { try file.apply(.remove("cover"), revision: 2) }
        let invalid = Data(
            #"{"revision":2,"changes":[{"id":"title","text":"Changed"},{"id":"sun","board":"missing"}]}"#.utf8)
        #expect(throws: (any Error).self) { try file.publish(invalid) }
        #expect(try file.read().node("title")?.text == "The long day")
        #expect(try file.read().revision == 2)
    }

    @Test func canvasIsAvailableWithoutMatchingWords() throws {
        let file = DesignFile(profile: "default", session: "fixture", root: .temporaryDirectory)
        for text in ["Try a quieter version", "Another one", "Hello"] {
            let prompt = DesignCommand.prompt(text, file: file)
            #expect(prompt.contains("--design") && prompt.contains(file.key))
            #expect(prompt.hasSuffix(" open\n</herm-design>"))
            #expect(GenerativeUIIntegration.displayUserText(prompt) == text)
        }
        let output = DesignCommand.openReceipt(key: file.key)
        for code in [0, 1] {
            let data = try JSONSerialization.data(withJSONObject: ["output": output + "\n", "exit_code": code])
            let result = String(decoding: data, as: UTF8.self)
            #expect(DesignCommand.receipt(result, key: file.key) == (code == 0 ? .opened : nil))
        }
        #expect(DesignCommand.receipt(output, key: "other") == nil)
    }

    @Test func commandIsScopedAndHiddenInTranscript() throws {
        let file = DesignFile(profile: "default", session: "fixture", root: .temporaryDirectory)
        let prompt = DesignCommand.prompt("Design a poster", file: file)
        #expect(prompt.contains("--design") && prompt.contains(file.key))
        #expect(GenerativeUIIntegration.displayUserText(prompt) == "Design a poster")
        let output = "herm-design-saved \(file.key) 7"
        let receipt = try JSONSerialization.data(withJSONObject: ["output": output, "exit_code": 0])
        #expect(DesignCommand.receipt(String(decoding: receipt, as: UTF8.self), key: file.key) == .saved)
        #expect(DesignCommand.receipt(output, key: "different") == nil)
    }

    @Test(arguments: ["design-chat", "saved-chat"], [true, false])
    func onlyFirstCanvasSaveOpensTheOwningInspector(stored: String, openFirst: Bool) throws {
        let suite = "design-reveal-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = DockModel(
            defaults: defaults, initialSessionID: "design-chat", loadArchives: false, rpcClient: DesignFixtureClient())
        model.sessionStorageID = stored
        model.storageIDsByRuntimeID["design-chat"] = stored
        let key = DesignFile(profile: "default", session: stored).key
        #expect(DesignOwner(model)?.file.key == key)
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
            let result = valid ? "herm-design-saved \(key) 1" : "other"
            let output = openFirst && id != "second" && valid ? DesignCommand.openReceipt(key: key) : result
            model.handleEvent(
                "tool.start", params: ["session_id": session, "payload": ["id": id, "name": "terminal"]])
            model.handleEvent(
                "tool.complete",
                params: [
                    "session_id": session, "herm_trace_replayed": replay,
                    "payload": ["id": id, "result": output],
                ])
        }
        send("other", session: "different")
        send("invalid", valid: false)
        #expect(reveals == 0)
        send("first")
        // Reading instructions (open) must not pop the canvas; only a real save does.
        #expect(reveals == (openFirst ? 0 : 1))
        #expect((model.designDrafts.livePublication == nil) == openFirst)
        send("second")
        #expect(model.designDrafts.livePublication != nil)
        #expect(reveals == 1)
        model.handleEvent("message.start", params: ["session_id": "design-chat", "payload": [String: String]()])
        send("old", replay: true)
        #expect(reveals == 1)
    }

    @Test func migrateOnlyOnceAndPreserveLayerOrder() throws {
        let client = DesignFixtureClient()
        let file = client.file
        let directory = file.root.appendingPathComponent("plugin-data/agent-plugin-herm-26bbd553")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        let source = directory.appendingPathComponent("design.sqlite")
        try #require(sqlite3_open(source.path, &db) == SQLITE_OK)
        let sql = ##"""
            CREATE TABLE scenes (chat TEXT PRIMARY KEY, rev INTEGER, scene TEXT);
            INSERT INTO scenes VALUES ('chat',8,'{"z":{"id":"z","kind":"board","x":0,"y":0,"width":600,"height":300,"text":"Title","fill":"#ffffff"},"a":{"id":"a","kind":"text","board":"z","x":5,"y":5,"text":"First","fill":"#222222"}}');
            """##
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        try DesignLegacy.migrate(to: file, profile: "default", session: "other", home: file.root)
        #expect(try file.read().nodes.isEmpty)
        try DesignLegacy.migrate(to: file, profile: "default", session: "chat", home: file.root)
        #expect(try file.read().nodes.map(\.id) == ["z", "a"])
        _ = try file.apply(.text("a", "Updated"), revision: 8)
        try DesignLegacy.migrate(to: file, profile: "default", session: "chat", home: file.root)
        #expect(try file.read().node("a")?.text == "Updated")
    }

    @Test func independentWritersCheckRevisionUnderLock() async throws {
        let client = DesignFixtureClient()
        try client.seed()
        let file = client.file
        let successes = await withTaskGroup(of: Bool.self) { group in
            for name in ["First", "Second"] {
                group.addTask { (try? file.apply(.text("title", name), revision: 1)) != nil }
            }
            var count = 0
            for await saved in group where saved { count += 1 }
            return count
        }
        #expect(successes == 1)
        #expect(try file.read().revision == 2)
    }

    @Test func starterArtboardsAreEditableAndUndoableBeforeSending() async throws {
        let client = DesignFixtureClient()
        let model = DockModel(loadArchives: false, rpcClient: client)
        let workspace = DesignWorkspace(model: model, owner: try #require(DesignOwner(model)), file: client.file)
        await workspace.refresh()
        for format in DesignFormat.allCases {
            workspace.addBoard(format: format)
            #expect(workspace.board?.frame.size == format.size)
        }
        let boards = try #require(workspace.scene?.boards)
        #expect(boards.count == 4)
        #expect(zip(boards, boards.dropFirst()).allSatisfy { $0.frame.maxX < $1.frame.minX })
        workspace.history(.undo)
        #expect(workspace.scene?.boards.count == 3)
        workspace.history(.redo)
        #expect(workspace.scene?.boards == boards)
        #expect(client.calls.isEmpty)
    }

    @Test func followAndReviewUseTheLatestSavedBoardAndRespectManualZoom() async throws {
        let client = DesignFixtureClient()
        try client.seed()
        let model = DockModel(initialSessionID: "review", loadArchives: false, rpcClient: client)
        let workspace = DesignWorkspace(model: model, owner: try #require(DesignOwner(model)), file: client.file)
        await workspace.refresh()
        workspace.toggleFollow()
        let changes = Data(
            #"{"revision":1,"changes":[{"id":"sun","remove":true},{"id":"other","kind":"board","x":960,"text":"Other","width":600,"height":400}]}"#
                .utf8)
        _ = try client.file.publish(changes)
        await workspace.refresh(live: true)
        let review = try #require(workspace.review)
        #expect(review.summary.contains("Removed [sun]"))
        #expect(review.summary.contains("Added [other]"))
        let size = CGSize(width: 400, height: 600)
        let board = try #require(workspace.scene?.node("other"))
        #expect(workspace.displayCamera(in: size) == DesignCamera.fit(board.frame, in: size))
        workspace.camera = workspace.displayCamera(in: size).zoom(1.25, around: .zero)
        #expect(!workspace.followingAgent)
        workspace.shareReview(review) {}
        #expect(model.attachedContexts.first?.body == review.summary)
        #expect(client.calls.isEmpty)
    }

    @Test func pinStagesBoardCoordinatesOnlyForTheOwningChat() async throws {
        let client = DesignFixtureClient()
        try client.seed()
        let model = DockModel(initialSessionID: "pin", loadArchives: false, rpcClient: client)
        let workspace = DesignWorkspace(model: model, owner: try #require(DesignOwner(model)), file: client.file)
        await workspace.refresh()
        workspace.placePin(at: CGPoint(x: -40, y: 10)) {}
        #expect(model.attachedContexts.isEmpty)
        workspace.placePin(at: CGPoint(x: 555, y: 265)) {}
        #expect(workspace.pin?.location == CGPoint(x: 585, y: 255))
        #expect(model.attachedContexts.first?.body.contains("[sun]") == true)
        model.sessionID = "elsewhere"
        workspace.placePin(at: CGPoint(x: 20, y: 20)) {}
        #expect(model.attachedContexts.count == 1)
        #expect(client.calls.isEmpty)
    }

    @Test func liveRefreshFollowsBoardsAndPreservesManualCamera() async throws {
        let client = DesignFixtureClient()
        let model = DockModel(initialSessionID: "design-live", loadArchives: false, rpcClient: client)
        let workspace = DesignWorkspace(model: model, owner: try #require(DesignOwner(model)), file: client.file)
        await workspace.refresh()
        #expect(workspace.camera == nil && workspace.reveal == nil)
        try client.seed()
        await workspace.refresh(live: true)
        #expect(workspace.scene?.boards.count == 1 && workspace.camera == nil)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            #expect(workspace.reveal?.steps.count == 3)
        }
        let manual = DesignCamera(origin: CGPoint(x: 60, y: -120), scale: 1.5)
        workspace.camera = manual
        let update = Data(
            #"{"revision":1,"changes":[{"id":"next","kind":"board","text":"Next","width":900,"height":500,"x":900}]}"#
                .utf8)
        _ = try client.file.publish(update)
        await workspace.refresh(live: true)
        #expect(workspace.camera == manual && workspace.scene?.boards.count == 2)
        let scene = try #require(workspace.scene)
        let size = CGSize(width: 400, height: 500)
        let fit = DesignCamera.fit(scene.bounds, in: size)
        for board in scene.boards {
            #expect(fit.origin.x + board.frame.minX * fit.scale >= 0)
            #expect(fit.origin.x + board.frame.maxX * fit.scale <= size.width)
        }
        _ = try client.file.apply(.move("sun", CGPoint(x: 220, y: 205)), revision: 2)
        await workspace.refresh()
        #expect(workspace.reveal == nil && workspace.scene?.revision == 3)
    }

    @Test func hiddenCanvasRejoinsAnActiveRevealUnlessTheUserDismissedIt() async throws {
        let client = DesignFixtureClient()
        try client.seed()
        let model = DockModel(initialSessionID: "design-chat", loadArchives: false, rpcClient: client)
        let owner = try #require(DesignOwner(model))
        let workspace = DesignWorkspace(model: model, owner: owner, file: client.file)
        await workspace.refresh()
        let scene = try #require(workspace.scene)
        let reveal = DesignReveal(from: nil, to: scene, continuing: nil, now: ProcessInfo.processInfo.systemUptime)
        let view = DesignCanvasView(frame: .zero)
        view.workspace = workspace
        view.present(reveal)
        #expect(view.reveal?.revision == scene.revision)
        view.suspendPresentation()
        #expect(view.reveal == nil)
        view.present(reveal)
        #expect(view.reveal?.end == reveal.end)
        view.present(nil)
        view.suspendPresentation()
        view.present(reveal)
        #expect(view.reveal == nil)
    }

    @Test func agentCursorTracksBoardRelativeLayersAndFadesAfterTheSave() throws {
        let client = DesignFixtureClient()
        try client.seed()
        let scene = try client.file.read()
        let reveal = DesignReveal(from: nil, to: scene, continuing: nil, now: 10)
        let cursor = DesignAgentCursor(scene: scene, reveal: reveal)
        #expect(cursor.sample(at: 9) == nil)
        let sun = try #require(cursor.sample(at: 10.31))
        #expect(sun.point == CGPoint(x: 555, y: 265))
        #expect(sun.opacity == 1)
        let title = try #require(scene.node("title"))
        let final = try #require(cursor.sample(at: cursor.end - 0.1))
        #expect(final.point.x == DesignArtwork.frame(title).midX - 30)
        #expect(final.opacity > 0 && final.opacity < 1)
        #expect(cursor.sample(at: cursor.end) == nil)
        let unchanged = DesignReveal(from: scene, to: scene, continuing: nil, now: 12)
        #expect(DesignAgentCursor(scene: scene, reveal: unchanged).sample(at: 12.2) == nil)
    }

    @Test func liveLayersAppearInBoardOrderAndContinueAcrossSaves() throws {
        let client = DesignFixtureClient()
        try client.seed()
        let first = try client.file.read()
        let reveal = DesignReveal(from: nil, to: first, continuing: nil, now: 10)
        let board = try #require(reveal.steps["cover"])
        let shape = try #require(reveal.steps["sun"])
        let title = try #require(reveal.steps["title"])
        #expect(board.start < shape.start && shape.start < title.start)
        #expect(board.progress(at: 10.2) > 0 && title.progress(at: 10.2) == 0)
        let next = try client.file.publish(Data(#"{"revision":1,"changes":[{"id":"sun","x":40}]}"#.utf8))
        let overlap = DesignReveal(from: first, to: next, continuing: reveal, now: 10.4)
        #expect(overlap.steps["cover"] == nil)
        #expect(overlap.steps["title"]?.start == title.start)
        #expect(overlap.steps["sun"]?.previous?.x == 460)
        #expect(overlap.steps.values.allSatisfy { $0.progress(at: overlap.end + 0.01) == 1 })
        #expect(next.node("sun")?.x == 40)
        let settled = DesignReveal(from: next, to: next, continuing: overlap, now: 20)
        #expect(settled.steps.isEmpty)
    }

    @Test func canvasFitClearsFloatingToolsAndTitles() {
        let board = CGRect(x: -120, y: 220, width: 390, height: 844)
        for size in [CGSize(width: 320, height: 460), CGSize(width: 980, height: 720)] {
            let camera = DesignCamera.fit(board, in: size)
            let top = camera.origin.y + board.minY * camera.scale
            let bottom = camera.origin.y + board.maxY * camera.scale
            #expect(top - 24 >= 56)
            #expect(size.height - bottom >= 96)
        }
        let tiny = DesignCamera.fit(board, in: CGSize(width: 280, height: 140))
        #expect(tiny.scale > 0.05)
    }

    @Test func gridKeepsReadableSpacingThroughZoom() {
        for scale: CGFloat in [0.001, 0.25, 0.8, 1, 2, 8] {
            let camera = DesignCamera(origin: CGPoint(x: -340, y: 930), scale: scale)
            #expect((16...32).contains(camera.gridSpacing))
        }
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
        try client.seed()
        let model = DockModel(initialSessionID: "design-render", loadArchives: false, rpcClient: client)
        let workspace = DesignWorkspace(model: model, owner: try #require(DesignOwner(model)), file: client.file)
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
