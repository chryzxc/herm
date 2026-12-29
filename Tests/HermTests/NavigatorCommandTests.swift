import Foundation
import Testing

@testable import Herm

struct NavigatorCommandTests {
    @Test func openWorkRanksExactTitlesAndScopesWithoutRunning() {
        let rows = ["Guide notes", "Guide", "Other"].map { title in
            NavigatorCommand(id: title, title: title, detail: "Column 2 · Studio", icon: .chatCircle) {
                Issue.record("Filtering must not navigate")
            }
        }
        #expect(NavigatorCommand.matches("guide", in: rows).map(\.id) == ["Guide", "Guide notes"])
        #expect(NavigatorCommand.matches("Studio notes", in: rows).map(\.id) == ["Guide notes"])
        #expect(NavigatorCommand.matches("Missing", in: rows).isEmpty)
    }

    @Test func openWorkExcludesPageURLs() throws {
        let url = try #require(URL(string: "https://example.org/guide?view=full"))
        #expect(SessionPreviewContent.file(url).navigatorTitle == nil)
        #expect(SessionPreviewContent.file(URL(fileURLWithPath: "/example/Guide.md")).navigatorTitle == "Guide.md")
        #expect(InspectorMiniature.concealed.description == "Preview hidden")
    }
}
