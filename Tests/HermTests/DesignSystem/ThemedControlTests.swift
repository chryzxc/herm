import SwiftUI
import Testing

@testable import Herm

@MainActor
struct ThemedControlTests {
    @Test func projectsAreNamedByFolderAndDuplicatesKeepTheirParent() {
        #expect(
            WorkInsights.shortNames(["/work/one/app", "/work/two/app", "/work/site", "Website relaunch", "a/b"])
                == [
                    "/work/one/app": "one/app", "/work/two/app": "two/app", "/work/site": "site",
                    "Website relaunch": "Website relaunch", "a/b": "a/b",
                ])
        let deep = ["/a/x/app", "/b/x/app"]
        #expect(WorkInsights.shortNames(deep) == [deep[0]: deep[0], deep[1]: deep[1]])
    }

    @Test func menuWithNothingToShowIsEmpty() {
        @ViewBuilder func items(_ shown: Bool) -> some View {
            if shown { Text("Rename") }
            if shown { Text("Delete") }
        }
        #expect(DockMenuContent.isEmpty(items(false)))
        #expect(!DockMenuContent.isEmpty(items(true)))
    }
}
