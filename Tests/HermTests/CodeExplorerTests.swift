import AppKit
import Foundation
import SwiftUI
import Testing

@testable import Herm

@MainActor
struct CodeExplorerTests {
    @Test func highlightPagesPreserveOverlappingTokenOrderAcrossUtf16Boundaries() {
        let edge = CodeHighlightPage.length
        let pages = CodeHighlightPage.pages(
            length: edge + 8,
            tokens: [
                (NSRange(location: edge - 3, length: 8), .string),
                (NSRange(location: edge - 1, length: 3), .comment),
            ])
        #expect(pages.map(\.range) == [NSRange(location: 0, length: edge), NSRange(location: edge, length: 8)])
        #expect(pages.allSatisfy { $0.tokens.map(\.1) == [.string, .comment] })
        #expect(
            pages[0].tokens.map(\.0) == [
                NSRange(location: edge - 3, length: 3), NSRange(location: edge - 1, length: 1),
            ])
        #expect(pages[1].tokens.map(\.0) == [NSRange(location: edge, length: 5), NSRange(location: edge, length: 2)])
    }

    @Test func explorerReusesVisibleTreeUntilInputsChange() {
        let cache = ExplorerVisibleTree()
        let entries = [
            ProjectFileEntry(path: "Sources", depth: 0, isDirectory: true),
            ProjectFileEntry(path: "Sources/a.swift", depth: 1, isDirectory: false),
            ProjectFileEntry(path: "readme.md", depth: 0, isDirectory: false),
        ]
        let index = ExplorerTreeIndex(entries)
        let initial = cache.resolve(index: index, expanded: [], query: "")
        #expect(initial.entries.map(\.path) == ["Sources", "readme.md"])
        #expect(initial.fileCount == 1)
        #expect(initial.firstFile?.path == "readme.md")
        _ = cache.resolve(index: index, expanded: [], query: " ")
        #expect(cache.buildCount == 1)
        let expanded = cache.resolve(index: index, expanded: ["Sources"], query: "")
        #expect(expanded.entries.map(\.path) == entries.map(\.path))
        #expect(expanded.fileCount == 2)
        let filtered = cache.resolve(index: index, expanded: [], query: " A.SWIFT ")
        #expect(filtered.entries.map(\.path) == ["Sources", "Sources/a.swift"])
        #expect(filtered.firstFile?.path == "Sources/a.swift")
        let extra = ProjectFileEntry(path: "b", depth: 0, isDirectory: false)
        _ = cache.resolve(index: ExplorerTreeIndex(entries + [extra]), expanded: [], query: "a.swift")
        #expect(cache.buildCount == 4)
    }

    @Test func openingLargeExplorerBranchesPreservesOrderAndSearchCancellation() async {
        let root = ProjectFileEntry(path: "Source", depth: 0, isDirectory: true)
        let paths = (0..<180).map { "Source/folder\($0)" }
        let entries =
            [root]
            + paths.flatMap { path in
                [ProjectFileEntry(path: path, depth: 1, isDirectory: true)]
                    + (0..<100).map {
                        ProjectFileEntry(path: "\(path)/feature\($0).swift", depth: 2, isDirectory: false)
                    }
            }
        let index = ExplorerTreeIndex(entries)
        let tree = ExplorerVisibleTree()
        let expanded = Set(["Source", paths[18], paths[40]])
        let visible = tree.resolve(index: index, expanded: expanded, query: "")
        let openFolders = [paths[18] + "/", paths[40] + "/"]
        let expected = entries.filter { entry in
            entry.isDirectory || openFolders.contains { entry.path.hasPrefix($0) }
        }
        #expect(visible.entries == expected)
        #expect(visible.fileCount == 200)
        let task = Task { await ExplorerVisibleTree.search(index: index, query: "feature99") }
        task.cancel()
        #expect(await task.value == nil)
        #expect(await ExplorerVisibleTree.search(index: index, query: "feature99")?.fileCount == 180)
    }

    @Test func treeListsFoldersBeforeFilesAtEveryLevel() {
        let entries = [
            ProjectFileEntry(path: "README.md", depth: 0, isDirectory: false),
            ProjectFileEntry(path: "Sources", depth: 0, isDirectory: true),
            ProjectFileEntry(path: "Sources/b.swift", depth: 1, isDirectory: false),
            ProjectFileEntry(path: "Sources/App", depth: 1, isDirectory: true),
            ProjectFileEntry(path: "Sources/App/a.swift", depth: 2, isDirectory: false),
            ProjectFileEntry(path: "package.json", depth: 0, isDirectory: false),
        ]
        #expect(
            SessionFilesView.foldersFirst(entries).map(\.path) == [
                "Sources", "Sources/App", "Sources/App/a.swift", "Sources/b.swift", "package.json", "README.md",
            ])
    }

    @Test func gitStatusIsProjectRelativeAndPrefersWorktree() {
        let files = [
            RepositoryFileChange(path: "app/src/a.ts", status: .added, isStaged: true, renameSource: nil),
            RepositoryFileChange(path: "app/src/a.ts", status: .modified, isStaged: false, renameSource: nil),
            RepositoryFileChange(path: "other/b.ts", status: .modified, isStaged: false, renameSource: nil),
        ]
        #expect(SessionFilesView.projectRelativeStatus(files, projectPrefix: "app/") == ["src/a.ts": .modified])
    }

    @Test func folderBadgesRollUpToExactAncestorsWithConflictPriority() {
        let badges = SessionFilesView.folderStatuses([
            "src/a/changed.swift": .renamed,
            "src/b/conflict.swift": .conflicted,
            "src-more/added.swift": .added,
            "README.md": .modified,
        ])
        #expect(badges == ["src": .conflicted, "src/a": .modified, "src/b": .conflicted, "src-more": .added])
    }

    @Test func fileChangesUseCategoryColorsAndReserveErrorsForConflicts() {
        #expect(SessionFilesView.color(for: .modified) == DockCategoryTone.modified.color)
        #expect(SessionFilesView.color(for: .renamed) == DockCategoryTone.renamed.color)
        #expect(SessionFilesView.color(for: .conflicted) == Color.dockDestructive)
        #expect(SessionFilesView.color(for: .deleted) == Color.dockDestructive)
        #expect(SessionFilesView.color(for: .added) == Color.dockSuccess)
        #expect(SessionFilesView.color(for: .unknown) == Color.dockSecondaryText)
    }

    @Test func stringsWinOverCommentMarkersAndJSONKeysAreProperties() {
        let source = #"{ "url": "http://x", "n": 1 } // "note""#
        let tokens = CodeTokenizer.tokens(in: source, language: CodeLanguage(path: "a.jsonc"))
        let text = source as NSString
        let last = Dictionary(tokens.map { (text.substring(with: $0.0), $0.1) }, uniquingKeysWith: { _, new in new })
        #expect(last[#""url""#] == .property)
        #expect(last[#""http://x""#] == .string)
        #expect(last["1"] == .number)
        #expect(last[#"// "note""#] == .comment)
    }

    @Test func pendingHighlightCannotOverwriteAReplacementDocument() async throws {
        let source = String(repeating: "let value = 42 // comment\n", count: 10_000)
        let editor = CodeEditorContainerView(text: source, filePath: "old.swift")
        await Task.yield()
        editor.setText("123", filePath: "new.json")
        let storage = try #require(editor.textView.textStorage)
        let deadline = Date().addingTimeInterval(3)
        while storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor != CodeToken.number.color,
            Date() < deadline
        {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(editor.textView.string == "123")
        #expect(storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == CodeToken.number.color)
    }

    @Test func expandingAFolderCutByTheScanBudgetLoadsItsChildren() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let big = root.appendingPathComponent("a-big")
        let later = root.appendingPathComponent("z-later")
        try FileManager.default.createDirectory(at: big, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: later, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0...RepositoryService.maxProjectExplorerEntries {
            try Data().write(to: big.appendingPathComponent("f\(index).txt"))
        }
        try Data().write(to: later.appendingPathComponent("app.js"))

        let scanned = await RepositoryService.projectFileInventory(path: root.path)
        #expect(!scanned.entries.contains { $0.path == "z-later/app.js" })
        #expect(scanned.completeDirectories == [""])
        let children = await RepositoryService.projectDirectory(path: root.path, directory: "z-later")
        #expect(children == [ProjectFileEntry(path: "z-later/app.js", depth: 1, isDirectory: false)])
    }

    @Test func explorerInventoryRestoresOnlyFoldersWithoutCompleteListings() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folders = (0..<64).map { "folder-\($0)" }
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("empty"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for folder in folders {
            let path = root.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
            for index in 0..<18 { try Data().write(to: path.appendingPathComponent("file-\(index).swift")) }
        }
        let inventory = await RepositoryService.projectFileInventory(path: root.path)
        #expect(inventory.entries.count == RepositoryService.maxProjectExplorerEntries)
        #expect(inventory.completeDirectories.contains("empty"))
        var activeReads = 0
        var peakReads = 0
        let restored = await SessionFilesView.restoreDirectories(
            Set(folders + ["empty"]), alreadyListed: inventory.completeDirectories
        ) { folder in
            activeReads += 1
            peakReads = max(peakReads, activeReads)
            defer { activeReads -= 1 }
            guard let children = await RepositoryService.projectDirectory(path: root.path, directory: folder) else {
                return .unavailable(folder)
            }
            return .listed(children)
        }
        #expect(restored.count == 46)
        #expect(Set(restored.keys).isDisjoint(with: inventory.completeDirectories))
        #expect(peakReads <= 4)
        var paths = Set(inventory.entries.filter { !$0.isDirectory }.map(\.path))
        for listing in restored.values {
            switch listing {
            case .listed(let entries): paths.formUnion(entries.map(\.path))
            case .unavailable(let folder): Issue.record("Could not read fixture folder \(folder)")
            }
        }
        #expect(paths.count == folders.count * 18)
        #expect(await RepositoryService.projectDirectory(path: root.path, directory: "empty") == [])
        #expect(await RepositoryService.projectDirectory(path: root.path, directory: "missing") == nil)
    }

    @Test func explorerMarksAListingCompleteWhenItExactlyFillsTheBudget() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let limit = RepositoryService.maxProjectExplorerEntries
        for index in 1..<limit { try Data().write(to: folder.appendingPathComponent("file-\(index).swift")) }

        let inventory = await RepositoryService.projectFileInventory(path: root.path)
        #expect(inventory.entries.count == limit)
        #expect(inventory.completeDirectories == ["", "folder"])
    }
}
