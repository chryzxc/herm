import AppKit
import Combine
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

/// Hermes answers `model.options` from its cache and fetches missing or old provider lists in the
/// background without announcing when they arrive, so every model list is read again shortly after.
enum ModelCatalogReread {
    // ponytail: fixed delays; a provider slower than this appears on the next load.
    static let delays: [Duration] = [.seconds(3), .seconds(10)]

    @MainActor
    static func run(after delays: [Duration] = delays, _ read: () async -> Void) async {
        for delay in delays {
            do { try await Task.sleep(for: delay) } catch { return }
            await read()
        }
    }
}

extension DockModel {
    func dateValue(_ value: Any?) -> Date? {
        guard let number = value as? NSNumber else { return nil }
        return Date(timeIntervalSince1970: number.doubleValue)
    }

    func refreshRuntimeConfiguration(force: Bool = false) {
        Task { [weak self] in await self?.loadRuntimeConfiguration(force: force) }
    }

    func loadRuntimeConfiguration(force: Bool) async {
        let refresh = runtimeConfigurationRefresh
        refresh.onChange = { [weak self, weak refresh] in
            guard let self, let refresh else { return }
            self.isLoadingRuntimeConfiguration = self.isRuntimeModelMutationPending || refresh.isLoading
            self.runtimeConfigurationError = self.runtimeModelMutationError ?? refresh.error
            if refresh.configuration == nil {
                self.runtimeConfiguration = nil
                self.runtimeConfigurationProjectionState = .empty
            }
            if let configuration = refresh.configuration, Self.hasRuntimeConfigurationData(configuration) {
                self.runtimeConfiguration = configuration
                if let error = refresh.error {
                    self.runtimeConfigurationProjectionState = .stale(configuration, safeMessage: error)
                } else if !refresh.isLoading {
                    self.runtimeConfigurationProjectionState = .ready(configuration)
                }
            } else if let error = refresh.error {
                self.runtimeConfigurationProjectionState = Self.failedOrStale(
                    self.runtimeConfigurationProjectionState, safeMessage: error)
            } else if refresh.isLoading, self.runtimeConfiguration == nil {
                self.runtimeConfigurationProjectionState = .loading
            }
        }
        await refresh.refresh(force: force)
    }

    static func hasRuntimeConfigurationData(_ configuration: HermesRuntimeConfiguration) -> Bool {
        configuration.agentName != nil || configuration.model != nil || configuration.provider != nil
            || configuration.configPath != nil || configuration.maxTurns != nil || configuration.terminalTimeout != nil
            || !configuration.skills.isEmpty || !configuration.mcpServers.isEmpty || !configuration.plugins.isEmpty
    }

    enum RuntimeModelOptionsParseError: Error {
        case malformedResponse
    }

    /// Whether the first model-options result for this context is still pending.
    var isEffortCatalogPending: Bool {
        effortCatalog == nil && runtimeModelOptionsError == nil
    }

    func invalidateRuntimeModelOptionsRefresh(keepingCatalog: Bool = false) {
        modelCatalogRereadTask?.cancel()
        runtimeModelOptionsTask?.cancel()
        runtimeModelOptionsTask = nil
        runtimeModelOptionsRequestKey = nil
        runtimeModelOptionsRefreshGeneration &+= 1
        if !keepingCatalog { effortCatalog = nil }
        isLoadingRuntimeModelOptions = false
        runtimeModelOptionsError = nil
    }

    /// The bot a new chat will be created with; the selected scope when no new chat is open.
    var draftProfileID: String? {
        sessionID == nil && newSessionCreationAuthorized ? sessionProfileID ?? profileScopeID : profileScopeID
    }

    /// `keepingCatalog` keeps the effort choices available while refreshing after a model switch.
    func refreshRuntimeModelOptions(
        sessionID: String? = nil, keepingCatalog: Bool = false, afterConfirmedResume: Bool = false
    ) {
        guard sessionID == nil || sessionActionsReady || afterConfirmedResume else { return }
        let resumeGeneration = sessionResumeGeneration
        let profile = sessionID == nil ? draftProfileID : (sessionProfileID ?? profileScopeID)
        if let request = runtimeModelOptionsRequestKey,
            request.sessionID == sessionID, request.profileID == profile, request.generation == resumeGeneration
        {
            return
        }
        modelCatalogRereadTask?.cancel()
        runtimeModelOptionsTask?.cancel()
        runtimeModelOptionsRequestKey = (sessionID, profile, resumeGeneration)
        runtimeModelOptionsRefreshGeneration += 1
        let generation = runtimeModelOptionsRefreshGeneration
        if !keepingCatalog { effortCatalog = nil }
        isLoadingRuntimeModelOptions = true
        runtimeModelOptionsError = nil
        runtimeModelOptionsTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if generation == runtimeModelOptionsRefreshGeneration {
                    isLoadingRuntimeModelOptions = false
                    runtimeModelOptionsRequestKey = nil
                    runtimeModelOptionsTask = nil
                }
            }
            do {
                var params = Self.runtimeModelOptionsRequest(sessionID: sessionID)
                if let profile, !profile.isEmpty { params["profile"] = profile }
                let result = try await sessionRPCClient.request(
                    HermesFeatureIDs.ID.modelOptions.rawValue, params: params)
                guard generation == runtimeModelOptionsRefreshGeneration,
                    resumeGeneration == sessionResumeGeneration,
                    profile == (sessionID == nil ? draftProfileID : (sessionProfileID ?? profileScopeID)),
                    sessionID == nil || sessionID == self.sessionID
                else {
                    return
                }
                runtimeModelOptions = try Self.runtimeModelOptions(from: result)
                effortCatalog = HermesEffortCatalog(result: result)
                if sessionID == nil,
                    let provider = result["provider"] as? String,
                    let model = result["model"] as? String
                {
                    defaultModelOptionID = HermesModelOption(provider: provider, model: model).id
                }
                var droppedPick: (id: String, value: String?)?
                if sessionID == nil, self.sessionID == nil, let selected = sessionModelOptionID,
                    !runtimeModelOptions.contains(where: { $0.id == selected })
                {
                    droppedPick = (selected, sessionModelValue)
                    sessionModelOptionID = nil
                    sessionModelValue = nil
                }
                if let sessionID, sessionID == self.sessionID,
                    let provider = result["provider"] as? String,
                    let model = result["model"] as? String
                {
                    let optionID = HermesModelOption(provider: provider, model: model).id
                    if sessionModelOptionID != optionID { sessionReasoningWire = nil }
                    sessionModelOptionID = optionID
                    sessionModelValue = HermesModelOption(provider: provider, model: model).displayName
                } else if let sessionID, sessionID == self.sessionID,
                    let model = result["model"] as? String
                {
                    // A provider-less response cannot establish the mapping's route identity.
                    sessionReasoningWire = nil
                    sessionModelValue = model
                }
                rereadModelCatalog(params: params, generation: generation, droppedPick: droppedPick)
            } catch {
                guard generation == runtimeModelOptionsRefreshGeneration,
                    resumeGeneration == sessionResumeGeneration,
                    profile == (sessionID == nil ? draftProfileID : (sessionProfileID ?? profileScopeID)),
                    sessionID == nil || sessionID == self.sessionID
                else {
                    return
                }
                runtimeModelOptionsError = "Hermes could not load its model catalog."
            }
        }
    }

    /// Picks up models Hermes was still fetching when it answered the first request. Failures keep the
    /// shown list. Only the catalog changes, so a model switch made meanwhile is never overwritten.
    private func rereadModelCatalog(
        params: [String: Any], generation: Int, droppedPick: (id: String, value: String?)?
    ) {
        let resumeGeneration = sessionResumeGeneration
        let owner = params["session_id"] as? String
        let profile = sessionProfileID ?? profileScopeID
        modelCatalogRereadTask = Task { [weak self, delays = modelCatalogRereadDelays] in
            await ModelCatalogReread.run(after: delays) {
                guard let client = self?.sessionRPCClient,
                    let result = try? await client.request(
                        HermesFeatureIDs.ID.modelOptions.rawValue, params: params),
                    let self, !Task.isCancelled, generation == self.runtimeModelOptionsRefreshGeneration,
                    resumeGeneration == self.sessionResumeGeneration, owner == nil || owner == self.sessionID,
                    profile == self.sessionProfileID ?? self.profileScopeID,
                    let options = try? Self.runtimeModelOptions(from: result), !options.isEmpty
                else { return }
                if options != self.runtimeModelOptions { self.runtimeModelOptions = options }
                self.effortCatalog = HermesEffortCatalog(result: result)
                // A saved pick missing from the partial first list comes back unless another was chosen.
                if let droppedPick, self.sessionID == nil, self.sessionModelOptionID == nil,
                    options.contains(where: { $0.id == droppedPick.id })
                {
                    self.sessionModelOptionID = droppedPick.id
                    self.sessionModelValue = droppedPick.value
                }
            }
        }
    }

    nonisolated static func runtimeModelOptionsRequest(sessionID: String?) -> [String: Any] {
        var params: [String: Any] = ["explicit_only": true]
        if let sessionID, !sessionID.isEmpty { params["session_id"] = sessionID }
        return params
    }

    nonisolated static func runtimeModelOptions(from result: [String: Any]) throws -> [HermesModelOption] {
        guard let providers = result["providers"] as? [[String: Any]] else {
            throw RuntimeModelOptionsParseError.malformedResponse
        }
        return try providers.flatMap { provider -> [HermesModelOption] in
            guard let name = (provider["slug"] as? String) ?? (provider["name"] as? String),
                !name.isEmpty,
                let models = provider["models"] as? [String],
                models.allSatisfy({ !$0.isEmpty })
            else {
                throw RuntimeModelOptionsParseError.malformedResponse
            }
            return models.map { HermesModelOption(provider: name, model: $0) }
        }
    }

    func refreshSessionModelOptions(keepingCatalog: Bool = false) {
        guard sessionActionsReady, let sessionID, !sessionID.isEmpty else { return }
        refreshRuntimeModelOptions(sessionID: sessionID, keepingCatalog: keepingCatalog)
    }

    func refreshSessionReasoningVariant(afterConfirmedResume: Bool = false) {
        guard sessionActionsReady || afterConfirmedResume, let sessionID, !sessionID.isEmpty else { return }
        let generation = sessionResumeGeneration
        let profile = sessionProfileID ?? profileScopeID
        sessionReasoningRevision &+= 1
        let revision = sessionReasoningRevision
        let params = scopedSessionParams(["key": "reasoning", "session_id": sessionID])
        Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await sessionRPCClient.request(HermesFeatureIDs.ID.configGet.rawValue, params: params)
                guard self.sessionID == sessionID,
                    self.sessionResumeGeneration == generation,
                    (self.sessionProfileID ?? self.profileScopeID) == profile,
                    self.sessionReasoningRevision == revision
                else { return }
                guard let value = result["value"] as? String else {
                    throw HermesGateway.GatewayError.malformedResponse
                }
                let variant = HermesReasoningVariant(rawValue: value.lowercased())
                if self.sessionReasoningVariant != variant { self.sessionReasoningWire = nil }
                self.sessionReasoningVariant = variant
                self.sessionReasoningStale = false
            } catch {
                guard self.sessionID == sessionID, self.sessionResumeGeneration == generation,
                    (self.sessionProfileID ?? self.profileScopeID) == profile,
                    self.sessionReasoningRevision == revision
                else { return }
                self.sessionReasoningStale = true
                self.runtimeConfigurationError = "Effort availability could not be refreshed."
                DebugLog.write(
                    "model: session reasoning lookup failed: \(Self.safeUserDiagnostic(error.localizedDescription))")
            }
        }
    }

    /// New conversations inherit Hermes' global thinking default until they
    /// receive a session-specific override.
    func refreshDefaultReasoningVariant() {
        Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await sessionRPCClient.request(
                    HermesFeatureIDs.ID.configGet.rawValue, params: globalConfigParams(["key": "reasoning"]))
                guard let value = result["value"] as? String else { return }
                defaultReasoningVariant = HermesReasoningVariant(rawValue: value.lowercased())
            } catch {
                DebugLog.write(
                    "model: default reasoning lookup failed: \(Self.safeUserDiagnostic(error.localizedDescription))")
            }
        }
    }

    func updateRuntimeModel(_ option: HermesModelOption) {
        guard !isRuntimeModelMutationPending, !isLoadingRuntimeConfiguration else { return }
        isRuntimeModelMutationPending = true
        runtimeModelMutationError = nil
        isLoadingRuntimeConfiguration = true
        runtimeConfigurationError = nil

        Task { [weak self] in
            guard let self else { return }
            var updateError: String?
            do {
                // Hermes only persists `--global` through a live session. A
                // throwaway draft writes no DB row, so nothing reaches the sidebar.
                var createParams: [String: Any] = ["source": "dock-settings"]
                if let profileID = profileScopeID, !profileID.isEmpty {
                    createParams["profile"] = profileID
                }
                let created = try await sessionRPCClient.request(
                    HermesFeatureIDs.ID.sessionCreate.rawValue, params: createParams)
                guard let draftID = created["session_id"] as? String, !draftID.isEmpty else {
                    throw HermesGateway.GatewayError.malformedResponse
                }
                let request = Self.globalRuntimeModelSwitchRequest(option: option, sessionID: draftID)
                do {
                    _ = try await sessionRPCClient.request(
                        HermesFeatureIDs.ID.configSet.rawValue, params: request.parameters)
                } catch {
                    _ = try? await sessionRPCClient.request(
                        HermesFeatureIDs.ID.sessionClose.rawValue, params: ["session_id": draftID])
                    throw error
                }
                _ = try? await sessionRPCClient.request(
                    HermesFeatureIDs.ID.sessionClose.rawValue, params: ["session_id": draftID])
            } catch {
                updateError =
                    "Hermes could not apply the provider/model change: \(Self.safeUserDiagnostic(error.localizedDescription))"
                actionErrors.report("Could not change default model", error: error)
            }

            // The gateway is the sole writer. Re-read the persisted projection
            // afterward so settings reflect only what Hermes actually accepted.
            runtimeModelMutationError = updateError
            await loadRuntimeConfiguration(force: updateError == nil)
            runtimeConfigurationError = updateError ?? runtimeConfigurationRefresh.error
            isRuntimeModelMutationPending = false
            isLoadingRuntimeConfiguration = runtimeConfigurationRefresh.isLoading
        }
    }

    func updateSessionModel(
        _ option: HermesModelOption, confirmContextSwitch: ((String) async -> Bool)? = nil
    ) {
        guard sessionActionsReady else { return }
        guard let sessionID, !sessionID.isEmpty else {
            // No session yet: hold the pick until createAuthorizedSession.
            sessionModelOptionID = option.id
            sessionModelValue = option.displayName
            rememberComposerSelection(modelID: option.id, profileID: draftProfileID)
            return
        }
        guard !isUpdatingSessionModel, !isUpdatingSessionReasoning else { return }
        let generation = sessionResumeGeneration
        let profile = sessionProfileID ?? profileScopeID
        let token = UUID()
        sessionModelMutationToken = token
        let reasoning = sessionReasoningVariant.flatMap {
            effortCatalog?.choices(for: option.id)?.contains($0) == true ? $0 : nil
        }
        isUpdatingSessionModel = true
        runtimeConfigurationError = nil

        Task { [weak self] in
            guard let self else { return }
            defer {
                if self.sessionModelMutationToken == token {
                    self.sessionModelMutationToken = nil
                    self.isUpdatingSessionModel = false
                }
            }
            do {
                let (appliedModel, contextWarning) = try await HermesSessionModelMutation.apply(
                    option, sessionID: sessionID, profileID: profile, reasoning: reasoning, client: sessionRPCClient
                ) { warning in
                    let confirm = confirmContextSwitch ?? DockActionErrorCenter.confirmModelSwitch
                    guard await confirm(warning) else { return false }
                    return self.sessionResumeGeneration == generation && self.sessionID == sessionID
                        && (self.sessionProfileID ?? self.profileScopeID) == profile
                        && self.sessionModelMutationToken == token
                }
                guard self.sessionResumeGeneration == generation, self.sessionID == sessionID,
                    (self.sessionProfileID ?? self.profileScopeID) == profile, self.sessionModelMutationToken == token
                else { return }
                sessionModelOptionID = appliedModel == option.model ? option.id : nil
                sessionModelValue = appliedModel == option.model ? option.displayName : appliedModel
                rememberComposerSelection(modelID: option.id, reasoning: reasoning, profileID: profile)
                if let contextWarning {
                    actionErrors.report("Model switched with a large context", message: contextWarning, isWarning: true)
                }
                refreshSessionModelOptions(keepingCatalog: true)
                refreshSessionReasoningVariant()
                refreshSessionFast()
                await refreshModelSwitchNotice(sessionID: sessionID, generation: generation, profile: profile)
            } catch is CancellationError {
                return
            } catch {
                guard self.sessionResumeGeneration == generation, self.sessionID == sessionID,
                    (self.sessionProfileID ?? self.profileScopeID) == profile, self.sessionModelMutationToken == token
                else { return }
                runtimeConfigurationError =
                    "Hermes could not apply the session provider/model change: \(Self.safeUserDiagnostic(error.localizedDescription))"
                actionErrors.report("Could not change session model", error: error)
                refreshSessionModelOptions(keepingCatalog: true)
            }

        }
    }

    /// Read the durable pivot Hermes wrote, rather than creating a second history store.
    func refreshModelSwitchNotice(sessionID: String, generation: Int, profile: String?) async {
        guard let storageID = sessionStorageID,
            let path = TranscriptHistoryPaging.pagePath(
                sessionID: storageID, profileID: profile, limit: TranscriptHistoryPaging.pageRowLimit, offset: 0)
        else { return }
        do {
            guard let page = TranscriptHistoryPaging.page(from: try await sessionRPCClient.fetchHTTP(path)) else {
                throw HermesGateway.GatewayError.malformedResponse
            }
            let rows = TranscriptHistoryPaging.displayRows(fromStoredRows: page.rows).filter {
                SystemEvent.classify(
                    role: $0["role"] as? String ?? "", text: $0["text"] as? String ?? "",
                    displayKind: $0["display_kind"] as? String)?.isModelSwitch == true
            }
            guard sessionResumeGeneration == generation, self.sessionID == sessionID,
                sessionStorageID == storageID, (sessionProfileID ?? profileScopeID) == profile
            else { return }
            let fresh = rows.suffix(1).filter {
                guard let id = TranscriptHistoryPaging.rowID($0, key: "row_id") else { return false }
                return transcriptMessageIDsByRowID[id] == nil
            }
            let restored = Self.parseMessages(fresh)
            mergeTranscriptRowIDs(restored.rowIDs)
            storedMessageReferences.merge(StoredMessageReference.references(rows: fresh, rowIDs: restored.rowIDs)) {
                current, _ in current
            }
            transcriptHistoryCursor?.seenRowIDs.formUnion(restored.rowIDs.keys)
            for message in restored.messages { appendBelowLiveTurn(message) }
        } catch {
            guard sessionResumeGeneration == generation, self.sessionID == sessionID,
                (sessionProfileID ?? profileScopeID) == profile
            else { return }
            runtimeConfigurationError =
                "Model changed, but its chat notice could not be loaded: \(Self.safeUserDiagnostic(error.localizedDescription))"
        }
    }

    /// No session yet: hold the pick until createAuthorizedSession, which sends
    /// it as a per-session override (a sessionless config.set would rewrite the
    /// launch profile's global default instead).
    func updateDefaultReasoning(_ variant: HermesReasoningVariant) {
        draftReasoningVariant = variant
        rememberComposerSelection(
            modelID: sessionModelOptionID ?? defaultModelOptionID, reasoning: variant, profileID: draftProfileID)
    }

    /// Settings writes Hermes' global thinking default (`agent.reasoning_effort`).
    /// Open sessions keep their own override.
    func updateGlobalReasoning(_ variant: HermesReasoningVariant) {
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await sessionRPCClient.request(
                    HermesFeatureIDs.ID.configSet.rawValue,
                    params: globalConfigParams([
                        "key": "reasoning",
                        "value": variant.rawValue,
                        "scope": "global",
                    ]))
                defaultReasoningVariant = variant
            } catch {
                runtimeConfigurationError =
                    "Hermes could not save the default thinking level: \(Self.safeUserDiagnostic(error.localizedDescription))"
                actionErrors.report("Could not change default thinking level", error: error)
            }
        }
    }

    /// Settings target the launch profile, never the open session's profile.
    private func globalConfigParams(_ params: [String: Any]) -> [String: Any] {
        guard let profileID = profileScopeID, !profileID.isEmpty else { return params }
        return params.merging(["profile": profileID]) { _, new in new }
    }

    nonisolated static func globalRuntimeModelSwitchRequest(
        option: HermesModelOption,
        sessionID: String
    ) -> HermesRuntimeModelSwitchRequest {
        HermesRuntimeModelSwitchRequest(
            sessionID: sessionID,
            value: "\(option.model) --provider \(option.provider) --global"
        )
    }

}
