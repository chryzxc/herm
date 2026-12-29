import XCTest

@testable import Herm

final class AssistantDraftTests: XCTestCase {
    func testImageChoicesAndCancelPreserveExactDraft() {
        XCTAssertEqual(ImageDraftAction.allCases.map(\.rawValue), ["Explain", "Extract text", "Report a problem"])
        for action in ImageDraftAction.allCases {
            var session = ComposerDictation()
            session.begin(owner: "a", text: action.prompt)
            let updated = session.update("notes", text: action.prompt, owner: "a") ?? ""
            XCTAssertNil(session.cancel(text: updated, owner: "b"))
            XCTAssertEqual(session.cancel(text: updated, owner: "a"), action.prompt)
        }
    }
}
