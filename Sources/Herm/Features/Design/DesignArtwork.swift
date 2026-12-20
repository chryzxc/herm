import AppKit
import SwiftUI

struct DesignCamera: Equatable {
    var origin: CGPoint
    var scale: CGFloat

    static func fit(_ bounds: CGRect, in size: CGSize) -> Self {
        guard !bounds.isEmpty else { return Self(origin: .zero, scale: 1) }
        // Allow for the floating palettes and board titles without clipping the grid.
        // The lower edge can also host a second row of selection tools.
        // Keep the fit stable when the selection changes.
        let inset = min(100, max(0, (size.height - 48) / 2))
        let height = size.height - 2 * inset
        let scale = max(0.001, min(2, (size.width - 48) / bounds.width, height / bounds.height))
        let origin = CGPoint(x: size.width / 2 - bounds.midX * scale, y: size.height / 2 - bounds.midY * scale)
        return Self(origin: origin, scale: scale)
    }

    /// Keep dots aligned to the world origin and legible at every zoom level.
    var gridSpacing: CGFloat {
        let step = 24 * scale
        return step * pow(2, ceil(log2(16 / step)))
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
    /// Only a live canvas retains measured text. Exports draw once and
    /// property previews can change the text without changing the revision.
    @MainActor
    final class TextCache {
        private struct Key: Hashable {
            let id: String
            let previous: Bool
        }
        private var revision: Int?
        private var previewID: String?
        private var labels: [Key: (node: DesignNode, value: NSAttributedString, size: CGSize)] = [:]

        func prepare(revision: Int, previewID: String? = nil) {
            if let old = self.previewID, old != previewID { labels[Key(id: old, previous: false)] = nil }
            self.previewID = previewID
            guard revision != self.revision else { return }
            self.revision = revision
            labels.removeAll(keepingCapacity: true)
        }

        func label(_ node: DesignNode, previous: Bool = false) -> (NSAttributedString, CGSize) {
            let key = Key(id: node.id, previous: previous)
            if let saved = labels[key], saved.node == node { return (saved.value, saved.size) }
            let value = attributed(node)
            let size = value.size()
            labels[key] = (node, value, size)
            return (value, size)
        }
    }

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
        return scene.layers(on: board.id).last {
            return $0.kind == .ellipse ? NSBezierPath(ovalIn: $0.frame).contains(local) : frame($0).contains(local)
        } ?? board
    }

    static func draw(
        _ board: DesignNode, layers: [DesignNode], selection: String? = nil,
        offset: CGSize = .zero, scale: CGFloat = 1, reveal: DesignReveal? = nil, now: TimeInterval = 0,
        textCache: TextCache? = nil
    ) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let area = CGRect(origin: .zero, size: board.frame.size)
        area.clip()
        board.fill.color.setFill()
        area.fill()
        var outline: CGRect?
        for node in layers {
            let step = reveal?.steps[node.id]
            let progress = step?.progress(at: now) ?? 1
            if progress == 0 && step?.previous == nil { continue }
            let label = node.kind == .text ? textCache?.label(node) : nil
            var rect = label.map { CGRect(origin: node.frame.origin, size: $0.1) } ?? frame(node)
            if selection == node.id {
                rect = rect.offsetBy(dx: offset.width, dy: offset.height)
                outline = rect
            }
            var priorLabel: (NSAttributedString, CGSize)?
            if progress < 1, let previous = step?.previous {
                if previous.kind == .text { priorLabel = textCache?.label(previous, previous: true) }
                let old = priorLabel.map { CGRect(origin: previous.frame.origin, size: $0.1) } ?? frame(previous)
                rect.origin.x = old.minX + (rect.minX - old.minX) * progress
                rect.origin.y = old.minY + (rect.minY - old.minY) * progress
                if node.kind != .text {
                    rect.size.width = old.width + (rect.width - old.width) * progress
                    rect.size.height = old.height + (rect.height - old.height) * progress
                }
            }
            guard area.intersects(rect) else { continue }
            if progress < 1 {
                NSGraphicsContext.saveGraphicsState()
                if let previous = step?.previous {
                    if previous.kind == .text {
                        NSGraphicsContext.current?.cgContext.setAlpha(1 - progress)
                    }
                    drawLayer(previous, in: rect, label: priorLabel?.0)
                }
                NSGraphicsContext.current?.cgContext.setAlpha(progress)
                if node.kind == .text && step?.previous == nil {
                    CGRect(x: rect.minX, y: rect.minY, width: rect.width * progress, height: rect.height).clip()
                }
            }
            if progress > 0 { drawLayer(node, in: rect, label: label?.0) }
            if progress < 1 { NSGraphicsContext.restoreGraphicsState() }
        }
        if let outline {
            NSColor(Color.dockAccent).setStroke()
            outline.insetBy(dx: -2 / scale, dy: -2 / scale).frame(withWidth: 2 / scale)
        }
    }

    private static func drawLayer(_ node: DesignNode, in rect: CGRect, label: NSAttributedString? = nil) {
        switch node.kind {
        case .text: (label ?? attributed(node)).draw(at: rect.origin)
        case .ellipse:
            node.fill.color.setFill()
            NSBezierPath(ovalIn: rect).fill()
        case .rect:
            node.fill.color.setFill()
            let radius = node.radius ?? 0
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        case .board: break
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
        draw(board, layers: scene.layers(on: board.id))
        let image = NSImage(size: output)
        image.addRepresentation(bitmap)
        return image
    }
}
