import Foundation
import Testing

@testable import Herm

@MainActor
private final class ModelPickerRefreshRPCClient: HermesRPCClientProtocol {
    enum TestError: Error { case rejected }
    private final class Response: @unchecked Sendable {
        let value: [String: Any]
        init(_ value: [String: Any]) { self.value = value }
    }

    var onEvent: ((String, [String: Any]) -> Void)?
    private(set) var requests: [(method: String, params: [String: Any])] = []
    private var waiters: [CheckedContinuation<Response, Error>] = []

    func connect() async throws {}

    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        requests.append((method, params))
        let response = try await withCheckedThrowingContinuation {
            (continuation: CheckedContinuation<Response, Error>) in
            waiters.append(continuation)
        }
        return response.value
    }

    func releaseNext(with response: [String: Any]) {
        guard !waiters.isEmpty else { return }
        let waiter = waiters.removeFirst()
        waiter.resume(returning: Response(response))
    }

    func releaseLatest(with response: [String: Any]) {
        guard !waiters.isEmpty else { return }
        let waiter = waiters.removeLast()
        waiter.resume(returning: Response(response))
    }

    func rejectNext() {
        guard !waiters.isEmpty else { return }
        waiters.removeFirst().resume(throwing: TestError.rejected)
    }

    func close() {}
}

struct ModelPickerTests {
    @Test
    func modelsUseReverseNaturalOrderWithinProvidersAndSearch() throws {
        let options = try DockModel.runtimeModelOptions(from: [
            "providers": [
                ["slug": "openai-codex", "models": ["gpt-5.6-luna", "gpt-7", "gpt-6-luna", "gpt-10"]],
                ["slug": "anthropic", "models": ["model-2", "model-10"]],
            ]
        ])
        let catalog = ModelPickerCatalog(options: options)
        let groups = catalog.groups()
        #expect(groups.map(\.provider) == ["anthropic", "openai-codex"])
        #expect(groups[0].models.map(\.model) == ["model-10", "model-2"])
        #expect(groups[1].models.map(\.model) == ["gpt-10", "gpt-7", "gpt-6-luna", "gpt-5.6-luna"])
        #expect(options.map(\.model) == ["gpt-5.6-luna", "gpt-7", "gpt-6-luna", "gpt-10", "model-2", "model-10"])

        let matches = catalog.groups(matching: " LUNA ")
        #expect(matches.map(\.provider) == ["openai-codex"])
        #expect(matches[0].models.map(\.model) == ["gpt-6-luna", "gpt-5.6-luna"])
        #expect(catalog.groups(matching: "openai-codex") == [groups[1]])
        #expect(catalog.groups() == groups)
        let activeID = "openai-codex|gpt-5.6-luna"
        let enabled = catalog.groups(matching: "luna", disabledIDs: [activeID], activeID: activeID)
        #expect(enabled == matches)
    }

    @Test
    func groupsModelsByProviderAndFiltersWithoutLosingProviderContext() {
        let catalog = ModelPickerCatalog(options: [
            HermesModelOption(provider: "openai", model: "gpt-5"),
            HermesModelOption(provider: "openai", model: "gpt-4.1"),
            HermesModelOption(provider: "anthropic", model: "claude-sonnet"),
        ])

        let groups = catalog.groups(matching: "sonnet")

        #expect(groups.map(\.provider) == ["anthropic"])
        #expect(groups.first?.models.map(\.model) == ["claude-sonnet"])
    }

    @Test
    func selectionReconcilesByStableIDAcrossRefreshes() {
        let selected = "openai|gpt-5"
        let refreshed = [
            HermesModelOption(provider: "anthropic", model: "claude-sonnet"),
            HermesModelOption(provider: "openai", model: "gpt-5"),
        ]

        #expect(ModelPickerCatalog.reconciledSelection(selectedID: selected, options: refreshed) == selected)
        #expect(ModelPickerCatalog.reconciledSelection(selectedID: selected, options: [refreshed[0]]) == nil)
    }

    @Test
    func editorPreferencesPersistDisabledStableIDs() {
        let suiteName = "ModelPickerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }

        let preferences = ModelPickerPreferences(defaults: defaults)
        preferences.setEnabled(false, for: "openai|gpt-4.1")

        let reloaded = ModelPickerPreferences(defaults: defaults)
        #expect(reloaded.isEnabled("openai|gpt-4.1") == false)
        #expect(reloaded.isEnabled("openai|gpt-5"))
    }

    @Test
    func bulkPreferencesToggleOnlyListedIDs() {
        let suiteName = "ModelPickerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = ModelPickerPreferences(defaults: defaults)
        preferences.setEnabled(false, for: ["vllm|a", "vllm|b", "openai|gpt-5"])
        preferences.setEnabled(true, for: ["vllm|a", "vllm|b"])

        #expect(preferences.disabledIDs == ["openai|gpt-5"])
    }

    @Test
    func unselectAllPersistsAcrossProvidersAndPreservesActiveModel() {
        let suiteName = "ModelPickerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let preferences = ModelPickerPreferences(defaults: defaults)
        let options = [
            HermesModelOption(provider: "openai", model: "gpt-5"),
            HermesModelOption(provider: "anthropic", model: "claude-sonnet"),
        ]
        preferences.setEnabled(false, for: "other|hidden")
        preferences.setEnabled(false, for: options[0].id)

        let disabled = preferences.unselectAll(options: options, activeID: options[0].id)

        #expect(disabled == ["other|hidden", options[1].id])
        #expect(ModelPickerPreferences(defaults: defaults).disabledIDs == disabled)
        #expect(
            ModelPickerCatalog(options: options).groups(disabledIDs: disabled, activeID: options[0].id)
                .flatMap(\.models).map(\.id) == [options[0].id])

        let allDisabled = preferences.unselectAll(options: options, activeID: nil)
        #expect(allDisabled == ["other|hidden", options[0].id, options[1].id])
        #expect(ModelPickerPreferences(defaults: defaults).disabledIDs == allDisabled)
        #expect(ModelPickerCatalog(options: options).groups(disabledIDs: allDisabled, activeID: nil).isEmpty)
    }

    @Test
    func refreshStateDistinguishesPendingSuccessEmptyAndUnavailable() {
        #expect(ModelPickerRefreshState.pending.isPending)
        #expect(ModelPickerRefreshState.success.isAvailable)
        #expect(ModelPickerRefreshState.empty.isEmpty)
        #expect(ModelPickerRefreshState.unavailable.isUnavailable)
    }

    @Test
    func refreshFailureRetainsCatalogAsStaleWhenOptionsExist() {
        #expect(ModelPickerView.refreshState(isRefreshing: false, error: "offline", optionCount: 1) == .stale)
        #expect(ModelPickerView.refreshState(isRefreshing: false, error: "offline", optionCount: 0) == .unavailable)
    }

    @Test(arguments: ["openai", "moa"])
    @MainActor
    func reportedModelSurvivesCatalogPendingAndFailureThenUsesRoutedTitle(provider: String) async {
        let client = ModelPickerRefreshRPCClient()
        let model = DockModel(initialSessionID: "session-7", rpcClient: client)
        defer { model.shutdown() }
        model.sessionModelValue = "reported-model"
        func picker() -> ModelPickerView {
            ModelPickerView(
                options: model.runtimeModelOptions, selectedID: model.sessionModelOptionID,
                isRefreshing: model.isLoadingRuntimeModelOptions, refreshError: model.runtimeModelOptionsError,
                onRefresh: {}, onSelect: { _ in }, effortModel: model)
        }
        model.refreshRuntimeModelOptions(sessionID: "session-7")
        while client.requests.isEmpty { await Task.yield() }
        #expect(model.isLoadingRuntimeModelOptions)
        #expect(picker().currentModelTitle == "reported-model")
        #expect(model.sessionModelOptionID == nil)
        client.rejectNext()
        while model.isLoadingRuntimeModelOptions { await Task.yield() }
        #expect(model.runtimeModelOptionsError != nil)
        #expect(picker().currentModelTitle == "reported-model")
        #expect(model.sessionModelOptionID == nil)

        model.refreshRuntimeModelOptions(sessionID: "session-7")
        while client.requests.count < 2 { await Task.yield() }
        client.releaseNext(with: [
            "provider": provider, "model": "routed-model",
            "providers": [["slug": provider, "models": ["routed-model"]]],
        ])
        while model.isLoadingRuntimeModelOptions { await Task.yield() }
        #expect(model.runtimeModelOptionsError == nil)
        #expect(model.sessionModelOptionID == "\(provider)|routed-model")
        #expect(picker().currentModelTitle == (provider == "moa" ? "MoA · routed-model" : "routed-model"))
    }

    @Test
    func activeModelRemainsVisibleAndEnabledAfterItWasDisabled() {
        let options = [HermesModelOption(provider: "openai", model: "gpt-5")]
        let groups = ModelPickerCatalog(options: options).groups(
            matching: "",
            disabledIDs: [options[0].id],
            activeID: options[0].id
        )

        #expect(groups.flatMap(\.models).map(\.id) == [options[0].id])
        #expect(ModelPickerCatalog.isEnabled(options[0].id, disabledIDs: [options[0].id], activeID: options[0].id))
    }

    @Test
    func activeModelIsRemovedFromPersistedDisabledIDsWhenItBecomesActive() {
        let activeID = "openai|gpt-5"

        #expect(
            ModelPickerCatalog.reconciledDisabledIDs([activeID, "anthropic|claude"], activeID: activeID) == [
                "anthropic|claude"
            ])
    }

    @Test
    func modelOptionsPayloadPreservesRequestAndProviderModelShape() throws {
        let request = DockModel.runtimeModelOptionsRequest(sessionID: "session-7")
        #expect(request["explicit_only"] as? Bool == true)
        #expect(request["session_id"] as? String == "session-7")

        let options = try DockModel.runtimeModelOptions(from: [
            "providers": [["slug": "openai", "models": ["gpt-5"]]]
        ])
        #expect(options.map(\.id) == ["openai|gpt-5"])
    }

    @Test
    func malformedModelOptionsEnvelopeFailsClosed() {
        #expect(throws: DockModel.RuntimeModelOptionsParseError.self) {
            try DockModel.runtimeModelOptions(from: ["providers": ["not-an-object"]])
        }
    }

    @Test
    @MainActor
    func catalogRefreshCannotCrossProfile() async throws {
        let client = ModelPickerRefreshRPCClient()
        let model = DockModel(initialSessionID: "session-7", rpcClient: client)
        model.profileScopeID = "first"
        model.sessionProfileID = "first"
        model.refreshRuntimeModelOptions(sessionID: "session-7")
        while client.requests.isEmpty { await Task.yield() }
        #expect(client.requests.first?.params["profile"] as? String == "first")
        model.sessionProfileID = "second"
        client.releaseNext(with: [
            "provider": "openai", "model": "gpt-5",
            "providers": [["slug": "openai", "models": ["gpt-5"]]],
        ])
        while model.isLoadingRuntimeModelOptions { await Task.yield() }
        #expect(model.runtimeModelOptions.isEmpty)
    }

    @Test
    @MainActor
    func refreshUsesGatewayBoundaryAndPublishesSessionCatalog() async throws {
        let client = ModelPickerRefreshRPCClient()
        let model = DockModel(initialSessionID: "session-7", rpcClient: client)

        model.refreshRuntimeModelOptions(sessionID: "session-7")
        while client.requests.isEmpty { await Task.yield() }
        client.releaseNext(with: [
            "provider": "openai",
            "model": "gpt-5",
            "providers": [["slug": "openai", "models": ["gpt-5"]]],
        ])
        while model.isLoadingRuntimeModelOptions { await Task.yield() }

        let request = try #require(client.requests.first)
        #expect(request.method == HermesFeatureIDs.ID.modelOptions.rawValue)
        #expect(request.params["explicit_only"] as? Bool == true)
        #expect(request.params["session_id"] as? String == "session-7")
        #expect(model.runtimeModelOptions.map(\.id) == ["openai|gpt-5"])
        #expect(model.sessionModelOptionID == "openai|gpt-5")
        #expect(model.runtimeModelOptionsError == nil)
    }

    @Test
    @MainActor
    func modelsHermesWasStillFetchingAppearWithoutARefresh() async {
        let client = ModelPickerRefreshRPCClient()
        let model = DockModel(rpcClient: client)
        model.modelCatalogRereadDelays = [.zero, .zero]
        model.sessionModelOptionID = "openai|late"

        model.refreshRuntimeModelOptions()
        while client.requests.isEmpty { await Task.yield() }
        client.releaseNext(with: ["providers": [["slug": "openai", "models": ["early"]]]])
        while client.requests.count < 2 { await Task.yield() }
        #expect(model.runtimeModelOptions.map(\.id) == ["openai|early"])
        #expect(model.sessionModelOptionID == nil)
        #expect(!model.isLoadingRuntimeModelOptions)

        client.releaseNext(with: ["providers": [["slug": "openai", "models": ["early", "late"]]]])
        while client.requests.count < 3 { await Task.yield() }
        #expect(model.runtimeModelOptions.map(\.id) == ["openai|early", "openai|late"])
        #expect(model.sessionModelOptionID == "openai|late")

        client.rejectNext()
        await model.modelCatalogRereadTask?.value
        #expect(model.runtimeModelOptions.count == 2)
        #expect(model.runtimeModelOptionsError == nil)
    }

    @Test
    @MainActor
    func latestRefreshWinsWhenGatewayResponsesCompleteOutOfOrder() async {
        let client = ModelPickerRefreshRPCClient()
        let model = DockModel(initialSessionID: "session-race", rpcClient: client)

        // An identical in-flight request is coalesced, so race two distinct ones.
        model.refreshRuntimeModelOptions()
        model.refreshRuntimeModelOptions(sessionID: "session-race")
        while client.requests.count < 2 { await Task.yield() }

        client.releaseLatest(with: [
            "providers": [["slug": "anthropic", "models": ["claude-sonnet"]]]
        ])
        while model.isLoadingRuntimeModelOptions { await Task.yield() }
        client.releaseNext(with: [
            "providers": [["slug": "openai", "models": ["gpt-5"]]]
        ])
        await Task.yield()

        #expect(model.runtimeModelOptions.map(\.id) == ["anthropic|claude-sonnet"])
        #expect(model.runtimeModelOptionsError == nil)
        #expect(!model.isLoadingRuntimeModelOptions)
    }

    @Test
    @MainActor
    func switchingToNewChatReplacesPendingSessionRefreshWithGlobalCatalog() async {
        let client = ModelPickerRefreshRPCClient()
        let model = DockModel(initialSessionID: "session-old", rpcClient: client)

        model.refreshRuntimeModelOptions(sessionID: "session-old")
        while client.requests.isEmpty { await Task.yield() }

        model.newChat()
        #expect(model.isLoadingRuntimeModelOptions)
        #expect(model.runtimeModelOptionsError == nil)
        while client.requests.count < 2 { await Task.yield() }
        #expect(client.requests.last?.params["session_id"] == nil)

        client.releaseNext(with: [
            "providers": [["slug": "openai", "models": ["stale-model"]]]
        ])
        await Task.yield()
        #expect(model.runtimeModelOptions.isEmpty)
        client.releaseNext(with: [
            "providers": [["slug": "openai", "models": ["fresh-model"]]]
        ])
        while model.isLoadingRuntimeModelOptions { await Task.yield() }
        #expect(model.runtimeModelOptions.map(\.id) == ["openai|fresh-model"])
    }
}
