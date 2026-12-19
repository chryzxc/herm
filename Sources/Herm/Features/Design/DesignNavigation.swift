import SwiftUI

struct DesignNavigation: View {
    @ObservedObject var workspace: DesignWorkspace
    let scene: DesignScene
    let viewport: CGSize
    let insert: (DesignNode.Kind, DesignNode) -> Void
    private var style: DockThemePalette { DockThemePalette(theme: DockThemeRuntime.current) }
    private var camera: DesignCamera { workspace.displayCamera(in: viewport) }
    private var center: CGPoint { CGPoint(x: viewport.width / 2, y: viewport.height / 2) }
    private var percent: String {
        let value = camera.scale * 100
        return value < 1 ? String(format: "%.1f%%", value) : "\(Int(value.rounded()))%"
    }
    private var index: Int? { scene.boards.firstIndex { $0.id == workspace.board?.id } }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            controls(showsTools: true, showsPager: true, compact: false)
            controls(showsTools: false, showsPager: true, compact: false)
            controls(showsTools: false, showsPager: false, compact: false)
            controls(showsTools: false, showsPager: false, compact: true)
        }
    }

    private func controls(showsTools: Bool, showsPager: Bool, compact: Bool) -> some View {
        HStack(spacing: 0) {
            DockFloatingToolbar {
                if !compact {
                    DockIconButton(
                        icon: .cursor, label: "Select and move layers",
                        isOn: !workspace.handTool && !workspace.placingPin, hasBackground: false, style: style
                    ) {
                        workspace.handTool = false
                        workspace.placingPin = false
                    }
                }
                DockIconButton(
                    icon: .hand, label: "Pan over artwork", help: "Drag anywhere to pan. Click again to select layers.",
                    isOn: workspace.handTool, hasBackground: false, style: style
                ) {
                    workspace.placingPin = false
                    workspace.handTool.toggle()
                }
                DockToolDivider()
                layers(compact: compact)
                if showsTools,
                    let board = workspace.board ?? (scene.boards.count == 1 ? scene.boards.first : nil)
                {
                    DockToolDivider()
                    HStack(spacing: 1) {
                        DockIconButton(icon: .textT, label: "Add text", hasBackground: false, style: style) {
                            insert(.text, board)
                        }
                        DockIconButton(icon: .rectangle, label: "Add rectangle", hasBackground: false, style: style) {
                            insert(.rect, board)
                        }
                        DockIconButton(icon: .circle, label: "Add ellipse", hasBackground: false, style: style) {
                            insert(.ellipse, board)
                        }
                    }.disabled(!workspace.editable)
                }
            }.fixedSize()
            Spacer(minLength: 8)
            if scene.boards.count > 1 && showsPager {
                DockFloatingToolbar {
                    DockIconButton(icon: .caretLeft, label: "Previous artboard", hasBackground: false, style: style) {
                        step(-1)
                    }
                    Text("\(index.map { String($0 + 1) } ?? "–") / \(scene.boards.count)")
                        .dockFont(.metadata).monospacedDigit().foregroundStyle(Color.dockSecondaryText)
                        .dockToolInset()
                    DockIconButton(icon: .caretRight, label: "Next artboard", hasBackground: false, style: style) {
                        step(1)
                    }
                }.fixedSize()
                Spacer(minLength: 8)
            }
            zoomControls.fixedSize()
        }
    }

    private var zoomControls: some View {
        DockFloatingToolbar {
            HStack(spacing: 0) {
                DockIconButton(icon: .minus, label: "Zoom out (⌘−)", hasBackground: false, style: style) {
                    zoom(0.8)
                }.disabled(camera.scale <= 0.001)
                Menu {
                    Button(workspace.followingAgent ? "Stop following Herm" : "Follow Herm’s edits", icon: .crosshair) {
                        workspace.toggleFollow()
                    }
                    Button("Fit all artboards (⌘0)", icon: .cornersOut) { workspace.camera = nil }
                    if let board = workspace.board {
                        Button("Fit current artboard", icon: .frameCorners) { focus(board) }
                    }
                    if let selected = workspace.selected, selected.kind != .board {
                        Button("Zoom to selection", icon: .magnifyingGlassPlus) { focus(selected) }
                    }
                    Divider()
                    ForEach([25, 50, 75, 100, 150, 200, 400], id: \.self) { value in
                        Button("\(value)%") { zoom(CGFloat(value) / 100 / camera.scale) }
                    }
                    Divider()
                    Button(
                        workspace.bookmarkedView == nil ? "Bookmark view" : "Replace bookmarked view", icon: .bookmark
                    ) {
                        workspace.bookmarkedView = (camera.world(center), camera.scale)
                    }
                    if let bookmark = workspace.bookmarkedView {
                        Button("Return to bookmarked view", icon: .arrowUUpLeft) {
                            workspace.camera = DesignCamera(
                                origin: CGPoint(
                                    x: center.x - bookmark.center.x * bookmark.scale,
                                    y: center.y - bookmark.center.y * bookmark.scale), scale: bookmark.scale)
                        }
                    }
                } label: {
                    Text(percent).dockFont(.body).monospacedDigit().fixedSize().dockToolInset()
                }
                .menuStyle(.borderlessButton).fixedSize().frame(minWidth: 58)
                .accessibilityLabel("Zoom and view options").accessibilityValue(percent)
                DockIconButton(icon: .plus, label: "Zoom in (⌘+)", hasBackground: false, style: style) {
                    zoom(1.25)
                }.disabled(camera.scale >= 8)
            }
            DockToolDivider()
            DockIconButton(
                icon: workspace.followingAgent ? .cursor : .frameCorners, label: "Fit artboards (⌘0)",
                help: workspace.followingAgent
                    ? "Following Herm’s edits. Click to fit all artboards."
                    : (workspace.camera == nil
                        ? "Fitting all artboards. Pan or zoom to pause." : "Fit all artboards (⌘0)"),
                isOn: workspace.camera == nil && !workspace.followingAgent, hasBackground: false, style: style
            ) { workspace.camera = nil }
        }
    }

    private func layers(compact: Bool) -> some View {
        Menu {
            if scene.boards.count > 1 {
                Button("Previous artboard", icon: .arrowLeft) { step(-1) }
                Button("Next artboard", icon: .arrowRight) { step(1) }
                Divider()
            }
            let groups = Dictionary(grouping: scene.nodes, by: \.board)
            ForEach(scene.boards) { board in
                Section {
                    choice(board)
                    ForEach((groups[board.id] ?? []).reversed()) { node in choice(node) }
                }
            }
        } label: {
            if compact {
                DockIcon(.stack, size: 15)
            } else {
                DockIconLabel("Layers", icon: .stack).dockFont(.body).dockToolInset()
            }
        }
        .menuStyle(.borderlessButton).fixedSize()
        .accessibilityLabel("Select artboard or layer")
    }

    private func choice(_ node: DesignNode) -> some View {
        let name = String((node.text ?? node.kind.title).prefix(40))
        let suffix = UUID(uuidString: node.id) == nil ? node.id : String(node.id.prefix(4))
        return Button {
            workspace.selection = node.id
            if node.kind == .board {
                focus(node)
            } else if let board = scene.node(node.board) {
                let frame = DesignArtwork.frame(node).offsetBy(dx: board.x, dy: board.y)
                let visible = CGRect(
                    origin: camera.world(.zero),
                    size: CGSize(width: viewport.width / camera.scale, height: viewport.height / camera.scale))
                if !visible.intersects(frame) { focus(node) }
            }
        } label: {
            Text(verbatim: (node.kind == .board ? "" : "    ") + name + " · " + suffix)
        }
    }

    private func step(_ delta: Int) {
        let boards = scene.boards
        guard !boards.isEmpty else { return }
        let start = index ?? (delta > 0 ? -1 : 0)
        focus(boards[(start + delta + boards.count) % boards.count])
    }

    private func focus(_ node: DesignNode) {
        workspace.focus(node, in: viewport)
    }

    private func zoom(_ factor: CGFloat) {
        workspace.camera = camera.zoom(factor, around: center)
    }
}
