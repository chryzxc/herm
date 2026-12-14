import AppKit
import SwiftUI

struct DesignCamera: Equatable {
    var origin: CGPoint
    var scale: CGFloat

    static func fit(_ bounds: CGRect, in size: CGSize) -> Self {
        guard !bounds.isEmpty else { return Self(origin: .zero, scale: 1) }
        let scale = max(0.001, min(2, (size.width - 48) / bounds.width, (size.height - 76) / bounds.height))
        let origin = CGPoint(x: size.width / 2 - bounds.midX * scale, y: size.height / 2 + 10 - bounds.midY * scale)
        return Self(origin: origin, scale: scale)
    }

    func world(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - origin.x) / scale, y: (point.y - origin.y) / scale)
    }

    func zoom(_ factor: CGFloat, around point: CGPoint) -> Self {
        let target = world(point)
        let next = min(8, max(0.001, scale * factor))
        return Self(origin: CGPoint(x: point.x - target.x * next, y: point.y - target.y * next), scale: next)
    }
}

/// A single flipped drawing space for hit testing, the inspector, clipboard and draft attachments.
@MainActor
enum DesignArtwork {
    static func attributed(_ node: DesignNode) -> NSAttributedString {
        let size = node.size ?? 32
        let weight: NSFont.Weight = node.bold == true ? .bold : .regular
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        let design: NSFontDescriptor.SystemDesign =
            node.font == "serif" ? .serif : node.font == "monospace" ? .monospaced : .default
        let descriptor = base.fontDescriptor.withDesign(design) ?? base.fontDescriptor
        return NSAttributedString(
            string: node.text ?? "",
            attributes: [
                .font: NSFont(descriptor: descriptor, size: size) ?? base, .foregroundColor: node.fill.color,
            ])
    }

    static func frame(_ layer: DesignNode) -> CGRect {
        guard layer.kind == .text else { return layer.frame }
        return CGRect(origin: layer.frame.origin, size: attributed(layer).size())
    }

    static func hit(_ point: CGPoint, in scene: DesignScene) -> DesignNode? {
        guard let board = scene.boards.last(where: { $0.frame.contains(point) }) else { return nil }
        let local = CGPoint(x: point.x - board.x, y: point.y - board.y)
        return scene.nodes.last {
            guard $0.board == board.id else { return false }
            return $0.kind == .ellipse ? NSBezierPath(ovalIn: $0.frame).contains(local) : frame($0).contains(local)
        } ?? board
    }

    static func draw(
        _ board: DesignNode, layers: [DesignNode], selection: String? = nil,
        offset: CGSize = .zero, scale: CGFloat = 1
    ) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let area = CGRect(origin: .zero, size: board.frame.size)
        area.clip()
        board.fill.color.setFill()
        area.fill()
        var outline: CGRect?
        for node in layers {
            var rect = frame(node)
            if selection == node.id {
                rect = rect.offsetBy(dx: offset.width, dy: offset.height)
                outline = rect
            }
            guard area.intersects(rect) else { continue }
            node.fill.color.setFill()
            switch node.kind {
            case .text: attributed(node).draw(at: rect.origin)
            case .ellipse: NSBezierPath(ovalIn: rect).fill()
            case .rect:
                let radius = node.radius ?? 0
                NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            case .board: break
            }
        }
        if let outline {
            NSColor(Color.dockAccent).setStroke()
            outline.insetBy(dx: -2 / scale, dy: -2 / scale).frame(withWidth: 2 / scale)
        }
    }

    static func image(_ board: DesignNode, in scene: DesignScene) -> NSImage? {
        let size = board.frame.size
        let ratio = min(1, 2048 / max(size.width, size.height))
        let output = CGSize(width: max(1, size.width * ratio), height: max(1, size.height * ratio))
        guard
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(ceil(output.width)),
                pixelsHigh: Int(ceil(output.height)), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let graphics = NSGraphicsContext(bitmapImageRep: bitmap)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let context = graphics.cgContext
        context.translateBy(x: 0, y: output.height)
        context.scaleBy(x: ratio, y: -ratio)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        draw(board, layers: scene.nodes.filter { $0.board == board.id })
        let image = NSImage(size: output)
        image.addRepresentation(bitmap)
        return image
    }
}
