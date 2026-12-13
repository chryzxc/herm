import Foundation
import Testing

@testable import Herm

struct HermDeepLinkTests {
    @Test func parsesRoutesAndRejectsInvalidLinks() throws {
        let cases: [(String, HermDeepLink.ParseResult)] = [
            ("herm://session/fixture-chat", .route(.session(id: "fixture-chat"))),
            ("HERM://KANBAN/fixture-task", .route(.kanban(id: "fixture-task"))),
            ("herm://approvals", .route(.approvals)),
            (
                "herm://new?project=p_demo&prompt=Review%20A%2BB%20%26%20notes",
                .route(.new(projectID: "p_demo", prompt: "Review A+B & notes"))
            ),
            ("herm://new?project=p_demo&prompt=A+B", .route(.new(projectID: "p_demo", prompt: "A+B"))),
            ("herm://new?project=p_demo&prompt=", .route(.new(projectID: "p_demo", prompt: ""))),
            ("herm://new?project=p_demo&prompt=%E2%9C%93", .route(.new(projectID: "p_demo", prompt: "✓"))),
            ("https://example.com", .ignored),
            ("herm://session/", .invalid),
            ("herm://session/a%2Fb", .invalid),
            ("herm://session/a?extra=1", .invalid),
            ("herm://session/a#fragment", .invalid),
            ("herm://user@session/a", .invalid),
            ("herm://session:80/a", .invalid),
            ("herm://new?project=p_demo", .invalid),
            ("herm://new?project=p_demo&prompt=x&prompt=y", .invalid),
            ("herm://approvals/extra", .invalid),
            ("herm://new?project=p%2Fdemo&prompt=x", .invalid),
            ("herm://session/%FF", .invalid),
            ("herm://new?project=p&prompt=%FF", .invalid),
        ]
        for (input, expected) in cases {
            let url = try #require(URL(string: input))
            #expect(HermDeepLink.parse(url) == expected)
        }
    }
}
