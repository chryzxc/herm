import Foundation
import Testing

@testable import Herm

struct ProductivityTests {
    @Test func linkedPromptsStoreOnlyTheLibraryReference() throws {
        var action = WorkspaceAction()
        action.value = "prior command"
        let id = UUID()
        action.linkPrompt(id)
        let data = try JSONEncoder().encode(action)
        #expect(!String(decoding: data, as: UTF8.self).contains("prior command"))
        #expect(try JSONDecoder().decode(WorkspaceAction.self, from: data).promptID == id)
        #expect(action.hasPayload(availablePrompts: [id]))
        #expect(!action.hasPayload(availablePrompts: []))
    }

    @Test func hiddenToolsStaySearchableAndFavoritesSortFirst() {
        let prefs = ToolOrder(order: ["b", "a"], favorites: ["c"], hidden: ["b"])
        #expect(prefs.sorted(["a", "b", "c"], reveal: false) == ["c", "a"])
        #expect(prefs.sorted(["a", "b", "c"], reveal: true) == ["c", "b", "a"])
    }
    @Test func actionsStayScopedAndShortcutsDoNotCollide() {
        var item = WorkspaceAction()
        item.project = "/a"
        item.title = "Run"
        item.value = "pwd"
        item.key = "1"
        #expect(item.visible(in: "/a"))
        #expect(!item.visible(in: "/b"))
        var other = item
        other.id = UUID()
        other.project = nil
        #expect(other.conflicts(with: [item]))
        #expect(!item.conflicts(with: [item]))
        other.project = "/b"
        #expect(!item.conflicts(with: [other]))
    }
    @Test func webActionsOnlyAcceptWebURLs() {
        var action = WorkspaceAction()
        action.value = "file:///tmp/example"
        #expect(action.url == nil)
        for invalid in ["https:///path", "https://user:pass@example.org", "http://example.org@other.org"] {
            action.value = invalid
            #expect(action.url == nil)
        }
        action.value = "https://example.org/path"
        #expect(action.url?.host == "example.org")
    }
    @Test func reviewNavigationWrapsAndSkipsCompletedFiles() {
        #expect(reviewStep([1, 3], current: 3, forward: true) == 1)
        #expect(reviewStep([1, 3], current: 1, forward: false) == 3)
        #expect(reviewStep([Int](), current: nil, forward: true) == nil)
    }
}
