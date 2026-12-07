import Foundation
import Security
import Testing

@testable import Herm

@Suite("Task provider reads")
struct TaskProviderReaderTests {
    @Test func jiraOriginRejectsCredentialsAndLookalikeHosts() {
        for value in [
            "http://acme.atlassian.net", "acme.atlassian.net.evil.example", "acme.atlassian.net:443",
            "attacker@acme.atlassian.net", "acme.atlassian.net/rest", "acme.atlassian.net/?destination=other",
        ] {
            #expect(TaskProviderCredential.jiraOrigin(value) == nil)
        }
        #expect(
            TaskProviderCredential.jiraOrigin("acme.atlassian.net/")?.absoluteString == "https://acme.atlassian.net")
    }

    @Test func jiraReadsMultipleConfiguredSitesAndKeepsTheirIssueLinksDistinct() async throws {
        let transport = ProviderFixtureTransport([
            #"{"issues":[{"key":"APP-1","fields":{"summary":"First site"}}]}"#,
            #"{"issues":[{"key":"APP-1","fields":{"summary":"Second site"}}]}"#,
        ])
        let credential = TaskProviderCredential(
            site: "", email: "test@example.com", token: "fixture",
            jiraSites: [
                .init(site: "first.atlassian.net", cloudID: nil),
                .init(site: "second.atlassian.net", cloudID: nil),
            ])
        let result = try await TaskProviderReader { try await transport.send($0) }.read(.jira, credential: credential)
        let requests = await transport.requests
        #expect(requests.compactMap { $0.url?.host } == ["first.atlassian.net", "second.atlassian.net"])
        #expect(Set(result.items.map(\.id)).count == 2)
        #expect(!result.partial)
    }

    @Test func jiraRejectsDuplicateSitesAndMixedScopedCredentials() {
        let scopedID = UUID()
        let duplicate = TaskProviderCredential(
            site: "", email: "", token: "",
            jiraSites: [
                .init(site: "acme.atlassian.net", cloudID: nil),
                .init(site: "https://acme.atlassian.net/", cloudID: nil),
            ])
        let mixed = TaskProviderCredential(
            site: "", email: "", token: "",
            jiraSites: [
                .init(site: "one.atlassian.net", cloudID: scopedID), .init(site: "two.atlassian.net", cloudID: nil),
            ])
        #expect(duplicate.resolvedJiraSites == nil)
        #expect(mixed.resolvedJiraSites == nil)
    }

    @Test func jiraScopedRequestsOnlyAtlassianAndPreservesTheIssueLink() async throws {
        let transport = ProviderFixtureTransport([
            #"{"issues":[{"key":"TEAM-42","fields":{"summary":"Review the release","status":{"name":"In QA","statusCategory":{"key":"indeterminate"}}}}],"nextPageToken":"next"}"#,
            #"{"issues":[]}"#,
        ])
        let cloudID = try #require(UUID(uuidString: "12345678-1234-1234-1234-123456789abc"))
        let result = try await TaskProviderReader { try await transport.send($0) }.read(
            .jira,
            credential: .init(site: "acme.atlassian.net", email: "test@example.com", token: "fixture", cloudID: cloudID)
        )
        let requests = await transport.requests
        #expect(requests.count == 2)
        #expect(requests.allSatisfy { $0.httpMethod == "GET" && $0.url?.host == "api.atlassian.com" })
        #expect(requests.first?.url?.path == "/ex/jira/12345678-1234-1234-1234-123456789abc/rest/api/3/search/jql")
        #expect(query(requests.last, name: "nextPageToken") == "next")
        #expect(query(requests.first, name: "fields") == "summary,updated,status")
        let item = try #require(result.items.first)
        #expect(item.reference == "TEAM-42")
        #expect(item.providerStatus == .init(title: "In QA", category: .review))
        #expect(item.url.absoluteString == "https://acme.atlassian.net/browse/TEAM-42")
        #expect(TaskSourcePresentation.taskBody(for: item).contains("Jira item TEAM-42"))
    }

    @Test func asanaScopesToMeAndDropsCompletedOrForeignLinks() async throws {
        let transport = ProviderFixtureTransport([
            #"{"data":[{"gid":"123"}]}"#,
            #"{"data":[{"gid":"456","name":"Work","completed":false,"permalink_url":"https://app.asana.com/0/123/456"},{"gid":"999","name":"Wrong origin","completed":false,"permalink_url":"https://other.example/item"},{"gid":"789","name":"Done","completed":true,"permalink_url":"https://app.asana.com/0/123/789"}]}"#,
        ])
        let result = try await TaskProviderReader { try await transport.send($0) }.read(
            .asana, credential: .init(site: "", email: "", token: "fixture"))
        let requests = await transport.requests
        #expect(requests.allSatisfy { $0.httpMethod == "GET" && $0.url?.host == "app.asana.com" })
        #expect(query(requests.last, name: "assignee") == "me")
        #expect(query(requests.last, name: "workspace") == "123")
        #expect(query(requests.last, name: "opt_fields")?.contains("memberships.section.name") == true)
        #expect(result.items.map(\.reference) == ["Asana #456"])
        #expect(result.items.first?.providerStatus == .init(title: "Incomplete", category: .todo))
    }

    @Test func asanaShowsAnUnambiguousSectionWithoutGuessingAcrossProjects() async throws {
        let transport = ProviderFixtureTransport([
            #"{"data":[{"gid":"123"}]}"#,
            """
            {"data":[
              {"gid":"1","name":"Single","completed":false,"permalink_url":"https://app.asana.com/0/123/1",
               "memberships":[{"section":{"name":"In Progress"}}]},
              {"gid":"2","name":"Multi","completed":false,"permalink_url":"https://app.asana.com/0/123/2",
               "memberships":[{"section":{"name":"In Progress"}},{"section":{"name":"To do"}}]}
            ]}
            """,
        ])
        let result = try await TaskProviderReader { try await transport.send($0) }.read(
            .asana, credential: .init(site: "", email: "", token: "fixture"))
        #expect(
            result.items.map(\.providerStatus) == [
                .init(title: "In Progress", category: .inProgress), .init(title: "Incomplete", category: .todo),
            ])
    }
    @Test func jiraOAuthDiscoversAuthorizedSitesAndKeepsTheTokenOnAtlassianAPI() async throws {
        let transport = ProviderFixtureTransport([
            #"[{"id":"12345678-1234-1234-1234-123456789abc","scopes":["read:jira-work"],"url":"https://acme.atlassian.net"},{"id":"22345678-1234-1234-1234-123456789abc","scopes":["read:jira-work"],"url":"https://other.example"}]"#,
            #"{"issues":[{"key":"APP-10","fields":{"summary":"Review"}}]}"#,
        ])
        let credential = TaskProviderCredential(
            site: "", email: "", token: "",
            oauth: .init(accessToken: "fixture", expiresAt: nil, refreshTicket: nil))
        let result = try await TaskProviderReader { try await transport.send($0) }.read(.jira, credential: credential)
        let requests = await transport.requests
        #expect(requests.count == 2)
        #expect(requests.first?.url?.path == "/oauth/token/accessible-resources")
        #expect(
            requests.allSatisfy {
                $0.url?.host == "api.atlassian.com" && $0.value(forHTTPHeaderField: "Authorization") == "Bearer fixture"
            })
        #expect(result.items.first?.url.absoluteString == "https://acme.atlassian.net/browse/APP-10")
    }

    @Test func clickUpScopesWorkspaceReadsToAuthenticatedUser() async throws {
        let transport = ProviderFixtureTransport([
            #"{"user":{"id":12}}"#,
            #"{"teams":[{"id":"34"}]}"#,
            #"{"tasks":[{"id":"t1","name":"Assigned work","url":"https://app.clickup.com/t/t1","status":{"status":"Implemented","type":"done"}}],"last_page":true}"#,
        ])
        let result = try await TaskProviderReader { try await transport.send($0) }.read(
            .clickUp, credential: .init(site: "", email: "", token: "fixture"))
        let requests = await transport.requests
        #expect(requests.allSatisfy { $0.httpMethod == "GET" && $0.url?.host == "api.clickup.com" })
        #expect(requests.last?.url?.path == "/api/v2/team/34/task")
        #expect(query(requests.last, name: "assignees[]") == "12")
        #expect(query(requests.last, name: "include_closed") == "false")
        #expect(result.items.first?.reference == "ClickUp #t1")
        #expect(result.items.first?.providerStatus == .init(title: "Implemented", category: .done))
    }

    @Test func gitLabRequestsOnlyOpenIssuesAssignedToTheTokenOwner() async throws {
        let transport = ProviderFixtureTransport([
            #"[{"title":"Assigned issue","web_url":"https://gitlab.com/group/project/-/issues/42","state":"opened"}]"#
        ])
        let result = try await TaskProviderReader { try await transport.send($0) }.read(
            .gitlab, credential: .init(site: "", email: "", token: "fixture"))
        let request = await transport.requests.first
        #expect(request?.url?.absoluteString.hasPrefix("https://gitlab.com/api/v4/issues?") == true)
        #expect(request?.value(forHTTPHeaderField: "PRIVATE-TOKEN") == "fixture")
        #expect(query(request, name: "scope") == "assigned_to_me")
        #expect(query(request, name: "state") == "opened")
        #expect(result.items.first?.reference == "group/project#42")
        #expect(result.items.first?.providerStatus == .init(title: "Open", category: .todo))
    }

    @Test func rejectedAuthenticationDoesNotReturnSuggestions() async {
        let reader = TaskProviderReader { request in
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 401, httpVersion: nil, headerFields: nil))
            return (Data(), response)
        }
        await #expect(throws: TaskProviderReadError.unauthorized) {
            _ = try await reader.read(.asana, credential: .init(site: "", email: "", token: "fixture"))
        }
    }

    @MainActor @Test func verificationPrecedesStorageAndAccountsStayInTheirScope() async throws {
        let storage = ProviderCredentialFixture()
        let credentials = TaskProviderCredentialStore(
            read: { key, _ in await storage.read(key) },
            write: { key, value, _ in await storage.write(key, value) },
            remove: { await storage.remove($0) })
        let model = TaskSourceModel(
            providerReader: TaskProviderReader { request in
                let url = try #require(request.url)
                let rejected = "Bearer rejected"
                let permitted = request.value(forHTTPHeaderField: "Authorization") != rejected
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: permitted ? 200 : 401, httpVersion: nil, headerFields: nil))
                return (Data(#"{"data":[]}"#.utf8), response)
            }, providerCredentials: credentials)
        let first = TaskSourceModel.Scope(binding: 1, profile: "one", projects: [], credentialNamespace: "one")
        let second = TaskSourceModel.Scope(binding: 1, profile: "two", projects: [], credentialNamespace: "two")
        model.updateScope(first)

        model.connectProvider(.asana, credential: .init(site: "", email: "", token: "rejected"))
        await model.providerRequests[.asana]?.value
        #expect(await storage.read("asana:one") == nil)
        #expect(model.providers[.asana]?.state.isFailure == true)

        model.connectProvider(.asana, credential: .init(site: "", email: "", token: "accepted"))
        await model.providerRequests[.asana]?.value
        #expect(await storage.read("asana:one") != nil)
        #expect(model.providers[.asana]?.connected == true)

        model.updateScope(second)
        model.refreshProviders(force: true)
        await model.providerRequests[.asana]?.value
        #expect(model.providers[.asana]?.connected == false)
        #expect(await storage.read("asana:two") == nil)

        model.updateScope(first)
        model.connectProvider(
            .asana, credential: .init(site: "", email: "", token: "session-fixture"), sessionOnly: true)
        await model.providerRequests[.asana]?.value
        #expect(model.providers[.asana]?.connected == true)
        #expect(await storage.read("asana:one") != nil)

        model.disconnectProvider(.asana)
        await model.providerRequests[.asana]?.value
        #expect(await storage.read("asana:one") == nil)
        #expect(model.providers[.asana]?.connected == false)
    }

    @MainActor @Test func manualJiraUpdateLoadsLegacyDetailsAndKeepsTheTokenWhenBlank() async throws {
        let storage = ProviderCredentialFixture()
        let credentials = TaskProviderCredentialStore(
            read: { key, _ in await storage.read(key) },
            write: { key, value, _ in await storage.write(key, value) },
            remove: { await storage.remove($0) })
        let model = TaskSourceModel(
            providerReader: TaskProviderReader { request in
                let url = try #require(request.url)
                let auth = Data("test@example.com:fixture".utf8).base64EncodedString()
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic " + auth)
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                return (Data(#"{"issues":[]}"#.utf8), response)
            }, providerCredentials: credentials)
        model.updateScope(.init(binding: 1, profile: "one", projects: [], credentialNamespace: "one"))
        await storage.write("jira:one", #"{"site":"one.atlassian.net","email":"test@example.com","token":"fixture"}"#)

        let details = try #require(try await model.manualProviderDetails(.jira, namespace: "one"))
        #expect(details.email == "test@example.com")
        #expect(details.jiraSites.map(\.site) == ["one.atlassian.net"])
        #expect(try await model.manualProviderDetails(.jira, namespace: "other") == nil)
        model.connectProvider(
            .jira,
            credential: .init(
                site: "", email: details.email, token: "",
                jiraSites: details.jiraSites + [.init(site: "two.atlassian.net", cloudID: nil)]),
            keepSavedToken: true)
        await model.providerRequests[.jira]?.value
        let updated = try #require(try await model.manualProviderDetails(.jira, namespace: "one"))
        #expect(updated.jiraSites.map(\.site) == ["one.atlassian.net", "two.atlassian.net"])
        #expect(model.providers[.jira]?.connected == true)
    }

    @MainActor @Test func failedDisconnectKeepsTheSessionCredentialAndCanBeRetried() async {
        let storage = ProviderCredentialFixture()
        await storage.write("asana:one", #"{"site":"","email":"","token":"saved-fixture"}"#)
        let credentials = TaskProviderCredentialStore(
            read: { key, _ in await storage.read(key) },
            write: { _, _, _ in Issue.record("A session-only token must not be saved") },
            remove: { try await storage.removeAfterAuthorization($0) })
        let model = TaskSourceModel(
            providerReader: TaskProviderReader { request in
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer session-fixture")
                let url = try #require(request.url)
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                return (Data(#"{"data":[]}"#.utf8), response)
            }, providerCredentials: credentials)
        model.updateScope(.init(binding: 1, profile: "one", projects: [], credentialNamespace: "one"))
        model.connectProvider(
            .asana, credential: .init(site: "", email: "", token: "session-fixture"), sessionOnly: true)
        await model.providerRequests[.asana]?.value

        model.disconnectProvider(.asana)
        await model.providerRequests[.asana]?.value
        #expect(model.providers[.asana]?.state.isFailure == true)
        #expect(model.providers[.asana]?.connected == true)
        #expect(model.providers[.asana]?.requiresKeychainAccess == false)
        #expect(await storage.read("asana:one") != nil)

        model.refreshProviders(force: true)
        await model.providerRequests[.asana]?.value
        #expect(model.providers[.asana]?.connected == true)

        await storage.authorizeRemoval()
        model.disconnectProvider(.asana)
        await model.providerRequests[.asana]?.value
        #expect(model.providers[.asana]?.connected == false)
        #expect(await storage.read("asana:one") == nil)
    }

    private func query(_ request: URLRequest?, name: String) -> String? {
        guard let url = request?.url else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }

    @MainActor @Test func providerRefreshStaysSilentUntilTheUserRequestsKeychainAccess() async {
        let storage = ProviderCredentialFixture()
        await storage.write("jira:one", #"{"site":"one.atlassian.net","email":"test@example.com","token":"fixture"}"#)
        let credentials = TaskProviderCredentialStore(
            read: { key, allowInteraction in
                guard key == "jira:one" else {
                    #expect(!allowInteraction)
                    return nil
                }
                let saved = await storage.read(key)
                guard saved == nil || allowInteraction else {
                    throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecInteractionNotAllowed))
                }
                return saved
            },
            write: { _, _, _ in Issue.record("Reading an existing API token should not write it") },
            remove: { await storage.remove($0) })
        let model = TaskSourceModel(
            providerReader: TaskProviderReader { request in
                let url = try #require(request.url)
                let response = try #require(
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
                return (Data(#"{"issues":[{"key":"TEAM-42","fields":{"summary":"Review"}}]}"#.utf8), response)
            }, providerCredentials: credentials)
        model.updateScope(.init(binding: 1, profile: "one", projects: [], credentialNamespace: "one"))

        model.refreshProviders(force: false)
        await model.providerRequests[.jira]?.value
        #expect(model.providers[.jira]?.requiresKeychainAccess == true)

        model.allowProviderKeychainAccess(.jira)
        await model.providerRequests[.jira]?.value
        #expect(model.providers[.jira]?.requiresKeychainAccess == false)
        #expect(model.providers[.jira]?.items.map(\.reference) == ["TEAM-42"])

        model.refreshProviders(force: true)
        await model.providerRequests[.jira]?.value
        #expect(model.providers[.jira]?.requiresKeychainAccess == true)
        #expect(model.providers[.jira]?.items.map(\.reference) == ["TEAM-42"])

        model.connectProvider(
            .jira, credential: .init(site: "one.atlassian.net", email: "test@example.com", token: "session-fixture"),
            sessionOnly: true)
        await model.providerRequests[.jira]?.value
        model.refreshProviders(force: true)
        await model.providerRequests[.jira]?.value
        #expect(model.providers[.jira]?.requiresKeychainAccess == false)
        #expect(model.providers[.jira]?.items.map(\.reference) == ["TEAM-42"])
        #expect(await storage.read("jira:one") != nil)
        model.disconnectProvider(.jira)
        await model.providerRequests[.jira]?.value
        model.refreshProviders(force: true)
        await model.providerRequests[.jira]?.value
        #expect(model.providers[.jira]?.connected == false)
        #expect(model.providers[.jira]?.requiresKeychainAccess == false)
    }
}

private actor ProviderCredentialFixture {
    private var values: [String: String] = [:]
    private var removalAuthorized = false
    func read(_ key: String) -> String? { values[key] }
    func write(_ key: String, _ value: String) { values[key] = value }
    func remove(_ key: String) { values[key] = nil }

    func authorizeRemoval() { removalAuthorized = true }

    func removeAfterAuthorization(_ key: String) throws {
        guard removalAuthorized else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecInteractionNotAllowed))
        }
        remove(key)
    }
}

private actor ProviderFixtureTransport {
    private var payloads: [String]
    private(set) var requests: [URLRequest] = []

    init(_ payloads: [String]) { self.payloads = payloads }

    func send(_ request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(request)
        let url = try #require(request.url)
        let payload = try #require(payloads.first)
        payloads.removeFirst()
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        return (Data(payload.utf8), response)
    }
}
