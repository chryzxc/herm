import Foundation
import Testing

@testable import Herm

struct GitHubCopyMenuTests {
    @Test func copyLinkUsesItemIdentity() throws {
        let repository = GitHubRepositoryReference(
            owner: "sample", name: "app",
            webURL: try #require(URL(string: "https://github.com/sample/app?view=full#readme")))
        var item = GitHubItemReference(repository: repository, number: 12, kind: .issue)
        #expect(item.copyLink == "https://github.com/sample/app/issues/12")
        item = GitHubItemReference(repository: repository, number: 15, kind: .pullRequest)
        #expect(item.copyLink == "https://github.com/sample/app/pull/15")
    }
}
