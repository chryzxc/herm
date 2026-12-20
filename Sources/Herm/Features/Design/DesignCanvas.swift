import AppKit
import SwiftUI

struct DesignCanvas: NSViewRepresentable {
    @ObservedObject var workspace: DesignWorkspace
    @Environment(\.dockHostVisible) private var hostVisible
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var preview: DesignNode?
    let pinPlaced: () -> Void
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
        view.updatePreview(preview)
        view.ask = ask
        view.pinPlaced = pinPlaced
        if hostVisible {
            view.present(!reduceMotion && preview == nil && workspace.editor == nil ? workspace.reveal : nil)
        } else {
            view.suspendPresentation()
        }
        view.window?.invalidateCursorRects(for: view)
        view.needsDisplay = true
    }

    static func dismantleNSView(_ view: DesignCanvasView, coordinator: ()) {
        view.present(nil)
    }
}

@MainActor
final class DesignCanvasView: NSView {
    weak var workspace: DesignWorkspace?
    private var preview: (source: DesignScene, node: DesignNode, scene: DesignScene)?

    /// Panning and zooming a draft reuse the same layer index as the previous frame.
    func updatePreview(_ node: DesignNode?) {
        guard let node, let source = workspace?.scene else {
            preview = nil
            return
        }
        guard preview?.node != node || preview?.source != source else { return }
        preview = (source, node, source.previewing(node))
    }
    var ask: (() -> Void)?
    var pinPlaced: (() -> Void)?
    override var isFlipped: Bool { true }
    override var preservesContentDuringLiveResize: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    private var animation: Task<Void, Never>?
    private(set) var reveal: DesignReveal?
    private var agentCursor: DesignAgentCursor?
    private var presentedRevision: Int?
    private let textCache = DesignArtwork.TextCache()

    /// A hidden canvas can rejoin an unfinished reveal on its original timeline.
    /// A user who interrupted it by panning or editing has already dismissed it.
    func suspendPresentation() {
        guard reveal != nil else { return }
        presentedRevision = nil
        present(nil)
    }

    func present(_ next: DesignReveal?) {
        guard next?.revision != presentedRevision || next == nil else { return }
        animation?.cancel()
        animation = nil
        reveal = nil
        agentCursor = nil
        guard let scene = workspace?.scene, let next, next.end > ProcessInfo.processInfo.systemUptime,
            !next.steps.isEmpty
        else { return }
        presentedRevision = next.revision
        reveal = next
        let cursor = DesignAgentCursor(scene: scene, reveal: next)
        agentCursor = cursor
        animation = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.needsDisplay = true
                if ProcessInfo.processInfo.systemUptime >= cursor.end {
                    self.agentCursor = nil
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
        workspace?.displayCamera(in: bounds.size) ?? .fit(.null, in: bounds.size)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if workspace?.placingPin == true {
            addCursorRect(visibleRect, cursor: .crosshair)
            return
        }
        addCursorRect(visibleRect, cursor: .openHand)
        guard workspace?.handTool != true, let scene = workspace?.scene else { return }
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
        guard let workspace, let scene = preview?.scene ?? workspace.scene,
            let context = NSGraphicsContext.current?.cgContext
        else {
            return
        }
        textCache.prepare(revision: scene.revision, previewID: preview?.node.id)
        let selected = preview?.node.id ?? workspace.selection
        let view = camera
        drawGrid(dirtyRect.insetBy(dx: -1, dy: -1), view: view, context: context)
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
                board, layers: scene.layers(on: board.id), selection: selected,
                offset: translation, scale: view.scale, reveal: reveal, now: now, textCache: textCache)
            context.restoreGState()
            if selected == board.id {
                NSColor(Color.dockAccent).setStroke()
                rect.insetBy(dx: -2, dy: -2).frame(withWidth: 2)
            }
            context.restoreGState()
        }
        if let pin = workspace.pin, pin.revision == scene.revision, let board = scene.node(pin.boardID) {
            let x = view.origin.x + (board.x + pin.location.x) * view.scale
            let y = view.origin.y + (board.y + pin.location.y) * view.scale
            let dot = NSBezierPath(ovalIn: CGRect(x: x - 6, y: y - 6, width: 12, height: 12))
            NSColor(Color.dockAccent).setFill()
            dot.fill()
            NSColor(Color.dockOnAccentText).setStroke()
            dot.lineWidth = 2
            dot.stroke()
        }
        agentCursor?.draw(at: now, camera: view, bounds: bounds, context: context)
    }

    override func mouseDown(with event: NSEvent) {
        guard let workspace, let scene = workspace.scene else { return }
        present(nil)
        needsDisplay = true
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        if workspace.placingPin || event.modifierFlags.contains(.option) {
            workspace.placePin(at: camera.world(point)) { self.pinPlaced?() }
            return
        }
        if workspace.handTool {
            NSCursor.closedHand.set()
            drag = Drag(start: point, camera: camera, node: nil, revision: scene.revision)
            return
        }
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
        present(nil)
        needsDisplay = true
        var next = camera
        next.origin.x += event.scrollingDeltaX
        next.origin.y += event.scrollingDeltaY
        workspace?.camera = next
    }

    override func magnify(with event: NSEvent) {
        guard event.magnification != 0 else { return }
        present(nil)
        needsDisplay = true
        workspace?.camera = camera.zoom(1 + event.magnification, around: convert(event.locationInWindow, from: nil))
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, workspace?.handTool == true || workspace?.placingPin == true {
            workspace?.handTool = false
            workspace?.placingPin = false
            return
        }
        guard let workspace, workspace.editable, let node = workspace.selected, let revision = workspace.scene?.revision
        else {
            super.keyDown(with: event)
            return
        }
        present(nil)
        needsDisplay = true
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
        present(nil)
        needsDisplay = true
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
        present(nil)
        needsDisplay = true
        guard let (board, point) = destination(sender), let revision = workspace?.scene?.revision,
            let text = sender.draggingPasteboard.string(forType: .string), text.unicodeScalars.count <= 4096,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return false }
        workspace?.commit(.insertText(board.id, point, text), at: revision)
        return true
    }
}
