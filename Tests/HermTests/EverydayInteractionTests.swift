import Testing

@testable import Herm

struct EverydayInteractionTests {
    @Test func bulkCloseProtectsPinnedAndLiveTools() {
        let ids = ["A", "B", "C", "D", "terminal"]
        #expect(TabCloseRange.right.targets(ids, anchor: "B", eligible: ["A", "B", "D"]) == ["D"])
        #expect(TabCloseRange.left.targets(ids, anchor: "B", eligible: ["A"]) == ["A"])
        #expect(TabCloseRange.others.targets(ids, anchor: "gone", eligible: ["A"]).isEmpty)
    }
    @Test func fileLocationsAndPathTerms() {
        #expect(ExplorerQuery("chat Swift:142").matches("Sources/Chat/View.swift"))
        #expect(ExplorerQuery("App.swift:142").line == 142)
        #expect(ExplorerQuery("http://localhost:8080").line == nil)
        #expect(ExplorerQuery("notes:0").line == nil)
    }
    @Test func dictationAliasesRespectBoundaries() {
        #expect(
            DictationAliases.apply("Git hub hermention `git hub`", rules: "git hub=GitHub\nherm=Herm")
                == "GitHub hermention `git hub`")
    }
    @Test func restrictLauncherURLs() {
        #expect(InspectorAddress.parse("https://user:pass@example.org") == nil)
        #expect(InspectorAddress.parse("javascript:alert(1)") == nil)
        #expect(InspectorAddress.parse("https://example.org")?.host == "example.org")
    }
    @Test func explicitSearchAndPrivateHosts() {
        #expect(InspectorAddress.parse("App.swift") == nil)
        #expect(InspectorAddress.parse("? swift & mac")?.query?.contains("%26") == true)
        #expect(InspectorAddress.isLocal("127.0.0.2"))
        #expect(InspectorAddress.isLocal("[::1]"))
        #expect(!InspectorAddress.isLocal("localhost.example.org"))
    }
    @Test func overridesAndOriginal() {
        var draft = ComposerDictation()
        draft.begin(owner: "A", text: "git hub")
        let text = draft.update("git hub", text: "git hub", owner: "A", rules: "git hub=GitHub\ngit hub=GH")
        #expect(text == "git hub GH")
        #expect(draft.original(text: "git hub GH", owner: "A") == "git hub git hub")
        #expect(draft.original(text: "git hub GH", owner: "B") == nil)
        #expect(draft.original(text: "edited", owner: "A") == nil)
    }
    @Test func exactPathAndLiteralColonWin() {
        let entries = ["DemoApp.swift", "A/App.swift", "B/App.swift", "log:42", "log"].map {
            ProjectFileEntry(path: $0, depth: 0, isDirectory: false)
        }
        let index = ExplorerTreeIndex(entries)
        let result = ExplorerVisibleTree.project(index: index, expanded: [], query: "app.swift:142")
        #expect(result.firstFile?.path == "A/App.swift")
        #expect(
            ExplorerVisibleTree.project(index: index, expanded: [], query: "b/ app.swift").firstFile?.path
                == "B/App.swift")
        #expect(ExplorerVisibleTree.project(index: index, expanded: [], query: "log:42").firstFile?.path == "log:42")
    }
    @Test func closeSnapshot() {
        #expect(
            TabCloseRange.right.targets(["A", "B", "C", "D"], anchor: "B", eligible: ["A", "B", "C", "D"]) == [
                "C", "D",
            ])
    }
}
