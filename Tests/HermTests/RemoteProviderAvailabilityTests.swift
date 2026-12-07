import Combine
import Foundation
import Testing

@testable import Herm

@MainActor
struct RemoteProviderAvailabilityTests {
    @Test func firstMissingUsageReportsProviderAndEmptyClearsIt() async {
        let client = SuspendedQuotaClient()
        let defaults = UserDefaults(suiteName: "RemoteProviderAvailabilityTests-\(UUID().uuidString)")!
        let dock = DockModel(defaults: defaults, rpcClient: client)
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.dockModel = dock
        for malformed in [true, false] {
            control.refreshProviderQuota(only: [HermesRemoteProviderService.readerID], isLocalBackend: false)
            await client.waitForRead()
            await withCheckedContinuation { continuation in
                var subscription: AnyCancellable?
                subscription = control.$projectionRefreshStates.dropFirst().filter {
                    $0["provider.quota"]?.isRefreshing == false
                }.sink { _ in
                    subscription?.cancel()
                    continuation.resume()
                }
                client.releaseRead(malformed: malformed)
            }
            #expect((control.providerQuotaDiagnostic(for: "codex-hermes") != nil) == malformed)
            #expect(control.reportedProviderQuotas.isEmpty)
        }
    }

    @Test(arguments: [false, true], [nil, "work"] as [String?])
    func remoteDisconnectUsesExactProviderAndOnlyClearsQuotaAfterSuccess(fails: Bool, profile: String?) async throws {
        let client = ShareFailureClient()
        client.disconnectFails = fails
        let suite = "RemoteProviderAvailabilityTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var gateway = GatewayConnectionSettings()
        gateway.mode = .ssh
        let dock = DockModel(
            defaults: defaults, loadArchives: false, rpcClient: client, secondaryGatewaySettings: gateway)
        defer { dock.shutdown() }
        dock.profileScopeID = profile
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.dockModel = dock
        control.hermesProviderRows = HermesProviderRow.rows(from: [
            "providers": [["slug": "opencode-go"], ["slug": "opencode-zen"]]
        ])
        let snapshots = ["opencode-go", "opencode-zen"].map { slug in
            ProviderQuotaSnapshot(
                provider: HermesRemoteProviderService.snapshotID(
                    "opencode", profile: profile, slug: slug, account: nil),
                displayName: slug, model: nil, updatedAt: .now, windows: [], safeDetail: nil)
        }
        control.reportedProviderQuotas = snapshots
        control.providerQuotaReaderIDs = Dictionary(
            uniqueKeysWithValues: snapshots.map { ($0.provider, HermesRemoteProviderService.readerID) })
        control.providerQuotaFreshness.checkedAt = Dictionary(
            uniqueKeysWithValues: snapshots.map { ($0.provider, $0.updatedAt) })
        let row = try #require(control.hermesDisconnectRow(for: snapshots[1]))
        #expect(row.slug == "opencode-zen")
        let target = try #require(control.providerDisconnect(for: row))

        if fails {
            await #expect(throws: URLError.self) { try await control.disconnectHermesProvider(target) }
        } else {
            try await control.disconnectHermesProvider(target)
        }
        #expect(client.disconnected)
        #expect(client.disconnectedSlug == "opencode-zen")
        #expect(client.disconnectKeys == ["profile", "session_id", "slug"])
        #expect(client.disconnectProfile == HermesRemoteProviderService.profileName(profile))
        #expect(client.disconnectSession == "credential-scope")
        #expect(client.scopeProfile == HermesRemoteProviderService.profileName(profile))
        #expect(client.closedScope == "credential-scope")
        #expect(!client.saved)
        #expect(client.profileReads == 0)
        #expect(control.reportedProviderQuotas == (fails ? snapshots : [snapshots[0]]))
        #expect((control.providerQuotaFreshness.checkedAt[snapshots[1].provider] != nil) == fails)
    }

    @Test(arguments: ["scope-owner", "profile-change"])
    func sshDisconnectRefusesAnUnconfirmedSessionScope(reason: String) async throws {
        let client = ShareFailureClient()
        var gateway = GatewayConnectionSettings()
        gateway.mode = .ssh
        let dock = DockModel(loadArchives: false, rpcClient: client, secondaryGatewaySettings: gateway)
        defer { dock.shutdown() }
        dock.profileScopeID = "work"
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.dockModel = dock
        let row = try #require(HermesProviderRow.rows(from: ["providers": [["slug": "openrouter"]]]).first)
        let target = try #require(control.providerDisconnect(for: row))
        if reason == "scope-owner" {
            client.scopeOwnerOverride = "default"
        } else {
            client.duringScopeCreation = { dock.profileScopeID = "another-profile" }
        }

        await #expect(throws: (any Error).self) { try await control.disconnectHermesProvider(target) }
        #expect(!client.disconnected)
        #expect(client.closedScope == "credential-scope")
    }

    @Test func openRouterBalanceDisconnectMatchesTheSelectedProfile() {
        let client = ShareFailureClient()
        var gateway = GatewayConnectionSettings()
        gateway.mode = .remote
        let dock = DockModel(loadArchives: false, rpcClient: client, secondaryGatewaySettings: gateway)
        defer { dock.shutdown() }
        dock.profileScopeID = "work"
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.dockModel = dock
        control.hermesProviderRows = HermesProviderRow.rows(from: ["providers": [["slug": "openrouter"]]])
        func balance(profile: String) -> ProviderQuotaSnapshot {
            ProviderQuotaSnapshot(
                provider: HermesRemoteProviderService.balanceSnapshotID(profile: profile), displayName: "OpenRouter",
                model: nil, updatedAt: .now, windows: [], safeDetail: nil)
        }
        let work = balance(profile: "work")
        let personal = balance(profile: "personal")
        control.reportedProviderQuotas = [work, personal]
        control.providerQuotaReaderIDs = [
            work.provider: HermesRemoteProviderService.balanceReaderID,
            personal.provider: HermesRemoteProviderService.balanceReaderID,
        ]

        #expect(control.hermesDisconnectRow(for: work)?.slug == "openrouter")
        #expect(control.hermesDisconnectRow(for: personal) == nil)
        control.clearDisconnectedProviderQuota(slug: "openrouter", profile: "work")
        #expect(control.reportedProviderQuotas == [personal])
    }

    @Test(arguments: ["profile", "unavailable", "gateway"])
    func disconnectRejectsAnOutdatedConfirmationBeforeCallingHermes(change: String) async throws {
        let client = ShareFailureClient()
        let replacement = ShareFailureClient()
        let dock = DockModel(loadArchives: false, rpcClient: client)
        let otherDock = DockModel(loadArchives: false, rpcClient: replacement)
        defer {
            dock.shutdown()
            otherDock.shutdown()
        }
        dock.profileScopeID = "original"
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.dockModel = dock
        let row = try #require(HermesProviderRow.rows(from: ["providers": [["slug": "openrouter"]]]).first)
        let target = try #require(control.providerDisconnect(for: row))
        switch change {
        case "profile": dock.profileScopeID = "different"
        case "unavailable": dock.profileScopeUnavailable = true
        default:
            otherDock.profileScopeID = dock.profileScopeID
            control.dockModel = otherDock
        }

        await #expect(throws: NSError.self) { try await control.disconnectHermesProvider(target) }
        #expect(!client.disconnected && !replacement.disconnected)
    }

    @Test(arguments: [false, true])
    func localDisconnectKeepsIndependentQuotaCredentials(fromOpenCode: Bool) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ProviderKeyStore(fileURL: directory.appendingPathComponent("providers.json"))
        if !fromOpenCode {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(#"{"opencode-go":{"key":"fixture"}}"#.utf8).write(to: store.fileURL)
            try #require(store.contains("opencode-go"))
        }
        let client = ShareFailureClient()
        var gateway = GatewayConnectionSettings()
        gateway.mode = .local
        let dock = DockModel(loadArchives: false, rpcClient: client, secondaryGatewaySettings: gateway)
        defer { dock.shutdown() }
        dock.profileScopeID = "work"
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.dockModel = dock
        control.hermesProviderRows = HermesProviderRow.rows(from: [
            "providers": [["slug": "opencode-go", "authenticated": true]]
        ])
        let quota = ProviderQuotaSnapshot(
            provider: "opencode", displayName: "OpenCode Go", model: nil, updatedAt: .now, windows: [],
            safeDetail: nil, usesExternalCredentials: fromOpenCode)
        let pooled = ProviderQuotaSnapshot(
            provider: "pool-entry", displayName: "Pooled", model: nil, updatedAt: .now, windows: [],
            safeDetail: nil, hermesCredential: .init(provider: "opencode-go", id: "pool", label: "Pooled", position: 1))
        control.reportedProviderQuotas = [quota, pooled]
        let settingsRow = try #require(control.hermesProviderRows?.first)
        #expect(control.providerDisconnect(for: settingsRow) != nil)
        #expect(control.hermesDisconnectRow(for: quota) == nil)
        control.clearDisconnectedProviderQuota(slug: "opencode-go", profile: dock.profileScopeID, keyStore: store)

        #expect(store.contains("opencode-go") == !fromOpenCode)
        #expect(control.reportedProviderQuotas == [quota])
        let card = try #require(control.providerQuotas.first)
        #expect(control.isQuotaOnly(card) == fromOpenCode)
        #expect(control.hermesDisconnectRow(for: card) == nil)
    }

    @Test func malformedBackendUsageRetainsReadingAndFreshness() async {
        let client = SuspendedQuotaClient()
        let defaults = UserDefaults(suiteName: "RemoteProviderAvailabilityTests-\(UUID().uuidString)")!
        let dock = DockModel(defaults: defaults, rpcClient: client)
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.dockModel = dock
        let id = HermesRemoteProviderService.snapshotID(
            "codex-hermes", profile: nil, slug: "openai-codex", account: nil)
        let old = Date(timeIntervalSince1970: 1_000)
        let previous = ProviderQuotaSnapshot(
            provider: id, displayName: "Previous", model: nil, updatedAt: old, windows: [], safeDetail: nil)
        control.reportedProviderQuotas = [previous]
        control.providerQuotaReaderIDs = [id: HermesRemoteProviderService.readerID]
        control.providerQuotaFreshness.checkedAt = [id: old]
        control.recordProjectionSuccess("provider.quota")
        control.refreshProviderQuota(only: [HermesRemoteProviderService.readerID], isLocalBackend: false)
        await client.waitForRead()
        await withCheckedContinuation { continuation in
            var subscription: AnyCancellable?
            subscription = control.$projectionRefreshStates.dropFirst().filter {
                $0["provider.quota"]?.isRefreshing == false
            }.sink { _ in
                subscription?.cancel()
                continuation.resume()
            }
            client.releaseRead(malformed: true)
        }
        #expect(control.reportedProviderQuotas.contains(previous))
        #expect(control.providerQuotaFreshness.checkedAt[id] == old)
        #expect(control.projectionRefreshStates["provider.quota"]?.isStale == true)
    }

    @Test func partialBotShareFailureStillRefreshesCatalogAndQuota() async throws {
        let client = ShareFailureClient()
        let defaults = UserDefaults(suiteName: "RemoteProviderAvailabilityTests-\(UUID().uuidString)")!
        let dock = DockModel(defaults: defaults, rpcClient: client)
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.dockModel = dock
        let row = HermesProviderRow.rows(from: [
            "providers": [
                [
                    "slug": "openrouter", "name": "OpenRouter", "key_env": "OPENROUTER_API_KEY",
                ]
            ]
        ])[0]
        do {
            try await control.saveHermesProviderKey("test-key", row: row)
            Issue.record("Expected a partial sharing failure")
        } catch let error as BotKeyShareError {
            #expect(error.localizedDescription.contains("Saved"))
        }
        #expect(client.saved)
        #expect(client.catalogReads > 0)
        #expect(control.providerQuotaReadsInFlight > 0)
    }

    @Test func targetedBackendReadReplacesPreviousSnapshots() async {
        let client = SuspendedQuotaClient()
        let defaults = UserDefaults(suiteName: "RemoteProviderAvailabilityTests-\(UUID().uuidString)")!
        let dock = DockModel(defaults: defaults, rpcClient: client)
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.dockModel = dock
        let previous = ProviderQuotaSnapshot(
            provider: "old-backend-account", displayName: "Old", model: nil, updatedAt: .now,
            windows: [], safeDetail: nil)
        control.reportedProviderQuotas = [previous]
        control.providerQuotaReaderIDs = [previous.provider: HermesRemoteProviderService.readerID]
        control.refreshProviderQuota(only: [HermesRemoteProviderService.readerID], isLocalBackend: false)
        await client.waitForRead()
        await withCheckedContinuation { continuation in
            var subscription: AnyCancellable?
            subscription = control.$projectionRefreshStates.dropFirst().filter {
                $0["provider.quota"]?.isRefreshing == false
            }.sink { _ in
                subscription?.cancel()
                continuation.resume()
            }
            client.releaseRead(replacement: true)
        }
        #expect(!control.reportedProviderQuotas.contains { $0.provider == previous.provider })
        #expect(control.reportedProviderQuotas.contains { $0.provider.hasPrefix("codex-hermes-") })
    }

    @Test func profileChangeClearsSpinnerDuringSuspendedRemoteRead() async {
        let client = SuspendedQuotaClient()
        let defaults = UserDefaults(suiteName: "RemoteProviderAvailabilityTests-\(UUID().uuidString)")!
        let dock = DockModel(defaults: defaults, rpcClient: client)
        let control = ControlCenterModel(rpc: HermesControlRPC(client: client))
        control.dockModel = dock
        control.refreshProviderQuota(only: [HermesRemoteProviderService.readerID], isLocalBackend: false)
        await client.waitForRead()
        #expect(control.projectionRefreshStates["provider.quota"]?.isRefreshing == true)
        control.setProjectProfile("work")
        #expect(control.projectionRefreshStates["provider.quota"]?.isRefreshing == false)
        client.releaseRead()
    }

    @Test func targetedRefreshKeepsRemoteBackendSnapshots() {
        let control = ControlCenterModel()
        let remote = ProviderQuotaSnapshot(
            provider: "remote-account", displayName: "Backend account", model: nil, updatedAt: .now,
            windows: [], safeDetail: nil)
        control.reportedProviderQuotas = [remote]
        control.providerQuotaReaderIDs = [remote.provider: "remote-backend"]

        control.refreshProviderQuota(only: [], isLocalBackend: false)

        #expect(control.reportedProviderQuotas == [remote])
    }

    @Test func remoteBackendDoesNotReadMacQuotaAccounts() {
        #expect(ProviderBackendAvailability(isLocalBackend: true).allowsLocalAuth)
        #expect(!ProviderBackendAvailability(isLocalBackend: false).allowsLocalAuth)
        #expect(ControlCenterModel.quotaReaderIDs(isLocalBackend: false, only: nil).isEmpty)
        #expect(
            ControlCenterModel.quotaReaderIDs(isLocalBackend: false, only: ["codex-hermes", "claude"]).isEmpty)
        #expect(
            ControlCenterModel.quotaReaderIDs(isLocalBackend: true, only: ["codex-hermes", "claude"]) == [
                "codex-hermes", "claude",
            ])
    }

    @Test func remoteLoginNeverStartsMacProviderAuthentication() {
        #expect(!ProviderBackendAvailability(isLocalBackend: false).allowsLogin(for: QuotaProviderCatalog.claude))
        #expect(!ProviderBackendAvailability(isLocalBackend: false).allowsLogin(for: QuotaProviderCatalog.codexHermes))
        #expect(ProviderBackendAvailability(isLocalBackend: true).allowsLogin(for: QuotaProviderCatalog.codexHermes))
    }

    @Test(arguments: [false, true])
    func remoteRefreshClearsMacSnapshots(quiet: Bool) {
        let control = ControlCenterModel()
        let local = ProviderQuotaSnapshot(
            provider: "claude", displayName: "Claude", model: nil, updatedAt: .now, windows: [], safeDetail: nil)
        let hermes = ProviderQuotaSnapshot(
            provider: "codex", displayName: "Codex", model: nil, updatedAt: .now, windows: [], safeDetail: nil)
        control.reportedProviderQuotas = [local, hermes]
        control.providerQuotaReaderIDs = ["claude": "claude", "codex": "codex-hermes"]
        control.providerQuotaFreshness.checkedAt = ["claude": .now, "codex": .now]
        control.hermesActiveCredentialKeys = ["openai-codex/a"]
        control.refreshProviderQuota(only: [], quiet: quiet, isLocalBackend: false)
        #expect(control.reportedProviderQuotas.isEmpty)
        #expect(control.providerQuotas.isEmpty)
        #expect(control.providerQuotaFreshness.checkedAt["claude"] == nil)
        #expect(control.providerQuotaFreshness.checkedAt["codex"] == nil)
        #expect(control.hermesActiveCredentialKeys.isEmpty)
    }
}

@MainActor
private final class SuspendedQuotaClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    private var pending: CheckedContinuation<[String: Any], any Error>?
    private var waiter: CheckedContinuation<Void, Never>?

    func connect() async throws {}
    func close() {}
    func fetchHTTP(_ path: String) async throws -> [String: Any] { [:] }
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        guard method == "model.options" else { return [:] }
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            waiter?.resume()
            waiter = nil
        }
    }

    func waitForRead() async {
        if pending != nil { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func releaseRead(replacement: Bool = false, malformed: Bool = false) {
        if malformed {
            pending?.resume(returning: ["providers": [["slug": "openai-codex"]]])
        } else if replacement {
            pending?.resume(returning: [
                "providers": [
                    [
                        "slug": "openai-codex", "usage": ["windows": [["label": "Week", "used_percent": 25]]],
                    ]
                ]
            ])
        } else {
            pending?.resume(returning: ["providers": [[String: Any]]()])
        }
        pending = nil
    }
}

@MainActor
private final class ShareFailureClient: HermesRPCClientProtocol {
    var onEvent: ((String, [String: Any]) -> Void)?
    var saved = false
    var disconnected = false
    var disconnectedSlug: String?
    var disconnectKeys: Set<String> = []
    var disconnectSession: String?
    var disconnectProfile: String?
    var scopeProfile: String?
    var scopeOwnerOverride: String?
    var duringScopeCreation: (() -> Void)?
    var closedScope: String?
    var disconnectFails = false
    var catalogReads = 0
    var profileReads = 0
    func connect() async throws {}
    func close() {}
    func fetchHTTP(_ path: String) async throws -> [String: Any] { [:] }
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        if method == HermesFeatureIDs.ID.modelSaveKey.rawValue {
            saved = true
            return [:]
        }
        if method == HermesFeatureIDs.ID.modelDisconnect.rawValue {
            let keys = Set(params.keys)
            guard keys.isSubset(of: ["profile", "slug", "session_id"])
            else { throw HermesGateway.GatewayError.malformedResponse }
            disconnected = true
            disconnectedSlug = params["slug"] as? String
            disconnectKeys = keys
            disconnectSession = params["session_id"] as? String
            disconnectProfile = params["profile"] as? String
            if disconnectFails { throw URLError(.cannotConnectToHost) }
            return ["slug": disconnectedSlug ?? "", "disconnected": true]
        }
        if method == HermesFeatureIDs.ID.sessionCreate.rawValue {
            scopeProfile = params["profile"] as? String
            duringScopeCreation?()
            return [
                "session_id": "credential-scope", "info": ["profile_name": scopeOwnerOverride ?? scopeProfile ?? ""],
            ]
        }
        if method == HermesFeatureIDs.ID.sessionClose.rawValue {
            closedScope = params["session_id"] as? String
            return ["closed": true]
        }
        if method == HermesFeatureIDs.ID.profilesList.rawValue {
            profileReads += 1
            throw URLError(.cannotConnectToHost)
        }
        if method == HermesFeatureIDs.ID.modelOptions.rawValue {
            catalogReads += 1
            return ["providers": []]
        }
        return [:]
    }
}
