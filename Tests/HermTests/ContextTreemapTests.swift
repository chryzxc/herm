import XCTest
@testable import Herm

final class ContextTreemapTests: XCTestCase {
    func testProportionalAreaAndInvalidCounts() {
        let items = [3, 1, -1].map { ContextContribution(id: String($0), label: "Item", tokens: $0, source: "File") }
        let tiles = ContextContribution.tiles(items, in: CGRect(x: 0, y: 0, width: 100, height: 40))
        XCTAssertEqual(tiles.map { $0.width * $0.height }, [3000, 1000, 0])
        XCTAssertFalse(tiles[0].intersects(tiles[1].insetBy(dx: 1, dy: 1)))
    }
}
