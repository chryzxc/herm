import Foundation
import Testing

@testable import Herm

@Suite("Task provider browser sign-in")
struct TaskProviderOAuthTests {
    @Test func onlyProviderConsentPagesAndHTTPSBrokerOriginsAreAllowed() {
        let cases: [(TaskSourceKind, String)] = [
            (.jira, "https://auth.atlassian.com/authorize"),
            (.asana, "https://app.asana.com/-/oauth_authorize"),
            (.clickUp, "https://app.clickup.com/api"),
            (.gitlab, "https://gitlab.com/oauth/authorize"),
        ]
        for (source, raw) in cases {
            let url = URL(string: raw)!
            #expect(TaskProviderOAuth.allows(url, source: source))
            #expect(!TaskProviderOAuth.allows(url.appendingPathComponent("unexpected"), source: source))
            #expect(!TaskProviderOAuth.allows(url, source: .github))
        }
        for raw in [
            "http://auth.example.test", "https://name@auth.example.test", "https://auth.example.test/path",
            "https://auth.example.test?destination=elsewhere",
        ] {
            #expect(TaskProviderOAuth(origin: raw) == nil)
        }
    }

    @MainActor @Test func startsConsentAndPollsOnlyTheConfiguredBroker() async throws {
        let fixture = TaskOAuthTransportFixture(redirect: "https://auth.example.test/v1/asana/callback")
        let client = try #require(
            TaskProviderOAuth(origin: "https://auth.example.test", pollInterval: .zero) {
                try await fixture.send($0)
            })
        let browser = TaskOAuthBrowserFixture()
        let grant = try await client.authorize(.asana) { browser.opened = $0 }
        #expect(browser.opened?.host == "app.asana.com")
        #expect(grant.accessToken == "access-fixture")
        #expect(grant.refreshTicket == "refresh-fixture")
        let requests = await fixture.requests
        #expect(requests.map { $0.url?.path } == ["/v1/asana/start", "/v1/asana/poll", "/v1/asana/poll"])
        #expect(requests.allSatisfy { $0.url?.host == "auth.example.test" })
        #expect(requests.first?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(
            requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer " + TaskOAuthTransportFixture.ticket)
        #expect(requests.allSatisfy { $0.url?.query == nil })
    }

    @MainActor @Test func mismatchedCallbackNeverOpensTheBrowser() async throws {
        let fixture = TaskOAuthTransportFixture(redirect: "https://other.example.test/v1/asana/callback")
        let client = try #require(
            TaskProviderOAuth(origin: "https://auth.example.test", pollInterval: .zero) {
                try await fixture.send($0)
            })
        let browser = TaskOAuthBrowserFixture()
        await #expect(throws: TaskProviderOAuthError.self) {
            _ = try await client.authorize(.asana) { browser.opened = $0 }
        }
        #expect(browser.opened == nil)
        #expect(await fixture.requests.count == 1)
    }
}

@MainActor private final class TaskOAuthBrowserFixture {
    var opened: URL?
}

private actor TaskOAuthTransportFixture {
    static let ticket = String(repeating: "x", count: 43)
    private let redirect: String
    private(set) var requests: [URLRequest] = []

    init(redirect: String) { self.redirect = redirect }

    func send(_ request: URLRequest) throws -> (Data, URLResponse) {
        let url = try #require(request.url)
        requests.append(request)
        let payload: [String: Any]
        let status: Int
        switch requests.count {
        case 1:
            var consent = try #require(URLComponents(string: "https://app.asana.com/-/oauth_authorize"))
            consent.queryItems = [URLQueryItem(name: "redirect_uri", value: redirect)]
            payload = ["authorization_url": try #require(consent.url).absoluteString, "ticket": Self.ticket]
            status = 200
        case 2:
            payload = [:]
            status = 202
        default:
            payload = [
                "access_token": "access-fixture", "refresh_ticket": "refresh-fixture", "expires_at": 2_000_000_000,
            ]
            status = 200
        }
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        return (try JSONSerialization.data(withJSONObject: payload), response)
    }
}
