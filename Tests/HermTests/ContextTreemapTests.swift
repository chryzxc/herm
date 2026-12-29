import XCTest

@testable import Herm

final class ContextTreemapTests: XCTestCase {
    func testCapacityUsesTheWindowNotRoundedText() {
        XCTAssertNil(ContextCapacity(used: 100, window: 0))
        XCTAssertEqual(ContextCapacity(used: 799, window: 1000)?.nearLimit, false)
        XCTAssertEqual(ContextCapacity(used: 800, window: 1000)?.nearLimit, true)
        XCTAssertEqual(ContextCapacity(used: 1200, window: 1000)?.percent, 100)
    }

    func testProportionalAreaAndInvalidCounts() {
        let items = [3, 1, -1].map { ContextContribution(id: String($0), label: "Item", tokens: $0, source: "File") }
        let tiles = ContextContribution.tiles(items, in: CGRect(x: 0, y: 0, width: 100, height: 40))
        XCTAssertEqual(tiles.map { $0.width * $0.height }, [3000, 1000, 0])
        XCTAssertFalse(tiles[0].intersects(tiles[1].insetBy(dx: 1, dy: 1)))
    }
}
