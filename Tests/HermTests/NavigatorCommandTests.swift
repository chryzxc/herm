import Foundation
import Testing

@testable import Herm

struct NavigatorCommandTests {
    @Test func miniatureBoundsTheVisibleRolePattern() {
        let turns = [false, false] + Array(repeating: true, count: 8)
        #expect(InspectorMiniature.timeline(turns).description == "8 recent messages, 8 from you")
        #expect(InspectorMiniature.timeline([false, true]).description == "2 recent messages, 1 from you")
        #expect(InspectorMiniature.timeline([]).description == "No messages loaded")
    }

    @Test func shortcutsUseRegisteredEquivalentsOnly() {
        #expect(HermCommandRegistry.equivalent(for: .newChat)?.keycap == "⌘N")
        #expect(HermCommandRegistry.equivalent(for: .stop)?.keycap == "⌘.")
        #expect(HermCommandRegistry.equivalent(for: .workspace(UUID())) == nil)
    }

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
        let link = ArtifactRecord(value: url.absoluteString, sessionID: "one", sessionTitle: "Guide", timestamp: .now)
        #expect(SessionPreviewContent.output(link).navigatorTitle == "Link preview")
        let image = ArtifactRecord(
            value: "data:image/png;base64,", sessionID: "one", sessionTitle: "Guide", timestamp: .now)
        #expect(SessionPreviewContent.output(image).navigatorTitle == "Image preview")
        #expect(SessionPreviewContent.file(URL(fileURLWithPath: "/example/Guide.md")).navigatorTitle == "Guide.md")
        #expect(InspectorMiniature.concealed.description == "Preview hidden")
    }
}
