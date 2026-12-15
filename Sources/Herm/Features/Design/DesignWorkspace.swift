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
    @Published var camera: DesignCamera?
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
                    let animate =
                        (requestedLive || livePending || openingLive) && !saving
                        && next.canUndo == false && next.canRedo == false
                        && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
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

    func addBoard() {
        guard editable, let scene else { return }
        let start = scene.bounds.isNull ? .zero : CGPoint(x: scene.bounds.maxX + 80, y: scene.bounds.minY)
        camera = nil
        commit(.board(UUID().uuidString, start, "Artboard \(scene.boards.count + 1)"), at: scene.revision)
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
        model.attachedContexts.removeAll { $0.id == context.id }
        model.attachedContexts.append(context)
        close()
        model.requestComposerFocus()
    }
}
