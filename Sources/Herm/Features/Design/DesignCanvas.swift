import AppKit
import SwiftUI

struct DesignCanvas: NSViewRepresentable {
    @ObservedObject var workspace: DesignWorkspace
    var preview: DesignNode?
    let ask: () -> Void

    func makeNSView(context: Context) -> DesignCanvasView {
        let view = DesignCanvasView(frame: .zero)
        view.registerForDraggedTypes([.string])
        view.setAccessibilityElement(true)
        view.setAccessibilityLabel(
            "Design canvas. Drag the dotted background to pan. Drop text on an artboard or select a layer and press Return to edit."
        )
        return view
    }

    func updateNSView(_ view: DesignCanvasView, context: Context) {
        view.workspace = workspace
        view.preview = preview
        view.ask = ask
        view.present(preview == nil && workspace.editor == nil ? workspace.reveal : nil)
        view.window?.invalidateCursorRects(for: view)
        view.needsDisplay = true
    }
}

@MainActor
final class DesignCanvasView: NSView {
    weak var workspace: DesignWorkspace?
    var preview: DesignNode?
    var ask: (() -> Void)?
    override var isFlipped: Bool { true }
    override var preservesContentDuringLiveResize: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    private var animation: Task<Void, Never>?
    private var reveal: DesignReveal?
    private var presentedRevision: Int?

    func present(_ next: DesignReveal?) {
        guard next?.revision != presentedRevision || next == nil else { return }
        animation?.cancel()
        reveal = nil
        guard let next, next.end > ProcessInfo.processInfo.systemUptime, !next.steps.isEmpty else { return }
        presentedRevision = next.revision
        reveal = next
        animation = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.needsDisplay = true
                if ProcessInfo.processInfo.systemUptime >= next.end {
                    self.reveal = nil
                    return
                }
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    private struct Drag {
        let start: CGPoint
        let camera: DesignCamera
        let node: DesignNode?
        let revision: Int
    }
    private var drag: Drag?
    private var offset: CGSize = .zero
    private var camera: DesignCamera {
        workspace?.camera ?? .fit(workspace?.scene?.bounds ?? .null, in: bounds.size)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(visibleRect, cursor: .openHand)
        guard let scene = workspace?.scene else { return }
        let view = camera
        for board in scene.boards {
            let rect = CGRect(
                x: view.origin.x + board.x * view.scale, y: view.origin.y + board.y * view.scale,
                width: board.frame.width * view.scale, height: board.frame.height * view.scale)
            let clipped = visibleRect.intersection(rect)
            if !clipped.isEmpty { addCursorRect(clipped, cursor: .arrow) }
        }
    }

    private func drawGrid(_ area: CGRect, view: DesignCamera, context: CGContext) {
        let step = view.gridSpacing
        let x = view.origin.x + floor((area.minX - view.origin.x) / step) * step
        let y = view.origin.y + floor((area.minY - view.origin.y) / step) * step
        context.saveGState()
        NSColor(Color.dockSecondaryText).withAlphaComponent(0.33).setFill()
        for row in stride(from: y, through: area.maxY, by: step) {
            for column in stride(from: x, through: area.maxX, by: step) {
                context.fillEllipse(in: CGRect(x: column - 0.85, y: row - 0.85, width: 1.7, height: 1.7))
            }
        }
        context.restoreGState()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let workspace, var scene = workspace.scene, let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        if let preview {
            if let index = scene.nodes.firstIndex(where: { $0.id == preview.id }) {
                scene.nodes[index] = preview
            } else {
                scene.nodes.append(preview)
            }
        }
        let selected = preview?.id ?? workspace.selection
        let view = camera
        drawGrid(dirtyRect.insetBy(dx: -1, dy: -1), view: view, context: context)
        let layers = Dictionary(grouping: scene.nodes, by: \.board)
        let translation = drag?.revision == scene.revision ? offset : .zero
        let now = ProcessInfo.processInfo.systemUptime
        for board in scene.boards {
            let step = reveal?.steps[board.id]
            let progress = step?.progress(at: now) ?? 1
            if progress == 0 && step?.previous == nil { continue }
            let moving = drag?.node?.id == board.id
            let x = board.x + (moving ? translation.width : 0)
            let y = board.y + (moving ? translation.height : 0)
            let rect = CGRect(
                x: view.origin.x + x * view.scale, y: view.origin.y + y * view.scale,
                width: board.frame.width * view.scale, height: board.frame.height * view.scale)
            guard rect.insetBy(dx: -4, dy: -24).intersects(dirtyRect) else { continue }
            context.saveGState()
            if step?.previous == nil { context.setAlpha(progress) }
            let label = (board.text ?? "") as NSString
            label.draw(
                in: CGRect(x: rect.minX, y: rect.minY - 20, width: rect.width, height: 18),
                withAttributes: [
                    .font: NSFont.systemFont(ofSize: DockTypography.size(.body)),
                    .foregroundColor: NSColor(Color.dockSecondaryText),
                ])
            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: view.scale, y: view.scale)
            DesignArtwork.draw(
                board, layers: layers[board.id] ?? [], selection: selected,
                offset: translation, scale: view.scale, reveal: reveal, now: now)
            context.restoreGState()
            if selected == board.id {
                NSColor(Color.dockAccent).setStroke()
                rect.insetBy(dx: -2, dy: -2).frame(withWidth: 2)
            }
            context.restoreGState()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let workspace, let scene = workspace.scene else { return }
        present(nil)
        needsDisplay = true
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        let node = DesignArtwork.hit(camera.world(point), in: scene)
        workspace.selection = node?.id
        if event.clickCount == 2 {
            workspace.beginEdit()
            return
        }
        guard node == nil || workspace.editable else { return }
        if node == nil { NSCursor.closedHand.set() }
        drag = Drag(start: point, camera: camera, node: node, revision: scene.revision)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag, let workspace else { return }
        let point = convert(event.locationInWindow, from: nil)
        let dx = point.x - drag.start.x
        let dy = point.y - drag.start.y
        if drag.node == nil {
            guard dx != 0 || dy != 0 else { return }
            NSCursor.closedHand.set()
            workspace.camera = DesignCamera(
                origin: CGPoint(x: drag.camera.origin.x + dx, y: drag.camera.origin.y + dy),
                scale: drag.camera.scale)
        } else {
            offset = CGSize(width: dx / drag.camera.scale, height: dy / drag.camera.scale)
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            if let drag, drag.node == nil {
                NSCursor.openHand.set()
                window?.invalidateCursorRects(for: self)
            }
            drag = nil
            offset = .zero
            needsDisplay = true
        }
        guard let drag, let node = drag.node, offset != .zero else { return }
        workspace?.commit(
            .move(node.id, CGPoint(x: node.x + offset.width, y: node.y + offset.height)), at: drag.revision)
    }

    override func scrollWheel(with event: NSEvent) {
        guard event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else { return }
        var next = camera
        next.origin.x += event.scrollingDeltaX
        next.origin.y += event.scrollingDeltaY
        workspace?.camera = next
    }

    override func magnify(with event: NSEvent) {
        guard event.magnification != 0 else { return }
        workspace?.camera = camera.zoom(1 + event.magnification, around: convert(event.locationInWindow, from: nil))
    }

    override func keyDown(with event: NSEvent) {
        guard let workspace, workspace.editable, let node = workspace.selected, let revision = workspace.scene?.revision
        else {
            super.keyDown(with: event)
            return
        }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        var point = node.frame.origin
        switch event.keyCode {
        case 36:
            workspace.beginEdit()
            return
        case 123: point.x -= step
        case 124: point.x += step
        case 125: point.y += step
        case 126: point.y -= step
        default:
            super.keyDown(with: event)
            return
        }
        workspace.commit(.move(node.id, point), at: revision)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if window?.firstResponder === self, event.charactersIgnoringModifiers?.lowercased() == "z",
            flags == .command || flags == [.command, .shift]
        {
            workspace?.history(flags.contains(.shift) ? .redo : .undo)
            return true
        }
        guard window?.firstResponder === self,
            event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                .subtracting([.numericPad, .function]) == .command, let workspace
        else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers {
        case "0": workspace.camera = nil
        case "=", "-", "+":
            let factor = event.charactersIgnoringModifiers == "-" ? 0.8 : 1.25
            workspace.camera = camera.zoom(factor, around: CGPoint(x: bounds.midX, y: bounds.midY))
        case "\r" where workspace.editable && workspace.selected != nil: ask?()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    private func destination(_ sender: NSDraggingInfo) -> (DesignNode, CGPoint)? {
        guard workspace?.editable == true, let scene = workspace?.scene,
            sender.draggingPasteboard.availableType(from: [.string]) != nil
        else { return nil }
        let point = camera.world(convert(sender.draggingLocation, from: nil))
        guard let board = scene.boards.last(where: { $0.frame.contains(point) }) else { return nil }
        return (board, CGPoint(x: point.x - board.x, y: point.y - board.y))
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        destination(sender) == nil ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let (board, point) = destination(sender), let revision = workspace?.scene?.revision,
            let text = sender.draggingPasteboard.string(forType: .string), text.unicodeScalars.count <= 4096,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return false }
        workspace?.commit(.insertText(board.id, point, text), at: revision)
        return true
    }
}
