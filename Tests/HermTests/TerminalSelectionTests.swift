import Foundation
import Testing

@testable import Herm

struct TerminalSelectionTests {
    @Test func aSingleWebLinkMayIncludeAQueryAndFragment() {
        let link = "http://localhost:5173/path?q=a%20b#example"
        #expect(TerminalSelection.webURL("  \(link)\r\n")?.absoluteString == link)
        #expect(TerminalSelection.webURL("https://example.org/")?.host == "example.org")
    }

    @Test func unrelatedOutputDoesNotBecomeAnOpenAction() {
        for value in [
            "", "file:///example", "https:///missing-host", "https://user@example.org",
            "text https://example.org", "https://example.org/a https://example.org/b",
            "https://example.org/\necho", "https://example.org/\u{1b}[0m",
        ] {
            #expect(TerminalSelection.webURL(value) == nil)
        }
    }

    @Test func commandMenuRespectsWorkspaceScopeAndActionKind() {
        let global = WorkspaceAction(title: "Check", value: "swift test", kind: .terminal)
        let local = WorkspaceAction(project: "/work", title: "Status", value: "git status", kind: .terminal)
        let actions = [
            global, local, WorkspaceAction(title: "Link", value: "https://example.org", kind: .url),
            WorkspaceAction(title: "Draft", value: "Question"),
            WorkspaceAction(title: "Blank", value: " \n", kind: .terminal),
            WorkspaceAction(title: "", value: "pwd", kind: .terminal),
        ]
        func choices(_ path: String?) -> [WorkspaceAction] {
            actions.filter { $0.visible(in: path) && $0.canCopyCommand }
        }
        #expect(choices("/work") == [global, local])
        #expect(choices("/other") == [global])
        #expect(choices(nil) == [global])
    }

    @Test func onlySelectedOutputIsAttachedAndLineNumbersAreOrdered() throws {
        let selection = try #require(TerminalSelection("  diagnostic\n```", start: 4, end: 2, directory: "/work/demo"))
        #expect(selection.title == "Terminal lines 2–4")
        #expect(selection.body == "Terminal lines 2–4 (demo)\n````\n  diagnostic\n```\n````")
        #expect(TerminalSelection(" \t\n", start: 1, end: 1, directory: nil) == nil)
    }

    @Test func byteLimitNeverSplitsAUnicodeScalar() throws {
        let prefix = String(repeating: "x", count: 32 * 1024 - 1)
        let exact = try #require(TerminalSelection(prefix + "y", start: 7, end: 7, directory: nil))
        #expect(exact.title == "Terminal line 7")
        #expect(!exact.body.contains("truncated"))
        let clipped = try #require(TerminalSelection(prefix + "🐚tail", start: 7, end: 7, directory: nil))
        #expect(clipped.body.contains("\n\(prefix)\n```"))
        #expect(!clipped.body.contains("\u{fffd}"))
        #expect(!clipped.body.contains("tail"))
        #expect(clipped.body.hasSuffix("Excerpt truncated at 32 KiB."))
    }
}
