import Foundation
import XCTest
#if !INTENT_ISOLATED_TEST
    @testable import Herm
#endif

final class HermIntentTaskInputTests: XCTestCase {
    func testTrimsTaskFieldsAndTreatsEmptyBoardAsDefault() throws {
        let input = try HermIntentTaskInput(title: "  Example task \n", body: "  Details  ", board: "  ")
        XCTAssertEqual(input.title, "Example task")
        XCTAssertEqual(input.body, "Details")
        XCTAssertNil(input.board)
    }

    func testRejectsEmptyTitle() {
        XCTAssertThrowsError(try HermIntentTaskInput(title: " \n", body: "", board: nil))
    }

    func testPreservesNamedBoard() throws {
        let input = try HermIntentTaskInput(title: "Task", body: "", board: " work ")
        XCTAssertEqual(input.board, "work")
    }
}
