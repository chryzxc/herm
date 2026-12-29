import XCTest

@testable import Herm

final class ContextTreemapTests: XCTestCase {
    func testNestedSizesPreserveLegendIndicesAndOnlySubtractPresentSources() {
        let items = [0, 42, 1200, 7000, -1, 3].enumerated().map {
            ContextContribution(id: String($0.offset), label: "Item", tokens: $0.element, source: "File")
        }
        let map = ContextBreakdown(items)
        XCTAssertEqual(map.groups.map(\.tokens), [8200, 42, 3])
        XCTAssertEqual(map.groups.flatMap(\.members).map(\.index), [3, 2, 1, 5])
        XCTAssertEqual(map.remaining(excluding: [3, 5, 99]), 1242)
        XCTAssertTrue(ContextBreakdown([]).groups.isEmpty)
    }

    func testCapacityUsesTheWindowNotRoundedText() {
        XCTAssertNil(ContextCapacity(used: 100, window: 0))
        XCTAssertEqual(ContextCapacity(used: 1200, window: 1000)?.remaining, 0)
        XCTAssertEqual(ContextCapacity(used: 800, window: 1000)?.remaining, 200)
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
