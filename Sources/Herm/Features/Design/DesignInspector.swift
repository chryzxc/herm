import SwiftUI

struct DesignInspector: View {
    @StateObject private var workspace: DesignWorkspace
    let visible: Bool

    init(model: DockModel, owner: DesignOwner, visible: Bool) {
        _workspace = StateObject(wrappedValue: DesignWorkspace(model: model, owner: owner))
        self.visible = visible
    }

    var body: some View {
        DesignSurface(workspace: workspace, expanded: false, visible: visible)
    }
}

struct DesignSurface: View {
    @ObservedObject var workspace: DesignWorkspace
    let expanded: Bool
    let visible: Bool
    @Environment(\.expandedReviewRouter) private var router
    @State private var sheet = false
    @State private var draft: DesignDraft?
    @FocusState private var typing: Bool
    private var style: DockThemePalette { DockThemePalette(theme: DockThemeRuntime.current) }

    var body: some View {
        VStack(spacing: 8) {
            toolbar.dockPadding(.horizontal, DockSpacing.inspectorInset)
            if let scene = workspace.scene, !scene.nodes.isEmpty {
                DesignCanvas(workspace: workspace, preview: draft?.preview(in: scene), ask: { ask(false) })
                    .background(Color.dockSurface2)
                    .clipped()
                    .disabled(workspace.editor != nil)
            } else {
                empty.dockPadding(.horizontal, DockSpacing.inspectorInset)
            }
            if let editor = workspace.editor {
                textEditor(editor).dockPadding(.horizontal, DockSpacing.inspectorInset)
            } else if let scene = workspace.scene, !scene.nodes.isEmpty {
                selectionBar(scene).dockPadding(.horizontal, DockSpacing.inspectorInset)
            }
            if workspace.owner.draft != nil, workspace.scene?.nodes.isEmpty == false {
                Text("Send a message to save this design with the chat.")
                    .dockFont(.body).foregroundStyle(Color.dockSecondaryText).multilineTextAlignment(.center)
                    .dockPadding(.horizontal, DockSpacing.inspectorInset)
            }
            if let error = workspace.stale ?? workspace.notice {
                HStack {
                    Text(error).dockFont(.body).lineLimit(3).help(error)
                    Spacer(minLength: 0)
                    if workspace.stale != nil {
                        Button("Retry") { Task { await workspace.refresh() } }.buttonStyle(.dockSecondary)
                    } else {
                        Button("Dismiss") { workspace.notice = nil }.buttonStyle(.dockSecondary)
                    }
                }
                .foregroundStyle(Color.dockSecondaryText)
                .dockPadding(.horizontal, DockSpacing.inspectorInset)
            }
        }
        .dockButtonSize(.compact)
        .popover(isPresented: Binding(get: { draft != nil }, set: { if !$0 { draft = nil } }), arrowEdge: .trailing) {
            if let binding = Binding($draft) {
                DesignProperties(draft: binding, workspace: workspace) { draft = nil }
            }
        }
        .task(id: visible) {
            guard visible else { return }
            await workspace.refresh()
        }
        .onReceive(DistributedNotificationCenter.default().publisher(for: DesignCommand.published)) { note in
            guard visible, workspace.owner.draft == nil, note.object as? String == workspace.owner.file.key else {
                return
            }
            Task { await workspace.refresh(live: true) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .hermDesignChanged)) { note in
            guard visible, let source = note.object as? DockModel, source === workspace.model else { return }
            Task { await workspace.refresh(live: !workspace.saving) }
        }
        .sheet(isPresented: $sheet) {
            fullPage.frame(minWidth: 640, minHeight: 460).modifier(ReviewSheetContext())
        }
    }

    private var fullPage: some View {
        DockExpandedPage(
            title: SessionInspector.Section.design.navigationTitle,
            subtitle: "Current chat", close: { close() }, trailing: { EmptyView() },
            content: { DesignSurface(workspace: workspace, expanded: true, visible: true) })
    }

    @Environment(\.dismiss) private var dismiss
    private func close(restoring: Bool = true) {
        if let router, !router.layers.isEmpty {
            router.close(restoreFocus: restoring)
        } else if expanded {
            dismiss()
        } else {
            sheet = false
        }
    }

    private func ask(_ image: Bool) {
        workspace.handoff(withImage: image) {
            if expanded { close(restoring: false) }
        }
    }

    private var empty: some View {
        VStack(spacing: 6) {
            if workspace.scene != nil {
                Text("Design with Herm").dockFont(.body, weight: .semibold)
                Text("Describe a design in chat or start with a blank artboard.")
                    .dockFont(.body).foregroundStyle(Color.dockSecondaryText)
                Button("Add artboard", icon: .plus, action: workspace.addBoard)
                    .buttonStyle(.dockPrimary).disabled(!workspace.editable)
            } else if workspace.stale == nil {
                DockLoadingIndicator().accessibilityLabel("Loading design")
            } else {
                Text("Design unavailable").dockFont(.body, weight: .semibold)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var toolbar: some View {
        HStack(spacing: 4) {
            Menu {
                Button("Artboard", action: workspace.addBoard)
                Divider()
                if let scene = workspace.scene,
                    let board = workspace.board ?? (scene.boards.count == 1 ? scene.boards.first : nil)
                {
                    ForEach([DesignNode.Kind.text, .rect, .ellipse], id: \.rawValue) { kind in
                        Button(kind.title) { draft = .new(kind, on: board, revision: scene.revision) }
                    }
                } else {
                    Text("Select an artboard to add layers")
                }
            } label: {
                DockIconLabel("Add", icon: .plus)
            }
            .menuStyle(.borderlessButton).fixedSize().disabled(!workspace.editable)
            DockIconButton(icon: .arrowCounterClockwise, label: "Undo (⌘Z)", hasBackground: false, style: style) {
                workspace.history(.undo)
            }.disabled(!workspace.editable || workspace.scene?.canUndo != true)
            DockIconButton(icon: .arrowClockwise, label: "Redo (⇧⌘Z)", hasBackground: false, style: style) {
                workspace.history(.redo)
            }.disabled(!workspace.editable || workspace.scene?.canRedo != true)
            Spacer(minLength: 0)
            DockIconButton(
                icon: .frameCorners, label: "Fit artboards (⌘0)",
                help: workspace.camera == nil
                    ? "Fitting all artboards automatically. Pan or zoom to pause."
                    : "Fit all artboards and follow new ones (⌘0)",
                isOn: workspace.camera == nil, hasBackground: false, style: style
            ) {
                workspace.camera = nil
            }.disabled(workspace.scene?.nodes.isEmpty != false)
            DockMenu {
                Button("Export artboards as PDF", icon: .filePdf) {
                    if let scene = workspace.scene { DesignArtwork.export(scene, workspace: workspace) }
                }.disabled(!workspace.editable || workspace.scene?.boards.isEmpty != false)
                Button("Refresh design") { Task { await workspace.refresh() } }
                if let node = workspace.selected, node.kind != .board, let scene = workspace.scene {
                    Divider()
                    Button("Delete layer", role: .destructive) {
                        workspace.commit(.remove(node.id), at: scene.revision)
                    }.disabled(!workspace.editable)
                }
            } label: {
                DockIconButtonLabel(icon: .dotsThree, isBusy: workspace.saving, hasBackground: false, style: style)
            }
            .accessibilityLabel("More design actions").help("More design actions")
            if !expanded {
                DockIconButton(icon: .arrowsOut, label: "Expand Design", hasBackground: false, style: style) {
                    if router?.present(fullPage) != true { sheet = true }
                }
            }
        }
    }

    private func layerChoice(_ node: DesignNode) -> some View {
        let name = String((node.text ?? node.kind.title).prefix(40))
        let suffix = UUID(uuidString: node.id) == nil ? node.id : String(node.id.prefix(4))
        return Button {
            workspace.selection = node.id
        } label: {
            Text(verbatim: (node.kind == .board ? "" : "    ") + name + " · " + suffix)
        }
    }

    private func selectionBar(_ scene: DesignScene) -> some View {
        let groups = Dictionary(grouping: scene.nodes, by: \.board)
        return HStack(spacing: 4) {
            Menu {
                ForEach(scene.boards) { board in
                    Section {
                        layerChoice(board)
                        ForEach((groups[board.id] ?? []).reversed()) { node in
                            layerChoice(node)
                        }
                    }
                }
            } label: {
                Text(verbatim: workspace.selected?.text ?? workspace.selected?.kind.title ?? "Select layer")
                    .dockFont(.body).lineLimit(1).truncationMode(.middle)
            }
            .menuStyle(.borderlessButton)
            .accessibilityLabel("Select artboard or layer")
            .frame(maxWidth: .infinity, alignment: .leading)
            if let board = workspace.board {
                DockIconButton(icon: .slidersHorizontal, label: "Layer properties", hasBackground: false, style: style)
                {
                    if let node = workspace.selected {
                        draft = DesignDraft(node: node, revision: scene.revision, inserting: false)
                    }
                }
                DockIconButton(
                    icon: .copy, label: "Copy artboard image or drag it into another app",
                    hasBackground: false, style: style
                ) {
                    guard let image = DesignArtwork.image(board, in: scene) else {
                        workspace.notice = "Couldn’t render this board."
                        return
                    }
                    NSPasteboard.general.clearContents()
                    if !NSPasteboard.general.writeObjects([image]) { workspace.notice = "Couldn’t copy this board." }
                }
                .onDrag {
                    guard let image = DesignArtwork.image(board, in: scene) else { return NSItemProvider() }
                    let item = NSItemProvider(object: image)
                    item.suggestedName = board.id
                    return item
                }
                DockIconButton(
                    icon: .paperclip, label: "Add artboard image and selection to this chat’s draft",
                    hasBackground: false, style: style
                ) { ask(true) }
                Button("Ask Herm") { ask(false) }.buttonStyle(.dockPrimary)
                    .help("Add this layer to the original chat’s draft (⌘Return)")
            }
        }.frame(minHeight: 28).disabled(!workspace.editable)
    }

    private func textEditor(_ editor: DesignWorkspace.Editor) -> some View {
        let changed = workspace.scene?.revision != editor.revision
        let current = workspace.scene?.node(editor.id)
        return VStack(alignment: .leading, spacing: 6) {
            if changed {
                Text(current?.text.map { "Current text: " + $0 } ?? "Layer removed. Copy your draft before closing.")
                    .dockFont(.body).lineLimit(3)
            }
            TextField(
                "Layer text",
                text: Binding(get: { workspace.editor?.draft ?? "" }, set: { workspace.editor?.draft = $0 }),
                axis: .vertical
            ).lineLimit(1...5).focused($typing).onAppear { typing = true }
            HStack {
                Button("Cancel") { workspace.editor = nil }.buttonStyle(.dockSecondary)
                Spacer()
                if changed {
                    Button("Keep draft") {
                        if let revision = workspace.scene?.revision {
                            workspace.editor = .init(id: editor.id, revision: revision, draft: editor.draft)
                        }
                    }.buttonStyle(.dockSecondary).disabled(current?.text == nil)
                } else {
                    Button("Save") { workspace.commit(.text(editor.id, editor.draft), at: editor.revision) }
                        .buttonStyle(.dockPrimary)
                        .disabled(
                            workspace.stale != nil
                                || editor.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                || editor.draft.unicodeScalars.count > (current?.kind == .board ? 100 : 4096))
                }
            }
        }.disabled(workspace.saving)
    }
}
