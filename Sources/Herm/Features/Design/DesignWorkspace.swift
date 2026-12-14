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

    @MainActor init?(_ model: DockModel) {
        guard model.sharesMacWorkspace, model.secondaryGatewaySettings == nil,
            let id = model.sessionID, !id.isEmpty
        else { return nil }
        conversation = ObjectIdentifier(model)
        workspace = WorkspaceIdentity.session(model)
        profile = model.sessionProfileID ?? model.profileScopeID ?? "default"
        session = id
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

    init(model: DockModel, owner: DesignOwner) {
        self.model = model
        self.owner = owner
    }

    var selected: DesignNode? { scene?.node(selection) }
    var board: DesignNode? { scene?.node(selected?.board ?? selection) }
    var editable: Bool { scene != nil && stale == nil && !saving && editor == nil }
    var current: Bool { model.flatMap(DesignOwner.init) == owner }
    private var rpc: HermesDesignRPC? {
        guard current, let model else { return nil }
        return HermesDesignRPC(client: model.controlRPCClient, session: owner.session, profile: owner.profile)
    }

    func refresh() async {
        if reading {
            pending = true
            return
        }
        reading = true
        defer { reading = false }
        repeat {
            pending = false
            guard let rpc else {
                stale = "The original chat is no longer connected."
                return
            }
            do {
                let next = try await rpc.read(since: scene?.revision)
                guard current else { return }
                if let next {
                    scene = next
                    if selected == nil { selection = nil }
                }
                stale = nil
            } catch {
                stale =
                    "Design unavailable. Check that the Herm tools are enabled in Hermes Agent. "
                    + HermesDiagnosticsService.safeSummary(error.localizedDescription)
            }
        } while pending
    }

    func commit(_ edit: DesignEdit, at revision: Int) {
        guard !saving, stale == nil, let rpc else { return }
        guard revision == scene?.revision else {
            notice = "The canvas changed. Review it before retrying."
            return
        }
        saving = true
        notice = nil
        Task {
            defer { saving = false }
            guard current else { return }
            do {
                if try await rpc.apply(edit, revision: revision) {
                    editor = nil
                    if case .layer(let node) = edit { selection = node.id }
                    if case .board(let id, _, _) = edit { selection = id }
                } else {
                    notice = "The canvas changed. Review it before retrying."
                }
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
                Read the current document with herm_design_read before editing. Preserve unrelated layers.
                """)
        model.attachedContexts.removeAll { $0.id == context.id }
        model.attachedContexts.append(context)
        close()
        model.requestComposerFocus()
    }
}
