import CoreGraphics
import Testing

@testable import Herm

struct DockDragAutoscrollTests {
    private let bounds = CGRect(x: 0, y: 400, width: 200, height: 300)
    private var viewport: CGRect { CGRect(origin: .zero, size: bounds.size) }

    @Test func topEdgeScrollsTowardStartInFlippedAndUnflippedClips() {
        let flipped = DockEdgeAutoscroll.topLeft(CGPoint(x: 50, y: 405), in: bounds, isFlipped: true)
        let unflipped = DockEdgeAutoscroll.topLeft(CGPoint(x: 50, y: 695), in: bounds, isFlipped: false)
        #expect(DockEdgeAutoscroll.direction(pointer: flipped, viewport: viewport) == .towardStart)
        #expect(DockEdgeAutoscroll.direction(pointer: unflipped, viewport: viewport) == .towardStart)
    }

    @Test func bottomEdgeScrollsTowardEndAndMiddleStays() {
        let bottom = DockEdgeAutoscroll.topLeft(CGPoint(x: 50, y: 405), in: bounds, isFlipped: false)
        let middle = DockEdgeAutoscroll.topLeft(CGPoint(x: 50, y: 550), in: bounds, isFlipped: true)
        #expect(DockEdgeAutoscroll.direction(pointer: bottom, viewport: viewport) == .towardEnd)
        #expect(DockEdgeAutoscroll.direction(pointer: middle, viewport: viewport) == nil)
    }
}
