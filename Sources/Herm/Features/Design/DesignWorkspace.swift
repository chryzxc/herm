import AppKit
import Combine

extension Notification.Name {
    static let hermDesignChanged = Notification.Name("hermDesignChanged")
}

struct DesignOwner: Hashable {
    let conversation: ObjectIdentifier
    let workspace: String
    let profile: String
    let session: String
    let draft: SessionComposerDraft.Key?
    let runtime: String?
    var file: DesignFile { DesignFile(profile: profile, session: session) }

    @MainActor init?(_ model: DockModel) {
        guard model.sharesMacWorkspace, model.secondaryGatewaySettings == nil else { return nil }
        conversation = ObjectIdentifier(model)
        workspace = WorkspaceIdentity.session(model)
        profile = model.sessionProfileID ?? model.profileScopeID ?? "default"
        runtime = model.sessionID.flatMap { $0.isEmpty ? nil : $0 }
        let saved = model.sessionStorageID.flatMap { $0.isEmpty ? nil : $0 }
        if let id = runtime.flatMap({ model.storageIDsByRuntimeID[$0] ?? $0 }) ?? saved {
            session = id
            draft = nil
        } else {
            session = "draft"
            draft = SessionComposerDraft.Key(
                profileID: profile, sessionID: nil, projectPath: model.newSessionProjectPath)
        }
    }
}

@MainActor
final class DesignWorkspace: ObservableObject {
    let owner: DesignOwner
    weak var model: DockModel?
    @Published private(set) var scene: DesignScene?
    @Published private(set) var stale: String?
    @Published var notice: String?
    @Published private(set) var saving = false
    @Published var selection: String?
    @Published var camera: DesignCamera? {
        didSet {
            if followingAgent { followingAgent = false }
            reveal = nil
        }
    }
    @Published private(set) var followingAgent = false
    private var agentBoardID: String?
    @Published var bookmarkedView: (center: CGPoint, scale: CGFloat)?

    func toggleFollow() {
        let enable = !followingAgent
        camera = nil
        followingAgent = enable
    }

    func displayCamera(in size: CGSize) -> DesignCamera {
        if let camera { return camera }
        let target = followingAgent ? scene?.node(agentBoardID)?.frame : nil
        return .fit(target ?? scene?.bounds ?? .null, in: size)
    }
    @Published var handTool = true
    @Published var placingPin = false
    @Published private(set) var pin: DesignPin?
    private(set) var review: DesignReview?

    func activateCanvas() async {
        placingPin = false
        handTool = true
        await refresh()
    }

    func focus(_ node: DesignNode, in viewport: CGSize) {
        guard let scene, scene.node(node.id) == node else { return }
        let board = scene.node(node.board)
        let rect = DesignArtwork.frame(node).offsetBy(dx: board?.x ?? 0, dy: board?.y ?? 0)
        selection = node.id
        camera = .fit(rect, in: viewport)
    }

    func placePin(at point: CGPoint, close: () -> Void) {
        guard let scene, let target = DesignPin(world: point, scene: scene) else {
            notice = "Choose a spot inside an artboard."
            return
        }
        let layer = DesignArtwork.hit(point, in: scene)?.id ?? target.boardID
        let x = Int(target.location.x.rounded())
        let y = Int(target.location.y.rounded())
        let context = ChatContext(
            id: "design:\(owner.session):pin:\(target.boardID):\(x):\(y)",
            title: "Canvas pin · \(x), \(y)",
            body:
                "Canvas revision \(scene.revision), artboard [\(target.boardID)], layer [\(layer)]. Point (\(x), \(y)) in design units from the artboard’s top left. Read the current document and check the target before editing."
        )
        guard stage(context) else { return }
        pin = target
        selection = layer
        placingPin = false
        close()
        model?.requestComposerFocus()
    }

    func shareReview(_ review: DesignReview, close: () -> Void) {
        guard scene?.revision == review.to else {
            notice = "The canvas changed. Open the latest review."
            return
        }
        let context = ChatContext(
            id: "design:\(owner.session):review:\(review.to)",
            title: "Canvas · \(review.changes.count) changes", body: review.summary)
        guard stage(context) else { return }
        close()
        model?.requestComposerFocus()
    }

    private func stage(_ context: ChatContext) -> Bool {
        guard current, editable, let model, model.sessionActionsReady, !model.isRestoringSession else {
            notice = "Return to the original chat to add this context."
            return false
        }
        model.attachedContexts.removeAll { $0.id == context.id }
        model.attachedContexts.append(context)
        notice = nil
        return true
    }
    @Published var editor: Editor?
    private var stagedImage: (board: String, revision: Int, id: UUID)?
    private var reading = false
    private var pending = false

    struct Editor {
        let id: String
        let revision: Int
        var draft: String
    }

    private let importsLegacy: Bool
    private let file: DesignFile

    init(model: DockModel, owner: DesignOwner, file: DesignFile? = nil) {
        importsLegacy = file == nil
        self.file = file ?? owner.file
        self.model = model
        self.owner = owner
    }

    var selected: DesignNode? { scene?.node(selection) }
    var board: DesignNode? { scene?.node(selected?.board ?? selection) }
    var editable: Bool { scene != nil && stale == nil && !saving && editor == nil }
    var current: Bool { model.flatMap(DesignOwner.init) == owner }
    private(set) var reveal: DesignReveal?
    private var livePending = false

    func refresh(live: Bool = false) async {
        livePending = livePending || live
        if reading {
            pending = true
            return
        }
        reading = true
        defer { reading = false }
        repeat {
            pending = false
            let requestedLive = livePending
            livePending = false
            guard current else {
                stale = "The original chat is no longer connected."
                return
            }
            if let key = owner.draft, let model {
                scene = model.designDrafts.scene(for: key)
                stale = nil
                return
            }
            do {
                try await model?.designDrafts.savePending(to: file)
                let next = try await Task.detached(priority: .userInitiated) { [file, importsLegacy, owner] in
                    if importsLegacy {
                        try file.prepare(profile: owner.profile, session: owner.session, runtime: owner.runtime)
                    }
                    return try file.read()
                }.value
                guard current else { return }
                if next.revision != scene?.revision {
                    let now = ProcessInfo.processInfo.systemUptime
                    let publication = model?.designDrafts.livePublication
                    let openingLive =
                        scene == nil && next.revision == 1 && publication?.key == file.key
                        && now - (publication?.time ?? 0) < 3
                    let agentSave =
                        (requestedLive || livePending || openingLive) && !saving
                        && next.canUndo == false && next.canRedo == false
                    let before = scene ?? (openingLive ? DesignDocument().scene : nil)
                    review = agentSave ? before.map { DesignReview(before: $0, after: next) } : nil
                    if agentSave {
                        let changed =
                            review?.changes.last(where: { !$0.removed })?.node
                            ?? review?.changes.last?.node ?? next.nodes.last
                        agentBoardID = changed?.board ?? changed?.id
                    }
                    pin = nil
                    placingPin = false
                    let animate = agentSave && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                    reveal = animate ? DesignReveal(from: scene, to: next, continuing: reveal, now: now) : nil
                    scene = next
                    if selected == nil { selection = nil }
                }
                stale = nil
            } catch {
                stale =
                    "Couldn’t open this design. "
                    + HermesDiagnosticsService.safeSummary(error.localizedDescription)
            }
        } while pending
    }

    func commit(_ edit: DesignEdit, at revision: Int) {
        guard !saving, stale == nil, current else { return }
        guard revision == scene?.revision else {
            notice = "The canvas changed. Review it before retrying."
            return
        }
        saving = true
        notice = nil
        func didSave() {
            guard current else { return }
            editor = nil
            pin = nil
            placingPin = false
            if case .layer(let node) = edit { selection = node.id }
            if case .board(let id, _, _) = edit { selection = id }
            if let model { NotificationCenter.default.post(name: .hermDesignChanged, object: model) }
        }
        if let key = owner.draft, let model {
            defer { saving = false }
            do {
                try model.designDrafts.apply(edit, at: revision, to: key)
                scene = model.designDrafts.scene(for: key)
                if selected == nil { selection = nil }
                didSave()
            } catch {
                notice = HermesDiagnosticsService.safeSummary(error.localizedDescription)
            }
            return
        }
        Task {
            defer { saving = false }
            guard current else { return }
            do {
                _ = try await Task.detached(priority: .userInitiated) { [file] in
                    try file.apply(edit, revision: revision)
                }.value
                didSave()
            } catch DesignFailure.conflict {
                notice = "The canvas changed. Review it before retrying."
            } catch {
                notice = "Edit unconfirmed. " + HermesDiagnosticsService.safeSummary(error.localizedDescription)
            }
            await refresh()
        }
    }

    func history(_ action: DesignHistory) {
        guard editable, let scene, (action == .undo ? scene.canUndo : scene.canRedo) == true else { return }
        commit(.history(action), at: scene.revision)
    }

    func beginEdit() {
        guard editable, let scene, let selected, let text = selected.text else { return }
        editor = Editor(id: selected.id, revision: scene.revision, draft: text)
    }

    func addBoard() { addBoard(format: nil) }

    func addBoard(format: DesignFormat?) {
        guard editable, let scene else { return }
        let start = scene.bounds.isNull ? .zero : CGPoint(x: scene.bounds.maxX + 80, y: scene.bounds.minY)
        camera = nil
        if let format {
            let board = DesignNode(
                id: UUID().uuidString, kind: .board, board: nil,
                x: start.x, y: start.y, width: format.size.width, height: format.size.height,
                text: "\(format.rawValue) \(scene.boards.count + 1)", fill: DockArtworkFill(.white))
            commit(.layer(board), at: scene.revision)
        } else {
            commit(.board(UUID().uuidString, start, "Artboard \(scene.boards.count + 1)"), at: scene.revision)
        }
    }

    func handoff(withImage: Bool, close: () -> Void) {
        guard current, let model, model.sessionActionsReady, !model.isRestoringSession,
            editable, let scene, let selected, let board
        else {
            notice = "Return to the original chat to add this selection."
            return
        }
        let alreadyAttached =
            stagedImage.map { staged in
                staged.board == board.id && staged.revision == scene.revision
                    && model.pendingImages.contains { $0.id == staged.id }
            } ?? false
        if withImage && !alreadyAttached {
            guard let image = DesignArtwork.image(board, in: scene), model.stageImage(image),
                let attachment = model.pendingImages.last
            else {
                notice = "Couldn’t attach this artboard."
                return
            }
            stagedImage = (board.id, scene.revision, attachment.id)
        }
        let name = String((selected.text ?? selected.kind.title).prefix(40))
        let context = ChatContext(
            id: "design:\(owner.session):\(selected.id)",
            title: "Design · \(name)",
            body: """
                Selected Design \(selected.kind.rawValue) [\(selected.id)] on board [\(board.id)], revision \(scene.revision).
                Read the current Herm Design document before editing. Preserve unrelated layers.
                """)
        guard stage(context) else { return }
        close()
        model.requestComposerFocus()
    }
}
