import AppKit
import SwiftUI

/// Follows the reveal timeline in document coordinates. The system pointer stays with the user.
struct DesignAgentCursor {
    private struct Target {
        let time: TimeInterval
        let point: CGPoint
    }

    private let targets: [Target]
    let end: TimeInterval

    @MainActor
    init(scene: DesignScene, reveal: DesignReveal) {
        let boards = Dictionary(uniqueKeysWithValues: scene.boards.map { ($0.id, $0) })
        let ordered = scene.nodes.compactMap { node -> Target? in
            guard let step = reveal.steps[node.id], let board = boards[node.board ?? node.id] else { return nil }
            let rect = DesignArtwork.frame(node)
            let point: CGPoint
            if node.kind == .board {
                point = CGPoint(x: rect.minX + rect.width * 0.12, y: rect.minY + rect.height * 0.12)
            } else {
                let visible = rect.offsetBy(dx: board.x, dy: board.y).intersection(board.frame)
                guard !visible.isEmpty else { return nil }
                point = CGPoint(x: visible.midX, y: visible.midY)
            }
            return Target(time: step.start, point: point)
        }.sorted { $0.time < $1.time }
        // Skip intermediate stops in dense batches to avoid rapid zigzags.
        var stops: [Target] = []
        for target in ordered {
            if let last = stops.last, target.time - last.time < 0.14 { continue }
            stops.append(target)
        }
        if let last = ordered.last, stops.last?.time != last.time {
            if stops.count > 1 { stops.removeLast() }
            stops.append(last)
        }
        targets = stops
        end = reveal.end + 0.32
    }

    func sample(at time: TimeInterval) -> (point: CGPoint, opacity: CGFloat)? {
        guard let first = targets.first, time >= first.time, time < end else { return nil }
        var point = first.point
        for target in targets.dropFirst() {
            guard time >= target.time else { break }
            let t = min(1, (time - target.time) / 0.14)
            let blend = t * t * (3 - 2 * t)
            point.x += (target.point.x - point.x) * blend
            point.y += (target.point.y - point.y) * blend
        }
        return (point, min(1, (time - first.time) / 0.1, (end - time) / 0.25))
    }

    @MainActor
    func draw(at time: TimeInterval, camera: DesignCamera, bounds: CGRect, context: CGContext) {
        guard let sample = sample(at: time) else { return }
        let tip = CGPoint(
            x: camera.origin.x + sample.point.x * camera.scale,
            y: camera.origin.y + sample.point.y * camera.scale)
        guard bounds.contains(tip) else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setAlpha(sample.opacity)
        context.translateBy(x: tip.x, y: tip.y)
        let dx: CGFloat = tip.x + 68 > bounds.maxX ? -1 : 1
        let dy: CGFloat = tip.y + 40 > bounds.maxY ? -1 : 1
        let pointer = NSBezierPath()
        pointer.move(to: .zero)
        pointer.line(to: CGPoint(x: 6 * dx, y: 18 * dy))
        pointer.line(to: CGPoint(x: 9 * dx, y: 10 * dy))
        pointer.line(to: CGPoint(x: 17 * dx, y: 7 * dy))
        pointer.close()
        pointer.lineJoinStyle = .round
        pointer.lineWidth = 2.5
        NSColor(Color.dockOnAccentText).setStroke()
        pointer.stroke()
        NSColor(Color.dockAccent).setFill()
        pointer.fill()
        let label = NSAttributedString(
            string: "Herm",
            attributes: [
                .font: NSFont.systemFont(ofSize: DockTypography.size(.metadata), weight: .medium),
                .foregroundColor: NSColor(Color.dockOnAccentText),
            ])
        let size = label.size()
        let rect = CGRect(
            x: dx > 0 ? 12 : -26 - size.width, y: dy > 0 ? 14 : -20 - size.height,
            width: size.width + 14, height: size.height + 6)
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
        label.draw(at: CGPoint(x: rect.minX + 7, y: rect.minY + 3))
    }
}
